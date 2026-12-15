# mib2q-carplay 1.7 - changelog

**Unreleased.** Changes since [1.6](CHANGELOG-1.6.md). See the [1.7 release notes](RELEASE_NOTES-1.7.md)
for setup and upgrade guidance. In-car testing is pending.

## Added

### Console button shortcuts

Open **Connection Manager → Options → CarPlay settings**. Leave **Console Keys Open CarPlay**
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

In **Assign App to Favorite**, highlight an app and hold a favorite button from **1 to 8**.
Press the assigned button while CarPlay is connected to open the app. The MMI caches app
names and icons by iPhone. Use **Refresh app list** with the iPhone connected if the list
is empty. Some iPhones require Enhanced Integration to share the app list.

### Guidance preview

**Guidance Maneuver Preview** adds **Hidden**. It hides distant turns on the Virtual Cockpit
and HUD while route guidance continues. **Follow road when far** remains the default.
**Preview Timing** controls when the next turn appears in either mode.

| Preview Timing | City | Highway |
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
- **Languages.** CarPlay settings now have 25 language bundles, up from 14. Missing
  translations for fork-specific settings fall back to English.

## Fixed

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
