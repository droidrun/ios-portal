// Adapted from idevice-tools (MIT, Copyright 2026 Jackson Coxson; see LICENSE-idevice.txt).
//
// Starts a CoreDevice screen media stream over the displayservice. Touches count only while one runs.

use idevice::{
    ReadWrite, RsdService,
    core_device::{
        CallInfoBlob, DisplayServiceClient, build_screen_audio_offer, build_screen_video_offer,
        build_start_audio_parameters, build_start_video_parameters,
    },
    rsd::RsdHandshake,
    tcp::handle::{AdapterHandle, UdpSocketHandle},
};

/// What the controller supports (not the device's mask); Device Hub sends 140 for screen sharing.
const CLIENT_SUPPORTED_FEATURES: u64 = 140;

pub struct ScreenMediaStream {
    pub client: DisplayServiceClient<Box<dyn ReadWrite>>,
    pub audio_udp: UdpSocketHandle,
    pub video_udp: UdpSocketHandle,
}

/// Starts audio first, which sets up the screen-sharing session, then video on the same session, as Device Hub does.
pub async fn start_screen_media_stream(
    adapter: &mut AdapterHandle,
    handshake: &mut RsdHandshake,
    display_id: i64,
) -> Result<ScreenMediaStream, String> {
    let mut client = DisplayServiceClient::connect_rsd(adapter, handshake)
        .await
        .map_err(|e| format!("display service: {e:?}"))?;
    let audio_udp = adapter.bind_udp(0).await.map_err(|e| format!("bind audio: {e:?}"))?;
    let video_udp = adapter.bind_udp(0).await.map_err(|e| format!("bind video: {e:?}"))?;
    let receiver_ip = adapter.host_ip().to_string();
    let sender_ip = adapter.peer_ip().to_string();

    // These values mirror a Device Hub offer the device accepted.
    let call_info = CallInfoBlob {
        call_id: 0,
        client_version: 1,
        device_type: "Mac17,7".into(),
        framework_version: "2205.3.1".into(),
        os_version: "25F71".into(),
        device_name: None,
        audio_device_uid: None,
    };
    let client_session_id = uuid::Uuid::new_v4();

    let audio_call_id = uuid::Uuid::new_v4().to_string().to_uppercase();
    let audio_offer =
        build_screen_audio_offer(&audio_call_id, &call_info).map_err(|e| format!("audio offer: {e:?}"))?;
    let audio_params = build_start_audio_parameters(
        &receiver_ip,
        audio_udp.local_port(),
        &sender_ip,
        50000,
        audio_offer,
        CLIENT_SUPPORTED_FEATURES,
        client_session_id,
    );
    client.start_media_stream(audio_params).await.map_err(|e| format!("start audio: {e:?}"))?;

    let call_id = uuid::Uuid::new_v4().to_string().to_uppercase();
    let our_ssrc = uuid::Uuid::new_v4().as_u128() as u32;
    let offer = build_screen_video_offer(&call_id, &call_info, our_ssrc).map_err(|e| format!("video offer: {e:?}"))?;
    let params = build_start_video_parameters(
        &receiver_ip,
        video_udp.local_port(),
        &sender_ip,
        50001,
        offer,
        CLIENT_SUPPORTED_FEATURES,
        display_id,
        client_session_id,
    );
    client.start_media_stream(params).await.map_err(|e| format!("start video: {e:?}"))?;
    Ok(ScreenMediaStream { client, audio_udp, video_udp })
}
