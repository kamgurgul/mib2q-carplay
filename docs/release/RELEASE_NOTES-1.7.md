# mib2q-carplay 1.7

**Unreleased.** You can now assign a CarPlay screen to each console button, launch
iPhone apps from favorite buttons 1–8 and choose when turns appear on the cockpit and HUD.
Cars with a Bang & Olufsen or Bose amplifier get Spatial Audio and UpMix.

**Connection Manager → Options → CarPlay settings** shows the installed version at the
bottom of the menu. In GEM, open **CarPlay-RGI → Installed version, audio and cluster video status**.

The MMI skips the spoken phone reminder when only wireless CarPlay or Android Auto
is active. The visual reminder stays unchanged. Wired projection, a phone detected
in the charging tray and a phone connected by both USB and Bluetooth still follow
the Audi reminder settings.

## Spatial Audio and UpMix

With an external amplifier (Bang & Olufsen or Bose), Apple Music Spatial Audio plays in
5.1. A B&O J525 with the 5.1.2 upgrade supports discrete height channels.
In GEM, look for `AUDIO_AMP_MODE=external_512` and `output=8ch` during playback.
The input changes with the track. Reconnect the iPhone after changing **Spatial Audio**.

On upgraded J525 systems, try an Atmos track first after connecting. The MMI now
announces all eight channels before playback starts. During stereo UpMix, switching
height on or off fades only the two height channels. A lower peak limit leaves
more headroom for synthesized height when MMI 3D is set to High.

Open **CarPlay settings → Audio** to try **Natural**, the new default UpMix preset.
Existing saved values keep their meaning. If you previously used the old default
without a saved file, select **Intense** to restore that preset. **Off** and
**Normal** remain available. Center level, bass assist and listening position
apply to stereo UpMix. Start at 0 for both trims and All seats for balance.
For a driver on the left, compare Front left with All seats at the same volume.

**Volume matching** and **Peak protection** start off. The first reduces loud
buffered music when volume metadata is missing. The second uses a four-times
interpolated estimate of peaks between samples. Both can affect buffered 5.1
and 5.1.2 tracks. **Sound → Sound effects → Sound processing** keeps separate
settings for radio and media, stereo CarPlay, 5.1 and 5.1.2.

Peak protection now checks both sides of a transient, including peaks that
cross an audio buffer boundary. When a new track has no loudness metadata,
SoundCheck eases back to unity gain over 20 ms. GEM refreshes audio settings
even while playback is idle. Reopen the status page to see the latest values.

On a B&O J525 with the separate 5.1.2 upgrade, the Dolby badge beside **Spatial Audio**
indicates that the MMI is configured for eight channels. The badge in Now Playing
shows the current track format. See [Checking a unit](https://github.com/kamgurgul/mib2q-carplay/blob/master/docs/audio/README.md#checking-a-unit)
for the amplifier and playback checks.

The installer checks the amplifier. For an external amplifier it patches the audio
driver and saves a backup. Uninstall verifies both files before restoring the backup
and leaves newer firmware files in place. Cars with the MMI's built-in amplifier
keep stereo sound and the stock driver. The audio controls are greyed out.

## Faster Siri and calls, CarPlay remembered

On every car, Siri, navigation prompts and calls start sooner over CarPlay.

If CarPlay was playing when you switched the car off, the MMI no longer starts the radio
at the next start. It stays silent until the iPhone connects and CarPlay continues. Pick
another source, or let CarPlay stop playing while the car is on, and the radio is
remembered again. Using Android Auto does not set the CarPlay restart flag.

## Console button shortcuts

Open **CarPlay settings → Console keys**. **Console Keys Open CarPlay** enables all assignments.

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

- **GEM → CarPlay-RGI → Android Auto map → Android Auto MMI DPI** cycles through
  stock, 100, 120, 140, 160, 180 and 200 DPI. Lower values fit more on the main screen.
  Reconnect Android Auto to apply the change. The cockpit map keeps its own density.
- **CarPlay settings → Display and maps → Always Dark** requests night
  mode on both CarPlay displays. Turn it off to follow the MMI again.
- Built-in wireless CarPlay now sends live call states to the cockpit phone tab.
- Navigation prompts keep CarPlay audio focus while an audiobook pauses. On external
  amplifiers the prompts bypass the extra voice boost and may sound quieter.

- In **Assign app to favorite button**, highlight an app and hold a button from **1 to 8**.
  If no apps appear, connect the iPhone and select **Refresh app list**. Check that
  the iPhone allows Enhanced Integration.
- Under **Route guidance**, set **Maneuver preview** to **Hidden** to hide distant turns
  or **Straight arrow** to show an arrow until you get closer. **Preview timing** lets
  you choose **Early**, **Medium** or **Late** for either mode.
- **Map cards during guidance → Use map settings** follows your turn card and arrival
  time preferences. **Hidden** hides both while the cluster shows a guidance arrow.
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
