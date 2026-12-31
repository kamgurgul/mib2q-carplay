//! Disposable QEMU probe for the QNX custom-IE install and restore path.
#[cfg(target_os = "nto")]
fn check_bss_backoff() {
    use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
    use std::time::{Duration, Instant};
    use wireless_daemon::wifi_ie;

    const BSS: &str = "sys_cfg_bss_status\n";
    let trace = || std::fs::read_to_string("/tmp/wifi_ie_trace").unwrap_or_default();
    let wait = |seconds, condition: &dyn Fn() -> bool| {
        let deadline = Instant::now() + Duration::from_secs(seconds);
        while !condition() {
            assert!(Instant::now() < deadline, "timeout, trace: {}", trace());
            std::thread::sleep(Duration::from_millis(50));
        }
    };
    // Two failed status queries, a failed settle recheck, then a failed idle retry.
    std::fs::write("/tmp/wifi_ie_replies", "!!.!!").unwrap();
    let active = AtomicBool::new(true);
    let ready = AtomicBool::new(false);
    let media = AtomicBool::new(false);
    let wake = AtomicU32::new(0);
    std::thread::scope(|scope| {
        let monitor = scope.spawn(|| {
            wifi_ie::monitor_on_qnx_with_signals(
                [0, 1, 2, 3, 4, 5], [6, 7, 8, 9, 10, 11], &active, Some(&ready), false,
                wifi_ie::capture_passive_uap_snapshot(None, Some(&wake)),
                None, Some(&wake), Some(&media),
            )
        });
        wait(10, &|| ready.load(Ordering::Acquire));
        assert_eq!(trace(), BSS.repeat(4));
        // Even opt-in BSS and IE polling must stay silent for the entire pause.
        let start = Instant::now();
        wait(40, &|| trace() != BSS.repeat(4));
        assert!(start.elapsed() >= Duration::from_secs(29));
        assert_eq!(trace(), BSS.repeat(5));
        assert!(ready.load(Ordering::Acquire));
        std::thread::sleep(Duration::from_secs(6));
        assert_eq!(trace(), BSS.repeat(5), "retry burst");

        // A wake during streaming must defer recovery until media goes idle.
        media.store(true, Ordering::Release);
        wake.fetch_add(1, Ordering::Release);
        std::thread::sleep(Duration::from_secs(6));
        assert_eq!(trace(), BSS.repeat(5));
        media.store(false, Ordering::Release);
        wait(10, &|| trace().contains("sys_cfg_tx_power"));
        media.store(true, Ordering::Release);
        std::thread::sleep(Duration::from_secs(6));
        let commands = trace();
        assert!(commands.starts_with(&BSS.repeat(7)), "{commands}");
        assert!(commands.contains("aggrpriotbl\naddbapara\n"), "{commands}");
        assert!(commands.ends_with("sys_cfg_tx_power\n"), "{commands}");
        assert!(ready.load(Ordering::Acquire));

        // Now fail IE restoration after each successful pair of BSS checks.
        // The previous success must reset the backoff. Recover on the timer alone.
        std::fs::write("/tmp/wifi_ie_replies", "..!".repeat(3)).unwrap();
        wake.fetch_add(1, Ordering::Release);
        media.store(false, Ordering::Release);
        wait(6, &|| !ready.load(Ordering::Acquire));
        wait(15, &|| ready.load(Ordering::Acquire));
        let failed = commands + &format!("{BSS}{BSS}sys_cfg_custom_ie\n").repeat(3);
        assert_eq!(trace(), failed);
        let start = Instant::now();
        wait(40, &|| trace() != failed);
        assert!(start.elapsed() >= Duration::from_secs(29));
        wait(8, &|| trace()[failed.len()..].contains("sys_cfg_tx_power"));
        active.store(false, Ordering::Release);
        monitor.join().unwrap().unwrap();
        assert!(ready.load(Ordering::Acquire));
    });
    eprintln!("[wifi-ie-qemu] BSS backoff and idle recovery=ok");
}

#[cfg(target_os = "nto")]
fn main() {
    use wireless_daemon::wifi_ie;
    use std::sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    };
    use std::time::Duration;

    let bt_mac = [0, 1, 2, 3, 4, 5];
    let ap_mac = [6, 7, 8, 9, 10, 11];
    if std::env::var_os("MHI2Q_QEMU_BSS_ERRORS").is_some() {
        return check_bss_backoff();
    }
    if std::env::var_os("MHI2Q_QEMU_UAPUTL_HANG").is_some() {
        let marker = std::path::Path::new("/tmp/carplay_wifi_control.pending");
        let pending = marker.exists();
        let start = std::time::Instant::now();
        let error = wifi_ie::install_on_qnx(bt_mac, ap_mac).unwrap_err();
        assert!(error.starts_with("wifi control stopped:"), "{error}");
        assert!(marker.exists());
        assert!(start.elapsed() < Duration::from_secs(if pending { 1 } else { 5 }));
        assert!(
            wifi_ie::remove_on_qnx(bt_mac, ap_mac)
                .unwrap_err()
                .starts_with("wifi control stopped:")
        );
        eprintln!(
            "[wifi-ie-qemu] {}=ok",
            if pending {
                "quarantine across generation"
            } else {
                "timeout and no retry"
            }
        );
        return;
    }
    wifi_ie::install_on_qnx(bt_mac, ap_mac).expect("initial custom IE install");
    eprintln!("[wifi-ie-qemu] initial=ok");
    let active = Arc::new(AtomicBool::new(true));
    let monitor_active = Arc::clone(&active);
    let monitor = std::thread::spawn(move || {
        wifi_ie::monitor_on_qnx(bt_mac, ap_mac, &monitor_active).expect("custom IE monitor");
    });
    std::thread::sleep(Duration::from_secs(12));
    let binary = std::env::var("CP_UAPUTL").expect("fake uaputl path");
    let text = wifi_ie::run_uaputl_command(&binary, &["--stats"]).expect("fake uaputl stats");
    eprintln!("[wifi-ie-qemu] {}", text.trim());
    assert!(text.contains("sets=2 clears=0 queries="));
    eprintln!("[wifi-ie-qemu] restore=ok");
    active.store(false, Ordering::Release);
    monitor.join().expect("custom IE monitor join");
    wifi_ie::remove_on_qnx(bt_mac, ap_mac).expect("remove owned custom IE");
    let text = wifi_ie::run_uaputl_command(&binary, &["--stats"]).expect("fake uaputl stats");
    eprintln!("[wifi-ie-qemu] after removal {}", text.trim());
    assert!(text.contains("sets=2 clears=1 queries="));
    assert!(text.contains("present=0"));
    eprintln!("[wifi-ie-qemu] removal=ok");
}

#[cfg(not(target_os = "nto"))]
fn main() {
    panic!("the Wi-Fi IE QEMU probe requires QNX");
}
