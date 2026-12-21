# mib2q-carplay 1.7 - changelog

**Unreleased.** Changes since [1.6](CHANGELOG-1.6.md). See the [1.7 release notes](RELEASE_NOTES-1.7.md)
for setup and upgrade guidance. In-car testing is pending.

## Added

- **CarPlay settings and GEM** group controls into submenus and show the installed version.
- **Always Dark** requests night mode on both CarPlay screens. It defaults to off.
- **Android Auto MMI DPI** ([#105](https://github.com/kamgurgul/mib2q-carplay/issues/105)).
  Cycle the main display density in GEM under **Android Auto map** and reconnect
  the phone. The default is stock. The cockpit keeps its own density.
- **Wireless call controls** use the iPhone’s live iAP2 call list on the Virtual Cockpit.
- **Phone reminder** skips the spoken alert for wireless-only CarPlay and Android Auto.
  The visual alert, wired connections and charging tray detection keep their stock behavior.

### Spatial Audio, Dolby Atmos and UpMix

Ported from luka-dev's [mib2q-carplay-rgi](https://github.com/luka-dev/mib2q-carplay-rgi)
(`main` at `5de7216`). It needs an external amplifier (Bang & Olufsen or Bose).

- **Spatial Audio**: Apple Music Spatial Audio tracks play as discrete 5.1. A B&O J525
  with upstream's custom amplifier firmware plays discrete 5.1.2 Dolby Atmos.
- Selected fixes from [MHI2Q-2026-12-19](https://github.com/luka-dev/mib2q-carplay-rgi/releases/tag/MHI2Q-2026-12-19)
  (`d20ac09`) announce the amplifier channel layout before the first buffered track
  and preserve it when CarPlay takes over playback. Stereo UpMix fades the height
  channels over 20 ms and limits synthesized height peaks to 29% of full scale.
- **Natural** is the new default for stereo UpMix. Off, Normal and Intense retain
  their saved numbers. Adaptive rear fill reduces uneven levels on centered sounds.
- The Audio category adds center and bass trims, seat compensation and optional
  volume matching and peak protection for buffered music. GEM reports the current
  input and output channel counts and peak protection activity.
- **Sound processing**: **Sound → Sound effects → Sound processing** keeps separate
  surround and height settings for General, CarPlay 2.0, CarPlay 5.1 and CarPlay 5.1.2.
  Switching between them does not mute the amplifier. **Subwoofer** is unlocked on
  amplifiers that have one.
- **Format badges**: **2.0**, **5.1** or the Dolby Double-D in the Now Playing bar and the
  Entertainment drawer. The Spatial Audio checkbox also shows the Dolby badge on an
  upgraded 5.1.2 system.
- **Audio diagnostics** include the amplifier inventory when available, both upgrade
  marker locations and the buffered stream's format index and output width. The audio
  environment log now saves only the audio settings.

The audio controls are under **CarPlay settings → Audio**. On the
MMI's built-in amplifier they stay greyed out and the sound stays stereo. The installer
detects the amplifier from the car's coding. On an external amplifier it patches the
audio driver `deva-ctrl-qc.so` in place. Both uninstallers verify the live file and
its backup before restoring stock audio, so a newer firmware file stays in place.
The installer rejects incomplete audio packages and rolls back driver, calibration
and policy changes together if activation fails. An `AUDIO=0` build removes a verified
audio installation and leaves the stock audio menus in place.
The built-in amplifier keeps its stock driver. The texts come in 25
languages without changes to `lang_data.zip`. Details and the remaining differences from
upstream are in [`docs/audio/README.md`](../audio/README.md).

### Faster Siri and call audio, CarPlay remembered as the audio source

Also from luka-dev, on every car whatever the amplifier:

- Siri, navigation prompts and call audio start without waiting for the MMI's audio
  route, and a call opens its output and the microphone together. Android Auto is
  unchanged.
- If CarPlay was playing when the car was switched off, the MMI keeps entertainment audio
  for CarPlay at the next start instead of starting the radio. It stays silent until the
  phone connects. Picking another source, or CarPlay stopping while the car stays on,
  makes the radio the remembered source again. Android Auto can use the same audio
  channel without setting the CarPlay restart flag.

### Console button shortcuts

Open **CarPlay settings → Console keys**. Leave **Console Keys Open CarPlay**
on and scroll down to the individual key settings. Each button now has its own assignment.
The defaults preserve the shortcuts from 1.6.

| Button | Default short press | What it does |
| --- | --- | --- |
| MENU | Off | Keeps the Audi menu. A custom assignment applies only while CarPlay is on screen. |
| NAV/MAP | Maps | Opens the app guiding the route or the default navigation app. |
| MEDIA | Now Playing | Opens playback controls for the current track. |
| TEL | Phone | Opens Phone or the active call. |
| RADIO | Now Playing | Opens playback controls for the current track. |

Any button can use **Off**, **CarPlay Home**, **Maps**, **Media App**, **Now Playing** or **Phone**.
Choose **Media App** to open the current player's library. If the player is unknown, the
button opens **Now Playing**. To keep FM/DAB a tap away, set **RADIO Key** to **Off**.

**Hold Key for Car Function** defaults to on. A short press opens the assigned screen on
release. Hold the button for 600 ms to use its Audi function. Turn this option off for
immediate activation on press. BACK keeps its usual function.

### CarPlay apps on favorite buttons

In **Assign app to favorite button**, highlight an app and hold a favorite button from **1 to 8**.
Press the assigned button while CarPlay is connected to open the app. The MMI caches app
names and icons by iPhone. Use **Refresh app list** with the iPhone connected if the list
is empty. Some iPhones require Enhanced Integration to share the app list.

### Guidance preview

**Maneuver preview** adds **Hidden**. It hides distant turns on the Virtual Cockpit
and HUD while route guidance continues. **Straight arrow** remains the default.
**Preview timing** controls when the next turn appears in either mode.

| Preview timing | City | Highway |
| --- | ---: | ---: |
| Early (default) | 1,500 m | 3,000 m |
| Medium | 750 m | 2,000 m |
| Late | 350 m | 1,600 m |

**Always next maneuver** ignores the timing setting. Existing preview choices carry over.

## Changed

- **USB handover.** During wireless CarPlay, the MMI switches automatically to USB only
  for a matching device address or a matching, non-generic phone name. A generic name
  such as *iPhone* alone no longer triggers a switch. Give phones distinct names if they
  share the car.
- **Wireless startup and recovery.** Updated Bluetooth pairing initiated from the MMI,
  reconnect after standby and recovery after a hotspot reset. With **Car Wi-Fi Internet**
  on, automatic connection can wait briefly for the car's SIM or eSIM data connection.
  Selecting the phone manually bypasses that wait.
- **Wireless installation.** The installer checks the unit's AirPlay receiver layout and
  saves a profile for the hook. The smartphone integrator adapter checks the layout at
  runtime. An unsupported layout can still leave the unit with wired CarPlay only.
- **Diagnostics.** Wireless drop reports now include recent hotspot packet and error
  counters. The wireless log warns when the MMI hides the hotspot name.
- **Languages.** All 25 CarPlay settings bundles now include the map, video, wireless
  and console controls. The menu uses English for unsupported languages.
- **Bus.** The jar now keeps the last value of each state command and sends it again to
  every hook that connects (`sendStickyBinary`), so a `dio_manager` restart keeps the
  audio settings.
- **Logs.** The logging mod saves `audio/`: the installer's audio profile, the `AUDIO_*`
  environment of `dio_manager` and hashes of the audio driver and its backup.

## Fixed

- **Cockpit map day/night mode** ([#109](https://github.com/kamgurgul/mib2q-carplay/issues/109)).
  CarPlay now sends the cockpit its own day/night request when the map opens and
  whenever the MMI design changes. Reconnecting clears the previous session's mode.
- **Audiobook pauses during navigation.** The HMI holds media focus through navigation
  speech and gives the player time to resume before releasing audio to the radio.
- **Navigation audio.** The external amplifier path skips the voice boost for directions.
  Wireless CarPlay keeps the patched navigation output at 48 kHz when offering Opus.

- **Cockpit contacts.** Contact labels handle emoji and multilingual names. If several
  displayed entries share a label, name-only dialing no longer picks the first match.
- **Route text.** Shortening a long road name no longer cuts through a UTF-8 character.
- **Parking display.** Parking overlay changes run on the HMI event thread. Late cleanup
  from a disconnect checks for a new CarPlay session before changing the display.
- **Wireless disconnects.** Ending the main video stream releases a blocked screen
  reader without waiting for the phone to send another frame.
- **Startup scripts.** Upgrades recognize the older wireless autostart block in
  `rc.local`. An incomplete or mismatched block stops the update before it can remove
  unrelated startup commands.

## Compatibility and verification

This update includes selected changes from luka-dev's
[MHI2Q-2026-12-13](https://github.com/luka-dev/mib2q-carplay-rgi/releases/tag/MHI2Q-2026-12-13)
(`37b4e89`). It retains this fork's Android Auto integration, AltScreen renderer, audio
processing and hardware MFi authentication. It includes no amplifier firmware or bundled
MFi identity. See the [wireless guide](../wireless/README.md).

The QNX builds, host tests, Java tests, 211 Rust tests and installer checks passed.
Java linkage checks passed against both stock HMI jars. Seven AirPlay detection tests
were skipped because the unpacked firmware images were unavailable. The new shortcuts,
favorite buttons, guidance timing and wireless transitions still need in-car verification.
