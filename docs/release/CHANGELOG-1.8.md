# mib2q-carplay 1.8 - changelog

**Unreleased.** Changes since [1.7](CHANGELOG-1.7.md).
See the [release notes](RELEASE_NOTES-1.8.md) for installation, testing and recovery.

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

- **Turn card:** with route guidance off, the cluster map showed the phone's
  turn card even with **Turn card** OFF in CarPlay settings. Android Auto now
  follows that setting too.
- **Sport layout:** the phone's turn card no longer appears in the Sport small
  window, where the centre dial cut it off. It goes away as soon as you switch
  to Sport and comes back in the other views.
- **Sport layout:** the safe area is 150 px wider on both sides. The Google
  Maps logo, which the centre dial cut in half, now sits fully behind the dial.
  The car arrow and the ETA pill stay where they were.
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
