# mib2q-carplay 1.8 - changelog

**Unreleased.** Changes since [1.7](CHANGELOG-1.7.md).
See the [release notes](RELEASE_NOTES-1.8.md) for installation, testing and recovery.

## Wireless CarPlay

- **An iPhone could join the MMI hotspot without CarPlay appearing.** If
  startup fails and the MMI cannot find the same saved iPhone over Wi-Fi,
  it now retries once over the existing Bluetooth link. The phone can stay
  on Wi-Fi. In-car confirmation is pending.

## Android Auto

- **Assistant on a short press** is available under **GEM → CarPlay-RGI →
  Android_Auto_controls**. Enable it to start the phone assistant with a tap
  of the steering-wheel voice key. It defaults to OFF and leaves long presses
  and the Siri setting unchanged. In-car confirmation is pending for
  [#113](https://github.com/kamgurgul/mib2q-carplay/issues/113).

- **Console shortcuts** now apply to wired and wireless Android Auto. Tap NAV/MAP
  to return to Android Auto and request navigation. MEDIA, TEL, RADIO and MENU
  share the [console key settings](../android-auto/overview.md#console-keys)
  with CarPlay. Host tests pass. In-car confirmation is pending for
  [#114](https://github.com/kamgurgul/mib2q-carplay/issues/114).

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

## Green Engineering Menu

- **Save logs to SD (+ verbose on)** now sits directly below status on the
  main **CarPlay-RGI** page.
- **Android_Auto_audio** groups the existing audio probe with the new UpMix
  and measurement switches. The two new switches work independently in
  `-aa-output8`. The status page shows which settings will apply on the next
  USB connection.
- **Android Auto cockpit DPI** under **Android_Auto_map** raises the cockpit
  map density from stock (125) to 140, 160, 180 and 200 for larger text.
  **Android Auto MMI DPI** still sets the main screen. The status page shows both.

## Timing diagnostics

- The `-aa-route6` and `-aa-route8` packages simulate 5.1 and 5.1.2 processing
  while playback stays stereo. The simulation uses four periods of buffering
  to accommodate larger writes on P5152 and reports delay, missed deadlines
  and discarded results.

## Wireless Android Auto

- With **Wireless Android Auto** OFF in CarPlay settings, the car no longer
  advertises the Android Auto Wireless service over Bluetooth. Phones that
  saw it kept trying the car directly instead of a USB Android Auto adapter
  (AAWireless and similar) and connected only after the car was removed from
  Android Auto. Restart the MMI after changing the setting, then pair the
  phone again. See [wireless](../wireless/README.md).
