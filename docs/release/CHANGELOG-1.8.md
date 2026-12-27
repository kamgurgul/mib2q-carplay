# mib2q-carplay 1.8 - changelog

Changes since [1.7](CHANGELOG-1.7.md). The [1.8 release notes](RELEASE_NOTES-1.8.md) cover
installation and upgrading. Host tests pass for every feature below. The cockpit DPI switch has
been tested in a car. In-car testing of the rest is still pending unless noted.

## Highlights

- **Console button shortcuts for Android Auto**, over USB and wireless.
- **Phone assistant on a short press** of the steering-wheel voice key (opt-in).
- **Android Auto cockpit DPI** for larger text on the Virtual Cockpit map.
- **More reliable connections** for wireless CarPlay and USB Android Auto adapters.
- **Android Auto cover art** after a wireless cold start.
- **Experimental 5.1.2 UpMix for Android Auto** in a separate package.

## New features

### Android Auto

- **Console shortcuts** ([#114](https://github.com/kamgurgul/mib2q-carplay/issues/114)) apply to
  wired and wireless Android Auto. Tap NAV/MAP to return to Android Auto and request
  navigation. MEDIA, TEL, RADIO and MENU share the
  [console key settings](../android-auto/overview.md#console-keys) with CarPlay.
- **Assistant on a short press** ([#113](https://github.com/kamgurgul/mib2q-carplay/issues/113))
  is under **GEM → CarPlay-RGI → Android_Auto_controls**. Enable it to start the phone's
  assistant with a tap of the [steering-wheel voice key](../android-auto/overview.md#steering-wheel-voice-key).
  It defaults to OFF and leaves long presses and the Siri setting unchanged.
- **Android Auto cockpit DPI** ([#117](https://github.com/kamgurgul/mib2q-carplay/pull/117) by
  @mkx173) under **Android_Auto_map** raises the [cockpit map density](../android-auto/overview.md#cockpit-dpi)
  from stock (125) to 140, 160, 180 and 200 for larger text. **Android Auto MMI DPI** still
  sets the main screen. The status page shows both.

### Experimental Android Auto audio

The standard package keeps stereo playback. The separate `-aa-output8` package adds
**5.1.2 UpMix over USB** for P5152 units with an upgraded B&O J525 amplifier. The head unit
creates eight channels from the phone's stereo audio. In-car testing confirmed eight-channel
writes and normal-sounding playback. Speaker assignments still need verification. See
[installation and testing](../android-auto/spatial-audio.md#experimental-wired-512-output).

- **UpMix** defaults to ON. Switch it OFF for stereo playback without reinstalling. If the
  renderer misses a deadline, playback falls back to stereo with the same delay.
- **Audio measurements** default to OFF. Enable them to compare loudness, peaks, frequency
  bands and channel correlation in stereo and UpMix. The meter logs statistics without
  saving audio.
- **The installer** verifies the receiver, driver, calibration and original backups before
  enabling 5.1.2 output. Reinstalling the standard 1.8 package removes the Android Auto
  driver changes.

### Green Engineering Menu

- **Save logs to SD (+ verbose on)** now sits directly below status on the main
  **CarPlay-RGI** page.
- **Android_Auto_audio** groups the audio probe with the new UpMix and measurement switches,
  which need the `-aa-output8` package. The status page shows which settings will apply on
  the next USB connection.

## Fixes

- **Wireless CarPlay: an iPhone could join the MMI hotspot without CarPlay appearing.** If
  startup fails and the MMI cannot find the same saved iPhone over Wi-Fi, it now retries once
  over the existing Bluetooth link. The phone can stay on Wi-Fi. See
  [checking a reconnect](../wireless/README.md#check-a-reconnect).
- **USB Android Auto adapters: the phone kept trying the car instead**
  ([#116](https://github.com/kamgurgul/mib2q-carplay/pull/116) by @mkx173). With **Wireless
  Android Auto** OFF in CarPlay settings, the car no longer advertises the Android Auto
  Wireless service over Bluetooth. Phones that saw it connected to an adapter (AAWireless and
  similar) only after the car was removed from Android Auto. Restart the MMI after changing
  the setting, then pair the phone again. See [wireless](../wireless/README.md#install-settings-removal).
- **Android Auto cover art on the Virtual Cockpit** could be missing after a cold start until
  the phone connected over USB ([#115](https://github.com/kamgurgul/mib2q-carplay/issues/115)).
  The MMI now announces Android Auto as the media source even when startup skips the
  activation step. If the cluster service starts late, the MMI resends the current track and
  artwork while Android Auto has audio focus.

## Documentation

- The [installation guide](../../README.md#install) is rewritten
  ([#121](https://github.com/kamgurgul/mib2q-carplay/issues/121)): which file to download,
  merging `mod/` with M.I.B.'s own folder, installer messages, updating and uninstalling. It
  names firmware that got stuck on the boot logo with an earlier release.

## For developers

- `AA_ROUTE_LAB=6` and `AA_ROUTE_LAB=8` build diagnostic packages (`-aa-route6`,
  `-aa-route8`) that simulate 5.1 and 5.1.2 processing while playback stays stereo. The
  simulation uses four periods of buffering to accommodate larger writes on P5152 and reports
  delay, missed deadlines and discarded results. See
  [measuring timing](../android-auto/spatial-audio.md#measure-timing-at-the-gal-writer).
