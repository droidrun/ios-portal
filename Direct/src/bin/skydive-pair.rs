//! Makes the RemotePairing file Skydive uses to control the phone, over USB from a Mac.
//! The phone asks to trust this computer; the file is written owner-only and never printed.

use idevice::{
    IdeviceService, RemoteXpcClient,
    core_device_proxy::CoreDeviceProxy,
    remote_pairing::{RemotePairingClient, RpPairingFile},
    rsd::RsdHandshake,
    usbmuxd::{UsbmuxdAddr, UsbmuxdConnection},
};
use std::os::unix::fs::PermissionsExt;

const TUNNEL_SERVICE: &str = "com.apple.internal.dt.coredevice.untrusted.tunnelservice";

async fn pair(udid: &str, app: &str, out: &str) -> Result<(), String> {
    let mut usbmuxd = UsbmuxdConnection::default().await.map_err(|e| format!("usbmuxd: {e:?}"))?;
    let device = usbmuxd.get_device(udid).await.map_err(|e| format!("no device {udid} over USB: {e:?}"))?;
    let provider = device.to_provider(UsbmuxdAddr::default(), skydive_direct::RP_HOST);
    let proxy = CoreDeviceProxy::connect(&provider).await.map_err(|e| format!("core device proxy: {e:?}"))?;
    let rsd_port = proxy.tunnel_info().server_rsd_port;
    let mut adapter = proxy.create_software_tunnel().map_err(|e| format!("tunnel: {e:?}"))?.to_async_handle();
    let stream = adapter.connect(rsd_port).await.map_err(|e| format!("rsd: {e:?}"))?;
    let handshake = RsdHandshake::new(stream).await.map_err(|e| format!("rsd handshake: {e:?}"))?;
    let port = handshake.services.get(TUNNEL_SERVICE).ok_or("the phone has no RemotePairing tunnel service")?.port;
    let stream = adapter.connect(port).await.map_err(|e| format!("tunnel service: {e:?}"))?;
    let mut xpc = RemoteXpcClient::new(stream).await.map_err(|e| format!("xpc: {e:?}"))?;
    xpc.do_handshake().await.map_err(|e| format!("xpc handshake: {e:?}"))?;
    let _ = xpc.recv_root().await;
    // The phone keeps one pairing per identity: each app gets its own, so pairing one leaves the others working.
    let mut file = RpPairingFile::generate(&format!("{} {app}", skydive_direct::RP_HOST));
    let mut client = RemotePairingClient::new(xpc, skydive_direct::RP_HOST);
    eprintln!("Unlock the phone and tap Trust when it asks.");
    client.connect(&mut file, async || "000000".to_string()).await.map_err(|e| format!("pairing: {e:?}"))?;
    std::fs::write(out, file.to_bytes()).map_err(|e| format!("save: {e}"))?;
    std::fs::set_permissions(out, std::fs::Permissions::from_mode(0o600)).map_err(|e| format!("save: {e}"))
}

#[tokio::main]
async fn main() {
    let args: Vec<String> = std::env::args().collect();
    let [_, udid, app, out] = args.as_slice() else {
        eprintln!("usage: skydive-pair <udid> <app id> <output file>");
        std::process::exit(2);
    };
    match pair(udid, app, out).await {
        Ok(()) => eprintln!("Paired."),
        Err(e) => {
            eprintln!("{e}");
            std::process::exit(1);
        }
    }
}
