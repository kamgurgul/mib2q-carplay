# mib2q-carplay 1.10 - changelog

Changes since [1.9](CHANGELOG-1.9.md). Host tests pass for every change below. In-car testing is
still pending unless noted.

## Virtual Cockpit

- **TV no longer drops frames after phone guidance or the phone map**
  ([#138](https://github.com/kamgurgul/mib2q-carplay/issues/138), a follow-up to
  [#75](https://github.com/kamgurgul/mib2q-carplay/issues/75)). The cockpit's video encoder shares
  the video core with the TV tuner. After a phone session, 1.6 to 1.9 left it running at 10 fps
  until the next MMI reboot, although Audi's software never starts it on a Virtual Cockpit. It is
  now switched off again. @S4-777 found the cause and tested the same change on an S4 with Japanese
  TV (P1017). Clusters with a colour MOST display keep the old behavior.
- **New switch: [turn arrow on the Audi map](../cluster/display-contexts.md)** under **GEM →
  CarPlay-RGI → Cluster_map**, for CarPlay and Android Auto. The arrow needs the same encoder, so TV
  can still drop frames *during* phone guidance. Select OFF to keep TV smooth. Road names, distance
  and the HUD stay, and the phone map keeps its arrow. The default is ON, because some cockpits may
  leave the arrow box empty. Reconnect the phone to apply.

**Known limit:** in the #138 car, TV still freezes while the cockpit shows the phone map, and
recovers when it leaves the map. A lower frame rate didn't help.

## Android Auto

- **Wireless reconnect after a Wi-Fi drop** ([#139](https://github.com/kamgurgul/mib2q-carplay/issues/139)).
  If Bluetooth returns while Android Auto is timing out, the MMI can reuse that
  connection to invite the same phone back once. The cause of the Wi-Fi loss is
  still unknown. See the [wireless guide](../wireless/README.md#wireless-android-auto-drops-during-a-drive)
  for log checks. The CarPlay internet refresh also skips disconnecting hotspot
  clients during wireless Android Auto.
- **Waze roundabouts** ([#131](https://github.com/kamgurgul/mib2q-carplay/issues/131)). Newer
  Android Auto apps can send entering and leaving a roundabout as separate maneuvers. These were
  unknown to the mod and showed as straight ahead. They now show as a roundabout, for left-hand and
  right-hand traffic. When the app sends no exit number, the arrow can't show which exit to take.
  Ferries with a boarding side are recognised too.
- **Maneuver log** ([#132](https://github.com/kamgurgul/mib2q-carplay/pull/132) by @vynloxdigital).
  With verbose logging on, `aa_cluster_hook.log` shows the maneuver type, exit number and angle as
  the phone sent them, without road names. If a roundabout still shows as straight ahead, please
  attach the `navxlate.maneuver` lines to #131.

## CarPlay

- **Touchpad as D-pad on smaller touchpads**
  ([#126](https://github.com/kamgurgul/mib2q-carplay/issues/126), reported with a fix by
  @JackVenicio). Some consoles have a touchpad with a quarter of the resolution, where a full swipe
  moved only one item. Swipes now move as far as on the larger touchpad.

## Documentation

- The [wireless guide](../wireless/README.md#android-auto-stays-on-connecting) explains what to do
  when a newly paired phone stays on *Connecting to Android Auto*
  ([#136](https://github.com/kamgurgul/mib2q-carplay/issues/136)).
- [Supported units](../../README.md#supported-units): added the Audi S5 Cabriolet (2018, P5092) and
  new results for P1017.

## Updating

Run the [full installer](../../README.md#update) to get the new menu button. The menu's own
*Install / update CarPlay* doesn't update the menu.
