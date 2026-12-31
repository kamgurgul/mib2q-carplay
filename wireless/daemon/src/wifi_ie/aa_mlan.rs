//! #133: based on luka-dev/mib2q-carplay-rgi b5e182af and ac7310e5. One owner
//! covers wireless CarPlay and wireless Android Auto, so the two never fight.
//! The SD8787 client and hotspot share a radio. Suppress client scans only when
//! the client is positively disconnected. Never configure the hotspot here.

use std::path::Path;
#[cfg(target_os = "nto")]
use std::sync::atomic::{AtomicBool, Ordering};

// GEM writes an opt-out. Recheck it during projection so switching OFF also
// restores a parked client. Leave the client alone if the setting is unreadable.
fn parking_enabled(opt_out: &Path) -> bool {
    matches!(opt_out.try_exists(), Ok(false))
}

// Leave the client up while Car Wi-Fi Internet is on: it can carry that uplink.
#[cfg(any(test, target_os = "nto"))]
fn park_wanted(
    aa_streaming: bool,
    carplay_streaming: bool,
    enabled: impl FnOnce() -> bool,
    car_internet: impl FnOnce() -> bool,
) -> bool {
    (aa_streaming || carplay_streaming) && enabled() && !car_internet()
}

#[derive(Debug, PartialEq, Eq)]
enum Client {
    Idle,
    Down,
    Busy,
}

fn client_state(output: &str) -> Option<Client> {
    let header = output
        .trim_start()
        .lines()
        .next()?
        .strip_prefix("mlan0: flags=")?;
    let flags = header.split_once('<')?.1.split_once('>')?.0;
    if flags.is_empty() {
        return None;
    }
    if !flags.split(',').any(|flag| flag == "UP") {
        return Some(Client::Down);
    }
    let idle = output
        .lines()
        .any(|line| line.trim() == "status: no network")
        && output.lines().any(|line| line.trim() == "ssid \"\"")
        && crate::net_diag::parse_ifconfig_inet(output).is_none();
    Some(if idle { Client::Idle } else { Client::Busy })
}

struct Parking<'a> {
    marker: &'a Path,
    owned: bool,
    inspected: bool,
    up_ticks: u8,
    down_ticks: u8,
    restore_delay: u8,
}

impl<'a> Parking<'a> {
    fn new(marker: &'a Path) -> Self {
        Self {
            marker,
            owned: marker.is_file(),
            inspected: false,
            up_ticks: 0,
            down_ticks: 0,
            restore_delay: 12,
        }
    }

    // wanted returns None during standby/shutdown, true to park, false to restore.
    // One inspection per stable stream. A driver reset or short standby must
    // invalidate the inspection without losing our obligation to restore.
    fn tick(
        &mut self,
        steady: bool,
        wanted: impl Fn() -> Option<bool>,
        mut run: impl FnMut(&[&str]) -> Result<String, String>,
    ) -> Result<(), String> {
        let Some(park) = wanted().filter(|_| steady) else {
            self.inspected = false;
            self.up_ticks = 0;
            self.down_ticks = 0;
            return Ok(());
        };
        // 500 ms monitor ticks. Wait out setup and short reconnects.
        if park {
            self.down_ticks = 0;
            self.restore_delay = 12;
            if self.inspected {
                return Ok(());
            }
            self.up_ticks += 1;
            if self.up_ticks < 4 {
                return Ok(());
            }
            self.up_ticks = 0;
            self.inspected = true;
        } else {
            self.inspected = false;
            self.up_ticks = 0;
            if !self.owned {
                return Ok(());
            }
            self.down_ticks += 1;
            if self.down_ticks < self.restore_delay {
                return Ok(());
            }
            self.down_ticks = 0;
        }
        let result = self.apply(park, &wanted, &mut run);
        match result {
            Err(error) if error.starts_with(super::CONTROL_STOPPED) => Err(error),
            Err(error) => {
                if !park {
                    self.restore_delay = 60; // retry after 30 seconds
                }
                eprintln!("[aa-wifi] mlan0: {error}");
                Ok(())
            }
            Ok(()) => Ok(()),
        }
    }

    fn apply(
        &mut self,
        park: bool,
        wanted: impl Fn() -> Option<bool>,
        mut run: impl FnMut(&[&str]) -> Result<String, String>,
    ) -> Result<(), String> {
        let state = client_state(&run(&["mlan0"])?).ok_or("unknown mlan0 flags")?;
        if wanted() != Some(park) {
            self.inspected = false;
            return Ok(());
        }
        if park && state == Client::Down {
            return Ok(());
        }
        if !park || state == Client::Busy {
            if state == Client::Down && self.owned {
                run(&["mlan0", "up"])?;
                eprintln!("[aa-wifi] restored mlan0");
            } else if park {
                eprintln!("[aa-wifi] mlan0 in use or unknown, leaving it up");
            }
            if self.owned {
                std::fs::remove_file(self.marker).map_err(|e| e.to_string())?;
                self.owned = false;
            }
            self.restore_delay = 12;
            return Ok(());
        }
        // Save ownership before the change so another daemon generation can
        // restore it after a crash. Never claim an interface already down.
        if !self.owned {
            std::fs::File::create_new(self.marker).map_err(|e| e.to_string())?;
            self.owned = true;
        }
        run(&["mlan0", "down"])?;
        eprintln!("[aa-wifi] parked idle mlan0 during wireless projection");
        Ok(())
    }
}

#[cfg(target_os = "nto")]
pub(super) struct Monitor<'a> {
    standby: Option<&'a AtomicBool>,
    carplay_streaming: &'a AtomicBool,
    parking: Parking<'static>,
    stopped: bool,
}

#[cfg(target_os = "nto")]
fn ifconfig(args: &[&str]) -> Result<String, String> {
    let binary = [
        "/usr/sbin/ifconfig",
        "/sbin/ifconfig",
        "/armle/sbin/ifconfig",
        "/proc/boot/ifconfig",
    ]
    .into_iter()
    .find(|path| Path::new(path).exists())
    .ok_or("ifconfig unavailable")?;
    super::run_wifi_control(binary, args, |_, errno, _| {
        format!("ifconfig failed ({errno})")
    })
}

#[cfg(target_os = "nto")]
impl<'a> Monitor<'a> {
    pub(super) fn new(
        standby: Option<&'a AtomicBool>,
        carplay_streaming: &'a AtomicBool,
    ) -> Self {
        Self {
            standby,
            carplay_streaming,
            parking: Parking::new(Path::new("/tmp/aa_mlan0_parked")),
            stopped: false,
        }
    }

    pub(super) fn tick(&mut self, steady: bool, active: &AtomicBool) -> Result<(), String> {
        let standby = self.standby;
        let carplay = self.carplay_streaming;
        let wanted = || {
            if !active.load(Ordering::Acquire) || standby.is_some_and(|s| s.load(Ordering::Acquire))
            {
                return None;
            }
            Some(park_wanted(
                crate::aa_wireless::AA_RELAY_ACTIVE.load(Ordering::Acquire),
                carplay.load(Ordering::Acquire),
                || parking_enabled(Path::new("/mnt/app/root/aa_wireless.park_mlan0_off")),
                super::current_wifi_internet_setting,
            ))
        };
        let result = self.parking.tick(steady, wanted, ifconfig);
        self.stopped = result.is_err();
        result
    }
}

#[cfg(target_os = "nto")]
impl Drop for Monitor<'_> {
    fn drop(&mut self) {
        if self.parking.owned && !self.stopped {
            let standby = self.standby;
            let awake = || (!standby.is_some_and(|s| s.load(Ordering::Acquire))).then_some(false);
            if awake().is_some()
                && let Err(error) = self.parking.apply(false, awake, ifconfig)
            {
                eprintln!("[aa-wifi] mlan0 restore pending: {error}");
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    const IDLE: &str = "mlan0: flags=8843<UP,BROADCAST,RUNNING,SIMPLEX,MULTICAST> mtu 1500\n\tssid \"\"\n\tstatus: no network\n\tinet6 fe80::1%mlan0";
    const DOWN: &str = "mlan0: flags=8842<BROADCAST,SIMPLEX,MULTICAST>";

    fn marker(name: &str) -> std::path::PathBuf {
        std::env::temp_dir().join(format!("aa-mlan-{name}-{}", std::process::id()))
    }

    #[test]
    fn either_projection_parks_unless_opted_out_or_sharing_internet() {
        for (aa, carplay, enabled, internet, park) in [
            (true, false, true, false, true),
            (false, true, true, false, true),
            (true, true, true, false, true),
            (false, false, true, false, false),
            (false, true, false, false, false),
            (true, false, false, false, false),
            (false, true, true, true, false),
            (true, false, true, true, false),
        ] {
            assert_eq!(park_wanted(aa, carplay, || enabled, || internet), park);
        }
        // Idle ticks touch neither the opt-out file nor the internet setting.
        assert!(!park_wanted(false, false, || panic!("opt-out"), || panic!("internet")));
    }

    #[test]
    fn gem_opt_out_restores_the_client_during_projection() {
        let owned = marker("live");
        let off = marker("live-off");
        let mut p = Parking::new(&owned);
        let wanted = || Some(parking_enabled(&off));
        let mut changes = vec![];
        let mut run = |args: &[&str]| {
            assert_eq!(args[0], "mlan0");
            if let Some(change) = args.get(1) {
                changes.push(change.to_string());
            }
            Ok(if changes.last().is_some_and(|s| s == "down") {
                DOWN.to_owned()
            } else {
                IDLE.to_owned()
            })
        };
        assert!(parking_enabled(&off));
        for _ in 0..4 {
            p.tick(true, wanted, &mut run).unwrap();
        }
        assert!(owned.exists());
        std::fs::File::create_new(&off).unwrap();
        for _ in 0..12 {
            p.tick(true, wanted, &mut run).unwrap();
        }
        assert!(!owned.exists() && off.exists());
        for _ in 0..20 {
            p.tick(true, wanted, |_| panic!("disabled")).unwrap();
        }
        std::fs::remove_file(&off).unwrap();
        for _ in 0..4 {
            p.tick(true, wanted, &mut run).unwrap();
        }
        assert_eq!(changes, ["down", "up", "down"]);
        std::fs::remove_file(owned).unwrap();
    }

    #[test]
    fn only_park_an_idle_client_once() {
        let path = marker("idle");
        for status in [
            IDLE.replace("mlan0:", "uap0:"),
            IDLE.replace("no network", "active"),
            IDLE.replace("ssid \"\"", "ssid \"connected\""),
            format!("{IDLE}\n inet 192.0.2.1"),
            DOWN.to_owned(),
            "mlan0: flags=1<UP>".to_owned(),
        ] {
            let mut p = Parking::new(&path);
            let mut reads = 0;
            for _ in 0..50 {
                p.tick(
                    true,
                    || Some(true),
                    |args| {
                        assert_eq!(args, ["mlan0"]);
                        reads += 1;
                        Ok(status.clone())
                    },
                )
                .unwrap();
            }
            assert_eq!(reads, 1);
            assert!(!path.exists());
        }
    }

    #[test]
    fn reset_rechecks_after_short_idle_and_restart_restores_only_owned_client() {
        let path = marker("wake");
        let mut p = Parking::new(&path);
        let mut changes = vec![];
        let mut run = |args: &[&str]| {
            assert_eq!(args[0], "mlan0");
            if let Some(change) = args.get(1) {
                assert!(path.exists());
                changes.push(change.to_string());
            }
            Ok(IDLE.to_string())
        };
        for _ in 0..20 {
            p.tick(true, || Some(true), &mut run).unwrap();
        }
        p.tick(false, || Some(true), |_| panic!("AP reset"))
            .unwrap();
        p.tick(true, || None, |_| panic!("standby")).unwrap();
        for _ in 0..11 {
            p.tick(true, || Some(false), |_| panic!("short idle"))
                .unwrap();
        }
        for _ in 0..4 {
            p.tick(true, || Some(true), &mut run).unwrap();
        }
        assert_eq!(changes, ["down", "down"]);
        let mut restarted = Parking::new(&path);
        for _ in 0..12 {
            restarted
                .tick(true, || Some(false), |_| Err("temporary error".into()))
                .unwrap();
        }
        assert!(path.exists());
        for _ in 0..59 {
            restarted
                .tick(true, || Some(false), |_| panic!("restore backoff"))
                .unwrap();
        }
        restarted
            .tick(
                true,
                || Some(false),
                |args| {
                    if args.len() == 2 {
                        changes.push(args[1].to_owned());
                    }
                    Ok(DOWN.to_string())
                },
            )
            .unwrap();
        assert_eq!(changes, ["down", "down", "up"]);
        assert!(!path.exists());
    }

    #[test]
    fn abort_when_projection_ends_during_inspection_or_control_stops() {
        let path = marker("cancel");
        let mut p = Parking::new(&path);
        let live = std::cell::Cell::new(true);
        for _ in 0..4 {
            p.tick(
                true,
                || Some(live.get()),
                |args| {
                    assert_eq!(args, ["mlan0"]);
                    live.set(false);
                    Ok(IDLE.to_owned())
                },
            )
            .unwrap();
        }
        assert!(!path.exists());
        for _ in 0..3 {
            p.tick(true, || Some(true), |_| panic!("settling")).unwrap();
        }
        let stopped = super::super::CONTROL_STOPPED;
        assert!(
            p.tick(true, || Some(true), |_| Err(stopped.to_owned()))
                .is_err()
        );
    }
}
