# mib2q-carplay 1.7 - changelog

Changes since [1.6](CHANGELOG-1.6.md). The [1.7 release notes](RELEASE_NOTES-1.7.md) cover
installation and upgrading. Host tests pass for every feature below. In-car testing is still pending.

## Highlights

- **Spatial Audio, Dolby Atmos and UpMix** for cars with a Bang & Olufsen or Bose amplifier.
- **Faster Siri and calls** on every car. CarPlay stays the audio source across a restart.
- **Console button shortcuts**: choose the CarPlay screen each button opens.
- **CarPlay apps on favorite buttons 1–8.**
- **Guidance preview**: hide distant turns on the cockpit and HUD, and choose when the next turn appears.
- **Calls on the cockpit phone tab during wireless CarPlay.**
- **Always Dark** for both CarPlay screens and **Android Auto MMI DPI** for the main screen.

## New features

### Spatial Audio, Dolby Atmos and UpMix

For cars with an external amplifier (Bang & Olufsen or Bose). Ported from luka-dev's
[mib2q-carplay-rgi](https://github.com/luka-dev/mib2q-carplay-rgi).

- **Spatial Audio.** Apple Music Spatial Audio tracks play in discrete 5.1. A B&O J525
  with upstream's 5.1.2 amplifier firmware plays discrete 5.1.2 Dolby Atmos through its
  height speakers. The firmware is not included.
- **UpMix.** Stereo apps such as Spotify and YouTube Music play in surround. Choose
  **Natural** (the new default), **Normal**, **Intense** or **Off**.
- **UpMix tuning.** **Center level**, **Bass assist** and **Listening position** (All seats,
  Front left or Front right) fine-tune the stereo UpMix.
- **Volume matching** reduces loud tracks that have no volume metadata. **Peak protection**
  limits peaks between samples. Both are off by default.
- **Sound processing profiles.** **Sound → Sound effects → Sound processing** keeps separate
  surround and height settings for General, CarPlay 2.0, CarPlay 5.1 and CarPlay 5.1.2.
  Switching between them does not mute the amplifier. **Subwoofer** is unlocked on
  amplifiers that have one.
- **Format badges.** **2.0**, **5.1** or the Dolby badge in the Now Playing bar and the
  Entertainment drawer show the current track's format.
- **Audio status in GEM** shows the amplifier mode, the input and output channel counts
  and peak protection activity.

Find the controls under **CarPlay settings → Audio**. The installer detects the amplifier
from the car's coding and sets up audio only for an external amplifier. It keeps a backup
of the audio driver and rolls back if setup fails. Uninstall restores stock audio.
Cars with the MMI's built-in amplifier keep stock stereo sound. Their audio controls are
greyed out with an explanation. Unlike upstream, navigation prompts get no extra voice
boost. All texts are translated into 25 languages. See the [audio guide](../audio/README.md).

### Faster Siri and calls

On every car, whatever the amplifier, Siri, navigation prompts and call audio start sooner
over CarPlay. A call opens the speakers and the microphone together. Android Auto is unchanged.

### CarPlay remembered as the audio source

If CarPlay was playing when the car was switched off, the MMI no longer starts the radio at
the next start. It stays silent until the iPhone connects and CarPlay continues. Choose
another source, or stop CarPlay playback while the car is on, and the radio is remembered
again.

### Console button shortcuts

Open **CarPlay settings → Console keys** and assign a CarPlay screen to each button.
**Console Keys Open CarPlay** turns all assignments on or off. The defaults match 1.6.

| Button | Default | Notes |
| --- | --- | --- |
| MENU | Off | Keeps the Audi menu. An assignment applies only while CarPlay is on screen. |
| NAV/MAP | Maps | Opens the app guiding the route, or the default navigation app. |
| MEDIA | Now Playing | Opens playback controls for the current track. |
| TEL | Phone | Opens Phone or the active call. |
| RADIO | Now Playing | Set to **Off** to keep FM/DAB a press away. |

Each button can use **Off**, **CarPlay Home**, **Maps**, **Media App**, **Now Playing** or
**Phone**. **Media App** opens the current player's library, or Now Playing if the player is
unknown.

**Hold Key for Car Function** is on by default. A short press opens CarPlay and a 600 ms hold
uses the Audi function. Turn it off to open CarPlay as soon as the button is pressed.

### CarPlay apps on favorite buttons

In **CarPlay settings → Assign app to favorite button**, highlight a CarPlay app and hold a
favorite button from 1 to 8. Pressing that button while CarPlay is connected opens the app.
The MMI remembers app names and icons for each iPhone. If the list is empty, connect the
iPhone and select **Refresh app list**. Some iPhones share the app list only with Enhanced
Integration.

### Guidance preview

**CarPlay settings → Route guidance → Maneuver preview** controls distant turns on the
Virtual Cockpit and HUD:

- **Always show next turn** shows the upcoming maneuver at any distance.
- **Straight arrow** (default) shows a straight arrow until the turn gets closer.
- **Hidden** (new) hides guidance until the turn gets closer, while route guidance continues.

**Preview timing** (new) sets when the next turn appears for Straight arrow and Hidden.
Existing choices carry over.

| Preview timing | City | Highway |
| --- | ---: | ---: |
| Early (default) | 1,500 m | 3,000 m |
| Medium | 750 m | 2,000 m |
| Late | 350 m | 1,600 m |

### Calls on the cockpit during wireless CarPlay

In 1.6 the Virtual Cockpit phone tab showed no calls during built-in wireless CarPlay.
It now follows the iPhone's live call list, with the same controls as a wired connection.
This covers incoming calls and calls dialed from recents, favorites or the phone.

### Always Dark

**CarPlay settings → Display and maps → Always Dark** requests dark mode on the main CarPlay
screen and the cockpit map, even during the day. It is off by default, which follows the
MMI's day/night setting. Android Auto keeps its own setting.

### Android Auto MMI DPI

([#105](https://github.com/kamgurgul/mib2q-carplay/issues/105))
**GEM → CarPlay-RGI → Android Auto map → Android Auto MMI DPI** cycles the main screen
density through stock, 100, 120, 140, 160, 180 and 200 DPI. Lower values fit more on the
screen. Reconnect the phone to apply. The default is stock, and the cockpit map keeps its
own density.

### Quieter phone reminder with wireless projection

When only wireless CarPlay or wireless Android Auto is active, the MMI skips the spoken
phone reminder. The visual reminder stays. Wired projection, a phone detected in the
charging tray and a phone connected over both USB and Bluetooth still follow the Audi
reminder settings.

### Installed version at a glance

**CarPlay settings** shows the installed version at the bottom of the menu. In GEM,
**CarPlay-RGI → Installed version, audio and cluster video status** shows it as well.

## Improvements

- **Reorganized CarPlay settings.** Seven categories: Display and maps, Route guidance,
  Wireless connections, Console keys, Audio, Android Auto maps and Cluster map video.
  **Back** returns to the category. Labels are clearer, and all 25 translations cover
  every control. Other languages use English.
- **Reorganized GEM menu.** CarPlay-RGI groups its actions into submenus: Cluster map,
  Route guidance, CarPlay controls, Android Auto map, Cluster video, Map calibration,
  Diagnostics and Installation.
- **USB handover during wireless CarPlay.** The MMI switches to USB only for the same
  iPhone: a matching device address or a matching, distinctive phone name. A second iPhone
  can charge over USB without taking over. A generic name such as *iPhone* no longer
  triggers a switch, so give iPhones that share the car distinct names.
- **Wireless reliability.** Better pairing started from the MMI, reconnect after standby and
  recovery after a hotspot reset.
- **Car Wi-Fi Internet** waits briefly for the car's SIM or eSIM on a cold start before
  connecting automatically. Selecting the phone manually connects at once.
- **Wireless installation adapts to the firmware.** The installer checks the unit's AirPlay
  receiver and records its layout. This allows for firmware differences such as the CN K1004
  receiver. A unit the check does not recognize keeps wired CarPlay.
- **Hidden hotspot warning.** Wireless CarPlay needs the MMI's Wi-Fi name to be visible.
  The wireless log now warns when it is hidden.
- **Diagnostics.** **Save logs** includes the audio setup. Wireless drop reports include
  recent hotspot traffic and error counters.
- **Audio settings are restored** automatically if the CarPlay process restarts.

## Fixes

- **Cockpit map day/night** ([#109](https://github.com/kamgurgul/mib2q-carplay/issues/109)).
  The CarPlay map on the cockpit follows the MMI design from the moment it opens and on
  every change. A reconnect no longer keeps the previous session's mode.
- **Audiobooks and navigation prompts.** When an audiobook pauses for a navigation prompt,
  the MMI no longer switches to the radio before the book resumes.
- **Contacts on the cockpit.** Names with emoji display cleanly: the emoji are left out
  and names in other scripts stay intact. Calling a favorite without a phone number no
  longer dials the wrong person when several favorites share a name.
- **Long road names** on the cockpit no longer end in a broken character.
- **Parking display.** A disconnect that finishes late no longer changes the display of a
  new CarPlay session.
- **Wireless disconnect.** Ending wireless CarPlay no longer leaves the cockpit map video
  waiting for another frame from the phone.
- **Upgrading wireless installs.** Setup recognizes the startup entry of older wireless
  builds. A damaged entry stops the update instead of removing unrelated startup commands.

## Compatibility

1.7 includes selected changes from luka-dev's
[MHI2Q-2026-12-13](https://github.com/luka-dev/mib2q-carplay-rgi/releases/tag/MHI2Q-2026-12-13)
(controls, favorites, guidance and wireless) and the audio work up to
[MHI2Q-2026-12-19](https://github.com/luka-dev/mib2q-carplay-rgi/releases/tag/MHI2Q-2026-12-19).
It keeps this fork's Android Auto integration, cluster map renderer, audio setup and
hardware MFi authentication. It includes no amplifier firmware and no MFi identity.
See the [wireless guide](../wireless/README.md) for supported firmware.

The QNX release build passed, as did the native, installer and menu suites, the Java suites
against the stock HMI and all 211 wireless daemon tests. Seven AirPlay layout tests were
skipped because they need unpacked firmware images. The new features still need in-car testing.
