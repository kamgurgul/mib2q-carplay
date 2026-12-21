# Spatial Audio, Dolby Atmos and UpMix

Ported in 1.7 from [luka-dev/mib2q-carplay-rgi](https://github.com/luka-dev/mib2q-carplay-rgi)
(`main` at `5de7216`) with selected playback and height fixes from
[MHI2Q-2026-12-19](https://github.com/luka-dev/mib2q-carplay-rgi/releases/tag/MHI2Q-2026-12-19)
(`d20ac09`). For upstream's original audio documentation, start at
[README.upstream.md](README.upstream.md). It covers the research, the measurements and the
DSP. [Upstream material](#upstream-material) lists the rest that was copied with it. This page covers what the fork ships,
where it differs from upstream and how to check it on a unit. In-car testing in this fork
is pending.

## What it does

| Feature | Needs | What you get |
| --- | --- | --- |
| **Spatial Audio** | External amplifier (Bang & Olufsen or Bose) | Apple Music Spatial Audio tracks as discrete 5.1 over CarPlay's buffered stream (APAC decoder `libcarplay_apac.so`) |
| **Dolby Atmos 5.1.2** | B&O J525 with upstream's [custom amplifier firmware](../../amp_upgrade_SWUP/README.txt) | Discrete 8-channel 5.1.2 with the A-pillar height speakers |
| **UpMix** | External amplifier | Stereo apps (Spotify, YouTube Music…) spread to 5.1 by the `SCENE` renderer and its mask net (`scene_masknet_c.bin`): **Off**, **Normal**, **Intense**, **Natural** (default) |
| **Sound processing profiles** | External amplifier | **Sound → Sound effects → Sound processing**: separate surround and 3D/height settings for **General** (radio, media, Bluetooth), **CarPlay 2.0**, **CarPlay 5.1** and **CarPlay 5.1.2** |
| **Format badges** | External amplifier | **2.0**, **5.1** or the Dolby Double-D in the Now Playing bar and the Entertainment drawer while CarPlay plays |
| **Amplifier controls** | External amplifier | **Subwoofer** unlocked where the amplifier has one; Bose shows the AudioPilot switch, B&O a level control |

Cars with the MMI's built-in amplifier play stereo as before. **Spatial Audio** and
**UpMix** stay visible in CarPlay settings but are greyed out, and the Infoline says why.

## Settings

Open **Connection manager → Options → CarPlay settings → Audio**. Spatial Audio
starts on. Reconnect the iPhone after changing it. The other controls apply live.
On a 5.1.2 amplifier, a Dolby badge beside Spatial Audio identifies the installed
output mode. The Now Playing badge follows the current track.

| Control | Effect |
| --- | --- |
| UpMix | Natural keeps more of the stereo mix in front and adds no minimum rear fill. Normal and Intense can reduce their extra rear fill when it would pull a centered sound to one side. Off sends stereo to the front pair. |
| Center level | −2, 0 or +2 dB on the synthesized center channel. |
| Bass assist | −2, 0 or +2 dB on the extra low-frequency channel. The positive step is limited to +1 dB for detected Bose amps on the six-channel profile. |
| Listening position | All seats leaves the balance unchanged. Front left or Front right reduces the nearer front channel by 1.5 dB. This is a level adjustment only. |
| Volume matching | Optional for buffered music. With no valid SoundCheck metadata, measure main-channel RMS excluding LFE, then reduce loud passages by up to 6 dB after a two-second warmup. Quiet passages get no boost. |
| Peak protection | Optional for buffered music. A linked limiter uses 4× interpolation and a −1 dBFS target. It checks up to 64 buffered frames together and includes the previous seven output frames at each boundary. It adds no playback delay. A separate true-peak meter may measure a different peak. |

Center, bass and seat adjustments apply only to stereo UpMix. Both optional
buffered controls default off. They apply across stereo, 5.1 and 5.1.2, independently
of UpMix. Calls and navigation keep their existing audio paths.
At a track change without new loudness metadata, the previous SoundCheck gain
returns to unity over 20 ms, even with volume matching off.
Use **Sound → Sound effects → Sound processing** for the separate height and surround
profiles. Keep the 5.1.2 height setting at its existing value for the first comparison.

Settings live under `/mnt/app/root/`. The `carplay_spatial.off` marker disables Spatial
Audio. `carplay_upmix` values 0, 1, 2 and 3 mean Off, Normal, Intense and Natural.
With no file, Natural replaces the previous Intense default. The other overrides are
`carplay_upmix_center`, `carplay_upmix_bass`, `carplay_upmix_seat`, `carplay_match` and
`carplay_peak`. Java replays the level and controls together on every hook connection.
The original one-byte level command remains valid. The amplifier profile stays under
installer control.

### Checking the upgraded J525

Open **CarPlay-RGI → Installed version, audio and cluster video status** in GEM while
a track plays. The installer mode should be `external_512`. A stereo track can show
`input=2.0 output=8ch`. Check for `input=5.1.2 output=8ch` with a known discrete track.
The channel counts describe the digital route. They cannot verify the speaker wiring.

To check the first track, start a fresh CarPlay session with a known 5.1.2 track
before playing stereo. Listen for both height channels. If logging is enabled,
look for `SAD metadata (cold_buffered)` with `8ch/24bit/48000Hz`, `asad=0xff`
and `rc=0`. That confirms the driver accepted the eight-channel layout. Repeat
after a stereo track to compare. For stereo UpMix, toggle height while music
plays and listen for a smooth transition with no interruption in the other speakers.

`buffered_rail_catches` counts interventions by the final sample guard and
`peak_attacks` counts interpolated limiter attacks since the hook started. Neither
counter measures clipping in the amplifier. A realtime deadline fallback shows
`guard_bypass=1`. Reopen the status page to refresh the snapshot. When idle,
the route describes the last playback session. Settings still update once a
second. Center and bass steps of −1, 0 and 1 mean lower, neutral and higher.

## Navigation prompts

An audiobook can pause while the iPhone speaks directions. The HMI delays media teardown
and focus release during a duck or an open navigation output (`ann3_dio_ann`). It allows
1.5 seconds for the player to resume after the prompt and limits a missing end event to
30 seconds. The hook passes navigation samples through at unity gain. The external
amplifier's 5 dB voice boost and limiter still apply to Siri. On built-in wireless
CarPlay the patched 48 kHz mono navigation offer maps to 48 kHz Opus.

To check on a parked unit, play an audiobook with FM as the previous source, trigger a
Google Maps test prompt and check that FM stays silent and the book resumes. Compare
speech at matched loudness, then stop playback and select the radio manually.

## Install

The installer checks the audio files before activating the wired installation.
Release builds include audio by default. The release records the build setting in
`carplay/audio.mode`. With audio enabled, all six audio files must be present and
nonempty. Older cards without this setting can have all six files or none.

`AUDIO=0 ./scripts/build_all.sh` omits the native audio module, Java audio patches
and audio menu entries. Installing this build restores verified stock files and
removes the audio policy, decoder, model and badges, even if an earlier release
left audio files on the SD card.

1. It reads the amplifier coding from RCC (`modifyE2P r FC 1`: `02` external, `01` internal).
2. **External amplifier:** it patches `/mnt/app/armle/lib/dll/deva-ctrl-qc.so` in place
   with upstream's `binpatch.py` (6-channel PCM on the entertainment stream, 48 kHz
   navigation, 24 kHz voice and calls) and keeps `deva-ctrl-qc.so.carplay-stock`. With
   upstream's 5.1.2 firmware (`/HBpersistence/SWDL/amp_512`) it installs the 8-channel
   driver and `Speaker_cal.acdb` together. A driver the patcher does not recognise stays
   stock. Without MicroPython the installer selects stock audio policy and leaves
   the driver and calibration alone.
3. It writes one line to `/mnt/app/root/hooks/carplay_audio.env`: `AUDIO_AMP_MODE=` `stock`,
   `internal`, `external` or `external_512`. `carplay_startup.sh` derives the hook's
   `AUDIO_*` environment from it. No file, or any other value, means stock audio.

**Internal amplifier: the driver stays stock in this fork.** Upstream patches it on every
unit for the 48 kHz navigation and 24 kHz call formats. This fork patches the audio driver
only where it enables Spatial Audio. A driver that an earlier installation already patched
is kept, and the hook uses the higher rates (`internal`). Uninstall restores the driver.

The installer stages the driver, calibration and policy together. If a rename fails
during activation, it rolls back the audio files already replaced. Each patched
file has a `.carplay-audio` record with checksums and sizes for the installed file
and its `.carplay-stock` backup.

Both uninstallers verify these records before restoring stock files. They leave
firmware replacements and unverified legacy files alone. If a live patch matches
its record but the backup is missing or damaged, restoration stops before changing
either file. To register a legacy backup, reinstall with audio enabled and
MicroPython available. The installer accepts it only if patching the backup
reproduces the live file byte for byte.

Uninstall also removes
`carplay_audio.env`, `libcarplay_apac.so`, `scene_masknet_c.bin` and the three badge
images in `/mnt/app/eso/hmi/lsd/images/`.

## Differences from upstream

| Upstream | This fork |
| --- | --- |
| `CMD_UPMIX` = `0x0119` | `0x011B` (`0x0119` is this fork's `CMD_ALT_HIDDEN`) |
| Spatial / UpMix in HMI storage, rows in upstream's settings screen | Files beside the other CarPlay settings, rows generated by this fork's settings screen; upstream's tone classes call the same `CarPlaySettingsUi` names (`AudioSettings`) |
| `lang_data.zip` patched for the texts (`upmix_lang.py`) | Packaged translations, 25 languages: `connectivity/<lang>.properties` and `tone/<lang>.properties` in the jar; `deploy/lang/upmix_lang.py` is the source of the generated texts and is not installed |
| `carplay.env` with every runtime knob | `carplay_audio.env` with one line; the derivation is in `carplay_startup.sh` |
| Driver patch on every unit | External amplifiers only (see above) |

`ThreeDModePatch` (the stock 3D effect is no longer reset when CarPlay connects) is ported
as `scripts/ThreeDModePatch.java`. P5152's `ThreeDMode` has the same SHA-256 as US/EU
MU1316/MU1329.

`AudioLatencyPatch` is ported as `scripts/AudioLatencyPatch.java`, with the P5152 hashes of
its four stock classes added to upstream's (the bytecode it edits is the same). It applies to
every car, whatever the amplifier:

- CarPlay speech (Siri, navigation prompts) and call audio are requested without waiting
  for the route, as stock already does for announcements. A call opens its output and the
  microphone route together. Android Auto stays stock.
- `CarPlayAudioFocusPolicy` checks which phone owns projection because Android Auto
  and CarPlay share TerminalMode focus IDs 43 and 48. A shared ID alone cannot
  request CarPlay audio on restart. When CarPlay owns the audio it stores a marker
  (HMI storage, namespace 1009, key 1017). On the next start the MMI claims
  entertainment audio for CarPlay before the radio plays, so the car stays silent until
  the phone connects. Picking another source clears the marker at once. When CarPlay lets
  go of audio (disconnect, or the phone stops playing and the radio comes back) it is
  cleared after 5 s, unless the MMI shut down first. This fork's `ReleaseAudioFocus`
  keeps its call/speech guard and calls the policy before it releases.
- The profiles learn about entertainment focus changes from the same hook.

## Files

| Path | Contents |
| --- | --- |
| `hook/audio/` | The type-103 module, QSA/AirPlay interposers, UpMix scene engine, SoundCheck, APAP crypto and navigation output notifications |
| `apac_decoder/` | Upstream's APAC decoder port, unchanged; built into `libcarplay_apac.so` and loaded with `dlopen` only for an enabled Spatial stream |
| `models/scene-masknet-c/` | The UpMix mask net weights (32,544 bytes, SHA-256 in `manifest.json`) |
| `java_patch/com/luka/carplay/tone/` | Sound processing menu and profiles, amplifier controls, format badges (upstream; `SoundControlUi` serves packaged translations) |
| `java_patch/com/luka/carplay/connectivity/AudioSettings.java` | This fork's glue: switches, amplifier watch, installer policy, the greyed-out rows |
| `java_patch/com/luka/carplay/core/CarPlayAudioFocusPolicy.java` | CarPlay as the last audio source across ignition cycles (upstream, unchanged) |
| `scripts/AudioLatencyPatch.java`, `scripts/ThreeDModePatch.java` | Build-time patches of stock classes (upstream's, on the JDK's internal ASM, P5152 hashes added) |
| `java_patch/de/audi/tghu/tone/hmi/Activator.java`, `de/audi/tghu/terminalmode/hmi/Activator.java`, `de/audi/app/terminalmode/hmi/CurrentPlayingTrackHandler.java`, `de/audi/tghu/storage/FlushValuesDict.java` | Stock class replacements (upstream); checked against P5152 |
| `deploy/binpatch/binpatch.py` | Upstream's signature patcher; the installer uses only `deva`, `deva_512` and `acdb_512` |
| `deploy/hmi/carplay_badge_*.png`, `carplay_dolby_atmos.png` | Badge images |

## Upstream material

Copied from upstream `5de7216` at the same paths, so upstream's relative links and the
amplifier tools' `ROOT/tools` and `ROOT/amp_*_SWUP` paths still resolve. Every file matched
upstream's git blob. Where this fork already had a file, the fork's version was kept, and
upstream's audio index was added as `README.upstream.md`. `.gitattributes` keeps the CRLF
SWDL metadata and the hashed evaluation exports byte for byte. Nothing below is built or
installed by this fork's scripts.

| Path | Contents |
| --- | --- |
| `docs/audio/` (beside this page) | Upstream's audio documentation: routing, the buffered path, UpMix research and evaluations, amplifier reverse engineering |
| `docs/research/`, `docs/reference/IOS_CARPLAY_SPATIAL_WIREFORMAT.md`, `docs/stock-patches/deva-ctrl-qc.so.md`, `docs/build-and-deploy/SCENE_BACKEND_DEPLOY.md`, `docs/archive/*/audio/` | The Dolby Atmos teardown, UpMix models, the virtual cabin, the spatial wire format and the driver patch |
| `docs/sources/` (audio files) | Amplifier routing and SHARC matrices, UpMix release runbooks, APAC captures, stock `Speaker_cal.acdb`, papers, the SHARC manuals, J525 wiring and the B9 S4 B&O speaker data (80 MB) |
| `amp_upgrade_SWUP/`, `amp_rollback_SWUP/` | The 5.1.2 amplifier firmware and the stock 0420 rollback, as Red Engineering Menu packages |
| `assets/soundamp/` | Evidence behind the amplifier patch: SHARC loader images, control audits and calibration runs |
| `tools/patch_amp_512_swup.py`, `extract_amp_sharc_*.py`, `inspect_amp_visa.py`, `audit_amp_*.py`, `patch_amp_dataset_and_swup.py` | Upstream builds the 5.1.2 firmware from the stock images in `amp_rollback_SWUP/` with `patch_amp_512_swup.py`; the others are the audits behind it |
| `tools/stereo-upmix-render/`, `tools/teacher-review-ui/`, `tools/cupgan-bench/` | The UpMix scene renderer's reference and fixtures, the stem review UI and a model cost benchmark for the head unit |
| `tools/soundamp-virtual-cabin/` | Python model of the amplifier DSP and the cabin, with its validation tests |
| `tools/qsa-emu/`, `tools/qsa_play.c`, `tools/csd_trace/`, `tools/cinemo-probe/` | The head unit's `io-audio` and `deva-ctrl-qc.so` under QEMU, and on-unit probes of the audio path |
| `tools/apac_probe.c`, `tools/apple_apac_oracle.c`, `tools/aac_es_to_adts.py`, `tools/pioneer_*.py`, `tools/keys/` | APAC and APAP research tools, including Apple's decoder as the oracle |
| `tools/generate_dolby_atmos_icons.py` | Generates the Dolby badge images |
| `tools/java/AudioLatencyPatch.java`, `tools/java/ThreeDModePatch.java` | Upstream's originals of `scripts/AudioLatencyPatch.java` and `scripts/ThreeDModePatch.java`, without the P5152 hashes |
| `apac_decoder/tests/`, `bench/`, `reference/`, `tools/` | The decoder's unit tests and fixtures, the real-time benchmark, reference material and the capture harness |
| `deploy/deva-ctrl-qc/` | Upstream's stock and patched `deva-ctrl-qc.so` and `build_final.py`, which reproduces the patch; the installer uses `deploy/binpatch/` instead |
| `tests/test_*amp*.py`, `tests/test_extract_amp_sharc_app.py`, `tests/test_inspect_amp_visa.py`, `tests/upmix_lang_test.py`, `tests/aac_bridge_init_test.c`, `tests/soundcheck_headroom_diagnostic.c` | Upstream tests that `scripts/run_tests.sh` does not run |
| `assets/gallery/` | Screenshots of the audio screens |

## Checking a unit

Run **CarPlay-RGI → CarPlay_diagnostics → Save logs to SD**. In `carplay_logs/NNN/`, check each layer separately.

1. **Hardware.** Compare `audio/amplifier.txt` (when RCC inventory is available) or the
   M.I.B. backup's `*-version.txt` with the [upstream J525 targets](../../amp_upgrade_SWUP/README.txt).
   The [package inventory](../../amp_upgrade_SWUP/metainfo2.txt)
   lists AMP16bAPN revisions 10–11 and AMP16qAPN revisions 2–6. Stock and upgraded
   amplifiers can both report version 0420.
2. **Installation.** `audio/files.txt` lists the driver, calibration and backup checksums
   and checks both the RCC and local `amp_512` paths. An unavailable directory leaves
   the marker status unknown. The CarPlay installer selects `external_512` in
   `audio/carplay_audio.env` only for the upgraded path. Never create a marker by hand.
3. **Runtime.** In `audio/dio_audio_env.txt`, expect `AUDIO_SPATIAL_ATMOS=1`,
   `AUDIO_SPATIAL_ATMOS_MODE=passthrough` and `AUDIO_UPMIX_PROFILE=clear_512` for
   discrete height output. Stock external amplifiers use `stock_51` and six channels.
   Older captures can contain the Wi-Fi passphrase in this file. Redact it before sharing.
4. **Playback.** In `tmp/carplay_hook.log`, a buffered stream setup with
   `formatIndex=66 output=8ch` means the phone requested APAC 5.1.2 and the MMI
   configured eight channels. Index 65 indicates APAC 5.1. An eight-channel output
   alone can also carry upmixed audio. Check the Now Playing badge during playback.

## Tests

- `scripts/run_tests.sh`: upstream's hook audio tests (downmix, UpMix scene engine, buffered
  PCM switching, QSA I/O, SoundCheck, APAP lifecycle, the production interposers with the
  amplifier and driver policies, the type-103 path end to end against Apple's decoder
  output), plus `scripts/test_install_audio.sh` for the installer stage and the startup
  policy.
- `scripts/test_java_transports.sh`: upstream's `SoundControlAvailabilityTest`,
  `SoundProcessingPersistTest` and `SoundProcessingProfilesTest` (adapted to this fork's
  settings), `UpmixSettingTest` (rewritten), upstream's `AudioLatencyPatchTest` (the
  patched stock classes and the focus policy), `ReleaseAudioFocusPolicyTest` (this fork's
  `ReleaseAudioFocus` with the policy), and the sticky command replay in
  `CarplayBusTransportTest`.
- `make -C apac_decoder check`: the decoder's own 17 tests on the fixtures in
  `apac_decoder/tests/fixtures/` (7.3 MB, from upstream `5de7216`). The sources are
  byte-identical to upstream.
