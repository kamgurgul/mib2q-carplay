# mib2q-carplay 1.8 - changelog

**Unreleased.** Changes since [1.7](CHANGELOG-1.7.md).
See the [release notes](RELEASE_NOTES-1.8.md) for installation, testing and recovery.

## Wireless CarPlay

- **An iPhone could join the MMI hotspot without CarPlay appearing.** If
  startup fails and the MMI cannot find the same saved iPhone over Wi-Fi,
  it now retries once over the existing Bluetooth link. The phone can stay
  on Wi-Fi. In-car confirmation is pending.

## Wireless Android Auto

- **Virtual Cockpit cover art** could be missing after a cold start until
  the phone connected over USB. The MMI now announces Android Auto as the
  media source even when startup skips the activation step. If the cluster
  service starts late, the MMI resends the current track and artwork while
  Android Auto has audio focus. Host tests pass. In-car confirmation is
  pending for [#115](https://github.com/kamgurgul/mib2q-carplay/issues/115).

## Android Auto audio

The standard package keeps stereo playback. The experimental `-aa-output8`
package adds **5.1.2 UpMix over USB** for P5152 units with an upgraded B&O
J525 amplifier. The head unit creates eight channels from the phone’s stereo
audio. In-car testing confirmed eight-channel writes. Speaker assignments
still need verification.

- **UpMix** defaults to ON. Switch it OFF for stereo playback without
  reinstalling. If the renderer misses a deadline, playback falls back to
  stereo with the same delay.
- **Audio measurements** default to OFF. Enable them to compare loudness,
  peaks, frequency bands and channel correlation in stereo and UpMix.
  The meter logs statistics without saving audio.
- **The installer** verifies the receiver, driver, calibration and original
  backups before enabling 5.1.2 output. Reinstalling the standard 1.8
  package removes the Android Auto driver changes.

## Android Auto cockpit

- **Turn card** in CarPlay settings is now a list and also applies to Android
  Auto, from the next phone connection:
  - **Off** never shows the phone's turn card. Until now Android Auto ignored
    this and showed the card whenever route guidance was off.
  - **Automatic** (default) hides the Android Auto card while the car shows its
    own arrows, and in the Sport small window, where the centre dial covers
    part of it. It comes back when you switch to another view.
  - **Always** shows the phone's card in every view, next to the car's arrow.
    It replaces the file `aa_cluster.turncard_off`, which still works.
- **Android Auto Sport view: wide safe area** in GEM (**Android_Auto_map**, OFF
  by default) hides the Google Maps logo, which the centre dial cuts in half,
  behind the dial. The car arrow and the ETA pill stay where they are.
- **View switches:** the phone gets the new layout within about 80 ms of a
  view switch instead of up to 300 ms or more, so the old layout hardly shows.

## Green Engineering Menu

- **Save logs to SD (+ verbose on)** now sits directly below status on the
  main **CarPlay-RGI** page.
- **Android_Auto_audio** groups the existing audio probe with the new UpMix
  and measurement switches. The two new switches work independently in
  `-aa-output8`. The status page shows which settings will apply on the next
  USB connection.

## Timing diagnostics

- The `-aa-route6` and `-aa-route8` packages simulate 5.1 and 5.1.2 processing
  while playback stays stereo. The simulation uses four periods of buffering
  to accommodate larger writes on P5152 and reports delay, missed deadlines
  and discarded results.
