//! Pairs this iPhone with the app on the phone itself, from iOS 27: the app waits as a computer the phone can
//! pair with, and the user picks it in Settings → Privacy & Security → Developer Mode and types the code it
//! shows. The result is the same pairing file a Mac makes (scripts/pair.sh).

use crate::{Context, Failed, NoteCallback, cstr, report};
use idevice::remote_pairing::{PairableHost, PairableHostInfo, RpPairingFile, RpPairingSocket};
use std::ffi::{CString, c_char, c_void};
use std::io::Write;
use std::net::Ipv6Addr;
use std::os::unix::fs::OpenOptionsExt;
use std::sync::Mutex;
use tokio::net::TcpListener;
use tokio::sync::Notify;

/// iOS lists the app as a computer, so it gives a Mac model.
const MODEL: &str = "Mac17,7";

pub struct SdPairing {
    rt: tokio::runtime::Runtime,
    listener: Mutex<Option<std::net::TcpListener>>,
    file: Mutex<Option<RpPairingFile>>,
    host: PairableHostInfo,
    port: u16,
    service: CString,
    txt: CString,
    stop: Notify,
}

impl SdPairing {
    fn new(name: &str, identity: &str) -> Result<Self, String> {
        let rt = tokio::runtime::Builder::new_current_thread().enable_all().build().map_err(|e| e.to_string())?;
        // Both IPv4 and IPv6: the phone may reach its own address over either.
        let listener = std::net::TcpListener::bind((Ipv6Addr::UNSPECIFIED, 0)).map_err(|e| format!("listen: {e}"))?;
        let port = listener.local_addr().map_err(|e| e.to_string())?.port();
        let file = RpPairingFile::generate(identity);
        let host = PairableHostInfo::generate(name, MODEL);
        let txt = host.mdns_txt_records(&file.identifier).iter().map(|(k, v)| format!("{k}={v}\n")).collect::<String>();
        Ok(Self {
            rt,
            listener: Mutex::new(Some(listener)),
            service: CString::new(file.identifier.clone()).map_err(|e| e.to_string())?,
            file: Mutex::new(Some(file)),
            host,
            port,
            txt: CString::new(txt).map_err(|e| e.to_string())?,
            stop: Notify::new(),
        })
    }

    async fn serve(&self, out: &str, show: &dyn Fn(&str), failed: &dyn Fn(&str)) -> Result<(), Failed> {
        let listener = self.listener.lock().unwrap().take().ok_or("already used")?;
        let mut file = self.file.lock().unwrap().take().ok_or("already used")?;
        listener.set_nonblocking(true).map_err(|e| format!("listen: {e}"))?;
        let listener = TcpListener::from_std(listener).map_err(|e| format!("listen: {e}"))?;
        loop {
            let (stream, peer) = listener.accept().await.map_err(|e| format!("accept: {e}"))?;
            // Only this phone pairs here: it reaches the app from its own address.
            let local = stream.local_addr().map_err(|e| format!("accept: {e}"))?;
            if peer.ip().to_canonical() != local.ip().to_canonical() {
                continue;
            }
            let mut host = PairableHost::new(RpPairingSocket::new_device(stream), self.host.clone());
            match host
                .accept(&mut file, |code| {
                    show(&code);
                    std::future::ready(())
                })
                .await
            {
                Ok(_) => break,
                // A cancelled or mistyped try: the user can tap Pair again.
                Err(e) => failed(&format!("{e:?}")),
            }
        }
        save(&file, out).map_err(|e| Failed::from(format!("save: {e}")))
    }
}

/// Writes the file readable only by the app, replacing an older one only once it is complete.
fn save(file: &RpPairingFile, out: &str) -> std::io::Result<()> {
    let tmp = format!("{out}.new");
    let mut f = std::fs::OpenOptions::new().write(true).create(true).truncate(true).mode(0o600).open(&tmp)?;
    f.write_all(&file.to_bytes())?;
    f.sync_all()?;
    std::fs::rename(&tmp, out)
}

/// Gets ready to pair: listens on a free port the app then advertises over Bonjour
/// (`_remotepairing-pairable-host._tcp`) under `sd_pair_service` with `sd_pair_txt`. `name` is what Settings
/// shows; `identity` names the pairing, as scripts/pair.sh does. Null on failure.
///
/// # Safety
/// Both are NUL-terminated.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sd_pair_new(name: *const c_char, identity: *const c_char) -> *mut SdPairing {
    let (Some(name), Some(identity)) = (unsafe { cstr(name) }, unsafe { cstr(identity) }) else {
        return std::ptr::null_mut();
    };
    SdPairing::new(name, identity).map_or(std::ptr::null_mut(), |p| Box::into_raw(Box::new(p)))
}

/// # Safety
/// `p` comes from `sd_pair_new`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sd_pair_port(p: *const SdPairing) -> u16 {
    unsafe { p.as_ref() }.map_or(0, |p| p.port)
}

/// The Bonjour service name. Valid until `sd_pair_free`.
///
/// # Safety
/// `p` comes from `sd_pair_new`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sd_pair_service(p: *const SdPairing) -> *const c_char {
    unsafe { p.as_ref() }.map_or(std::ptr::null(), |p| p.service.as_ptr())
}

/// The Bonjour TXT record, one `key=value` per line. Valid until `sd_pair_free`.
///
/// # Safety
/// `p` comes from `sd_pair_new`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sd_pair_txt(p: *const SdPairing) -> *const c_char {
    unsafe { p.as_ref() }.map_or(std::ptr::null(), |p| p.txt.as_ptr())
}

/// Waits until the phone pairs, then saves the pairing file at `out_path`. Each try calls `on_code` with the
/// code to type in Settings, and a try that fails calls `on_failed` with why. 0 once paired, -1 with the
/// reason in `err`, also after `sd_pair_cancel`.
///
/// # Safety
/// `p` comes from `sd_pair_new` and is waited on once. `out_path` is NUL-terminated; `ctx` stays valid until
/// this returns; `err` points to `err_len` writable bytes or is null. Blocks: never call on the main thread.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sd_pair_wait(
    p: *const SdPairing,
    out_path: *const c_char,
    ctx: *mut c_void,
    on_code: Option<NoteCallback>,
    on_failed: Option<NoteCallback>,
    err: *mut c_char,
    err_len: usize,
) -> i32 {
    let (Some(p), Some(out)) = (unsafe { p.as_ref() }, unsafe { cstr(out_path) }) else { return -1 };
    let ctx = Context(ctx);
    let call = move |cb: Option<NoteCallback>, text: &str| {
        if let (Some(cb), Ok(text)) = (cb, CString::new(text)) {
            unsafe { cb(ctx.0, text.as_ptr()) }
        }
    };
    let show = |code: &str| call(on_code, code);
    let failed = |why: &str| call(on_failed, why);
    let result = p.rt.block_on(async {
        tokio::select! {
            r = p.serve(out, &show, &failed) => r,
            _ = p.stop.notified() => Err(Failed::from("cancelled")),
        }
    });
    unsafe { report(result, err, err_len) }
}

/// Makes `sd_pair_wait` return. Any thread.
///
/// # Safety
/// `p` comes from `sd_pair_new` and isn't freed yet.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sd_pair_cancel(p: *const SdPairing) {
    if let Some(p) = unsafe { p.as_ref() } {
        p.stop.notify_one();
    }
}

/// # Safety
/// `p` comes from `sd_pair_new`, and `sd_pair_wait` isn't running on it.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sd_pair_free(p: *mut SdPairing) {
    if !p.is_null() {
        drop(unsafe { Box::from_raw(p) });
    }
}
