# mib2q-carplay 1.9 - changelog (unreleased)

Changes since [1.8](CHANGELOG-1.8.md). See the [1.9 release notes](RELEASE_NOTES-1.9.md)
for upgrade instructions.

## Cluster maps

- **Android Auto map theme** ([#129](https://github.com/kamgurgul/mib2q-carplay/issues/129)).
  The MMI now offers Night, Day, Follow MMI and Automatic (experimental). Existing OFF
  and ON settings carry over as Night and Follow MMI. Reconnect the phone to apply changes.
- **Analogue dials with a colour MOST display** ([#122](https://github.com/kamgurgul/mib2q-carplay/issues/122)).
  CarPlay AltScreen and Android Auto now scale the phone map to 800×298 on clusters that
  already show the Audi map. The wired Android Auto trial worked with route guidance off.
  CarPlay needs in-car validation.

## Wireless Android Auto

- **Wi-Fi disconnect investigation** ([#133](https://github.com/kamgurgul/mib2q-carplay/issues/133)).
  Save Logs now includes hotspot counters, and the monitor identifies Android Auto exits
  as `gal`. [Pause idle Wi-Fi client](../wireless/README.md#pause-idle-wi-fi-client)
  is on by default during wireless Android Auto. Turn it off under **Android_Auto_controls** in GEM.

## Green Engineering Menu

- **[DAB cache fix](../deploy/install.md#dab-cache-fix)** under **CarPlay-RGI → CarPlay_diagnostics**
  lets you check free space on the RCC persistence partition and confirm cleanup separately.
  Each cleanup attempt requires a fresh check. The menu reports the remaining space and
  prompts you to reboot manually. Host tests passed. In-car validation is pending.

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
