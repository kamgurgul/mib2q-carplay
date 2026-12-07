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
use crate::{BridgeFrame, MAX_DATA, SERVICE_AA, TYPE_CONNECTED, TYPE_CONNECT_REQUEST, TYPE_DATA, TYPE_DISCONNECTED};
use std::collections::VecDeque;
use std::io::{self, Read, Write};
use std::net::{SocketAddr, TcpListener, TcpStream};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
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

static WIRELESS_AA_ENABLED: AtomicBool = AtomicBool::new(true);
static AA_TCP_SESSION_ACTIVE: AtomicBool = AtomicBool::new(false);
static AA_SI_LINK_GEN: AtomicU32 = AtomicU32::new(1);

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

pub struct AaBtSession {
    generation: Option<u32>,
    peer_key: Option<String>,
    rx_buf: Vec<u8>,
    outbound: VecDeque<BridgeFrame>,
    last_peer: Arc<Mutex<Option<String>>>,
}

impl AaBtSession {
    pub fn new(last_peer: Arc<Mutex<Option<String>>>) -> Self {
        Self {
            generation: None,
            peer_key: None,
            rx_buf: Vec::new(),
            outbound: VecDeque::new(),
            last_peer,
        }
    }

    pub fn generation(&self) -> Option<u32> {
        self.generation
    }

    pub fn next_outbound(&mut self) -> Option<BridgeFrame> {
        self.outbound.pop_front()
    }

    pub fn reset(&mut self) {
        self.generation = None;
        self.peer_key = None;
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

    pub fn handle_frame(&mut self, frame: BridgeFrame, config: &Config) {
        match frame.kind {
            TYPE_CONNECTED => {
                self.rx_buf.clear();
                self.outbound.clear();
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
                eprintln!(
                    "[aa-bt] RFCOMM connected gen={} peer={} -> sending WifiStartRequest ({}:{})",
                    frame.generation, key, config.ip_address, AA_TCP_PORT
                );
                self.generation = Some(frame.generation);
                self.peer_key = Some(key.clone());
                if let Ok(mut guard) = self.last_peer.lock() {
                    *guard = Some(key);
                }
                let start_req = encode_wifi_start_request(&config.ip_address, AA_TCP_PORT);
                self.queue_bt_payload(frame.generation, start_req);
            }
            TYPE_DISCONNECTED => {
                if self.generation == Some(frame.generation) {
                    eprintln!("[aa-bt] RFCOMM disconnected gen={}", frame.generation);
                    self.generation = None;
                    self.peer_key = None;
                    self.rx_buf.clear();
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
                    eprintln!(
                        "[aa-bt] WifiInfoRequest -> sending WifiInfoResponse ssid={} bssid={}",
                        config.ssid, config.device_id
                    );
                    let resp = encode_wifi_info_response(
                        &config.ssid,
                        &config.passphrase,
                        &config.device_id,
                    );
                    self.queue_bt_payload(gen_id, resp);
                }
                MSG_WIFI_VERSION_REQUEST => {
                    eprintln!("[aa-bt] WifiVersionRequest -> sending WifiVersionResponse 1.1");
                    let resp = encode_wifi_version_response(&config.serial);
                    self.queue_bt_payload(gen_id, resp);
                }
                MSG_WIFI_START_RESPONSE => {
                    let status = pb_decode_status_field(&payload, 3).unwrap_or(0);
                    eprintln!("[aa-bt] WifiStartResponse status={status}");
                }
                MSG_WIFI_CONNECT_STATUS => {
                    let status = pb_decode_status_field(&payload, 1).unwrap_or(0);
                    eprintln!("[aa-bt] WifiConnectStatus status={status}");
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

    /// Reads `<canonical-MAC> <ts_ms> <seq>` (from Java `CarPlayBtProfileGuard.writeSignalFile`)
    /// or `<seq> <canonical-MAC>` and returns a `FRAME_CONNECT_REQUEST` targeting `SERVICE_AA`
    /// (SDK-order MAC bytes).
    pub fn poll(&mut self) -> Option<BridgeFrame> {
        if !is_wireless_aa_enabled() {
            return None;
        }
        let text = std::fs::read_to_string(&self.path).ok()?;
        let line = text.lines().next()?.trim();
        if line.is_empty() || line == self.last_line {
            return None;
        }
        let mut mac = None;
        for token in line.split_whitespace() {
            if let Ok(parsed) = crate::wifi_ie::parse_mac(token) {
                mac = Some(parsed);
                break;
            }
        }
        let mac = mac?;
        self.last_line = line.to_string();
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
        pub fn activate(client: &SiGalClient, key: &str, name: &str) -> io::Result<Self> {
            let link_gen = AA_SI_LINK_GEN.fetch_add(1, Ordering::AcqRel).max(1);
            let (si_epoch, session_gen) = client.activate(link_gen, key, name)?;
            Ok(Self {
                client: client.clone(),
                si_epoch,
                link_gen,
                session_gen,
                key: key.to_string(),
                name: name.to_string(),
            })
        }

        pub fn cancel(&mut self) {
            if self.si_epoch != 0 && self.session_gen != 0 {
                let session = self.session_gen;
                self.session_gen = 0;
                if let Err(err) =
                    self.client
                        .cancel(self.si_epoch, self.link_gen, session, &self.key, &self.name)
                {
                    eprintln!(
                        "[aa-wireless] SI_CANCEL(GAL) failed for {}: {err}",
                        self.key
                    );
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
        eprintln!(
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

fn relay_streams(phone: TcpStream, gal: TcpStream, stop: &AtomicBool) {
    let _ = phone.set_nonblocking(false);
    let _ = gal.set_nonblocking(false);
    let _ = phone.set_nodelay(true);
    let _ = gal.set_nodelay(true);
    let _ = phone.set_read_timeout(Some(Duration::from_millis(250)));
    let _ = gal.set_read_timeout(Some(Duration::from_millis(250)));
    let _ = phone.set_write_timeout(Some(Duration::from_secs(5)));
    let _ = gal.set_write_timeout(Some(Duration::from_secs(5)));

    /* Operate on the original socket fds via Arc<TcpStream> (no try_clone()/dup()):
     * on QNX 6.5 io-pkt, send() on a dup()'d socket fd returns ENOSYS
     * (see hook/framework/bus.c). */
    let phone = Arc::new(phone);
    let gal = Arc::new(gal);
    let done = Arc::new(AtomicBool::new(false));
    let done_rx = Arc::clone(&done);
    let p_rx = Arc::clone(&phone);
    let g_tx = Arc::clone(&gal);

    let t = match std::thread::Builder::new()
        .name("aa-relay-rx".into())
        .spawn(move || {
            let mut buf = vec![0u8; 65536];
            while !done_rx.load(Ordering::Acquire) && is_wireless_aa_enabled() {
                match (&*p_rx).read(&mut buf) {
                    Ok(0) => break,
                    Ok(n) => {
                        if (&*g_tx).write_all(&buf[..n]).is_err() {
                            break;
                        }
                    }
                    Err(e)
                        if matches!(
                            e.kind(),
                            io::ErrorKind::WouldBlock
                                | io::ErrorKind::TimedOut
                                | io::ErrorKind::Interrupted
                        ) =>
                    {
                        continue;
                    }
                    Err(_) => break,
                }
            }
            done_rx.store(true, Ordering::Release);
            let _ = g_tx.shutdown(std::net::Shutdown::Both);
            let _ = p_rx.shutdown(std::net::Shutdown::Both);
        }) {
        Ok(h) => h,
        Err(err) => {
            eprintln!("[aa-wireless] failed to spawn aa-relay-rx thread: {err}");
            let _ = phone.shutdown(std::net::Shutdown::Both);
            let _ = gal.shutdown(std::net::Shutdown::Both);
            return;
        }
    };

    let mut buf = vec![0u8; 65536];
    while !done.load(Ordering::Acquire)
        && !stop.load(Ordering::Acquire)
        && is_wireless_aa_enabled()
    {
        match (&*gal).read(&mut buf) {
            Ok(0) => break,
            Ok(n) => {
                if (&*phone).write_all(&buf[..n]).is_err() {
                    break;
                }
            }
            Err(e)
                if matches!(
                    e.kind(),
                    io::ErrorKind::WouldBlock
                        | io::ErrorKind::TimedOut
                        | io::ErrorKind::Interrupted
                ) =>
            {
                continue;
            }
            Err(_) => break,
        }
    }
    done.store(true, Ordering::Release);
    let _ = phone.shutdown(std::net::Shutdown::Both);
    let _ = gal.shutdown(std::net::Shutdown::Both);
    let _ = t.join();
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
            eprintln!("[aa-wireless] rejecting phone {peer_addr} (wireless_aa disabled)");
            drop(phone_stream);
            continue;
        }
        let key = peer_key_for_tcp(&last_peer, peer_addr);
        eprintln!("[aa-wireless] Android phone connected on TCP from {peer_addr} key={key}");

        #[cfg(unix)]
        let mut admission = match si_client.as_ref() {
            Some(client) if client.socket_path().exists() => {
                /* Drain any stale pre-existing local gal connection before SI spawns a new gal. */
                while let Ok((stale, _)) = gal_listener.accept() {
                    drop(stale);
                }
                match si_gal::GalAdmission::activate(client, &key, "Android Auto") {
                    Ok(a) => {
                        eprintln!("[aa-wireless] SI admitted wireless GAL for {key}");
                        Some(a)
                    }
                    Err(err) => {
                        eprintln!("[aa-wireless] SI refused wireless GAL for {key}: {err}");
                        drop(phone_stream);
                        continue;
                    }
                }
            }
            _ => None,
        };

        AA_TCP_SESSION_ACTIVE.store(true, Ordering::Release);
        let deadline = Instant::now() + Duration::from_secs(12);
        let mut gal_stream = None;
        while !stop.load(Ordering::Acquire) && Instant::now() < deadline {
            match gal_listener.accept() {
                Ok((s, _)) => {
                    gal_stream = Some(s);
                    break;
                }
                Err(e) if e.kind() == io::ErrorKind::WouldBlock => {
                    std::thread::sleep(Duration::from_millis(25));
                }
                Err(_) => break,
            }
        }
        if let Some(gal) = gal_stream {
            eprintln!("[aa-wireless] gal wireless transport attached; pumping AAP stream");
            relay_streams(phone_stream, gal, &stop);
            eprintln!("[aa-wireless] AAP wireless session ended for {key}");
        } else {
            eprintln!("[aa-wireless] timed out waiting for gal to connect on local bridge");
            drop(phone_stream);
        }
        AA_TCP_SESSION_ACTIVE.store(false, Ordering::Release);
        #[cfg(unix)]
        if let Some(ref mut adm) = admission {
            adm.cancel();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use iap2_csm::messages::identification::EngineType;

    static AA_TEST_GUARD: Mutex<()> = Mutex::new(());

    fn test_config() -> Config {
        Config {
            name: "Audi MMI".into(),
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
        );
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
        );
        assert!(sess.next_outbound().is_none());
        sess.handle_frame(
            BridgeFrame {
                kind: TYPE_DATA,
                generation: 9,
                data: info_req[2..].to_vec(),
            },
            &cfg,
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
        );
        let ver_resp = sess.next_outbound().expect("WifiVersionResponse expected");
        assert_eq!(u16::from_be_bytes([ver_resp.data[2], ver_resp.data[3]]), MSG_WIFI_VERSION_RESPONSE);
        assert_eq!(
            last_peer.lock().unwrap().as_deref(),
            Some("aa:06:05:04:03:02:01")
        );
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
        phone.write_all(b"AAP-PHONE-TO-GAL").unwrap();
        let mut buf = [0u8; 16];
        gal.read_exact(&mut buf).unwrap();
        assert_eq!(&buf, b"AAP-PHONE-TO-GAL");

        gal.write_all(b"AAP-GAL-TO-PHONE").unwrap();
        phone.read_exact(&mut buf).unwrap();
        assert_eq!(&buf, b"AAP-GAL-TO-PHONE");

        drop(phone);
        drop(gal);
        drop(bridge);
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
        } // Drop must emit SI_CANCEL(FLAG_APP_GAL)
        srv.join().unwrap();
        let _ = std::fs::remove_file(&path);

        let log = seen.lock().unwrap();
        assert_eq!(log.len(), 4);
        assert_eq!(log[0].0, 1); // HELLO
        assert_eq!((log[1].0, log[1].1), (3, 0x10)); // UPSERT + GAL
        assert_eq!((log[2].0, log[2].1), (4, 0x10)); // ACTIVATE + GAL
        assert_eq!((log[3].0, log[3].1), (5, 0x10)); // CANCEL + GAL
        let epoch0 = log[0].3;
        assert!(epoch0 != 0);
        for i in 0..4 {
            assert_eq!(log[i].3, epoch0, "daemon_epoch must stay constant");
            if i > 0 {
                assert!(log[i].2 > log[i - 1].2, "request_id must increase strictly");
            }
        }
    }
}
