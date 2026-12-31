use wireless_daemon::{ts_eprintln as eprintln, verbose_log};
#[cfg(not(target_os = "nto"))]
use wireless_daemon::control::UnavailableAuth;
#[cfg(all(target_os = "nto", not(feature = "native-api-lab")))]
use wireless_daemon::mfi::{MfiChip, SharedCertCache, qnx::QnxBus};
#[cfg(not(unix))]
use wireless_daemon::receiver_control::LoopbackReceiverControl;
#[cfg(unix)]
use wireless_daemon::si_control::ConfiguredReceiverControl;
#[cfg(target_os = "nto")]
use wireless_daemon::{net_diag, wifi_ie};
#[cfg(not(target_os = "nto"))]
use wireless_daemon::serve_stream_with_tunnel_server;
use wireless_daemon::{
    control::Config, iap_tunnel::TUNNEL_ADDR, receiver_control::ReceiverWorker,
};
use std::net::TcpListener;
#[cfg(target_os = "nto")]
use std::sync::{
    Arc,
    atomic::{AtomicBool, Ordering},
};
use std::time::{Duration, Instant};

#[cfg(target_os = "nto")]
struct WifiIeGuard {
    bt_mac: [u8; 6],
    device_id: [u8; 6],
    active: Arc<AtomicBool>,
    bss_ready: Arc<AtomicBool>,
    monitor: Option<std::thread::JoinHandle<()>>,
}

#[cfg(target_os = "nto")]
impl WifiIeGuard {
    /// `wifi_session_busy`: a Wi-Fi CarPlay or Android Auto session is up, so the
    /// monitor must not run uaputl (re-applying after a uap0 driver reload waits).
    fn start(
        bt_mac: [u8; 6],
        device_id: [u8; 6],
        standby: Arc<AtomicBool>,
        standby_wake_epoch: Arc<std::sync::atomic::AtomicU32>,
        carplay_streaming: Arc<AtomicBool>,
        wifi_session_busy: impl Fn() -> bool + Send + 'static,
    ) -> std::io::Result<Self> {
        let (started, applied_internet, initial_snapshot) =
            match wifi_ie::install_on_qnx_with_state(bt_mac, device_id, Some(&standby), Some(&standby_wake_epoch), &wifi_session_busy) {
                Ok(state) => state,
                Err(error) => {
                    let _ = wifi_ie::remove_on_qnx(bt_mac, device_id);
                    return Err(std::io::Error::other(error));
                }
            };
        let active = Arc::new(AtomicBool::new(true));
        let bss_ready = Arc::new(AtomicBool::new(started));
        let monitor_active = Arc::clone(&active);
        let monitor_bss = Arc::clone(&bss_ready);
        let monitor = match std::thread::Builder::new()
            .name("mhi2q-wifi-ie".into())
            .spawn(move || {
                struct FailOpenOnExit<'a>(&'a AtomicBool, bool);
                impl Drop for FailOpenOnExit<'_> {
                    fn drop(&mut self) {
                        if self.1 {
                            self.0.store(true, Ordering::Release);
                        }
                    }
                }
                let mut guard = FailOpenOnExit(&monitor_bss, true);
                match wifi_ie::monitor_on_qnx_with_signals(
                    bt_mac,
                    device_id,
                    &monitor_active,
                    Some(&monitor_bss),
                    applied_internet,
                    initial_snapshot,
                    Some(&standby),
                    Some(&standby_wake_epoch),
                    &carplay_streaming,
                    &wifi_session_busy,
                ) {
                    Ok(()) => {
                        // Clean shutdown requested via monitor_active=false.
                        guard.1 = false;
                    }
                    Err(error) => {
                        eprintln!("[wifi-ie] monitor stopped: {error}");
                        // Guard fails monitor_bss open on error or panic so reconnect never freezes.
                    }
                }
            }) {
            Ok(monitor) => monitor,
            Err(error) => {
                let _ = wifi_ie::remove_on_qnx(bt_mac, device_id);
                return Err(error);
            }
        };
        if net_diag::diag_enabled(std::env::var("CP_NET_DIAG").ok().as_deref()) {
            let diag_active = Arc::clone(&active);
            if let Err(error) = std::thread::Builder::new()
                .name("mhi2q-net-diag".into())
                .spawn(move || net_diag::monitor_on_qnx(&diag_active))
            {
                eprintln!("[wifi-net] net_diag thread skipped: {error}");
            }
        }
        Ok(Self {
            bt_mac,
            device_id,
            active,
            bss_ready,
            monitor: Some(monitor),
        })
    }
}

#[cfg(target_os = "nto")]
impl Drop for WifiIeGuard {
    fn drop(&mut self) {
        self.active.store(false, Ordering::Release);
        if let Some(monitor) = self.monitor.take() {
            if monitor.join().is_err() {
                eprintln!("[wifi-ie] monitor panicked");
            }
        }
        match wifi_ie::remove_on_qnx(self.bt_mac, self.device_id) {
            Ok(()) => {}
            Err(error) => eprintln!("[wifi-ie] cleanup error: {error}"),
        }
    }
}

/// `wireless-daemon --si-forget-aa <phone>...`: remove wireless Android Auto phones from
/// SI's device list (the aa_cleanup mod). A phone is its SI key (`aa:` + the address in
/// Blue SDK byte order, as the daemon logs it) or its Bluetooth address as the phone shows
/// it. Runs beside the daemon; prints one line per phone.
#[cfg(unix)]
fn si_forget_aa(phones: Vec<String>) -> std::io::Result<()> {
    if phones.is_empty() {
        return Err(std::io::Error::new(
            std::io::ErrorKind::InvalidInput,
            "usage: wireless-daemon --si-forget-aa <aa:XX:XX:XX:XX:XX:XX | XX:XX:XX:XX:XX:XX>...",
        ));
    }
    let socket = std::env::var("CP_SI_CONTROL")
        .ok()
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| "/tmp/carplay_si_control.sock".to_string());
    let client = wireless_daemon::si_control::SiGalClient::new(socket.into())?;
    let mut failed = 0;
    for phone in phones {
        let key = match wireless_daemon::aa_wireless::si_key_for_phone(&phone) {
            Some(key) => key,
            None => {
                println!("skipped {phone}: not an aa: key or Bluetooth address");
                failed += 1;
                continue;
            }
        };
        match client.forget(&key, "Android Auto") {
            Ok(device) => println!("removed {key} from SI (device {device})"),
            Err(error) => {
                println!("FAILED to remove {key}: {error}");
                failed += 1;
            }
        }
    }
    if failed > 0 {
        return Err(std::io::Error::other(format!("{failed} phone(s) not removed")));
    }
    Ok(())
}

fn main() -> std::io::Result<()> {
    let argument = std::env::args().nth(1);
    #[cfg(target_os = "nto")]
    if argument.as_deref() == Some("--clear-ie") {
        let bt = std::env::var("CP_BT_MAC").map_err(std::io::Error::other)?;
        let device_id = std::env::var("CP_DEVICE_ID").map_err(std::io::Error::other)?;
        return wifi_ie::remove_on_qnx(
            wifi_ie::parse_mac(&bt).map_err(std::io::Error::other)?,
            wifi_ie::parse_mac(&device_id).map_err(std::io::Error::other)?,
        )
        .map_err(std::io::Error::other);
    }
    if argument.as_deref() == Some("--check-config") {
        let config = Config::from_env().map_err(std::io::Error::other)?;
        #[cfg(unix)]
        let _ = ConfiguredReceiverControl::from_env(config.airplay_port)?;
        #[cfg(target_os = "nto")]
        {
            #[cfg(not(feature = "native-api-lab"))]
            QnxBus::from_env().map_err(std::io::Error::other)?;
            wifi_ie::monitor_seconds_from_env().map_err(std::io::Error::other)?;
            wifi_ie::parse_mac(&config.device_id).map_err(std::io::Error::other)?;
            wifi_ie::WifiIeConfig::from_env().map_err(std::io::Error::other)?;
        }
        #[cfg(not(target_os = "nto"))]
        let _ = config;
        return Ok(());
    }
    #[cfg(unix)]
    if argument.as_deref() == Some("--si-forget-aa") {
        return si_forget_aa(std::env::args().skip(2).collect());
    }
    if argument.is_some() {
        return Err(std::io::Error::new(
            std::io::ErrorKind::InvalidInput,
            "unknown daemon argument",
        ));
    }
    let config = Config::from_env().map_err(std::io::Error::other)?;
    #[cfg(target_os = "nto")]
    wifi_ie::monitor_seconds_from_env().map_err(std::io::Error::other)?;
    #[cfg(unix)]
    let receiver_control = ConfiguredReceiverControl::from_env(config.airplay_port)?;
    #[cfg(not(unix))]
    let receiver_control = LoopbackReceiverControl::new(config.airplay_port)?;
    #[cfg(all(target_os = "nto", not(feature = "native-api-lab")))]
    let (mfi_bus, mfi_cert_cache) = (
        QnxBus::from_env().map_err(std::io::Error::other)?,
        SharedCertCache::default(),
    );
    #[cfg(unix)]
    let aa_si_client = receiver_control.gal_client();
    let receiver = ReceiverWorker::new(receiver_control);
    wireless_daemon::settings_client::start(receiver.policy_sender());
    #[cfg(unix)]
    let aa_bridge_res = wireless_daemon::aa_wireless::AaTcpBridge::start_with_si(
        wireless_daemon::aa_wireless::shared_last_peer(),
        aa_si_client,
    );
    #[cfg(not(unix))]
    let aa_bridge_res = wireless_daemon::aa_wireless::AaTcpBridge::start(
        wireless_daemon::aa_wireless::shared_last_peer(),
    );
    let _aa_bridge = match aa_bridge_res {
        Ok(b) => Some(b),
        Err(error) => {
            eprintln!("[aa-wireless] TCP bridge unavailable (continuing with CarPlay only): {error}");
            None
        }
    };
    // Reserve the transport before advertising wireless CarPlay. If another
    // daemon owns the port, startup fails without leaving a fresh Wi-Fi IE.
    let listener = TcpListener::bind("127.0.0.1:57342")?;
    let _ = listener.set_nonblocking(true);
    verbose_log!("[bridge] listening on 127.0.0.1:57342");
    let tunnel_listener = match TcpListener::bind(TUNNEL_ADDR) {
        Ok(l) => {
            let _ = l.set_nonblocking(true);
            verbose_log!("[iap-tunnel] listening on {TUNNEL_ADDR}");
            Some(l)
        }
        Err(error) => {
            eprintln!("[iap-tunnel] bind {TUNNEL_ADDR} failed (continuing without Wi-Fi iAPChannel): {error}");
            None
        }
    };
    let daemon_start = Instant::now();
    let policy_path = std::path::PathBuf::from(
        std::env::var("CARPLAY_SI_POLICY_PATH")
            .unwrap_or_else(|_| "/mnt/persist/carplay/wireless_policy.conf".into()),
    );
    #[cfg(all(target_os = "nto", not(feature = "native-api-lab")))]
    let mut tunnel = wireless_daemon::iap_tunnel::TunnelServer::<MfiChip<QnxBus>>::default();
    #[cfg(all(target_os = "nto", feature = "native-api-lab"))]
    let mut tunnel = wireless_daemon::iap_tunnel::TunnelServer::<wireless_daemon::native_api_mfi::NativeApiMfi>::default();
    #[cfg(not(target_os = "nto"))]
    let mut tunnel = wireless_daemon::iap_tunnel::TunnelServer::<UnavailableAuth>::default();
    // Keep Wi-Fi IE + WMM/TX power tuning daemon-lifetime (once per process, never
    // torn down and re-applied mid-stream when btstack reconnects after iAP2 link dead).
    // Only a uap0 driver reload, which wipes both, re-applies them, and only once no
    // Wi-Fi CarPlay or Android Auto session is up (wifi_ie::UapReloadWatch).
    #[cfg(target_os = "nto")]
    let mut wifi_ie_guard: Option<WifiIeGuard> = None;
    loop {
        let mut stream = match listener.accept() {
            Ok((stream, _)) => {
                let _ = stream.set_nonblocking(false);
                stream
            }
            Err(error) if error.kind() == std::io::ErrorKind::WouldBlock => {
                // Keep Wi-Fi iAPChannel tunnel alive even while no BT graft is connected!
                let now_ms = daemon_start.elapsed().as_millis() as u64;
                #[cfg(all(target_os = "nto", not(feature = "native-api-lab")))]
                let mut auth_factory = || MfiChip::with_shared_cache(mfi_bus.clone(), mfi_cert_cache.clone());
                #[cfg(all(target_os = "nto", feature = "native-api-lab"))]
                let mut auth_factory = || wireless_daemon::native_api_mfi::NativeApiMfi;
                #[cfg(not(target_os = "nto"))]
                let mut auth_factory = || UnavailableAuth;
                tunnel.poll(tunnel_listener.as_ref(), now_ms, &config, &mut auth_factory, &receiver);
                while let Some((key, name)) = receiver.try_renamed_peer() {
                    wireless_daemon::save_peer_name(&policy_path, &key, &name);
                }
                while let Some(key) = receiver.try_forgotten_peer() {
                    verbose_log!("[wireless] forgetting peer while idle: {key}");
                    wireless_daemon::remove_peer_name(&policy_path, &key);
                }
                while receiver.try_wake() {}
                while let Some((gen_id, frame)) = receiver.try_outgoing() {
                    let _ = tunnel.send_control(gen_id, frame, now_ms);
                }
                std::thread::sleep(Duration::from_millis(20));
                continue;
            }
            Err(error) => {
                eprintln!("[bridge] accept error: {error}");
                if error.kind() != std::io::ErrorKind::Interrupted {
                    std::thread::sleep(Duration::from_millis(50));
                }
                continue;
            }
        };
        let _ = stream.set_nodelay(true);
        if let Err(error) = stream
            .set_read_timeout(Some(Duration::from_millis(20)))
            .and_then(|()| stream.set_write_timeout(Some(Duration::from_secs(2))))
        {
            eprintln!("[bridge] stream timeout setup failed: {error}");
            continue;
        }
        #[cfg(target_os = "nto")]
        if wifi_ie_guard.is_none() {
            #[cfg(not(feature = "native-api-lab"))]
            if !(config.ip_address == "127.0.0.1"
                && std::env::var("MHI2Q_PHONE_QEMU_FACTORY_FIXTURE").as_deref() == Ok("1"))
            {
                wireless_daemon::verify_wireless_ap(&config)?;
            }
            let device_id =
                wifi_ie::parse_mac(&config.device_id).map_err(std::io::Error::other)?;
            let media_active = receiver.media_active_flag();
            let carplay_streaming = Arc::clone(&media_active);
            let tunnel_present = tunnel.presence_flag();
            let wifi_session_busy = move || {
                media_active.load(Ordering::Acquire)
                    || tunnel_present.load(Ordering::Acquire)
                    || wireless_daemon::aa_wireless::is_aa_session_active()
            };
            wifi_ie_guard = Some(WifiIeGuard::start(config.bt_mac, device_id, receiver.standby_flag(), receiver.standby_wake_epoch_flag(), carplay_streaming, wifi_session_busy)?);
        }
        #[cfg(all(target_os = "nto", not(feature = "native-api-lab")))]
        let auth_factory = || MfiChip::with_shared_cache(mfi_bus.clone(), mfi_cert_cache.clone());
        #[cfg(all(target_os = "nto", feature = "native-api-lab"))]
        let auth_factory = || wireless_daemon::native_api_mfi::NativeApiMfi;
        #[cfg(target_os = "nto")]
        let result = wireless_daemon::serve_stream_with_tunnel_and_bss(
            &mut stream,
            || daemon_start.elapsed().as_millis() as u64,
            &config,
            auth_factory,
            &receiver,
            tunnel_listener.as_ref(),
            &mut tunnel,
            wifi_ie_guard.as_ref().map(|guard| guard.bss_ready.as_ref()),
        );
        #[cfg(not(target_os = "nto"))]
        let result = serve_stream_with_tunnel_server(
            &mut stream,
            || daemon_start.elapsed().as_millis() as u64,
            &config,
            || UnavailableAuth,
            &receiver,
            tunnel_listener.as_ref(),
            &mut tunnel,
        );
        let reset_err = receiver.reset().err();
        let peer_err = receiver.set_peer(None).err();
        if let Some(error) = reset_err {
            return Err(error);
        }
        if let Some(error) = peer_err {
            return Err(error);
        }
        if let Err(error) = result {
            eprintln!("[bridge] session ended: {error}");
        }
    }
}
