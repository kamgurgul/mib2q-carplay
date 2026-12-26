# mib2q-carplay

CarPlay and Android Auto on the Audi Virtual Cockpit for **MHI2Q** head units:
turn-by-turn guidance on the cluster and HUD, cover art, and the phone's own map video
on the cluster (CarPlay AltScreen and the Android Auto cluster display).

![CarPlay in an Audi A5: the map on the Virtual Cockpit, CarPlay on the MMI screen](assets/carplay-virtual-cockpit.jpg)

> [!WARNING]
> This modifies firmware processes and system configuration on your head unit.
> Use it only on a unit you own, back up every file you change, and accept that
> you do it at your own risk.

[Upcoming 1.8 changelog](docs/release/CHANGELOG-1.8.md) · [Release notes for 1.7](docs/release/RELEASE_NOTES-1.7.md) · [1.7 changelog](docs/release/CHANGELOG-1.7.md) · [1.6 changelog](docs/release/CHANGELOG-1.6.md)

## Contents

- [Features](#features)
- [Supported units](#supported-units)
- [Tested wireless adapters](#tested-wireless-adapters)
- [Requirements](#requirements)
- [Build](#build)
- [Install](#install)
- [Recovery: head unit stuck on the boot logo](#recovery-head-unit-stuck-on-the-boot-logo)
- [Logs and diagnostics](#logs-and-diagnostics)
- [Tests](#tests)
- [Formatting](#formatting)
- [Repository layout](#repository-layout)
- [Credits](#credits)
- [License](#license)

## Features

The base install needs no settings. Plug in the phone and the cluster features follow
CarPlay or Android Auto automatically.

- **Wireless Android Auto without a dongle (from 1.6).** On supported firmware the phone
  connects over the car’s Bluetooth and Wi-Fi. On P5152 the Virtual Cockpit received a
  1280×720 wireless stream. USB keeps its 1920×1080 stream. To forget a wireless phone,
  disconnect projection and delete the phone in Audi Smartphone Interface or Connection Manager.
- **Wireless CarPlay without a dongle (from 1.6).** Ported from luka-dev's
  MHI2Q-2026-12-06 release with selected updates from
  [MHI2Q-2026-12-13](https://github.com/luka-dev/mib2q-carplay-rgi/releases/tag/MHI2Q-2026-12-13).
  Pair the iPhone once over Bluetooth and CarPlay connects over the
  MMI's own Wi-Fi hotspot from then on. The installer patches the unit's own Bluetooth stack,
  `smartphone_integrator` and Wi-Fi driver, and skips wireless cleanly on firmware it does not
  recognise. USB and wireless adapters keep working. During wireless CarPlay the MMI
  only switches automatically to a USB iPhone it identifies as the same phone. Over Wi-Fi the
  cockpit gets the same map video (this project's AltScreen hook and renderer, at most 24 fps)
  plus turn arrows, lanes, HUD and cover art. Pairing is this project's own open-source
  implementation. See
  [`docs/wireless/README.md`](docs/wireless/README.md).
- **Console button shortcuts** for [CarPlay](docs/release/CHANGELOG-1.7.md#console-button-shortcuts)
  (original support from luka-dev PR #109 by @hxsseeb) and [Android Auto](docs/android-auto/overview.md#console-keys)
  (from 1.8, in-car testing pending). Set both in *CarPlay settings → Console keys*.
  NAV/MAP opens navigation, TEL opens Phone and MEDIA opens the player. RADIO defaults to
  Now Playing in CarPlay and requests Radio in Android Auto. MENU keeps its Audi function
  unless you assign a shortcut, which only works while the phone is on screen.
  With *Hold Key for Car Function* enabled, hold a mapped key for 600 ms to use its Audi function.
  On CarPlay, *Media App* opens the current player's app or falls back to Now Playing.
- **Spatial Audio, Dolby Atmos and UpMix (1.7, from luka-dev).** With an external
  amplifier (Bang & Olufsen or Bose), Apple Music Spatial Audio plays as discrete 5.1, stereo
  apps can use UpMix (Natural by default, plus Off, Normal and Intense) and **Sound → Sound effects →
  Sound processing** keeps separate profiles for General, CarPlay 2.0, CarPlay 5.1 and CarPlay 5.1.2. A B&O
  J525 flashed with upstream's custom firmware plays discrete 5.1.2 Dolby Atmos. The
  installer patches the audio driver `deva-ctrl-qc.so` only on external amplifiers; the MMI's
  built-in amplifier stays stock and stereo, with *Spatial Audio* and *UpMix* greyed out.
  Car validation pending. See [`docs/audio/README.md`](docs/audio/README.md).
- **CarPlay apps on favorite buttons (1.7).** In *Assign app to favorite button*, highlight an app
  and hold button 1–8 to assign it. If the list is empty, connect the iPhone and select
  *Refresh app list*. The iPhone may require Enhanced Integration when pairing.
- **Turn-by-turn on the cluster.** A 3D maneuver arrow is drawn over the stock cluster
  map, with lane arrows, distance to the turn, arrival time and remaining distance.
  This needs a navigation app that sends CarPlay route guidance: Apple Maps and Google
  Maps do, but Waze does not.
- **Route text in the Virtual Cockpit.** Shows the next road or exit sign. Press **OK**
  on the steering wheel to toggle arrival time and time left.
- **Head-up display.** The same maneuver icons, lanes and distance.
  Keep *Dual Navi* off in the Green Engineering Menu: with it on, the maneuver arrows
  disappear from the VC and the HUD with Android Auto ([#54]; CarPlay not tested).
- **CarPlay calls on the cluster phone tab.** Caller, call state and timer, accept / hang up,
  hold, mute and dialling (tab or steering wheel), recents, favorites, missed calls, signal
  and carrier, instead of the stock "Your iPhone is in Apple CarPlay mode" note. The HU phone
  app goes straight to CarPlay. See [`docs/hook/phone-and-vehicle.md`](docs/hook/phone-and-vehicle.md).
- **Car data to the iPhone.** Wheel speed, range, outside temperature and the low-fuel warning,
  for apps that use them. Set the engine type with one word (`gasoline`, `diesel`, `electric`,
  `cng`) in `/mnt/app/root/carplay_vehicle_engine` (default gasoline).
- **Phone assistant on a short press (opt-in).** Tap the steering-wheel voice key to start
  Siri in CarPlay or the [Android Auto assistant](docs/android-auto/overview.md#steering-wheel-voice-key)
  (from 1.8, in-car testing pending). Each has a separate GEM switch, off by default.
  Holding the key keeps its usual function.
- **Cover art** on the cluster media screen.
- **Parking popups no longer hide CarPlay** (front PDC view).
- **MMI touchpad → D-pad** so drags navigate CarPlay menus (can be switched off: then
  the touchpad goes to CarPlay the stock way).
- **AltScreen (optional, experimental).** The CarPlay map video on the cluster. The
  phone's turn card, ETA, speed limit and compass each switch ON / OFF in the GEM menu
  (defaults: turn card ON, ETA OFF, speed limit OFF, compass OFF). *All features on wide
  view* shows all four on the wide cockpit view only; it re-sends the cluster request on every
  wide ↔ small switch, which makes Yanosik restart (keep it OFF with Yanosik).
- **Always Dark** in *CarPlay settings → Display and maps* requests night mode
  on the Virtual Cockpit map and the main CarPlay display together. Leave it off to follow
  the MMI day/night setting. Android Auto keeps its own setting.
- **Remembered cluster map.** Long-press the left steering-wheel roller to switch between
  the phone map and the native Audi map. The choice survives phone reconnects and car
  restarts, and is shared by CarPlay and Android Auto. Phone map is the default.
- **CarPlay settings in the MMI** (*Connection Manager → Options → CarPlay settings*) shows
  the installed version at the bottom. Open a category and press **Back** to return to it.
  *Assign app to favorite button* stays on the main page. The menu builds on luka-dev's 2026-10-29
  release and includes 25 complete translations. Other languages use English. Shared controls use the
  same files as GEM. Host tests pass and in-car validation is pending.
  Status and open issues are in
  [`docs/deploy/altscreen-mhi2q.md`](docs/deploy/altscreen-mhi2q.md).

  | Category | Settings |
  | --- | --- |
  | Display and maps | Cluster map, Always Dark, card position, turn card, ETA, speed limit, compass and wide view |
  | Route guidance | Cluster and HUD directions, map cards during guidance, maneuver preview and timing |
  | Wireless connections | Wireless CarPlay, wireless Android Auto and car Wi-Fi internet, when wireless is installed |
  | Console keys | Short presses, hold for car function and assignments for MENU, NAV, MEDIA, TEL and RADIO |
  | Audio | Spatial Audio, UpMix, center, bass, listening position, volume matching and peak protection |
  | Android Auto maps | Cluster map and day/night mode |
  | Cluster map video | Pause while hidden, hardware decoding and frame rate (30 or 60 fps) |

- **Android Auto.** The Google Maps / Waze map video on the cluster (following the Large,
  Classic and Sport cockpit layouts), the same turn arrow, distance, lanes, route text and
  HUD as CarPlay, and Android Auto cover art. While *Route guidance* is ON the phone is told
  that the car draws the turn card, so the app leaves its own off the cluster map and only the
  car's arrow remains (from 1.6; in 1.5 an opt-in switch). Tested on the car; the steering-wheel roller
  does not zoom the Android Auto map (Android Auto has no zoom command for it). The cluster
  map needs a known `libautoreceiver.so` (the MU0918 one, shared by MU1329, MU1201, MU1316 and MU1017);
  untested `gal` builds run with a crash guard ([firmware-porting](docs/android-auto/firmware-porting.md)). See
  [`docs/android-auto/overview.md`](docs/android-auto/overview.md).
  The updated hook and Java patch also bridge final destination, remaining trip distance and
  ETA when the navigation app supplies them (host-tested; car validation pending). Hardware
  decoding of the Android Auto map matters: software decoding cannot keep up and the map
  freezes ([#44](https://github.com/kamgurgul/mib2q-carplay/issues/44)); GEM *HW decoder ON*
  re-enables it.

**Compatibility:** Audi MHI2Q units with a fully digital cluster (Virtual Cockpit).
Developed and tested on an **Audi A5 (F5) with MU1329** (`MHI2Q_ER_AUG22_P5152`) firmware. Other MHI2Q
firmware and cluster layouts are untested; the Java patch is always built against
your own unit's HMI (see [Build](#build)), but cluster geometry may need calibration.

## Supported units

Units the mod has been run on, one row per firmware train with every car reported on it.
Other MHI2Q firmware may work too; the Java patch is built against your own unit's HMI,
but cluster geometry may need calibration.

| Firmware train | Main unit | Vehicles (reports) | Tested |
| --- | --- | --- | --- |
| `MHI2Q_ER_AUG22_P5152` | MU1329 | Audi A5 (F5), the development unit | all features |
| `MHI2Q_ER_AUG22_P5092` | MU1329 | Audi A4 (B9) 2017 [#35][#35-a4], 2018 [#44], 2019 [#26]; Audi A5 (F5/B9, 2017) [#35]; Audi Q5 (FY, 2018) [#54]; model not given [#5] | releases 1.1 to 1.4.1; CarPlay wired and wireless (Baseus, Carlinkit, AAWireless TWO+, Ottocast Mini), Android Auto wired and via AAWireless TWO+ or Ottocast Mini, both with the cluster map (Google Maps, Waze); wide and classic layouts, wheel map zoom, Waze ETA. On 1.3.1 the Android Auto cluster map freezes for about 90 s at a time ([#44]) and Waze ETA needs the switch toggled after a reconnect ([#35]); 1.4 fixes both |
| `MHI2Q_US_AUG22_P5087` | MU1316 | Audi A5 Sportback (B9, US, 2018) [#21], [#39]; Audi Q7 (4M, US) 2018 [#27], [#43], 2019 [#64]; Audi S5 Sportback (B9, US, 2019) [#41]; Audi RS5 Sportback (B9, Canada, 2019) [#34], [#45] | releases 1.1 to 1.3.1; wired CarPlay and Android Auto, both with the cluster map (Apple Maps, Google Maps, Waze; the wide and classic layouts fit the cluster), turn card, VC, Sport layout and HUD arrows, long-press switch to the Audi map, Siri on short press, CarPlay-RGI menu. Waze map zoom does not resize the map, and Waze shows no speed limit on the cluster map with the switch ON (Apple Maps does, [#64]). On 1.3.1 Apple Maps without a route keeps falling back to the Audi map ([#39]); 1.4 fixes it |

[#5]: https://github.com/kamgurgul/mib2q-carplay/issues/5
[#21]: https://github.com/kamgurgul/mib2q-carplay/issues/21
[#26]: https://github.com/kamgurgul/mib2q-carplay/issues/26
[#27]: https://github.com/kamgurgul/mib2q-carplay/issues/27
[#34]: https://github.com/kamgurgul/mib2q-carplay/issues/34
[#35]: https://github.com/kamgurgul/mib2q-carplay/issues/35
[#35-a4]: https://github.com/kamgurgul/mib2q-carplay/issues/35#issuecomment-6491870508
[#39]: https://github.com/kamgurgul/mib2q-carplay/issues/39
[#41]: https://github.com/kamgurgul/mib2q-carplay/issues/41
[#43]: https://github.com/kamgurgul/mib2q-carplay/issues/43
[#44]: https://github.com/kamgurgul/mib2q-carplay/issues/44
[#45]: https://github.com/kamgurgul/mib2q-carplay/issues/45
[#54]: https://github.com/kamgurgul/mib2q-carplay/issues/54
[#64]: https://github.com/kamgurgul/mib2q-carplay/issues/64

## Tested wireless adapters

Adapters that put the phone's map on the Virtual Cockpit. A USB cable still works
without any of these.

| Adapter | Version | Startup | Cluster map |
| --- | --- | --- | --- |
| Baseus Safe Journey Series Wireless CarPlay Adapter | build `26031311.2705.1` | fast | yes, no custom firmware, [report](https://github.com/kamgurgul/mib2q-carplay/issues/5) |
| Carlinkit 5.0 / 2Air | software `2025.12.29.1746`, hardware `U2AC822C0` | slow, then stable | yes, no custom firmware, [report](https://github.com/kamgurgul/mib2q-carplay/issues/5) |
| HW301 (Allwinner, setup Wi-Fi `smartBox`, web UI `192.168.5.1`) | custom app image **v1180** (attached to each release from 1.6); previous v1178, v1176, v1172, v1167 | same as stock HW301 | yes, **from release 1.3**, only with a custom image plus the head-unit install (1.4 for v1172 and newer). The menu's cluster map switches reach it from v1172; route guidance (HUD and cluster maneuvers) works from v1176; a phone that reconnects during a drive starts in the cockpit's current view from v1178; the iPhone's battery reaches the cockpit from v1180. Stock v1.26 / v1.29 stay on the main screen. [How to flash](docs/deploy/hw301-dongle.md) |
| AAWireless TWO+ | manufacturer custom test build; public firmware pending | fast | yes, CarPlay AltScreen and Android Auto, tested on P5092 / MU1329; current public firmware has no cluster map until the fix ships, [report](https://github.com/kamgurgul/mib2q-carplay/issues/26) |
| Ottocast Mini (manufacturer's own shop, not a clone) | build `26043009.3072.2` | not reported | yes, no custom firmware: CarPlay and Android Auto cluster map, Android Auto maneuver arrows on VC and HUD (Waze), tested with 1.4.1 on P5092 / MU1329, [report](https://github.com/kamgurgul/mib2q-carplay/issues/54) |

An HW301 on stock firmware tells the head unit it is an iPhone 7 (`iPhone9,1` / `18D70`)
and never opens the cluster stream, so the cockpit keeps the Audi map. The custom image
**v1180** keeps that main screen and adds the cluster stream like an iPhone with two screens;
it is made for mib2q-carplay **1.4** or newer on the head unit (the previous image v1167 needs
1.3 or newer). Since v1176 it also relays CarPlay route guidance between the car and the iPhone,
so the HUD and the cluster maneuver arrow work through the dongle, and since v1178 a phone that
reconnects during a drive starts in the cockpit's current view. v1180 also passes the iPhone's
battery level and charging state to the cockpit's phone tab (car-tested). Other `smartBox-xxxx` boards are not this image; do not flash
`hw301_v1180.tar` onto them.

## Requirements

**On the build machine:**

| What | Why |
| --- | --- |
| Docker with `linux/amd64` support (Docker Desktop on macOS/Windows) | every artifact cross-compiles in a container; no host QNX SDP or JDK is needed to build |
| The `qnx65-armv7-toolchain` image (step 1) | GCC 8.5 for QNX 6.5 ARMv7, used by the native builds |
| Its `:8.5-rust` variant (step 1) | the wireless CarPlay daemon (Rust); only for wireless builds |
| Network access on the first build | the image fetches GCC/binutils sources; the AltScreen renderer fetches FFmpeg 6.1.5; `eclipse-temurin:8` is pulled for Java |
| Your unit's `lsd.jxe`, converted to a jar (step 2) | the Java patch compiles against the stock HMI classes |
| ~3 GB disk | toolchain image, Java image, `stock/` |

On Windows, run everything from **WSL** in a Linux path (`~/…`), not `/mnt/c`. The build
scripts (`build_all.sh` and the `build_*.sh` it runs) also work from Git Bash with Docker
Desktop since 1.6; the test scripts still expect a Linux host.

**On the car:** an MHI2Q unit with M.I.B. (More Incredible Bash) on an SD card, or a
root shell over SSH/Telnet.

## Build

### 1. Toolchain image (once)

```sh
git clone https://github.com/luka-dev/qnx65-armv7-toolchain
cd qnx65-armv7-toolchain
git config core.symlinks    # must not print "false"
docker build --platform=linux/amd64 --target base-env --build-arg BASE=base-8.5 \
    -t qnx65-armv7-toolchain:latest .
```

The image's QNX SDP contains about 150 symlinks. A checkout where they became plain
text files (`core.symlinks=false`, a Windows clone, a zip or a copied folder) fails
late, in `ar`, while linking libgcc. Clone it fresh if that happens. The first build
takes 30–60 minutes, longer on Apple Silicon under emulation.

For wireless CarPlay, also build the Rust variant (a nightly Rust with a QNX std port):

```sh
docker build --platform=linux/amd64 --target with-rust --build-arg BASE=base-8.5 \
    -t qnx65-armv7-toolchain:8.5-rust .
```

On Windows clone the toolchain with `git -c core.autocrlf=false clone …`: its Rust port
scripts fail with CRLF line endings.

### 2. Stock HMI jar → `stock/`

The Java patch compiles against your firmware's own classes (`de.audi.*`,
`de.esolutions.*`, `org.dsi.*`). These cannot be downloaded, so take them from your car:

1. Copy `lsd.jxe` off the unit into `stock/jxe/`. Either run
   `mods/extract_lsd_MoreIncredibleBash/` from M.I.B. (it only reads), or use SSH:
   ```sh
   scp root@<unit>:/mnt/app/eso/hmi/lsd/lsd.jxe stock/jxe/
   ```
2. Convert it with [jxe2jar](https://github.com/luka-dev/jxe2jar). The tool lives
   outside this repo and is not needed again afterwards:
   ```sh
   python3 src/jxe2jar.py /path/to/stock/jxe/lsd.jxe /path/to/stock/base.jar
   ```
3. Put the two public OSGi jars in `stock/libs/` (`org.osgi.framework-1.10.0.jar`,
   `org.osgi.util.tracker-1.5.4.jar`, both on Maven Central).

`stock/` is gitignored because it holds proprietary firmware code. The full layout,
including the optional test JDK, is in [`stock/README.md`](stock/README.md).

### 3. Build everything and stage the SD card

From the repository root:

```sh
./scripts/build_all.sh                  # base + AltScreen + Android Auto map + wireless CarPlay
ALTSCREEN=0 ./scripts/build_all.sh      # no cluster video renderer / CarPlay video hook
ANDROID_AUTO=0 ./scripts/build_all.sh   # no gal launcher / Android Auto cluster hook
WIRELESS=0 ./scripts/build_all.sh       # no wireless CarPlay stage (no Rust image needed)
```

This runs every build below in order, then replaces
`mods/install_MoreIncredibleBash/mod/carplay/` with exactly one complete release. Copy
`mods/install_MoreIncredibleBash/` to the SD card and go to [Install](#install).

To package a versioned release (the layout of the GitHub release zips) instead:

```sh
./scripts/build_release.sh              # full build, then release/mib2q-carplay-<version>/ and .zip
NO_BUILD=1 ./scripts/build_release.sh   # package the build that is already staged
AA_ROUTE_LAB=8 ./scripts/build_release.sh  # separate 1.8 Android Auto timing trial (6 or 8 channels)
AA_UPMIX_OUTPUT=8 ./scripts/build_release.sh  # experimental wired AA output on upgraded P5152/J525
```

It needs `docs/release/RELEASE_NOTES-<version>.md`. The zip's `SD-CARD/` folder is what goes on
the card (see [Install](#install)).

The [1.8 diagnostic packages](docs/release/RELEASE_NOTES-1.8.md) measure
UpMix timing on a copy of the Android Auto stream. Playback stays stereo.
The separate **-aa-output8** package changes the GAL driver configuration
and sends synthesized 5.1.2 to the media device on matching wired sessions.
Bench and speaker validation are pending. Keep the matching standard 1.8
ZIP for recovery. The standard build keeps Android Auto stereo.

The individual builds write to `build/`:

```sh
./scripts/build_hook.sh                 # → build/libcarplay_hook.so, build/libcarplay_apac.so
./scripts/build_renderers.sh            # → build/maneuver_render
./scripts/build_java.sh                 # → build/carplay_hook.jar and build/VERSION
# optional: AltScreen (CarPlay map video on the cluster)
bash scripts/build_altscreen_render.sh  # → build/altscreen_render
./scripts/build_altscreen_hook.sh       # → build/libaltscreen111_mhi2q.so
# optional: Android Auto map video on the cluster (also needs altscreen_render)
./scripts/build_aa_hook.sh              # → build/libaa_cluster_hook.so
# optional: wireless CarPlay without a dongle (docs/wireless/README.md)
./scripts/build_wireless.sh             # → build/wireless/ (daemon, SI adapter, graft, helpers)
```

| Artifact | Runs as | Needed for |
| --- | --- | --- |
| `libcarplay_hook.so` | `LD_PRELOAD` in `dio_manager` | everything (route guidance, cover art) |
| `libcarplay_apac.so` + `scene_masknet_c.bin` | loaded by the hook on demand | Spatial Audio / UpMix only (external amplifier) |
| `maneuver_render` | cluster overlay process | maneuver arrow on the cluster |
| `carplay_hook.jar` | on the HMI's J9 boot classpath | cluster/HUD/BAP bridge, PDC, touchpad |
| `altscreen_render` | cluster video process | AltScreen only |
| `libaltscreen111_mhi2q.so` | second `LD_PRELOAD` in `dio_manager` | AltScreen only |
| `libaa_cluster_hook.so` + `aa_startup.sh` | `LD_PRELOAD` in `gal` / its SI launcher | Android Auto map video only |
| `carplay/wireless/` (+ the four `*.py` patchers, `wifi/runtime/`) | patched into btstack / SI / the Wi-Fi driver on the unit, daemon from `rc.local` | wireless CarPlay only |

Optional switches:

- `LOG_RGD_PACKET_RAW=1 ./scripts/build_hook.sh` adds raw route-guidance packet dumps.
- `STOCK_JAR=<path inside stock/> ./scripts/build_java.sh` builds against a different
  jar.

To stage by hand instead, copy the five `build/` outputs, plus
`maneuver_render/resources/flag_atlas.rgba` and the four `carplay_*.sh` and
`carplay_child.json` from `deploy/smartphone_integrator/`, into
`mods/install_MoreIncredibleBash/mod/carplay/`. The installer stops before writing
anything if one of the eight base files is missing. The AltScreen pair, the Android Auto
files (`libaa_cluster_hook.so`, `aa_startup.sh`, `aa_child.json`) and
`carplay_child.json` are picked up when present; with the Android Auto files the `gal`
child of `smartphone_integrator.json` is replaced too.

## Install

> [!IMPORTANT]
> On supported units the **first wireless installation clears the saved CarPlay list and
> Bluetooth pairings by default**. Put an empty file named `keep_pairings` in the card’s
> `carplay/` folder to preserve them. An existing iPhone pairing may need to be renewed for
> wireless CarPlay. See the [wireless guide](docs/wireless/README.md).

**From a release zip (recommended):** one M.I.B. run installs CarPlay and the
[CarPlay-RGI menu](#carplay-rgi-menu-green-engineering-menu).

1. Copy the **contents** of the zip's `SD-CARD/` folder to the root of the M.I.B. SD card:

   ```text
   SD card root/
   ├─ mod/custom.sh, command.sh   setup: installs the release, then the menu
   ├─ mod/install/                installer (reads ../../carplay)
   ├─ mod/menu/                   Green Engineering Menu installer
   └─ carplay/                    the release + VERSION
   ```
2. Disconnect the phone.
3. Run **GEM → M.I.B. → Advanced Settings → Run Custom Script** and wait for
   `DONE. mib2q-carplay <version> installed.`
4. Reboot (see below).

To update, copy the new `carplay/` **and** `mod/` and run the same script again. The menu's
*Install / update CarPlay* button updates the program files only, not the menu itself.
The release notes in [`docs/release/`](docs/release/) list what changed.

**From a source build:**

1. Copy `mods/install_MoreIncredibleBash/` to the M.I.B. SD card (and
   `mods/menu_install_MoreIncredibleBash/` when the menu changed).
2. Disconnect CarPlay.
3. Run **GEM → M.I.B. → Advanced Settings → Run Custom Script**.

The installer:
- copies the release into `/mnt/app/root/hooks/` and `/mnt/app/eso/hmi/lsd/jars/`;
- patches `smartphone_integrator.json` and `dio_manager.json` in place, keeping a
  `.carplay-stock` backup of each;
- never reboots or stops processes.

`mods/uninstall_MoreIncredibleBash/` reverts everything.

**Reboot:** disconnect CarPlay, run `sync`, wait a few seconds, then reboot normally.
Don't use the forced MMI button combo right after copying, because it can leave files
truncated. The jar only loads after a full restart.

The manual SSH install, the exact config edits and the verification steps are in
[`docs/deploy/install.md`](docs/deploy/install.md).

### M.I.B. helper scripts

| Folder | Effect |
| --- | --- |
| `mods/install_MoreIncredibleBash/` | install a staged release |
| `mods/uninstall_MoreIncredibleBash/` | remove it and restore the stock configs |
| `mods/logging_MoreIncredibleBash/` | save all logs to `<card>/carplay_logs/NNN/`, then turn on verbose logging |
| `mods/extract_lsd_MoreIncredibleBash/` | copy `lsd.jxe` to the card (read-only on the unit) |
| `mods/menu_install_MoreIncredibleBash/` | add the **CarPlay-RGI** page to the Green Engineering Menu ([see below](#carplay-rgi-menu-green-engineering-menu)) |
| `mods/rescue_MoreIncredibleBash/` | not a menu script: a rescue card for a unit stuck on the boot logo ([see below](#recovery-head-unit-stuck-on-the-boot-logo)) |
| `rgd_enable_…` / `rgd_disable_…` | turn route guidance on/off at runtime |
| `aa_cluster_on_…` / `aa_cluster_off_…` | turn the Android Auto cluster map on/off (applies on the next phone connect) |
| `touchpad_dpad_on_…` / `touchpad_dpad_off_…` | MMI touchpad as CarPlay D-pad on/off; off = stock touchpad input (next CarPlay connect) |
| `altscreen_on_…` / `altscreen_off_…` | turn the AltScreen advertisement on/off (applies on the next phone connect) |
| `altscreen_grid_…` | toggle the calibration grid over the cluster video |
| `altscreen_safearea_…` | apply a custom AltScreen SafeArea from the card |

### CarPlay-RGI menu (Green Engineering Menu)

Instead of swapping the `/mod` folder on the card for every action, install the menu once:
copy `mods/menu_install_MoreIncredibleBash/mod/` to the card as `/mod/` (generated by
`scripts/build_all.sh` / `scripts/build_gem_menu.sh`), run **M.I.B. → Advanced Settings →
Run Custom Script**, then reboot. The Green Engineering Menu now has a **CarPlay-RGI** page.
Select **Installed version, audio and cluster video status** to see the version without an SD card.
Release builds show the package version and source builds show the build ID.
Map, guidance, controls, Android Auto, video and calibration settings have separate submenus.
Select **Save logs to SD** directly below status on the **CarPlay-RGI** page.
Verbose logging and probes remain under **CarPlay_diagnostics**. Updates and removal are under **CarPlay_installation**.
Its buttons run byte-identical copies of the M.I.B. mods, stored on the unit in
`/mnt/app/eso/hmi/engdefs/scripts/carplay/`.

| Button | Effect | Needs the card |
| --- | --- | --- |
| Install / update CarPlay | install the release (install mod) | yes: release in `<card>/mod/carplay/` or `<card>/carplay/` |
| Save logs to SD (+ verbose on) | collect all logs, then turn on verbose logging (logging mod) | yes: any writable card or USB stick |
| Cluster video (AltScreen) ON / OFF | AltScreen advertisement on/off (next phone connect) | no |
| Route guidance ON / OFF | turn route guidance on/off at runtime | no |
| CarPlay guidance only during phone routes ON / OFF | With *Route guidance* on, keep Audi guidance on the HUD and cluster until a phone route starts ([#67](https://github.com/kamgurgul/mib2q-carplay/issues/67)). Default OFF. Reconnect after changing this setting. Ending the phone route lets you start Audi guidance again. | no |
| Calibration grid ON / OFF | toggle the calibration grid over the cluster video | no |
| Apply SafeArea from SD | apply `carplay_safearea.conf` (wide VC map), `carplay_safearea_small.conf` (classic small map) and/or `carplay_safearea_sport.conf` (Sport skin small map) from the card root | yes |
| Reset SafeArea to built-in | drop both custom SafeAreas | no |
| Small-map SafeAreas ON / OFF | toggle between three ViewAreas (wide + classic + sport) and a single wide one (next CarPlay connect) | no |
| Re-request cluster map | re-send the cluster request in the running session so iOS picks the map app again (test) | no |
| Installed version, audio and cluster video status | Show the version, audio input and output, peak counters, decoder, frame and key-frame counters, stream-111 counters, recent Android Auto events and enabled options | no |
| Pause cluster map while hidden ON / OFF | opt-in, experimental, CarPlay and Android Auto: the phone stops the cluster stream while the cockpit shows another tab or the Audi map, and resumes when the phone map is back (applies at the next view change) | no |
| HW decoder ON / OFF | toggle hardware H.264 decode for the cluster video, CarPlay and Android Auto (default ON; next phone connect) | no |
| HW decoder 2-min delayed start ON / OFF | CarPlay and Android Auto decode in software for the first 2 minutes after an MMI start, then switch to hardware (default OFF: hardware at once). Turn on if the MMI freezes when the phone connects right after a start | no |
| Software decoder plain C (no NEON) ON / OFF | the software fallback decoder uses FFmpeg's C code instead of its ARM/NEON assembly (default OFF = NEON; after the next reboot). For a unit where the 1.5 software decoder misbehaves | no |
| Android Auto cluster map ON / OFF | Android Auto cluster map on/off (next phone connect) | no |
| Wired Android Auto UpMix ON / OFF | Under **Android_Auto_audio** in the [1.8 output trial](docs/release/RELEASE_NOTES-1.8.md#compare-stereo-and-upmix). Default ON. Switch OFF for stereo and reconnect over USB. | no |
| Audio measurements ON / OFF | Under **Android_Auto_audio** in the output trial. Default OFF. [Measure stereo or UpMix](docs/android-auto/spatial-audio.md#measure-wired-playback) on the next USB connection with the cluster map enabled. | no |
| Android Auto audio probe ON / OFF | Under **Android_Auto_audio**. [Log media negotiation and playback timing](docs/android-auto/spatial-audio.md#capture-a-baseline) on supported receivers. Default OFF. Keep the Android Auto cluster map on, reconnect the phone, play music and use **Save logs to SD**. Check the setting under **Cluster video status**. | no |
| Android Auto cluster day/night ON / OFF | opt-in, experimental: the Android Auto cluster map follows the MMI day/night design instead of always dark (picked at each phone connect) | no |
| Android Auto cluster key frame on demand ON / OFF | default ON (1.6): when the cluster map needs a key frame, ask the phone for one (video focus bounce, at most every 10 s) instead of waiting up to a minute or two for its next one, as after every switch between Android Auto and the MMI menus ([#79](https://github.com/kamgurgul/mib2q-carplay/issues/79)). OFF writes `/mnt/app/root/aa_cluster.keyframe_refocus_off`; turn it off if Android Auto drops right after such a switch | no |
| Siri on short voice-key press ON / OFF | opt-in: with CarPlay connected a short press of the wheel voice key opens Siri instead of the car's voice control (default OFF; applies at once) | no |
| Assistant on short voice-key press ON / OFF | Under **Android_Auto_controls**. Tap the steering-wheel voice key to start the connected Android Auto phone's assistant. Default OFF keeps Audi voice control. No reconnect needed. | no |
| Touchpad as D-pad ON / OFF | MMI touchpad as CarPlay D-pad, or stock touchpad input (next CarPlay connect) | no |
| HW decoder probe (OMX) | log the OMX decoder's requirements to `/tmp/altscreen_render.log` (diagnostics only) | no |
| Copy stock lsd.jxe to SD | extract_lsd mod | yes |
| Uninstall CarPlay | uninstall mod (the menu stays) | no |
| Remove this menu | delete the menu (gone after the next reboot) | no |

To get the new categories and version display on a unit with an older menu, run the full
release setup once. Later program updates can use **CarPlay_installation → Install / update CarPlay**
as long as the menu and its bundled scripts stay the same.

## Recovery: head unit stuck on the boot logo

If the HMI stops booting after an install, the splash screen keeps coming back and GEM and
M.I.B. can't be opened. The rescue card in
[`mods/rescue_MoreIncredibleBash/`](mods/rescue_MoreIncredibleBash/README.md) removes the
CarPlay jar without opening the unit. It comes from
[luka-dev/mib2q-carplay-rgi](https://github.com/luka-dev/mib2q-carplay-rgi/tree/main/rescue_MoreIncredibleBash)
and was confirmed on a car there
([upstream issue #24](https://github.com/luka-dev/mib2q-carplay-rgi/issues/24)).

**Prepare the card:**

1. Put **M.I.B. 3.7.1**
   ([release](https://github.com/Mr-MIBonk/M.I.B._More-Incredible-Bash/releases/tag/V3.7.1)) on a
   FAT32 SD card, as usual.
2. Copy the rescue folder's files over it, replacing the existing ones:
   - `Swdlautorun.txt` (an empty file) into the card root. It turns on SWDL autorun. M.I.B.
     ships it switched off as `_Swdlautorun.txt`.
   - `Launcher/stuff.sh` into `Launcher/`. It is M.I.B.'s own script, plus two blocks at the
     start: one deletes `carplay_hook.jar` from `/mnt/app/eso/hmi/lsd/jars`, the other puts
     back a stock `usblauncher_otg.lua` if an older installer left a `.carplay-stock` backup.

**Use it:**

1. Battery off.
2. Insert the SD card.
3. Battery on.
4. Ignition on, or start the engine.
5. Wait. On the confirmed car the screen went splash → black → splash → black, and then a hard
   reset with the button combination was needed.
6. The red SWDL menu appears. Press **Continue**, then **Cancel**, and remove the SD card.
7. The HMI boots normally, without CarPlay.

**Afterwards:**

- The card removes only the jar. The hooks and the patched `smartphone_integrator.json` and
  `dio_manager.json` are still on the unit. Run `mods/uninstall_MoreIncredibleBash/` to restore
  the stock configs, or install a fixed release again.
- Keep the rescue card separate from your normal M.I.B. card: every time it runs, it deletes
  the CarPlay jar again.

## Logs and diagnostics

Everything logs to `/tmp` on the unit. Logs are cleared on reboot, so collect them
before restarting.

| File | Source |
| --- | --- |
| `/tmp/carplay_hook.log` | native hook in `dio_manager` |
| `/tmp/carplay_java.log` | Java patch |
| `/tmp/maneuver_render.log` | maneuver renderer |
| `/tmp/carplay_wrapper.log` | startup wrapper and supervisor |
| `/tmp/carplay_crash.log` | one line per fatal signal in `dio_manager` this boot (`t=<uptime> [hook] FATAL SIGSEGV in dio_manager pid=…`); absent = no crash |
| `/tmp/altscreen111.log`, `/tmp/altscreen_render.log` | AltScreen hook and renderer (both phone types) |
| `/tmp/aa_cluster_hook.log`, `/tmp/aa_wrapper.log` | Android Auto hook in `gal` and its launcher |
| `/tmp/altscreen_render.status`, `/tmp/mibr-alt111-gen2.status` | cluster video renderer and CarPlay stream-111 state, shown by GEM *Installed version, audio and cluster video status* |

By default only warnings and errors are logged. `touch /mnt/app/carplay_verbose`
enables full logging from the next phone connect. Without a shell, run
`mods/logging_MoreIncredibleBash/` twice instead: once to enable verbose logging, then
again after a CarPlay drive to collect. For a problem that only happens at power-on with the
phone connected, switch GEM *Verbose logging ON* (survives a reboot) before restarting the car.
Saved logs also include the crash dumps kept on the unit (our processes, native navigation, and
the HMI's `j9` cores and error dumps).

## Tests

These run on the host and need no unit:

```sh
./scripts/run_tests.sh                 # C + shell: parser, bus, cover art, audio, installer, supervisor
SANITIZE=1 ./scripts/run_tests.sh      # the same, every C test built with ASan + UBSan
bash scripts/test_route_info.sh        # Java route guidance / BAP bridge against the stock jar
bash scripts/test_java_transports.sh   # Java bus, renderer sockets, touchpad, PDC, sound profiles
bash scripts/test_mmi_settings.sh      # MMI CarPlay settings, translations, cover-art clear
bash scripts/test_maneuver_native.sh   # renderer engine (ASan/UBSan)
```

The Java suites need `stock/base.jar` and a host JDK 8 in `stock/jdk/` (or set `JDK=`).
GitHub Actions runs `run_tests.sh` on every push and pull request
([`.github/workflows/tests.yml`](.github/workflows/tests.yml)); the Java suites stay local
because the stock HMI jar cannot be published.

## Formatting

C and Java have one formatter each, pinned and run in Docker by
[`scripts/format.sh`](scripts/format.sh); CI runs its `--check`:

| Files | Formatter | Settings |
| --- | --- | --- |
| C (`*.c`, `*.h`) | clang-format | [`.clang-format`](.clang-format): LLVM base, 4-space indent, 120 columns |
| Java | google-java-format | AOSP style (4-space indent), 120 columns |

```sh
bash scripts/format.sh                 # format every tracked C and Java file
bash scripts/format.sh --check         # change nothing, list what needs formatting (exit 1)
bash scripts/format.sh java            # one language: c or java
bash scripts/format.sh path/to/file.c  # only the given files
```

Not formatted: `java_patch/de/` (full replacements of stock classes, kept in the decompiled
layout so `tests/audit_java_sources.py` diffs them cleanly against stock) and the vendored
headers in [`.clang-format-ignore`](.clang-format-ignore). Editors read `.clang-format`
directly (clang-format 16 or newer).

## Repository layout

| Path | Contents |
| --- | --- |
| `hook/` | `libcarplay_hook.so`: route guidance (iAP2 → BAP), cover art, runtime Identify patch, Spatial Audio / UpMix (`hook/audio/`) |
| `apac_decoder/`, `models/` | APAC decoder port (`libcarplay_apac.so`) and the UpMix mask net, from luka-dev ([audio](docs/audio/README.md)) |
| `java_patch/`, `java_resources/` | Java patch for the HMI and its packed resources |
| `maneuver_render/`, `common/` | GLES maneuver renderer and shared QNX Screen/GL code |
| `altscreen_hook/` | AltScreen hook: `/info` advertisement, stream-111 receiver, decrypt, local tee |
| `altscreen_render/` | cluster video renderer (CarPlay AltScreen and Android Auto): H.264 decode → displayable 99 |
| `aa_hook/` | Android Auto hook for `gal`: cluster display, loopback tee, nav translation, layouts |
| `deploy/smartphone_integrator/` | on-unit startup/supervisor scripts and the SI child config |
| `mods/*_MoreIncredibleBash/` | M.I.B. custom scripts (see above) |
| `scripts/` | build entry points and test runners |
| `tests/` | host tests (C, Java, Python) |
| `toolchain/qnx65-abi/` | QNX Screen headers for cross-compilation |
| `docs/` | knowledge base; start at [`docs/INDEX.md`](docs/INDEX.md) |
| `stock/` | not in Git: your `lsd.jxe`, `base.jar`, libs, test JDK |
| `build/` | build outputs (not in Git) |

## Credits

> [!IMPORTANT]
> **The biggest thanks go to
> [Mr-MIBonk/M.I.B._More-Incredible-Bash](https://github.com/Mr-MIBonk/M.I.B._More-Incredible-Bash)**,
> the base this mod is built on. M.I.B. is what makes it possible to run custom scripts
> on the head unit from an SD card at all: every install, update, uninstall and log
> collection here runs through its **Run Custom Script**, and its Green Engineering Menu
> integration is where the CarPlay-RGI menu lives. Without M.I.B. none of this would reach
> the car.

This repository combines and builds on the work of others:

- **[luka-dev/mib2q-carplay-rgi](https://github.com/luka-dev/mib2q-carplay-rgi)** by
  LuKa (@LuKa_dev) is the base of this project: the hook, Java patch, maneuver
  renderer, installer and most of the knowledge base. Release 1.2 also ports from it the
  cluster phone tab, vehicle data to the iPhone, Siri on a short press, the cluster-URL
  switch by guidance source, the NAVSD init-state guard and several route-guidance fixes.
- **[wasimlhr/mib2q-android-auto-cluster](https://github.com/wasimlhr/mib2q-android-auto-cluster)**
  is the source of the Android Auto support: the gal receiver hook, navigation
  translation, layouts and the Java adapter (GPL-3.0-or-later). Its receiver hook adapts
  [chopinwong01/mhi2-android-auto-video-vc](https://github.com/chopinwong01/mhi2-android-auto-video-vc)
  (OneB1t / chopinwong01, GPL-3.0).
- **[harman-f/mhi2_altscreen_carplay](https://github.com/harman-f/mhi2_altscreen_carplay)**
  provides the GEN2 AltScreen hook (`altscreen_hook/`), originally for Škoda MU1440.
- **[luka-dev/qnx65-armv7-toolchain](https://github.com/luka-dev/qnx65-armv7-toolchain)**:
  the QNX 6.5 cross-toolchain image.
- **[luka-dev/jxe2jar](https://github.com/luka-dev/jxe2jar)**: JXE → JAR conversion
  of the stock HMI.
- **[stb_image](https://github.com/nothings/stb)** by Sean Barrett, used for cover-art
  decoding (public domain / MIT).
- **[FFmpeg](https://ffmpeg.org)**: a minimal static H.264 decoder in
  `altscreen_render` (LGPL-2.1-or-later).

Thanks also for prior research to
[ludwig-v/wireless-carplay-dongle-reverse-engineering](https://github.com/ludwig-v/wireless-carplay-dongle-reverse-engineering),
[adi961/mib2-android-auto-vc](https://github.com/adi961/mib2-android-auto-vc),
[OneB1t/VcMOSTRenderMqb](https://github.com/OneB1t/VcMOSTRenderMqb),
[EthanArbuckle/iPhone18-3_26.1_23B85_Restore](https://github.com/EthanArbuckle/iPhone18-3_26.1_23B85_Restore),
[@fifthBro](https://t.me/fifthBro) and the M.I.B. / MIB2 community.

## License

[GNU General Public License v3.0 or later](LICENSE) for the work in this repository,
including the AltScreen hook, which is GPL-3.0 upstream.

Files marked `Copyright (c) LuKa (@LuKa_dev)` come from `luka-dev/mib2q-carplay-rgi`,
which was published **without a license**. They remain their author's under whatever
terms the author sets. Third-party components keep their own licenses (stb_image:
public domain/MIT; FFmpeg: LGPL-2.1-or-later).

No firmware, stock HMI classes or Apple components are distributed here. `stock/`
stays on your machine.
