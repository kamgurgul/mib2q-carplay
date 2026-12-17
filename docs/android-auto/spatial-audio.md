# Android Auto spatial audio plan

**Media probe implemented · 16 December 2026 · MHI2Q · car validation pending**

Start with wired Android Auto on P5152 / MU1329 and an external amplifier.
The first playback target is **discrete 5.1 music**. Keep stereo as the default.
Treat 5.1.2, wireless playback and stereo UpMix as separate milestones.

**First decision** — Can a phone deliver independent channels or a supported
spatial bitstream over Android Auto projection? Collect evidence before changing
the installed audio driver. If the source stays stereo, the existing SCENE engine
could provide an optional UpMix feature. That result would still be stereo at
the source.

## What we know

| Boundary | Evidence | Consequence |
| --- | --- | --- |
| Phone | [Google](https://blog.google/products-and-platforms/platforms/android/android-in-cars-updates/) and [Dolby](https://professional.dolby.com/music/dolby-atmos-for-cars/press/) announced Atmos for supported apps and cars. Google's initial list omits Audi. Neither announcement specifies the projection payload. | Verify the phone, app and receiver combination. An app badge or an Android Automotive OS playback test cannot establish what crosses the Android Auto link. |
| Receiver | In local run 020, `aa_cluster_hook.log` shows the [cluster hook](../../aa_hook/aa_hook.c) requesting 4.3, the phone replying 6.1 and stock `gal` seeing 1.7. | Record all three versions. The reply alone says nothing about the negotiated audio format. |
| Audio output | In `carplay_logs/carplay_logs_aa/020/sloginfo_mmx.txt`, lines 4222–4250, 4355, 4395 and 4411 show `mpl6_gal_ent`, 48 kHz, stereo, 16 bits, 3,072-byte fragments, SAD mask `0xc0` and the CSD attachment. | This establishes the Audi output baseline. We still need the phone's selected configuration. |
| Driver | The stock and six-channel builds of `deva-ctrl-qc.so` in `deploy/deva-ctrl-qc/` have identical 48-byte records for DEVA ID 5 at file offset `0xa6e34`. The [CarPlay patch](../stock-patches/deva-ctrl-qc.so.md) widens ID 4 at `0xa6e04`. | Android Auto needs its own route validation and likely a driver extension. Keep `GAL_MEDIA` (156) and its focus. CarPlay uses `DIO_MEDIA` (162) and `mpl5_dio_ent`. |

The [CarPlay audio port](../audio/README.md) provides output and DSP reference
code. Its car validation in this fork is pending. Android Auto runs in `gal`,
so leave AirPlay type 103, APAC, CarPlay timing and the CarPlay focus policy
in their existing process.

## 1. Observe one complete session

The [media probe](../../aa_hook/aa_audio_probe.c) is off by default. It runs
inside `gal` when the cluster hook starts with a pinned P5152 profile and matching
audio symbols. P5087 shares the P5152 pin, as described in
[receiver profiles](firmware-porting.md). Start with P5152 over USB.
The probe leaves the advertised formats, ACKs and playback path under stock
receiver control. It does not enable multichannel audio.

### Capture a baseline

1. Install both the updated `libaa_cluster_hook.so` and the updated GEM menu.
   With a complete release card, run **M.I.B. → Advanced Settings → Run Custom
   Script** and reboot the MMI. The GEM **Install / update CarPlay** button
   alone leaves the old menu in place. See [installation](../deploy/install.md).
2. Open **GEM → CarPlay-RGI**. Leave **Android Auto cluster map** on and
   select **Android Auto audio probe ON / OFF**. Confirm the message says ON.
   **Cluster video status** shows the saved setting for the next connection.
   The switch defaults to OFF and persists across reboots. General verbose
   logging is optional.
3. Connect the phone, play the test sequence below and disconnect. Use
   **Save logs to SD**. In the numbered capture directory, run the following
   on the development machine.

   ```sh
   grep ' audio[.]' tmp/aa_cluster_hook.log
   grep -E 'mpl6_gal_ent|pcm format =>|convert_sad_header_to_csd: media_type' sloginfo_mmx.txt
   ```

4. Select **Android Auto audio probe ON / OFF** again and confirm OFF.
   The switch toggles `/mnt/app/root/aa_audio.probe`. Each new `gal` process
   reads it once, so reconnect if the phone is still connected.

### Read the trace

| Event | Interpretation |
| --- | --- |
| `audio.probe` and `audio.version` | Check for `enabled` and the requested, phone and receiver versions. `disabled reason=audio_abi` leaves the audio probe off. |
| `audio.config` → `audio.discovery` | Match the local slot to the media service and codec. Each configuration has an index, sample rate, bit depth and channel count. |
| `audio.open` → `audio.setup` → `audio.start` | Match the service to its channel, then use the selected index on that channel to look up the offer. A missing event means the capture is incomplete. |
| `audio.stats` | Cumulative packet count, payload bytes excluding the ID and timestamp, first and last raw timestamps, largest forward step, backwards jumps, acknowledged frames and longest gap between successful ACK calls. Compare two periodic summaries within the same uninterrupted session to estimate bytes/s using the log clock. |
| `audio.metadata` or `audio.invalid` | Message ID and length only. A malformed setup or start leaves the previous diagnostic state intact. |

The probe tracks up to four media sinks. It logs the first data packet, every
512th packet and playback boundaries, with a 128-line budget for media events
per process. It saves no samples, titles or raw configuration blobs. Use the
`mpl6_gal_ent` attach window to distinguish the matching driver lines from
other sources. Direct QSA write timing, speaker layout and channel independence
remain unverified. Keep a sanitized trace for replay alongside the
[synthetic host test](../../tests/aa_audio_probe_test.c).

**Exit test** — Play a stereo reference, a locally generated 5.1 identification
track and an Atmos-labelled track in a compatible app. Include a prompt, pause,
seek and reconnect. Record phone model, OS, AA build, app version, content and
transport. Confirm the probe leaves discovery bytes, flow control and playback
unchanged. A stereo result with a stereo-only offer is inconclusive.

## 2. Establish what the phone can send

Use a bench receiver that can consume or discard test media and acknowledge it
at the right cadence. Keep unknown formats away from the stock stereo renderer.
Where available, compare the same phone, app and track on a known working
projected Atmos system. Use authorized diagnostics to compare offers and selections.

The community [AV channel](https://github.com/mrmees/open-android-auto/blob/main/oaa/av/AVChannelData.proto)
and [audio configuration](https://github.com/mrmees/open-android-auto/blob/main/oaa/audio/AudioConfigData.proto)
schemas describe repeated rate, bit depth and channel count entries. They give
no speaker order. The [start message](https://github.com/mrmees/open-android-auto/blob/main/oaa/av/AVChannelStartIndicationMessage.proto)
and [version notes](https://github.com/mrmees/open-android-auto#readme)
suggest extra audio fields from GAL 5.0 and standalone media options from 5.1.
These are experiment leads. Neither version establishes Atmos support.

| Experiment | Change one variable | Evidence to collect |
| --- | --- | --- |
| A | Replay the existing 4.3 offer | Match the baseline session and stereo control. |
| B | Preserve stereo and add a single 48 kHz, 16-bit, six-channel PCM media configuration | Record the selected index, rejection or fallback. Check frame boundaries and actual channel signals. |
| C | Repeat the same offer at 5.0 and then 5.1 in isolation | Compare start fields, media options, unsupported messages and session stability. Keep the production version unchanged. |
| D | If a working reference differs, reproduce its documented or observed audio capabilities one at a time | Identify the minimum compatible negotiation. Check for additional services, layout metadata or encoded formats. |

For 48 kHz 16-bit PCM, expect 192,000 bytes/s stereo or 576,000 bytes/s
for six channels, excluding headers. Confirm the mapping with timed bursts
unique to each input channel, including a low-frequency LFE burst. Measure
per-channel energy and correlation before any DSP. A six-slot buffer can
contain duplicated stereo or silence. Verify real app playback separately.

| Observed input | Decision |
| --- | --- |
| Independently verified multichannel PCM | Implement the measured channel map and proceed to phase 3. |
| Encoded stream | Identify framing, codec and metadata. Verify availability of a compatible decoder and renderer on QNX, distribution terms, CPU and latency before advertising support. Verify any decoded 5.1 bed separately from Atmos rendering. |
| Only stereo, unsupported format or inconclusive results | Keep native support experimental. Record the tested combinations and missing evidence. Pursue phase 3 only if choosing to deliver stereo UpMix independently. |

## 3. Prove the Audi route independently

Use a reversible lab build on an external six-channel system. Keep
`stock`, `internal`, unknown drivers and unverified amplifier configurations
on their existing paths. Start with low-level synthetic channel IDs during a
real, parked Android Auto media session with entertainment focus.

1. Extend [the patcher](../../deploy/binpatch/binpatch.py) with a separately
   selectable combined CarPlay and GAL variant built from verified stock.
   Check signatures against the original image, including adjacent records.
   Preserve existing CarPlay changes and every unrelated device. Keep installer
   checksums, backup verification, atomic activation and uninstall coverage.
2. Prototype the [existing 5.1 geometry](../audio/DISCRETE_5_1_ROUTING.md)
   on `mpl6_gal_ent`. Target 48 kHz, six S32_LE slots with 24 significant
   bits, 768 frames per 16 ms period, `0x4800` bytes per fragment and
   `0x2d000` bytes for ten fragments. Verify format support, static minima,
   active DMA, CSD channel map and buffer size together. The current GAL
   device uses 16-bit samples. Changing only the channel count risks wrong
   playback speed or an invalid period size.
3. Trace GAL's own `DCMD_PCM_SET_SAD_METADATA` on the media handle.
   Preserve unrelated fields. Verify six active channels (`asad=0xfc`) and
   matching sample width at CSD attach and after focus returns. The existing
   CarPlay metadata callbacks are specific to DIO.
4. Use [QSA emulation](../../tools/qsa-emu/README.md) for geometry checks
   (playback index 4, DEVA ID 5). Confirm [live routing](../audio/QNX_AUDIO_TOPOLOGY.md)
   and speaker placement in the car. Account for the amplifier's own mixing.

**Exit test** — Confirm each input reaches the expected output in order
`L R C LFE Ls Rs`, at normal pitch and timing. Verify ordinary stereo also
plays with the AA hook disabled or missing while the modified driver is
installed. If it fails, block deployment until stereo compatibility is solved.
Test restoring the previous driver and policy after reboot.

## 4. Integrate media playback and controls

- Keep one writer for GAL media. Prefer the stock renderer if it preserves
  the negotiated frames. Otherwise adapt at the media sink before stereo
  conversion, with bounded buffering and exactly one owner of ACKs. Preserve
  timestamps, backpressure and partial-write accounting. Flush queued data
  on stop, seek, focus loss, configuration change and disconnect.
- Map validated inputs into the fixed output layout. Bypass SCENE for discrete
  audio. For stereo, preserve L/R by default and optionally reuse
  [SCENE](../../hook/audio/stereo_upmix.h) with its latency accounted for.
  If a format becomes unusable, stop that stream and request stereo or reconnect
  with the original offer. Never reinterpret encoded bytes as PCM.
- Gate audio independently of video in [aa_startup.sh](../../deploy/smartphone_integrator/aa_startup.sh)
  and `aa_hook.c`. Preserve the wireless shim with the map off. Require a
  verified audio installation and receiver profile before adding any offer.
  Keep the original AA path with `AUDIO=0` and CarPlay intact with `ANDROID_AUTO=0`.
- Add an AA-specific opt-in and publish session-scoped format state using
  the existing [AA bridge](../../java_patch/com/luka/carplay/aa/AaBridge.java)
  pattern. Clear stale state on disconnect or owner change. Show the verified
  source format separately from UpMix. Keep CarPlay settings and last-source
  behavior independent. Reserve an Atmos indication for verified Atmos playback.

## 5. Release criteria and later work

- **Host** — Add negotiation, fallback, channel permutation, partial writes,
  teardown and stale-state tests to [the suite](../../scripts/run_tests.sh).
  Cover unrecognized binaries, installer rollback and the existing AA launcher,
  wireless, audio interposer and Java profile tests.
- **Parked vehicle** — Run a 30-minute wired session with zero new underruns,
  stuck focus, drift or receiver restarts. Exercise stereo ↔ 5.1, navigation
  ducking, Assistant, phone calls, FM, USB disconnect, ignition restart and
  switching to CarPlay. Compare cluster video, CPU and audio latency to stock.
  Repeat with the map off and with the feature disabled.
- **Wireless** — Repeat under dual-display load. Six-channel 48 kHz S16 PCM
  alone needs 4.608 Mbit/s before framing. Check queue depth, ACK timing and
  reconnects. Enable wireless independently after it passes.
- **5.1.2** — Require verified height signals or a validated renderer and the
  existing `external_512` B&O J525 firmware, driver and calibration combination
  extended for GAL. Verify TFL/TFR individually. Eight channels may represent
  7.1, so channel count alone cannot identify height speakers.
