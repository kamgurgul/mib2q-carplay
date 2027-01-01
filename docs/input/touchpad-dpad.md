---
title: MMI touchpad -> DPAD bridge
tags: [input, touchpad, verified]
status: verified-source
sources:
  - code: java_patch/com/luka/carplay/input/TouchpadController.java
  - code: java_patch/de/audi/app/terminalmode/dsi/carplay/CarplayDSILifecycleController.java
---

# MMI touchpad -> DPAD bridge

Stock forwards the rotary, knob press, back and softkeys to CarPlay natively. The **MMI touchpad is
the only input device stock leaves unbridged** - this patch adds the missing leg.

## 📋 Context

> touchpad `updateTouchEvents` -> `TerminalModeDSIKeyEventsController` (class-replaced) ->
> **TouchpadController** -> stock DSI `postDpad` -> CarPlay session.

## 🔧 Switch

`/mnt/app/carplay_touchpad_dpad.off` (GEM *Touchpad as D-pad OFF*, mods `touchpad_dpad_on/off`)
turns the bridge off from the next touch: touchpad fingers then go to CarPlay exactly as stock
sends them (raw coordinates, DSI touch input 0), and `TouchpadController` emits nothing. This is
the native Audi behaviour, not "touchpad off": stock advertises a touchpad to iOS
(`inputFeatures` bit 8), so iOS itself still moves focus and scrolls with it. Read in
`setTouchSink` (every CarPlay start) and at every touchpad finger-down (`updateTouchEvents`),
never mid-drag, so one gesture always stays on one path.

## 🔍 Model

`TouchpadController` (formerly `CursorController` - it once drove an on-screen cursor, abandoned because the H.264
encoder ghosted the overlay through motion compensation). A single-finger drag accumulates signed
`deltax / deltay` since the last emit; whenever `|deltax|` or `|deltay|` crosses a **speed-adaptive threshold** it
emits a `KEY_DPAD_*` press+release pair and subtracts the threshold from that accumulator.

- Thresholds: fast finger -> **150**, slow -> **200** units (`DPAD_THRESHOLD_FAST/SLOW`; instantaneous
  per-sample speed, units/100 ms with the sample `dtMs` clamped to 200). A quick flick advances one
  item; a slow drag needs more travel.
- A long drag emits **multiple ticks** (traverse several list items in one gesture); a diagonal drag
  emits both X and Y ticks when both accumulators cross.
- **256-unit pads** (issue #126): stock knows pads of 1024 and of 256 units
  (`getSquareTouchPadResolution()`: 1024 for keyboard types 5 and 6, 256 for the rest). The thresholds
  are for 1024, so the coordinates of a 256 pad are multiplied by 4. Until 1.9 a full swipe there
  moved one item. A coordinate above 256 proves stock's answer wrong for the pad, and it is then
  read unscaled until the next MMI start. Not tried in a car yet.
- Entering single-finger anchors without emitting and resets the accumulators so prior drift doesn't
  leak in.

## ⚙️ Wiring

`TerminalModeDSIKeyEventsController` (class-replacement) calls `installTouchpadSink()` on CarPlay
start and routes `TouchpadController`'s `postDpad(KEY_DPAD_*)` back through the stock DSI bridge
(`KEY_DPAD_LEFT/RIGHT/UP/DOWN` are the module's own 1/2/3/4 codes, re-emitted as DSI directional keys)
into the CarPlay session. The sink is removed on disconnect (`setTouchSink(null)`).

Rotary, knob press and softkeys already reach CarPlay through stock DSI - only the touchpad needed
bridging.
