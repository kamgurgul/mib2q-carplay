# mib2q-carplay 1.9 (unreleased)

## Wireless Android Auto

The MMI now pauses its idle Wi-Fi client by default during wireless Android Auto to
reduce interference from network scans. The hotspot stays on. If you need the MMI to
join another network, turn off **GEM → CarPlay-RGI → Android_Auto_controls → Pause idle
Wi-Fi client**. The setting persists across reboots. [Details and limitations](../wireless/README.md#pause-idle-wi-fi-client).

## Android Auto cluster map theme

Open *CarPlay settings → Android Auto maps → Map theme* and reconnect the phone after
choosing a theme. **Night** (default) and **Day** keep the map dark or light.
**Follow MMI** uses the MMI theme at connection, as the old ON setting did.
**Automatic (experimental)** lets Android Auto choose. Live switching needs in-car
testing. If the phone disconnects, select **Night** and reconnect.

## Analogue dials with a colour map display (experimental)

If the display between the dials already shows a moving Audi navigation map over MOST,
1.9 can scale CarPlay AltScreen or the Android Auto map to 800×298. Try *Route guidance OFF*
first. On the A4 B9 in [#122](https://github.com/kamgurgul/mib2q-carplay/issues/122),
wired Android Auto showed the map with guidance off and arrows and ETA with guidance on.
CarPlay still needs an in-car test. The earlier Android Auto test ZIP lacks this CarPlay change.

## Chinese firmware (experimental)

1.9 adds HMI classes for the Chinese versions `MHI2Q_CN_AUG22_K1004`, `P1301` and `P1404`.
The Java tests passed against these three stock HMIs. Wireless Android Auto and the Virtual
Cockpit map still need in-car testing. P1002 remains unverified. For a CN trial, use the
full setup below (the menu button of an older release doesn't know these files), back up the
unit, prepare the
[rescue card](https://github.com/kamgurgul/mib2q-carplay#recovery-head-unit-stuck-on-the-boot-logo)
and report the result in [#127](https://github.com/kamgurgul/mib2q-carplay/issues/127).

## Firmware check before installing

The installer now reads your firmware version and installs the matching files. On a version that
wasn't checked it stops without changing anything, because the MMI could get stuck on the boot
logo. Update the MMI to the latest firmware for your region first. If you still want to install,
run it again before the next reboot. See the
[list of versions](https://github.com/kamgurgul/mib2q-carplay#firmware-check).

## DAB cache fix

If your DAB-equipped head unit slows down or reboots repeatedly and you can still open
GEM, go to **CarPlay-RGI → CarPlay_diagnostics → DAB cache fix (1/2)**. This checks
free space on the RCC persistence partition without deleting files. If space is adequate,
stop here.

**Back up the unit before selecting step 2.** It permanently deletes radio cache data,
persistence files, programme guide data and core dumps. After cleanup, check the remaining
space and reboot the head unit from M.I.B. See the
[cleanup instructions](https://github.com/kamgurgul/mib2q-carplay/blob/master/docs/deploy/install.md#dab-cache-fix)
for the exact folders. This feature has passed host tests and still needs in-car validation.

## Upgrading from 1.8

Run the [full setup](https://github.com/kamgurgul/mib2q-carplay#update) with both
`carplay/` and `mod/` from `SD-CARD/` to install the new menu buttons. The menu's
**Install / update CarPlay** button leaves the menu unchanged. Installing the update
doesn't clear any DAB data.
