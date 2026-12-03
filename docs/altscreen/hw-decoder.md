---
title: Hardware H.264 decode for the cluster stream (stream 111)
tags: [altscreen, omx, decoder, re]
status: default ON (vehicle-tested, log set 018)
sources:
  - firmware: /mnt/app/eso/lib/libairplay.so (copied by the logging mod to carplay_logs/hwdecNNN/)
  - logs: carplay_logs/007/hwdec, 008/hwdec (omx_libs.txt, dio_libs.txt)
---

# Hardware H.264 decode for the cluster stream

`altscreen_render` decodes stream 111 with FFmpeg in software. On the car this shows up as
`gen2 video AU rc=2 -> consumer reset` while the map starts (the hook's 16-AU queue overflows).
The unit has a hardware decoder that stock already uses for the main CarPlay screen.

## What is on the unit (log sets 007/008)

- `/mnt/app/armle/lib/libOmxCore.so`, `libOmxBase.so`, `libomxctx.so(.1)`, plus Audi wrappers
  `libAOMXDecoder.so` / `libAOMXRenderer.so` and `libmmiVdec_asic_AF.so`.
- `dio_manager` maps `libOmxCore.so` and `libomxctx.so.1` directly (`pidin mem`).

## How stock drives it (libairplay.so, exported symbols)

| piece | finding |
| --- | --- |
| component | `OMX.qcom.video.decoder.avc` via `OMX_Init` / `OMX_GetHandle` |
| extensions | `OMX.QCOM.index.param.video.SyntaxHdr` (codec config), `OMX.QCOM.index.config.video.DisplayPictureBuffer` |
| output buffers | **zero copy**: `CScreenRender::sharedBuffers()` hands the QNX screen window buffers to `CBufferPool::attach()` -> `OMX_UseBuffer`; `CScreenRender::render(ptr)` posts the buffer the decoder just filled |
| buffer count | 12 output buffers for 1024x480 (stock log: `Output Buffer: Count = 12 (minN0 11)`) |
| screen format | `convertColorFormatOMX2Screen()`: OMX 21/39/0x7F000003 -> 12 (NV12), 0x7F000005 -> 0x2000C, anything else -> **0x1000C** |
| what stock used | screen images `format=65548` (0x1000C), `usage=0x486` -> the decoder's Qualcomm tiled NV12 scanned out natively |

So the efficient path needs no GL and no CPU copy: decode straight into displayable 99's
buffers in the decoder's native format and post them.

## Probe result on the car (log sets 009/010, canvas 1440x540)

```text
input  port 0: 3 buffers x 1175040 B, align 4096
output port 1: 12 buffers x 1278000 B, align 8192, stride 1536, slice 544,
               colour 0x7F000004 -> screen format 0x1000C (tiled NV12)
extensions: SyntaxHdr = 0x7F100001, DisplayPictureBuffer = 0x7F100008
```

1536 x 544 is 1440 x 540 rounded to 128 x 32 and the size is exactly a 64x32-tiled NV12 frame
(Y 835584 B, chroma at the next 8 KB boundary), so the stock zero-copy path applies unchanged.

## Hardware decode (`altscreen_render/hw_decode.c`, opt-in)

**Default ON** since log set 018. Turned OFF by `/mnt/app/root/altscreen_render.hwdecode.off`
(GEM CarPlay-RGI -> *HW decoder ON / OFF*) or, for the rest of the boot, `/tmp/altscreen_render.hwdecode.off`.
After a hardware failure the renderer writes the `/tmp` one itself (software decode for the rest of
this boot). Since 1.5 it writes the persistent `/mnt/app` one only when the video core hung (a
call past the watchdog deadline, a decoder that never left Executing, a hang during setup or
resume), because such a hang can freeze the HMI and the next boot must not walk into it again
(`video hardware hung; hardware decode off also after a reboot`). A decoder that merely failed
(setup refused, no picture within 2 s, a port change, a failed blit) is tried again after the next
boot; until 1.4 any CarPlay failure kept software decode for good, unnoticed. Read per phone
connection; the decoder is created on the first stream bytes. GEM *Cluster video status* shows
which marker keeps hardware off (`hw_off=`).

Android Auto has its own pair, `altscreen_render.aa.hwdecode.off`. After an Android Auto
hardware failure the renderer writes only the `/tmp` one, so the next boot tries hardware again.
Software decode cannot keep up with the 1080p30 Android Auto stream
(1.4's FFmpeg build had no NEON; 1.5 builds it with NEON, not car-tested yet, with
`altscreen_render.noasm` as the switch back to plain C). The
tee then falls behind and waits for a key frame, and
Google Maps sends one only every minute or two, so the cockpit picture froze for about 90 s at
a time while the main screen kept moving (issue #44). The GEM *HW decoder ON / OFF* switch sets
and clears both pairs; ON also clears the start records. The renderer log names the marker
that keeps hardware decode off (`hardware decode OFF (… present)`).

What the car taught us:

| log | output window | result |
| --- | --- | --- |
| 011 | decoder buffers = window 99, usage 0x486 (stock, with OVERLAY) | 1289 pictures decoded and posted, **VC black**: an OVERLAY window goes to a hardware pipe the cluster capture never sees |
| 015/016 | same, usage 0x86 (no OVERLAY) | decoder **never wrote a picture**, stopped returning input, teardown hung: the decoder needs stock's 0x486 allocation |
| 017 | hidden 0x486 decode window + `screen_blit` to RGBA window 99 | first picture decoded and blitted; then `FillThisBuffer` on the same header inside its own `FillBufferDone` was rejected. Fixed: hand back the *previous* picture's buffer (as in 011). Teardown no longer mistakes a failed decoder for a stuck one. |
| 018 | same, buffer handed back one picture later | **works**: 3120 pictures in one session, renderer CPU ≈2.9 ms/picture (software: ≈24 ms). The only error, `0x80001018` (IncorrectStateOperation), was a picture in flight during teardown - now ignored. |
| issue #14 | Android Auto 1080p decoder opened 64 s after boot (phone route already active, so the cluster stream starts with the session) | slog `VCD_HWTimeoutHandler` 2 s later, then `0x80001011` (Timeout), Executing never reached. The teardown (Idle->Loaded, FreeBuffer, FreeHandle) **never returned**: `videoCore` threads deadlocked on a MUTEX, HMI and the cockpit's Audi map frozen, watchdog reboot minutes later. Car logs 020/021 opened the same decoder at ~100 s without trouble. |

Current design:

1. a **hidden** decode window (format 0x1000C, usage 0x486, 12 buffers, never visible, so no
   pipe) whose buffers are checked against the decoder layout and given to `OMX_UseBuffer`;
2. a normal managed **RGBA window 99** (format 8, usage NATIVE|READ|WRITE, 2 buffers) - the same
   kind of plane the GL path uses, so it is composited into the captured cluster image;
3. per picture, `screen_blit` tiled NV12 -> RGBA (the 2D blitter) into window 99, post with
   `SCREEN_WAIT_IDLE`, then hand the *previous* picture's buffer back to the decoder (never the one
   inside its own `FillBufferDone`);
4. decode-order output, CODECCONFIG / ENDOFFRAME flags as stock.

Fail-safe: a blit error, no picture 2 s after the first input, 5 input stalls in a row, an OMX
error or a port change -> `hw_decode:` reason, HW decoder switched OFF, software path. A decoder
that will not leave Executing is never freed (its DMA could hit freed memory): the renderer exits
and `carplay_monitor.sh` restarts a clean one.

Hung video hardware (issue #14):

- **Boot settle time (opt-in).** Both sources start on hardware at once (CarPlay like upstream
  mib2q-carplay-rgi, no switch, so no blink). The marker
  `/mnt/app/root/altscreen_render.hwdecode.delayed` (GEM *HW decoder 2-min delayed start*)
  brings back the wait, for CarPlay and Android Auto, for units that still freeze when the
  decoder opens early (#10, #14): no hardware decoder before 120 s of uptime
  (`ALTR_HW_MIN_UPTIME_S`), software until then, then one reconnect to the tee and hardware.
  Until 1.4 **Android Auto** always waited (#14). That wait's reconnect killed gal (issue #48:
  SIGPIPE in the tee writer, fixed), and the gal hook's main-screen yield below now does the
  wait's job. `.live` is refreshed for up to 3 s until the first hardware picture,
  also while the decoder setup blocks (from the watchdog thread), so the cockpit does not flip
  back to the Audi map (issue #9: it showed for ~0.3 s while `.live` aged past Java's 1 s limit).
- **Wedged decoder.** A state change that times out, or an OMX `Timeout` / `Hardware` error,
  marks the component as wedged: no further OMX call is made (they block inside `videoCore`).
  The renderer switches hardware decode OFF and exits; the restarted renderer uses software.
- **Watchdog.** Setup (10 s), teardown (8 s) and each feed (4 s) have a deadline. An OMX call
  that is still blocked after it switches hardware decode OFF and exits the process.
- **Monotonic waits (1.5).** The 2 s state-change waits and the 200 ms input-buffer wait use a
  `CLOCK_MONOTONIC` condition variable (wall clock for the variable and the deadlines alike if
  the unit refuses it: `monotonic condition variable refused` in the log). They used the wall clock: a clock set forward while the
  decoder was being set up (the head unit sets its clock from GPS/the network after boot) made
  every wait time out at once, which marked the decoder as hung and switched hardware off.
- **Damaged pictures (1.5).** `OMX_ErrorStreamCorrupt` / `MbErrorsInFrame` are still decoded past;
  each one is counted (`damaged=` in the status file) and the renderer asks the phone for a key
  frame over the tee back-channel, at most every 2 s, instead of waiting for its next periodic
  one. The software decoder's errors do the same.
- **Calibration grid (1.5).** With the grid marker the ruler (`altr_grid_rects`, the same list the
  GL path draws) is filled by the 2D blitter into the RGBA buffer after each blit, before the
  post. The fill call is looked up at run time; a `libscreen` without it, or a failed fill, is
  logged once and costs only the ruler.
- **Main-screen yield (car logs 2026-10-30, save 011).** With the cluster decoder running, a
  reverse-camera / CarPlay / Audi screen burst started and stopped stock's 1024x480 decoder four
  times in 80 s. The fifth start hit `VCD_HWTimeoutHandler` -> `MMKIVdecDriver_Start TimeOut` ->
  `OMX_EventError` in dio_manager. Result: a black main screen, a log save that hung in `mount`,
  and (save 009) the #14 watchdog reboot with no process core. So the two decoders must not change
  state at the same time. Before stock's 110 SETUP or teardown (also a whole-session teardown), the
  CarPlay hook writes the uptime (ms) into `/tmp/altscreen_render.hw_yield` and waits up to 1.5 s
  while `/tmp/altscreen_render.hw_active` names a live renderer. The renderer polls the yield
  file every 40 ms while it decodes in hardware. It then **suspends** the decoder
  (`altr_hwdec_suspend`: OMX component, hidden decode window and parser closed, window 99 with
  the last picture kept) and keeps `.live` fresh. It discards the stream until
  `ALTR_HW_YIELD_HOLD_S` (default 3 s) after the last yield, because stock's decoder is
  Executing about 0.5 s after its SETUP. It then reconnects the tee for a key frame and resumes
  (`altr_hwdec_resume`). The cockpit shows a frozen map rather than the Audi map, and there is
  no software round trip or window swap. A reconnect while waiting keeps the suspended decoder,
  so iOS's cluster re-config about 2.5 s after the main screen returns (save 010: consumer reset
  at 125.7 s after the 110 SETUP at 123.3 s) does not blink either. A new connection that meets a
  yield waits the same way before its first decoder. Ordering: the renderer writes the active
  file before it reads the yield file, and the hook does the reverse, so a hardware start cannot
  slip past a yield.
- **Early yield on the screen hand-over (1.6, car logs 2026-11-17).** The wait inside the 110 SETUP
  took 100-170 ms. Through the HW301 dongle the car must answer that SETUP within about 0.5 s,
  or the dongle hands the screen back to the car and the MMI cannot open CarPlay (see
  `dongle/hw301/FINDINGS.md`, *Main-screen SETUP window*). The `modesChanged` that gives the main
  screen to the phone (`screen=1`) now stamps the yield file without waiting (`hw yield
  (screen-to-phone): stamped ahead of the main-screen SETUP`). The renderer has let go by the time
  the SETUP arrives about 0.3 s later, and the SETUP's own yield then finds no decoder to wait for.
- **Main-screen yield, Android Auto (issue #48).** The gal hook (`aa_hook/aa_yield.c`) uses the
  same two files for gal's own main-screen decoder, whose renderer jobs (init, config, shutdown)
  follow the stock `VideoSink` callbacks. It yields before the main sink's `handleSetup`,
  `handleCodecConfig`, `playbackStart` and `playbackStop`, and before
  `GalReceiver::prepareShutdown` (a session end without a Stop, e.g. USB gone). Issue #14 was
  this collision: with a route running, the cluster stream starts with the session, so the
  cluster decoder opened together with gal's main-screen decoder. Now the first cluster picture
  of a session meets the yield and the cluster decoder opens 3 s after gal's last main-sink
  change. The hook hooks no video focus message itself. Even so, `playbackStop` / `playbackStart`
  are not limited to the start and end of a session. Every switch of the main screen between
  Android Auto and the MMI's own screens stops or starts gal's decoder (issue #79, P5092/MU1329,
  Yandex: `hw.yield why=stop` and slog `VideoRenderer stopped (elapsedTime=00:03:22…)` at the
  same second, 40 minutes into one session, with the cluster stream running throughout). Each
  switch therefore suspends the cluster decoder. After the 3 s hold the renderer reconnects the
  tee and needs a key frame. The tee keeps the last one for only ~17 s (512 AUs / 8 MB), while
  Android Auto sends one every minute or two. Without *Android Auto cluster key frame on demand*
  the cockpit map stands still until the phone's next one, about a minute in #79. The switch asks
  the phone for one (on by default from 1.6, off with `aa_cluster.keyframe_refocus_off`): in #79's
  second log (001) the map moved again ~4 s after the switch.
  `aa_cluster_hook.log`: `hw.yield why=setup renderer=no_hw_decoder`, `hw.yield
  why=session-teardown renderer released the decoder in N ms`, and from 1.6 the wait itself,
  `tee.client keyframe after N ms (the tee had none: waited for the phone's next one)`.
- **Process-wide OMX core init (`altscreen_render/omx_core.c`).** Qualcomm's `OMX_Init()` spawns a
  `libdiag` `waitfor_diag` thread and QNX channel polling for `/dev/diag` (absent on MHI2Q), and
  `OMX_Deinit()` never tears them down. Cycling `OMX_Init()` / `OMX_Deinit()` on every suspend/resume
  leaked a `waitfor_diag` thread each time (12 threads / 468 s CPU in systracker `log.268`).
  `altr_omx_core_acquire()` now loads `libOmxCore.so` and calls `OMX_Init()` once per process;
  suspend/resume and reconnect cycle only `OMX_GetHandle()` / `OMX_FreeHandle()`, releasing the
  Venus decoder slot without leaking threads or channels.
- **Bounded starts (cooldown).** The checks above only catch failures the renderer lives to see.
  A renderer that crashes inside the decoder start, or before the first picture, would be
  restarted by `carplay_monitor.sh` and try hardware again, and each failed `OMX_GetHandle` can
  hold a decoder slot that `dio_manager`'s own decoder needs. `/tmp/altscreen_render[.aa].hwdecode.off.starts`
  counts starts with no picture and no clean close: after 3 the hardware waits 30 s (software
  meanwhile, then the boot-settle reconnect), after another 3 it stays off for this boot. A
  first picture or a clean close clears the record. Idea from luka-dev/mib2q-carplay-rgi
  (`sink_omx_qnx.c`, 3 failures / 30 s).

## Plan

1. **Probe (done, results above).** GEM CarPlay-RGI -> *HW decoder probe (OMX, logs only)*.
   `altscreen_render` loads `libOmxCore.so`, opens the decoder for the 1440x540 canvas,
   sets the AVC input size and logs the output port (colour format, stride, slice height,
   buffer count/size, contiguity) and the extension indices to `/tmp/altscreen_render.log`
   (`omx_probe:` lines). No buffers, no decoding, handle freed. Save logs afterwards.
2. **Decode to screen buffers (implemented, see above; needs the car).** Window 99 with the stock format/usage for that colour format,
   `nbuffers` = output `nBufferCountActual`, `OMX_UseBuffer` on the screen buffer pointers,
   SPS/PPS as `OMX_BUFFERFLAG_CODECCONFIG`, `FillBufferDone` -> `screen_post_window` of that
   buffer. Behind a marker, FFmpeg stays the fallback.
3. Remaining stock details to read when needed: `CScreenRender::config` (window property
   sequence), `COMXVideoDecoder::configure/setOutputBuffers/parseHeaderFrame`.
