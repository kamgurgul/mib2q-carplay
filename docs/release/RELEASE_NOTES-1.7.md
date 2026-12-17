# mib2q-carplay 1.7

**Unreleased.** You can now assign a CarPlay screen to each console button, launch
iPhone apps from favorite buttons 1–8 and choose when turns appear on the cockpit and HUD.
Cars with a Bang & Olufsen or Bose amplifier get Spatial Audio and UpMix.

## Spatial Audio and UpMix

With an external amplifier (Bang & Olufsen or Bose), Apple Music Spatial Audio plays in
5.1. Stereo apps can be upmixed: open **Connection Manager → Options → CarPlay settings**
and set **UpMix** to **Off**, **Normal** or **Intense** (default). **Sound → Sound effects →
Sound processing** keeps separate settings for radio and media, CarPlay stereo and CarPlay 5.1.
Reconnect the iPhone after changing **Spatial Audio**.

On a B&O J525 with the separate 5.1.2 upgrade, the Dolby badge beside **Spatial Audio**
indicates that the MMI is configured for eight channels. The badge in Now Playing
shows the current track format. See [Checking a unit](https://github.com/kamgurgul/mib2q-carplay/blob/master/docs/audio/README.md#checking-a-unit)
for the amplifier and playback checks.

The installer checks the amplifier. For an external amplifier it patches the audio
driver and saves a backup. Uninstall verifies both files before restoring the backup
and leaves newer firmware files in place. Cars with the MMI's built-in amplifier
keep stereo sound and the stock driver. The two settings are greyed out.

## Faster Siri and calls, CarPlay remembered

On every car, Siri, navigation prompts and calls start sooner over CarPlay.

If CarPlay was playing when you switched the car off, the MMI no longer starts the radio
at the next start. It stays silent until the iPhone connects and CarPlay continues. Pick
another source, or let CarPlay stop playing while the car is on, and the radio is
remembered again. Using Android Auto does not set the CarPlay restart flag.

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

- **Connection Manager → Options → CarPlay settings → Always Dark** requests night
  mode on both CarPlay displays. Turn it off to follow the MMI again.
- Built-in wireless CarPlay now sends live call states to the cockpit phone tab.
- Navigation prompts keep CarPlay audio focus while an audiobook pauses. On external
  amplifiers the prompts bypass the extra voice boost and may sound quieter.

- In **Assign App to Favorite**, highlight an app and hold a button from **1 to 8**.
  If no apps appear, connect the iPhone and select **Refresh app list**. Check that
  the iPhone allows Enhanced Integration.
- Set **Guidance Maneuver Preview** to **Hidden** to hide distant turns. **Preview Timing**
  lets you choose **Early**, **Medium** or **Late** for Hidden and Follow road modes.
- When wireless CarPlay is active, USB takeover requires a matching address or a
  matching, non-generic phone name. Use distinct names for iPhones that share the car.
- Wireless startup, hotspot recovery and disconnect diagnostics have been updated.
  Hardware MFi authentication is unchanged.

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
