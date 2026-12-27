# mib2q-carplay 1.8

**The console buttons and the voice key now work with Android Auto too.** Open navigation,
music or the phone in Android Auto with one press, start the phone's assistant from the
steering wheel and make the text on the cockpit map larger. This release also targets missing
Android Auto cover art and wireless CarPlay connections that stall at startup.

## Console buttons for Android Auto

Press NAV/MAP on any Audi screen to return to Android Auto and open navigation. The shortcuts
work over USB and wirelessly.

| Button | Opens by default |
| --- | --- |
| NAV/MAP | Navigation app |
| MEDIA | Media app |
| TEL | Phone |
| RADIO | Radio in Android Auto |
| MENU | Off (Audi menu) |

Change them in **CarPlay settings → Console keys**. CarPlay and Android Auto share the same
assignments. Select **Media App** for RADIO to open your player, or **Off** to keep a button's
Audi function. Holding a button for 600 ms still opens the Audi function.

## Phone assistant on a short press

Tap the steering-wheel voice key to talk to the assistant on your Android phone. Turn it on in
**GEM → CarPlay-RGI → Android_Auto_controls → Assistant on short voice-key press**. It works
right away, without reconnecting.

It's off by default, so a tap keeps starting Audi voice control. Holding the key starts the
phone's assistant either way. Siri in CarPlay has its own switch.

## Larger text on the cockpit map

**GEM → CarPlay-RGI → Android_Auto_map → Android Auto cockpit DPI** enlarges the text, turn
cards and controls on the Virtual Cockpit. Each press moves one step, from stock (125) to 140,
160, 180 and 200. Less of the map fits at higher values. Reconnect the phone to apply.
**Android Auto MMI DPI** still sets the main screen separately.

## More reliable connections

- **Wireless CarPlay.** If the iPhone joins the car's hotspot but CarPlay doesn't appear, the
  MMI now tries once more over Bluetooth, even while the phone stays on Wi-Fi.
- **Android Auto adapters.** With **Wireless Android Auto** off in CarPlay settings, the car no
  longer offers its own wireless connection. Phones could keep trying it instead of an
  AAWireless, Ottocast or similar adapter. After changing the setting, restart the MMI and pair
  the phone with the car again.
- **Android Auto cover art** ([#115](https://github.com/kamgurgul/mib2q-carplay/issues/115)).
  Covers should now appear on the cockpit after a cold start with wireless Android Auto,
  without plugging in the cable first.

## Experimental: 5.1.2 UpMix for Android Auto

A separate package, `mib2q-carplay-1.8-aa-output8.zip`, plays stereo music from Android Auto
through all channels of an upgraded Bang & Olufsen system, including the height speakers. It
works over USB only and needs `MHI2Q_ER_AUG22_P5152`, a B&O J525 with the 5.1.2 amplifier
firmware and CarPlay 5.1.2 audio already installed by this project.

- Switch between UpMix and stereo in **GEM → CarPlay-RGI → Android_Auto_audio**.
- **Audio measurements** compares loudness and channel levels of the two. It never records audio.
- Playback sounded normal in the test car. Which speaker plays each channel is not verified yet.

Read the [setup guide](https://github.com/kamgurgul/mib2q-carplay/blob/master/docs/android-auto/spatial-audio.md#install-and-remove-the-output-package)
first. For every other car, use the standard package. It keeps Android Auto in stereo.

## Also new

- **Save logs to SD** is now on the first page of the CarPlay-RGI menu.
- The GEM status page shows the DPI of both Android Auto screens.
- A new [installation guide](https://github.com/kamgurgul/mib2q-carplay#install) shows which file
  to download, how to copy it to the M.I.B. card and what the installer messages mean.

## Install or update

> [!WARNING]
> Setup modifies system files. Back up the head unit and install while parked. Check that your
> firmware is on the [supported list](https://github.com/kamgurgul/mib2q-carplay#supported-units)
> first. On older firmware the MMI can get stuck on the boot logo.
>
> The first wireless installation, including an update from 1.5 or older, clears saved CarPlay
> devices and Bluetooth pairings. To keep them, put an empty file named `keep_pairings` in the
> SD card's `carplay/` folder before running setup. Uninstall cannot recover cleared pairings.

1. Copy both `carplay/` and `mod/` from the package's `SD-CARD/` folder to the root of the
   M.I.B. card. Merge `mod/` with the folder M.I.B. already has there and replace files with
   the same name.
2. Disconnect the phone. In **Green Engineering Menu → M.I.B. → Advanced Settings**, open
   `run_custom_script` (`run_individual_script` in M.I.B. 3.7.1 and older) and run it.
3. Wait for `DONE. mib2q-carplay 1.8 installed.` and reboot the head unit.

Run the full setup even if you already use 1.7. The menu's own **Install / update CarPlay**
button doesn't add the new menu entries.

The new features pass the host tests. The cockpit DPI switch and UpMix playback have also been
tried in a car. In-car testing of the rest is still pending, so please report what works and what
doesn't. See the [full 1.8 changelog](https://github.com/kamgurgul/mib2q-carplay/blob/master/docs/release/CHANGELOG-1.8.md)
for details.

Thanks to [@mkx173](https://github.com/mkx173) for the cockpit DPI switch and the adapter fix,
and to [@Michsior14](https://github.com/Michsior14) and [@ldc1966](https://github.com/ldc1966)
for the requests and reports behind this release.
