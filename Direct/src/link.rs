//! One connection to the phone's developer services: pairing, tunnel, screen stream and input services.

use crate::{frames::Pictures, media};
use idevice::{
    ReadWrite, RsdService,
    core_device::{
        DisplayServiceClient,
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
use tokio::{net::TcpStream, sync::Notify, task::JoinHandle, time::Instant};

/// Port of the RemotePairing service.
pub const RP_PORT: u16 = 49152;
/// Name the pairing was made under.
pub const RP_HOST: &str = "skydive";
/// Touches only count a little after the screen stream starts.
const SETTLE: Duration = Duration::from_millis(500);

pub type FrameSink = Arc<dyn Fn(&[u8]) + Send + Sync>;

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
    _adapter: AdapterHandle,
    display: DisplayServiceClient<Box<dyn ReadWrite>>,
    touch: UniversalHidServiceClient<Box<dyn ReadWrite>>,
    buttons: IndigoHidClient<Box<dyn ReadWrite>>,
    readers: Vec<JoinHandle<()>>,
    ready_at: Instant,
    pub dead: Arc<Dead>,
}

impl Link {
    pub async fn open(host: IpAddr, rp_path: &str, sink: FrameSink) -> Result<Self, String> {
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

        let media = media::start_screen_media_stream(&mut adapter, &mut handshake, 1).await?;
        let ready_at = Instant::now() + SETTLE;
        let touch = UniversalHidServiceClient::connect_rsd(&mut adapter, &mut handshake)
            .await
            .map_err(|e| format!("touch service: {e:?}"))?;
        let buttons = IndigoHidClient::connect_rsd(&mut adapter, &mut handshake)
            .await
            .map_err(|e| format!("button service: {e:?}"))?;

        let dead = Arc::new(Dead::default());
        // Both sockets queue without limit, so both are read for as long as the link lives.
        let (audio, video) = (media.audio_udp, media.video_udp);
        let audio_dead = dead.clone();
        let video_dead = dead.clone();
        let readers = vec![
            tokio::spawn(async move {
                while audio.recv().await.is_ok() {}
                audio_dead.set();
            }),
            tokio::spawn(async move {
                let mut pictures = Pictures::default();
                while let Ok(datagram) = video.recv().await {
                    if let Some(picture) = pictures.push(&datagram.data) {
                        sink(&picture);
                    }
                }
                video_dead.set();
            }),
        ];
        Ok(Self {
            _pairing: pairing,
            _adapter: adapter,
            display: media.client,
            touch,
            buttons,
            readers,
            ready_at,
            dead,
        })
    }

    async fn settled(&self) {
        tokio::time::sleep_until(self.ready_at).await;
    }

    /// One touchscreen sample: down or moved when `touching`, else the lift.
    pub async fn touch(&mut self, touching: bool, x: u16, y: u16) -> Result<(), String> {
        self.settled().await;
        let state = if touching { TOUCHSCREEN_STATE_CONTACT } else { TOUCHSCREEN_STATE_RELEASE };
        self.touch.send_touchscreen(state, x, y, None).await.map_err(|e| self.lost(format!("touch: {e:?}")))
    }

    /// A finger put down at the first point, moved through the rest on time, and lifted at the last.
    pub async fn stroke(&mut self, points: &[(u16, u16, u32)]) -> Result<(), String> {
        let Some(&last) = points.last() else { return Ok(()) };
        self.settled().await;
        let start = Instant::now();
        for &(x, y, at_ms) in points {
            tokio::time::sleep_until(start + Duration::from_millis(at_ms.into())).await;
            self.touch.send_touchscreen(TOUCHSCREEN_STATE_CONTACT, x, y, None).await.map_err(|e| self.lost(format!("touch: {e:?}")))?;
        }
        self.touch.send_touchscreen(TOUCHSCREEN_STATE_RELEASE, last.0, last.1, None).await.map_err(|e| self.lost(format!("touch: {e:?}")))
    }

    /// A keyboard key (HID keyboard page usage) going down or up.
    pub async fn key(&mut self, usage: u16, down: bool) -> Result<(), String> {
        self.settled().await;
        let state = if down { ButtonState::Down } else { ButtonState::Up };
        self.buttons.send_keyboard(usage.into(), state).await.map_err(|e| self.lost(format!("key: {e:?}")))
    }

    /// A hardware button pressed and let go.
    pub async fn button(&mut self, page: u16, usage: u16) -> Result<(), String> {
        self.settled().await;
        self.buttons.send_button(page.into(), usage.into(), ButtonState::Down).await.map_err(|e| self.lost(format!("button: {e:?}")))?;
        tokio::time::sleep(Duration::from_millis(50)).await;
        self.buttons.send_button(page.into(), usage.into(), ButtonState::Up).await.map_err(|e| self.lost(format!("button: {e:?}")))
    }

    fn lost(&self, why: String) -> String {
        self.dead.set();
        why
    }

    pub async fn close(mut self) {
        let _ = tokio::time::timeout(Duration::from_secs(2), self.display.stop_media_stream()).await;
        for reader in &self.readers {
            reader.abort();
        }
    }
}

impl Drop for Link {
    fn drop(&mut self) {
        for reader in &self.readers {
            reader.abort();
        }
    }
}
