//! Controls this iPhone through its own developer services, reached through a loopback VPN with a
//! RemotePairing file: touches, keys and buttons, over one connection kept for the session.

pub mod ddi;
pub mod files;
pub mod link;
pub mod pair;

use link::Link;
use std::ffi::{CStr, CString, c_char, c_void};
use std::net::IpAddr;
use std::path::PathBuf;
use std::sync::Arc;
use std::time::Duration;
use tokio::sync::{mpsc, oneshot, watch};
use tokio::time::Instant;

pub use link::RP_HOST;

const CALL_TIMEOUT: Duration = Duration::from_secs(30);
const RETRY_MAX: Duration = Duration::from_secs(10);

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
    Lift(Vec<(u16, u16, u32)>),
    Key { usage: u16, down: bool },
    Button { page: u16, usage: u16, times: u32 },
    Copy(String),
}

/// Why a request failed, and whether part of it may have reached the phone: then sending it again could
/// do that part twice.
struct Failed {
    why: String,
    partly: bool,
}

impl<T: Into<String>> From<T> for Failed {
    fn from(why: T) -> Self {
        Self { why: why.into(), partly: false }
    }
}

type Reply = oneshot::Sender<Result<(), Failed>>;

struct Request {
    job: Job,
    reply: Reply,
}

pub struct SdSession {
    rt: tokio::runtime::Runtime,
    tx: Option<mpsc::UnboundedSender<Request>>,
    worker: Option<std::thread::JoinHandle<()>>,
    /// Set to end the worker, and with it whatever it is waiting for.
    stop: watch::Sender<bool>,
}

/// Pointer the app hands in for its callbacks; the app keeps it alive until `sd_close` returns.
#[derive(Clone, Copy)]
struct Context(*mut c_void);
unsafe impl Send for Context {}
unsafe impl Sync for Context {}

type Note = Arc<dyn Fn(&str) + Send + Sync>;

impl SdSession {
    fn call(&self, job: Job) -> Result<(), Failed> {
        let tx = self.tx.as_ref().ok_or("closed")?;
        // Connecting may load the disk image, which takes longer than any other request.
        let limit = if matches!(job, Job::Connect) { link::OPEN_TIMEOUT * 2 + ddi::LOAD_TIMEOUT + Duration::from_secs(5) } else { CALL_TIMEOUT };
        let (reply, answer) = oneshot::channel();
        tx.send(Request { job, reply }).map_err(|_| "closed")?;
        self.rt.block_on(async {
            match tokio::time::timeout(limit, answer).await {
                Ok(Ok(result)) => result,
                Ok(Err(_)) => Err("closed".into()),
                // How far it got isn't known. Dropping `answer` tells the worker to give it up.
                Err(_) => Err(Failed { why: "timed out".into(), partly: true }),
            }
        })
    }
}

/// Serves requests in order over one link, and reopens the link when it drops.
async fn serve(host: IpAddr, port: u16, rp_path: String, disk_image: Option<PathBuf>, note: Note, mut rx: mpsc::UnboundedReceiver<Request>) {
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
                match Link::open(host, port, &rp_path, disk_image.as_deref()).await {
                    Ok(l) => { note("reconnected"); link = Some(l); retry = None; }
                    Err(e) => { note(&format!("reconnect failed: {e}")); retry = Some((Instant::now() + wait, (wait * 2).min(RETRY_MAX))); }
                }
                continue;
            }
        };
        let Request { job, mut reply } = request;
        // The caller stopped waiting: what it asked for must not run later.
        if reply.is_closed() {
            continue;
        }
        if link.as_ref().is_some_and(|l| l.dead.is_set()) {
            link = None;
        }
        if link.is_none() {
            match Link::open(host, port, &rp_path, disk_image.as_deref()).await {
                Ok(l) => { link = Some(l); retry = None; }
                Err(e) => {
                    let _ = reply.send(Err(e.into()));
                    continue;
                }
            }
        }
        let Some(l) = link.as_mut() else { continue };
        let before = l.sent;
        let work = async {
            match job {
                Job::Connect => Ok(()),
                Job::Touch { touching, x, y } => l.touch(touching, x, y).await,
                Job::Stroke(points) => l.stroke(&points).await,
                Job::Drag(points) => l.drag(&points).await,
                Job::Lift(points) => l.lift(&points).await,
                Job::Key { usage, down } => l.key(usage, down).await,
                Job::Button { page, usage, times } => l.button(page, usage, times).await,
                Job::Copy(text) => l.copy(&text).await,
            }
        };
        let result = tokio::select! {
            r = work => Some(r),
            _ = reply.closed() => None,
        };
        let Some(result) = result else {
            // Given up partway: the rest must not run, and the link is in no known state.
            link = None;
            continue;
        };
        let partly = l.sent != before;
        let _ = reply.send(result.map_err(|why| Failed { why, partly }));
    }
}


unsafe fn cstr<'a>(p: *const c_char) -> Option<&'a str> {
    if p.is_null() { None } else { unsafe { CStr::from_ptr(p) }.to_str().ok() }
}

/// 0, or the reason in `err` with -1, or with -2 when part of the request may have reached the phone.
unsafe fn report<T>(result: Result<T, Failed>, err: *mut c_char, err_len: usize) -> i32 {
    match result {
        Ok(_) => 0,
        Err(Failed { why: text, partly }) => {
            if !err.is_null() && err_len > 0 {
                let n = text.len().min(err_len - 1);
                unsafe {
                    std::ptr::copy_nonoverlapping(text.as_ptr(), err as *mut u8, n);
                    *err.add(n) = 0;
                }
            }
            if partly { -2 } else { -1 }
        }
    }
}

/// Starts a session for the services at `host`; nothing connects until the first call.
/// Returns null on bad arguments.
///
/// `port` is the pairing service's, or 0 for the usual one.
///
/// `disk_image` is the folder of the downloaded developer disk image, loaded when the phone has none; it may
/// be null.
///
/// # Safety
/// `host` and `pairing_path` are NUL-terminated, and `disk_image` too unless null. `ctx` stays valid until
/// `sd_close` returns; the callback is called on a background thread.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sd_open(
    host: *const c_char,
    port: u16,
    pairing_path: *const c_char,
    disk_image: *const c_char,
    ctx: *mut c_void,
    on_note: Option<NoteCallback>,
) -> *mut SdSession {
    let (Some(host), Some(path)) = (unsafe { cstr(host) }, unsafe { cstr(pairing_path) }) else {
        return std::ptr::null_mut();
    };
    let Ok(host) = host.parse::<IpAddr>() else { return std::ptr::null_mut() };
    let port = if port == 0 { link::RP_PORT } else { port };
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
    let (stop, mut stopped) = watch::channel(false);
    // idevice's service futures aren't Send, so the link lives on its own thread.
    let handle = rt.handle().clone();
    let path = path.to_string();
    let disk_image = unsafe { cstr(disk_image) }.map(PathBuf::from);
    let Ok(worker) = std::thread::Builder::new()
        .name("skydive-direct".into())
        .spawn(move || {
            handle.block_on(async {
                tokio::select! {
                    _ = serve(host, port, path, disk_image, note, rx) => {}
                    _ = stopped.wait_for(|s| *s) => {}
                }
            })
        })
    else {
        return std::ptr::null_mut();
    };
    Box::into_raw(Box::new(SdSession { rt, tx: Some(tx), worker: Some(worker), stop }))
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
/// others at their times. `sd_lift` ends it.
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

/// Ends a held press: the finger that is down moves through the points at their times and lifts at the
/// last. With no finger down only the lift is sent, so it never presses.
///
/// # Safety
/// As `sd_connect`; `points` holds `count` points.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sd_lift(s: *mut SdSession, points: *const SdPoint, count: usize, err: *mut c_char, err_len: usize) -> i32 {
    let Some(s) = (unsafe { s.as_ref() }) else { return -1 };
    if points.is_null() || count == 0 {
        return unsafe { report::<()>(Err("no points".into()), err, err_len) };
    }
    let points = unsafe { std::slice::from_raw_parts(points, count) }.iter().map(|p| (p.x, p.y, p.at_ms)).collect();
    unsafe { report(s.call(Job::Lift(points)), err, err_len) }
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

/// Ends the connection now: a call that waits, as for the disk image to load, fails, and so do later ones.
///
/// # Safety
/// `s` comes from `sd_open` and isn't closed yet. May be called while another thread is in one of the calls above.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sd_cancel(s: *const SdSession) {
    if let Some(s) = unsafe { s.as_ref() } {
        s.stop.send_replace(true);
    }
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
    s.stop.send_replace(true);
    if let Some(worker) = s.worker.take() {
        let _ = worker.join();
    }
    s.rt.shutdown_timeout(Duration::from_secs(1));
}

#[cfg(test)]
mod tests {
    use super::*;
    use idevice::remote_pairing::RpPairingFile;

    #[test]
    fn a_cancel_ends_a_connect_that_waits() {
        // Takes the connection and never answers.
        let phone = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let path = std::env::temp_dir().join(format!("sd-cancel-{}.plist", std::process::id()));
        std::fs::write(&path, RpPairingFile::generate("test").to_bytes()).unwrap();
        let file = CString::new(path.to_str().unwrap()).unwrap();
        let port = phone.local_addr().unwrap().port();
        let s = unsafe { sd_open(c"127.0.0.1".as_ptr(), port, file.as_ptr(), std::ptr::null(), std::ptr::null_mut(), None) };
        let shared = s as usize;
        let connect = std::thread::spawn(move || {
            let mut err = [0; 64];
            let code = unsafe { sd_connect(shared as *mut SdSession, err.as_mut_ptr(), err.len()) };
            (code, unsafe { CStr::from_ptr(err.as_ptr()) }.to_str().unwrap().to_owned())
        });
        let _link = phone.accept().unwrap();
        assert!(!connect.is_finished());
        let at = std::time::Instant::now();
        unsafe { sd_cancel(s) };
        assert_eq!(connect.join().unwrap(), (-1, "closed".to_owned()));
        unsafe { sd_close(s) };
        assert!(at.elapsed() < Duration::from_secs(5));
        std::fs::remove_file(path).unwrap();
    }
}
