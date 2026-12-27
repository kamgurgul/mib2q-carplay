# Working on mib2q-carplay

Keep shared project instructions here. `CLAUDE.md` is a relative symlink to this file.
Run commands from the repository root. Start with [README.md](README.md) for setup
and [docs/INDEX.md](docs/INDEX.md) for subsystem notes.

## Formatting

- Use the Docker-based [formatter](scripts/format.sh). It pins both tools to the versions used by CI.
- Format only the files you changed. Pass new files explicitly because the full check scans tracked files.
- C and headers use [clang-format](.clang-format) with four spaces and 120 columns.
  Preserve include order because QNX headers depend on it. Java uses google-java-format in AOSP mode
  with four spaces and 120 columns.
- Respect [.clang-format-ignore](.clang-format-ignore) and the Java exclusions in the script.
  Keep the original layout of stock replacements in `java_patch/de/` for the line-by-line audit.
  Avoid reformatting vendored, upstream or generated code.
- Follow the surrounding style for shell and other languages. Keep LF endings as specified in
  [.gitattributes](.gitattributes). Preserve executable bits on scripts.

For example, after changing the MMI settings screen and its test, run

```sh
bash scripts/format.sh java_patch/com/luka/carplay/connectivity/CarPlaySettingsUi.java tests/SettingsModelTest.java
bash scripts/format.sh --check
git diff --check
```

## Compatibility and scope

- Check `git status --short` before editing. Preserve existing work and keep unrelated changes out of the diff.
- Target QNX 6.5 ARMv7. CarPlay hooks run in `dio_manager`, Android Auto hooks in `gal`.
  Preserve the export allowlists, firmware checks and stock fallback paths. Keep blocking work off
  audio and HMI callbacks.
- The HMI runs J9. Keep `java_patch/` compatible with Java 1.4 and the unit's class library.
  Preserve stock class signatures and model IDs. Update translation bundles and tests together
  when changing MMI text keys.
- Use portable `/bin/sh` syntax for on-unit scripts. Keep installer changes reversible and test
  upgrade, failure and uninstall paths. Edit GEM actions in the source mods and menu definitions
  in [scripts/build_gem_menu.sh](scripts/build_gem_menu.sh). Regenerate the menu after changes.
- Keep proprietary firmware, stock jars, vehicle logs and personal data out of commits.
  Edit source files directly. The build scripts replace generated payloads under `mods/`.

## Commits

- Never name an AI agent, assistant or model in a commit message. Don't add one as a co-author
  either (no `Co-Authored-By` or similar trailer). This overrides the default attribution of any tool.

## Verification

Add or update regression tests for changed behavior. Run the relevant checks and review the final diff.
See [CI](.github/workflows/tests.yml) and [local Java prerequisites](stock/README.md).

| Area | Command |
| --- | --- |
| Native code and shell scripts | `sh scripts/run_tests.sh` or `SANITIZE=1 sh scripts/run_tests.sh` |
| Android Auto startup | `sh scripts/test_aa_startup.sh` |
| GEM menu and installer | `sh scripts/test_gem_menu.sh` and `sh scripts/test_install_payload.sh` |
| MMI settings | `bash scripts/test_mmi_settings.sh` |
| Java guidance and transports | `bash scripts/test_route_info.sh` and `bash scripts/test_java_transports.sh` |
| Wireless daemon | `(cd wireless/daemon && cargo test --offline)` |

Report which checks passed, which were skipped and why. Distinguish host results from in-car validation.
Update user-facing instructions when menus, behavior or installation steps change.

## Building and packaging

- Use the relevant `scripts/build_*.sh` for component builds. `bash scripts/build_all.sh` rebuilds and
  replaces the staged installer payload. Keep generated builds and releases out of Git.
- For a versioned SD-card package, run `bash scripts/build_release.sh`. Check the matching release notes
  under `docs/release/`. Only reuse a staged build with `NO_BUILD=1` after verifying its version and contents.
- Verify the ZIP and `SHA256SUMS.txt` before handing off a release. The contents of `SD-CARD/` go at the
  card root. Include both `carplay/` and `mod/` so menu changes ship with the binaries.
