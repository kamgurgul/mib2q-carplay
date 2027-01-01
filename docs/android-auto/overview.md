---
title: Android Auto - cluster guidance and cluster map
tags: [android-auto, architecture, overview]
status: verified-on-car (Audi A5 F5, MU1329 / MHI2Q_ER_AUG22_P5152)
sources:
  - code: java_patch/com/luka/carplay/aa/, java_patch/de/audi/app/terminalmode/smartphone/androidauto2/
  - code: aa_hook/, altscreen_render/, deploy/smartphone_integrator/aa_startup.sh
  - trace: carplay_logs 019-021 (first car runs; blink, parked-start and zoom findings)
  - upstream: https://github.com/wasimlhr/mib2q-android-auto-cluster (MU0918, validated on a B9 SQ5)
---

# Android Auto - cluster guidance and cluster map

Android Auto support reuses the CarPlay stack: the same route-guidance chain, BAP writer,
maneuver renderer, cluster contexts and video renderer. It is adapted from
[wasimlhr/mib2q-android-auto-cluster](https://github.com/wasimlhr/mib2q-android-auto-cluster),
an Android-Auto-only fork of LuKa's project validated on MU0918. That fork replaces the
CarPlay features. Here, both phone types work on one install, and the session owner decides
which features run.

The existing map/guidance features were tested on an Audi A5 (F5) with MU1329
(`MHI2Q_ER_AUG22_P5152`). The new trip-details bridge is host-tested and awaits car validation;
Android Auto does not offer cluster-map zoom. The unit's
`libautoreceiver.so` is byte-identical to the MU0918 one; its `gal` has its own profile
([firmware-porting](firmware-porting.md)).

## 📋 What you get

| Feature | Needs | MU1329 |
|---|---|---|
| Turn arrow, distance bar and route text in the Virtual Cockpit and HUD | jar only | works |
| Maneuver arrow over the Audi map / over the phone map | jar + `maneuver_render` | works |
| Android Auto cover art on the VC media screen | jar only | works |
| Lane arrows in the Virtual Cockpit and HUD | jar + the hook (`/tmp/aa_lanes`) | works |
| Final destination, remaining trip distance and ETA in the stock VC route display | updated jar + hook; app must send rich navigation metadata | host-tested; car validation pending |
| Google Maps / Waze **map video** in the cockpit (ctx 81/82) | + `aa_startup.sh`, `libaa_cluster_hook.so`, `altscreen_render` | works (receiver profile built in) |
| Large / Classic / Sport layouts sent to the phone | + the hook | works |
| Steering-wheel roller zoom of the phone map | - | not possible: no zoom command for the cluster display; the roller zooms only the hidden Audi map (scale bar) |

Without the hook, or with it switched off, Android Auto is stock on the centre screen and the
first three rows still work. Those Java features come from the stock Android Auto DSI, not the
cluster display.

## Steering-wheel voice key

From 1.8, enable **GEM → CarPlay-RGI → Android_Auto_controls → Assistant on short
voice-key press ON / OFF** to start the phone's assistant with a tap during wired
or wireless Android Auto. The default is OFF, which keeps Audi voice control.
Holding the key still starts the phone assistant. You can change this setting
without reconnecting. The CarPlay Siri switch is independent.

For [#113](https://github.com/kamgurgul/mib2q-carplay/issues/113), the Java bridge
checks `/mnt/app/root/aa_voice_short.on` every 500 ms during an Android Auto
session, even without a route. With the switch on, `TerminalModeSDSHandler`
routes the tap to the phone. When speech is free, the patched short-release
command invokes Audi's long-press and release handlers so Audi assigns the
microphone to the phone. An active voice session keeps its usual cancellation
behavior. Host tests cover dispatch. Microphone and phone response need in-car testing.

## Console keys

From 1.8, *CarPlay settings → Console keys* applies to both phone types. With Android Auto
connected, a short press of NAV/MAP, MEDIA, TEL or RADIO brings it back to the MMI from an
Audi screen. You can change each assignment. Choose *Off* for the original Audi action or
turn off *Enable shortcuts* for all keys. With *Hold Key for Car Function* enabled, a
600 ms hold still opens the Audi function. MENU defaults to *Off* and only remaps while
Android Auto is on screen.

| Assignment | Android Auto request |
|---|---|
| Maps (NAV/MAP default) | Navigation app |
| Phone (TEL default) | Phone |
| Media App or Now Playing (MEDIA default) | Media app |
| Now Playing / AA RADIO (RADIO default) | Radio. Select Media App for the player instead. |
| Home | Android Auto home |

For [#114](https://github.com/kamgurgul/mib2q-carplay/issues/114), the Java bridge uses
the stock terminal-mode switch (model 4095) and waits up to 1.5 s for screen ownership
before posting a button press and release via `DSIAndroidAuto2`. This works independently
of the cluster map. With verbose logging, check `carplay_java.log` for `[AaConsole]`.
If Android Auto comes forward but stays on the previous app, a `posted button` line
confirms the Java request only. Acceptance by the receiver and phone needs in-car testing.

## 🗂️ Process topology

```text
smartphone_integrator            (boot-resident; spawns gal on Android phone connect)
  +- aa_startup.sh                children.gal; exec's into gal (same PID)
      = gal                       stock receiver + LD_PRELOAD libaa_cluster_hook.so
      |   +- tee 127.0.0.1:19821  Annex-B H.264 of the cluster display
      +- carplay_monitor.sh       owner /tmp/aa_supervisor.owner (same script as CarPlay)
          +- maneuver_render      TCP 127.0.0.1:19800 (Java -> renderer)
          +- altscreen_render     reads :19820 (CarPlay) or :19821 (Android Auto) -> window 99

Java patch (lsd.jxe, alive from boot)
  +- AndroidAuto2ListenerDistributor -> AaBridge (DSI events, device state)
  +- CarPlayApp modules (owner = Android Auto): Screen, AltScreen, Rgd
```

## 🧭 Data flow

```mermaid
flowchart LR
    accTitle: Android Auto data flow
    accDescr: The phone's cluster display goes from the gal hook over a loopback tee to altscreen_render and window 99; next-turn DSI events go through AaBridge into the shared RouteGuidance and BAP chain that drives the Virtual Cockpit, HUD and maneuver renderer.
    phone["Android phone"] -->|"cluster display, H.264"| hook["libaa_cluster_hook.so in gal"]
    hook -->|":19821 Annex-B"| altr["altscreen_render -> window 99"]
    hook -->|"0x8006/0x8007 -> legacy"| dsi["stock Android Auto DSI"]
    hook -->|"/tmp/aa_lanes + /tmp/aa_trip"| bridge
    dsi -->|"next turn / distance"| bridge["AaBridge -> AaRgState"]
    bridge -->|"EVT_RGD_UPDATE (in-process)"| rg["RouteGuidance -> BAPBridge"]
    rg -->|BAP| vc["Virtual Cockpit + HUD"]
    rg -->|":19800"| mr["maneuver_render -> 98"]
    java["ClusterLayerController"] -->|"/tmp/aa_cluster_view"| hook
```

## 🧩 Pieces

**Java** (`carplay_hook.jar`)
- `AndroidAuto2ListenerDistributor`, `nav/AndroidAuto2NavHandler`: stock classes rebuilt with
  one hook each. The P5152 originals were decompiled and match the reviewed MU0918 versions
  member for member and body for body. The build's member check confirms no stock member was lost.
- `aa/AaBridge`: device state -> `CarPlayApp.onActivateAndroidAuto` / `onDeactivateAndroidAuto`.
  It subscribes the next-turn attributes and hands `AaRgState` frames to `RouteGuidance`
  through `CarplayBus.injectLocal`, so BAPBridge stays the single BAP writer.
- `aa/AaRgState`, `aa/AaManeuverMap`, `aa/AaLaneFeed`: Android Auto turn events -> the same
  text frame the CarPlay C hook produces (one maneuver slot, generation per route, lanes).
- `aa/AaTripFeed`: reads the hook's final-destination name, distance and remaining duration.
  `AaBridge` polls it alongside lanes; `AaRgState` publishes the existing `destination`,
  `dist_dest_m`, `time_remaining_seconds` and `eta_seconds` keys. `BAPBridge` uses its existing
  destination/arrival/distance outputs, including the steering-wheel OK time-left presentation.
- `aa/VcMapViewGate` + `ClusterService.updateGALState`: while ctx 81/82 shows the phone's
  map, the stock "navigation on mobile device" state (BAP InfoStates 6) is held back. That
  state would take the VC out of its map view.
- `aa/AaClusterView`: the cockpit view (full / classic / sport) for the hook's layouts, with
  the stock layout's Sport small-stage shift and map origin row (`/tmp/aa_cluster_view`, e.g.
  `sport     -460     18` on a Q7). The hook's built-in safe areas are B9 numbers (-476 / 26)
  and follow these two, so every car gets the same window on the cockpit panel (issue #53).
- `aa/AaCoverArt` + `aa/PngCover`: `gal` saves the album art to `/tmp/gal_albumArt_<n>.png` and
  reports it (DSI coverArtUrl), which stock ignores. The file is normalised to a 256x256 RGB
  PNG (the fork's car-tested J9 decoder/encoder), written to `/var/app/icab/tmp/37/` beside the
  CarPlay cover, and handed to `CoverArt`, whose CarPlay merge then runs for Android Auto too.
- `TerminalModeBapCombi` sends BAP media source 39 on `ACTIVATING` or, if that step was
  skipped, on `ACTIVE`. A late BAP service receives the source and, while Android Auto has
  audio focus, the cached track with its current artwork. For [#115](https://github.com/kamgurgul/mib2q-carplay/issues/115),
  check verbose `carplay_java.log` for `[AaCover] restored BAP source 39` when recovery runs.
  The separate `[AaCover]` file conversion and `[CoverArt] New cover art` lines show whether
  the phone supplied a usable image.
- `CarPlayApp`: one session owner. `isActive()` still means "CarPlay session", so the CarPlay-only
  callers (PDC guard, CarPlay cover art) are unchanged. `SteeringWheelInputModule` runs for
  CarPlay only. `RgdModule` takes over route guidance per phone route for Android Auto
  instead of for the whole session, so Audi navigation keeps working with an Android phone connected.

**Native**
- `aa_hook/` (`libaa_cluster_hook.so`, preloaded into `gal` only): registers a second H.264
  sink (1920x1080, margins 480x540 -> a centred 1440x540 viewport; over wireless Android Auto
  1280x720, margins 0x240 -> a centred 1280x480 viewport, see *Wireless: 720p cluster stream*)
  and an input endpoint for display 1. It requests protocol 4.3 and tells the 2016 receiver 1.7, drops the receiver's
  "unexpected message" reply, translates the new navigation messages to the legacy pair, and
  sends the selected theme and the view's safe area (0x8009 on every view change). Frames go to a
  loopback tee that keeps the AUs since the last keyframe, so a renderer that connects late
  starts on a keyframe. The tee's writer thread blocks SIGPIPE, so a renderer that closes its
  end costs only that connection, never `gal` (issue #48). Before `gal`'s own main-screen
  decoder is set up, configured, started or stopped, and before the session shuts down, the
  hook tells the renderer through `/tmp/altscreen_render.hw_yield` and waits until it has
  released the video core (`aa_yield.c`, the CarPlay hook's protocol), so the two decoders never
  change state together (issue #14).
- `aa_trip.c`: reads `0x8006.destinations` and `0x8007.destination_distances` **before**
  translation discards them. Both use the last entry (final destination, not the next stop).
  Missing fields clear their values; changing destination clears old estimates. Native
  unavailable/inactive/rerouting status clears the snapshot without changing stock delivery.
  This needs the rich messages; a legacy-only app/receiver retains its normal turn guidance
  with no invented trip values.
- `altscreen_render`: one renderer for both phone types. It tries the CarPlay tee, then the
  Android Auto tee. The hardware blitter and FFmpeg/GLES fallback both crop the centred
  Android Auto viewport and scale it to window 99. Wired AA on Virtual Cockpit is 1:1.
  The [experimental MOST map](#analogue-dials-with-a-colour-most-map) uses a smaller window.
  For Android Auto, liveness lasts for the whole tee connection after the first
  picture: the phone sends about one picture every 6 s while its map is still, and a timeout
  made the cockpit blink between the phone map and the Audi map (car log 020). A failed
  Android Auto hardware decode switches off only its own marker. The hardware decoder opens at
  once, also right after boot; until 1.4 Android Auto decoded in software for the first 2
  minutes and then reconnected, which cost the whole session (issue #48). GEM *HW decoder 2-min
  delayed start* brings that wait back for units that need it.
- `aa_startup.sh`: `children.gal` wrapper. It always ends in the stock `gal`, starts the shared
  monitor with the renderers' tested library path, and preloads the installed hook for
  the cluster, wireless transport or a main-screen DPI override.

## 🔧 Switches

### Trip details

Install the updated `libaa_cluster_hook.so` and `carplay_hook.jar` together. Trip details
appear in the existing Audi route-information fields when the app sends them; no video
renderer change or new menu switch is needed. The existing OK-button time-left view also
uses this data. A route with stops reports the **final destination** and its total remaining
distance/time.

`/tmp/aa_trip` is a fixed 320-byte, big-endian `AAT1` record with a checksum (layout in
`AaTripFeed.java`). Destination and estimates have independent timestamps and expire after
30 seconds without a fresh sample (estimates for an unchanged destination also refresh its
name, for apps that send it only on step changes). Partial reads retain the previous sample only until that
deadline. Route/session cancellation rejects records older than the cancellation, including
files left by an earlier `gal` process. Metadata never starts guidance by itself.

ETA is computed from the numeric remaining duration and the HU navigation UTC clock,
accounting for the sample's age. The hook's system-clock timestamp is only used for age;
QNX can still have a 1970 clock while the navigation clock is correct. The localized ETA
string from Android Auto is not parsed. Re-reading the same sample does not move arrival
time forward. An app omitting the numeric duration has no ETA.

Validation: `tests/aa_trip_test.c` covers the real destination capture, multi-stop messages,
missing/malformed fields and UTF-8 boundaries under ASan/UBSan. `tests/AaTripDetailsTest.java`
reads a record produced by the C parser and exercises the real Java route parser/BAP outputs,
clock conversion, repeated samples, expiry and cancellation/reconnect. It runs from
`scripts/test_java_transports.sh`. Live app/vehicle validation is still pending.

### Main-screen DPI

In GEM, open **CarPlay-RGI → Android Auto map → Android Auto MMI DPI**. Each press
selects the next setting in order from stock to 100, 120, 140, 160, 180, 200 and back
to stock. Reconnect Android Auto to apply it. Lower values make text and controls
smaller and can fit more of the map on screen. The video resolution and cockpit
density stay unchanged. This works with the cluster map turned off too.

### Cockpit DPI

**CarPlay-RGI → Android Auto map → Android Auto cockpit DPI** raises the cockpit map
density one step per press, from stock (125, 1:1 on the cockpit panel) to 140, 160, 180,
200 and back to stock. Higher values make text, turn cards and controls larger, so less
of the map fits. Reconnect Android Auto to apply it. The main screen keeps its own
density. The setting needs the Android Auto cluster map ON. It writes `aa_cluster.dpi`,
and the hook scales the value for the active cockpit view, as before.

### Marker files

They apply on the next phone connection, except the first row, which needs a reboot.
Pause idle Wi-Fi client, pause while hidden and key frame on demand are read live.
*Connection manager → Options → CarPlay settings → Android Auto maps* and GEM share
the files for the cluster map and map theme. The MMI offers two extra theme choices from 1.9.

| File | Effect |
|---|---|
| `/mnt/app/carplay_aa.disabled` (or `/tmp/...`) | Java bridge off: Android Auto completely stock (read when the HMI starts) |
| `/mnt/app/root/aa_wireless.park_mlan0_off` | Disable [Pause idle Wi-Fi client](../wireless/README.md#pause-idle-wi-fi-client) during wireless Android Auto and wireless CarPlay (GEM, default ON). |
| `/mnt/app/root/aa_cluster.off` | no cluster display (M.I.B./GEM: *Android Auto cluster map OFF*) |
| `/mnt/app/root/aa_cluster.abi_trial` | run the hook on a receiver without a profile (testing only; `gal` may crash) |
| `/mnt/app/root/aa_cluster.navxlate_off` / `.relayout_off` | leave new nav messages alone / no layout updates |
| `/mnt/app/root/aa_cluster.daynight` | Cluster map theme. Absent = Night, empty = Follow MMI, `day` = Day, `auto` = Automatic (experimental). GEM switches between Night and Follow MMI. |
| `/mnt/app/root/aa_cluster.turncard_off` | no menu (1.6, issue #56): the navigation app keeps its own turn card on the cluster map during route guidance too, next to the car's arrow. Without it, while route guidance is on (no `carplay_rgd.disabled`), the UiConfig lists the turn card as drawn by the car (field 5 = `[5]`, `UI_ELEMENT_NAVIGATION_TURN_DATA_AVAILABLE`) and the app leaves its card out. Read at phone connect and kept for the session; `uiconfig.set ... turncard=car|phone` in `aa_cluster_hook.log`. The 1.5 opt-in marker `aa_cluster.turncard` is no longer read |
| `/mnt/app/root/aa_cluster.keyframe_refocus_off` | key frame on demand OFF (GEM *Android Auto cluster key frame on demand*, default ON from 1.6, issue #79). By default, when the renderer needs a key frame the tee no longer holds (or one after a picture the tee had to drop), the cluster sink reports NATIVE and 200 ms later PROJECTED video focus, so the phone restarts the stream with a key frame; at most every 10 s, and again only while the renderer still has none. #79 log 001: map back ~4 s after a switch to the MMI instead of ~1 min, session kept. The 1.5 opt-in file `aa_cluster.keyframe_refocus` is no longer read; the 1.6 installer removes it |
| `/mnt/app/root/cluster_audi_arrow.off` | no turn arrow over the Audi map, CarPlay and Android Auto (GEM *Turn arrow on the Audi map*, default ON, from 1.10). Keeps the cockpit encoder off during guidance, for a smooth TV picture ([#138](https://github.com/kamgurgul/mib2q-carplay/issues/138), [details](../cluster/display-contexts.md)) |
| `/mnt/app/root/cluster_video.pause_hidden` | opt-in, experimental (1.5), shared with CarPlay: NATIVE video focus while the cockpit shows no phone map (Java writes `/tmp/aa_cluster_hidden`), PROJECTED when it is back (GEM *Pause cluster map while hidden*, MMI *Pause Hidden Cluster Map*) |
| `/mnt/app/root/aa_cluster.wireless_1080p` | no menu: keep the 1920x1080 cluster stream over wireless Android Auto (default there is 1280x720, see *Wireless: 720p cluster stream*). Read when `gal` starts for a phone |
| `/mnt/app/root/aa_cluster.720p` | no menu: the 1280x720 cluster stream over USB too (to compare the two on one transport). Read when `gal` starts for a phone |
| `/mnt/app/root/aa_main.dpi` | MMI main display density, one integer from 80 to 400. A missing or invalid file keeps the stock density. |
| `/mnt/app/root/aa_cluster.dpi` | cockpit density, one number 80..400 (default 125 = 1:1 on the 125 PPI panel; GEM *Android Auto cockpit DPI*) |
| `/mnt/app/root/mibr-carplay111-fps` | `60` = the cluster display is registered at 60 fps, anything else or no file = 30 (1.5; the CarPlay hook's file, MMI *Cluster Map Frame Rate*). The cockpit captures 30 fps either way; 60 doubles the 1080p decoder's work and is untested on the car |
| `/mnt/app/root/aa_cluster.insets` | 12 numbers: top bottom left right for full, classic, sport, in viewport pixels. Sent as written: unlike the built-in values (`97 176 350 370  97 176 510 510  78 176 484 394` on a B9) they are not moved with the car's layout. `aa_cluster_hook.log` shows what was sent (`uiconfig.set`, `relayout.sent`) |
| `/mnt/app/root/aa_cluster.uiconfig_legacy` | fallback (1.5): send the safe area the 1.4 way. Since 1.5 the UiConfig carries margins 270/270/240/240 around the viewport (field 1) and the safe area relative to the viewport as content and stable insets (fields 2, 3); 1.4 sent only field 2, measured from the full 1920x1080 frame, which Google Maps followed but Yandex did not (map off-centre in every view, issue #53). Read at phone connect; `uiconfig.set ... encoding=viewport|legacy` in `aa_cluster_hook.log` |
| `/mnt/app/root/altscreen_render.aa.hwdecode.off` | Android Auto software decode (GEM *HW decoder ON / OFF* switches it with CarPlay's; a hardware failure writes only `/tmp/altscreen_render.aa.hwdecode.off`, issue #44) |
| `/mnt/app/root/altscreen_render.hwdecode.delayed` | software decode for the first 2 minutes after an MMI start, then hardware, CarPlay and Android Auto (GEM *HW decoder 2-min delayed start*; default off) |
| `/mnt/app/carplay_rgd.disabled` | route guidance off for both phone types |

## 📜 Logs

`/tmp/carplay_java.log` (tag `AA`), `/tmp/aa_cluster_hook.log`, `/tmp/aa_wrapper.log`,
`/tmp/altscreen_render.log`. The logging mod collects them, and once per card it also copies
`gal` and `libautoreceiver.so` to `carplay_logs/aa/` for [firmware-porting](firmware-porting.md).

If the cockpit keeps the Audi map, check `cluster.at_main_start` and the frame count in
`/tmp/altscreen_render.status`. For `channel.open role=cluster_video`, `cluster.start` and
`cluster.frame`, enable verbose logging before connecting the phone. The hook checks
`/tmp/carplay_verbose` and `/mnt/app/carplay_verbose` when `gal` starts. For SI startup
diagnostics, enable the persistent marker before restarting the MMI.
A zero at main-screen start is a snapshot. If the cluster video channel stays closed
throughout the session, the renderer has no phone video to draw. On phones offering an
instrument-cluster display preference in Android Auto, select full map, reconnect, and start
a route. Compare wired and wireless on the same phone if the channel stays closed.

## Analogue dials with a colour MOST map

Experimental for [#122](https://github.com/kamgurgul/mib2q-carplay/issues/122). The cluster
must already show a moving Audi navigation map. Install the matching HMI JAR and
`altscreen_render` together. On the A4 B9 P5092, the wired Android Auto trial showed a
moving map with *Route guidance OFF* and restored the Audi map after disconnect. With
guidance on, the cluster showed arrows and ETA even though video was live. CarPlay support
starts in 1.9 and still needs an in-car test.

On a MOST map cluster (`Util.isClusterMapMOST`, normally `sysConst(541)=1`), Java writes
`/tmp/aa_cluster_most` for the boot. Both sources use this marker. The renderer scales the
centred AA viewport or the whole CarPlay AltScreen frame into window 99 at 800×298.
Java waits for `most=1` in the renderer heartbeat, then requests context 81 at 10 fps.
Guidance stays on BAP. The Virtual Cockpit maneuver overlay and its backgrounds are absent.
Losing video or selecting the Audi map returns control to stock.

To test while parked, enable verbose logging before connecting the phone. Check the Audi map
first. Enable *Cluster video (AltScreen)* for CarPlay or *Android Auto cluster map* for Android Auto.
Connect over USB, select Map and try the same route with *Route guidance OFF* and then *ON*. Disconnect
and check that the Audi map returns. If the screen stays blank, use *Save logs to SD* before
rebooting. Look for `CarPlay MOST map` or `Android Auto MOST map` in `carplay_java.log`, `window 99 800x298` in
`altscreen_render.log` and `cluster -> ctx 81` in the Java log. If shell access is available,
capture `dmdt gs`, `dmdt gd` and `dmdt gc` with the Audi map visible and again while blank.
Compare displayable 33's size with 99 and check which context the cluster actually uses.
To disable the trial, switch the corresponding video setting off and reconnect.

## Wireless: 720p cluster stream

Save 036 confirmed that the phone opened both cluster channels over Wi-Fi at
1280x720. The renderer reported 3,720 hardware-decoded frames with zero damaged frames and
no key-frame requests. The picture resumed after a main-screen video change.

Earlier saves 030–033 showed the Pixel 6 opening both channels over USB but leaving the
1920x1080 cluster display closed over the unit’s 2.4 GHz hotspot. The main screen used
1280x720 on Wi-Fi. The phone’s exact selection criteria remain unknown.

For wireless sessions (`AA_WIRELESS_MODE=1`) the hook registers the cluster sink as 1280x720
with margins 0 x 240: a centred 1280x480 viewport, the terminal's 8:3 shape. It sends the density
and every inset multiplied by 8/9 (`uiconfig.dpi 125 -> 111 for the 1280x480 viewport`; presets,
`aa_cluster.insets` and the view record stay in 1440x540 panel pixels) and writes
`/tmp/aa_cluster_stream` (`1280  720 1280 480`) before its tee listens. Save 035 showed
that the hook previously fell back to 1080p on every connection because publication failed. QNX maps
`/tmp` to shared memory without rename support. The hook now overwrites a fixed-width
record at offset zero, as it does for `aa_trip`. `altscreen_render` reads
that record at each Android Auto tee connection, crops the viewport and enlarges it by 9/8 to the
1440x540 window: the hardware blitter scales, and if it refuses, the renderer falls back to
software decode, where OpenGL scales. USB sessions keep 1920x1080 shown 1:1.

`aa_cluster_hook.log` shows the choice (`geometry stream=1280x720 viewport=1280x480
reason=wireless`) and, in verbose mode, `altscreen_render.log` shows the view (`android-auto stream 1280x720 view 1280x480
at 0,120 shown as 1440x540`). If the phone still leaves the channel closed over Wi-Fi, the
resolution was not the reason: `aa_cluster.wireless_1080p` restores the old stream, and the
phone's own log (`adb logcat` during a wireless session) is the next thing to read.

## ⚠️ Known limits

- No zoom of the phone's cluster map: Android Auto has no zoom command for the cluster
  display and ignores rotary input there. (The fork's workaround, rescaling the safe area,
  only reframed the map and was removed.)
- Choose *CarPlay settings → Android Auto maps → Map theme* and reconnect the phone.
  **Night** (default) and **Day** request a fixed theme. **Follow MMI** uses the design
  that `NightDayModeHandler` publishes in `/tmp/aa_cluster_theme` when the phone connects.
  **Automatic (experimental)** sends [UiConfig field 4](https://github.com/mrmees/open-android-auto/blob/main/docs/channels/video.md)
  with value 0 and lets the phone decide whether to switch during the session.
  Earlier on-car tests saw crashes with Light and Automatic. If Android Auto drops out,
  select Night and reconnect. Each `0x8009` layout update repeats the original theme value
  because changing it mid-session caused disconnects ([#19](https://github.com/kamgurgul/mib2q-carplay/issues/19)).
  The hook logs pending changes as `theme.deferred` in `aa_cluster_hook.log`.
- One turn card during a route: with route guidance on, the hook tells the phone that the car
  draws the turn card (UiConfig field 5, value 5; known from APK analysis in
  [open-android-auto](https://github.com/mrmees/open-android-auto), not from a Google
  specification, and honoured only because the hook requests protocol 4.3), so the navigation
  app leaves its own card off the map and only the car's arrow tile remains. On the car
  (issue #56, A4 B9, Google Maps and Yandex, large, Classic and Sport) the card went away with
  the flag and came back without it, and the ETA line stayed clear with the 1.5 insets. 1.5 had
  it as an opt-in switch; from 1.6 it is always on, and without route guidance the phone keeps
  its card. The flag is decided **at connect only**, like the theme: it does not follow the
  cockpit hiding the arrow tile during a route, and an app that sends no turn events then
  shows no turn card at all. Following the tile live needs a `0x8009` that changes this field
  in a running session, which is what dropped Android Auto for the theme (issue #19) and has
  not been tried for this field (`turncard.deferred` in `aa_cluster_hook.log` when route
  guidance or `aa_cluster.turncard_off` changes while connected).
- Size and density apply on the next phone connection; layouts switch live.
- A route started while parked shows Google's "depart" step at 0 m until the car moves; it
  is shown as soon as Android Auto reports navigation focus (car log 021).
- Android Auto sends a key frame only every minute or two. The tee keeps the last one with
  everything after it (8 MB / 512 AUs, about 17 s), so a renderer that reconnects soon after it starts at once; later,
  it waits for the phone's next one. The tee now records that case and a renderer's back-channel
  request (`tee.client keyframe_request`), and from 1.6 the phone is asked for one by default
  (`focus.refocus`; 1.5 did that only with its opt-in file, off now with
  `aa_cluster.keyframe_refocus_off`). From 1.6 a picture the tee cannot keep in a running
  stream (over 2 MB, out of memory) raises the same request once the renderer has caught up to
  it (`tee.drop ... mid-stream: waiting for the phone's next key frame`); until then everything
  after such a picture was dropped silently and the map stood still until the phone's own key frame.
  The common case is a **switch between Android Auto and the MMI's own screens** (issue
  [#79](https://github.com/kamgurgul/mib2q-carplay/issues/79)): gal stops or starts its
  main-screen decoder, the cluster decoder yields to it (issue #14), and after the 3 s hold the
  cockpit map needs a new key frame: about a minute's wait in #79 without key frame on demand. From 1.6
  `aa_cluster_hook.log` shows each wait: one `focus.keyframe_wanted` line when it starts (1.5
  logged only the first 8 checks of the gal process), and `tee.client keyframe after N ms`
  with `(cached)`, `(stream start)` or `(the tee had none: waited for the phone's next one)`
  when it ends. With *key frame on demand* on, #79's car log 001 shows the phone restarting the
  cluster stream with a key frame about 0.7 s after the bounce, ~4 s after the switch in all.
- Not ported from upstream: touchpad input on the cluster display, the turn card and the 720p
  band mode. The cockpit options (cluster map, map theme) are in the MMI CarPlay settings.
