//! Monotonic timestamp prefix for stderr logging in wireless-daemon.
//! On QNX (`target_os = "nto"`), timestamps use `CLOCK_MONOTONIC` uptime
//! (`<sec>.<ms>`) so `/tmp/carplay_wireless.log` aligns directly with
//! `altscreen111.log` and `sloginfo_mmx.txt` even before wall-clock sync.

use std::fmt;
#[cfg(target_os = "nto")]
use std::io::Write;

#[cfg(target_os = "nto")]
unsafe extern "C" {
    fn mhi2q_monotonic_ms() -> u64;
}

pub fn uptime_ms() -> u64 {
    #[cfg(target_os = "nto")]
    {
        unsafe { mhi2q_monotonic_ms() }
    }
    #[cfg(not(target_os = "nto"))]
    {
        use std::sync::OnceLock;
        use std::time::Instant;
        static START: OnceLock<Instant> = OnceLock::new();
        START.get_or_init(Instant::now).elapsed().as_millis() as u64
    }
}

pub fn format_line(ms: u64, args: fmt::Arguments<'_>) -> String {
    format!("{}.{:03} {}\n", ms / 1000, ms % 1000, args)
}

pub fn write_stderr_line(args: fmt::Arguments<'_>) {
    let line = format_line(uptime_ms(), args);
    // On the unit stderr is /tmp/carplay_wireless.log: a failed write (full
    // RAM disk) must never panic the daemon, so bypass std's eprint!.
    #[cfg(target_os = "nto")]
    {
        let stderr = std::io::stderr();
        let mut handle = stderr.lock();
        let _ = handle.write_all(line.as_bytes());
    }
    // Host builds only run as tests and offline tools. std's eprint! honours
    // libtest's output capture (unit and integration tests alike).
    #[cfg(not(target_os = "nto"))]
    std::eprint!("{line}");
}

#[macro_export]
macro_rules! ts_eprintln {
    () => {
        $crate::log_ts::write_stderr_line(format_args!(""))
    };
    ($($arg:tt)*) => {
        $crate::log_ts::write_stderr_line(format_args!($($arg)*))
    };
}

pub fn verbose() -> bool {
    std::path::Path::new("/tmp/carplay_verbose").exists()
        || std::path::Path::new("/mnt/app/carplay_verbose").exists()
}

#[macro_export]
macro_rules! verbose_log {
    ($($arg:tt)*) => {{
        if $crate::log_ts::verbose() {
            $crate::ts_eprintln!($($arg)*);
        }
    }};
}

macro_rules! eprintln {
    ($($arg:tt)*) => {
        $crate::ts_eprintln!($($arg)*)
    };
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn formats_monotonic_seconds_and_millis() {
        assert_eq!(
            format_line(0, format_args!("[test] boot")),
            "0.000 [test] boot\n"
        );
        assert_eq!(
            format_line(1877_042, format_args!("[wireless-recovery] gen={}", 7)),
            "1877.042 [wireless-recovery] gen=7\n"
        );
    }
}
