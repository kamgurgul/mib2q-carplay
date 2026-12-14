//! Automatic bounded `sloginfo` + `uap0` snapshot when an active `Streaming`
//! wireless CarPlay session ends unexpectedly (not a wired handoff).
//!
//! QNX's `sloginfo` ring holds only ~2 minutes, so manual "Save logs" minutes
//! later has often already lost the drop. Writing two rotating capped files
//! under `/tmp/carplay_wireless_drop_{1,2}.txt` preserves the drop window in
//! RAM (at most ~512 KB total) and is automatically collected by the logging
//! mod (`$SRC/carplay_*`).
//!
//! The snapshot never runs `uaputl`. Radio ioctls go only through
//! `wifi_ie::run_uaputl_command`, whose pending marker is created exclusively:
//! a snapshot thread holding it would make the main loop's own recovery
//! commands fail with "wifi control stopped". `net_diag` and `uap_watch` follow
//! the same rule; the logging action records the station list.

use crate::receiver_control::ReceiverPhase;

pub const DROP_COOLDOWN_MS: u64 = 60_000;
pub const DROP_SLOG_TAIL_BYTES: usize = 256 * 1024;
/// `sloginfo` on a CPU-starved unit can take several seconds to render the ring.
pub const DROP_SLOG_TIMEOUT_MS: u32 = 10_000;
const DROP_SLOTS: u8 = 2;

// Keep the last ~24 s of the reload monitor's existing 500 ms samples.
// Totals cover all AP clients. No peer identities, extra queries or steady-state writes.
#[cfg(any(test, target_os = "nto"))]
mod traffic {
    use std::collections::VecDeque;
    use std::io::Write;

    const LIMIT: usize = 48;

    #[derive(Clone, Copy)]
    pub(crate) struct Counters {
        pub rx: u64,
        pub tx: u64,
        pub rx_errors: u64,
    }

    #[derive(Clone, Default)]
    struct History(VecDeque<(u64, Option<Counters>)>);

    impl History {
        fn push(&mut self, ms: u64, counters: Option<Counters>) {
            if self.0.len() == LIMIT {
                self.0.pop_front();
            }
            self.0.push_back((ms, counters));
        }

        fn write(&self, out: &mut impl Write, until_ms: u64) -> std::io::Result<()> {
            writeln!(out, "\n=== uap0 totals: uptime_ms rx_packets tx_packets rx_errors ===")?;
            for &(ms, sample) in &self.0 {
                if ms > until_ms {
                    continue;
                }
                match sample {
                    Some(c) => writeln!(out, "{ms} {} {} {}", c.rx, c.tx, c.rx_errors)?,
                    None => writeln!(out, "{ms} absent")?,
                }
            }
            Ok(())
        }
    }

    #[cfg(target_os = "nto")]
    static HISTORY: std::sync::Mutex<History> = std::sync::Mutex::new(History(VecDeque::new()));

    #[cfg(target_os = "nto")]
    pub(crate) fn record(sample: Option<Counters>) {
        if let Ok(mut history) = HISTORY.try_lock() {
            history.push(crate::log_ts::uptime_ms(), sample);
        }
    }

    #[cfg(target_os = "nto")]
    pub(super) fn write_recent(out: &mut impl Write, until_ms: u64) {
        // Release the lock before writing the snapshot.
        let recent = HISTORY.lock().ok().map(|history| history.clone());
        if let Some(history) = recent {
            let _ = history.write(out, until_ms);
        }
    }

    #[test]
    fn history_rolls_over_and_omits_post_drop_samples() {
        let mut history = History::default();
        for n in 0..50 {
            history.push(n * 500, Some(Counters { rx: n, tx: 2 * n, rx_errors: 1 }));
        }
        history.push(25000, None);
        history.push(25500, Some(Counters { rx: 1, tx: 0, rx_errors: 0 }));
        let mut text = Vec::new();
        history.write(&mut text, 25100).unwrap();
        let text = String::from_utf8(text).unwrap();
        assert_eq!(history.0.len(), LIMIT);
        assert_eq!(text.lines().nth(2), Some("2000 4 8 1"));
        assert!(text.ends_with("24500 49 98 1\n25000 absent\n"));
    }
}

#[cfg(target_os = "nto")]
pub(crate) use traffic::{Counters, record as record_traffic};

/// Daemon-lifetime state (held by `ReceiverWorker`, which outlives each btstack
/// graft connection).
#[derive(Debug, Default)]
pub struct DropCapture {
    streaming_gen: Option<u32>,
    last_capture_ms: Option<u64>,
    next_slot: u8,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DropTrigger {
    pub slot: u8,
    pub generation: u32,
    pub streaming_gen: u32,
    pub phase: ReceiverPhase,
}

impl DropCapture {
    /// A valid wireless session reached `Streaming` (the caller checks validity).
    pub fn mark_streaming(&mut self, generation: u32) {
        self.streaming_gen = Some(generation);
    }

    pub fn is_streaming_marked(&self) -> bool {
        self.streaming_gen.is_some()
    }

    /// Feed every receiver phase. Returns `Some(DropTrigger)` only when the
    /// marked `Streaming` session ends (`Ended`/`Restarted`) without a wired
    /// handoff, outside the cooldown.
    ///
    /// The marker is cleared, without a snapshot, by anything that proves the
    /// marked session is no longer the one that could drop:
    /// - wired ownership (`wired_active`), whatever the phase: a handoff, not a drop;
    /// - `Blocked` for the marked generation or for generation 0 (USB preempted it);
    /// - `Ended`/`Restarted` for a different non-zero generation: the marked
    ///   session was superseded, so a later generation-0 end must not be
    ///   attributed to it.
    ///
    /// Generation 0 (RFCOMM already gone) is accepted for the marked session.
    pub fn observe_phase(
        &mut self,
        generation: u32,
        phase: ReceiverPhase,
        wired_active: bool,
        now_ms: u64,
    ) -> Option<DropTrigger> {
        let streaming_gen = self.streaming_gen?;
        if wired_active {
            self.streaming_gen = None;
            return None;
        }
        let ours = generation == 0 || generation == streaming_gen;
        match phase {
            ReceiverPhase::Blocked => {
                if ours {
                    self.streaming_gen = None;
                }
                return None;
            }
            ReceiverPhase::Ended | ReceiverPhase::Restarted => {}
            _ => return None,
        }
        self.streaming_gen = None;
        if !ours {
            return None;
        }
        if let Some(last) = self.last_capture_ms {
            if now_ms.saturating_sub(last) < DROP_COOLDOWN_MS {
                return None;
            }
        }
        self.last_capture_ms = Some(now_ms);
        let slot = (self.next_slot % DROP_SLOTS) + 1;
        self.next_slot = self.next_slot.wrapping_add(1);
        Some(DropTrigger {
            slot,
            generation,
            streaming_gen,
            phase,
        })
    }
}

/// Drop the partial first line of a tail that does not start at the beginning
/// of the stream.
pub fn trim_partial_head(bytes: &[u8], cut_head: bool) -> &[u8] {
    if !cut_head {
        return bytes;
    }
    match bytes.iter().position(|&b| b == b'\n') {
        Some(nl) if nl + 1 < bytes.len() => &bytes[nl + 1..],
        _ => bytes,
    }
}

/// Section header for the `sloginfo` tail: says plainly when the newest lines
/// are missing (timeout) or the capture failed.
pub fn slog_section_header(rc: i32, timed_out: bool, kept: usize, total: u64) -> String {
    let status = if timed_out {
        "TIMED OUT: newest lines missing, tail ends before the drop"
    } else if rc < 0 {
        "capture failed"
    } else if total > kept as u64 {
        "complete, oldest lines dropped"
    } else {
        "complete"
    };
    format!("=== sloginfo tail ({kept} of {total} bytes, rc={rc}, {status}) ===")
}

pub fn drop_snapshot_path(slot: u8) -> String {
    format!("/tmp/carplay_wireless_drop_{slot}.txt")
}

pub fn spawn_drop_snapshot(trigger: DropTrigger) {
    let path = drop_snapshot_path(trigger.slot);
    eprintln!(
        "[wireless-drop] unexpected {:?} after Streaming (gen={}, stream_gen={}); saving snapshot -> {}",
        trigger.phase, trigger.generation, trigger.streaming_gen, path
    );
    #[cfg(target_os = "nto")]
    {
        let uptime_ms = crate::log_ts::uptime_ms();
        if let Err(err) = std::thread::Builder::new()
            .name("mhi2q-drop-snap".into())
            .spawn(move || qnx::write_snapshot(&path, uptime_ms, &trigger))
        {
            eprintln!("[wireless-drop] snapshot thread skipped: {err}");
        }
    }
    #[cfg(not(target_os = "nto"))]
    {
        let _ = path;
    }
}

#[cfg(target_os = "nto")]
mod qnx {
    use super::{
        DROP_SLOG_TAIL_BYTES, DROP_SLOG_TIMEOUT_MS, DropTrigger, slog_section_header,
        trim_partial_head,
    };
    use std::ffi::CString;
    use std::fs::File;
    use std::io::Write;
    use std::path::Path;

    const SMALL_CAPTURE_CAP: usize = 4096;
    const SMALL_CAPTURE_TIMEOUT_MS: u32 = 3_000;

    unsafe extern "C" {
        fn mhi2q_qnx_capture_tail(
            path: *const std::ffi::c_char,
            argv: *const *const std::ffi::c_char,
            output: *mut std::ffi::c_char,
            capacity: u32,
            timeout_ms: u32,
            incomplete: *mut i32,
            total: *mut u64,
        ) -> i32;
    }

    fn first_existing(candidates: &[&'static str]) -> Option<&'static str> {
        candidates.iter().copied().find(|p| Path::new(p).exists())
    }

    struct Capture {
        rc: i32,
        timed_out: bool,
        total: u64,
        bytes: Vec<u8>,
    }

    /// Keeps the newest `cap - 1` bytes of the child's output (stdout+stderr).
    fn capture_tail(binary: &str, args: &[&str], cap: usize, timeout_ms: u32) -> Capture {
        let failed = |rc| Capture {
            rc,
            timed_out: false,
            total: 0,
            bytes: Vec::new(),
        };
        let Ok(bin_c) = CString::new(binary) else {
            return failed(-22);
        };
        let mut c_args = Vec::with_capacity(args.len() + 1);
        c_args.push(bin_c.clone());
        for &arg in args {
            let Ok(c) = CString::new(arg) else {
                return failed(-22);
            };
            c_args.push(c);
        }
        let mut ptrs: Vec<*const std::ffi::c_char> =
            c_args.iter().map(|s| s.as_ptr()).collect();
        ptrs.push(std::ptr::null());
        let mut buf = vec![0u8; cap];
        let mut incomplete = 0i32;
        let mut total = 0u64;
        // SAFETY: C strings and argv live through this synchronous call; the
        // buffer is writable for its full reported capacity.
        let rc = unsafe {
            mhi2q_qnx_capture_tail(
                bin_c.as_ptr(),
                ptrs.as_ptr(),
                buf.as_mut_ptr().cast(),
                buf.len() as u32,
                timeout_ms,
                &mut incomplete,
                &mut total,
            )
        };
        let nul = buf.iter().position(|&b| b == 0).unwrap_or(buf.len());
        buf.truncate(nul);
        Capture {
            rc,
            timed_out: incomplete != 0,
            total,
            bytes: buf,
        }
    }

    pub fn write_snapshot(path: &str, uptime_ms: u64, trigger: &DropTrigger) {
        let Ok(mut f) = File::create(path) else {
            return;
        };
        let _ = writeln!(
            f,
            "=== wireless drop snapshot uptime={}.{:03}s phase={:?} gen={} stream_gen={} ===",
            uptime_ms / 1000,
            uptime_ms % 1000,
            trigger.phase,
            trigger.generation,
            trigger.streaming_gen
        );
        super::traffic::write_recent(&mut f, uptime_ms);
        // Newest log first: the ring keeps advancing while other probes run.
        match first_existing(&["/bin/sloginfo", "/usr/bin/sloginfo", "/proc/boot/sloginfo"]) {
            Some(sloginfo) => {
                let c = capture_tail(sloginfo, &[], DROP_SLOG_TAIL_BYTES + 1, DROP_SLOG_TIMEOUT_MS);
                let tail = trim_partial_head(&c.bytes, c.total > c.bytes.len() as u64);
                let _ = writeln!(
                    f,
                    "\n{}",
                    slog_section_header(c.rc, c.timed_out, tail.len(), c.total)
                );
                let _ = f.write_all(tail);
            }
            None => {
                let _ = writeln!(f, "\n=== sloginfo not found ===");
            }
        }
        match first_existing(&["/sbin/ifconfig", "/bin/ifconfig", "/usr/sbin/ifconfig"]) {
            Some(ifconfig) => {
                let c = capture_tail(ifconfig, &["uap0"], SMALL_CAPTURE_CAP, SMALL_CAPTURE_TIMEOUT_MS);
                let _ = writeln!(
                    f,
                    "\n=== ifconfig uap0 (rc={}{}) ===",
                    c.rc,
                    if c.timed_out { ", timed out" } else { "" }
                );
                let _ = f.write_all(&c.bytes);
            }
            None => {
                let _ = writeln!(f, "\n=== ifconfig not found ===");
            }
        }
        let _ = writeln!(
            f,
            "\n=== uap0 station list not captured: uaputl is reserved for the daemon's leased radio commands ==="
        );
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ignores_end_without_streaming_or_during_wired_handoff() {
        let mut dc = DropCapture::default();
        assert_eq!(dc.observe_phase(5, ReceiverPhase::Ended, false, 10_000), None);
        dc.mark_streaming(5);
        assert_eq!(dc.observe_phase(5, ReceiverPhase::Ended, true, 20_000), None);
        // Streaming state cleared by wired handoff end.
        assert_eq!(dc.observe_phase(5, ReceiverPhase::Ended, false, 30_000), None);
    }

    #[test]
    fn triggers_rotates_and_respects_cooldown() {
        let mut dc = DropCapture::default();
        dc.mark_streaming(5);
        // Generation 0 (RFCOMM already gone) matches the marked streaming session.
        let t1 = dc.observe_phase(0, ReceiverPhase::Ended, false, 10_000).unwrap();
        assert_eq!(t1.slot, 1);
        assert_eq!(t1.streaming_gen, 5);

        // Second drop within cooldown skipped.
        dc.mark_streaming(6);
        assert_eq!(
            dc.observe_phase(6, ReceiverPhase::Restarted, false, 10_000 + DROP_COOLDOWN_MS - 1),
            None
        );

        // Drop after cooldown rotates to slot 2, then back to slot 1.
        dc.mark_streaming(7);
        let t2 = dc
            .observe_phase(7, ReceiverPhase::Restarted, false, 10_000 + DROP_COOLDOWN_MS)
            .unwrap();
        assert_eq!(t2.slot, 2);

        dc.mark_streaming(8);
        let t3 = dc
            .observe_phase(8, ReceiverPhase::Ended, false, 10_000 + 2 * DROP_COOLDOWN_MS)
            .unwrap();
        assert_eq!(t3.slot, 1);
    }

    #[test]
    fn non_end_phases_keep_the_marker() {
        let mut dc = DropCapture::default();
        dc.mark_streaming(9);
        for phase in [
            ReceiverPhase::Connecting,
            ReceiverPhase::Streaming,
            ReceiverPhase::Draining,
            ReceiverPhase::Waiting,
        ] {
            assert_eq!(dc.observe_phase(9, phase, false, 1_000), None);
            assert!(dc.is_streaming_marked());
        }
        assert!(dc.observe_phase(9, ReceiverPhase::Ended, false, 2_000).is_some());
    }

    #[test]
    fn blocked_clears_marker_so_a_later_end_is_not_a_drop() {
        // USB preempts the wireless session: Blocked(11), then an unrelated
        // generation-0 end must not produce a snapshot.
        let mut dc = DropCapture::default();
        dc.mark_streaming(11);
        assert_eq!(dc.observe_phase(11, ReceiverPhase::Blocked, false, 1_000), None);
        assert!(!dc.is_streaming_marked());
        assert_eq!(dc.observe_phase(0, ReceiverPhase::Ended, false, 2_000), None);

        // Blocked for generation 0 also clears; Blocked for another session does not.
        dc.mark_streaming(12);
        assert_eq!(dc.observe_phase(13, ReceiverPhase::Blocked, false, 3_000), None);
        assert!(dc.is_streaming_marked());
        assert_eq!(dc.observe_phase(0, ReceiverPhase::Blocked, false, 3_000), None);
        assert!(!dc.is_streaming_marked());
    }

    #[test]
    fn wired_ownership_on_any_phase_clears_marker() {
        let mut dc = DropCapture::default();
        dc.mark_streaming(14);
        assert_eq!(dc.observe_phase(14, ReceiverPhase::Draining, true, 1_000), None);
        assert!(!dc.is_streaming_marked());
        assert_eq!(dc.observe_phase(14, ReceiverPhase::Ended, false, 2_000), None);
    }

    #[test]
    fn end_of_another_generation_clears_marker_without_snapshot() {
        let mut dc = DropCapture::default();
        dc.mark_streaming(15);
        assert_eq!(dc.observe_phase(4, ReceiverPhase::Ended, false, 1_000), None);
        assert!(!dc.is_streaming_marked());
        assert_eq!(dc.observe_phase(0, ReceiverPhase::Ended, false, 2_000), None);
        // No cooldown was started by the ignored ends.
        dc.mark_streaming(16);
        assert!(dc.observe_phase(16, ReceiverPhase::Ended, false, 3_000).is_some());
    }

    #[test]
    fn trim_partial_head_only_when_cut() {
        assert_eq!(trim_partial_head(b"ne2\nline3\n", true), b"line3\n");
        assert_eq!(trim_partial_head(b"line2\nline3\n", false), b"line2\nline3\n");
    }

    #[test]
    fn slog_header_flags_timeout_and_truncation() {
        assert!(slog_section_header(-60, true, 100, 100).contains("TIMED OUT"));
        assert!(slog_section_header(-5, false, 0, 0).contains("capture failed"));
        assert!(slog_section_header(200, false, 200, 1_300_000).contains("oldest lines dropped"));
        assert!(slog_section_header(200, false, 200, 200).ends_with("complete) ==="));
    }
}
