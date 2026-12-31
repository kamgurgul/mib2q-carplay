# Android Auto audio on MHI2Q

**23 December 2026 · Wired P5152 stereo and 5.1.2 writes confirmed**

The standard build and timing trials play stereo. The separate 1.8
[output trial](#experimental-wired-512-output) can send SCENE UpMix to the
GAL media device on a matched external J525 installation. The physical route
still needs validation. Native surround is a separate investigation.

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

### Test track and Spotify, capture 002

The wired session selected codec 1, index 0 on channel 5 again. GAL reported
986 packets of 8,192 bytes over 42.121 seconds, consistent with 48 kHz S16
stereo. The log does not separate the test track from Spotify. In
`tmp/aa_cluster_hook.log` (lines 3–21), the last worker report covers 2,560
periods (40.96 seconds). All eight synthesized slots had nonzero peaks.
There were zero copy drops or resets and one render over 16 ms (17,122 µs).
There is no final worker report for the rest of the session.

In `sloginfo_mmx.txt` (lines 4462–4546, 4625 and 4705), GAL still had a
two-channel device with 3,072-byte periods and a 30,720-byte DMA buffer.
It set and read the SAD before CSD attach. The active mask was `0xc0` and
the bitrate was 1,536,000 bit/s. GAL reported zero FIFO and renderer
underruns. The installed driver hash in `audio/files.txt` matches the
CarPlay 5.1.2 build. That build leaves the GAL media record at stereo.
The eight peaks establish DSP activity only. Speaker output and native
surround from the phone remain unverified.

### GAL write timing, capture 003

The 1.7 diagnostic logged three stereo sessions on P5152. The first two
reported zero FIFO and renderer underruns. The third was still running at
the last report. The six-channel attach in the gap belongs to the internal
media device `mpl1_int_ent`. GAL returned to two channels on `mpl6_gal_ent`.
See `sloginfo_mmx.txt` lines 4078, 4250, 4321–4373 and 4455–4577.

The QSA plugin accepted 5,760 writes through the last summary. The totals
match 2,048 stereo frames per write and 15,360 periods of 768 frames each.
The render worker reported no drops or calls over 16 ms. Its longest call
took 14.101 ms. Yet the two-period trial recorded 7,682 simulated fallbacks
out of 15,354 decisions after priming (`tmp/aa_cluster_hook.log` lines
34–36, 87–89 and 125–127).

A worker can start only after GAL finishes the write containing the last
input frame. Its deadline is the start of the write containing the first
output frame. With two periods of buffering those can be the same write.
Replaying the batch sizes with immediate completion accounts for 7,680 of
the misses. Four periods leave 2,304 frames between input completion and
output start, so they always fall in different 2,048-frame writes.

The [1.8 host regression](../../tests/aa_route_test.c) uses 1,143, 2,664
and 1,953 synthetic writes, with four priming periods per session. It checks
15,348 decisions for each layout and separately forces a missed deadline
across a split period. The simulated cadence cannot establish scheduling
headroom on QNX.

### Capture 004 with four periods

The 1.8 diagnostic recorded 2,930 writes through the first stop. The last
summary during the second session reached 3,842 writes, 10,230 ready periods
and zero simulated fallbacks. One copy was dropped, one result went stale
and one render took 18.129 ms in the first 512 periods. Those counts held
through the second session (`tmp/aa_cluster_hook.log` lines 13–18, 66–69
and 85–87). The diagnostic still played stereo. A dropped copy restarts
priming, so zero simulated fallbacks alone cannot rule out interruptions.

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

### Measure timing at the GAL writer

Build the [QSA observer](../../aa_hook/aa_route.c) separately. Use the existing
stereo GAL driver and the same model, receiver and probe switch as above.

```sh
bash scripts/build_aa_hook.sh --route-lab 8
bash scripts/build_aa_hook.sh --route-lab 6

# Complete 1.8 diagnostic package for the upgraded J525
AA_ROUTE_LAB=8 bash scripts/build_release.sh
```

The diagnostic ZIP ends in `-aa-route8.zip` or `-aa-route6.zip` and includes
only the matching hook from `build/aa-route-lab-{6,8}/`. The standard stage
and ZIP retain the existing export list. The diagnostic variant feeds
SCENE from accepted writes to `mpl6_gal_ent`
instead of phone packets. GAL retains its original buffers, return values
and timing control. The observer copies only whole stereo frames after a
successful write. It ignores other devices and resets its trial on gaps,
reconfiguration, prepare, flush or close. It never writes to the device.

Enable the Android Auto cluster map and the audio probe before connecting over
USB. Play, pause, seek, resume and disconnect. Save the logs and compare these
cumulative counters in `tmp/aa_cluster_hook.log` across the session.

- `audio.route` shows the params API (1 raw, 2 plugin), fragment and
  requested write sizes, short writes, errors and rejected formats. Zero
  writes means the observation path needs investigation.
- `audio.playout shadow` reports `lead_periods=4` and `delay_frames=4096`.
  Four 768-frame periods plus 1,024 frames of SCENE latency give a
  simulated delay of 85.33 ms. The
  deadline is the start of the first write for each period. A render that
  finishes while that write blocks is late. After priming, `ready` counts
  usable periods and `fallback` counts periods that would need equally
  delayed stereo on L/R. `stale` counts discarded results. `pending` is
  the partial input in frames. None of this delay is added to playback.
- Compare `audio.upmix shadow` drops, resets and worst render time against
  captures 002 and 003. Require sustained output without misses under load before
  considering live output. The host regression simulates stalls and short
  writes with both layouts.

### Experimental wired 5.1.2 output

```sh
bash scripts/build_aa_hook.sh --output-lab 8
AA_UPMIX_OUTPUT=8 bash scripts/build_release.sh
```

Only `-aa-output8.zip` pairs the [output hook](../../aa_hook/aa_output.c)
with a request to widen the GAL record. The installer checks the P5152
receiver, hook and model hashes, active driver and calibration, original
backups, receipts and upgraded amplifier. It verifies the new driver hash
before activating it. The package ships no driver image. See
[Install and remove the output package](#install-and-remove-the-output-package).

The trial uses the cluster hook, the installed output policy and the
confirmed index-0 PCM stream. It skips wireless mode and runs independently
of the GEM audio probe switch. GAL retains its handle, playback pacing and
focus. The hook checks the name, native capabilities, stereo request,
eight-slot readback and PCM metadata. If wide preparation fails it attempts
to restore stereo. Unknown metadata or a failed restore blocks writes on
that handle. The driver change persists until the standard package is
reinstalled.

GAL sees stereo byte counts. Only accepted frames advance the timeline.
At each period boundary the writer selects the completed SCENE block or
falls back to equally delayed L/R, with zeros in the other slots. Both
paths have 4,096 frames of delay. A missed input copy restarts the worker
timeline while the stereo delay continues. A stop clears the stream and
silences remaining writes on the wide handle.

Capture 005 confirmed the output policy and matching driver file. The
first stream ended with `refused=1`, `last_issue=geometry` and no UpMix
frames. The capture ended during the second stream. The original check
required fixed device limits, and the log omitted the values that failed.
QSA can advertise [a range of supported widths and fragment sizes](../../tools/qsa-emu/README.md).
The trial now checks that the advertised ranges include eight channels,
48 kHz and 24,576 bytes per fragment. It still requires S32_LE support
and exact setup readback.

Capture 006 showed fixed eight-channel limits at 48 kHz. GAL requested
16-bit stereo with a 24,576-byte fragment, matching the native device
fragment. The hook rejected this as `client_fragment` before rendering
any UpMix audio. The MMX log also recorded two buffer underruns during
stereo playback. Check for recurrences independently of UpMix activity.

The hook now accepts the 3,072-byte stereo and 24,576-byte native fragment
requests. Both paths use 768 frames per period. The device must confirm
eight S32_LE slots and a 24,576-byte fragment. GAL sees a 3,072-byte
stereo period while UpMix is active. Recovery resubmits GAL's original
request and checks the stereo format and returned fragment size.

Check `audio.caps` in `tmp/aa_cluster_hook.log` after a USB connection.
The `req_` fields describe GAL's original request. The ranges and format
mask come from the device. A nonzero `caps_rc` means the capability query
failed. The `result` field identifies the first failed check. A result of
`configured` precedes metadata and playback preparation. For a short test,
play for 30–60 seconds, disconnect and save logs before rebooting.

Check `audio.output` in the numbered capture. `opened` counts successful
wide prepares, `wet_frames` counts accepted UpMix frames, `priming` counts
frames while filling the pipeline and `dry_frames` counts subsequent stereo
fallback. `gaps` records missed input copies. Check `refused`, `rollback`,
`errors`, `busy` and `short` before interpreting peaks. `last_issue` identifies
the latest configuration or write failure across the session. The [host
regression](../../tests/aa_output_test.c) uses a simulated QSA device.
Actual speaker assignment and focus changes still need separate tests.

Capture 007 showed eight successful starts and 6,662,144 accepted UpMix
frames through the last report. No short writes, errors or stereo fallback
frames were reported. Playback sounded normal in the car.

#### Install and remove the output package

The package changes the GAL media driver configuration on the unit. Keep the
matching standard package at hand before you start. Speaker order and focus
recovery still need verification.

1. Start from a working standard installation with CarPlay 5.1.2 audio: GEM
   status shows `AUDIO_AMP_MODE=external_512`. Leave the Android Auto cluster
   map ON.
2. Install `mib2q-carplay-1.8-aa-output8.zip` from the
   [1.8 release](https://github.com/kamgurgul/mib2q-carplay/releases/tag/v1.8) like a
   [normal release](../../README.md#install) and reboot. The installer refuses
   a unit whose receiver, driver, calibration, model or backups don't match.
   Installers older than 1.8 may reject the new driver receipt.
   There is no 1.9 version. Installing the standard 1.9 package removes the UpMix.
3. Park, set the volume low and connect over USB. The package turns on Natural
   UpMix by itself. Buffering and DSP add 4,096 frames (85.33 ms at 48 kHz).
4. Check music, pause, seek, navigation prompts and reconnecting. Stop if
   playback is silent, distorted or loses focus.
5. Save logs from the CarPlay-RGI page. In `tmp/aa_cluster_hook.log`, check
   `audio.output` for `opened` and increasing `wet_frames`. Check `refused`,
   `rollback`, `errors`, `dry_frames` and `gaps` for problems. Accepted frames
   alone cannot establish which speakers played.

To remove it, install the matching standard package with its full setup
(`carplay/` and `mod/`) and reboot. This restores the CarPlay-only driver
profile and replaces the experimental hook.

### Compare stereo and UpMix

**GEM → CarPlay-RGI → Android_Auto_audio** has two independent switches.
**Wired Android Auto UpMix** defaults to ON. OFF leaves GAL playing stereo
with the installed driver. **Audio measurements** defaults to OFF. The status
page shows the saved settings. Changes apply on the next USB connection.

1. Park, keep the Android Auto cluster map ON and leave the audio probe OFF.
   Enable **Audio measurements** and switch **Wired Android Auto UpMix** OFF.
2. Connect over USB and play a familiar 30–60 second passage. Disconnect and
   select **Save logs to SD** before rebooting.
3. Switch UpMix ON, reconnect and replay the same passage. Keep the volume,
   EQ and normalization settings unchanged. Disconnect and save logs again.
4. Switch measurements OFF and reconnect for everyday use.

Compare the `audio.measure` readings in both captures for loudness, peaks and
channel balance, as described below. They measure the digital signal before
the amplifier. Physical speaker levels require a microphone.

### Measure wired playback

Follow [Compare stereo and UpMix](#compare-stereo-and-upmix)
on the output package. The hook reads `/mnt/app/root/aa_upmix.off` and
`/mnt/app/root/aa_audio.measure` at startup. Both markers are absent by
default. Check `audio.options` for the active choices. The separate audio
probe controls negotiation diagnostics.

The [meter](../../aa_hook/aa_meter.c) copies accepted media frames into a
bounded queue. A worker computes statistics and logs a window every ten
seconds at 48 kHz. In wide mode it skips the initial 4,096 frames and
compares the output with the corresponding delayed input. A stream change,
a gap or shutdown can produce a shorter window. No PCM is saved.

| Log field | How to read it |
| --- | --- |
| `mode`, `epoch`, `frames`, `skipped_frames` | Prefer 480,000-frame windows from the same passage. An increase in the cumulative skipped count means the meter missed samples. Check playback errors separately in `audio.output`. |
| `input_lufs`, `output_lufs` | Estimated gated loudness for each window using [ITU-R BS.1770-5](https://www.itu.int/dms_pubrec/itu-r/rec/bs/R-REC-BS.1770-5-202311-I%21%21PDF-E.pdf) K-weighting. Stereo reports input only. Output assumes the nominal 5.1.2 layout with surround weights of 1.41 and excludes LFE. Silence and windows shorter than 400 ms read −160. |
| `input_corr`, `front_corr`, `surround_corr`, `height_corr` | Pair correlation from −1 to +1. A silent channel gives zero. |
| `rms_dbfs`, `peak_dbfs`, `crest_db`, `full_scale` | Per-channel RMS, sample peak, peak minus RMS and count of full-scale samples. Full-scale hits warrant inspection. This is not a true-peak measurement. |
| `bands_dbfs` | Approximate low, mid and high levels from first-order splits at 200 Hz and 4 kHz. |

Check `wet_frames` and `dry_frames` alongside wide readings, since the
eight-slot signal can include delayed stereo fallback. These measurements
cannot verify amplifier processing, speaker placement or cabin loudness.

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
   select **Android_Auto_audio → Android Auto audio probe ON / OFF**. Confirm the message says ON.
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

### Emulator only

The [offline builder](../../scripts/build_aa_driver_lab.py) verifies the
stock hash, reproduces the selected CarPlay profile and checks its hash
and three adjacent device records. It copies that profile’s geometry to
the GAL media record alone. Both candidates use 48 kHz, 24 significant
bits in S32_LE and 768 frames per 16 ms period.

| Slots | Bytes per period | Ten-period DMA target | SAD mask |
| --- | ---: | ---: | --- |
| 6 | 18,432 | 184,320 | `0xfc` |
| 8 | 24,576 | 245,760 | `0xff` |

```sh
# Cross-compile the guest probe and build the matching data-table candidate
bash scripts/build_aa_bench.sh 6
bash scripts/build_aa_bench.sh 8

# With the QNX guest BSP and extracted firmware under AUDI_WORKSPACE
QSA_GAL_LAB=6 bash tools/qsa-emu/build_ifs.sh
QSA_GAL_LAB=8 bash tools/qsa-emu/build_ifs.sh
```

The [emulator](../../tools/qsa-emu/README.md) image is
`build/aa-route-lab-{6,8}/qsa.bin`. Keep `gal_probe`, `deva-ctrl-qc.so.bench`
and the guest image off the SD card and head unit. The installer does not
use them. Building the artifacts or passing the host mocks does not
establish that the driver accepts the new geometry.

The [guest probe](../../tools/aa-lab/gal_probe.c) checks card 0, playback
index 4 by name. It opens a stereo client, a wide client, then stereo again,
even after a failed trial. It checks native capabilities independently of
plugin readback, updates and reads back PCM metadata before prepare, then
writes one low-level marker per slot and drains playback. Look for
`GAL bench stereo_before=1 wide=1 stereo_after=1`. Inspect the device logs
for the actual DMA geometry and conversion. The guest lacks Audioman, so
even successful writes can go to a silent route.

### Before deployment

Confirm [live routing](../audio/QNX_AUDIO_TOPOLOGY.md), active DMA,
CSD channel map, metadata after focus returns and speaker placement on a
verified external amplifier. Keep stock, internal and unknown systems on
their existing paths. The trial uses the installer's existing staged writes,
receipts and backups. Test the matching standard package for recovery on
the target hardware before general deployment.

**Exit test** — Confirm each input reaches the expected output in order
`L R C LFE Ls Rs` (plus `TFL TFR` for 5.1.2), at normal pitch and timing. Verify ordinary stereo also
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
