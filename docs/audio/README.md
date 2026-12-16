# Spatial Audio, Dolby Atmos and UpMix

Ported in 1.7 from [luka-dev/mib2q-carplay-rgi](https://github.com/luka-dev/mib2q-carplay-rgi)
(`main` at `5de7216`). Upstream's [audio documentation](https://github.com/luka-dev/mib2q-carplay-rgi/tree/main/docs/audio)
covers the research, the measurements and the DSP. This page covers what the fork ships,
where it differs from upstream and how to check it on a unit. In-car testing in this fork
is pending.

## What it does

| Feature | Needs | What you get |
| --- | --- | --- |
| **Spatial Audio** | External amplifier (Bang & Olufsen or Bose) | Apple Music Spatial Audio tracks as discrete 5.1 over CarPlay's buffered stream (APAC decoder `libcarplay_apac.so`) |
| **Dolby Atmos 5.1.2** | B&O J525 with upstream's [custom amplifier firmware](https://github.com/luka-dev/mib2q-carplay-rgi/tree/main/amp_upgrade_SWUP) | Discrete 8-channel 5.1.2 with the A-pillar height speakers |
| **UpMix** | External amplifier | Stereo apps (Spotify, YouTube Music…) spread to 5.1 by the `SCENE` renderer and its mask net (`scene_masknet_c.bin`): **Off**, **Normal**, **Intense** (default) |
| **Sound processing profiles** | External amplifier | **Sound → Sound effects → Sound processing**: separate surround and 3D/height settings for **General** (radio, media, Bluetooth), **CarPlay 2.0**, **CarPlay 5.1** and **CarPlay 5.1.2** |
| **Format badges** | External amplifier | **2.0**, **5.1** or the Dolby Double-D in the Now Playing bar and the Entertainment drawer while CarPlay plays |
| **Amplifier controls** | External amplifier | **Subwoofer** unlocked where the amplifier has one; Bose shows the AudioPilot switch, B&O a level control |

Cars with the MMI's built-in amplifier play stereo as before. **Spatial Audio** and
**UpMix** stay visible in CarPlay settings but are greyed out, and the Infoline says why.

## Settings

- **Connection manager → Options → CarPlay settings**: **Spatial Audio** (on by default)
  and **UpMix** (*Off / Normal / Intense*, default *Intense*). They are the last two rows.
  Reconnect the iPhone after changing Spatial Audio. UpMix changes apply while the music
  plays.
- **Sound → Sound effects → Sound processing**: the per-source profiles. A **CarPlay
  settings** row at the end of **Sound** opens the CarPlay settings screen from anywhere.

Like the other CarPlay settings, both switches are files under `/mnt/app/root/`:
`carplay_spatial.off` (present = Spatial Audio off) and `carplay_upmix` (`0`, `1` or `2`;
absent = Intense). The jar sends both to the hook over CarplayBus (`CMD_SPATIAL`,
`CMD_UPMIX`, `CMD_AUDIO_CFG`). It sends them again whenever `dio_manager` restarts. The
profile values live in the Sound app's own HMI storage, as upstream.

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
| Dolby badge on the Spatial Audio row (5.1.2) | Plain checkbox row |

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

## Checking a unit

Run the logging mod. `carplay_logs/NNN/audio/` holds `carplay_audio.env`, the `AUDIO_*`
environment `dio_manager` got (`dio_audio_env.txt`) and hashes of the driver, its backup,
the acdb and the audio files (`files.txt`). In `carplay_hook.log`, the hook logs its
policy at startup: `audio ctrl listeners registered (defaults: …)` ends with
`-- inactive: no external amplifier` when it bypasses audio. The jar logs
`AudioSettings: boot spatial=… upmix=… hook=processes|bypass`.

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
- The APAC decoder's own suite needs upstream's 7.8 MB of fixtures, not carried here. The
  sources are byte-identical to upstream `5de7216`, and `make -C apac_decoder check`
  passes in an upstream checkout.
