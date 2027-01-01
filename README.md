# mib2q-carplay

CarPlay and Android Auto on the Audi Virtual Cockpit for **MHI2Q** head units:
turn-by-turn guidance on the cluster and HUD, cover art, and the phone's own map video
on the cluster (CarPlay AltScreen and the Android Auto cluster display).

![CarPlay in an Audi A5: the map on the Virtual Cockpit, CarPlay on the MMI screen](assets/carplay-virtual-cockpit.jpg)

> [!WARNING]
> This modifies firmware processes and system configuration on your head unit.
> Use it only on a unit you own, back up every file you change, and accept that
> you do it at your own risk.

**[Download the latest release](https://github.com/kamgurgul/mib2q-carplay/releases/latest) · [Install it](#install)**

[Release notes for 1.9](docs/release/RELEASE_NOTES-1.9.md) · [1.9 changelog](docs/release/CHANGELOG-1.9.md) · [1.8 changelog](docs/release/CHANGELOG-1.8.md) · [1.7 changelog](docs/release/CHANGELOG-1.7.md)

## Contents

- [Features](#features)
- [Supported units](#supported-units)
- [Tested wireless adapters](#tested-wireless-adapters)
- [Install](#install) ([update](#update), [uninstall](#uninstall))
- [Recovery: head unit stuck on the boot logo](#recovery-head-unit-stuck-on-the-boot-logo)
- [CarPlay-RGI menu](#carplay-rgi-menu-green-engineering-menu)
- [M.I.B. helper scripts](#mib-helper-scripts)
- [Logs and diagnostics](#logs-and-diagnostics)
- [Build](#build)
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
  app goes straight to CarPlay's Phone screen (from 1.9). See [`docs/hook/phone-and-vehicle.md`](docs/hook/phone-and-vehicle.md).
- **Car data to the iPhone.** Wheel speed, range, outside temperature and the low-fuel warning,
  for apps that use them. Set the engine type with one word (`gasoline`, `diesel`, `electric`,
  `cng`) in `/mnt/app/root/carplay_vehicle_engine` (default gasoline). From 1.9 the iPhone also
  shows the car's model, such as *Audi S5*, which the installer reads from the car's coding. To
  choose a name, write it on one line in `/mnt/app/root/carplay_vehicle_name`.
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
  *CarPlay cluster map scale* in GEM makes its text and icons smaller, so more map fits
  ([details](docs/deploy/altscreen-mhi2q.md#3-safearea-and-viewareas)).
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
  | Android Auto maps | Cluster map and map theme |
  | Cluster map video | Pause while hidden, hardware decoding and frame rate (30 or 60 fps) |

- **Android Auto map theme.** In *CarPlay settings → Android Auto maps → Map theme*,
  choose **Night** (default), **Day**, **Follow MMI** (uses the MMI theme at connection)
  or **Automatic (experimental)** (lets the phone choose). Reconnect the phone to apply
  the change. Live switching in Automatic depends on the phone and app. If Android Auto
  disconnects, select Night and reconnect. This setting only affects the cluster map.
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
Developed and tested on an **Audi A5 (F5) with MU1329** (`MHI2Q_ER_AUG22_P5152`) firmware. Check
[Supported units](#supported-units) before installing on anything else.

**Experimental CarPlay and Android Auto maps for analogue dials** ([#122](https://github.com/kamgurgul/mib2q-carplay/issues/122)).
From 1.9, a colour display that already shows the Audi navigation map over MOST automatically
gets an 800×298 phone map. Enable *Cluster video (AltScreen)* for CarPlay or *Android Auto
cluster map* for Android Auto. Try *Route guidance OFF* first. On an A4 B9 with wired Android
Auto, enabling guidance showed arrows and ETA instead of the map. CarPlay still needs an
in-car test. See the
[test and logging steps](docs/android-auto/overview.md#analogue-dials-with-a-colour-most-map).

## Supported units

Units the mod has been run on, one row per firmware train with every car reported on it.

> [!WARNING]
> A release replaces HMI classes. On firmware whose own classes differ, the MMI can get stuck on
> the boot logo. This was reported with release 1.1 on `P4171` ([#73]) and `P4246` ([#1]). The car
> in #1 worked after an update to P5087. From 1.9 the installer reads the firmware and
> [stops on versions that weren't checked](#firmware-check). Update the MMI to the latest firmware
> for your region first, and have the [rescue card](#recovery-head-unit-stuck-on-the-boot-logo) ready.

Cluster geometry may need calibration on other cluster layouts.

| Firmware train | Main unit | Vehicles (reports) | Tested |
| --- | --- | --- | --- |
| `MHI2Q_ER_AUG22_P5152` | MU1329 | Audi A5 (F5), the development unit | all features |
| `MHI2Q_ER_AUG22_P5092` | MU1329 | Audi A4 (B9) 2017 [#35][#35-a4], 2018 [#44], 2019 [#26]; Audi A5 (F5/B9, 2017) [#35], A5 45 TFSI (Australia, 2019) [#128]; Audi Q5 (FY, 2018) [#54]; Audi S5 Cabriolet (B9, 2018) [#136]; model not given [#5] | releases 1.1 to 1.4.1; CarPlay wired and wireless (Baseus, Carlinkit, AAWireless TWO+, Ottocast Mini), Android Auto wired and via AAWireless TWO+ or Ottocast Mini, both with the cluster map (Google Maps, Waze); wide and classic layouts, wheel map zoom, Waze ETA. On 1.3.1 the Android Auto cluster map freezes for about 90 s at a time ([#44]) and Waze ETA needs the switch toggled after a reconnect ([#35]); 1.4 fixes both. On 1.8, a Galaxy S25 Ultra worked with wired and built-in wireless Android Auto. Waze appeared on the cluster over USB, and light and dark map modes worked on both connections ([#128]). On 1.9, a Galaxy S26 Ultra worked with built-in wireless Android Auto, the cluster map and HUD guidance in a car whose USB socket only charges ([#136]) |
| `MHI2Q_US_AUG22_P5087` | MU1316 | Audi A5 Sportback (B9, US, 2018) [#21], [#39]; Audi Q7 (4M, US) 2018 [#27], [#43], 2019 [#64]; Audi S5 Sportback (B9, US, 2019) [#41]; Audi RS5 Sportback (B9, Canada, 2019) [#34], [#45] | releases 1.1 to 1.3.1; wired CarPlay and Android Auto, both with the cluster map (Apple Maps, Google Maps, Waze; the wide and classic layouts fit the cluster), turn card, VC, Sport layout and HUD arrows, long-press switch to the Audi map, Siri on short press, CarPlay-RGI menu. Waze map zoom does not resize the map, and Waze shows no speed limit on the cluster map with the switch ON (Apple Maps does, [#64]). On 1.3.1 Apple Maps without a route keeps falling back to the Audi map ([#39]); 1.4 fixes it |
| `MHI2Q_JP_AUG22_P1017` | MU1017 | Audi S4 (B9, 2018) [#74], [#138] | release 1.5 plus the Android Auto profile that is built in from 1.6, and 1.8; Android Auto wired and via Ottocast Mini, both with the cluster map (Google Maps). Japanese TV drops frames after phone guidance until a reboot ([#138]); 1.10 has a fix to test. While the phone map is on the cockpit, TV still freezes. CarPlay not reported |

### Firmware check

From 1.9 the installer picks the HMI classes that match your firmware:

| Firmware | Installer |
| --- | --- |
| `MHI2Q_ER_AUG22_P5152`, `MHI2Q_ER_AUG22_P5092`, `MHI2Q_US_AUG22_P5087`, `MHI2Q_JP_AUG22_P1017`, `MHI2Q_KR_AUG22_P1201` | installs `carplay_hook.jar` |
| `MHI2Q_CN_AUG22_K1004`, `MHI2Q_CN_AUG22_P1301`, `MHI2Q_CN_AUG22_P1404` | installs `carplay_hook_cn.jar`. **Experimental:** checked on a computer against the classes of these versions, not yet tested in a car ([#127]) |
| another version for these regions, such as `P4171` or `MHI2Q_CN_AUG22_P1002` | stops and changes nothing. Running it again before a reboot installs anyway, at your own risk |
| another region or brand, or a version that can't be read | stops and changes nothing |

**Android Auto on CN** still needs in-car testing. The K1004 receiver hash reported in [#127]
matches the [existing Android Auto profile](docs/android-auto/firmware-porting.md). Wireless
pairing and the Virtual Cockpit map remain unverified. We haven't checked the P1002 HMI or receiver.

[#1]: https://github.com/kamgurgul/mib2q-carplay/issues/1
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
[#73]: https://github.com/kamgurgul/mib2q-carplay/issues/73
[#74]: https://github.com/kamgurgul/mib2q-carplay/issues/74
[#127]: https://github.com/kamgurgul/mib2q-carplay/issues/127
[#128]: https://github.com/kamgurgul/mib2q-carplay/issues/128
[#136]: https://github.com/kamgurgul/mib2q-carplay/issues/136
[#138]: https://github.com/kamgurgul/mib2q-carplay/issues/138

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

## Install

The release is ready to copy to an SD card. You don't need to build anything.

### Before you start

1. **Check your firmware.** The Green Engineering Menu (GEM) and M.I.B. show it, for example
   `MHI2Q_ER_AUG22_P5092`. If it isn't under [Supported units](#supported-units), update the MMI
   to the latest firmware for your region first. The installer
   [stops on versions that weren't checked](#firmware-check): release 1.1 left cars with
   `P4171` ([#73]) and `P4246` ([#1]) stuck on the boot logo.
2. **Set up M.I.B.** Follow the
   [M.I.B. guide](https://github.com/Mr-MIBonk/M.I.B._More-Incredible-Bash/wiki/Prepare-M.I.B-SD-card-&-install-M.I.B)
   until **M.I.B.** opens in the GEM
   ([key combinations](https://github.com/Mr-MIBonk/M.I.B._More-Incredible-Bash/wiki/%22hidden-menus%22---key-combinations)).
   You need the same SD card, with all its M.I.B. files, for the steps below.
3. **Remove other CarPlay mods**, such as luka-dev's mib2q-carplay-rgi, Yuedi's AltScreen or
   *carplay-maps-vc* from M.I.B. 3.8.0. Use that mod's own uninstaller, then reboot. Otherwise
   the two can conflict, and the other mod's files can end up saved as your stock backup.
4. **Back up the unit** with M.I.B. and park the car.

### 1. Download the release

Open the [latest release](https://github.com/kamgurgul/mib2q-carplay/releases/latest) and look
under **Assets**:

| File | Download it? |
| --- | --- |
| `mib2q-carplay-<version>.zip` | **Yes.** This is the only file you need |
| `hw301_v….tar` | Only to flash an [HW301 dongle](docs/deploy/hw301-dongle.md) |
| `….sha256`, `hw301_SHA256SUMS.txt` | Optional, to check a download |
| **Source code** (zip, tar.gz) | No. It contains no built files and can't be installed |

### 2. Copy it to the M.I.B. card

Unzip the file on a computer and open its `SD-CARD` folder. Copy the two folders inside,
`carplay` and `mod`, to the root of the M.I.B. card:

```text
SD card (root)
├─ apps/, esd/, Launcher/, …    M.I.B.'s files, leave them in place
├─ carplay/                     new: the release
└─ mod/                         M.I.B. already has this folder: merge the two
   ├─ custom.sh, command.sh     must come from the release
   ├─ install/, menu/           from the release
   └─ ambient/, gem/, java/, …  M.I.B.'s files
```

### 3. Decide about Bluetooth pairings

> [!IMPORTANT]
> On supported units the **first wireless installation clears the saved CarPlay list and all
> Bluetooth pairings**. This includes updates from 1.5 or older. Uninstalling doesn't bring
> them back.

To keep them, put an empty file named `keep_pairings` (or `keep_pairings.txt`) in the card's
`carplay/` folder. You may then have to pair an iPhone again before it offers wireless CarPlay.

### 4. Run the installer

1. Disconnect the phone and any wireless adapter. Insert the card into slot **SD1**.
2. Open **GEM → M.I.B. → Advanced Settings** and run the script. The name depends on your
   M.I.B. version:

   | M.I.B. | Open | Press |
   | --- | --- | --- |
   | 3.8.0 | `run_custom_script` | **Run /mod/custom.sh from m.i.b. SD** |
   | 3.7.1 and older | `run_individual_script` | **Run individual script** |

3. Wait for `DONE. mib2q-carplay <version> installed.` Don't press Back or remove the card
   before that. The wireless setup pauses for about 20 seconds near the end.
4. Look for `WARN` or `FAILED` in the lines above `DONE`. An optional part can be skipped even
   when the installation succeeds. See [Installer messages](#installer-messages).

### 5. Reboot

Wait a few seconds, then use **Reboot unit** in M.I.B. or let the car shut down normally.
Don't force a reboot with the MMI button combination right after installing. It can leave files
truncated. The mod only loads after a full restart.

If the MMI stays on the boot logo, see
[Recovery](#recovery-head-unit-stuck-on-the-boot-logo).

### 6. Connect the phone

1. Open **GEM → CarPlay-RGI → Installed version, audio and cluster video status** and check
   the version.
2. **USB:** connect the phone and start a route in Apple Maps or Google Maps. The Virtual
   Cockpit shows the phone's map and the turn arrow. If you see the Audi map, long-press the
   left steering-wheel roller.
3. **Wireless:** switch on the MMI's Wi-Fi hotspot with a visible network name (SSID), pair the
   phone over Bluetooth and accept the prompt on the phone. If you use a wireless Android Auto
   adapter, first turn off *Wireless Android Auto* in *Connection Manager → Options → CarPlay
   settings*. See the [wireless guide](docs/wireless/README.md#install-settings-removal).

Settings are in *Connection Manager → Options → CarPlay settings* and in the
[CarPlay-RGI menu](#carplay-rgi-menu-green-engineering-menu).

### Installer messages

| Message | What to do |
| --- | --- |
| `!!!  all done  !!!` and nothing else | You ran the empty script that comes with M.I.B. 3.8.0. Copy `mod/` again and replace files with the same name |
| `Nothing to do!` or `custom.sh is not found!` | `mod/` isn't in the card root, or the card isn't in SD1. Copy the folders themselves, not `SD-CARD` |
| `FAILED: …/carplay/ not found` | `carplay/` isn't in the card root next to `mod/` |
| `FAILED release incomplete, missing in …` or `FAILED empty HMI jar …` | Copy the complete `carplay/` folder again. A CN unit needs `carplay_hook_cn.jar` |
| `STOPPED: this release was not checked against …` | Your firmware isn't in the [firmware check](#firmware-check) list. Nothing was changed. Update the MMI first. Running the script again installs anyway and can leave the MMI on the boot logo |
| `FAILED: could not read the firmware version` | Nothing was changed. Reboot the unit and run the script again |
| `FAILED: no HMI classes for region …` or `… for Audi MHI2Q firmware only` | This release has no files for your unit. Nothing was changed |
| `FAILED (install): nothing was replaced on the unit.` | The unit is unchanged. Fix the problem named above this line and run the script again |
| `FAILED (install): partly installed.` | **Don't reboot yet.** Run the installer again, or uninstall |
| `WARN wireless CarPlay skipped (…)` | Your firmware doesn't support built-in wireless. USB and adapters work |
| `WARN no M.I.B. micropython …` | The card lacks M.I.B.'s `apps/sbin/beta/micropython`. Restore the M.I.B. files and run the script again to add wireless |
| `DONE (install), wired CarPlay only` | Wireless setup failed. CarPlay over USB is installed |
| `DONE (install), but no Android Auto cluster map` | CarPlay is installed and Android Auto stays stock |
| `WARN: menu not installed` | CarPlay is installed without the GEM page. Run the script again |

More messages are explained in the [installation reference](docs/deploy/install.md#installer-output).
If you're still stuck, open an [issue](https://github.com/kamgurgul/mib2q-carplay/issues) with
your firmware version, M.I.B. version and a photo of the installer output.

### Update

Follow steps 1 to 5 with the new release. From 1.6 on, updates keep your pairings.

**Upgrading from 1.8 or earlier?** Run the full setup with both `carplay/` and `mod/`.
The older menu skips the firmware check and would install the wrong JAR on CN.

For a quick update, copy only the new `carplay/` folder and select **GEM → CarPlay-RGI →
CarPlay_installation → Install / update CarPlay**. This leaves the menu itself at the old
version, so use the full steps when the [release notes](docs/release/) mention menu changes.

**Updating the MMI firmware?** Uninstall the mod first and install it again afterwards. The
uninstaller puts back files saved from the old firmware, which may not match the new one.

### Uninstall

1. Disconnect the phone.
2. Select **GEM → CarPlay-RGI → CarPlay_installation → Uninstall CarPlay** and wait for
   `DONE (uninstall). Reboot the HU.`
3. To remove the menu too, select **Remove this menu**.
4. Reboot as in [step 5](#5-reboot).

If the menu is missing, merge `extras/MIB-mods/uninstall/mod/` from the release zip into the
card's `mod/` and run it as in [step 4](#4-run-the-installer).

Uninstalling restores the stock files and deletes the mod's wireless pairing keys and settings.

## Recovery: head unit stuck on the boot logo

If the HMI stops booting after an install, the splash screen stays or keeps coming back, and GEM
and M.I.B. can't be opened. The rescue card in
[`mods/rescue_MoreIncredibleBash/`](mods/rescue_MoreIncredibleBash/README.md) removes the
CarPlay jar without opening the unit. It comes from
[luka-dev/mib2q-carplay-rgi](https://github.com/luka-dev/mib2q-carplay-rgi/tree/main/rescue_MoreIncredibleBash)
and was confirmed on a car there
([upstream issue #24](https://github.com/luka-dev/mib2q-carplay-rgi/issues/24)) and on `P4171`
([#73]).

Prepare this card **before** you install CarPlay, on a second SD card, and keep it in the car. The
files are in `extras/rescue-card/` of the release zip (from 1.9), and in
`mods/rescue_MoreIncredibleBash/` of this repository.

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
6. The red SWDL menu appears. Press **Continue**, then **Cancel**, and remove the SD card. On
   `P4171` the buttons were called **Resume** and **Cancel log update**.
7. The HMI boots normally, without CarPlay.

If the red menu doesn't appear, see
[these tips](mods/rescue_MoreIncredibleBash/README.md#if-the-red-swdl-menu-does-not-appear).

**Afterwards:**

- The card removes only the jar. The hooks and the patched `smartphone_integrator.json` and
  `dio_manager.json` are still on the unit. [Uninstall](#uninstall) to restore the stock files.
- If your firmware isn't under [Supported units](#supported-units), update the MMI before you
  install again.
- Keep the rescue card separate from your normal M.I.B. card: every time it runs, it deletes
  the CarPlay jar again.

## CarPlay-RGI menu (Green Engineering Menu)

The release installer adds a **CarPlay-RGI** page to the Green Engineering Menu.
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
| Turn arrow on the Audi map ON / OFF | Under **Cluster_map**, from 1.10, CarPlay and Android Auto. Default ON. Select OFF if the TV picture drops frames during phone guidance ([#138]). Road names, distance and HUD stay, and the phone map keeps its arrow. Some cockpits may leave the arrow box empty. Reconnect the phone to apply. | no |
| Pause cluster map while hidden ON / OFF | opt-in, experimental, CarPlay and Android Auto: the phone stops the cluster stream while the cockpit shows another tab or the Audi map, and resumes when the phone map is back (applies at the next view change) | no |
| HW decoder ON / OFF | toggle hardware H.264 decode for the cluster video, CarPlay and Android Auto (default ON; next phone connect) | no |
| HW decoder 2-min delayed start ON / OFF | CarPlay and Android Auto decode in software for the first 2 minutes after an MMI start, then switch to hardware (default OFF: hardware at once). Turn on if the MMI freezes when the phone connects right after a start | no |
| Software decoder plain C (no NEON) ON / OFF | the software fallback decoder uses FFmpeg's C code instead of its ARM/NEON assembly (default OFF = NEON; after the next reboot). For a unit where the 1.5 software decoder misbehaves | no |
| Android Auto cluster map ON / OFF | Android Auto cluster map on/off (next phone connect) | no |
| Wired Android Auto UpMix ON / OFF | Under **Android_Auto_audio** in the [1.8 output trial](docs/android-auto/spatial-audio.md#compare-stereo-and-upmix). Default ON. Switch OFF for stereo and reconnect over USB. | no |
| Audio measurements ON / OFF | Under **Android_Auto_audio** in the output trial. Default OFF. [Measure stereo or UpMix](docs/android-auto/spatial-audio.md#measure-wired-playback) on the next USB connection with the cluster map enabled. | no |
| Android Auto audio probe ON / OFF | Under **Android_Auto_audio**. [Log media negotiation and playback timing](docs/android-auto/spatial-audio.md#capture-a-baseline) on supported receivers. Default OFF. Keep the Android Auto cluster map on, reconnect the phone, play music and use **Save logs to SD**. Check the setting under **Cluster video status**. | no |
| Android Auto cluster day/night ON / OFF | ON selects Follow MMI, OFF selects Night. Using this toggle replaces any Day or Automatic selection in the MMI. Reconnect to apply. | no |
| Android Auto cluster key frame on demand ON / OFF | default ON (1.6): when the cluster map needs a key frame, ask the phone for one (video focus bounce, at most every 10 s) instead of waiting up to a minute or two for its next one, as after every switch between Android Auto and the MMI menus ([#79](https://github.com/kamgurgul/mib2q-carplay/issues/79)). OFF writes `/mnt/app/root/aa_cluster.keyframe_refocus_off`; turn it off if Android Auto drops right after such a switch | no |
| Siri on short voice-key press ON / OFF | opt-in: with CarPlay connected a short press of the wheel voice key opens Siri instead of the car's voice control (default OFF; applies at once) | no |
| Assistant on short voice-key press ON / OFF | Under **Android_Auto_controls**. Tap the steering-wheel voice key to start the connected Android Auto phone's assistant. Default OFF keeps Audi voice control. No reconnect needed. | no |
| Pause idle Wi-Fi client ON / OFF | Under **Android_Auto_controls**. Default ON pauses the MMI's unused Wi-Fi client during wireless Android Auto to reduce interference. The hotspot stays on. Select OFF to let the MMI join other networks. [Details and opt-out file](docs/wireless/README.md#pause-idle-wi-fi-client) | no |
| Touchpad as D-pad ON / OFF | MMI touchpad as CarPlay D-pad, or stock touchpad input (next CarPlay connect) | no |
| HW decoder probe (OMX) | log the OMX decoder's requirements to `/tmp/altscreen_render.log` (diagnostics only) | no |
| Copy stock lsd.jxe to SD | extract_lsd mod | yes |
| CarPlay_diagnostics → DAB cache fix (from 1.9) | [Check RCC free space, then optionally clear DAB data and core files](docs/deploy/install.md#dab-cache-fix). Deletion is permanent. | no |
| Uninstall CarPlay | uninstall mod (the menu stays) | no |
| Remove this menu | delete the menu (gone after the next reboot) | no |

The menu's own *Install / update CarPlay* button doesn't update the menu. If buttons or
categories from this table are missing, run the [full installer](#update).

## M.I.B. helper scripts

The CarPlay-RGI menu covers these actions. Use the scripts only if the menu is missing or you
don't want it. In a release zip they are in `extras/MIB-mods/<name>/mod/`, in this repository in
`mods/<name>_MoreIncredibleBash/mod/`.

To run one, merge its `mod/` into the card's `mod/`, replace files with the same name and run it
like the [installer](#4-run-the-installer). It replaces the installer on the card, so copy the
release's `mod/` again before the next install.

| Name | Effect |
| --- | --- |
| `uninstall` | remove the mod and restore the stock files |
| `logging` | save all logs to `<card>/carplay_logs/NNN/` without personal data (dumps and the rest go to `NNN-private/`), then turn on verbose logging |
| `extract_lsd` | copy `lsd.jxe` to the card (read-only on the unit) |
| `aa_extract` | copy the Android Auto and stock CarPlay files to `<card>/aa_extract/` for analysis. Also removes stuck wireless Android Auto phones from the unit's device list |
| `rgd_enable` / `rgd_disable` | turn route guidance on/off at runtime |
| `aa_cluster_on` / `aa_cluster_off` | turn the Android Auto cluster map on/off (applies on the next phone connect) |
| `touchpad_dpad_on` / `touchpad_dpad_off` | MMI touchpad as CarPlay D-pad on/off; off = stock touchpad input (next CarPlay connect) |
| `altscreen_on` / `altscreen_off` | turn the AltScreen advertisement on/off (applies on the next phone connect) |
| `altscreen_grid` | toggle the calibration grid over the cluster video |
| `altscreen_safearea` | apply a custom AltScreen SafeArea from the card |

Only in this repository: `install` and `menu_install`, which the release installer runs for you,
and the [`rescue`](#recovery-head-unit-stuck-on-the-boot-logo) card, which doesn't run from the
M.I.B. menu.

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

## Build

Only needed for development. To put the mod on a car, use a release and follow [Install](#install).

### Requirements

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
4. Optional, for Chinese firmware: convert an `lsd.jxe` from `K1004` the same way into
   `stock/trains/cn/CN_MU1003_lsd.jar`. Without it only `carplay_hook.jar` is built, and the
   installer refuses Chinese units. `build_release.sh` needs both.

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
`mods/install_MoreIncredibleBash/mod/carplay/` with exactly one complete release.
See [Install a source build](#4-install-a-source-build).

To package a versioned release (the layout of the GitHub release zips) instead:

```sh
./scripts/build_release.sh              # full build, then release/mib2q-carplay-<version>/ and .zip
NO_BUILD=1 ./scripts/build_release.sh   # package the build that is already staged
AA_ROUTE_LAB=8 ./scripts/build_release.sh  # separate 1.8 Android Auto timing trial (6 or 8 channels)
AA_UPMIX_OUTPUT=8 ./scripts/build_release.sh  # experimental wired AA output on upgraded P5152/J525
```

It needs `docs/release/RELEASE_NOTES-<version>.md`.

The [1.8 diagnostic packages](docs/android-auto/spatial-audio.md#measure-timing-at-the-gal-writer) measure
UpMix timing on a copy of the Android Auto stream. Playback stays stereo.
The separate [**-aa-output8**](docs/android-auto/spatial-audio.md#install-and-remove-the-output-package) package changes the GAL driver configuration
and sends synthesized 5.1.2 to the media device on matching wired sessions.
Bench and speaker validation are pending. Keep the matching standard 1.8
ZIP for recovery. The standard build keeps Android Auto stereo.

The individual builds write to `build/`:

```sh
./scripts/build_hook.sh                 # → build/libcarplay_hook.so, build/libcarplay_apac.so
./scripts/build_renderers.sh            # → build/maneuver_render
./scripts/build_java.sh                 # → build/carplay_hook.jar, build/carplay_hook_cn.jar and build/VERSION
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
| `carplay_hook.jar`, or `carplay_hook_cn.jar` on Chinese firmware | on the HMI's J9 boot classpath | cluster/HUD/BAP bridge, PDC, touchpad |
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

### 4. Install a source build

- **Package from `build_release.sh`:** install it like a [release](#2-copy-it-to-the-mib-card).
  This includes the CarPlay-RGI menu.
- **Stage from `build_all.sh`:** merge `mods/install_MoreIncredibleBash/mod/` into the card's
  `mod/` and [run the installer](#4-run-the-installer). It ends with `DONE (install).` For a
  changed menu, do the same with `mods/menu_install_MoreIncredibleBash/mod/`.

The files on the unit, the manual SSH install and the verification steps are in the
[installation reference](docs/deploy/install.md).

## Tests

These run on the host and need no unit:

```sh
./scripts/run_tests.sh                 # C + shell: parser, bus, cover art, audio, installer, supervisor
SANITIZE=1 ./scripts/run_tests.sh      # the same, every C test built with ASan + UBSan
bash scripts/test_route_info.sh        # Java route guidance / BAP bridge against the stock jar
bash scripts/test_java_transports.sh   # Java bus, renderer sockets, touchpad, PDC, sound profiles
bash scripts/test_mmi_settings.sh      # MMI CarPlay settings, translations, cover-art clear
bash scripts/test_maneuver_native.sh   # renderer engine (ASan/UBSan)
bash scripts/test_java_cn.sh           # the Java suites with the CN jar on a CN HMI
bash scripts/audit_java_variants.sh    # both jars link against every stock HMI in stock/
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
| [`java_patch_cn/`](java_patch_cn/README.md) | the differences for Chinese firmware |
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
