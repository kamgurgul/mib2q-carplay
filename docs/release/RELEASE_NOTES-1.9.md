# mib2q-carplay 1.9

**CarPlay fits better into the car, and wireless CarPlay reconnects by itself more often.** The MMI
phone menu opens CarPlay's Phone screen, a route on the phone ends the Audi route, and the iPhone
shows your car's model. You can also choose a day or night map for Android Auto on the cockpit. The
installer now checks your firmware before it changes anything.

## CarPlay and the car

- **Phone.** Open the phone menu on the MMI and you land on CarPlay's **Phone** screen instead of the
  last CarPlay screen.
- **One route at a time.** When the iPhone starts navigating, a running Audi route stops, so the two
  no longer guide at once.
- **Your car's name.** The iPhone shows the model, such as *Audi S5*, which the installer reads from
  the car. To choose another name, write it on one line in `/mnt/app/root/carplay_vehicle_name`.
- **Favorite buttons.** Common apps assigned to buttons 1–8 also open when the iPhone doesn't share
  its app list, without Enhanced Integration.

## More reliable wireless connections

- **Reconnecting.** With several known iPhones, the MMI takes turns instead of calling only the last
  one. When the iPhone's Wi-Fi goes off and on again, CarPlay comes back by itself.
- **Frozen screen.** If the iPhone stops answering for 10 seconds, CarPlay restarts.
- **Less interference.** The MMI's own Wi-Fi client keeps scanning for networks while your phone uses
  the car's hotspot. 1.9 pauses it during wireless CarPlay and wireless Android Auto, if it isn't in
  use. This targets the random drops in [#133](https://github.com/kamgurgul/mib2q-carplay/issues/133).
  To let the MMI join another network, turn off **GEM → CarPlay-RGI → Android_Auto_controls → Pause
  idle Wi-Fi client**.

This release also fixes a crash when CarPlay disconnects, turn arrows that went missing after a
reconnect, and CarPlay sound settings that carried over to the radio.

## Day or night map for Android Auto

Choose how the Android Auto map looks on the cockpit in **CarPlay settings → Android Auto maps → Map
theme**. Reconnect the phone to apply.

| Theme | Cockpit map |
| --- | --- |
| Night (default) | Always dark |
| Day | Always light |
| Follow MMI | Uses the MMI theme at the moment the phone connects |
| Automatic (experimental) | The phone decides. If Android Auto disconnects, go back to Night |

## Safer installation

- **Firmware check.** The installer reads your firmware version and picks the matching files. If the
  version wasn't checked with this release, it stops and changes nothing, because the MMI could get
  stuck on the boot logo. See the
  [list of versions](https://github.com/kamgurgul/mib2q-carplay#firmware-check).
- **Power loss.** If the power goes out during an install, update or uninstall, run it again and it
  finishes cleanly.
- **Rescue card.** The ZIP now includes the files for a card that gets the MMI out of a boot loop, in
  `extras/rescue-card/`.
  [Prepare it](https://github.com/kamgurgul/mib2q-carplay#recovery-head-unit-stuck-on-the-boot-logo)
  on a second SD card **before** you install.

## Logs you can share

**Save logs to SD** replaces phone names, addresses, serial numbers and places with placeholders.
Attach the numbered folder from `carplay_logs` to your issue and have a quick look through it first.
Keep the matching `-private` folder to yourself. It holds crash dumps and the original values.

## Experimental

- **Phone map between analogue dials** ([#122](https://github.com/kamgurgul/mib2q-carplay/issues/122)).
  If the colour display between your dials already shows the Audi navigation map, it can now show the
  map from CarPlay or Android Auto. Start with **Route guidance** off. It worked with wired Android
  Auto on an A4 B9. CarPlay hasn't been tried in a car yet.
- **Chinese firmware** ([#127](https://github.com/kamgurgul/mib2q-carplay/issues/127)). The package
  now has files for `MHI2Q_CN_AUG22_K1004`, `P1301` and `P1404`. They passed tests on a computer but
  not in a car, so back up the unit and prepare the rescue card first. `P1002` isn't supported yet.
- **DAB cache fix.** For a DAB unit that has become slow or keeps restarting. **GEM → CarPlay-RGI →
  CarPlay_diagnostics → DAB cache fix (1/2)** shows the free space and deletes nothing. Step 2/2
  permanently deletes radio data, so
  [read the instructions](https://github.com/kamgurgul/mib2q-carplay/blob/master/docs/deploy/install.md#dab-cache-fix)
  and back up the unit before you use it.

## Install or update

> [!WARNING]
> Setup modifies system files. Back up the head unit and install while parked. Check that your
> firmware is on the [supported list](https://github.com/kamgurgul/mib2q-carplay#supported-units)
> first. If it isn't, update the MMI to the latest firmware for your region.
>
> The first wireless installation, including an update from 1.5 or older, clears saved CarPlay
> devices and Bluetooth pairings. To keep them, put an empty file named `keep_pairings` in the
> SD card's `carplay/` folder before running setup. Uninstall cannot recover cleared pairings.

1. Copy both `carplay/` and `mod/` from the package's `SD-CARD/` folder to the root of the
   M.I.B. card. Merge `mod/` with the folder M.I.B. already has there and replace files with
   the same name.
2. Disconnect the phone. In **Green Engineering Menu → M.I.B. → Advanced Settings**, open
   `run_custom_script` (`run_individual_script` in M.I.B. 3.7.1 and older) and run it.
3. Wait for `DONE. mib2q-carplay 1.9 installed.` and reboot the head unit.

Run the full setup even if you already use 1.8. The **Install / update CarPlay** button in the 1.8
menu skips the firmware check and doesn't add the new menu entries.

If you use the experimental Android Auto UpMix package from 1.8 (`-aa-output8.zip`), stay on it for
now or accept stereo in Android Auto. There is no 1.9 version of that package. CarPlay keeps its
5.1.2 sound either way.

The new features pass the host tests. Apart from the A4 B9 trial above, in-car testing is still
pending, so please report what works and what doesn't. See the
[full 1.9 changelog](https://github.com/kamgurgul/mib2q-carplay/blob/master/docs/release/CHANGELOG-1.9.md)
for details.

Thanks to [luka-dev](https://github.com/luka-dev/mib2q-carplay-rgi), whose work most of the CarPlay
changes, the rescue card and the Chinese firmware support build on, and to
[@costip-best](https://github.com/costip-best), [@436and251](https://github.com/436and251),
[@ldc1966](https://github.com/ldc1966) and [@CopyDrn](https://github.com/CopyDrn) for the requests
and reports behind this release.
