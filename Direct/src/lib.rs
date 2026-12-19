//! Controls this iPhone through its own developer services, reached through a loopback VPN with a
//! RemotePairing file: on iOS 27 touches, keys and buttons, over one connection kept for the session; below
//! that the control runner, started from here.

pub mod link;
pub mod runner;

use link::Link;
use std::ffi::{CStr, CString, c_char, c_void};
use std::net::IpAddr;
use std::sync::Arc;
use std::time::Duration;
use tokio::sync::{mpsc, oneshot};
use tokio::time::Instant;

pub use link::RP_HOST;

const OPEN_TIMEOUT: Duration = Duration::from_secs(20);
const CALL_TIMEOUT: Duration = Duration::from_secs(30);
const RETRY_MAX: Duration = Duration::from_secs(10);
const RUNNER_TIMEOUT: Duration = Duration::from_secs(60);

pub type NoteCallback = unsafe extern "C" fn(ctx: *mut c_void, text: *const c_char);

#[repr(C)]
#[derive(Clone, Copy)]
pub struct SdPoint {
    pub x: u16,
    pub y: u16,
    pub at_ms: u32,
}

enum Job {
    Connect,
    Touch { touching: bool, x: u16, y: u16 },
    Stroke(Vec<(u16, u16, u32)>),
    Drag(Vec<(u16, u16, u32)>),
    Key { usage: u16, down: bool },
    Button { page: u16, usage: u16, times: u32 },
    Copy(String),
}

type Reply = oneshot::Sender<Result<(), String>>;

struct Request {
    job: Job,
    reply: Reply,
}

pub struct SdSession {
    rt: tokio::runtime::Runtime,
    tx: Option<mpsc::UnboundedSender<Request>>,
    worker: Option<std::thread::JoinHandle<()>>,
}

/// Pointer the app hands in for its callbacks; the app keeps it alive until `sd_close` returns.
#[derive(Clone, Copy)]
struct Context(*mut c_void);
unsafe impl Send for Context {}
unsafe impl Sync for Context {}

type Note = Arc<dyn Fn(&str) + Send + Sync>;

impl SdSession {
    fn call(&self, job: Job) -> Result<(), String> {
        let tx = self.tx.as_ref().ok_or("closed")?;
        let (reply, answer) = oneshot::channel();
        tx.send(Request { job, reply }).map_err(|_| "closed".to_string())?;
        self.rt.block_on(async {
            match tokio::time::timeout(CALL_TIMEOUT, answer).await {
                Ok(Ok(result)) => result,
                Ok(Err(_)) => Err("closed".into()),
                Err(_) => Err("timed out".into()),
            }
        })
    }
}

/// Serves requests in order over one link, and reopens the link when it drops.
async fn serve(host: IpAddr, rp_path: String, note: Note, mut rx: mpsc::UnboundedReceiver<Request>) {
    let mut link: Option<Link> = None;
    let mut retry: Option<(Instant, Duration)> = None;
    loop {
        let dead = link.as_ref().map(|l| l.dead.clone());
        let request = tokio::select! {
            r = rx.recv() => match r { Some(r) => r, None => break },
            _ = async { match &dead { Some(d) => d.notify.notified().await, None => std::future::pending().await } } => {
                note("connection to the phone's services dropped; reconnecting");
                link = None;
                retry = Some((Instant::now(), Duration::from_secs(1)));
                continue;
            }
            _ = async { match retry { Some((at, _)) => tokio::time::sleep_until(at).await, None => std::future::pending().await } } => {
                let wait = retry.map_or(Duration::from_secs(1), |(_, w)| w);
                match open(host, &rp_path).await {
                    Ok(l) => { note("reconnected"); link = Some(l); retry = None; }
                    Err(e) => { note(&format!("reconnect failed: {e}")); retry = Some((Instant::now() + wait, (wait * 2).min(RETRY_MAX))); }
                }
                continue;
            }
        };
        if link.as_ref().is_some_and(|l| l.dead.is_set()) {
            link = None;
        }
        if link.is_none() {
            match open(host, &rp_path).await {
                Ok(l) => { link = Some(l); retry = None; }
                Err(e) => {
                    let _ = request.reply.send(Err(e));
                    continue;
                }
            }
        }
        let Some(l) = link.as_mut() else { continue };
        let result = match request.job {
            Job::Connect => Ok(()),
            Job::Touch { touching, x, y } => l.touch(touching, x, y).await,
            Job::Stroke(points) => l.stroke(&points).await,
            Job::Drag(points) => l.drag(&points).await,
            Job::Key { usage, down } => l.key(usage, down).await,
            Job::Button { page, usage, times } => l.button(page, usage, times).await,
            Job::Copy(text) => l.copy(&text).await,
        };
        let _ = request.reply.send(result);
    }
}

async fn open(host: IpAddr, rp_path: &str) -> Result<Link, String> {
    tokio::time::timeout(OPEN_TIMEOUT, Link::open(host, rp_path))
        .await
        .unwrap_or_else(|_| Err("timed out reaching the phone's services".into()))
}

unsafe fn cstr<'a>(p: *const c_char) -> Option<&'a str> {
    if p.is_null() { None } else { unsafe { CStr::from_ptr(p) }.to_str().ok() }
}

unsafe fn report<T>(result: Result<T, String>, err: *mut c_char, err_len: usize) -> i32 {
    match result {
        Ok(_) => 0,
        Err(text) => {
            if !err.is_null() && err_len > 0 {
                let n = text.len().min(err_len - 1);
                unsafe {
                    std::ptr::copy_nonoverlapping(text.as_ptr(), err as *mut u8, n);
                    *err.add(n) = 0;
                }
            }
            -1
        }
    }
}

/// Starts a session for the services at `host`; nothing connects until the first call.
/// Returns null on bad arguments.
///
/// # Safety
/// `host` and `pairing_path` are NUL-terminated. `ctx` stays valid until `sd_close` returns; the callback
/// is called on a background thread.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sd_open(
    host: *const c_char,
    pairing_path: *const c_char,
    ctx: *mut c_void,
    on_note: Option<NoteCallback>,
) -> *mut SdSession {
    let (Some(host), Some(path)) = (unsafe { cstr(host) }, unsafe { cstr(pairing_path) }) else {
        return std::ptr::null_mut();
    };
    let Ok(host) = host.parse::<IpAddr>() else { return std::ptr::null_mut() };
    let Ok(rt) = tokio::runtime::Builder::new_multi_thread().worker_threads(2).enable_all().build() else {
        return std::ptr::null_mut();
    };
    let ctx = Context(ctx);
    let note: Note = Arc::new(move |text: &str| {
        if let (Some(cb), Ok(text)) = (on_note, CString::new(text)) {
            let ctx = ctx;
            unsafe { cb(ctx.0, text.as_ptr()) }
        }
    });
    let (tx, rx) = mpsc::unbounded_channel();
    // idevice's service futures aren't Send, so the link lives on its own thread.
    let handle = rt.handle().clone();
    let path = path.to_string();
    let Ok(worker) = std::thread::Builder::new()
        .name("skydive-direct".into())
        .spawn(move || handle.block_on(serve(host, path, note, rx)))
    else {
        return std::ptr::null_mut();
    };
    Box::into_raw(Box::new(SdSession { rt, tx: Some(tx), worker: Some(worker) }))
}

/// Connects now. 0 on success, -1 with the reason in `err`.
///
/// # Safety
/// `s` comes from `sd_open`; `err` points to `err_len` writable bytes or is null. Blocks: never call on the
/// main thread.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sd_connect(s: *mut SdSession, err: *mut c_char, err_len: usize) -> i32 {
    let Some(s) = (unsafe { s.as_ref() }) else { return -1 };
    unsafe { report(s.call(Job::Connect), err, err_len) }
}

/// One touchscreen sample in the screen's 0-65535 space: down or moved while `touching`, else the lift.
///
/// # Safety
/// As `sd_connect`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sd_touch(s: *mut SdSession, touching: bool, x: u16, y: u16, err: *mut c_char, err_len: usize) -> i32 {
    let Some(s) = (unsafe { s.as_ref() }) else { return -1 };
    unsafe { report(s.call(Job::Touch { touching, x, y }), err, err_len) }
}

/// A whole stroke: down at the first point, through the others at their times, lifted at the last.
///
/// # Safety
/// As `sd_connect`; `points` holds `count` points.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sd_stroke(s: *mut SdSession, points: *const SdPoint, count: usize, err: *mut c_char, err_len: usize) -> i32 {
    let Some(s) = (unsafe { s.as_ref() }) else { return -1 };
    if points.is_null() || count == 0 {
        return unsafe { report::<()>(Err("no points".into()), err, err_len) };
    }
    let points = unsafe { std::slice::from_raw_parts(points, count) }.iter().map(|p| (p.x, p.y, p.at_ms)).collect();
    unsafe { report(s.call(Job::Stroke(points)), err, err_len) }
}

/// A stroke that doesn't lift: down at the first point, or moved there if the finger is down, and through the
/// others at their times. `sd_touch` with `touching` false lifts it.
///
/// # Safety
/// As `sd_connect`; `points` holds `count` points.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sd_drag(s: *mut SdSession, points: *const SdPoint, count: usize, err: *mut c_char, err_len: usize) -> i32 {
    let Some(s) = (unsafe { s.as_ref() }) else { return -1 };
    if points.is_null() || count == 0 {
        return unsafe { report::<()>(Err("no points".into()), err, err_len) };
    }
    let points = unsafe { std::slice::from_raw_parts(points, count) }.iter().map(|p| (p.x, p.y, p.at_ms)).collect();
    unsafe { report(s.call(Job::Drag(points)), err, err_len) }
}

/// A key on the HID keyboard page going down or up.
///
/// # Safety
/// As `sd_connect`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sd_key(s: *mut SdSession, usage: u16, down: bool, err: *mut c_char, err_len: usize) -> i32 {
    let Some(s) = (unsafe { s.as_ref() }) else { return -1 };
    unsafe { report(s.call(Job::Key { usage, down }), err, err_len) }
}

/// Presses and releases a hardware button (HID usage page and usage), `times` in a row.
///
/// # Safety
/// As `sd_connect`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sd_button(s: *mut SdSession, page: u16, usage: u16, times: u32, err: *mut c_char, err_len: usize) -> i32 {
    let Some(s) = (unsafe { s.as_ref() }) else { return -1 };
    unsafe { report(s.call(Job::Button { page, usage, times }), err, err_len) }
}

/// Puts `text` (UTF-8, NUL-terminated) on the phone's clipboard in place of what was there.
///
/// # Safety
/// `s` comes from `sd_open`; `text` is a valid C string; `err` is a buffer of `err_len` bytes or null.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sd_copy(s: *mut SdSession, text: *const c_char, err: *mut c_char, err_len: usize) -> i32 {
    let Some(s) = (unsafe { s.as_ref() }) else { return -1 };
    let Some(text) = (unsafe { cstr(text) }) else { return -1 };
    unsafe { report(s.call(Job::Copy(text.to_owned())), err, err_len) }
}

/// A control runner this app started, kept running by the connection held here.
pub struct SdRunner {
    stop: Option<oneshot::Sender<()>>,
    worker: Option<std::thread::JoinHandle<()>>,
}

/// Starts the control runner installed as `bundle_id`, from the phone itself, and returns once its test is
/// running. `env` is the runner's extra environment as `KEY=VALUE` lines. The runner lives until
/// `sd_runner_stop`. Null with the reason in `err` when it couldn't be started.
///
/// # Safety
/// The strings are NUL-terminated; `err` points to `err_len` writable bytes or is null. Blocks for up to a
/// minute: never call on the main thread.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sd_runner_start(
    host: *const c_char,
    pairing_path: *const c_char,
    bundle_id: *const c_char,
    env: *const c_char,
    ios_major: u8,
    err: *mut c_char,
    err_len: usize,
) -> *mut SdRunner {
    let result = (|| {
        let (Some(host), Some(path), Some(bundle_id)) = (unsafe { cstr(host) }, unsafe { cstr(pairing_path) }, unsafe { cstr(bundle_id) }) else {
            return Err("bad arguments".to_string());
        };
        let host = host.parse::<IpAddr>().map_err(|e| format!("host: {e}"))?;
        let (path, bundle_id) = (path.to_string(), bundle_id.to_string());
        let env = variables(unsafe { cstr(env) }.unwrap_or(""));
        let rt = tokio::runtime::Builder::new_current_thread().enable_all().build().map_err(|e| format!("runtime: {e}"))?;
        let (stop, stopped) = oneshot::channel();
        let (started, starting) = std::sync::mpsc::channel();
        // idevice's service futures aren't Send, so the runner's connection lives on its own thread.
        let worker = std::thread::Builder::new()
            .name("skydive-runner".into())
            .spawn(move || {
                rt.block_on(runner::serve(host, &path, &bundle_id, &env, ios_major, |result| { let _ = started.send(result); }, stopped));
            })
            .map_err(|e| format!("thread: {e}"))?;
        let mut runner = SdRunner { stop: Some(stop), worker: Some(worker) };
        match starting.recv_timeout(RUNNER_TIMEOUT) {
            Ok(Ok(())) => Ok(runner),
            Ok(Err(e)) => { runner.end(); Err(e) }
            Err(_) => { runner.end(); Err("timed out starting the control runner".into()) }
        }
    })();
    match result {
        Ok(runner) => Box::into_raw(Box::new(runner)),
        Err(e) => {
            unsafe { report::<()>(Err(e), err, err_len) };
            std::ptr::null_mut()
        }
    }
}

/// `KEY=VALUE` lines as pairs. A value may hold `=`; a line without one is left out.
fn variables(lines: &str) -> Vec<(String, String)> {
    lines.lines().filter_map(|line| line.split_once('=')).filter(|(key, _)| !key.is_empty()).map(|(k, v)| (k.to_string(), v.to_string())).collect()
}

impl SdRunner {
    fn end(&mut self) {
        if let Some(stop) = self.stop.take() {
            let _ = stop.send(());
        }
        if let Some(worker) = self.worker.take() {
            let _ = worker.join();
        }
    }
}

/// Lets go of a runner started with `sd_runner_start`: iOS ends it within half a minute if it still runs.
///
/// # Safety
/// `r` comes from `sd_runner_start` and isn't used again.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sd_runner_stop(r: *mut SdRunner) {
    if r.is_null() {
        return;
    }
    unsafe { Box::from_raw(r) }.end();
}

/// Closes the connection and frees the session. No callback runs after it returns.
///
/// # Safety
/// `s` comes from `sd_open` and isn't used again.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sd_close(s: *mut SdSession) {
    if s.is_null() {
        return;
    }
    let mut s = unsafe { Box::from_raw(s) };
    s.tx = None;
    if let Some(worker) = s.worker.take() {
        let _ = worker.join();
    }
    s.rt.shutdown_timeout(Duration::from_secs(1));
}

#[cfg(test)]
mod tests {
    use super::variables;

    #[test]
    fn runner_variables_are_read_line_by_line() {
        let pairs = variables("TOKEN=ab=cd\nPORT=6643\nnothing here\n=orphan\n");
        assert_eq!(pairs, vec![("TOKEN".to_string(), "ab=cd".to_string()), ("PORT".to_string(), "6643".to_string())]);
    }
}
