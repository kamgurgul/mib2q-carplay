# Android Auto audio on MHI2Q

**20 December 2026 · Wired P5152 baseline captured · UpMix lab builds available**

The first target is stereo UpMix on the external amplifier. The current lab hook
renders a copy of the media stream and reports measurements. Audible playback
still uses the stock stereo path. Native surround is a separate investigation.

## What we know

| Boundary | Evidence | Consequence |
| --- | --- | --- |
| Phone | [Google](https://blog.google/products-and-platforms/platforms/android/android-in-cars-updates/) and [Dolby](https://professional.dolby.com/music/dolby-atmos-for-cars/press/) announced Atmos for supported apps and cars. Google's initial list omits Audi. Neither announcement specifies the projection payload. | Verify the phone, app and receiver combination. An app badge or an Android Automotive OS playback test cannot establish what crosses the Android Auto link. |
| Receiver | In the wired 20 December capture, the hook requested 4.3, the phone replied 6.2 and stock `gal` saw 1.7. The only recorded media offer was index 0, 48 kHz, 16-bit stereo. The phone selected index 0 on channel 5 with codec 1. | The phone had no surround option in this session. Its version reply alone does not establish support. |
| Audio output | At the media attach, `mpl6_gal_ent` reported a minimum and maximum of two channels, 48 kHz, 3,072-byte fragments, 16-bit samples and SAD mask `0xc0`. | This Android Auto path remains stereo even with the CarPlay amplifier setting `external_512`. |
| Driver | The stock and six-channel builds of `deva-ctrl-qc.so` in `deploy/deva-ctrl-qc/` have identical 48-byte records for DEVA ID 5 at file offset `0xa6e34`. The [CarPlay patch](../stock-patches/deva-ctrl-qc.so.md) widens ID 4 at `0xa6e04`. | Android Auto needs its own route validation and likely a driver extension. Keep `GAL_MEDIA` (156) and its focus. CarPlay uses `DIO_MEDIA` (162) and `mpl5_dio_ent`. |

The [CarPlay audio port](../audio/README.md) provides output and DSP reference
code. Its car validation in this fork is pending. Android Auto runs in `gal`,
so leave AirPlay type 103, APAC, CarPlay timing and the CarPlay focus policy
in their existing process.

### Measured stereo baseline

Local capture `2026-12-20/001`, lines 2–16 of `tmp/aa_cluster_hook.log` and
3545–3685 of `sloginfo_mmx.txt`, covers 2,560 packets through the last summary.
Subtract the first payload from the last total to measure the interval between
summaries. The result is (20,971,520 − 8,192) / 109.196 = 191,979 bytes/s,
consistent with stereo PCM at 192,000 bytes/s. No timestamps ran backwards.
The ACK counters stayed zero and no final stop was logged. We cannot infer
ACK latency or total session duration. The probe does not identify the player.

### Try the UpMix lab build

Run the host regression or cross-compile an isolated QNX hook from the repository root.

```sh
sh scripts/test_aa_upmix.sh
bash scripts/build_aa_hook.sh --upmix-lab 6
bash scripts/build_aa_hook.sh --upmix-lab 8
```

The two artifacts live in `build/aa-upmix-lab-6/` and `build/aa-upmix-lab-8/`.
The usual build and SD-card package exclude this code. In a lab build, the
[worker](../../aa_hook/aa_upmix.c) requires the same pinned receiver and opt-in
probe as below, plus a valid installed `/mnt/app/root/hooks/scene_masknet_c.bin`.
Use 6 for the stock 5.1 profile or 8 for the upgraded J525 5.1.2 profile.
The choice selects DSP geometry only. It never requests more channels from the phone.

The worker processes copies of confirmed index-0 stereo PCM with the Natural
preset and bass assist. Three 2,048-frame packets produce eight 768-frame
periods. A full or busy four-packet queue drops the copy. A new stream, dropped
copy or timestamp discontinuity resets the DSP and partial period before reuse.
Only the stock receiver writes audio and acknowledges frames. No PCM is saved.

Look for `audio.upmix shadow` in the same log after eight periods and every
512 periods thereafter. Check `drops`, `resets`, and `late` (DSP calls over
16 ms). `worst_us` measures the DSP call, excluding queue delay and output I/O.
`peak_q31` lists cumulative absolute peaks in L, R, C, LFE, Ls, Rs, TFL, TFR
order. Height slots stay zero for 5.1. These measurements describe synthesized
audio in memory. Confirm CPU headroom on QNX and [verify the output route](#3-prove-the-audi-route-independently)
before enabling audible playback.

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

A December [Amazon Music observation in a Mahindra XEV 9e](https://www.androidauthority.com/android-auto-dolby-atmos-3746240/)
makes that app a candidate for a comparison run. The report shows a badge and
a listening impression. It provides no capture of the transport. Android's
[spatialization API](https://developer.android.com/media/grow/spatial-audio)
describes the active phone route. It cannot verify independent channels at GAL.

The [community protocol reference](https://github.com/mrmees/open-android-auto/blob/main/docs/protocol-reference.md)
identifies codec 1 as PCM and describes repeated configurations containing rate,
depth and channel count. A count alone leaves speaker order unresolved. First
compare the same app and phone against the current stereo offer, then vary only
the offer on the bench. Keep UpMix disabled during native channel tests.

Generate a 12-second reference with FFmpeg. Each two-second window contains a
one-second burst on just one channel, in L, R, C, LFE, Ls, Rs order. Check the
incoming PCM before any DSP for the same separation. A player can downmix a
local 5.1 file before projection.

```sh
mkdir -p build
tones=
i=0
for hz in 440 550 660 60 770 880; do
    tones="${tones}${tones:+|}0.05*sin(2*PI*$hz*t)*between(t\,$i.5\,$((i+1)).5)"
    i=$((i+2))
done
ffmpeg -v error -f lavfi -i "aevalsrc=$tones:s=48000:d=12:c=5.1(side)" \
    -af 'afade=t=in:st=0.5:d=0.02' -c:a pcm_s16le -n build/aa-51-channel-id.wav
```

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
