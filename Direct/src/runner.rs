//! Starts the control runner from the phone itself, the way Xcode does from a Mac: a UI-test bundle launched
//! through the phone's own test service. iOS ends a runner about half a minute after whoever started it
//! goes away, so the connection is held for as long as the runner is wanted.

use crate::link::Tunnel;
use idevice::{
    IdeviceError, RsdService,
    services::{
        dvt::xctest::{TestConfig, XCUITestService, connect_testmanagerd_over_rsd, listener::XCUITestListener},
        installation_proxy::InstallationProxyClient,
    },
};
use plist::{Dictionary, Value};
use std::net::IpAddr;
use tokio::sync::oneshot;

struct Started {
    tx: Option<oneshot::Sender<()>>,
}

impl XCUITestListener for Started {
    async fn test_case_did_start(&mut self, _class: &str, _method: &str) -> Result<(), IdeviceError> {
        if let Some(tx) = self.tx.take() {
            let _ = tx.send(());
        }
        Ok(())
    }
}

/// Launches the installed runner `bundle_id` with `env`, calls `started` once its test is running or with why
/// it isn't, and then keeps it running until `stop` fires or the runner ends. `stop` ends it at any point,
/// also while it is still starting.
pub async fn serve(
    host: IpAddr,
    rp_path: &str,
    bundle_id: &str,
    env: &[(String, String)],
    ios_major: u8,
    started: impl FnOnce(Result<(), String>),
    stop: oneshot::Receiver<()>,
) {
    tokio::select! {
        _ = hold(host, rp_path, bundle_id, env, ios_major, started) => {}
        _ = stop => {}
    }
}

/// Starts the runner and stays with it until it ends. Dropping this lets go of the runner.
async fn hold(
    host: IpAddr,
    rp_path: &str,
    bundle_id: &str,
    env: &[(String, String)],
    ios_major: u8,
    started: impl FnOnce(Result<(), String>),
) {
    let mut tunnel = match Tunnel::open(host, rp_path).await {
        Ok(tunnel) => tunnel,
        Err(e) => return started(Err(e)),
    };
    let prepared = async {
        let mut apps = InstallationProxyClient::connect_rsd(&mut tunnel.adapter, &mut tunnel.handshake)
            .await
            .map_err(|e| format!("app list: {e:?}"))?;
        let mut config = TestConfig::from_installation_proxy(&mut apps, bundle_id, None).await.map_err(|e| match e {
            IdeviceError::AppNotInstalled => "the control runner isn't installed on this iPhone".to_string(),
            e => format!("runner lookup: {e:?}"),
        })?;
        drop(apps);
        let mut vars = Dictionary::new();
        for (key, value) in env {
            vars.insert(key.clone(), Value::String(value.clone()));
        }
        config.runner_env = Some(vars);
        let connections = connect_testmanagerd_over_rsd(&mut tunnel.adapter, &tunnel.handshake)
            .await
            .map_err(|e| format!("test service: {e:?}"))?;
        Ok::<_, String>((config, connections))
    }
    .await;
    let (config, connections) = match prepared {
        Ok(ready) => ready,
        Err(e) => return started(Err(e)),
    };

    let (tx, running) = oneshot::channel();
    let mut listener = Started { tx: Some(tx) };
    let run = XCUITestService::run_connected(connections, config, &mut listener, ios_major, None);
    tokio::pin!(run);
    tokio::select! {
        ended = &mut run => {
            return started(Err(match ended {
                Ok(()) => "the control runner stopped as soon as it started".into(),
                Err(e) => format!("runner start: {e:?}"),
            }));
        }
        _ = running => started(Ok(())),
    }
    let _ = run.await;
}
