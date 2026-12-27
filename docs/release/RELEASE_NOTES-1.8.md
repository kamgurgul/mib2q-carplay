# mib2q-carplay 1.8

**Unreleased.** In **GEM → CarPlay-RGI**, **Save logs to SD (+ verbose on)**
now sits directly below status. It saves the numbered capture and enables
verbose logging. The Android Auto audio logs contain statistics, never PCM.

## Choose a package

| ZIP suffix | Android Auto media |
| --- | --- |
| `1.8.zip` | Standard stereo playback. Use this build for normal use and recovery. |
| `1.8-aa-route6.zip` or `1.8-aa-route8.zip` | Stereo playback with an optional 5.1 or 5.1.2 timing simulation. |
| `1.8-aa-output8.zip` | Experimental wired 5.1.2 UpMix for the verified P5152 and upgraded B&O J525 combination. |

All variants show 1.8 in the MMI. Spotify still sends stereo. The output
trial synthesizes eight channels in the head unit. Native surround from the
phone remains unverified.

## Install the menu and package

1. Copy both `carplay/` and `mod/` from the same package's `SD-CARD/` folder to
   the M.I.B. card root. Merge `mod/` with M.I.B.'s own `mod/` folder and
   replace files with the same name.
2. Disconnect the phone and run the script under **GEM → M.I.B. → Advanced
   Settings**: `run_custom_script`, or `run_individual_script` in M.I.B. 3.7.1
   and older.
3. Wait for `DONE. mib2q-carplay 1.8 installed.` and reboot the MMI.

The GEM update action alone leaves the old menu in place. The
[installation guide](https://github.com/kamgurgul/mib2q-carplay#install) covers
supported firmware, Bluetooth pairings and installer messages. Read it before a
first install or an update from 1.5 or older.

## Check wireless CarPlay reconnect

With the car parked and USB unplugged, let a saved iPhone connect to the
MMI hotspot. If CarPlay does not appear, leave Wi-Fi and Bluetooth on.
The MMI can retry once over the existing Bluetooth link after a failed
start, even if the iPhone stays on Wi-Fi. If it still stalls, use **GEM →
CarPlay-RGI → Save logs to SD (+ verbose on)** before reconnecting manually.
The retry appears in `tmp/carplay_wireless.log` as
`failed probe after stalled start`.

## Check the Android Auto voice key

For [#113](https://github.com/kamgurgul/mib2q-carplay/issues/113), park the car
and connect Android Auto. With the default setting, tap the steering-wheel
voice key to check Audi voice control. End the session, then enable **GEM →
CarPlay-RGI → Android_Auto_controls → Assistant on short voice-key press ON / OFF**.
Tap once and check that the phone assistant hears and answers a spoken request.
Check that another tap while listening cancels the session and that holding
the key still works. Switch it off to restore Audi voice control for taps.

## Check Android Auto console keys

For [#114](https://github.com/kamgurgul/mib2q-carplay/issues/114), park the car,
connect Android Auto and open an Audi screen. Tap NAV/MAP. Check that Android Auto
returns to the MMI and opens navigation. Check MEDIA, TEL and RADIO separately.
With the default settings, holding NAV/MAP for 600 ms opens Audi navigation.
Adjust shortcuts in **CarPlay settings → Console keys**. If the wrong app opens,
save verbose logs and note which key you pressed and whether Android Auto was
already on screen.

## Check wireless Android Auto cover art

For [#115](https://github.com/kamgurgul/mib2q-carplay/issues/115), leave USB
unplugged from a cold start. With the car parked, connect wirelessly, open
the Virtual Cockpit media tab and play two tracks with different covers.
Check that the first cover appears and changes with the track. If either
cover is missing, save logs before plugging in USB or rebooting.

## Experimental output

**Speaker validation is pending.** The output package changes the GAL media
driver configuration on the unit. The first in-car playback test succeeded.
Speaker order and focus recovery still need verification. Keep the matching
standard build available before testing. Older installers may reject the new
driver receipt.

- Requires an existing managed external 5.1.2 installation, original backups,
  matching calibration, model, receiver and driver, and the Android Auto
  cluster map enabled. The installer refuses an unrecognized combination.
- The package opts into Natural UpMix automatically on a supported USB session.
  Turning off the audio probe does not turn off output. The additional
  buffering and DSP delay total 4,096 frames (85.33 ms at 48 kHz).
- With the car parked and volume low, check music, pause, seek, navigation
  interruptions and reconnect. Stop if playback is silent, distorted or loses
  focus. Save logs from the main CarPlay-RGI page. In `tmp/aa_cluster_hook.log`,
  check `audio.output` for `opened` and increasing `wet_frames`. Check
  `refused`, `rollback`, `errors`, `dry_frames` and `gaps` for problems.
  Accepted frames alone cannot establish which speakers played.
- To remove the experimental driver changes, install both folders from the
  matching standard 1.8 package with **Run Custom Script**, then reboot. This
  restores the CarPlay-only driver profile and replaces the experimental hook.

## Compare stereo and UpMix

The `-aa-output8` package adds two independent controls under **GEM →
CarPlay-RGI → Android_Auto_audio**. **Wired Android Auto UpMix** defaults to
ON. Switching it OFF leaves GAL playing stereo with the installed driver.
**Audio measurements** defaults to OFF. The main status page shows the
saved settings. Changes take effect on the next USB connection.

1. Park, keep the Android Auto cluster map ON and leave the audio probe OFF.
   Enable **Audio measurements** and switch **Wired Android Auto UpMix** OFF.
2. Connect over USB and play a familiar 30–60 second passage. Disconnect and
   select **Save logs to SD** on the main CarPlay-RGI page before rebooting.
3. Switch UpMix ON, reconnect and replay the same passage. Keep the volume,
   EQ and normalization settings unchanged. Disconnect and save logs again.
4. Switch measurements OFF and reconnect for everyday use.

Each numbered capture includes `tmp/aa_cluster_hook.log`. Compare the
[`audio.measure` readings](../android-auto/spatial-audio.md#measure-wired-playback)
for loudness, peaks and channel balance. These measure the digital signal
before the amplifier. Physical speaker levels require a microphone.

## Timing diagnostics

With either route package, enable the Android Auto cluster map and **Android
Auto audio probe** before connecting over USB. Play Spotify, the channel test
and Spotify again. Pause, seek, resume, disconnect and save logs. Check
`tmp/aa_cluster_hook.log` for increasing `audio.route` writes and
`audio.playout shadow` with `delay_frames=4096`, `lead_periods=4` and increasing
`ready`. Look for fallback, stale results, drops and write errors. The delay
is simulated in these packages. Turn off the probe and reconnect after testing.
