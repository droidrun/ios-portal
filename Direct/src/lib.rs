//! Controls this iPhone through its own iOS 27 developer services, reached through a loopback VPN with a
//! RemotePairing file: touches, keys, buttons and screenshots, over one connection kept for the session.

pub mod link;

use link::Link;
use std::ffi::{CStr, CString, c_char, c_void};
use std::net::IpAddr;
use std::sync::Arc;
use std::time::Duration;
use tokio::sync::{mpsc, oneshot};
use tokio::time::Instant;

pub use link::{RP_HOST, RP_PORT};

const OPEN_TIMEOUT: Duration = Duration::from_secs(20);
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
    Screenshot,
    Touch { touching: bool, x: u16, y: u16 },
    Stroke(Vec<(u16, u16, u32)>),
    Key { usage: u16, down: bool },
    Button { page: u16, usage: u16 },
}

struct Request {
    job: Job,
    reply: oneshot::Sender<Result<Vec<u8>, String>>,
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
    fn call(&self, job: Job) -> Result<Vec<u8>, String> {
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
            Job::Connect => Ok(Vec::new()),
            Job::Screenshot => l.screenshot().await,
            Job::Touch { touching, x, y } => l.touch(touching, x, y).await.map(|_| Vec::new()),
            Job::Stroke(points) => l.stroke(&points).await.map(|_| Vec::new()),
            Job::Key { usage, down } => l.key(usage, down).await.map(|_| Vec::new()),
            Job::Button { page, usage } => l.button(page, usage).await.map(|_| Vec::new()),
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

/// Takes a picture of the screen as a JPEG. On success `*image` and `*len` hold it; give it back with `sd_free`.
///
/// # Safety
/// As `sd_connect`; `image` and `len` are writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sd_screenshot(s: *mut SdSession, image: *mut *mut u8, len: *mut usize, err: *mut c_char, err_len: usize) -> i32 {
    let Some(s) = (unsafe { s.as_ref() }) else { return -1 };
    if image.is_null() || len.is_null() {
        return -1;
    }
    match s.call(Job::Screenshot) {
        Ok(bytes) => {
            let boxed = bytes.into_boxed_slice();
            unsafe {
                *len = boxed.len();
                *image = Box::into_raw(boxed) as *mut u8;
            }
            0
        }
        Err(e) => unsafe { report::<()>(Err(e), err, err_len) },
    }
}

/// Frees a picture from `sd_screenshot`.
///
/// # Safety
/// `image` and `len` are exactly what `sd_screenshot` returned, once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sd_free(image: *mut u8, len: usize) {
    if !image.is_null() {
        drop(unsafe { Box::from_raw(std::ptr::slice_from_raw_parts_mut(image, len)) });
    }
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

/// A key on the HID keyboard page going down or up.
///
/// # Safety
/// As `sd_connect`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sd_key(s: *mut SdSession, usage: u16, down: bool, err: *mut c_char, err_len: usize) -> i32 {
    let Some(s) = (unsafe { s.as_ref() }) else { return -1 };
    unsafe { report(s.call(Job::Key { usage, down }), err, err_len) }
}

/// Presses and releases a hardware button (HID usage page and usage).
///
/// # Safety
/// As `sd_connect`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sd_button(s: *mut SdSession, page: u16, usage: u16, err: *mut c_char, err_len: usize) -> i32 {
    let Some(s) = (unsafe { s.as_ref() }) else { return -1 };
    unsafe { report(s.call(Job::Button { page, usage }), err, err_len) }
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
