# Wireless CarPlay and Wireless Android Auto without a dongle

From 1.6 the MMI can run both **Wireless CarPlay** (ported from luka-dev's
[MHI2Q-2026-12-06](https://github.com/luka-dev/mib2q-carplay-rgi/releases/tag/MHI2Q-2026-12-06)
release, upstream `bfc8da9`) and **Wireless Android Auto** over its own Bluetooth and Wi-Fi.
The [December 13 update](https://github.com/luka-dev/mib2q-carplay-rgi/releases/tag/MHI2Q-2026-12-13)
(`37b4e89`) updates reconnect behavior and warns when the hotspot name is hidden.
Enable SSID broadcast in the MMI Wi-Fi settings for wireless CarPlay.
This fork retains its own audio setup, pairing implementation and the unit's MFi coprocessor.
No amplifier firmware or MFi identity is bundled.

Pair the phone once over Bluetooth. After that it connects over the MMI's Wi-Fi hotspot by itself.
USB cables and wireless adapters (HW301, AAWireless, MA1, etc.) still work. During wireless
CarPlay, the MMI allows automatic USB takeover for a matching device address or a matching
non-generic phone name. A second iPhone can charge without taking over the session.

**In-car validation on P5152.** Save 036 confirmed both wireless Android Auto cluster
channels and 3,720 frames decoded in hardware with no damaged frames. The capture did
not exercise a CarPlay session or phone deletion across a reboot. See the
[Android Auto stream details](../android-auto/overview.md#wireless-720p-cluster-stream).

## What is on the unit

| Part | What it does | Source |
| --- | --- | --- |
| `btstack` graft | Patched into the unit's own Bluetooth stack: CarPlay SDP/EIR + iAP2 RFCOMM channel, plus best-effort Android Auto Wireless SDP/RFCOMM (`4de17a00-52cb-11e6-bdf4-0800200c9a66`) | `wireless/graft/`, `deploy/binpatch/btstack_patcher.py` |
| SI launcher + SI copy + `libsi_adapter.so` | `smartphone_integrator` owns wireless CarPlay and wireless GAL (`app=1`) children like USB ones (admission, USB priority, mutual exclusion) | `wireless/si/`, `deploy/binpatch/si_wireless_patcher.py` |
| `wireless-daemon` (Rust) | iAP2 over Bluetooth, MFi authentication with the car's own coprocessor, Wi-Fi handover, CarPlay start, and Android Auto Wireless BT handshake + TCP `:5277` → `127.0.0.1:19822` bridge | `wireless/daemon/` |
| `wireless_runtime`, `mdns_probe`, `wireless_autoconf`, `dio_owner_exec` | supervision, Bonjour, the per-unit access point settings, dio ownership (wired vs wireless) | `wireless/integration/` |
| `libcarplay_hook.so` (wireless module + receiver bridge) | AirPlay pairing, the encrypted control channel, screen and audio streams, the cockpit map's stream key, iAP2 messages to the hook modules | `hook/wireless/`, `wireless/receiver_bridge/` |
| `libaa_cluster_hook.so` (cluster + USBDI-over-TCP shim) | Android Auto cluster display and, when `AA_WIRELESS_MODE=1`, virtual AOAP USBDI-over-TCP bridge (`19 usbd_*` interposers to `127.0.0.1:19822`; inert for wired/dongle AA) | `aa_hook/` |
| `libaltscreen111_mhi2q.so` | the cockpit map (stream 111), as over USB, with the Wi-Fi frame encryption | `altscreen_hook/` |
| Wi-Fi driver payload | receive-latency fixes patched into the unit's own Marvell driver | `wireless/driver_re/`, `deploy/binpatch/wifi_runtime.py` |
| pf rules, `rc.local` + `boot.sh` hook | the access point's CarPlay + Android Auto (`5277`) ports; start of the daemon at boot | `mods/install_MoreIncredibleBash/mod/custom.sh`, `wireless/integration/rc_local_manage.sh` |
| Java | *Wireless CarPlay*, *Wireless Android Auto*, and *Car Wi-Fi Internet* settings, settings push to the daemon (127.0.0.1:19811), Bluetooth profile guard + AA BT probe, active-call flag | `java_patch/com/luka/carplay/connectivity/` |

Every patcher reads the unit's own binary and patches it on the unit, so the same release
fits the supported trains. A layout a patcher does not know is skipped: the installer prints
`wireless CarPlay skipped` and leaves wired CarPlay installed. The installer checks the
unit's AirPlay receiver and saves its verified layout as `/mnt/app/root/hooks/airplay210.profile`.
The SI adapter also checks the runtime layout. These checks allow for firmware differences
such as the CN K1004 receiver. A matching profile alone does not establish in-car support.
The December 13 port still needs vehicle testing. The P5152 result above predates this update.

## Differences from upstream

- **Pairing is open source.** Upstream builds its pairing layer (`hook/wireless/pairing_sdk.c`)
  from Apple's AccessorySDK, which is not public. This fork implements the same private boundary
  (`hook/wireless/pairing.h`) in `pairing_oss.c` / `pairing_crypto.c` on
  [Monocypher](https://monocypher.org) 4.0.3: HomeKit Pair-Setup (SRP-6a 3072/SHA-512, code 3939,
  method 1 with the MFi signature over SHA-1 of the HKDF challenge), Pair-Verify (X25519,
  Ed25519), HKDF-SHA-512 keys, and the 1024-byte ChaCha20-Poly1305 records of the control
  channel. The pairing store keeps upstream's file format. `tests/test_wireless_pairing.py`
  checks it against an independent client written from the RFCs (73 checks, also under
  ASan/UBSan). One open question only a car can answer: SRP padding follows HomeKit ADK and
  fast-srp-hap (padded `A`, `B`, `S`); if iOS used unpadded values, about 1 pairing attempt in
  256 would fail and succeed on retry.
- **The cockpit map uses this fork's AltScreen.** Upstream draws the map with its own AltScreen
  module inside `libcarplay_hook.so`. Here the same GEN2 hook and renderer as over USB
  (`libaltscreen111_mhi2q.so`, `altscreen_render`) handle it, with your map settings. Only the
  encryption differs: a wireless session has no MFi-SAP AES key, so the wireless module derives
  the stream-111 key from the pairing (`DataStream-Salt<streamConnectionID>`), the AltScreen hook
  takes it once per SETUP through `carplay_wireless_alt_claim()` and opens every video frame as a
  ChaCha20-Poly1305 record (128-byte header as AAD, frame counter as nonce). A frame that fails
  authentication ends the stream; the phone sets it up again. See *Cockpit map over Wi-Fi* below.
- **No USB CarPlay switch.** Upstream can make USB charge-only. That needs its stock
  TerminalMode bytecode patch (`tools/java/TransportDevicePatch.java`), which is pinned to
  upstream's stock class hashes, and the fork's `base.jar` classes differ. USB CarPlay (and the
  HW301 dongle) therefore stays on; the daemon always gets `usb_carplay=1`.
- **Saved wireless phones.** Connection Manager retains the stock icons. Disconnect
  projection and use Delete in Audi Smartphone Interface or Connection Manager. The HMI
  removes the selected entry and sends its wireless identifier to the daemon to clear
  reconnect policy. If a previously deleted entry is still visible, delete it once after
  updating. The phone’s Bluetooth pairing remains available.
- **Wireless calls on the cluster phone tab.** The wireless hook merges iAP2 `0x4155`
  updates into a live call list and sends it to the HMI as `EVT_TEL_CALLS`. The same
  cockpit controls handle calls dialed from recents, favorites and the phone.
  See [phone and vehicle](../hook/phone-and-vehicle.md). In-car testing is pending.
- **InitiateCall (`0x415A`) is declared by the daemon**, which upstream's does not, so the
  cluster favourite dial by AddressBookID is not rejected over Wi-Fi (upstream's daemon refuses
  any hook message outside its list). Not yet tried on a car.
- **Navigation speech.** The wireless receiver preserves the patched driver's 48 kHz
  navigation format when offering Opus. Calls retain their existing codec options.
  See [audio setup and checks](../audio/README.md).

## Cockpit map over Wi-Fi

`carplay_startup.sh` preloads `libaltscreen111_mhi2q.so` after `libcarplay_hook.so` in a wireless
session too. The phone is offered the cluster display only when the hook admits stream 111;
otherwise `/info` stays stock and `altscreen111.log` says why.

- **Frame rate.** The MMI's 2.4 GHz access point carries the main screen, audio and the cluster
  at once (upstream measured 20-32 Mbps), so over Wi-Fi the cluster is offered at 24 fps at
  most, as upstream does; the *Cluster Map Frame Rate* setting (30/60) applies over USB. To change
  the Wi-Fi cap: `echo 30 > /mnt/app/root/mibr-carplay111-wireless-fps` (5..60; the MMI setting
  then applies up to that cap), and reconnect the phone. Not in `wireless_carplay.env`:
  `wireless_autoconf` rewrites that file and keeps only its own keys.
- **Port.** The listener is the same as over USB (7100, or `/mnt/app/mibr-carplay111.port`); the
  install mod's pf rules for the access point permit 6030:6031, 6100, 7000:7001 and 7100.
  Over Wi-Fi it asks for a 512 KB receive buffer, as the bridge does for the stock screen ports.
- **Off switch.** `touch /mnt/app/root/carplay_wireless_alt.off` keeps the AltScreen hook out
  of wireless sessions (`carplay_startup.sh` then exports `CP_WIRELESS_ALT=0`, and the wireless
  module refuses stream 111 as well); USB sessions keep the map. Turn arrows, lanes, route text,
  HUD, cover art and vehicle data still reach the cockpit over iAP2.
- **Logs.** `altscreen111.log` shows `stream111 receiver ready ... crypto=paired-chacha20poly1305`
  for a wireless stream, and `wireless stream111: ...` lines for a missing key or a frame that
  failed authentication.

## Install, settings, removal

The normal install mod installs wireless after the wired files are in place. It needs M.I.B.'s
MicroPython (`apps/sbin/beta/micropython` on the M.I.B. card). On the first wireless install
the stock CarPlay device list and the Bluetooth pairings are cleared, as upstream does: an
iPhone paired before the Bluetooth graft has no CarPlay record of the car. Put a file named
`keep_pairings` in `carplay/` to keep them, or `reset_pairings` to force the reset
on a later install. If any wireless step fails, the installer undoes the wireless part (stock SI
first, then btstack, Wi-Fi driver, pf, autostart) and ends with *wired CarPlay only*.

*Connection manager → Options → CarPlay settings* then shows *Wireless CarPlay* (on),
*Wireless Android Auto* (on), and *Car Wi-Fi Internet* (off: the phone uses its own mobile data).
They are marker files (`/mnt/app/root/carplay_wireless.off`, `/mnt/app/root/aa_wireless.off`,
`/mnt/app/root/carplay_wifi_internet`). Wireless sessions stay idle while the MMI's Wi-Fi hotspot
is off. Unlike Wireless CarPlay, Wireless Android Auto keeps stock Bluetooth HFP/A2DP connected
for phone calls and caps the cluster map stream to 30 fps over 2.4 GHz Wi-Fi.

While *Wireless Android Auto* is on, the car's Bluetooth advertises the Android Auto Wireless
service, and a paired phone tries to start Android Auto with the car directly. With a USB Android
Auto adapter (AAWireless, Ottocast and similar) the phone can stay on that attempt and never use
the adapter. Turn *Wireless Android Auto* off for an adapter. The btstack graft checks the
setting when btstack starts, so restart the MMI after you change it. The phone keeps what it
learned about the car until you delete the pairing. Remove the car in the phone's Bluetooth
settings and in Android Auto's previously connected cars, delete the phone in the MMI, then
pair again. The slog line `[cp-graft] Android Auto service not advertised` confirms the setting.

Both uninstallers restore every `*.carplay-stock` backup (SI, btstack, Wi-Fi driver, pf
profiles, `boot.sh`), remove `rc.local` if the install created it, and delete
`/mnt/persist/carplay` (pairing keys and wireless settings).

Logs: the logging mod saves `wireless/` (patched-file listing, daemon and SI environment,
access point state with the passphrase redacted, binary hashes) next to the usual files;
`/tmp/carplay_wrapper.log` records `mode=wireless` for each wireless dio_manager generation.

## Wireless Android Auto drops during a drive

In [#133](https://github.com/kamgurgul/mib2q-carplay/issues/133) on P5092, four drops
started with a Wi-Fi deauthentication before Bluetooth reconnected. GAL closed several
seconds later. A fifth event started with Bluetooth and may be the reported manual restart.
The old `aa_wrapper.log` called the Android Auto process `dio_manager` on exit. Match its
PID to the earlier `exec gal` line. The Wi-Fi events alone don't identify the cause.

On the same car with 1.9 ([#139](https://github.com/kamgurgul/mib2q-carplay/issues/139)),
all five drops started while the idle Wi-Fi client was paused. In `sloginfo_mmx.txt`,
`MICRO_AP_EV_ID_STA_DEAUTH` (reason 1) and `MICRO_AP_EV_BSS_IDLE` preceded
`gal closed` in `tmp/carplay_wireless.log` by about eight to ten seconds. The logs show
one hotspot startup and repeated phone associations. They don't say which side
initiated the disconnect.

From 1.10, if the same phone reconnects over Bluetooth during the last ten seconds of
the old session and GAL closes after at least five seconds without phone data, the
daemon can invite it back once on that Bluetooth connection. This can save a second
Bluetooth handshake. It doesn't prevent the original Wi-Fi loss. The daemon also
skips the CarPlay DHCP refresh that disconnects hotspot clients while wireless
Android Auto is active. *Car Wi-Fi Internet* was off in #139.

To check a retry, enable verbose logging before the drive. After a drop, save logs
when parked. In `tmp/carplay_wireless.log`, compare `last phone data` on the session
end line with the Wi-Fi events above. Look for `retrying retained RFCOMM after stalled AAP`,
then `WifiStartResponse` and `gal wireless transport attached`. Share only the numbered
public folders. Leave out all `-private` folders.

### Pause idle Wi-Fi client

**ON by default from 1.9.** The MMI's Wi-Fi client (`mlan0`) and hotspot (`uap0`) share a
radio. During wireless CarPlay and native wireless Android Auto, the daemon pauses the unused
client to reduce interference from network scans. This adapts
[Luka's CarPlay change](https://github.com/luka-dev/mib2q-carplay-rgi/commit/b5e182afbe9c9c93a7a9207cb3fc879073192f77);
one switch covers both. This setting alone didn't stop the drops in #139.

The daemon waits for a running session (CarPlay streaming, or GAL) and a ready hotspot. It leaves the client alone if *Car Wi-Fi
Internet* is on or the client has a network, SSID or IPv4 address. The hotspot stays on.
While paused, the MMI cannot join another Wi-Fi network.

To opt out, select **GEM → CarPlay-RGI → Android_Auto_controls → Pause idle Wi-Fi client**
once. OFF creates `/mnt/app/root/aa_wireless.park_mlan0_off`. Selecting ON removes the file.
The setting survives reboots and upgrades. No phone reconnect is needed. The daemon normally
restores a client it paused about six seconds after you select OFF or end projection.

Check the setting on the GEM status page. After a drop, use **CarPlay-RGI → Save logs to SD**.
Look for `[aa-wifi] parked idle mlan0` and `[aa-wifi] restored mlan0` in
`tmp/carplay_wireless.log`. Compare `wireless/uap0_netstat.txt` between saves from
the same boot. Some units, including the P5092 in #139, report `getlog` as unsupported.

## Android Auto stays on "Connecting"

If a newly paired phone shows *Connecting to Android Auto* but never connects, restart the MMI once:
**GEM → M.I.B. → Reboot unit**. On an S5 Cabriolet with P5092 the phone connected right after that
([#136](https://github.com/kamgurgul/mib2q-carplay/issues/136)). Also check that:

- the MMI hotspot is on and its network name is visible
- the phone's own hotspot is off
- *Connection to personal hotspot* is off in the MMI

Built-in wireless Android Auto doesn't use the USB port, so it also works in a car whose USB socket
only charges.

## Several phones, and Wi-Fi that comes back

From 1.9 (from luka-dev, in-car testing pending):

- With more than one known phone, automatic reconnection takes turns instead of calling only the
  phone that just left. It stops after about ten minutes. A phone you pick by hand keeps its turn.
- A phone removed in the MMI is also released by the daemon, so it isn't called again.
- When the iPhone's Wi-Fi goes off and on again, CarPlay restarts without a new Bluetooth connection.
- If the phone stops answering on the AirPlay event channel for 10 seconds, the session is
  restarted instead of staying frozen.

## Check a reconnect

With the car parked and USB unplugged, let a saved iPhone connect to the MMI hotspot. If CarPlay
does not appear, leave Wi-Fi and Bluetooth on. From 1.8 the MMI can retry once over the existing
Bluetooth link after a failed start, even if the iPhone stays on Wi-Fi. The retry appears in
`tmp/carplay_wireless.log` as `failed probe after stalled start`. If it still stalls, use **GEM →
CarPlay-RGI → Save logs to SD (+ verbose on)** before reconnecting by hand.

## Build and test

```sh
# once: the Rust variant of the toolchain image (luka-dev/qnx65-armv7-toolchain)
docker build --platform=linux/amd64 --target with-rust --build-arg BASE=base-8.5 \
    -t qnx65-armv7-toolchain:8.5-rust .
./scripts/build_wireless.sh        # → build/wireless/
./scripts/build_hook.sh            # → build/libcarplay_hook.so with the wireless module
./scripts/build_all.sh             # stages carplay/wireless/ (WIRELESS=0 leaves it out)
```

`build_hook.sh` fetches Opus 1.5.2 from xiph.org (SHA-256 pinned) on its first run.
`HOOK_WIRELESS=0 ./scripts/build_hook.sh` builds the wired-only hook.

Host tests in `scripts/run_tests.sh`: `wireless_pairing_test`, `install_wireless_test`
(installer stage: install, upgrade, both uninstallers, unsupported unit, failure rollback),
`startup_wireless_test` (`carplay_startup.sh` in wired and wireless owner modes),
`alt111_wireless_test` (the AltScreen receiver with the paired key and encrypted frames over a
socket) and `wireless_media_contract_test` (upstream's `media.c` contract, stream 111 included).
The daemon's own Rust tests run with `cargo test` in the Rust image (150 tests).

Upstream's design documents are in its repository under
[`docs/wireless-carplay/`](https://github.com/luka-dev/mib2q-carplay-rgi/tree/main/docs/wireless-carplay).
