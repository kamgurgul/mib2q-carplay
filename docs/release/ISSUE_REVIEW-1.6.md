# Open issues reviewed for 1.6

On 12 December 2026 the [issue tracker](https://github.com/kamgurgul/mib2q-carplay/issues) had eight open reports.
This review covers all eight threads, including 34 comments. The checks below use the local 1.6 build.
No new in-car tests were performed. Keep the hardware-dependent reports open for confirmation.

| Report | Assessment for 1.6 | Next check on the affected unit |
| --- | --- | --- |
| [#103 · Wired CarPlay freezes the MMI](https://github.com/kamgurgul/mib2q-carplay/issues/103) | **Unresolved.** Both P5092 captures show high RCC CPU load and a Tuner watchdog warning 73 seconds after boot. Hardware decoding was already active. Neither capture isolates the freeze. Save logs now flags that warning in `info.txt`. | Enable persistent verbose logging before boot. Compare a boot without a phone, a wired connection with cluster video off, and a normal wired connection. Record time from boot and from connection. Save logs after recovery, including any new HMI dumps. |
| [#102 · Internal amplifier and Spatial Audio](https://github.com/kamgurgul/mib2q-carplay/issues/102) | **Hardware request.** 1.6 uses the stock audio path. Internal-amplifier Atmos support remains outside this release. | A tester with an internal-amplifier MHI2Q and Audi Sound System must verify the path on a bench. Record firmware, amplifier configuration and the negotiated audio format. |
| [#79 · Android Auto map freezes after a menu change](https://github.com/kamgurgul/mib2q-carplay/issues/79) | **Addressed in 1.6.** Key-frame requests now default to on. The earlier opt-in test recovered in about four seconds. The hook also suppresses the extra restart seen ten seconds later in the 1.5 logs. | Repeat switches between the MMI menu and Yandex on USB, then wireless. Check that the map resumes, stays live past ten seconds and the phone stays connected. |
| [#75 · Japanese DTV stutters after Android Auto](https://github.com/kamgurgul/mib2q-carplay/issues/75) | **Candidate fix.** The cluster now returns to the stock context and frame rate. A new session skips disabled renderers. The stock media events in the report do not establish the cause. | On JP P1017 compare DTV before, during and after a wired session. Repeat from a fresh boot with the Android Auto map and guidance off, then with both on. Check recovery without rebooting. |
| [#69 · Repeated TEL disclaimer](https://github.com/kamgurgul/mib2q-carplay/issues/69) | **Addressed in 1.6.** The skip runs on entry to the phone popup, including navigation history. It suppresses duplicate activations. | On P5092 use TEL → MENU → Telephone → TEL twice with wired CarPlay connected. Check that the normal phone menu works after disconnecting. |
| [#68 · Yandex alignment and roller zoom](https://github.com/kamgurgul/mib2q-carplay/issues/68) | **Partial.** The hook receives the initial cockpit layout before CarPlay requests display information. Roller zoom remains unresolved. A successful zoom command alone cannot confirm that Yandex applied it. | On the Q7 start wired CarPlay in each layout and compare the marker before and after pressing VIEW twice. Compare roller zoom with Apple Maps on the same connection. |
| [#67 · Keep Audi guidance with idle CarPlay](https://github.com/kamgurgul/mib2q-carplay/issues/67) | **New opt-in switch.** CarPlay can now claim guidance only during a phone route. Opening a map or disconnecting an idle phone leaves Audi guidance alone. The default still takes over at connection. | Follow the handoff test below on an A4 with VC and HUD. |
| [#51 · Android Auto voice starts loud](https://github.com/kamgurgul/mib2q-carplay/issues/51) | **Unresolved.** The supplied guidance samples show no buffer underruns. The reporter says uninstalling helps. Save 006 shows both renderers starting with both features off. 1.6 now skips those starts. There is no measured gain change to justify altering audio levels. | Compare the same USB phone, prompt and media state on stock, 1.6 with both features off, and 1.6 with both on. Save logs immediately after an affected prompt and note the time. |

## Guidance handoff test for #67

1. Leave **Route guidance** on. Enable **CarPlay-RGI → CarPlay guidance only during phone routes** and reconnect the iPhone. Long-press the left steering-wheel roller to select the Audi map if needed.
2. Start Audi guidance before connecting. Check that the HUD and cockpit keep their arrows after connection, after opening a phone map without a route, and after disconnecting. Also start a new Audi route with CarPlay already connected.
3. Start phone guidance, switch the phone map to the background, then end guidance. Check that a new Audi route can display arrows immediately. Starting phone guidance can cancel the previous Audi route. It does not resume automatically.
4. Repeat with a second phone route and disconnect while it is active. Turn the option off, reconnect and check the previous connection-wide behavior.

## Test evidence

- `GuidancePolicyTest`, `NativeBapHandoffTest` and `BapShutdownFailureTest` cover marker selection, map visibility, successive routes, stock replay, idle disconnect and cleanup failures.
- `CarPlayDisclaimerSkipTest`, `AltZoneHelloTest` and `ScreenClusterHandbackTest` cover the phone popup, initial layout and encoder handback.
- `aa_focus_test.c` exercises key-frame recovery. The launcher and supervisor tests cover wired and wireless operation, disabled renderers, the navigation startup wait and restarts.
- `test_gem_menu.sh` exercises the installed menu switch. `test_logging_mib.sh` checks the RCC warning and a save without that warning.

For a clean renderer comparison, set both options before rebooting. The monitor leaves previously started shared renderers running. **Android Auto cluster map** controls Android Auto video. **Cluster video (AltScreen)** controls CarPlay video. **Route guidance** controls both platforms. Review logs for personal information before sharing.
