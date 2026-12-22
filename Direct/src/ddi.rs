//! Loads the developer disk image, which holds the services the phone is controlled through. Xcode loads it
//! when the phone is plugged in. The app loads it itself when it's missing.
//! The app downloads the files (DiskImage.swift); Apple signs each load for this phone.

use crate::files::OneByOne;
use crate::link::Tunnel;
use idevice::{
    RsdService,
    cryptexd::{Cryptex1Assets, install_ddi},
    mobile_image_mounter::ImageMounter,
    tss::select_cryptex_build_identity,
};
use std::path::Path;
use std::time::Duration;

/// The service touches, keys and buttons go to. It comes with the disk image.
pub const INPUT_SERVICE: &str = "com.apple.coredevice.hid.indigo";

/// Loading takes Apple's signature and an upload of about 20 MB.
pub const LOAD_TIMEOUT: Duration = Duration::from_secs(60);

/// Loads the image in `dir`: from iOS 26.4 a cryptex, with `Image.dmg.cryptex_info` and `Image.dmg.root_hash`
/// beside it, before that a personalized image. Then waits until the phone lists its services.
pub async fn load(tunnel: &mut Tunnel, dir: &Path) -> Result<(), String> {
    let read = |name: &str| std::fs::read(dir.join(name)).map_err(|e| format!("disk image {name}: {e}"));
    let manifest = read("BuildManifest.plist")?;
    let image = read("Image.dmg")?;
    let trustcache = read("Image.dmg.trustcache")?;
    if dir.join("Image.dmg.cryptex_info").exists() {
        let parsed: plist::Dictionary = plist::from_bytes(&manifest).map_err(|e| format!("disk image manifest: {e}"))?;
        let identity = select_cryptex_build_identity(&parsed).map_err(|e| format!("disk image manifest: {e:?}"))?.clone();
        let assets = Cryptex1Assets::from_parts(image, trustcache, read("Image.dmg.cryptex_info")?, read("Image.dmg.root_hash")?, identity);
        install_ddi(&mut OneByOne(&mut tunnel.adapter), &mut tunnel.handshake, &assets).await.map_err(|e| format!("disk image: {e:?}"))?;
    } else {
        let chip = tunnel
            .handshake
            .properties
            .get("UniqueChipID")
            .and_then(|v| v.as_unsigned_integer())
            .ok_or("disk image: the phone gave no chip id")?;
        let mut mounter = ImageMounter::connect_rsd(&mut tunnel.adapter, &mut tunnel.handshake)
            .await
            .map_err(|e| format!("image mounter: {e:?}"))?;
        mounter
            .mount_personalized_rsd(&mut tunnel.adapter, &mut tunnel.handshake, image, trustcache, &manifest, None, chip)
            .await
            .map_err(|e| format!("disk image: {e:?}"))?;
    }
    // The phone lists the image's services a moment after it loads.
    for _ in 0..20 {
        tunnel.rediscover().await?;
        if tunnel.handshake.services.contains_key(INPUT_SERVICE) {
            return Ok(());
        }
        tokio::time::sleep(Duration::from_millis(250)).await;
    }
    Err("disk image loaded, but the phone lists no input service".into())
}
