//! Native Wireless Android Auto support for MHI2Q `wireless-daemon`.
//!
//! Architecture:
//!   1. Bluetooth RFCOMM handshake (`SERVICE_AA = 1` over the `btstack` graft TCP
//!      bridge `127.0.0.1:57342`, UUID `4de17a00-52cb-11e6-bdf4-0800200c9a66`):
//!      exchanges Google's length-prefixed protobuf messages (`WifiStartRequest`,
//!      `WifiInfoRequest`/`WifiInfoResponse`, `WifiVersionRequest`/`Response`,
//!      `WifiStartResponse`, `WifiConnectStatus`) so the Android phone joins the
//!      MMI's `uap0` hotspot and opens a TCP connection to `<uap0_ip>:5277`.
//!   2. TCP-to-`gal` bridge (`AaTcpBridge`):
//!      accepts the phone's AAP-over-TCP socket on `0.0.0.0:5277`, admits a WLAN
//!      GAL device through `smartphone_integrator` (`/tmp/carplay_si_control.sock`
//!      with `SI_FLAG_APP_GAL` and key `aa:<id>`), and bridges raw AAP/TLS bytes
//!      to `gal`'s `aa_wireless.c` USBDI-over-TCP shim on `127.0.0.1:19822`.
//!   3. Zero interference with CarPlay or stock BT HFP:
//!      - Android Auto keeps stock Bluetooth HFP connected (unlike CarPlay).
//!      - `aa:` keys never enter CarPlay's `bt:` profile-block set.
//!      - SI mutual exclusion prevents Wireless AA from preempting active CarPlay
//!        or wired USB sessions.

use crate::control::Config;
#[cfg(unix)]
use crate::si_control::SiGalClient;
use crate::{BridgeFrame, MAX_DATA, SERVICE_AA, TYPE_CONNECTED, TYPE_CONNECT_REQUEST, TYPE_DATA, TYPE_DISCONNECTED, TYPE_TX_STALLED};
use std::collections::VecDeque;
use std::io::{self, Read, Write};
use std::net::{SocketAddr, TcpListener, TcpStream};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

pub const AA_TCP_PORT: u16 = 5277;
pub const AA_GAL_BRIDGE_PORT: u16 = 19822;
pub const AA_BT_PROBE_PATH: &str = "/tmp/aa_bt_probe";

/* Google Android Auto Wireless BT RFCOMM message IDs. */
pub const MSG_WIFI_START_REQUEST: u16 = 1;
pub const MSG_WIFI_INFO_REQUEST: u16 = 2;
pub const MSG_WIFI_INFO_RESPONSE: u16 = 3;
pub const MSG_WIFI_VERSION_REQUEST: u16 = 4;
pub const MSG_WIFI_VERSION_RESPONSE: u16 = 5;
pub const MSG_WIFI_CONNECT_STATUS: u16 = 6;
pub const MSG_WIFI_START_RESPONSE: u16 = 7;

/* WifiInfoResponse enums (Google AA Wireless protobuf). */
pub const SECURITY_WPA2_PERSONAL: u64 = 8;
pub const AP_TYPE_STATIC: u64 = 0;

const MAX_BT_PAYLOAD: usize = 4096;

/* How long a phone already on TCP :5277 waits for a busy SI (its last-used-phone grace is
 * 6 s from the first phone it sees), and how often SI is asked again. */
#[cfg(unix)]
const GAL_ADMISSION_RETRY_FOR: Duration = Duration::from_secs(10);
#[cfg(unix)]
const GAL_ADMISSION_RETRY_EVERY: Duration = Duration::from_millis(250);

/* How long the bridge waits, once SI admitted the phone, for gal's AAP transport connection
 * to speak (gal start, its USB mode-switch check, then the transport's version request). */
const GAL_TRANSPORT_WAIT: Duration = Duration::from_secs(12);

/// The phone's TCP socket (non-blocking) has not been closed or reset.
fn phone_still_connected(stream: &TcpStream) -> bool {
    let mut probe = [0u8; 1];
    match stream.peek(&mut probe) {
        Ok(0) => false,
        Ok(_) => true,
        Err(e) => matches!(e.kind(), io::ErrorKind::WouldBlock | io::ErrorKind::Interrupted),
    }
}

static WIRELESS_AA_ENABLED: AtomicBool = AtomicBool::new(true);
static AA_TCP_SESSION_ACTIVE: AtomicBool = AtomicBool::new(false);
// #139: GAL closed about eight seconds after the phone disappeared from uap0.
// Only qualify a stalled stream after GAL closes. Never shorten its own timeout.
const GAL_STALL_MIN: Duration = Duration::from_secs(5);
const GAL_CLOSED: &str = "gal closed";
static AA_STALLED_PEER: Mutex<Option<String>> = Mutex::new(None);
// The TCP flag also covers SI admission and the USB mode check. Radio changes
// must wait until GAL has actually attached to the wireless transport.
pub(crate) static AA_RELAY_ACTIVE: AtomicBool = AtomicBool::new(false);
static AA_SI_LINK_GEN: AtomicU32 = AtomicU32::new(1);
static AA_SI_BUSY_COUNT: AtomicU32 = AtomicU32::new(0);
static AA_SI_DENIED_COUNT: AtomicU32 = AtomicU32::new(0);

/* Invite backoff after SI refuses a wireless AA admission (save 033): prevents a tight
 * RFCOMM -> WifiStartRequest -> TCP -> SI_BUSY/SI_DENIED storm from starving wired USB. */
const AA_BUSY_COOLDOWN_MS: u64 = 15_000;
const AA_DENIED_COOLDOWN_MS: u64 = 30_000;

fn note_si_refusal(kind: io::ErrorKind) {
    match kind {
        io::ErrorKind::PermissionDenied => {
            AA_SI_DENIED_COUNT.fetch_add(1, Ordering::AcqRel);
        }
        _ => {
            AA_SI_BUSY_COUNT.fetch_add(1, Ordering::AcqRel);
        }
    }
}

/// Serializes tests that flip or depend on the process-global flags above.
#[cfg(test)]
pub(crate) static AA_TEST_GUARD: Mutex<()> = Mutex::new(());

pub fn shared_last_peer() -> Arc<Mutex<Option<String>>> {
    static CELL: std::sync::OnceLock<Arc<Mutex<Option<String>>>> = std::sync::OnceLock::new();
    Arc::clone(CELL.get_or_init(|| Arc::new(Mutex::new(None))))
}

pub fn set_wireless_aa_enabled(enabled: bool) {
    WIRELESS_AA_ENABLED.store(enabled, Ordering::Release);
}

pub fn is_wireless_aa_enabled() -> bool {
    WIRELESS_AA_ENABLED.load(Ordering::Acquire)
}

pub fn is_aa_session_active() -> bool {
    AA_TCP_SESSION_ACTIVE.load(Ordering::Acquire)
}

/* ---- minimal protobuf wire encoder / decoder -------------------------------- */

fn pb_push_varint(out: &mut Vec<u8>, mut value: u64) {
    loop {
        let byte = (value & 0x7F) as u8;
        value >>= 7;
        if value == 0 {
            out.push(byte);
            break;
        }
        out.push(byte | 0x80);
    }
}

fn pb_push_tag(out: &mut Vec<u8>, field: u32, wire_type: u8) {
    pb_push_varint(out, ((field as u64) << 3) | (wire_type as u64));
}

fn pb_push_uint(out: &mut Vec<u8>, field: u32, value: u64) {
    pb_push_tag(out, field, 0);
    pb_push_varint(out, value);
}

fn pb_push_string(out: &mut Vec<u8>, field: u32, value: &str) {
    pb_push_tag(out, field, 2);
    pb_push_varint(out, value.len() as u64);
    out.extend_from_slice(value.as_bytes());
}

fn pb_read_varint(data: &[u8], pos: &mut usize) -> Option<u64> {
    let mut result = 0u64;
    let mut shift = 0u32;
    while *pos < data.len() && shift < 64 {
        let b = data[*pos];
        *pos += 1;
        result |= ((b & 0x7F) as u64) << shift;
        if (b & 0x80) == 0 {
            return Some(result);
        }
        shift += 7;
    }
    None
}

fn pb_decode_status_field(data: &[u8], target_field: u32) -> Option<i64> {
    let mut pos = 0usize;
    while pos < data.len() {
        let tag = pb_read_varint(data, &mut pos)?;
        let field = (tag >> 3) as u32;
        let wire = (tag & 7) as u8;
        match wire {
            0 => {
                let v = pb_read_varint(data, &mut pos)?;
                if field == target_field {
                    return Some(v as i64);
                }
            }
            1 => {
                pos = pos.checked_add(8)?;
                if pos > data.len() {
                    return None;
                }
            }
            2 => {
                let len = pb_read_varint(data, &mut pos)? as usize;
                pos = pos.checked_add(len)?;
                if pos > data.len() {
                    return None;
                }
            }
            5 => {
                pos = pos.checked_add(4)?;
                if pos > data.len() {
                    return None;
                }
            }
            _ => return None,
        }
    }
    None
}

pub fn encode_bt_message(msg_type: u16, payload: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(4 + payload.len());
    out.extend_from_slice(&(payload.len() as u16).to_be_bytes());
    out.extend_from_slice(&msg_type.to_be_bytes());
    out.extend_from_slice(payload);
    out
}

pub fn encode_wifi_start_request(ip_address: &str, port: u16) -> Vec<u8> {
    let mut pb = Vec::with_capacity(32);
    pb_push_string(&mut pb, 1, ip_address);
    pb_push_uint(&mut pb, 2, port as u64);
    encode_bt_message(MSG_WIFI_START_REQUEST, &pb)
}

pub fn encode_wifi_info_response(ssid: &str, passphrase: &str, bssid: &str) -> Vec<u8> {
    let mut pb = Vec::with_capacity(ssid.len() + passphrase.len() + bssid.len() + 32);
    pb_push_string(&mut pb, 1, ssid);
    pb_push_string(&mut pb, 2, passphrase);
    pb_push_string(&mut pb, 3, bssid);
    pb_push_uint(&mut pb, 4, SECURITY_WPA2_PERSONAL);
    pb_push_uint(&mut pb, 5, AP_TYPE_STATIC);
    encode_bt_message(MSG_WIFI_INFO_RESPONSE, &pb)
}

pub fn encode_wifi_version_response(serial: &str) -> Vec<u8> {
    let mut pb = Vec::with_capacity(serial.len() + 24);
    pb_push_uint(&mut pb, 1, 1); /* major_version = 1 */
    pb_push_uint(&mut pb, 2, 1); /* minor_version = 1 */
    if !serial.is_empty() {
        pb_push_string(&mut pb, 3, serial);
    }
    pb_push_uint(&mut pb, 4, 0); /* STATUS_SUCCESS */
    encode_bt_message(MSG_WIFI_VERSION_RESPONSE, &pb)
}

/* ---- AA Bluetooth RFCOMM state machine -------------------------------------- */

pub fn aa_peer_key_from_sdk_address(address: [u8; 6]) -> String {
    format!(
        "aa:{:02X}:{:02X}:{:02X}:{:02X}:{:02X}:{:02X}",
        address[0], address[1], address[2], address[3], address[4], address[5]
    )
}

/// SI key of a wireless Android Auto phone given by a user: an `aa:` key as the daemon logs
/// it (kept), or the Bluetooth address as the phone shows it (reversed into Blue SDK byte
/// order, as `aa_peer_key_from_sdk_address` keys an RFCOMM peer). Seven fields is a key,
/// since an address may itself start with "aa".
pub fn si_key_for_phone(phone: &str) -> Option<String> {
    let phone = phone.trim();
    if phone.split(':').count() == 7 {
        if !phone.get(..3)?.eq_ignore_ascii_case("aa:") {
            return None;
        }
        let sdk = crate::wifi_ie::parse_mac(&phone[3..]).ok()?;
        return Some(aa_peer_key_from_sdk_address(sdk));
    }
    let mut mac = crate::wifi_ie::parse_mac(phone).ok()?;
    mac.reverse();
    Some(aa_peer_key_from_sdk_address(mac))
}

pub struct AaBtSession {
    generation: Option<u32>,
    peer_key: Option<String>,
    pending_start_since: Option<u64>,
    last_start_ms: Option<u64>,
    reconnected_at: Option<u64>,
    idle_since: Option<u64>,
    last_busy_seen: u32,
    last_denied_seen: u32,
    cooldown_until_ms: u64,
    rx_buf: Vec<u8>,
    outbound: VecDeque<BridgeFrame>,
    last_peer: Arc<Mutex<Option<String>>>,
}

impl AaBtSession {
    pub fn new(last_peer: Arc<Mutex<Option<String>>>) -> Self {
        Self {
            generation: None,
            peer_key: None,
            pending_start_since: None,
            last_start_ms: None,
            reconnected_at: None,
            idle_since: None,
            last_busy_seen: AA_SI_BUSY_COUNT.load(Ordering::Acquire),
            last_denied_seen: AA_SI_DENIED_COUNT.load(Ordering::Acquire),
            cooldown_until_ms: 0,
            rx_buf: Vec::new(),
            outbound: VecDeque::new(),
            last_peer,
        }
    }

    fn sync_refusal_cooldown(&mut self, now_ms: u64) {
        let busy = AA_SI_BUSY_COUNT.load(Ordering::Acquire);
        let denied = AA_SI_DENIED_COUNT.load(Ordering::Acquire);
        if denied != self.last_denied_seen {
            self.last_denied_seen = denied;
            self.cooldown_until_ms = self
                .cooldown_until_ms
                .max(now_ms.saturating_add(AA_DENIED_COOLDOWN_MS));
        }
        if busy != self.last_busy_seen {
            self.last_busy_seen = busy;
            self.cooldown_until_ms = self
                .cooldown_until_ms
                .max(now_ms.saturating_add(AA_BUSY_COOLDOWN_MS));
        }
    }

    pub fn generation(&self) -> Option<u32> {
        self.generation
    }

    pub fn next_outbound(&mut self) -> Option<BridgeFrame> {
        self.outbound.pop_front()
    }

    /// Discard just this phone's pre-delete invitation. A new Bluetooth connection
    /// produces a fresh probe line. A live TCP projection is never interrupted.
    pub(crate) fn forget_peer(&mut self, key: &str, probe: &mut AaProbeWatch) {
        if !key.starts_with("aa:") {
            return;
        }
        if let Some((line, mut mac)) = probe.unconsumed() {
            mac.reverse();
            if aa_peer_key_from_sdk_address(mac).eq_ignore_ascii_case(key) {
                probe.last_line = line;
            }
        }
        if self.peer_key.as_deref() == Some(key) {
            self.pending_start_since = None;
            self.reconnected_at = None;
        }
        if is_aa_session_active() {
            return;
        }
        if let Ok(mut last) = self.last_peer.lock()
            && last.as_deref() == Some(key)
        {
            *last = None;
        }
    }

    pub fn reset(&mut self) {
        self.generation = None;
        self.peer_key = None;
        self.pending_start_since = None;
        self.last_start_ms = None;
        self.reconnected_at = None;
        self.idle_since = None;
        self.rx_buf.clear();
        self.outbound.clear();
    }

    fn queue_bt_payload(&mut self, generation: u32, mut bytes: Vec<u8>) {
        while !bytes.is_empty() {
            let take = bytes.len().min(MAX_DATA);
            let chunk: Vec<u8> = bytes.drain(..take).collect();
            self.outbound.push_back(BridgeFrame {
                kind: TYPE_DATA,
                generation,
                data: chunk,
            });
        }
    }

    /// Delay the *invitation*, before the phone starts its short TCP response timer.
    /// Older jars may lack the readiness marker, so allow a bounded fallback.
    pub fn poll_start(&mut self, config: &Config, now_ms: u64, hmi_ready: impl FnOnce() -> bool) {
        self.poll_start_gated(config, now_ms, hmi_ready, false, false);
    }

    /// As `poll_start`, also suppressing invitations while wired USB or CarPlay owns SI
    /// (`session_blocked`) or while an SI refusal cooldown is active, and deferring while
    /// `uap0` BSS is still starting (`waiting_for_bss`).
    pub fn poll_start_gated(
        &mut self,
        config: &Config,
        now_ms: u64,
        hmi_ready: impl FnOnce() -> bool,
        session_blocked: bool,
        waiting_for_bss: bool,
    ) {
        self.sync_refusal_cooldown(now_ms);
        if let Some(since) = self.pending_start_since {
            if !is_wireless_aa_enabled() || is_aa_session_active() {
                self.pending_start_since = None;
            } else if session_blocked {
                eprintln!(
                    "[aa-bt] suppressing WifiStartRequest gen={:?} while wired/other session is active",
                    self.generation
                );
                self.pending_start_since = None;
            } else if now_ms < self.cooldown_until_ms {
                eprintln!(
                    "[aa-bt] suppressing WifiStartRequest gen={:?} during refusal cooldown ({} ms left)",
                    self.generation,
                    self.cooldown_until_ms - now_ms
                );
                self.pending_start_since = None;
            } else if !waiting_for_bss && (hmi_ready() || now_ms.saturating_sub(since) >= 30_000) {
                self.send_start(config, now_ms);
            }
        }
    }

    fn send_start(&mut self, config: &Config, now_ms: u64) {
        if let Some(generation) = self.generation {
            self.queue_bt_payload(generation, encode_wifi_start_request(&config.ip_address, AA_TCP_PORT));
            self.pending_start_since = None;
            self.last_start_ms = Some(now_ms);
            self.reconnected_at = None;
            self.idle_since = Some(now_ms);
        }
    }

    /// Bluetooth came back during GAL's ping timeout. Once TCP is gone,
    /// reuse this channel once for a matching Java probe (save 035) or
    /// a stalled relay (#139). A probe for another phone takes precedence.
    pub(crate) fn resume_probe(&mut self, probe: &mut AaProbeWatch, now_ms: u64) {
        if is_aa_session_active() {
            return;
        }
        let Some(at) = self.reconnected_at.take() else { return };
        if now_ms.saturating_sub(at) > 10_000 || !is_wireless_aa_enabled() {
            return;
        }
        let Some(key) = self.peer_key.as_ref() else { return };
        if !self.last_peer.lock().is_ok_and(|last| last.as_ref() == Some(key)) {
            return;
        }
        if let Some((line, mut mac)) = probe.unconsumed() {
            mac.reverse();
            if aa_peer_key_from_sdk_address(mac) != *key {
                return;
            }
            probe.last_line = line;
            verbose_log!("[aa-bt] retrying pending probe on retained RFCOMM after AAP ended");
        } else if AA_STALLED_PEER.lock().is_ok_and(|mut peer| peer.take().as_ref() == Some(key)) {
            // #139: the phone can reopen RFCOMM without a new Java probe.
            verbose_log!("[aa-bt] retrying retained RFCOMM after stalled AAP");
        } else {
            return;
        }
        self.pending_start_since = Some(now_ms);
    }

    /// Keep a link during setup and throughout AAP. A retained idle channel
    /// must eventually give back the shared RFCOMM slot, immediately for a
    /// manual CarPlay switch. The caller waits for the graft's disconnect.
    pub(crate) fn should_release(&mut self, now_ms: u64, manual_carplay: bool) -> bool {
        if self.generation.is_none() || is_aa_session_active() {
            self.idle_since = None;
            return false;
        }
        if manual_carplay {
            self.pending_start_since = None;
            return true;
        }
        if self.pending_start_since.is_some() {
            return false;
        }
        now_ms.saturating_sub(*self.idle_since.get_or_insert(now_ms)) >= 15_000
    }

    /// The phone can close TCP while retaining its Bluetooth channel (capture 029).
    /// A tap after that failure needs a fresh invitation on that same channel.
    pub fn manual_start(&mut self, key: &str, config: &Config, now_ms: u64) {
        self.last_busy_seen = AA_SI_BUSY_COUNT.load(Ordering::Acquire);
        self.last_denied_seen = AA_SI_DENIED_COUNT.load(Ordering::Acquire);
        self.cooldown_until_ms = 0;
        if self.peer_key.as_deref() == Some(key) && is_wireless_aa_enabled()
            && !is_aa_session_active()
            && self.last_start_ms.is_none_or(|last| now_ms.saturating_sub(last) >= 10_000)
        {
            self.send_start(config, now_ms);
        }
    }

    pub fn handle_frame(&mut self, frame: BridgeFrame, config: &Config, now_ms: u64) {
        match frame.kind {
            TYPE_CONNECTED => {
                self.reset();
                if !is_wireless_aa_enabled() {
                    eprintln!(
                        "[aa-bt] RFCOMM gen={} rejected (wireless_aa disabled)",
                        frame.generation
                    );
                    self.outbound.push_back(BridgeFrame {
                        kind: TYPE_DISCONNECTED,
                        generation: frame.generation,
                        data: Vec::new(),
                    });
                    return;
                }
                let key = if frame.data.len() == 6 {
                    let addr: [u8; 6] = frame.data.as_slice().try_into().unwrap();
                    aa_peer_key_from_sdk_address(addr)
                } else {
                    "aa:00:00:00:00:00:01".to_string()
                };
                self.generation = Some(frame.generation);
                self.peer_key = Some(key.clone());
                self.sync_refusal_cooldown(now_ms);
                if is_aa_session_active() {
                    // Save 030: BT HFP/RFCOMM can drop and reconnect mid-session while
                    // AAP TCP stays live on Wi-Fi. Sending WifiStartRequest on the new
                    // RFCOMM channel causes the phone to tear down its active TCP session.
                    self.reconnected_at = (frame.data.len() == 6).then_some(now_ms);
                    verbose_log!(
                        "[aa-bt] RFCOMM connected gen={} while AAP TCP session is active; suppressing WifiStartRequest",
                        frame.generation
                    );
                    return;
                }
                if let Ok(mut guard) = self.last_peer.lock() {
                    *guard = Some(key);
                }
                if now_ms < self.cooldown_until_ms {
                    verbose_log!(
                        "[aa-bt] RFCOMM connected gen={} during refusal cooldown ({} ms left); suppressing WifiStartRequest",
                        frame.generation,
                        self.cooldown_until_ms - now_ms
                    );
                    return;
                }
                verbose_log!(
                    "[aa-bt] RFCOMM connected gen={} waiting to invite phone",
                    frame.generation
                );
                self.pending_start_since = Some(now_ms);
            }
            TYPE_DISCONNECTED | TYPE_TX_STALLED => {
                if self.generation == Some(frame.generation) {
                    verbose_log!("[aa-bt] RFCOMM disconnected gen={}", frame.generation);
                    self.reset();
                }
            }
            TYPE_DATA => {
                let Some(gen_id) = self.generation else {
                    return;
                };
                if frame.generation != gen_id {
                    return;
                }
                if self.rx_buf.len().saturating_add(frame.data.len()) > MAX_BT_PAYLOAD * 2 {
                    eprintln!("[aa-bt] RFCOMM rx buffer overflow gen={gen_id}; disconnecting");
                    self.rx_buf.clear();
                    self.outbound.push_back(BridgeFrame {
                        kind: TYPE_DISCONNECTED,
                        generation: gen_id,
                        data: Vec::new(),
                    });
                    return;
                }
                self.rx_buf.extend_from_slice(&frame.data);
                self.process_rx(gen_id, config);
            }
            _ => {}
        }
    }

    fn process_rx(&mut self, gen_id: u32, config: &Config) {
        while self.rx_buf.len() >= 4 {
            let payload_len = u16::from_be_bytes([self.rx_buf[0], self.rx_buf[1]]) as usize;
            let msg_type = u16::from_be_bytes([self.rx_buf[2], self.rx_buf[3]]);
            if payload_len > MAX_BT_PAYLOAD {
                eprintln!("[aa-bt] malformed payload_len={payload_len} msg_type={msg_type}");
                self.rx_buf.clear();
                self.outbound.push_back(BridgeFrame {
                    kind: TYPE_DISCONNECTED,
                    generation: gen_id,
                    data: Vec::new(),
                });
                return;
            }
            if self.rx_buf.len() < 4 + payload_len {
                break;
            }
            let payload = self.rx_buf[4..4 + payload_len].to_vec();
            self.rx_buf.drain(..4 + payload_len);
            match msg_type {
                MSG_WIFI_INFO_REQUEST => {
                    let resp = encode_wifi_info_response(
                        &config.ssid,
                        &config.passphrase,
                        &config.device_id,
                    );
                    self.queue_bt_payload(gen_id, resp);
                }
                MSG_WIFI_VERSION_REQUEST => {
                    let resp = encode_wifi_version_response(&config.serial);
                    self.queue_bt_payload(gen_id, resp);
                }
                MSG_WIFI_START_RESPONSE => {
                    let status = pb_decode_status_field(&payload, 3).unwrap_or(0);
                    if status != 0 || crate::log_ts::verbose() {
                        eprintln!("[aa-bt] WifiStartResponse status={status}");
                    }
                }
                MSG_WIFI_CONNECT_STATUS => {
                    let status = pb_decode_status_field(&payload, 1).unwrap_or(0);
                    if status != 0 || crate::log_ts::verbose() {
                        eprintln!("[aa-bt] WifiConnectStatus status={status}");
                    }
                }
                other => {
                    eprintln!("[aa-bt] ignoring unknown msg_type={other} len={payload_len}");
                }
            }
        }
    }
}

/* ---- AA outbound BT probe watcher (/tmp/aa_bt_probe) ------------------------ */

pub struct AaProbeWatch {
    path: PathBuf,
    last_line: String,
}

impl Default for AaProbeWatch {
    fn default() -> Self {
        Self::new(PathBuf::from(
            std::env::var("AA_BT_PROBE_PATH").unwrap_or_else(|_| AA_BT_PROBE_PATH.to_string()),
        ))
    }
}

impl AaProbeWatch {
    pub fn new(path: PathBuf) -> Self {
        Self {
            path,
            last_line: String::new(),
        }
    }

    /// The unconsumed probe line and its canonical MAC, if any.
    fn unconsumed(&self) -> Option<(String, [u8; 6])> {
        let text = std::fs::read_to_string(&self.path).ok()?;
        let line = text.lines().next()?.trim();
        if line.is_empty() || line == self.last_line {
            return None;
        }
        let mac = line
            .split_whitespace()
            .find_map(|token| crate::wifi_ie::parse_mac(token).ok())?;
        Some((line.to_string(), mac))
    }

    /// True while Java has asked for a probe that `poll()` has not sent yet.
    /// Does not consume it.
    pub fn pending(&self) -> bool {
        is_wireless_aa_enabled() && self.unconsumed().is_some()
    }

    /// Reads `<canonical-MAC> <ts_ms> <seq>` (from Java `CarPlayBtProfileGuard.writeSignalFile`)
    /// or `<seq> <canonical-MAC>` and returns a `FRAME_CONNECT_REQUEST` targeting `SERVICE_AA`
    /// (SDK-order MAC bytes).
    pub fn poll(&mut self) -> Option<BridgeFrame> {
        if !is_wireless_aa_enabled() {
            return None;
        }
        let (line, mac) = self.unconsumed()?;
        self.last_line = line;
        /* Convert canonical presentation MAC (01:02:03:04:05:06) to Blue SDK byte order. */
        let sdk = [mac[5], mac[4], mac[3], mac[2], mac[1], mac[0]];
        Some(BridgeFrame {
            kind: TYPE_CONNECT_REQUEST,
            generation: 0,
            data: sdk.to_vec(),
        })
    }
}

pub fn encode_aa_frame(frame: &BridgeFrame) -> io::Result<Vec<u8>> {
    frame.encode_for_service(SERVICE_AA)
}

/* ---- SI GAL client (wireless Android Auto admission over SIW2/SIR2) --------- */

#[cfg(unix)]
mod si_gal {
    use super::*;

    pub struct GalAdmission {
        client: SiGalClient,
        si_epoch: u64,
        link_gen: u32,
        session_gen: u32,
        key: String,
        name: String,
    }

    impl GalAdmission {
        #[cfg(test)]
        pub fn activate(client: &SiGalClient, key: &str, name: &str) -> io::Result<Self> {
            Self::activate_retrying(client, key, name, Duration::ZERO, Duration::ZERO, || false)
                .map(|(admission, _)| admission)
        }

        /// As `activate`, asking a busy SI again (see `SiGalClient::activate_retrying`);
        /// also returns how many busy answers came first.
        pub fn activate_retrying(
            client: &SiGalClient,
            key: &str,
            name: &str,
            retry_for: Duration,
            retry_every: Duration,
            keep_trying: impl FnMut() -> bool,
        ) -> io::Result<(Self, u32)> {
            let link_gen = AA_SI_LINK_GEN.fetch_add(1, Ordering::AcqRel).max(1);
            let admitted =
                client.activate_retrying(link_gen, key, name, retry_for, retry_every, keep_trying)?;
            Ok((
                Self {
                    client: client.clone(),
                    si_epoch: admitted.epoch,
                    link_gen,
                    session_gen: admitted.session,
                    key: key.to_string(),
                    name: name.to_string(),
                },
                admitted.busy_retries,
            ))
        }

        pub fn cancel(&mut self) {
            if self.si_epoch != 0 && self.session_gen != 0 {
                let session = self.session_gen;
                self.session_gen = 0;
                if let Err(err) =
                    self.client
                        .cancel(self.si_epoch, self.link_gen, session, &self.key, &self.name)
                {
                    eprintln!("[aa-wireless] SI_CANCEL(GAL) failed: {err}");
                }
            }
        }
    }

    impl Drop for GalAdmission {
        fn drop(&mut self) {
            self.cancel();
        }
    }
}

/* ---- TCP :5277 <-> gal 127.0.0.1:19822 bridge ------------------------------- */

pub struct AaTcpBridge {
    stop: Arc<AtomicBool>,
    handle: Option<std::thread::JoinHandle<()>>,
}

impl AaTcpBridge {
    pub fn start(last_peer: Arc<Mutex<Option<String>>>) -> io::Result<Self> {
        #[cfg(unix)]
        let si_client = {
            let sock = PathBuf::from(
                std::env::var("CP_SI_CONTROL")
                    .ok()
                    .filter(|s| !s.is_empty())
                    .or_else(|| {
                        std::env::var("CARPLAY_SI_CONTROL_SOCKET")
                            .ok()
                            .filter(|s| !s.is_empty())
                    })
                    .unwrap_or_else(|| "/tmp/carplay_si_control.sock".to_string()),
            );
            Some(SiGalClient::new(sock)?)
        };
        #[cfg(unix)]
        {
            Self::start_with_si(last_peer, si_client)
        }
        #[cfg(not(unix))]
        {
            Self::start_on_client(
                &format!("0.0.0.0:{}", env_port("AA_WIRELESS_TCP_PORT", AA_TCP_PORT)),
                &format!(
                    "127.0.0.1:{}",
                    env_port("AA_WIRELESS_BRIDGE_PORT", AA_GAL_BRIDGE_PORT)
                ),
                last_peer,
            )
        }
    }

    #[cfg(unix)]
    pub fn start_with_si(
        last_peer: Arc<Mutex<Option<String>>>,
        si_client: Option<SiGalClient>,
    ) -> io::Result<Self> {
        let tcp_port = env_port("AA_WIRELESS_TCP_PORT", AA_TCP_PORT);
        let bridge_port = env_port("AA_WIRELESS_BRIDGE_PORT", AA_GAL_BRIDGE_PORT);
        Self::start_on_client(
            &format!("0.0.0.0:{tcp_port}"),
            &format!("127.0.0.1:{bridge_port}"),
            si_client,
            last_peer,
        )
    }

    pub fn start_on(
        phone_bind: &str,
        gal_bind: &str,
        si_sock: Option<PathBuf>,
        last_peer: Arc<Mutex<Option<String>>>,
    ) -> io::Result<Self> {
        #[cfg(unix)]
        {
            let si_client = match si_sock {
                Some(path) => Some(SiGalClient::new(path)?),
                None => None,
            };
            Self::start_on_client(phone_bind, gal_bind, si_client, last_peer)
        }
        #[cfg(not(unix))]
        {
            let _ = si_sock;
            Self::start_on_client(phone_bind, gal_bind, last_peer)
        }
    }

    fn start_on_client(
        phone_bind: &str,
        gal_bind: &str,
        #[cfg(unix)] si_client: Option<SiGalClient>,
        last_peer: Arc<Mutex<Option<String>>>,
    ) -> io::Result<Self> {
        let phone_listener = TcpListener::bind(phone_bind)?;
        phone_listener.set_nonblocking(true)?;
        let gal_listener = TcpListener::bind(gal_bind)?;
        gal_listener.set_nonblocking(true)?;
        verbose_log!(
            "[aa-wireless] TCP listener on {} -> gal bridge on {}",
            phone_listener.local_addr()?,
            gal_listener.local_addr()?
        );
        let stop = Arc::new(AtomicBool::new(false));
        let stop_bg = Arc::clone(&stop);
        let handle = std::thread::Builder::new()
            .name("aa-tcp-bridge".into())
            .spawn(move || {
                bridge_loop(
                    phone_listener,
                    gal_listener,
                    #[cfg(unix)]
                    si_client,
                    last_peer,
                    stop_bg,
                );
            })?;
        Ok(Self {
            stop,
            handle: Some(handle),
        })
    }
}

fn env_port(name: &str, default: u16) -> u16 {
    std::env::var(name)
        .ok()
        .and_then(|s| s.parse().ok())
        .unwrap_or(default)
}

impl Drop for AaTcpBridge {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::Release);
        if let Some(h) = self.handle.take() {
            let _ = h.join();
        }
    }
}

fn peer_key_for_tcp(last_peer: &Arc<Mutex<Option<String>>>, addr: SocketAddr) -> String {
    if let Ok(guard) = last_peer.lock() {
        if let Some(ref key) = *guard {
            return key.clone();
        }
    }
    match addr.ip() {
        std::net::IpAddr::V4(v4) => {
            let o = v4.octets();
            format!("aa:ip:{:02X}:{:02X}:{:02X}:{:02X}", o[0], o[1], o[2], o[3])
        }
        std::net::IpAddr::V6(_) => "aa:00:00:00:00:00:01".to_string(),
    }
}

/// How one AAP relay ended: who closed first and how much each side sent.
struct RelaySummary {
    ms: u128,
    reason: String,
    phone_to_gal: u64,
    gal_to_phone: u64,
    phone_idle: Option<Duration>,
}

impl RelaySummary {
    fn record_stall(&self, key: String) {
        if self.reason == GAL_CLOSED
            && self.phone_idle.is_some_and(|idle| idle >= GAL_STALL_MIN)
            && let Ok(mut peer) = AA_STALLED_PEER.lock()
        {
            *peer = Some(key);
        }
    }
}

impl std::fmt::Display for RelaySummary {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(
            f,
            "after {} ms, {}; phone->gal {} B, gal->phone {} B",
            self.ms, self.reason, self.phone_to_gal, self.gal_to_phone
        )?;
        if let Some(idle) = self.phone_idle {
            write!(f, ", last phone data {} ms before close", idle.as_millis())?;
        }
        Ok(())
    }
}

fn relay_is_idle(e: &io::Error) -> bool {
    matches!(
        e.kind(),
        io::ErrorKind::WouldBlock | io::ErrorKind::TimedOut | io::ErrorKind::Interrupted
    )
}

/// Relay AAP both ways until either side closes. `gal_first` is what gal's transport sent
/// before the relay started (its version request); it goes to the phone first.
fn relay_streams(phone: TcpStream, gal: TcpStream, gal_first: &[u8], stop: &AtomicBool) -> RelaySummary {
    let started = Instant::now();
    let _ = phone.set_nonblocking(false);
    let _ = gal.set_nonblocking(false);
    let _ = phone.set_nodelay(true);
    let _ = gal.set_nodelay(true);
    let _ = phone.set_read_timeout(Some(Duration::from_millis(250)));
    let _ = gal.set_read_timeout(Some(Duration::from_millis(250)));
    let _ = phone.set_write_timeout(Some(Duration::from_secs(5)));
    let _ = gal.set_write_timeout(Some(Duration::from_secs(5)));

    fn first_reason(slot: &Mutex<Option<String>>, why: String) {
        if let Ok(mut r) = slot.lock() {
            if r.is_none() {
                *r = Some(why);
            }
        }
    }
    let reason: Arc<Mutex<Option<String>>> = Arc::new(Mutex::new(None));
    let phone_to_gal = Arc::new(AtomicU64::new(0));
    let mut gal_to_phone = 0u64;
    if !gal_first.is_empty() {
        if let Err(e) = (&phone).write_all(gal_first) {
            let _ = phone.shutdown(std::net::Shutdown::Both);
            let _ = gal.shutdown(std::net::Shutdown::Both);
            return RelaySummary {
                ms: started.elapsed().as_millis(),
                reason: format!("phone write failed: {e}"),
                phone_to_gal: 0,
                gal_to_phone: 0,
                phone_idle: None,
            };
        }
        gal_to_phone = gal_first.len() as u64;
    }

    /* Operate on the original socket fds via Arc<TcpStream> (no try_clone()/dup()):
     * on QNX 6.5 io-pkt, send() on a dup()'d socket fd returns ENOSYS
     * (see hook/framework/bus.c). */
    let phone = Arc::new(phone);
    let gal = Arc::new(gal);
    let done = Arc::new(AtomicBool::new(false));
    let done_rx = Arc::clone(&done);
    let p_rx = Arc::clone(&phone);
    let g_tx = Arc::clone(&gal);
    let reason_rx = Arc::clone(&reason);
    let counted_rx = Arc::clone(&phone_to_gal);

    let t = match std::thread::Builder::new()
        .name("aa-relay-rx".into())
        .spawn(move || {
            let mut buf = vec![0u8; 65536];
            let mut last_rx = None;
            let why = loop {
                if done_rx.load(Ordering::Acquire) {
                    break None;
                }
                if !is_wireless_aa_enabled() {
                    break Some("wireless Android Auto switched off".to_string());
                }
                match (&*p_rx).read(&mut buf) {
                    Ok(0) => break Some("phone closed".to_string()),
                    Ok(n) => {
                        last_rx = Some(Instant::now());
                        if let Err(e) = (&*g_tx).write_all(&buf[..n]) {
                            break Some(format!("gal write failed: {e}"));
                        }
                        counted_rx.fetch_add(n as u64, Ordering::Relaxed);
                    }
                    Err(e) if relay_is_idle(&e) => continue,
                    Err(e) => break Some(format!("phone read failed: {e}")),
                }
            };
            if let Some(why) = why {
                first_reason(&reason_rx, why);
            }
            done_rx.store(true, Ordering::Release);
            let _ = g_tx.shutdown(std::net::Shutdown::Both);
            let _ = p_rx.shutdown(std::net::Shutdown::Both);
            last_rx
        }) {
        Ok(h) => h,
        Err(err) => {
            eprintln!("[aa-wireless] failed to spawn aa-relay-rx thread: {err}");
            let _ = phone.shutdown(std::net::Shutdown::Both);
            let _ = gal.shutdown(std::net::Shutdown::Both);
            return RelaySummary {
                ms: started.elapsed().as_millis(),
                reason: format!("relay thread failed: {err}"),
                phone_to_gal: 0,
                gal_to_phone,
                phone_idle: None,
            };
        }
    };

    let mut buf = vec![0u8; 65536];
    let why = loop {
        if done.load(Ordering::Acquire) {
            break None;
        }
        if stop.load(Ordering::Acquire) {
            break Some("daemon stopping".to_string());
        }
        if !is_wireless_aa_enabled() {
            break Some("wireless Android Auto switched off".to_string());
        }
        match (&*gal).read(&mut buf) {
            Ok(0) => break Some(GAL_CLOSED.to_string()),
            Ok(n) => {
                if let Err(e) = (&*phone).write_all(&buf[..n]) {
                    break Some(format!("phone write failed: {e}"));
                }
                gal_to_phone += n as u64;
            }
            Err(e) if relay_is_idle(&e) => continue,
            Err(e) => break Some(format!("gal read failed: {e}")),
        }
    };
    let ended = Instant::now();
    if let Some(why) = why {
        first_reason(&reason, why);
    }
    done.store(true, Ordering::Release);
    let _ = phone.shutdown(std::net::Shutdown::Both);
    let _ = gal.shutdown(std::net::Shutdown::Both);
    let last_rx = t.join().ok().flatten();
    let reason = reason
        .lock()
        .ok()
        .and_then(|mut r| r.take())
        .unwrap_or_else(|| "ended".to_string());
    RelaySummary {
        ms: ended.duration_since(started).as_millis(),
        reason,
        phone_to_gal: phone_to_gal.load(Ordering::Relaxed),
        gal_to_phone,
        phone_idle: last_rx.map(|at| ended.saturating_duration_since(at)),
    }
}

/// What the bridge found while waiting for gal's AAP transport.
enum GalTransport {
    /// gal's transport connection, with the first bytes it sent.
    Attached { gal: TcpStream, first: Vec<u8>, checks: u32 },
    PhoneGone { checks: u32 },
    TimedOut { checks: u32 },
    Stopped,
}

/// Accept gal's bridge connections until one speaks. Stock gal opens a USB connection per
/// job, and the shim (aa_hook/aa_wireless.c) makes each one a bridge connection: first
/// UsbdiDeviceManager's mode-switch check (attach, sees the device already in AOA mode,
/// disconnect; no transfer), then UsbdiTransport's data connection, which starts AAP with the
/// head unit's version request. Relaying the check connection ended the session after 6 ms
/// and the cancel made SI stop gal with "phone removed" (head-unit save 027). A connection
/// that closes without a byte is that check: skip it and keep the phone waiting.
fn await_gal_transport(
    gal_listener: &TcpListener,
    phone: &TcpStream,
    deadline: Instant,
    stop: &AtomicBool,
) -> GalTransport {
    let _ = phone.set_nonblocking(true);
    let mut checks = 0u32;
    let mut buf = vec![0u8; 65536];
    loop {
        if stop.load(Ordering::Acquire) || !is_wireless_aa_enabled() {
            return GalTransport::Stopped;
        }
        if Instant::now() >= deadline {
            return GalTransport::TimedOut { checks };
        }
        if !phone_still_connected(phone) {
            return GalTransport::PhoneGone { checks };
        }
        let gal = match gal_listener.accept() {
            Ok((gal, _)) => gal,
            Err(e) if e.kind() == io::ErrorKind::WouldBlock => {
                std::thread::sleep(Duration::from_millis(25));
                continue;
            }
            Err(e) => {
                eprintln!("[aa-wireless] gal bridge accept failed: {e}");
                std::thread::sleep(Duration::from_millis(100));
                continue;
            }
        };
        let _ = gal.set_nonblocking(false);
        let _ = gal.set_read_timeout(Some(Duration::from_millis(100)));
        let opened = Instant::now();
        loop {
            if stop.load(Ordering::Acquire) || !is_wireless_aa_enabled() {
                return GalTransport::Stopped;
            }
            if Instant::now() >= deadline {
                return GalTransport::TimedOut { checks };
            }
            match (&gal).read(&mut buf) {
                Ok(0) => {
                    checks += 1;
                    verbose_log!(
                        "[aa-wireless] gal closed bridge connection #{checks} after {} ms without data (USB mode-switch check); waiting for its transport",
                        opened.elapsed().as_millis()
                    );
                    break;
                }
                Ok(n) => {
                    return GalTransport::Attached { gal, first: buf[..n].to_vec(), checks };
                }
                Err(e) if relay_is_idle(&e) => {
                    if !phone_still_connected(phone) {
                        return GalTransport::PhoneGone { checks };
                    }
                }
                Err(e) => {
                    checks += 1;
                    eprintln!(
                        "[aa-wireless] gal bridge connection #{checks} failed before data: {e}; waiting for its transport"
                    );
                    break;
                }
            }
        }
    }
}

fn bridge_loop(
    phone_listener: TcpListener,
    gal_listener: TcpListener,
    #[cfg(unix)] si_client: Option<SiGalClient>,
    last_peer: Arc<Mutex<Option<String>>>,
    stop: Arc<AtomicBool>,
) {
    while !stop.load(Ordering::Acquire) {
        let (phone_stream, peer_addr) = match phone_listener.accept() {
            Ok(pair) => pair,
            Err(e) if e.kind() == io::ErrorKind::WouldBlock => {
                std::thread::sleep(Duration::from_millis(50));
                continue;
            }
            Err(e) => {
                eprintln!("[aa-wireless] phone accept error: {e}");
                std::thread::sleep(Duration::from_millis(200));
                continue;
            }
        };
        if !is_wireless_aa_enabled() {
            eprintln!("[aa-wireless] rejecting phone (wireless_aa disabled)");
            drop(phone_stream);
            continue;
        }
        let key = peer_key_for_tcp(&last_peer, peer_addr);
        verbose_log!("[aa-wireless] Android phone connected on TCP");

        // The HMI can send its manual connect while SI admission is in progress.
        // The phone is already on TCP and must not receive another invitation.
        AA_TCP_SESSION_ACTIVE.store(true, Ordering::Release);
        if let Ok(mut peer) = AA_STALLED_PEER.lock() {
            *peer = None;
        }
        #[cfg(unix)]
        let mut admission = match si_client.as_ref() {
            Some(client) if client.socket_path().exists() => {
                /* Drain any stale pre-existing local gal connection before SI spawns a new gal. */
                while let Ok((stale, _)) = gal_listener.accept() {
                    drop(stale);
                }
                /* SI answers busy during the last-used phone's cold-start grace or while
                 * another phone owns it: hold the phone's socket and ask again for a while. */
                let _ = phone_stream.set_nonblocking(true);
                let mut busy_logged = false;
                let keep_trying = || {
                    if !busy_logged {
                        busy_logged = true;
                        verbose_log!(
                            "[aa-wireless] SI busy for wireless GAL; retrying for up to {}s",
                            GAL_ADMISSION_RETRY_FOR.as_secs()
                        );
                    }
                    !stop.load(Ordering::Acquire)
                        && is_wireless_aa_enabled()
                        && phone_still_connected(&phone_stream)
                };
                match si_gal::GalAdmission::activate_retrying(
                    client,
                    &key,
                    "Android Auto",
                    GAL_ADMISSION_RETRY_FOR,
                    GAL_ADMISSION_RETRY_EVERY,
                    keep_trying,
                ) {
                    Ok((a, busy_retries)) => {
                        verbose_log!(
                            "[aa-wireless] SI admitted wireless GAL{}",
                            if busy_retries > 0 {
                                format!(" after {busy_retries} busy answer(s)")
                            } else {
                                String::new()
                            }
                        );
                        Some(a)
                    }
                    Err(err) => {
                        note_si_refusal(err.kind());
                        eprintln!("[aa-wireless] SI refused wireless GAL: {err}");
                        drop(phone_stream);
                        AA_TCP_SESSION_ACTIVE.store(false, Ordering::Release);
                        continue;
                    }
                }
            }
            _ => None,
        };

        let deadline = Instant::now() + GAL_TRANSPORT_WAIT;
        match await_gal_transport(&gal_listener, &phone_stream, deadline, &stop) {
            GalTransport::Attached { gal, first, checks } => {
                eprintln!(
                    "[aa-wireless] gal wireless transport attached{}; pumping AAP stream",
                    if checks > 0 {
                        format!(" after {checks} closed USB check connection(s)")
                    } else {
                        String::new()
                    }
                );
                AA_RELAY_ACTIVE.store(true, Ordering::Release);
                let summary = relay_streams(phone_stream, gal, &first, &stop);
                AA_RELAY_ACTIVE.store(false, Ordering::Release);
                summary.record_stall(key);
                eprintln!("[aa-wireless] AAP wireless session ended {summary}");
            }
            GalTransport::PhoneGone { checks } => {
                eprintln!(
                    "[aa-wireless] phone hung up before gal's transport spoke ({checks} closed gal connection(s))"
                );
                drop(phone_stream);
            }
            GalTransport::TimedOut { checks } => {
                eprintln!(
                    "[aa-wireless] timed out waiting for gal's transport on the local bridge ({checks} closed gal connection(s))"
                );
                drop(phone_stream);
            }
            GalTransport::Stopped => drop(phone_stream),
        }
        #[cfg(unix)]
        if let Some(ref mut adm) = admission {
            adm.cancel();
        }
        AA_TCP_SESSION_ACTIVE.store(false, Ordering::Release);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use iap2_csm::messages::identification::EngineType;

    fn test_config() -> Config {
        Config {
            name: "Audi MMI".into(),
            language: "en".into(),
            supported_languages: vec!["en".into()],
            vehicle_display_name: "Audi".into(),
            manufacturer: "Audi".into(),
            model: "MHI2Q".into(),
            serial: "SERIAL123".into(),
            firmware: "1.0".into(),
            hardware: "1.0".into(),
            bt_mac: [0x11, 0x22, 0x33, 0x44, 0x55, 0x66],
            ssid: "Audi_MMI_5566".into(),
            passphrase: "testpassphrase".into(),
            channel: 6,
            ip_address: "10.173.189.1".into(),
            airplay_port: 5000,
            device_id: "AA:BB:CC:DD:EE:FF".into(),
            pairing_id: None,
            source_version: "210.81".into(),
            vehicle_engine: EngineType::Gas,
        }
    }

    #[test]
    fn bt_handshake_sends_start_info_and_version_responses() {
        let _g = AA_TEST_GUARD.lock().unwrap();
        set_wireless_aa_enabled(true);
        let cfg = test_config();
        let last_peer = Arc::new(Mutex::new(None));
        let mut sess = AaBtSession::new(Arc::clone(&last_peer));

        sess.handle_frame(
            BridgeFrame {
                kind: TYPE_CONNECTED,
                generation: 9,
                data: vec![0x06, 0x05, 0x04, 0x03, 0x02, 0x01],
            },
            &cfg,
            100,
        );
        sess.poll_start(&cfg, 100, || false);
        assert!(sess.next_outbound().is_none());
        sess.poll_start(&cfg, 500, || true);
        let start = sess.next_outbound().expect("WifiStartRequest expected");
        assert_eq!(start.kind, TYPE_DATA);
        assert_eq!(start.generation, 9);
        assert_eq!(u16::from_be_bytes([start.data[2], start.data[3]]), MSG_WIFI_START_REQUEST);
        assert!(start.data.windows(cfg.ip_address.len()).any(|w| w == cfg.ip_address.as_bytes()));

        /* Send fragmented WifiInfoRequest (len=0, type=2) across 2 RFCOMM frames. */
        let info_req = encode_bt_message(MSG_WIFI_INFO_REQUEST, &[]);
        sess.handle_frame(
            BridgeFrame {
                kind: TYPE_DATA,
                generation: 9,
                data: info_req[..2].to_vec(),
            },
            &cfg,
            100,
        );
        assert!(sess.next_outbound().is_none());
        sess.handle_frame(
            BridgeFrame {
                kind: TYPE_DATA,
                generation: 9,
                data: info_req[2..].to_vec(),
            },
            &cfg,
            100,
        );
        let info_resp = sess.next_outbound().expect("WifiInfoResponse expected");
        assert_eq!(u16::from_be_bytes([info_resp.data[2], info_resp.data[3]]), MSG_WIFI_INFO_RESPONSE);
        assert!(info_resp.data.windows(cfg.ssid.len()).any(|w| w == cfg.ssid.as_bytes()));
        assert!(info_resp.data.windows(cfg.passphrase.len()).any(|w| w == cfg.passphrase.as_bytes()));
        assert!(info_resp.data.windows(cfg.device_id.len()).any(|w| w == cfg.device_id.as_bytes()));

        /* WifiVersionRequest -> WifiVersionResponse */
        let ver_req = encode_bt_message(MSG_WIFI_VERSION_REQUEST, &[]);
        sess.handle_frame(
            BridgeFrame {
                kind: TYPE_DATA,
                generation: 9,
                data: ver_req,
            },
            &cfg,
            100,
        );
        let ver_resp = sess.next_outbound().expect("WifiVersionResponse expected");
        assert_eq!(u16::from_be_bytes([ver_resp.data[2], ver_resp.data[3]]), MSG_WIFI_VERSION_RESPONSE);
        assert_eq!(
            last_peer.lock().unwrap().as_deref(),
            Some("aa:06:05:04:03:02:01")
        );
    }

    #[test]
    fn wifi_invitation_waits_for_hmi_and_retries_only_the_tapped_idle_phone() {
        let _g = AA_TEST_GUARD.lock().unwrap();
        set_wireless_aa_enabled(true);
        let cfg = test_config();
        let mut session = AaBtSession::new(Arc::new(Mutex::new(None)));
        let connected = BridgeFrame { kind: TYPE_CONNECTED, generation: 1, data: vec![1; 6] };
        let key = aa_peer_key_from_sdk_address([1; 6]);
        session.handle_frame(connected.clone(), &cfg, 0);
        session.poll_start(&cfg, 29_999, || false);
        assert!(session.next_outbound().is_none());
        session.poll_start(&cfg, 30_000, || false);
        let initial = session.next_outbound().unwrap();
        session.manual_start(&key, &cfg, 30_001);
        session.manual_start("aa:02:02:02:02:02:02", &cfg, 45_000);
        AA_TCP_SESSION_ACTIVE.store(true, Ordering::Release);
        session.manual_start(&key, &cfg, 45_000);
        AA_TCP_SESSION_ACTIVE.store(false, Ordering::Release);
        assert!(session.next_outbound().is_none());
        session.manual_start(&key, &cfg, 45_000);
        assert_eq!(session.next_outbound().unwrap(), initial);
        session.poll_start(&cfg, 46_000, || true);
        assert!(session.next_outbound().is_none());
        session.handle_frame(connected, &cfg, 50_000);
        session.handle_frame(BridgeFrame { kind: TYPE_DISCONNECTED, generation: 1, data: vec![] }, &cfg, 51_000);
        session.poll_start(&cfg, 81_000, || true);
        assert!(session.next_outbound().is_none());
    }

    /// Save 030: BT HFP/RFCOMM can drop and reconnect mid-session while AAP TCP
    /// stays live on Wi-Fi. Re-inviting on the new RFCOMM channel makes the phone
    /// tear down its working TCP connection.
    #[test]
    fn rfcomm_reconnect_during_active_tcp_session_suppresses_wifi_start_request() {
        let _g = AA_TEST_GUARD.lock().unwrap_or_else(|e| e.into_inner());
        struct Reset;
        impl Drop for Reset {
            fn drop(&mut self) {
                AA_TCP_SESSION_ACTIVE.store(false, Ordering::Release);
                set_wireless_aa_enabled(true);
            }
        }
        let _reset = Reset;
        set_wireless_aa_enabled(true);
        let cfg = test_config();
        let active_key = aa_peer_key_from_sdk_address([0x02, 0x00, 0x00, 0xaa, 0x00, 0x01]);
        let last_peer = Arc::new(Mutex::new(Some(active_key.clone())));
        let mut session = AaBtSession::new(Arc::clone(&last_peer));

        // 1. Mid-session RFCOMM reconnect from the same phone must not send WifiStartRequest.
        AA_TCP_SESSION_ACTIVE.store(true, Ordering::Release);
        session.handle_frame(
            BridgeFrame {
                kind: TYPE_CONNECTED,
                generation: 7,
                data: vec![0x02, 0x00, 0x00, 0xaa, 0x00, 0x01],
            },
            &cfg,
            120_716,
        );
        session.poll_start(&cfg, 120_717, || true);
        session.poll_start(&cfg, 160_000, || true);
        assert!(session.next_outbound().is_none(), "no WifiStartRequest while TCP is active");
        assert_eq!(session.generation(), Some(7));

        // 2. A second Android phone connecting RFCOMM mid-session must neither invite nor clobber last_peer.
        session.handle_frame(
            BridgeFrame {
                kind: TYPE_CONNECTED,
                generation: 8,
                data: vec![1, 2, 3, 4, 5, 6],
            },
            &cfg,
            125_000,
        );
        session.poll_start(&cfg, 125_001, || true);
        assert!(session.next_outbound().is_none());
        assert_eq!(last_peer.lock().unwrap().as_deref(), Some(active_key.as_str()));

        // 3. Even if TCP becomes active between TYPE_CONNECTED and poll_start, poll_start cancels the invite.
        AA_TCP_SESSION_ACTIVE.store(false, Ordering::Release);
        session.handle_frame(
            BridgeFrame {
                kind: TYPE_CONNECTED,
                generation: 9,
                data: vec![0x02, 0x00, 0x00, 0xaa, 0x00, 0x01],
            },
            &cfg,
            130_000,
        );
        AA_TCP_SESSION_ACTIVE.store(true, Ordering::Release);
        session.poll_start(&cfg, 130_005, || true);
        assert!(session.next_outbound().is_none(), "poll_start must not fire once TCP is active");

        // 4. Once TCP later ends, an explicit manual tap on the retained channel still invites.
        AA_TCP_SESSION_ACTIVE.store(false, Ordering::Release);
        session.poll_start(&cfg, 135_000, || true);
        assert!(session.next_outbound().is_none(), "suppressed invite must not auto-fire after session ends");
        session.manual_start(&active_key, &cfg, 135_001);
        let invite = session.next_outbound().expect("manual tap on idle channel should invite");
        assert_eq!(u16::from_be_bytes([invite.data[2], invite.data[3]]), MSG_WIFI_START_REQUEST);
    }

    #[test]
    fn disabled_wireless_aa_rejects_incoming_rfcomm() {
        let _g = AA_TEST_GUARD.lock().unwrap();
        set_wireless_aa_enabled(false);
        let cfg = test_config();
        let mut sess = AaBtSession::new(Arc::new(Mutex::new(None)));
        sess.handle_frame(
            BridgeFrame {
                kind: TYPE_CONNECTED,
                generation: 3,
                data: vec![1, 2, 3, 4, 5, 6],
            },
            &cfg,
            100,
        );
        let reply = sess.next_outbound().expect("disconnect expected");
        assert_eq!(reply.kind, TYPE_DISCONNECTED);
        assert_eq!(reply.generation, 3);
        set_wireless_aa_enabled(true);
    }

    #[test]
    fn aa_probe_watch_parses_java_signal_and_deduplicates() {
        let _g = AA_TEST_GUARD.lock().unwrap();
        set_wireless_aa_enabled(true);
        let path = std::env::temp_dir().join(format!("aa_probe_test_{}", std::process::id()));
        std::fs::write(&path, "01:02:03:04:05:06 1700000000000 1\n").unwrap();
        let mut watch = AaProbeWatch::new(path.clone());
        let f = watch.poll().expect("first probe expected");
        assert_eq!(f.kind, TYPE_CONNECT_REQUEST);
        assert_eq!(f.data, vec![0x06, 0x05, 0x04, 0x03, 0x02, 0x01]);
        assert!(watch.poll().is_none(), "duplicate line must be ignored");
        std::fs::write(&path, "01:02:03:04:05:06 1700000001000 2\n").unwrap();
        assert!(watch.poll().is_some(), "new seq must trigger again");
        let _ = std::fs::remove_file(&path);
    }

    #[test]
    fn aa_probe_pending_reports_unconsumed_line_without_consuming_it() {
        let _g = AA_TEST_GUARD.lock().unwrap_or_else(|e| e.into_inner());
        struct Reenable;
        impl Drop for Reenable {
            fn drop(&mut self) {
                set_wireless_aa_enabled(true);
            }
        }
        let _reenable = Reenable;
        set_wireless_aa_enabled(true);
        let path = std::env::temp_dir().join(format!("aa_probe_pending_{}", std::process::id()));
        let _ = std::fs::remove_file(&path);
        let mut watch = AaProbeWatch::new(path.clone());
        assert!(!watch.pending(), "no file, nothing pending");
        std::fs::write(&path, "no-mac-here 1700000000000 1\n").unwrap();
        assert!(!watch.pending(), "a line without a MAC is not a probe");
        std::fs::write(&path, "01:02:03:04:05:06 1700000000000 1\n").unwrap();
        assert!(watch.pending());
        assert!(watch.pending(), "pending() must not consume the line");
        let f = watch.poll().expect("pending line must still be polled");
        assert_eq!(f.data, vec![0x06, 0x05, 0x04, 0x03, 0x02, 0x01]);
        assert!(!watch.pending(), "polled line is no longer pending");
        std::fs::write(&path, "01:02:03:04:05:06 1700000001000 2\n").unwrap();
        assert!(watch.pending(), "a new line is pending again");
        set_wireless_aa_enabled(false);
        assert!(!watch.pending(), "wireless AA off: nothing pending");
        assert!(watch.poll().is_none());
        set_wireless_aa_enabled(true);
        assert!(watch.pending(), "switching AA off did not consume the line");
        let _ = std::fs::remove_file(&path);
    }

    #[test]
    fn tcp_bridge_relays_bidirectional_aap_bytes() {
        let _g = AA_TEST_GUARD.lock().unwrap();
        set_wireless_aa_enabled(true);
        let phone_l = TcpListener::bind("127.0.0.1:0").unwrap();
        let phone_addr = phone_l.local_addr().unwrap();
        drop(phone_l);
        let gal_l = TcpListener::bind("127.0.0.1:0").unwrap();
        let gal_addr = gal_l.local_addr().unwrap();
        drop(gal_l);

        let bridge = AaTcpBridge::start_on(
            &phone_addr.to_string(),
            &gal_addr.to_string(),
            None,
            Arc::new(Mutex::new(Some("aa:01:02:03:04:05:06".into()))),
        )
        .unwrap();

        let mut phone = TcpStream::connect(phone_addr).unwrap();
        let mut gal = TcpStream::connect(gal_addr).unwrap();
        /* The head unit speaks first in AAP (version request). */
        gal.write_all(b"AAP-GAL-TO-PHONE").unwrap();
        let mut buf = [0u8; 16];
        phone.read_exact(&mut buf).unwrap();
        assert_eq!(&buf, b"AAP-GAL-TO-PHONE");

        phone.write_all(b"AAP-PHONE-TO-GAL").unwrap();
        gal.read_exact(&mut buf).unwrap();
        assert_eq!(&buf, b"AAP-PHONE-TO-GAL");

        drop(phone);
        drop(gal);
        drop(bridge);
    }

    /* Save 027: gal's mode-switch check opens and closes a bridge connection without a byte
     * before its transport connects. The phone must stay up for the transport. */
    #[test]
    fn tcp_bridge_skips_gal_usb_check_connection_and_relays_its_transport() {
        let _g = AA_TEST_GUARD.lock().unwrap();
        set_wireless_aa_enabled(true);
        let phone_l = TcpListener::bind("127.0.0.1:0").unwrap();
        let phone_addr = phone_l.local_addr().unwrap();
        drop(phone_l);
        let gal_l = TcpListener::bind("127.0.0.1:0").unwrap();
        let gal_addr = gal_l.local_addr().unwrap();
        drop(gal_l);

        let bridge = AaTcpBridge::start_on(
            &phone_addr.to_string(),
            &gal_addr.to_string(),
            None,
            Arc::new(Mutex::new(Some("aa:01:02:03:04:05:06".into()))),
        )
        .unwrap();

        let mut phone = TcpStream::connect(phone_addr).unwrap();
        phone.write_all(b"EARLY").unwrap(); /* held until gal's transport speaks */
        /* The USB mode-switch check; accepted first (the listen queue is FIFO). No sleep:
         * the bridge's session flag is global and lib.rs tests read it. */
        drop(TcpStream::connect(gal_addr).unwrap());
        let mut transport = TcpStream::connect(gal_addr).unwrap();
        transport.write_all(b"VERSION-REQUEST").unwrap();
        let mut buf = [0u8; 15];
        phone.read_exact(&mut buf).unwrap();
        assert_eq!(&buf, b"VERSION-REQUEST");
        let mut early = [0u8; 5];
        transport.read_exact(&mut early).unwrap();
        assert_eq!(&early, b"EARLY", "nothing the phone sent went to the check connection");
        phone.write_all(b"VERSION-RESPONSE").unwrap();
        let mut resp = [0u8; 16];
        transport.read_exact(&mut resp).unwrap();
        assert_eq!(&resp, b"VERSION-RESPONSE");

        drop(phone);
        drop(transport);
        drop(bridge);
    }

    #[test]
    fn gal_transport_wait_reports_phone_hangup_and_timeout() {
        let _g = AA_TEST_GUARD.lock().unwrap();
        set_wireless_aa_enabled(true);
        let stop = AtomicBool::new(false);
        let gal_l = TcpListener::bind("127.0.0.1:0").unwrap();
        gal_l.set_nonblocking(true).unwrap();
        let phone_l = TcpListener::bind("127.0.0.1:0").unwrap();

        let phone_client = TcpStream::connect(phone_l.local_addr().unwrap()).unwrap();
        let (phone, _) = phone_l.accept().unwrap();
        let deadline = Instant::now() + Duration::from_millis(400);
        match await_gal_transport(&gal_l, &phone, deadline, &stop) {
            GalTransport::TimedOut { checks: 0 } => {}
            _ => panic!("no gal connection: timed out"),
        }

        drop(TcpStream::connect(gal_l.local_addr().unwrap()).unwrap());
        drop(phone_client);
        let deadline = Instant::now() + Duration::from_secs(5);
        match await_gal_transport(&gal_l, &phone, deadline, &stop) {
            GalTransport::PhoneGone { .. } => {}
            _ => panic!("phone hung up"),
        }
    }

    #[cfg(unix)]
    #[test]
    fn gal_admission_shares_daemon_epoch_and_cancels_on_drop() {
        use std::os::unix::net::UnixListener;
        let path = std::env::temp_dir().join(format!(
            "aa_gal_shared_epoch_{}.sock",
            std::process::id()
        ));
        let _ = std::fs::remove_file(&path);
        let listener = UnixListener::bind(&path).unwrap();
        let seen = Arc::new(Mutex::new(Vec::<(u8, u8, u32, u32)>::new()));
        let seen_srv = Arc::clone(&seen);
        let srv = std::thread::spawn(move || {
            for _ in 0..4 {
                let (mut s, _) = listener.accept().unwrap();
                let mut req = [0u8; 192];
                s.read_exact(&mut req).unwrap();
                let op = req[5];
                let flags = req[6];
                let req_id = u32::from_le_bytes(req[12..16].try_into().unwrap());
                let daemon = u32::from_le_bytes(req[24..28].try_into().unwrap());
                seen_srv.lock().unwrap().push((op, flags, req_id, daemon));
                let mut rep = [0u8; 192];
                rep[0..4].copy_from_slice(b"SIR2");
                rep[4] = 2;
                rep[5] = op;
                rep[8..12].copy_from_slice(&(192u32).to_le_bytes());
                rep[12..16].copy_from_slice(&req_id.to_le_bytes());
                rep[16..24].copy_from_slice(&(0x1122334455667788u64).to_le_bytes());
                rep[32..36].copy_from_slice(&0u32.to_le_bytes()); // SI_OK
                rep[36..40].copy_from_slice(&101u32.to_le_bytes()); // device
                rep[40..44].copy_from_slice(&7u32.to_le_bytes()); // session
                s.write_all(&rep).unwrap();
            }
        });

        let cp = crate::si_control::SiReceiverControl::new(&path, 5000).unwrap();
        let gal_client = cp.gal_client();
        {
            let _adm = si_gal::GalAdmission::activate(
                &gal_client,
                "aa:11:22:33:44:55:66",
                "Android Auto",
            )
            .unwrap();
        } // Drop must emit SI_REMOVE(FLAG_APP_GAL)
        srv.join().unwrap();
        let _ = std::fs::remove_file(&path);

        let log = seen.lock().unwrap();
        assert_eq!(log.len(), 4);
        assert_eq!(log[0].0, 1); // HELLO
        assert_eq!((log[1].0, log[1].1), (3, 0x10)); // UPSERT + GAL
        assert_eq!((log[2].0, log[2].1), (4, 0x10)); // ACTIVATE + GAL
        assert_eq!((log[3].0, log[3].1), (6, 0x10)); // REMOVE + GAL
        assert_gal_epoch_and_ids(&log);
    }

    #[cfg(unix)]
    fn assert_gal_epoch_and_ids(log: &[(u8, u8, u32, u32)]) {
        let epoch0 = log[0].3;
        assert!(epoch0 != 0);
        for i in 0..log.len() {
            assert_eq!(log[i].3, epoch0, "daemon_epoch must stay constant");
            if i > 0 {
                assert!(log[i].2 > log[i - 1].2, "request_id must increase strictly");
            }
        }
    }

    /// Fake SI answering `busy_op` (3=UPSERT or 4=ACTIVATE) with SI_BUSY `busy` times
    /// (u32::MAX: always), every other request with SI_OK; serves at most `requests` requests,
    /// stopping after a CANCEL (5) or FORGET_PEER (12), and records (op, flags, id, daemon).
    #[cfg(unix)]
    fn busy_si_on_op(
        tag: &str,
        busy_op: u8,
        busy: u32,
        requests: usize,
    ) -> (
        PathBuf,
        Arc<Mutex<Vec<(u8, u8, u32, u32)>>>,
        std::thread::JoinHandle<()>,
    ) {
        use std::os::unix::net::UnixListener;
        let path = std::env::temp_dir().join(format!("aa_gal_{tag}_{}.sock", std::process::id()));
        let _ = std::fs::remove_file(&path);
        let listener = UnixListener::bind(&path).unwrap();
        let seen = Arc::new(Mutex::new(Vec::<(u8, u8, u32, u32)>::new()));
        let seen_srv = Arc::clone(&seen);
        let srv = std::thread::spawn(move || {
            let mut busy_left = busy;
            for _ in 0..requests {
                let (mut s, _) = listener.accept().unwrap();
                let mut req = [0u8; 192];
                s.read_exact(&mut req).unwrap();
                let op = req[5];
                let flags = req[6];
                let req_id = u32::from_le_bytes(req[12..16].try_into().unwrap());
                let daemon = u32::from_le_bytes(req[24..28].try_into().unwrap());
                seen_srv.lock().unwrap().push((op, flags, req_id, daemon));
                let result = if op == busy_op && busy_left > 0 {
                    if busy_left != u32::MAX {
                        busy_left -= 1;
                    }
                    3u32 // SI_BUSY
                } else {
                    0u32
                };
                let mut rep = [0u8; 192];
                rep[0..4].copy_from_slice(b"SIR2");
                rep[4] = 2;
                rep[5] = op;
                rep[8..12].copy_from_slice(&(192u32).to_le_bytes());
                rep[12..16].copy_from_slice(&req_id.to_le_bytes());
                rep[16..24].copy_from_slice(&(0x1122334455667788u64).to_le_bytes());
                rep[32..36].copy_from_slice(&result.to_le_bytes());
                rep[36..40].copy_from_slice(&101u32.to_le_bytes());
                rep[40..44].copy_from_slice(&7u32.to_le_bytes());
                s.write_all(&rep).unwrap();
                if op == 5 || op == 6 || op == 12 {
                    break;
                }
            }
        });
        (path, seen, srv)
    }

    #[cfg(unix)]
    fn busy_si(
        tag: &str,
        busy: u32,
        requests: usize,
    ) -> (
        PathBuf,
        Arc<Mutex<Vec<(u8, u8, u32, u32)>>>,
        std::thread::JoinHandle<()>,
    ) {
        busy_si_on_op(tag, 4, busy, requests)
    }

    #[cfg(unix)]
    #[test]
    fn gal_admission_waits_out_a_busy_si_then_cancels_on_drop() {
        // Save 024: SI answered busy 70 ms after the Android phone appeared (the last-used
        // iPhone's 6 s grace) and the phone was dropped. Two busy answers, then admitted.
        let (path, seen, srv) = busy_si("busy_then_ok", 2, 64);
        let cp = crate::si_control::SiReceiverControl::new(&path, 5000).unwrap();
        let gal_client = cp.gal_client();
        let mut asked = 0;
        {
            let (_adm, busy) = si_gal::GalAdmission::activate_retrying(
                &gal_client,
                "aa:02:11:22:33:44:55",
                "Android Auto",
                Duration::from_secs(5),
                Duration::from_millis(10),
                || {
                    asked += 1;
                    true
                },
            )
            .unwrap();
            assert_eq!(busy, 2);
        }
        srv.join().unwrap();
        let _ = std::fs::remove_file(&path);
        assert_eq!(asked, 2, "the phone check runs once per busy answer");
        let log = seen.lock().unwrap();
        let ops: Vec<(u8, u8)> = log.iter().map(|e| (e.0, e.1)).collect();
        assert_eq!(ops, vec![(1, 0), (3, 0x10), (4, 0x10), (4, 0x10), (4, 0x10), (6, 0x10)]);
        assert_gal_epoch_and_ids(&log);
    }

    #[cfg(unix)]
    #[test]
    fn gal_admission_that_stays_busy_removes_the_device_from_si() {
        // Never admitted within the window: the idle device must not stay in SI, or the
        // HMI offers it as a new device (save 024: "use Baidu CarLife?").
        let (path, seen, srv) = busy_si("always_busy", u32::MAX, 64);
        let cp = crate::si_control::SiReceiverControl::new(&path, 5000).unwrap();
        let gal_client = cp.gal_client();
        let err = si_gal::GalAdmission::activate_retrying(
            &gal_client,
            "aa:02:11:22:33:44:55",
            "Android Auto",
            Duration::from_millis(45),
            Duration::from_millis(10),
            || true,
        )
        .err()
        .expect("a phone SI never admits is refused");
        assert_eq!(err.kind(), io::ErrorKind::WouldBlock);
        srv.join().unwrap();
        let _ = std::fs::remove_file(&path);
        let log = seen.lock().unwrap();
        let ops: Vec<u8> = log.iter().map(|e| e.0).collect();
        assert_eq!(ops.first(), Some(&1));
        assert_eq!(ops.last(), Some(&6), "SI_REMOVE (not FORGET_PEER) after the last busy answer: {ops:?}");
        let activations = ops.iter().filter(|&&op| op == 4).count();
        assert!((2..=5).contains(&activations), "bounded retries: {ops:?}");
        assert_gal_epoch_and_ids(&log);
    }

    #[cfg(unix)]
    #[test]
    fn gal_admission_retries_busy_upsert_while_prior_gal_drains() {
        // Save 030: phone reconnected TCP 14 ms after the previous session ended, while
        // the prior gal child was still exiting (~170 ms) and SI answered UPSERT with SI_BUSY.
        let (path, seen, srv) = busy_si_on_op("upsert_busy_then_ok", 3, 2, 64);
        let cp = crate::si_control::SiReceiverControl::new(&path, 5000).unwrap();
        let gal_client = cp.gal_client();
        let mut asked = 0;
        {
            let (_adm, busy) = si_gal::GalAdmission::activate_retrying(
                &gal_client,
                "aa:02:00:00:AA:00:01",
                "Android Auto",
                Duration::from_secs(5),
                Duration::from_millis(10),
                || {
                    asked += 1;
                    true
                },
            )
            .unwrap();
            assert_eq!(busy, 2);
        }
        srv.join().unwrap();
        let _ = std::fs::remove_file(&path);
        assert_eq!(asked, 2, "keep_trying runs once per busy UPSERT");
        let log = seen.lock().unwrap();
        let ops: Vec<(u8, u8)> = log.iter().map(|e| (e.0, e.1)).collect();
        assert_eq!(
            ops,
            vec![(1, 0), (3, 0x10), (3, 0x10), (3, 0x10), (4, 0x10), (6, 0x10)]
        );
        assert_gal_epoch_and_ids(&log);
    }

    #[cfg(unix)]
    #[test]
    fn gal_admission_upsert_staying_busy_does_not_forget_active_peer() {
        // If UPSERT never succeeds (another session still owns the phone), never emit
        // FORGET_PEER, which would cancel that active session.
        let (path, seen, srv) = busy_si_on_op("upsert_always_busy", 3, u32::MAX, 3);
        let cp = crate::si_control::SiReceiverControl::new(&path, 5000).unwrap();
        let gal_client = cp.gal_client();
        let mut checks = 0;
        let err = si_gal::GalAdmission::activate_retrying(
            &gal_client,
            "aa:02:00:00:AA:00:01",
            "Android Auto",
            Duration::from_secs(5),
            Duration::from_millis(10),
            || {
                checks += 1;
                checks < 2
            },
        )
        .err()
        .expect("busy UPSERT should return error once keep_trying stops");
        assert_eq!(err.kind(), io::ErrorKind::WouldBlock);
        srv.join().unwrap();
        let _ = std::fs::remove_file(&path);
        let log = seen.lock().unwrap();
        let ops: Vec<u8> = log.iter().map(|e| e.0).collect();
        assert_eq!(ops, vec![1, 3, 3], "no FORGET_PEER after busy UPSERT: {ops:?}");
        assert_gal_epoch_and_ids(&log);
    }

    #[cfg(unix)]
    #[test]
    fn gal_admission_stops_retrying_when_the_phone_hangs_up() {
        let (path, seen, srv) = busy_si("phone_gone", u32::MAX, 64);
        let cp = crate::si_control::SiReceiverControl::new(&path, 5000).unwrap();
        let gal_client = cp.gal_client();
        let mut checks = 0;
        let err = si_gal::GalAdmission::activate_retrying(
            &gal_client,
            "aa:02:11:22:33:44:55",
            "Android Auto",
            Duration::from_secs(10),
            Duration::from_millis(10),
            || {
                checks += 1;
                checks < 2 // the phone closes its socket during the wait
            },
        )
        .err()
        .expect("no admission once the phone is gone");
        assert_eq!(err.kind(), io::ErrorKind::WouldBlock);
        srv.join().unwrap();
        let _ = std::fs::remove_file(&path);
        let ops: Vec<u8> = seen.lock().unwrap().iter().map(|e| e.0).collect();
        assert_eq!(ops, vec![1, 3, 4, 4, 6]);
    }

    #[cfg(unix)]
    #[test]
    fn forget_announces_the_phone_then_forgets_it() {
        // aa_cleanup: SI only knows phones announced since it started, so UPSERT, then
        // FORGET_PEER, which needs no session match (REMOVE did, save 025).
        let (path, seen, srv) = busy_si("forget", 0, 64);
        let cp = crate::si_control::SiReceiverControl::new(&path, 5000).unwrap();
        let device = cp.gal_client().forget("aa:02:11:22:33:44:55", "Android Auto").unwrap();
        srv.join().unwrap();
        let _ = std::fs::remove_file(&path);
        assert_eq!(device, 101);
        let log = seen.lock().unwrap();
        let ops: Vec<(u8, u8)> = log.iter().map(|e| (e.0, e.1)).collect();
        assert_eq!(ops, vec![(1, 0), (3, 0x10), (12, 0)]);
        assert_gal_epoch_and_ids(&log);
    }

    #[test]
    fn si_key_for_phone_accepts_daemon_keys_and_shown_addresses() {
        // The MMI shows a phone with the key's bytes reversed (saves 024/025): 55:44:33:22:11:02 is aa:02:11:22:33:44:55.
        assert_eq!(si_key_for_phone("aa:02:11:22:33:44:55").as_deref(), Some("aa:02:11:22:33:44:55"));
        assert_eq!(si_key_for_phone(" aa:02:11:22:33:44:55\n").as_deref(), Some("aa:02:11:22:33:44:55"));
        assert_eq!(si_key_for_phone("55:44:33:22:11:02").as_deref(), Some("aa:02:11:22:33:44:55"));
        assert_eq!(si_key_for_phone("55:44:33:22:11:02").as_deref(), Some("aa:02:11:22:33:44:55"));
        // An address that starts with "AA" is an address, not a key.
        assert_eq!(si_key_for_phone("AA:BB:CC:DD:EE:FF").as_deref(), Some("aa:FF:EE:DD:CC:BB:AA"));
        assert_eq!(si_key_for_phone("bt:02:AA:BB:CC:DD:EE"), None);
        assert_eq!(si_key_for_phone("aa:02:11:22:33:44:ZZ"), None);
        assert_eq!(si_key_for_phone("Pixel 6"), None);
        assert_eq!(si_key_for_phone(""), None);
    }

    #[cfg(unix)]
    #[test]
    fn phone_socket_check_tells_open_from_closed() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let phone = TcpStream::connect(listener.local_addr().unwrap()).unwrap();
        let (server_side, _) = listener.accept().unwrap();
        server_side.set_nonblocking(true).unwrap();
        assert!(phone_still_connected(&server_side), "idle open socket");
        (&phone).write_all(b"v").unwrap();
        std::thread::sleep(Duration::from_millis(20));
        assert!(phone_still_connected(&server_side), "pending data is not consumed");
        let mut first = [0u8; 1];
        server_side.set_nonblocking(false).unwrap();
        (&server_side).read_exact(&mut first).unwrap();
        assert_eq!(&first, b"v", "peek left the byte for the relay");
        server_side.set_nonblocking(true).unwrap();
        drop(phone);
        std::thread::sleep(Duration::from_millis(20));
        assert!(!phone_still_connected(&server_side), "closed by the phone");
    }

    struct RestoreAaGlobals;
    impl Drop for RestoreAaGlobals {
        fn drop(&mut self) {
            *AA_STALLED_PEER.lock().unwrap() = None;
            AA_TCP_SESSION_ACTIVE.store(false, Ordering::Release);
            set_wireless_aa_enabled(true);
        }
    }

    #[test]
    fn forgetting_aa_drops_only_matching_pending_invites() {
        let _guard = AA_TEST_GUARD.lock().unwrap();
        let _restore = RestoreAaGlobals;
        set_wireless_aa_enabled(true);
        AA_TCP_SESSION_ACTIVE.store(false, Ordering::Release);
        let sdk = [6, 5, 4, 3, 2, 1];
        let key = aa_peer_key_from_sdk_address(sdk);
        let peer = Arc::new(Mutex::new(Some(key.clone())));
        let mut session = AaBtSession::new(peer.clone());
        session.peer_key = Some(key.clone());
        session.pending_start_since = Some(42);
        let path = std::env::temp_dir().join(format!("aa-forget-{}", std::process::id()));
        std::fs::write(&path, "01:02:03:04:05:06 1000 1").unwrap();
        let mut probe = AaProbeWatch::new(path.clone());
        session.forget_peer("aa:01:02:03:04:05:06", &mut probe);
        assert!(probe.pending() && session.pending_start_since.is_some());
        session.forget_peer(&key, &mut probe);
        assert!(!probe.pending() && session.pending_start_since.is_none());
        assert!(peer.lock().unwrap().is_none());
        std::fs::write(&path, "01:02:03:04:05:06 2000 2").unwrap();
        assert!(probe.pending());
        let _ = std::fs::remove_file(path);
    }

    #[test]
    fn stalled_gal_retries_once_on_the_same_rfcomm_without_a_java_probe() {
        let _guard = AA_TEST_GUARD.lock().unwrap_or_else(|e| e.into_inner());
        let _restore = RestoreAaGlobals;
        set_wireless_aa_enabled(true);
        let cfg = test_config();
        let sdk = [6, 5, 4, 3, 2, 1];
        let key = aa_peer_key_from_sdk_address(sdk);
        let peer = Arc::new(Mutex::new(Some(key.clone())));
        let mut session = AaBtSession::new(peer);
        let path = std::env::temp_dir().join(format!("aa-no-probe-{}", std::process::id()));
        let mut probe = AaProbeWatch::new(path);
        let connected = BridgeFrame { kind: TYPE_CONNECTED, generation: 5, data: sdk.to_vec() };
        let summary = RelaySummary {
            ms: 294_719,
            reason: GAL_CLOSED.into(),
            phone_to_gal: 100,
            gal_to_phone: 10,
            phone_idle: Some(Duration::from_secs(8)),
        };

        // No fallback for normal teardown, a stale channel, another phone or a deletion.
        for (reason, idle, age, other, forget) in [
            ("phone closed", 8, 8, false, false),
            (GAL_CLOSED, 1, 8, false, false),
            (GAL_CLOSED, 8, 11, false, false),
            (GAL_CLOSED, 8, 8, true, false),
            (GAL_CLOSED, 8, 8, false, true),
        ] {
            *AA_STALLED_PEER.lock().unwrap() = None;
            AA_TCP_SESSION_ACTIVE.store(true, Ordering::Release);
            let mut frame = connected.clone();
            if other {
                frame.data[0] += 1;
            }
            session.handle_frame(frame, &cfg, 0);
            if forget {
                session.forget_peer(&key, &mut probe);
            }
            RelaySummary {
                reason: reason.into(),
                phone_idle: Some(Duration::from_secs(idle)),
                ..summary
            }
            .record_stall(key.clone());
            AA_TCP_SESSION_ACTIVE.store(false, Ordering::Release);
            session.resume_probe(&mut probe, age * 1000);
            session.poll_start(&cfg, age * 1000, || true);
            assert!(session.next_outbound().is_none());
        }

        // #139: Bluetooth reconnects during the old GAL ping timeout.
        *AA_STALLED_PEER.lock().unwrap() = None;
        AA_TCP_SESSION_ACTIVE.store(true, Ordering::Release);
        session.handle_frame(connected, &cfg, 640_521);
        summary.record_stall(key);
        session.resume_probe(&mut probe, 648_284);
        session.poll_start(&cfg, 648_284, || true);
        assert!(session.next_outbound().is_none());
        AA_TCP_SESSION_ACTIVE.store(false, Ordering::Release);
        session.resume_probe(&mut probe, 648_285);
        session.poll_start(&cfg, 648_285, || true);
        let invite = session.next_outbound().expect("reuse the retained channel");
        assert_eq!(invite.generation, 5);
        assert_eq!(invite.data, encode_wifi_start_request(&cfg.ip_address, AA_TCP_PORT));
        session.resume_probe(&mut probe, 648_286);
        session.poll_start(&cfg, 648_286, || true);
        assert!(session.next_outbound().is_none());
    }

    #[test]
    fn retained_channel_handles_probe_once_after_gal_timeout() {
        let _guard = AA_TEST_GUARD.lock().unwrap();
        let _restore = RestoreAaGlobals;
        set_wireless_aa_enabled(true);
        let cfg = test_config();
        let sdk = [6, 5, 4, 3, 2, 1];
        let peer = Arc::new(Mutex::new(Some(aa_peer_key_from_sdk_address(sdk))));
        let mut session = AaBtSession::new(peer);
        let path = std::env::temp_dir().join(format!("aa-retained-{}", std::process::id()));
        std::fs::write(&path, "01:02:03:04:05:06 268210 2\n").unwrap();
        let mut probe = AaProbeWatch::new(path.clone());
        AA_TCP_SESSION_ACTIVE.store(true, Ordering::Release);
        let connected = BridgeFrame { kind: TYPE_CONNECTED, generation: 11, data: sdk.to_vec() };
        session.handle_frame(connected.clone(), &cfg, 268_210);
        session.resume_probe(&mut probe, 270_000);
        assert!(probe.pending() && !session.should_release(270_000, true));
        assert!(session.next_outbound().is_none());
        AA_TCP_SESSION_ACTIVE.store(false, Ordering::Release);
        session.resume_probe(&mut probe, 272_053);
        session.poll_start(&cfg, 272_053, || true);
        assert!(!probe.pending());
        let invite = session.next_outbound().unwrap();
        assert_eq!(invite.generation, 11);
        assert_eq!(invite.data, encode_wifi_start_request(&cfg.ip_address, AA_TCP_PORT));
        session.resume_probe(&mut probe, 273_000);
        session.poll_start(&cfg, 273_000, || true);
        assert!(session.next_outbound().is_none());
        assert!(!session.should_release(287_052, false));
        assert!(session.should_release(287_053, false));

        // A probe for a different phone stays pending until the slot is free.
        std::fs::write(&path, "01:02:03:04:05:07 300000 3\n").unwrap();
        AA_TCP_SESSION_ACTIVE.store(true, Ordering::Release);
        session.handle_frame(connected, &cfg, 300_000);
        AA_TCP_SESSION_ACTIVE.store(false, Ordering::Release);
        session.resume_probe(&mut probe, 301_000);
        session.poll_start(&cfg, 301_000, || true);
        assert!(probe.pending() && session.next_outbound().is_none());
        assert!(session.should_release(301_000, true));
        std::fs::remove_file(path).unwrap();
    }

    #[test]
    fn aa_bt_suppresses_wifi_start_while_wired_session_is_active() {
        // Save 033: wired USB AA was running with VC map when BT RFCOMM connected; sending
        // WifiStartRequest tore down wired USB and started a 42-cycle wireless reconnect storm.
        let _guard = AA_TEST_GUARD.lock().unwrap();
        let _restore = RestoreAaGlobals;
        set_wireless_aa_enabled(true);
        AA_TCP_SESSION_ACTIVE.store(false, Ordering::Release);

        let cfg = test_config();
        let peer = Arc::new(Mutex::new(None));
        let mut session = AaBtSession::new(Arc::clone(&peer));
        session.handle_frame(
            BridgeFrame {
                kind: TYPE_CONNECTED,
                generation: 1,
                data: vec![0x01, 0x02, 0x03, 0x04, 0x05, 0x06],
            },
            &cfg,
            32_555,
        );
        // Wired USB session owns SI: must cancel pending invite, never send WifiStartRequest.
        session.poll_start_gated(&cfg, 32_600, || true, true, false);
        assert!(session.next_outbound().is_none());
        // Even later once wired ends, the already-cancelled invite does not fire unexpectedly.
        session.poll_start_gated(&cfg, 70_000, || true, false, false);
        assert!(session.next_outbound().is_none());

        // While uap0 BSS is still starting (waiting_for_bss=true), defer rather than cancel.
        session.handle_frame(
            BridgeFrame {
                kind: TYPE_CONNECTED,
                generation: 2,
                data: vec![0x01, 0x02, 0x03, 0x04, 0x05, 0x06],
            },
            &cfg,
            80_000,
        );
        session.poll_start_gated(&cfg, 80_100, || true, false, true);
        assert!(session.next_outbound().is_none());
        session.poll_start_gated(&cfg, 81_000, || true, false, false);
        let invite = session.next_outbound().expect("invite fires once BSS is up");
        assert_eq!(invite.generation, 2);
    }

    #[test]
    fn aa_bt_refusal_cooldown_breaks_reconnect_storm_and_manual_start_overrides() {
        // Save 033: after SI refused wireless GAL, RFCOMM reconnected every 0.8 s (gen=3..85)
        // and immediately re-invited the phone. Cooldown must suppress automatic re-invites,
        // while an explicit manual HMI tap still overrides immediately.
        let _guard = AA_TEST_GUARD.lock().unwrap();
        let _restore = RestoreAaGlobals;
        set_wireless_aa_enabled(true);
        AA_TCP_SESSION_ACTIVE.store(false, Ordering::Release);

        let cfg = test_config();
        let peer = Arc::new(Mutex::new(None));
        let mut session = AaBtSession::new(Arc::clone(&peer));
        let addr = vec![0xDC, 0xE5, 0x5B, 0x1F, 0x70, 0xB2];
        let key = aa_peer_key_from_sdk_address([0xDC, 0xE5, 0x5B, 0x1F, 0x70, 0xB2]);

        note_si_refusal(io::ErrorKind::PermissionDenied);
        session.handle_frame(
            BridgeFrame { kind: TYPE_CONNECTED, generation: 3, data: addr.clone() },
            &cfg,
            48_500,
        );
        session.poll_start_gated(&cfg, 48_600, || true, false, false);
        assert!(session.next_outbound().is_none(), "denied refusal must suppress automatic invite");

        // Still suppressed on a subsequent RFCOMM reconnect 1 s later.
        session.handle_frame(
            BridgeFrame { kind: TYPE_CONNECTED, generation: 5, data: addr.clone() },
            &cfg,
            49_500,
        );
        session.poll_start_gated(&cfg, 49_600, || true, false, false);
        assert!(session.next_outbound().is_none(), "cooldown persists across RFCOMM reconnects");

        // Explicit manual HMI tap overrides the cooldown immediately.
        session.manual_start(&key, &cfg, 50_000);
        let manual = session.next_outbound().expect("manual_start overrides refusal cooldown");
        assert_eq!(manual.generation, 5);

        // Once the 30 s cooldown expires, automatic invites resume cleanly.
        note_si_refusal(io::ErrorKind::WouldBlock);
        session.handle_frame(
            BridgeFrame { kind: TYPE_CONNECTED, generation: 7, data: addr.clone() },
            &cfg,
            60_000,
        );
        session.poll_start_gated(&cfg, 60_100, || true, false, false);
        assert!(session.next_outbound().is_none(), "busy refusal enters 15 s cooldown");

        session.handle_frame(
            BridgeFrame { kind: TYPE_CONNECTED, generation: 9, data: addr },
            &cfg,
            76_000,
        );
        session.poll_start_gated(&cfg, 76_100, || true, false, false);
        let resumed = session.next_outbound().expect("automatic invite resumes after cooldown");
        assert_eq!(resumed.generation, 9);
    }

    #[cfg(unix)]
    #[test]
    fn gal_admission_refuses_immediately_when_wired_session_is_active() {
        // Save 033: if SI's HELLO reply reports wired_active=1 (word 60 bit 1), wireless GAL
        // must fail fast without upserting a synthetic device or sleeping 10 s fighting USB.
        use std::os::unix::net::UnixListener;
        let path = std::env::temp_dir().join(format!("aa_gal_wired_{}.sock", std::process::id()));
        let _ = std::fs::remove_file(&path);
        let listener = UnixListener::bind(&path).unwrap();
        let seen = Arc::new(Mutex::new(Vec::<u8>::new()));
        let seen_srv = Arc::clone(&seen);
        let srv = std::thread::spawn(move || {
            let (mut s, _) = listener.accept().unwrap();
            let mut req = [0u8; 192];
            s.read_exact(&mut req).unwrap();
            let op = req[5];
            let req_id = u32::from_le_bytes(req[12..16].try_into().unwrap());
            seen_srv.lock().unwrap().push(op);
            let mut rep = [0u8; 192];
            rep[0..4].copy_from_slice(b"SIR2");
            rep[4] = 2;
            rep[5] = op;
            rep[8..12].copy_from_slice(&(192u32).to_le_bytes());
            rep[12..16].copy_from_slice(&req_id.to_le_bytes());
            rep[16..24].copy_from_slice(&(0xAABBCCDD11223344u64).to_le_bytes());
            rep[32..36].copy_from_slice(&0u32.to_le_bytes()); // SI_OK
            rep[60..64].copy_from_slice(&2u32.to_le_bytes()); // WIRED_ACTIVE bit 1
            s.write_all(&rep).unwrap();
        });

        let cp = crate::si_control::SiReceiverControl::new(&path, 5000).unwrap();
        let gal_client = cp.gal_client();
        let err = si_gal::GalAdmission::activate_retrying(
            &gal_client,
            "aa:DC:E5:5B:1F:70:B2",
            "Android Auto",
            Duration::from_secs(10),
            Duration::from_millis(50),
            || true,
        )
        .err()
        .expect("wired session must immediately refuse wireless GAL");
        assert_eq!(err.kind(), io::ErrorKind::WouldBlock);
        srv.join().unwrap();
        let _ = std::fs::remove_file(&path);
        assert_eq!(*seen.lock().unwrap(), vec![1], "only HELLO; no UPSERT/ACTIVATE/FORGET");
    }

    #[cfg(unix)]
    #[test]
    fn gal_admission_stale_remove_falls_back_to_snapshot_session_without_forget() {
        // Save 025 + Save 033: if ACTIVATE advances SI's session (0 -> 9) before native activate
        // fails, the first REMOVE(session=0) gets SI_STALE (2), so remove_upserted queries
        // SNAPSHOT (2), learns session=9, and sends REMOVE(session=9) without ever FORGETting.
        use std::os::unix::net::UnixListener;
        let path = std::env::temp_dir().join(format!("aa_gal_stale_rm_{}.sock", std::process::id()));
        let _ = std::fs::remove_file(&path);
        let listener = UnixListener::bind(&path).unwrap();
        let seen = Arc::new(Mutex::new(Vec::<(u8, u32)>::new()));
        let seen_srv = Arc::clone(&seen);
        let srv = std::thread::spawn(move || {
            for _ in 0..6 {
                let (mut s, _) = listener.accept().unwrap();
                let mut req = [0u8; 192];
                s.read_exact(&mut req).unwrap();
                let op = req[5];
                let req_id = u32::from_le_bytes(req[12..16].try_into().unwrap());
                let sess = u32::from_le_bytes(req[160..164].try_into().unwrap());
                seen_srv.lock().unwrap().push((op, sess));
                let (result, rep_sess) = match op {
                    1 => (0u32, 0u32),             // HELLO -> OK
                    3 => (0u32, 0u32),             // UPSERT -> OK, session=0
                    4 => (7u32, 9u32),             // ACTIVATE -> SI_DENIED after bumping session to 9
                    6 if sess == 0 => (2u32, 9u32), // REMOVE(0) -> SI_STALE
                    2 => (0u32, 9u32),             // SNAPSHOT -> session=9
                    6 if sess == 9 => (0u32, 9u32), // REMOVE(9) -> SI_OK
                    _ => panic!("unexpected op={op} sess={sess}"),
                };
                let mut rep = [0u8; 192];
                rep[0..4].copy_from_slice(b"SIR2");
                rep[4] = 2;
                rep[5] = op;
                rep[8..12].copy_from_slice(&(192u32).to_le_bytes());
                rep[12..16].copy_from_slice(&req_id.to_le_bytes());
                rep[16..24].copy_from_slice(&(0x1122334455667788u64).to_le_bytes());
                rep[32..36].copy_from_slice(&result.to_le_bytes());
                rep[36..40].copy_from_slice(&101u32.to_le_bytes());
                rep[40..44].copy_from_slice(&rep_sess.to_le_bytes());
                s.write_all(&rep).unwrap();
                if op == 6 && result == 0 {
                    break;
                }
            }
        });

        let cp = crate::si_control::SiReceiverControl::new(&path, 5000).unwrap();
        let gal_client = cp.gal_client();
        let err = si_gal::GalAdmission::activate_retrying(
            &gal_client,
            "aa:DC:E5:5B:1F:70:B2",
            "Android Auto",
            Duration::from_millis(50),
            Duration::from_millis(10),
            || true,
        )
        .err()
        .expect("denied ACTIVATE must return error");
        assert_eq!(err.kind(), io::ErrorKind::PermissionDenied);
        srv.join().unwrap();
        let _ = std::fs::remove_file(&path);
        assert_eq!(
            *seen.lock().unwrap(),
            vec![(1, 0), (3, 0), (4, 0), (6, 0), (2, 0), (6, 9)]
        );
    }
}
