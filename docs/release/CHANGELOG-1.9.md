# mib2q-carplay 1.9 - changelog

Changes since [1.8](CHANGELOG-1.8.md). The [1.9 release notes](RELEASE_NOTES-1.9.md) cover
installation and upgrading. Host tests pass for every feature below. In-car testing is still
pending unless noted.

## Cluster maps

- **Android Auto map theme** ([#129](https://github.com/kamgurgul/mib2q-carplay/issues/129)).
  The MMI now offers Night, Day, Follow MMI and Automatic (experimental). Existing OFF
  and ON settings carry over as Night and Follow MMI. Reconnect the phone to apply changes.
- **Analogue dials with a colour MOST display** ([#122](https://github.com/kamgurgul/mib2q-carplay/issues/122)).
  CarPlay AltScreen and Android Auto now scale the phone map to 800×298 on clusters that
  already show the Audi map. The wired Android Auto trial worked with route guidance off.
  CarPlay needs in-car validation.

## CarPlay

Ported from [luka-dev/mib2q-carplay-rgi](https://github.com/luka-dev/mib2q-carplay-rgi), changes
after `MHI2Q-2026-12-19` up to 2026-12-30. Host tests passed. In-car validation is pending.

- **The phone menu opens CarPlay's Phone screen** instead of the last CarPlay screen, also when the
  MMI returns to the phone menu later.
- **Phone navigation stops the Audi route.** When the phone starts guiding, a running Audi route
  ends, so the two no longer guide at the same time.
- **App presets without Enhanced Integration.** Presets for common apps open through the app's own
  address when the iPhone doesn't share its app list, instead of ending in a black screen.
- **Car model as the car's name on the iPhone**, read from the car's coding by the installer
  ([details](../hook/phone-and-vehicle.md)). Set your own in `/mnt/app/root/carplay_vehicle_name`.
- **Failed USB switch** (upstream [#175](https://github.com/luka-dev/mib2q-carplay-rgi/issues/175)).
  On firmware whose `smartphone_integrator` is recognised, a phone that did not switch to CarPlay is
  offered again as a USB device instead of staying unavailable. Installed with wireless CarPlay only.
- **Crash on disconnect** (upstream [#215](https://github.com/luka-dev/mib2q-carplay-rgi/issues/215)).
  Setup and teardown of one AirPlay session can no longer run into each other and free the same
  clock twice.
- **Route guidance** keeps arrows and lanes when Apple Maps changes the language of its own name, and
  an older value can no longer overwrite a newer one after a reconnect.
- **Cluster arrows** are drawn again when the cluster window was recreated. While the window is
  missing, the renderer waits instead of using a full CPU core.
- **Sound.** Spatial and 3D settings of a CarPlay profile no longer end up in the radio and media
  profile. The subwoofer part of the UpMix is timed closer to the door speakers.

## Wireless CarPlay

- **Reconnecting takes turns** between known phones, and a phone removed in the MMI is released.
- **CarPlay comes back when the iPhone's Wi-Fi does**, without a new Bluetooth connection, and route
  guidance resumes after the Wi-Fi link was interrupted
  (upstream [#225](https://github.com/luka-dev/mib2q-carplay-rgi/issues/225)).
- **A frozen session restarts** after 10 seconds without an answer on the AirPlay event channel.
- **Requests from devices that are not paired are refused** by the AirPlay receiver.
- **[Pause idle Wi-Fi client](../wireless/README.md#pause-idle-wi-fi-client)** covers wireless CarPlay too.
- Hotspot settings with a channel such as `11,4` are read correctly.

## Installer, logs and rescue card

- **Power cuts.** An install, update or uninstall that loses power leaves complete files, and running
  it again cleans up. Before, a lock left by the Wi-Fi driver step made later wireless installs fail.
  A test cuts the power at each of about 430 file operations.
- **One run at a time.** A second install or uninstall is refused while one is running.
- **[Saved logs without personal data](../deploy/install.md#-collect-logs).** Names, addresses, serial
  numbers and places become placeholders. Crash dumps and the rest go to `NNN-private/`.
- **Rescue card in the release ZIP** under `extras/rescue-card/`. Prepare it before you install.
- **No Android Auto UpMix package.** The experimental `-aa-output8` ZIP exists for 1.8 only. Installing
  1.9 over it returns Android Auto to stereo and keeps CarPlay in 5.1.2.

## Wireless Android Auto

- **Wi-Fi disconnect investigation** ([#133](https://github.com/kamgurgul/mib2q-carplay/issues/133)).
  Save Logs now includes hotspot counters, and the monitor identifies Android Auto exits
  as `gal`. [Pause idle Wi-Fi client](../wireless/README.md#pause-idle-wi-fi-client)
  is on by default during wireless Android Auto. Turn it off under **Android_Auto_controls** in GEM.

## Green Engineering Menu

- **[DAB cache fix](../deploy/install.md#dab-cache-fix)** under **CarPlay-RGI → CarPlay_diagnostics**
  lets you check free space on the RCC persistence partition and confirm cleanup separately.
  Each cleanup attempt requires a fresh check. The menu reports the remaining space and
  prompts you to reboot manually. The confirmation between the two steps now works on the
  unit, whose `/tmp` can't hold the folder used for it before. Host tests passed. In-car validation is pending.

## Firmware

- **Chinese firmware (experimental, [#127](https://github.com/kamgurgul/mib2q-carplay/issues/127)).**
  Releases now carry a second set of HMI classes for `MHI2Q_CN_AUG22_K1004`, `P1301` and `P1404`,
  built with [luka-dev's CN differences](../../java_patch_cn/README.md). Both sets were checked
  against the stock classes of the firmware they are installed on, and the Java test suites pass
  on all three Chinese versions. In-car validation is pending.
- **The installer [checks the firmware](../../README.md#firmware-check)** before it changes anything and
  picks the matching HMI classes. It stops on versions that weren't checked, which used to leave the
  MMI on the boot logo ([#1](https://github.com/kamgurgul/mib2q-carplay/issues/1),
  [#73](https://github.com/kamgurgul/mib2q-carplay/issues/73)). A second run before the next reboot
  installs anyway.
