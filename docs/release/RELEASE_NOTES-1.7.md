# mib2q-carplay 1.7

**Spatial Audio and UpMix come to cars with a Bang & Olufsen or Bose amplifier.** Siri and
calls start faster on every car. You can choose the CarPlay screen each console button
opens, launch iPhone apps from favorite buttons 1–8 and decide when turns appear on the
cockpit and HUD.

## Spatial Audio, Dolby Atmos and UpMix

With an external amplifier (Bang & Olufsen or Bose), Apple Music Spatial Audio plays in
discrete 5.1, and stereo apps such as Spotify play in surround through UpMix. A B&O J525
with upstream's 5.1.2 amplifier firmware also plays Dolby Atmos through its height speakers.
The firmware is not included.

- Open **CarPlay settings → Audio**. **Natural** is the new default UpMix preset. If you liked
  the previous default, select **Intense**. **Normal** and **Off** are also available.
- **Center level**, **Bass assist** and **Listening position** fine-tune the stereo UpMix.
  Start with both trims at 0 and **All seats**.
- **Volume matching** and **Peak protection** are off by default. Turn them on to even out
  loud tracks and limit peaks in buffered music.
- **Sound → Sound effects → Sound processing** keeps separate surround and height settings
  for radio and media, CarPlay stereo, 5.1 and 5.1.2.
- The Now Playing bar shows **2.0**, **5.1** or the Dolby badge for the current track.
- Reconnect the iPhone after changing **Spatial Audio**.

On an upgraded J525, GEM's status page shows `AUDIO_AMP_MODE=external_512` and `output=8ch`
during playback. See [Checking a unit](https://github.com/kamgurgul/mib2q-carplay/blob/master/docs/audio/README.md#checking-a-unit).

The installer detects the amplifier and sets up audio only for an external one. Uninstall
restores stock audio. Cars with the MMI's built-in amplifier keep stock stereo sound, and
the audio controls stay greyed out.

## Faster Siri and calls

On every car, Siri, navigation prompts and calls start sooner over CarPlay. If CarPlay was
playing when you switched the car off, the MMI no longer starts the radio at the next start.
It waits for the iPhone and CarPlay continues. Choose another source and the radio is
remembered again.

## Console button shortcuts

Open **CarPlay settings → Console keys** to choose what each button opens.

| Button | Default |
| --- | --- |
| MENU | Off (Audi menu) |
| NAV/MAP | Maps |
| MEDIA | Now Playing |
| TEL | Phone |
| RADIO | Now Playing |

Other choices are **CarPlay Home** and **Media App**, which opens your player's library.
Set **RADIO Key** to **Off** to keep FM/DAB a press away. A short press opens CarPlay. Hold
for 600 ms to use the Audi function, or turn off **Hold Key for Car Function** to open
CarPlay as soon as you press.

## CarPlay apps on favorite buttons

In **CarPlay settings → Assign app to favorite button**, highlight an app and hold a favorite
button from 1 to 8. If no apps appear, connect the iPhone and select **Refresh app list**.
Some iPhones share their app list only with Enhanced Integration.

## Guidance preview

Under **CarPlay settings → Route guidance**, set **Maneuver preview** to **Hidden** to keep
distant turns off the cockpit and HUD, or to **Straight arrow** to show an arrow until you get
closer. **Preview timing** (**Early**, **Medium** or **Late**) chooses when the next turn appears.

## Also new

- **Wireless CarPlay calls on the cockpit.** The Virtual Cockpit phone tab now shows calls
  during built-in wireless CarPlay.
- **Always Dark** under **CarPlay settings → Display and maps** keeps both CarPlay screens
  in dark mode.
- **Android Auto MMI DPI** ([#105](https://github.com/kamgurgul/mib2q-carplay/issues/105)):
  **GEM → CarPlay-RGI → Android Auto map** cycles the main screen density from stock to
  100–200 DPI. Reconnect the phone to apply.
- **Quieter phone reminder.** With only wireless CarPlay or Android Auto active, the MMI
  shows the phone reminder without the spoken alert.
- **Reorganized menus.** CarPlay settings has seven categories, complete in 25 languages,
  and shows the installed version at the bottom. The GEM menu has submenus.

## Changes and fixes

- **USB handover.** During wireless CarPlay, the MMI switches to USB only for the same
  iPhone, recognized by its device address or a distinctive name. Give iPhones that share
  the car distinct names. A second iPhone can now charge without taking over.
- **Wireless.** More reliable reconnects after standby and hotspot resets. **Car Wi-Fi
  Internet** waits briefly for the car's SIM on a cold start.
- **Cockpit map day/night** ([#109](https://github.com/kamgurgul/mib2q-carplay/issues/109))
  follows the MMI from the moment the map opens.
- An audiobook paused by a navigation prompt resumes instead of handing over to the radio.
- Contact names with emoji and long road names display cleanly on the cockpit.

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
3. Wait for `DONE. mib2q-carplay 1.7 installed.` and reboot the head unit.

The new features pass the host tests. In-car testing is still pending, so please report
what works and what doesn't. See the [full 1.7 changelog](https://github.com/kamgurgul/mib2q-carplay/blob/master/docs/release/CHANGELOG-1.7.md)
for details, preview distances and compatibility.
