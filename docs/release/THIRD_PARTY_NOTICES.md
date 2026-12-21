# Third-party notices - mib2q-carplay

| Component | Where | License / status |
| --- | --- | --- |
| mib2q-carplay (this project) | all files unless listed below | GPL-3.0-or-later, see `LICENSE` |
| [luka-dev/mib2q-carplay-rgi](https://github.com/luka-dev/mib2q-carplay-rgi) | files marked `Copyright (c) LuKa (@LuKa_dev)` in the source, including the 1.2 ports (telephony and vehicle-data hook modules, phone-tab and Siri classes); built into `libcarplay_hook.so`, `maneuver_render`, `carplay_hook.jar`, the `carplay_*.sh` scripts and the installer | GPL-3.0-or-later (upstream `LICENSE` and `NOTICE.md` since commit `f2141d0`); keep the copyright lines when redistributing |
| [luka-dev/mib2q-carplay-rgi](https://github.com/luka-dev/mib2q-carplay-rgi) rescue card | `mods/rescue_MoreIncredibleBash/` (from upstream `rescue_MoreIncredibleBash/`, commit `c69246a`): the two CarPlay rescue blocks in `Launcher/stuff.sh` and the card procedure | GPL-3.0-or-later (upstream) |
| [M.I.B. - More Incredible Bash](https://github.com/Mr-MIBonk/M.I.B._More-Incredible-Bash) 3.7.1 | `mods/rescue_MoreIncredibleBash/Launcher/stuff.sh` is M.I.B.'s own script with the rescue blocks added; kept as a separate file | GPL-2.0 (M.I.B. `LICENSE`) |
| [harman-f/mhi2_altscreen_carplay](https://github.com/harman-f/mhi2_altscreen_carplay) | GEN2 cluster-video hook, built into `libaltscreen111_mhi2q.so` | GPL-3.0-or-later |
| [wasimlhr/mib2q-android-auto-cluster](https://github.com/wasimlhr/mib2q-android-auto-cluster) | Android Auto: `aa_hook/` (built into `libaa_cluster_hook.so`), `com.luka.carplay.aa` and the rebuilt `androidauto2` classes in `carplay_hook.jar` | GPL-3.0-or-later |
| [chopinwong01/mhi2-android-auto-video-vc](https://github.com/chopinwong01/mhi2-android-auto-video-vc) | receiver protocol injection the Android Auto hook adapts | GPL-3.0 |
| [FFmpeg](https://ffmpeg.org) 6.1.5 | statically linked H.264 decoder in `altscreen_render` | LGPL-2.1-or-later, see `licenses/FFmpeg-COPYING.LGPLv2.1` |
| [stb_image](https://github.com/nothings/stb) | cover-art decoding in `libcarplay_hook.so` | public domain / MIT |
| [luka-dev/mib2q-carplay-rgi](https://github.com/luka-dev/mib2q-carplay-rgi) wireless CarPlay (MHI2Q-2026-12-06) | `wireless/` (Rust `wireless-daemon`, btstack graft, SI adapter and launcher, receiver bridge, owner helpers), `hook/wireless/` (except `pairing_oss.c` / `pairing_crypto.c`), `deploy/binpatch/` patchers and the Wi-Fi payload (`deploy/wifi/runtime/`, built from `wireless/driver_re/`) | GPL-3.0-or-later |
| [luka-dev/mib2q-carplay-rgi](https://github.com/luka-dev/mib2q-carplay-rgi) Spatial Audio / UpMix (`main` at `5de7216`, with selected playback and height fixes from [MHI2Q-2026-12-19](https://github.com/luka-dev/mib2q-carplay-rgi/releases/tag/MHI2Q-2026-12-19) `d20ac09`) | `hook/audio/` (built into `libcarplay_hook.so`), the APAC decoder port `apac_decoder/` (`libcarplay_apac.so`), the UpMix mask net `models/scene-masknet-c/`, `com.luka.carplay.tone` and the tone / TerminalMode / storage class replacements in `carplay_hook.jar`, `deploy/binpatch/binpatch.py`, the badge images in `deploy/hmi/`, the translations generated from `deploy/lang/upmix_lang.py`, `scripts/ThreeDModePatch.java`, `scripts/AudioLatencyPatch.java`, `com.luka.carplay.core.CarPlayAudioFocusPolicy` and the audio host tests | GPL-3.0-or-later. Dolby, Dolby Atmos and the double-D symbol are trademarks of Dolby Laboratories; Spatial Audio and Apple Music are trademarks of Apple |
| [luka-dev/mib2q-carplay-rgi MHI2Q-2026-12-13](https://github.com/luka-dev/mib2q-carplay-rgi/releases/tag/MHI2Q-2026-12-13) | Selected changes from `37b4e89`, including AppLinks, `scripts/PresetPatch.java`, key assignments, `hook/media/media_nav_hook.c`, guidance preview, menu translations, wireless runtime and firmware layout checks | GPL-3.0-or-later |
| `iap2-link`, `iap2-csm` from LIVI by f-io | `wireless/daemon/vendor/`, built into `wireless-daemon` | GPL-3.0-or-later |
| [json-rust](https://github.com/maciejhirsz/json-rust) 0.12.4 | `wireless/daemon/vendor/json`, built into `wireless-daemon` | MIT / Apache-2.0, see `licenses/json-rust-LICENSE-MIT` |
| [Monocypher](https://monocypher.org) 4.0.3 | `hook/wireless/monocypher/`: X25519, Ed25519, SHA-512, ChaCha20-Poly1305 for wireless pairing in `libcarplay_hook.so` | BSD-2-Clause / CC0-1.0, see `licenses/Monocypher-LICENCE.md` |
| [Opus](https://opus-codec.org) 1.5.2 | wireless CarPlay voice codec, statically linked into `libcarplay_hook.so` (built by `scripts/build_hook.sh` from the xiph.org release) | BSD-3-Clause, see `licenses/Opus-COPYING.txt` |
| Audi / e.solutions HMI classes | modified `de.audi.*` and `de.esolutions.*` classes inside `carplay_hook.jar` | **proprietary**, derived from the vehicle's own firmware; not covered by the GPL; provided for use on your own vehicle only |

## FFmpeg (LGPL)

`altscreen_render` links a minimal static FFmpeg 6.1.5 (H.264 decoder and parser only, no
GPL parts). Source: <https://ffmpeg.org/releases/ffmpeg-6.1.5.tar.xz>. The exact
configuration and the build that links it are in this project's source,
`scripts/build_altscreen_render.sh`, so `altscreen_render` can be rebuilt against a modified
FFmpeg.

## Source code

The complete source for the GPL parts, including build scripts, is in the project
repository. `carplay_hook.jar` can be rebuilt from `java_patch/` against your own unit's
`lsd.jxe` (see the project README, *Build*).
