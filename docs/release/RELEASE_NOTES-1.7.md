# mib2q-carplay 1.7

**Unreleased.** You can now assign a CarPlay screen to each console button, launch
iPhone apps from favorite buttons 1–8 and choose when turns appear on the cockpit and HUD.

## Console button shortcuts

Open **Connection Manager → Options → CarPlay settings** and scroll to the individual
key settings. **Console Keys Open CarPlay** enables all assignments.

| Button | Default |
| --- | --- |
| MENU | Off (Audi menu) |
| NAV/MAP | Maps |
| MEDIA | Now Playing |
| TEL | Phone |
| RADIO | Now Playing |

For example, set **MEDIA Key** to **Media App** to open your player's library and
**RADIO Key** to **Off** to keep FM/DAB available. You can also assign **CarPlay Home**.
MENU shortcuts work only when CarPlay is on screen.

With **Hold Key for Car Function** on by default, tap and release for CarPlay or hold
for 600 ms for the Audi function. Turn it off to open CarPlay as soon as you press.

## Other changes

- In **Assign App to Favorite**, highlight an app and hold a button from **1 to 8**.
  If no apps appear, connect the iPhone and select **Refresh app list**. Check that
  the iPhone allows Enhanced Integration.
- Set **Guidance Maneuver Preview** to **Hidden** to hide distant turns. **Preview Timing**
  lets you choose **Early**, **Medium** or **Late** for Hidden and Follow road modes.
- When wireless CarPlay is active, USB takeover requires a matching address or a
  matching, non-generic phone name. Use distinct names for iPhones that share the car.
- Wireless startup, hotspot recovery and disconnect diagnostics have been updated.
  The existing audio setup and hardware MFi authentication are unchanged.

## Install or update

> [!WARNING]
> Setup modifies system files. Back up the head unit and install while parked. The first
> wireless installation clears saved CarPlay devices and Bluetooth pairings by default.
> To keep them, put an empty file named `keep_pairings` in the SD card's `carplay/`
> folder before running setup. Uninstall cannot recover cleared pairings.

1. Copy both `carplay/` and `mod/` from the package's `SD-CARD/` folder to the root of
   the M.I.B. card.
2. Disconnect the phone. Run **Green Engineering Menu → M.I.B. → Advanced Settings →
   Run Custom Script** to update the program and the CarPlay-RGI menu together.
3. Check the installer messages for wireless support. Wait for
   `DONE. mib2q-carplay 1.7 installed.` and reboot the head unit.

In-car validation is pending. See the [full 1.7 changelog](https://github.com/kamgurgul/mib2q-carplay/blob/master/docs/release/CHANGELOG-1.7.md)
for preview distances, compatibility and test coverage.
