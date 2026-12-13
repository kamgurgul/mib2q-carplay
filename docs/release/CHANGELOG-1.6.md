# mib2q-carplay 1.6 - changelog

See the [1.6 release notes](RELEASE_NOTES-1.6.md) for installation and changes since [1.5](CHANGELOG-1.5.md).
Entries marked *car test pending* have passed bench tests and still need in-car verification.

See the [open issue review](ISSUE_REVIEW-1.6.md) for reproduction steps and remaining hardware checks.

## Added

- **Keep Audi guidance while CarPlay has no route** ([#67](https://github.com/kamgurgul/mib2q-carplay/issues/67)).
  *Car test pending.* Enable **CarPlay guidance only during phone routes** in CarPlay-RGI and reconnect.
  The menu sets `/mnt/app/root/carplay_rgd_per_route`. The default remains off. Opening a map alone
  leaves Audi guidance active. Phone guidance can cancel an Audi route and returns control when the
  phone route ends. Idle disconnects and duplicate stops in per-route mode no longer send blank arrows
  or text over Audi guidance. This cleanup also applies to Android Auto.
- **Renderer startup follows the cluster switches** ([#51](https://github.com/kamgurgul/mib2q-carplay/issues/51),
  [#75](https://github.com/kamgurgul/mib2q-carplay/issues/75)). Each session skips starting or restarting
  disabled renderers. It leaves existing shared processes alone. Wireless Android Auto keeps its
  transport when cluster video is off. The effect on guidance volume and Japanese DTV needs car tests.
- **RCC diagnostics** ([#103](https://github.com/kamgurgul/mib2q-carplay/issues/103)). Save logs flags
  a Tuner watchdog timeout in `info.txt` if present in the RCC log. Its role in the freeze is unknown.

- **Wireless CarPlay without a dongle** (from luka-dev's
  [MHI2Q-2026-12-06](https://github.com/luka-dev/mib2q-carplay-rgi/releases/tag/MHI2Q-2026-12-06),
  upstream `bfc8da9`). *Car test pending.* Pair the iPhone once over Bluetooth and accept the
  CarPlay prompt; it then connects over the MMI's own Wi-Fi hotspot by itself, also after standby.
  The installer patches the unit's own `btstack`, `smartphone_integrator` and Marvell Wi-Fi driver,
  adds the Rust `wireless-daemon` with an `rc.local` autostart and the access point's pf rules, and
  skips wireless cleanly (`wireless CarPlay skipped`) where a patcher does not know the binary
  (upstream: US P5087, ER P5092 and JP P1017 pass; CN K1004/P1404 skipped; P5145 unverified, P5152 tested here with Android Auto).
  A failed wireless step is undone (stock SI first) and the install ends *wired CarPlay only*. The
  first wireless install clears the stock CarPlay device list and the Bluetooth pairings, as
  upstream does (`keep_pairings` next to `custom.sh` skips that). USB and wireless adapters keep
  working and take priority. New MMI settings: *Wireless CarPlay* (on) and *Car Wi-Fi Internet*
  (off). Differences from upstream:
  - Pairing (HomeKit Pair-Setup/Pair-Verify, the encrypted control channel) is this project's own
    open-source code on Monocypher (`hook/wireless/pairing_oss.c`, `pairing_crypto.c`); upstream
    builds it from Apple's AccessorySDK, which is not public. Same on-disk pairing store.
  - The cockpit map runs over Wi-Fi with this fork's own AltScreen hook and renderer
    (`libaltscreen111_mhi2q.so`, `altscreen_render`), not upstream's in-hook AltScreen module.
    The wireless module admits stream 111 and derives its key; the AltScreen hook claims it once
    per SETUP and opens each frame as a ChaCha20-Poly1305 record (no MFi-SAP AES key exists over
    Wi-Fi). Over Wi-Fi the cluster is offered at 24 fps at most, as upstream does; *Cluster Map
    Frame Rate* (30/60) applies over USB, and `/mnt/app/root/mibr-carplay111-wireless-fps`
    (5..60) moves the Wi-Fi cap. `/mnt/app/root/carplay_wireless_alt.off` leaves the map out of
    wireless sessions only.
  - The MMI keeps USB CarPlay enabled and the stock Connection Manager icons. Live call
    states on the cluster phone tab remain unavailable during a wireless CarPlay session.
  - The daemon declares InitiateCall `0x415A` (cluster favourite dial), which upstream's rejects.
  `libcarplay_hook.so` now carries upstream's AirPlay/HTTP seams, wireless module and receiver
  bridge; all of it stays inert unless `dio_manager` runs in wireless owner mode.
  `carplay_startup.sh` takes the dio ownership through `dio_owner_exec` when wireless is installed
  and logs `mode=wired|wireless` per generation. `carplay_cleanup.sh` leaves `mdnsd` running
  while the wireless runtime owns it. The logging mod saves a `wireless/` folder (passphrases
  redacted). Details: [`docs/wireless/README.md`](../wireless/README.md).
- **Wireless Android Auto without a dongle.** Tested on P5152. Built on top of the same
  Bluetooth + Wi-Fi wireless stack: the `btstack` graft registers a best-effort second RFCOMM
  service for Android Auto Wireless (`4de17a00-52cb-11e6-bdf4-0800200c9a66`), `wireless-daemon`
  handles the AA Wireless Bluetooth bootstrap (`WifiStartRequest` / `WifiInfoResponse` /
  `WifiVersionResponse`) and listens on TCP port `5277` (admitted by the updated PF rules),
  `libsi_adapter.so` admits wireless GAL (`app=1`, `SI_FLAG_APP_GAL`) and launches `aa_startup.sh`
  with `AA_WIRELESS_MODE=1`, and `libaa_cluster_hook.so` provides a 19-symbol USBDI-over-TCP shim
  (`aa_hook/aa_wireless.c`) presenting a synthetic AOAP `0x18D1:0x2D00` device to stock `gal` over
  `127.0.0.1:19822` (completely inert for wired and USB-dongle Android Auto). New MMI setting:
  *Wireless Android Auto* (on by default, `/mnt/app/root/aa_wireless.off`). Stock Bluetooth HFP/A2DP
  is never disconnected for Android Auto, and cluster map FPS is capped to 30 fps over 2.4 GHz Wi-Fi.
- **Console keys open CarPlay** (luka-dev PR #109 by @hxsseeb, a99371a, 2cd8119). *Car test
  pending.* While CarPlay is connected a tap on NAV/MAP opens the navigating app (or the default
  one), TEL the phone (the call during a call), MEDIA and RADIO Now Playing. Upstream's MEDIA opens
  the playing app's library through its `media_nav_hook`, which this fork does not have. MMI
  setting *Console Keys Open CarPlay*, on by default (`/mnt/app/root/carplay_console_keys.off`
  switches it off). Outside CarPlay the keys work as standard.

## Changed

- **CarPlay route text: a turn arrow instead of the circle before the next road.** The Virtual
  Cockpit text line showed a filled circle before the next road's name. It now shows the
  maneuver's direction (U+2190 to U+2199; U-turns use the down arrow, as the VC font table has no
  U-turn glyph). Roundabouts, arrival, follow road and unresolved maneuvers keep the circle. Text
  with exit information (in angle quotes) is unchanged. Car-tested on an Audi Q5 (reported
  2026-11-29): the arrows in every direction, the U-turn arrow and the roundabout circle
  displayed correctly.
- **Android Auto cluster key frame on demand is on by default** (issue
  [#79](https://github.com/kamgurgul/mib2q-carplay/issues/79)). Every switch between Android Auto
  and the MMI's own screens restarts gal's main-screen decoder, so the cockpit map's decoder steps
  aside and then needs a key frame. Android Auto sends one only every minute or two, so without
  this switch the cockpit map stood still for about a minute after each switch. With it, the
  cluster display's video focus is bounced (NATIVE, PROJECTED 200 ms later, at most every 10 s),
  and the phone restarts the cluster stream with a key frame. In #79's car log 001 (A4 B9,
  P5092/MU1329, through a wireless Android Auto adapter) the map moved again about 4 s after
  the switch, and the session stayed up. In 1.5 this was the opt-in GEM switch, with the marker
  `/mnt/app/root/aa_cluster.keyframe_refocus`. That file is no longer read, and the installer
  removes a leftover one. The way back is `/mnt/app/root/aa_cluster.keyframe_refocus_off`. The GEM button
  *Android Auto cluster key frame on demand ON / OFF* (now *default ON*) creates and removes it,
  deletes the 1.5 file, and is read live. The GEM status page lists the opt-out file.
  In verbose mode, `aa_cluster_hook.log` records `focus.refocus native for 200 ms (renderer needs a key frame)`, then
  `cluster.stop` / `cluster.start` and `tee.client keyframe after N ms (stream start)`; with the
  opt-out, `focus.keyframe_wanted (refocus off: ... present ...)`. Only one car so far. The
  reporter also once saw the plugin not start after turning the 1.5 switch on. That is not in a
  log yet, and save 001 shows nothing linking it to the switch: Android Auto had not started
  when it happened, and the switch only acts inside an Android Auto session. If Android Auto
  drops right after switching between it and the MMI, turn the switch OFF and send logs.

- **Android Auto: only the car's turn card during route guidance, always** (issue
  [#56](https://github.com/kamgurgul/mib2q-carplay/issues/56)). In 1.5 this was the opt-in
  switch *Android Auto hide phone turn card ON / OFF* (GEM) / *Hide Android Auto Turn Card*
  (MMI), default OFF. NuiQuant's test of 1.5 (A4 B9, Google Maps and Yandex, large, Classic and
  Sport) showed it working: with *Route guidance* ON the app's card is gone and the car's
  arrow remains, with *Route guidance* OFF the app keeps its card, and the ETA line is no
  longer hidden with the 1.5 insets. No drop was traced to it (that car also loses Android Auto
  now and then on stock software). With the switch off, route guidance shows two turn cards.
  So the switch is removed from both menus and the hook sends the flag (UiConfig field 5 =
  `[5]`) at every phone connect while *Route guidance* is ON. It is still decided at connect
  and kept for the session (#19), and the 1.5 limits stay: the flag does not follow the
  cockpit hiding the arrow tile during a route, and an app that sends no turn events then shows
  no turn card. The way back is a file with no menu entry,
  `/mnt/app/root/aa_cluster.turncard_off` (listed on the GEM status page); the 1.5 marker
  `aa_cluster.turncard` is no longer read, and the installer removes a leftover one. Reinstalling the
  GEM menu removes the old button. `aa_cluster_hook.log`: `uiconfig.set ... turncard=car|phone`.
  The flag itself is in `libaa_cluster_hook.so`; the jar only loses the MMI switch. *Car test
  pending* for the always-on default.
- **The cluster map picked with a long roller press is remembered.** *Car test pending* (bench
  tests and a simulated HMI restart pass). Until 1.5, choosing the Audi map with a long press of
  the left steering-wheel roller lasted only for that phone session: every reconnect or car
  start brought back the phone map. The choice is now saved in `/mnt/app/root/cluster_map_source`
  (`phone` or `audi`). It survives phone reconnects and car restarts and is shared by CarPlay and
  Android Auto. A missing or invalid file means the phone map, so existing installs start as
  before. Only a long press writes the file; disconnects, route changes and the phone video
  dropping out do not. The press switches the map at once, and the file is written on a
  background thread (temporary file, rename, `sync`), so a slow flash never delays the switch,
  and a write that fails keeps the previous choice. As before, the Audi map is shown until phone
  video is live. With the Audi map saved and *Pause Hidden Cluster Map* on, the phone stream is
  paused from the start of the session, and a long press brings it back even before video is
  live. The GEM status page shows the saved choice under *Options*. In `carplay_java.log`, a saved
  Audi choice is a warning when the MMI starts (`ClusterMap: loaded Audi map ...`), so logs at the
  default level show why the phone map stays off the cluster; a failed save is a warning too.
  Verbose logging adds `saved phone map` / `saved Audi map` and `ready (... saved map: Audi)` at
  session start. To go back to the phone map, long-press again. Deleting the file also works, but only from the next car
  start, because the choice is read once when the MMI starts.

- **HW301 dongle images are release assets, no longer in the repository.** Every published
  release now carries the newest image, built by CI from that release's source:
  `hw301_v1180.tar` (the image to flash), `hw301_v1181.tar` (the same version with logging) and
  `hw301_SHA256SUMS.txt`. Download them from the release page instead of
  `dongle/hw301/fw/` in a checkout; the flashing steps are otherwise unchanged
  ([HW301 dongle](../deploy/hw301-dongle.md)). A rebuild changes only the `clbuild.txt` marker:
  rebuilt from the same source, v1180 and v1181 matched the car-tested images file for file apart
  from that marker. Earlier images (v1160 to v1179) are in git history
  ([list](../../dongle/hw301/README.md#earlier-images)). The stock v1.26 / v1.29 images and the
  FEL restore image stay in `dongle/hw301/fw/`.

## Fixed

- **Saved wireless phones that returned after deletion.** *Car test pending.* Both Audi
  Smartphone Interface and Connection Manager now remove the selected idle Android Auto or
  CarPlay entry and send the matching wireless identifier to the smartphone integrator. A
  stale Bluetooth update cannot immediately start another probe. USB phones and active
  sessions keep the stock handling.
- **USB Android Auto handover** (saves 033–034). The MMI accepts a USB phone during
  wireless CarPlay startup. Wireless Android Auto defers its invitation while USB owns
  projection and removes the temporary wireless entry when its session ends.
- **No phone map in the Virtual Cockpit over wireless Android Auto** (head-unit logs 030-033).
  Save 036 confirmed both cluster channels open on P5152 and 3,720 hardware-decoded frames
  without damage. Previously the cockpit stayed on the Audi map or an empty view.
  In the earlier wireless sessions the phone got the same offer as over USB but never opened the cluster display
  (`cluster.at_main_start video_open=0 input_open=0`, renderer `frames=0`), while the same Pixel 6
  opened it over USB in the same boot (save 033). The cluster sink offered only 1920x1080; the main
  screen, which the phone took over the 2.4 GHz hotspot, offers 1280x720. Assumed cause (the
  phone's own log was not available): the phone drops 1080p on that link. Wireless sessions now
  offer the cluster display as 1280x720 with a centred 1280x480 viewport, density and insets at
  8/9, and `altscreen_render` enlarges that viewport to the 1440x540 terminal (it reads the
  stream size the hook writes to `/tmp/aa_cluster_stream`). USB is unchanged. File-only switches:
  `/mnt/app/root/aa_cluster.wireless_1080p` (old stream over Wi-Fi) and
  `/mnt/app/root/aa_cluster.720p` (new stream over USB too). See
  [Android Auto overview](../android-auto/overview.md#wireless-720p-cluster-stream).
- **Wireless Android Auto after a Wi-Fi drop** (save 035). *Car test pending.* The hook
  now publishes the stream size directly in QNX shared memory. The old rename failed and
  caused every wireless session to offer 1080p. After a ping timeout, the daemon can
  service a pending request on a retained Bluetooth channel and release the idle channel
  for CarPlay. The MMI skips immediate automatic activation of the departing Android
  phone, and SI completes pending removal even if idle status retains the device ID.
- **Wireless Android Auto never started while an idle iPhone held the Bluetooth link** (head-unit
  logs, December 2026). *Car test pending.* The patched `btstack` has one RFCOMM slot for CarPlay
  and Android Auto. An iPhone whose wireless CarPlay had failed (released to Bluetooth fallback
  after three connect timeouts, declined by iOS, or denied by SI) kept its idle iAP2 link for the
  rest of the drive, so the graft rejected the Android phone's own connects (`rfcomm open REJECT
  ... rejects=64`) and the daemon never sent the Android Auto probe Java asked for. Now
  `wireless-daemon` closes such a link when an Android Auto probe is waiting (`[aa-bt] yielding
  idle iAP2 RFCOMM gen=N peer=... to pending Android Auto probe`) and dials the Android phone once
  it is gone. A link with a CarPlay session starting or running, an iPhone still on its CarPlay
  attempts, or a link that came up less than 15 s ago and has not offered CarPlay yet is never
  closed. For 60 s afterwards nothing redials the iPhone by itself (`holding
  CarPlay auto-reconnect for 60s`; a wake signal waits until then), but a tap on it in the MMI
  connects it at once.
- **A parked iPhone back on the car's Wi-Fi did not start CarPlay** (same logs). *Car test
  pending.* After its three connect attempts the iPhone's Bluetooth link stayed up and the daemon
  looked for it only by DNS-SD, every 20 s. The iPhone rejoined the hotspot, but it announces
  CarPlay only after a new start request, so all six searches timed out; only a tap or a Bluetooth
  reconnect would have helped. Now hotspot client activity (a DHCP lease or traffic) while the link
  waits like that sends the CarPlay start request again, with a fresh three-attempt budget
  (`[wireless-recovery] uap0 client activity with parked RFCOMM generation N; re-offering
  CarPlay`): at once, then no sooner than 90 s and 180 s later, three times at most per Bluetooth
  connection, so a busy hotspot cannot restart CarPlay on an absent phone forever (`uap0 presence
  re-offers exhausted; waiting for tap or Bluetooth reconnect`). A session that streams restores
  the three. An Android Auto probe waiting for the same link goes first.
- **Wireless Android Auto refused at the last step, shown as Baidu CarLife** (head-unit logs
  024-026). *Car test pending.* The Android phone got through the Bluetooth handshake, joined the
  car's Wi-Fi and connected to port 5277; then SI refused it, and the MMI listed it as Baidu
  CarLife with no way to delete it. Two causes:
  - The SI adapter wrote the phone's connection method as 8 into SI's own device record. SI
    stores methods with other bits than the `CONNECTIONMETHOD_*` values it publishes to the HMI
    (MirrorLink 0x1, CarPlay 0x2, GAL 0x4, CarLife 0x8, converted for the HMI to 1/4/8/32 by the
    stock `smartphone_integrator`), so 8 was CarLife: SI published the phone as CarLife
    (`[SIDevices] ... type=WLAN ... method=0x20 CARLIFE`), the MMI started it as CarLife, and SI
    refused to start it as Android Auto (*policy denied*). CarPlay was right by chance (its 2 is
    SI's CarPlay bit). The adapter now writes SI's GAL bit, also into a device an older build
    announced, and SI's app number for Android Auto (1) was confirmed from the same binary.
  - SI answers *busy* for 6 s after the first phone appears unless it is the last-used phone (the
    iPhone), and the daemon dropped the phone at once. It now keeps the connection and asks again
    every 0.5 s for up to 10 s (`[aa-wireless] SI busy for wireless GAL ...; retrying`).
  A phone SI does not admit is removed from SI again with FORGET_PEER (REMOVE was answered
  *stale*, because the refused start had already advanced the phone's SI session).
- **Wireless Android Auto stopped 6 ms after it started** (head-unit log 027). *Car test pending.*
  With the CarLife fix the MMI asked for the Android Auto disclaimer and SI started `gal`, which
  stopped at once with `TEARDOWN_PHONE_REMOVED`. Stock `gal` opens a USB connection per job:
  first a mode-switch check (attach, see the phone is already in accessory mode, disconnect, no
  transfer), then the data connection. The USB shim in `libaa_cluster_hook.so` turns each
  connection into a connection to `wireless-daemon`'s local bridge. The daemon relayed the first
  one, which closed without a byte, so it ended the session and cancelled the phone in SI. SI
  passes that cancel on to `gal` as "phone removed". The bridge now skips a connection that closes
  before `gal` sends anything (`[aa-wireless] gal closed bridge connection #1 ... (USB mode-switch
  check); waiting for its transport`). It keeps the phone waiting and relays the connection that
  starts AAP, sending the phone `gal`'s first bytes first. A session end now says who closed and
  how much went each way (`AAP wireless session ended for ... after N ms, phone closed; phone->gal
  N B, gal->phone N B`). The shim logs each USB connect and disconnect `gal` makes
  (`wireless.usbdi usbd_connect` / `usbd_disconnect` in `aa_cluster_hook.log`).
- **Accepting the Android Auto disclaimer started a CarPlay search for the iPhone** (head-unit log
  027). *Car test pending.* After the disclaimer the MMI sends SI a connect for the Android phone.
  SI hands that to `wireless-daemon` as a manual connect, and the daemon, which only knew
  CarPlay keys, probed the last iPhone three times. It now logs the Android Auto request
  (`[aa-bt] manual connect #N: HMI asked for Android Auto ...; no CarPlay probe`) and leaves the
  phone to the Android Auto bridge, which SI lets through after such a request.
- **Stale Android Auto and Baidu CarLife phones in the MMI's phone list** (head-unit logs 024-027).
  *Car test pending.* The MMI previously kept stale entries in its own storage. The wireless Android Auto attempts above left a Baidu CarLife entry and
  *Android Auto* / *Android* entries there, also after SI itself forgot them. The HMI patch now
  filters the saved list when the MMI starts, and the stock code saves the filtered list right
  away. A CarLife entry named *Android Auto* is always dropped (only that adapter bug made such
  entries). Once, on the first start with this build, every CarLife entry is dropped, as well as
  Android Auto entries named *Android Auto* (the daemon's name for wireless phones) or *Android*.
  A marker, `/mnt/persist/carplay/hmi_phone_list_cleanup.v1`, records that this was done. A phone
  that comes back is added again, and the MMI asks for the Android Auto disclaimer once more.
  CarPlay phones and Android phones saved under their model name stay.
- **Wireless CarPlay never came back after a BT/Wi-Fi chip reset** (head-unit logs 022/023).
  *Car test pending.* When the stock Bluetooth application crashes, the unit restarts `btstack`,
  resets the BT/Wi-Fi chip and reloads the Wi-Fi driver. The reload recreates the access point
  without the CarPlay vendor element in its beacon and without the WMM/TX power tuning, and the
  daemon applied both only once per run, so the iPhone authenticated over Bluetooth but never
  joined the car's Wi-Fi and every start request timed out. `wireless-daemon` now notices the
  reload without any extra radio commands (uap0 disappearing from the interface list, or its packet
  counters starting again) and re-applies both once no Wi-Fi CarPlay or Android Auto session is
  up (`[wifi-ie] uap0 driver reload detected; re-applying CarPlay IE and WMM/TX power`).

- **Route guidance kept when the app sends maneuvers before the route** (luka-dev ca5d158).
  *Car test pending.* iOS (CRAccNavController) and Apple Maps send 0x5202 maneuvers and 0x5204
  lanes before the 0x5201 route update on a cold start, an app switch and a reroute, and never send
  them again. The hook used to drop a maneuver that arrived before its route, or one belonging to
  a new provider whose 0x5201 had not named it yet, so the cockpit could stay on follow road with
  lanes missing until the next maneuver. Now maneuvers and lanes are cached in any order and ship
  with the route's first active 0x5201; a provider switch keeps what the new app already sent;
  an explicit route end still wipes them.

- **TV (DTV) dropped frames after one phone session until the next reboot** (issue
  [#75](https://github.com/kamgurgul/mib2q-carplay/issues/75), S4 B9, `MHI2Q_JP_AUG22_P1017` /
  MU1017, Android Auto). *Car test pending.* The first phone session after boot set the cockpit's
  video stream to stock context 74 at 30 fps, with the Android Auto cluster map off as well, and
  nothing ever set it back. That stream is encoded to H.264 by `videoencoderservice` on the
  video core that the main screen's decoders share, and stock never asks for more than 10 fps
  there. The TV picture became a flip-book from the moment the phone connected, also after the
  phone was gone, until the next MMI restart. Now the cockpit stream stays stock's until a session
  needs one of the patch's own contexts: ctx 80 for the maneuver arrow over the Audi map during
  route guidance, 81/82 for the phone map. Those contexts still run at 30 fps. When none of them is
  needed any more (route over, long press to the Audi map, disconnect), the stream goes back to
  the context and rate stock last asked for. While a phone session owns the stream, stock's requests are
  recorded instead of applied (until 1.5 they were dropped for the whole session). On the A4/A5-class
  cockpit stock never sets a rate, so the hand-back uses stock's own full rate, 10 fps. A session
  without route guidance or phone map leaves the cockpit stream alone. `carplay_java.log`:
  `cluster handed back to stock: ctx N ... at N fps`.

- **Cluster map off-centre at connect until VIEW was pressed twice** (issue
  [#68](https://github.com/kamgurgul/mib2q-carplay/issues/68), Yandex Maps, wired CarPlay, Q7
  2017). *Car test pending.* After a connect the puck sat low and left, under the scale bar;
  switching the cockpit to the small map and back put it in place. The phone now gets the
  same view data at connect that a VIEW press gives it:
  - `/info` declares `adjacentViewAreas` next to `initialViewArea` on the cluster display, the
    same list (every other view) `updateViewArea` carries. Until 1.5 `/info` had only
    `initialViewArea`, and the `updateViewArea` after the first `showUI` repeats that view, so
    nothing completed the starting view state until a real switch. The MHI3 native helper
    declares both as well.
  - Java sends the cockpit layout when a new session's hook connects to the bus, about 1.5 s
    before `/info`, so `initialViewArea` is the visible map's view. Until 1.5 it went out only
    once video was live, so `/info` always said wide and a classic or Sport cockpit started on
    the wide SafeArea until then. With a small map and no stock layout yet the skin is unknown
    and the hook keeps wide.

  One ViewArea (`mibr-carplay111-viewareas.single`) keeps the old `/info`. Logs:
  `GEN2 ViewAreas=3 initialViewArea=0 (wide) adjacentViewAreas=2` in `altscreen111.log`,
  `AltScreen view area for the new session (initialViewArea) -> ...` in `carplay_java.log`.
  The HW301 dongle (v1176 and later) passes the car's display and its `updateViewArea` to the
  phone field for field, so both changes reach the phone through it with the head unit alone.
  The dongle source adds the dongle's own case. It keeps the car's display for the whole car
  session, so a phone that reconnected while the dongle stayed connected to the car started
  in the view from the start of that car session. The phone's `/info` now takes
  `initialViewArea` and `adjacentViewAreas` from the car's latest `updateViewArea`, which the
  dongle already keeps for replay. An index outside the display keeps the car's own view, and
  an adjacency that is not a list of other views is dropped. Dongle log: `/info
  initialViewArea=N from the car's last updateViewArea`. This part is in dongle image v1178
  (car-tested build `v1178-20261124092549`); v1179 (`v1179-20261124092559`) is the same version
  with logging. Otherwise identical to v1176, which stays available. Car-tested (reported
  2026-11-25). The archived v1167 image builds its own `/info` and is unchanged.
  The other half of #68, the roller not zooming Yandex, is the app: iOS accepts our `changeMapZoomLevel`
  (`status=0`) and hands it to the app, which ignores it, as Waze does.

- **HW301 dongle: CarPlay would not open on the MMI after verbose logging was switched on**
  (car logs 2026-11-17, saves 004/005; audio kept playing). *Car test pending.* The dongle's
  stock proxy gives the car about 0.5 s to answer its main-screen SETUP after the phone's first
  picture, then hands the screen back to the car (`sendMainScreenModes(1,500,500,500)` in
  `recvCarPlayVideoFrame`). With `carplay_verbose` set, the AltScreen hook wrote its per-command
  FLIGHT traces inside the AirPlay control calls, about 25 lines per `modesChanged` at 3 to 30 ms
  each, so the three `modesChanged` the dongle sends first held the SETUP back by 0.8 to 1.1 s.
  Every attempt to open CarPlay bounced back about 1 s later. `altscreen111.log` is now written by
  its own thread: the control path only formats a line and queues it (256 lines, the oldest are
  dropped and counted when full); lines from before the deferred runtime start are written in
  place as before. Wired CarPlay has no such deadline, which is why it never showed this.
- **AltScreen hook: the log rotation never worked on the unit.** `/tmp` is `/dev/shmem`, which
  refuses `rename()`, so `altscreen111.log` grew past its 512 KB cap (866 KB in save 005) and
  every line past it cost a failed rename and an extra open. Rotation now copies the file to
  `.1` and truncates it when rename is refused.
- **CarPlay main-screen SETUP no longer waits for the cluster decoder.** *Car test pending.* The
  hook asked the cluster renderer to free the shared video core only when stock's SETUP 110
  arrived, and waited 100 to 170 ms for it there. Through the HW301 dongle that wait took a third of
  the 0.5 s answer window (the first attempt after save 003 bounced once). The `modesChanged` that
  gives the main screen to the phone now stamps the yield file at once (`hw yield (screen-to-phone):
  stamped ahead of the main-screen SETUP`), so the decoder is free about 0.3 s later when the
  SETUP comes; the SETUP still checks and waits if it is not.
- **"Your iPhone is in Apple CarPlay mode" still came up on some phone entries** (issue
  [#69](https://github.com/kamgurgul/mib2q-carplay/issues/69), P5092, wired iPhone). *Car test
  pending.* After a skip the phone app was left on the popup while the screen went to CarPlay.
  The phone app keeps deep history, so the next MENU -> Telephone, or TEL while the popup
  showed, brought the popup back straight from history without checking anything. The skip
  only hooked those checks: five phone transitions and system 833. That is why the popup
  showed with no `Telephony` log line, and why the result depended on which phone screen was
  last open. The skip now also fires whenever the popup's phone state is entered by any route
  (`CarPlay popup skipped (phone state 300553 entered)`). It is found by its stock label, not
  a firmware-specific number, and it fires only while the stock choice says CarPlay holds the
  phone. The old hooks stay. A second press from the same entry within a second is dropped
  (it would flip the toggle back), and verbose logging now shows that drop. System transition
  833 is not the TEL key, as the code comment said: TEL reaches the phone app through its slot
  and history.
- **Green "!" on the cockpit's phone icon with CarPlay** (HW301 dongle, 2026-11-25).
  *Car test pending.* Cause: while CarPlay owns the cluster phone tab, the cockpit is told an
  HFP phone is on, but the lock state (BAP LockState) still came from stock. Stock
  `BAPPropertyTelLockState` sends 8, "SIM not available (not plugged in)", whenever no
  Bluetooth phone is attached to the car, which with CarPlay over a dongle is always; and the
  lock state was not even marked supported. CarPlay now marks it supported, as stock does for
  every phone, and sends 0 (NoLock); stock's value is held and replayed when CarPlay ends
  (`VC lock state NoLock (stock N held)`, `stock lock state N` in `carplay_java.log`).
  Found from a photo (the "!" sits on the phone icon, not on the signal bars) and SD logs 010/011
  (2026-11-29), where signal, registration and battery all reached the cockpit correctly and
  the "!" stayed. Two changes made on the way stay, because they also match stock:
  - a RegistrationStatus not reported since the last reset (`hook/telephony` clears it on every
    new Identify and disconnect, and iOS re-sends only the params that change) is sent as
    registered home instead of 0 (not registered);
  - the packet data type is 0xFF (unknown packet data network) instead of 0x00 "no data
    service", which stock never sends.
  `carplay_java.log` also logs what the iPhone reports
  (`iPhone registration R [airplane] carrier C -> VC register state S`). Right after a connect
  the iPhone may report 6 (emergency calls only) for a few seconds before 4 (home).
- **HW301 dongle: no iPhone battery on the cockpit's phone tab** (SD logs 008/009,
  2026-11-29). The car asks for the battery (StartPowerUpdates `0xAE00`)
  at every connect, but the stock dongle never passes the iAP2 power messages on: they are
  not in its Identify to the iPhone, and its relay drops them. The cockpit therefore got
  "battery level not received" for the whole drive. The dongle's route guidance bridge now
  carries them too: the iPhone's Identify gets StartPowerUpdates/StopPowerUpdates and
  PowerUpdate, the iPhone is asked for battery level and charging state once the car asks (and
  again when it reconnects), and its PowerUpdate goes to the car with those two values only.
  If the iPhone rejects the Identify, the dongle drops the battery and keeps route guidance.
  First car pass 2026-11-29 as v1181 (SD logs 010/011 and the dongle log): the iPhone accepted
  the Identify and its battery reached the cockpit (`iPhone battery 59% -> VC level 59`). The
  release image v1180 itself is car-tested too (reported 2026-12-03). Nothing changes
  on the head unit, which already reads PowerUpdate. New dongle image v1180
  (`hw301_v1180.tar`, attached to this release), now the newest HW301 image; `hw301_v1181.tar`
  is the same version with logging. The car-tested builds were `v1180-20261129185611` and
  `v1181-20261129185623`; the release's own builds differ only in that marker. Otherwise
  identical to v1178, which stays available. Off switch: `/mnt/UDISK/cluster_battery.off` on the dongle.

- **Android Auto cluster key frame on demand: no second stream restart 10 s after the first**
  (issue [#79](https://github.com/kamgurgul/mib2q-carplay/issues/79), car log 001). This is the
  switch's first car test (A4 B9, P5092/MU1329, through a wireless Android Auto adapter). After a
  switch from Android Auto to the radio (`hw.yield why=stop` at 400.8 s), the renderer came back
  at 403.8 s and the hook bounced the cluster focus at 404.2 s. The phone restarted the cluster
  stream with a key frame at 404.9 s, so the cockpit map moved again about 4 s after the switch
  instead of about a minute later, and the session stayed up. But a second bounce followed at
  414.2 s for nothing. The renderer had kept asking during the ~0.3 s the phone took to react,
  and that request was kept until the 10 s gap was over, although the key frame had come
  meanwhile. That second restart met a renderer that was decoding, which took it for the end of
  the session (`session over; last picture kept 1500 ms`) and dropped `.live` until the new
  stream came. The tee's request now stands while the renderer still needs a key frame and
  clears once one has reached it, or when the renderer goes away. A request answered inside the
  gap is not served again, one still standing after the gap is (as before), and a resume from
  *Pause Hidden Cluster Map* counts as a bounce. On by default from 1.6 (see *Changed*).
- **Android Auto cockpit map stood still after a picture the tee could not keep.** *Car test
  pending* (not seen in a log yet). A picture over the tee's 2 MB limit, or one it had no memory
  for, broke the running group: the tee then dropped everything until the phone's next key
  frame, but asked for none, so the cockpit map stood still for the minute or two Android Auto
  takes to send one. The key-frame request (and so *key frame on demand*) only covered a key
  frame dropped for the 8 MB cache budget. Now a renderer that has caught up to such a picture
  raises the same request, and so does one that connects meanwhile, once it has the cached
  pictures. The request clears when the phone's key frame has reached it, as before. Log:
  `tee.drop picture over 2 MB mid-stream: waiting for the phone's next key frame`, once per
  broken group, then `tee.client keyframe after N ms (the tee had none: ...)`.

- **The installer said DONE when it had not patched the configs, and a failed update left half
  a release.** *Car test pending* (host tests under ksh, dash and sh). An SI json or
  `dio_manager.json` the installer could not patch only printed a `WARN`, then `DONE (install)`,
  and the run counted as a success, so the one-run setup also reported the release installed.
  The CarPlay hook then never loaded, or route guidance never arrived. And files went live one
  by one: a copy that failed halfway (card read error, full flash) left a new
  `carplay_startup.sh` next to an old monitor. Now every file is copied next to its destination
  first, and both configs are edited into temporary files. Only when all of that worked does
  anything go live, by renames. Otherwise the staged files are removed and the run ends with
  `FAILED (install): nothing was replaced on the unit.` and a non-zero exit, and the release that
  was installed keeps running. The Android Auto `"gal"` child is optional: if it is not in the
  stock shape, CarPlay is installed, Android Auto stays stock, and the run ends with
  `DONE (install), but no Android Auto cluster map (WARN above)`.
- **Uninstall could bring back an outdated config.** The stock backups
  (`smartphone_integrator.json.carplay-stock`, `dio_manager.json.carplay-stock`) were taken only
  once. After a firmware update or a manual restore put the stock configs back, a new install
  kept the old backups, and a later uninstall restored them over the newer stock files. A backup
  is now taken again whenever the live config is stock: an SI json that runs none of our
  launchers, a `dio_manager.json` without route guidance (`0x5200`; no stock list has it, every
  release adds it). A config an earlier release patched still keeps the first backup.
- `scripts/build_release.sh` defaulted to version 1.5, so a 1.6 build without `VERSION=` was
  labelled 1.5. The default is now the newest `docs/release/CHANGELOG-<version>.md`, and the
  script stops until that version's `RELEASE_NOTES-<version>.md` exists.

## Improved

- **Quieter diagnostics.** Normal logs retain connection failures, map geometry and channel
  status at main-screen start. Use verbose mode for detailed Bluetooth, graphics, key-frame
  and channel traces. Raw navigation packet dumps have been removed. Normal SD captures
  omit the trip record, saved wireless policy, local Bluetooth address and network leases.
- **Wireless CarPlay connects sooner after the car starts.** *Car test pending.* After a boot the
  daemon held its first connect until the HMI wrote `/tmp/startupFinishedFlag`. On the logged unit
  that flag appears only about 60 s after boot, so the 35 s fallback always ran out first: Bluetooth
  link at 45 s, CarPlay streaming at 50 s, although the iPhone was on Bluetooth at about 22 s and
  on the car's Wi-Fi at 25 s. The jar now writes `/tmp/carplay_hmi_ready` as soon as the HMI's
  CarPlay controller has registered its DSICarplay listener (`CarplayDSILifecycleController.init()`,
  when TerminalMode starts; removed again on `deinit()`). A first test build opened the wait on
  that marker alone, at 13 s: the daemon dialled the iPhone before stock Bluetooth had reconnected
  it, the stock Bluetooth application crashed 0.1 s after the CarPlay start (`run fault ...
  eso/bin/apps/bluetooth`) and the unit reset the BT/Wi-Fi chip. Now the wait opens early only when
  the marker is there AND the phone has been connected by stock Bluetooth for 3 s (the jar's
  `/tmp/carplay_bt_wake` for a known CarPlay phone): `[wireless-bt] HMI ready and phone settled on
  Bluetooth; cold-boot connect enabled`. The daemon then dials over the phone's existing link, the
  order of every earlier boot. Expected first connect on that unit: about 25-30 s instead of about
  50 s. Otherwise the flag, the 35 s fallback and a manual tap open the wait as before.

- **No Bluetooth visibility switch while stock Bluetooth reconnects a phone.** *Car test pending.*
  The jar makes the MMI discoverable while wireless CarPlay waits for a phone and connectable-only
  once a session starts. In the boot above that switch could come about 80 ms before the stock
  Bluetooth application crashed, inside its start-up reconnect. `CarPlayBtProfileGuard` now follows
  the stock reconnect indicator (`ReconnectInfo`, bits 2 and 4, the test the stock HMI uses for
  "phone reconnecting") and holds either switch until the reconnect is over, at most 60 s; it is
  never dropped.

- **Route-start diagnostics without verbose logging.** `carplay_hook.log` (WARN level) now records
  each `route_state` change with the number of cached maneuvers and lane events, a route reset
  frame that drops cached data, and a current maneuver with no `0x5202` data yet (once per index
  and route). Reason: on the first long Apple Maps route through the HW301 dongle (2026-11-17)
  the cockpit arrow stayed on *follow road* and the lane events came without lanes, and the
  WARN-only log could not tell where the maneuvers were lost.

- **Save logs collects the HMI's crash evidence** (issue
  [#62](https://github.com/kamgurgul/mib2q-carplay/issues/62)). An MMI restart leaves a `j9`
  core (the HMI, which our jar runs in) and the stock HMI's error dumps in
  `/mnt/ota/system/logs/` (`-DErrorDumpDir`). Both are on persistent flash and survive the restart,
  but the logging mod never copied them: #62's upload listed four `j9` cores, all at 5 min of
  uptime, and contained none. They are now saved to `core/` and `errdump/` (`errdump_ls.txt` lists
  the folder; at most 1 MB per file and 16 MB in all). The size check also handled a `wc` that
  pads its output, so a vidc dump could be skipped. The bug report form and the mod now describe
  how to catch a problem that only happens at power-on: persistent *Verbose logging ON*, start
  with the phone connected, save after the problem and again after the restart.

- **New action: SI, Android Auto and CarPlay files to SD, and stuck-phone cleanup** (`aa_extract`,
  GEM button *Copy SI, Android Auto and CarPlay files to SD + remove stuck Android Auto phone*, and
  an M.I.B. mod). Copies the stock and patched `smartphone_integrator`, `libsi_adapter.so`, SI
  configs, `gal`, `libautoreceiver.so`, any gal/Android Auto/CarLife configs, `dio_manager` and the
  stock AirPlay/CarPlay/iAP/MFi/pairing libraries (Apple's pairing code, to compare with this
  project's open-source one) to `<card>/aa_extract/` (16 MB cap per file, folder listings,
  checksums), then removes wireless Android Auto phones from SI's device
  list with the new `wireless-daemon --si-forget-aa <aa:key | address>`: the phones given as
  arguments, listed in `<card>/aa_extract_phones.txt`, or connected over Bluetooth since power-on.
  Wireless Android Auto stays on.

- **Diagnostics for wireless Android Auto and the stock Bluetooth crash.** The `btstack` graft now
  logs every RFCOMM open on the Android Auto channel and every refused CarPlay-channel open with
  the service and whether the slot was busy. Dial results include the stage reached
  (`sdp-no-channel`, `rfcomm-refused` or `connected`). In verbose mode the jar logs
  SI device-list changes and connection states, including the transport and method bits.
  Save logs also keeps the stock Bluetooth application's cores
  (`bluetooth*.core.gz`) and, when there is one, the binary they belong to, so the crash address
  can be resolved off the unit.

- **Android Auto cluster map on Japanese firmware `MHI2Q_JP_AUG22_P1017` (MU1017, issue
  [#74](https://github.com/kamgurgul/mib2q-carplay/issues/74)).** The unit's
  `libautoreceiver.so` is byte-identical to the MU0918 one; its `gal` is another build. The
  hook gets a built-in receiver profile `MU1017`, and `scripts/aa_receiver_profile.py` reports
  that `gal` as "nothing to port". `aa_cluster_hook.log`: `init enabled profile=MU1017
  gal=pinned`. Validated on the car by the reporter (Audi S4 B9).

- **Android Auto: the cockpit map's key-frame waits are logged** (issue
  [#79](https://github.com/kamgurgul/mib2q-carplay/issues/79), A4 B9, P5092/MU1329, Samsung S25,
  Yandex). On #79's unit, each switch between Android Auto and the MMI menus froze the cockpit
  map for about a minute. Cause, from the log: gal stops or starts its main-screen decoder on
  every such switch (slog `VideoRenderer stopped` at the second of `hw.yield why=stop`, 40
  minutes into one session). The cluster decoder yields (issue #14) and resumes 3 s later. It
  then needs a key frame, which the tee keeps for only ~17 s, and Android Auto sends one every
  minute or two. Nothing asked the phone for one unless *Android Auto cluster key frame on
  demand* was on (opt-in in 1.5; #79 had it off, and from 1.6 it is on by default). The docs said gal's
  decoder runs for the whole session, which this log disproves (`docs/altscreen/hw-decoder.md`,
  `docs/android-auto/overview.md`). 1.5 could not show how long these waits were:
  `focus.keyframe_wanted` was logged for only the first 8 checks of the gal process. In verbose mode
  `aa_cluster_hook.log` has one `focus.keyframe_wanted` line per wait, and the tee logs its end:
  `tee.client keyframe after N ms`, with `(cached)`, `(stream start)` or `(the tee had none:
  waited for the phone's next one)`, or `tee.client gone after waiting N ms ...` for a client
  that left first.

## Tests

- The stock Java deletion dispatcher and Connection Manager menu tests cover idle, active,
  wired and invalid identities. The Bluetooth and wireless daemon tests check that a pending
  invitation for a deleted phone cannot consume another phone’s request.
- `tests/test_wireless_pairing.py` (in `run_tests.sh`): the pairing code built for the host and
  driven by an independent client (Python standard library; X25519, Ed25519 and
  ChaCha20-Poly1305 written from RFC 7748, 8032 and 8439 and checked against their vectors, SRP
  with Python integers, the 3072-bit group recomputed from RFC 3526's formula): Pair-Setup with
  methods 0 and 1 (MFi signature over SHA-1 of the HKDF challenge, certificate in TLV8
  continuation items), wrong setup code, Pair-Verify, unknown controller, derived keys, the
  1024-byte records of the control channel over a socket pair (partial reads and writes, tampered
  record, end of stream) and the persistent store. 71 checks, also clean under ASan/UBSan
  (`SANITIZE=1`).
- `scripts/test_install_wireless.sh` (in `run_tests.sh`, every ksh/POSIX shell): the installer's
  wireless stage with a fake MicroPython on a sandboxed unit: install, re-install over itself,
  uninstall by the install mod and by the standalone uninstaller (everything back to stock),
  an unsupported receiver (skipped, wired installed), a patcher failing half way and a failed
  upgrade over a working wireless install (stock SI restored before its launcher's target goes).
- `scripts/test_startup_wireless.sh` (in `run_tests.sh`): `carplay_startup.sh` without the
  wireless stack, with it for a USB phone (owner helper, library path, generation), for a Wi-Fi
  phone under SI (env file, hook + AltScreen preload, hook only with `CP_WIRELESS_ALT=0` or the
  `carplay_wireless_alt.off` marker, mDNS, monitor), outside SI, and without its env file.
- `tests/alt111_wireless_test.c` (in `run_tests.sh`): the shipping AltScreen receiver in a
  wireless session against stand-ins for the hook's three exports: the cluster is offered only
  when the hook admits stream 111, the Wi-Fi fps cap (file and env), one key claim per SETUP,
  frames opened as
  ChaCha20-Poly1305 records over a real socket (only VIDEO_FRAME consumes a nonce), and a forged,
  replayed or skipped frame closing the stream and wiping the key. Also under ASan/UBSan.
- `tests/wireless_media_contract_test.c` (upstream, verbatim; in `run_tests.sh`):
  `hook/wireless/media.c` with stream-111 admission, single key claim, rollback and nonce reuse.
- `tests/rgd_timeout_race_test.c`, `tests/lane_guidance_e2e.c`, `tests/LaneGuidanceE2ETest.java`:
  upstream's any-order cases (Apple Maps handoff with maneuvers before the route, orphaned
  pre-route maneuvers wiped by an explicit route end).
- `tests/CarPlaySettingsTest.java`: the wireless and console-key settings and their 14
  translations (50 text keys).
- The wireless daemon's own Rust tests (195) pass with `cargo test` in the Rust toolchain image.

- `tests/ScreenClusterHandbackTest.java` (in `scripts/test_java_transports.sh`, issue #75): the real
  switch worker against a display manager that records every write. A session with no route and no
  phone map writes nothing to the cockpit stream, at connect or at disconnect (1.5 wrote
  `fps 0, ctx 74, fps 30` at connect). A route takes it over (72, 80, 30 fps) from the moment ctx 80
  is wanted. Stock's context and rate are recorded meanwhile, but not a re-sent ctx 80. The route's
  end restores stock's last context and rate, and with no stock request this boot it restores ctx 74 at 10 fps.
- `tests/aa_tee_test.c` (in `run_tests.sh`): each client's first key frame is logged once, as
  stream start, cached (three joins) or the phone's next one after an overflow; a client
  replaced while it waits logs how long it waited.
- `tests/aa_focus_test.c` (in `run_tests.sh`): with the opt-out file nothing is sent, and a wait
  logs one line however long it lasts, a request after a quiet spell starts a new one, and the
  ninth wait still logs. With no marker at all (the 1.6 default), #79's sequence (still asking while the phone restarts the stream, key frame
  inside the gap) bounces once, a request still standing after the gap bounces again, and a
  resume from pause does not bounce on top of itself.
- `tests/aa_tee_test.c`: the key-frame request stands while the client waits (reading it changes
  nothing), clears when a key frame reaches the client, and goes with a client that closes.
- `scripts/test_gem_menu.sh`: the status page lists `aa_cluster.keyframe_refocus_off`.
- `tests/aa_tee_test.c`: a picture over 2 MB in a running stream makes the watching client ask
  for a key frame until the phone's next one reaches it; with no client nothing is asked; a
  client that joins after the drop gets the cached pictures, then asks; one `tee.drop` line per
  broken group, none for a drop before the stream started.
- `scripts/test_install_payload.sh`: an update over an installed release with an SI json or
  `dio_manager.json` the installer cannot patch, or a copy that fails after the hook files were
  staged, exits non-zero with `FAILED (install)`, and every file and config on the unit is as it
  was; a `"gal"` child it cannot patch installs CarPlay and warns. Stale backups are taken again
  over a stock config, and the 1.5 settings files are removed (the 1.6 opt-out is kept).
- `scripts/test_install_dio.sh`: a stale backup is replaced when the live file is stock; an
  upgrade (an earlier release's file) adds the newer IDs and keeps the stock backup.

- `tests/hw301_dongle_test.c` (in `scripts/test_hw301.sh`): the phone Identify gets the power
  messages with or without the route guidance component; the car's StartPowerUpdates waits for
  the phone link and is sent as a battery-only request (params 5 and 6), straight through once
  the link is up; the phone's PowerUpdate reaches the car with the current draw removed, also
  when split over two link packets; one without battery values, a malformed one and any after
  the car's stop stay on the dongle; a new car Identify forgets the request; a first rejection
  drops the battery and keeps route guidance, a second drops route guidance.
- `tests/GatedPhoneCommTest.java` (in `scripts/test_java_transports.sh`): EVT_TEL_COMM frames
  through the real `GatedPhoneService` with CarPlay holding the phone tab. Each iAP2
  RegistrationStatus reaches the cockpit as stock maps DSI, airplane mode is not registered, and
  a status not reported (registration -1, with or without a signal) is registered home. The
  network type is 0 (unknown) and the packet data type 0xFF (unknown), never 0 (no data service).
  Stock's lock state reaches the cockpit until CarPlay takes the phone tab; then the lock
  state is marked supported and NoLock, a later stock value is held, and it is replayed when
  CarPlay ends.
- `tests/CarPlayDisclaimerSkipTest.java` (in `scripts/test_java_transports.sh`): the real stock
  PhoneSMM tables under `CarPlayPhoneSMM`. The popup state is found by label (300553 on P5152)
  and keeps its enter action. Entering it from history presses *Switch to Apple CarPlay* once,
  and the stock drawers still run. A repeat within a second, choice 301049 = 0, or any other
  state presses nothing. Guard 300002 followed by the state entry is one flip.
- `tests/alt111_info_viewarea_test.c` (in `run_tests.sh`): the shipping `/info` builder on a stub
  CF graph declares `adjacentViewAreas` with `initialViewArea`, the same list `updateViewArea`
  sends for every view; a layout received before the session becomes the next
  `initialViewArea`; one ViewArea, or no `CFNumberCreate`, keeps the old `/info`.
- `tests/hw301_dongle_test.c` (in `scripts/test_hw301.sh`): the first phone of a car session
  gets the car's own view; after a car `updateViewArea` a reconnecting phone gets its index and
  adjacency while the car snapshot stays untouched; an adjacency listing the view itself or a
  view the display lacks is dropped; an index the display lacks keeps the car's view; a command
  without adjacency removes the car's; a car reset brings back the car's view.
- `tests/AltZoneHelloTest.java` (in `scripts/test_java_transports.sh`): at bus HELLO the real
  `ClusterLayerController` sends wide, classic or Sport over the real `CarplayBus` (the stock
  stage without a FctID 54), nothing for a small map with no stock layout, and leaves the
  per-video-session resend in place.
- `tests/alt111_log_test.c` (in `run_tests.sh`): `altscreen111.log` is written in place before the
  writer thread starts; with the writer running, a log target whose `open()` blocks (a FIFO with no
  reader) does not block 300 callers, the overflow is counted and the survivors arrive in order;
  rotation works when `rename()` is refused, as on `/dev/shmem`.
- `tests/ClusterMapPreferenceTest.java` (in `scripts/test_java_transports.sh`): both choices
  survive a reload; a missing, invalid or unreadable file means the phone map and writes nothing;
  an interrupted save leaves the previous choice; a failed save does not block the switch, and
  the next differing choice retries; presses during a slow save are coalesced and the latest one
  wins; an unchanged choice does not write flash.
- `tests/ScreenLongPressTest.java` now runs the real `ScreenModule` start/stop: the Audi choice
  stays through an immediate reconnect and a simulated HMI restart, hides the phone stream from
  session start, and a long press brings back a paused stream; video fallback, an unsupported
  cluster and presses without a session do not change the saved choice.
- `scripts/test_gem_menu.sh`: the status page shows the saved cluster map (*Audi*, and *phone*
  when there is no file).
