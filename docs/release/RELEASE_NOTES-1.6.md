# mib2q-carplay 1.6

**Wireless Android Auto and CarPlay can now use the MMI’s own Bluetooth and Wi-Fi on supported MHI2Q units.** The Virtual Cockpit can show the phone’s map without a USB adapter. A USB connection still takes priority.

> [!IMPORTANT]
> **The first wireless installation clears the saved CarPlay list and Bluetooth pairings by default.** To keep them, put an empty file named `keep_pairings` in the SD card’s `carplay/` folder before running setup. An iPhone paired before the upgrade may need to be paired again to offer wireless CarPlay.

> [!WARNING]
> Setup modifies firmware processes and system configuration. Use it only on a head unit you own. Back up your files and install and test while parked. Uninstall restores the backed-up system files. It cannot recover cleared pairings.

## Install or update

1. Extract `mib2q-carplay-1.6.zip`. Copy **both** `carplay/` and `mod/` from inside `SD-CARD/` to the root of your M.I.B. card. Apply the pairing preference above before installing.
2. Disconnect the phone. Open **Green Engineering Menu → M.I.B. → Advanced Settings → Run Custom Script**. Run the full setup even if you already use 1.5. This updates the program and the CarPlay-RGI menu together.
3. Check the installer messages for wireless support and any warnings. Wait for `DONE. mib2q-carplay 1.6 installed.` and reboot the head unit. If the installer skips wireless on your firmware, you can still use USB.
4. For wireless projection, enable the car’s Wi-Fi hotspot, pair the phone over Bluetooth and accept the projection prompt. **Connection Manager → Options → CarPlay settings** has separate switches for Wireless CarPlay and Wireless Android Auto. Both default to on. Car Wi-Fi Internet defaults to off.

## What changed

### Android Auto

- Wireless Android Auto offers a 1280×720 cluster stream at up to 30 fps. The renderer crops the 1280×480 map area and scales it to the 1440×540 cockpit display. USB keeps the 1920×1080 stream.
- Switching between Android Auto and Audi menus can interrupt map video. The renderer can reuse a cached key frame or request a new one. **Android Auto cluster key frame on demand** now defaults to on. If a phone disconnects during menu changes, try turning this off in CarPlay-RGI.
- With **Route guidance** on, the car supplies the turn card. This removes the duplicate phone card and the old 1.5 switch. Apps that send no maneuver data may leave the card blank. Reconnect after changing route guidance.
- Wireless setup yields to a USB phone. After a Wi-Fi interruption, the system can retry a pending Android Auto request and release an idle Bluetooth channel for CarPlay.

### CarPlay and the Virtual Cockpit

- The MMI’s NAV/MAP, TEL, MEDIA and RADIO keys can open navigation, phone or Now Playing in CarPlay. **Console Keys Open CarPlay** defaults to on.
- To keep Audi guidance on the HUD and cockpit while CarPlay is idle, leave **Route guidance** on, enable **CarPlay-RGI → CarPlay guidance only during phone routes** and reconnect. This option defaults to off. Starting phone guidance can cancel an Audi route. You can start Audi guidance again when the phone route ends.
- Long-press the left steering-wheel roller to switch between the Audi and phone maps. The MMI remembers the selection across reconnects and restarts for both phone platforms.
- CarPlay route text can show the turn direction beside the next road. Route guidance also handles apps that send maneuver information before the route.
- The wireless CarPlay map defaults to a maximum of 24 fps. The 30/60 fps setting applies over USB. Live call states on the cockpit phone tab remain unavailable during wireless CarPlay.

### Saved phones and diagnostics

- Disconnect projection before deleting a wireless phone in **Audi Smartphone Interface** or **Connection Manager**. Deletion now removes the saved entry and its wireless reconnect record. If a previously deleted phone is still listed, delete it once after updating.
- The first startup with the phone-list cleanup also removes legacy Baidu CarLife entries and generic Android Auto entries named *Android Auto* or *Android*. You may need to accept the Android Auto prompt again.
- A new phone session skips starting the video renderer when its cluster map is off and the maneuver renderer when route guidance is off. Reboot with those settings already off for a clean comparison because earlier sessions can leave renderers running.
- Normal logs keep errors and map status. Detailed wireless, decoder and channel traces require verbose logging. Raw navigation packet dumps have been removed. To report an issue, run **CarPlay-RGI → Save logs to SD**, reconnect and reproduce the issue, then save logs again. Review verbose logs for personal information before sharing.

## Validation and compatibility

The P5152 test unit opened both wireless Android Auto cluster channels and hardware-decoded 3,720 frames with zero damaged frames. The last in-car capture did not exercise CarPlay, deletion across a reboot or recovery after a forced Wi-Fi drop. These scenarios still need in-car confirmation.

The installer checks the unit’s own firmware before enabling wireless. See the [wireless guide](https://github.com/kamgurgul/mib2q-carplay/blob/master/docs/wireless/README.md) and [full 1.6 changelog](https://github.com/kamgurgul/mib2q-carplay/blob/master/docs/release/CHANGELOG-1.6.md) for compatibility and test details.

The reported wired CarPlay freeze on P5092 and the Android Auto guidance volume change remain under investigation. The DTV and Yandex map alignment changes still need in-car tests. Yandex roller zoom remains unresolved.

## Optional HW301 firmware

For an HW301 adapter, the separate `hw301_v1180.tar` adds the iPhone battery indicator to the cockpit phone tab. Use `hw301_v1181.tar` for the same features with diagnostics enabled. Verify these files with `hw301_SHA256SUMS.txt`. Neither image is needed for the MMI’s built-in wireless connection.
