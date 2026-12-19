//! One connection to the phone's developer services: pairing, tunnel, and the input and screenshot services.
//!
//! The screen comes as screenshots, not from the display service's video stream: while that stream runs, iOS
//! silences the microphone for every app, and it refuses to start the stream while a microphone is in use.

use idevice::{
    ReadWrite, RsdService,
    core_device::{
        GENERAL_PASTEBOARD, ImageFormat, PasteboardServiceClient, ScreenCaptureServiceClient,
        hid::{ButtonState, IndigoHidClient, TOUCHSCREEN_STATE_CONTACT, TOUCHSCREEN_STATE_RELEASE, UniversalHidServiceClient},
    },
    remote_pairing::{RemotePairingClient, RpPairingFile, RpPairingSocket, connect_tls_psk_tunnel_native},
    rsd::RsdHandshake,
    tcp::{adapter::Adapter, handle::AdapterHandle},
};
use std::net::IpAddr;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;
use tokio::{net::TcpStream, sync::Notify, time::Instant};

/// Port of the RemotePairing service.
pub const RP_PORT: u16 = 49152;
/// Name the pairing was made under.
pub const RP_HOST: &str = "skydive";

/// Set once the link stops working; the owner then opens a new one.
#[derive(Default)]
pub struct Dead {
    flag: AtomicBool,
    pub notify: Notify,
}

impl Dead {
    pub fn set(&self) {
        if !self.flag.swap(true, Ordering::SeqCst) {
            self.notify.notify_one();
        }
    }

    pub fn is_set(&self) -> bool {
        self.flag.load(Ordering::SeqCst)
    }
}

pub struct Link {
    _pairing: RemotePairingClient<RpPairingSocket<TcpStream>>,
    adapter: AdapterHandle,
    handshake: RsdHandshake,
    touch: UniversalHidServiceClient<Box<dyn ReadWrite>>,
    buttons: IndigoHidClient<Box<dyn ReadWrite>>,
    screen: Option<Screen>,
    /// Opened the first time text is copied.
    clipboard: Option<PasteboardServiceClient<Box<dyn ReadWrite>>>,
    pub dead: Arc<Dead>,
}

/// A link's screenshot service. It can be taken out of the link, so that a picture, which takes most of a
/// second, is fetched beside touches and keys rather than ahead of them.
pub struct Screen {
    client: ScreenCaptureServiceClient<Box<dyn ReadWrite>>,
    dead: Arc<Dead>,
}

impl Screen {
    /// The screen as a PNG, the only format the service gives.
    pub async fn shot(&mut self) -> Result<Vec<u8>, String> {
        let result = match tokio::time::timeout(SHOT_TIMEOUT, self.client.take_screenshot(None, ImageFormat::Png)).await {
            Ok(Ok(png)) => return Ok(png),
            Ok(Err(e)) => format!("screenshot: {e:?}"),
            Err(_) => "screenshot: timed out".into(),
        };
        self.dead.set();
        Err(result)
    }

    /// Whether this is `link`'s own screenshot service, not one left over from a link since replaced.
    pub fn of(&self, link: &Link) -> bool {
        Arc::ptr_eq(&self.dead, &link.dead)
    }
}

impl Link {
    pub async fn open(host: IpAddr, rp_path: &str) -> Result<Self, String> {
        let mut file = RpPairingFile::read_from_file(rp_path).await.map_err(|e| format!("pairing file: {e:?}"))?;
        let stream = TcpStream::connect((host, RP_PORT)).await.map_err(|e| format!("pairing service: {e}"))?;
        let mut pairing = RemotePairingClient::new(RpPairingSocket::new(stream), RP_HOST);
        pairing.connect(&mut file, async || String::new()).await.map_err(|e| format!("pair verify: {e:?}"))?;
        let port = pairing.create_tcp_listener().await.map_err(|e| format!("tunnel listener: {e:?}"))?;
        let stream = TcpStream::connect((host, port)).await.map_err(|e| format!("tunnel port: {e}"))?;
        let tunnel = connect_tls_psk_tunnel_native(stream, pairing.encryption_key())
            .await
            .map_err(|e| format!("tunnel: {e:?}"))?;
        let client_ip: IpAddr = tunnel.info.client_address.parse().map_err(|e| format!("tunnel address: {e}"))?;
        let server_ip: IpAddr = tunnel.info.server_address.parse().map_err(|e| format!("tunnel address: {e}"))?;
        let (mtu, rsd_port) = (tunnel.info.mtu as usize, tunnel.info.server_rsd_port);
        let mut adapter = Adapter::new(Box::new(tunnel.into_inner()), client_ip, server_ip);
        adapter.set_mss(mtu.min(8192) - 60);
        let mut adapter = adapter.to_async_handle();
        let stream = adapter.connect(rsd_port).await.map_err(|e| format!("rsd: {e:?}"))?;
        let mut handshake = RsdHandshake::new(stream).await.map_err(|e| format!("rsd handshake: {e:?}"))?;

        let touch = UniversalHidServiceClient::connect_rsd(&mut adapter, &mut handshake)
            .await
            .map_err(|e| format!("touch service: {e:?}"))?;
        let buttons = IndigoHidClient::connect_rsd(&mut adapter, &mut handshake)
            .await
            .map_err(|e| format!("button service: {e:?}"))?;
        let screen = ScreenCaptureServiceClient::connect_rsd(&mut adapter, &mut handshake)
            .await
            .map_err(|e| format!("screenshot service: {e:?}"))?;
        let dead = Arc::new(Dead::default());
        let screen = Some(Screen { client: screen, dead: dead.clone() });
        Ok(Self { _pairing: pairing, adapter, handshake, touch, buttons, screen, clipboard: None, dead })
    }

    /// The screen as a PNG.
    pub async fn screenshot(&mut self) -> Result<Vec<u8>, String> {
        match self.screen.as_mut() {
            Some(screen) => screen.shot().await,
            None => Err("screenshot: one is already being taken".into()),
        }
    }

    pub fn take_screen(&mut self) -> Option<Screen> {
        self.screen.take()
    }

    pub fn give_screen(&mut self, screen: Screen) {
        self.screen = Some(screen);
    }

    /// One touchscreen sample: down or moved when `touching`, else the lift.
    pub async fn touch(&mut self, touching: bool, x: u16, y: u16) -> Result<(), String> {
        let state = if touching { TOUCHSCREEN_STATE_CONTACT } else { TOUCHSCREEN_STATE_RELEASE };
        self.touch.send_touchscreen(state, x, y, None).await.map_err(|e| self.lost(format!("touch: {e:?}")))
    }

    /// A finger put down at the first point, or moved there if it is down, and moved through the rest on
    /// time. It stays down, so what a long press brings up shows while it is held.
    pub async fn drag(&mut self, points: &[(u16, u16, u32)]) -> Result<(), String> {
        let start = Instant::now();
        for (x, y, at_ms) in filled(points) {
            tokio::time::sleep_until(start + Duration::from_millis(at_ms.into())).await;
            self.touch.send_touchscreen(TOUCHSCREEN_STATE_CONTACT, x, y, None).await.map_err(|e| self.lost(format!("touch: {e:?}")))?;
        }
        Ok(())
    }

    /// A finger put down at the first point, moved through the rest on time, and lifted at the last.
    pub async fn stroke(&mut self, points: &[(u16, u16, u32)]) -> Result<(), String> {
        let Some(&last) = points.last() else { return Ok(()) };
        self.drag(points).await?;
        self.touch.send_touchscreen(TOUCHSCREEN_STATE_RELEASE, last.0, last.1, None).await.map_err(|e| self.lost(format!("touch: {e:?}")))
    }

    /// A keyboard key (HID keyboard page usage) going down or up.
    pub async fn key(&mut self, usage: u16, down: bool) -> Result<(), String> {
        let state = if down { ButtonState::Down } else { ButtonState::Up };
        self.buttons.send_keyboard(usage.into(), state).await.map_err(|e| self.lost(format!("key: {e:?}")))
    }

    /// A hardware button pressed and let go, `times` in a row: two presses of Home open the app switcher.
    pub async fn button(&mut self, page: u16, usage: u16, times: u32) -> Result<(), String> {
        for press in 0..times.max(1) {
            if press > 0 {
                tokio::time::sleep(PRESS_GAP).await;
            }
            self.buttons.send_button(page.into(), usage.into(), ButtonState::Down).await.map_err(|e| self.lost(format!("button: {e:?}")))?;
            tokio::time::sleep(Duration::from_millis(50)).await;
            self.buttons.send_button(page.into(), usage.into(), ButtonState::Up).await.map_err(|e| self.lost(format!("button: {e:?}")))?;
        }
        Ok(())
    }

    /// Puts `text` on the phone's clipboard in place of what was there. Cmd+V then enters it, which is how text
    /// gets typed that a US keyboard has no keys for.
    pub async fn copy(&mut self, text: &str) -> Result<(), String> {
        let result = tokio::time::timeout(COPY_TIMEOUT, async {
            if self.clipboard.is_none() {
                let client = PasteboardServiceClient::connect_rsd(&mut self.adapter, &mut self.handshake)
                    .await
                    .map_err(|e| format!("clipboard service: {e:?}"))?;
                self.clipboard = Some(client);
            }
            let Some(clipboard) = self.clipboard.as_mut() else { return Err("clipboard service: not open".into()) };
            clipboard.set_text(text, GENERAL_PASTEBOARD).await.map_err(|e| format!("copy: {e:?}"))
        })
        .await
        .unwrap_or_else(|_| Err("copy: timed out".into()));
        // The rest of the link works without the clipboard, so only that is opened again.
        if result.is_err() {
            self.clipboard = None;
        }
        result
    }

    /// The names of the services the phone offers.
    pub fn services(&self) -> Vec<String> {
        let mut names: Vec<String> = self.handshake.services.keys().cloned().collect();
        names.sort();
        names
    }

    fn lost(&self, why: String) -> String {
        self.dead.set();
        why
    }
}

/// A finger reports its place this often while it moves.
const STEP_MS: u32 = 10;
/// Between presses of a button pressed more than once.
const PRESS_GAP: Duration = Duration::from_millis(120);
const SHOT_TIMEOUT: Duration = Duration::from_secs(10);
const COPY_TIMEOUT: Duration = Duration::from_secs(5);

/// The path with the points between its points filled in. A real screen reports a moving finger many times a
/// second, and the phone doesn't take a path of a few far-apart points for a swipe.
fn filled(points: &[(u16, u16, u32)]) -> Vec<(u16, u16, u32)> {
    let mut out: Vec<(u16, u16, u32)> = Vec::new();
    for &(x, y, at_ms) in points {
        if let Some(&(px, py, pt)) = out.last() {
            let span = at_ms.saturating_sub(pt);
            if (px, py) != (x, y) {
                for at in (STEP_MS..span).step_by(STEP_MS as usize) {
                    let t = f64::from(at) / f64::from(span);
                    let mid = |a: u16, b: u16| (f64::from(a) + (f64::from(b) - f64::from(a)) * t).round() as u16;
                    out.push((mid(px, x), mid(py, y), pt + at));
                }
            }
        }
        out.push((x, y, at_ms));
    }
    out
}

#[cfg(test)]
mod tests {
    use super::filled;

    #[test]
    fn a_move_is_filled_in_every_ten_ms() {
        let path = filled(&[(0, 100, 0), (300, 400, 30)]);
        assert_eq!(path, vec![(0, 100, 0), (100, 200, 10), (200, 300, 20), (300, 400, 30)]);
    }

    #[test]
    fn a_hold_and_a_tap_stay_as_they_are() {
        assert_eq!(filled(&[(5, 5, 0), (5, 5, 800)]), vec![(5, 5, 0), (5, 5, 800)]);
        assert_eq!(filled(&[(5, 5, 0)]), vec![(5, 5, 0)]);
        assert!(filled(&[]).is_empty());
    }

    #[test]
    fn close_points_and_backward_times_add_nothing() {
        assert_eq!(filled(&[(0, 0, 0), (9, 9, 10), (20, 20, 5)]), vec![(0, 0, 0), (9, 9, 10), (20, 20, 5)]);
    }

    #[test]
    fn a_move_down_the_screen_keeps_its_ends() {
        let path = filled(&[(65535, 65535, 0), (0, 0, 250)]);
        assert_eq!(path.first(), Some(&(65535, 65535, 0)));
        assert_eq!(path.last(), Some(&(0, 0, 250)));
        assert_eq!(path.len(), 26);
        assert!(path.windows(2).all(|w| w[0].2 < w[1].2 && w[0].0 > w[1].0));
    }
}
