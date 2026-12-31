---
title: Install, verify and uninstall
tags: [deploy, install, verified]
status: verified-source
sources:
  - code: deploy/release/setup_custom.sh
  - code: scripts/build_release.sh
  - code: mods/install_MoreIncredibleBash/mod/custom.sh
  - code: mods/uninstall_MoreIncredibleBash/mod/custom.sh
  - code: mods/install_MoreIncredibleBash/mod/command.sh
  - code: mods/logging_MoreIncredibleBash/mod/custom.sh
  - code: scripts/test_logging_mib.sh
  - code: scripts/test_install_dio.sh
  - code: scripts/test_install_listing.sh
  - code: scripts/test_install_payload.sh
  - code: deploy/smartphone_integrator/carplay_child.json
  - code: maneuver_render/main.c
reconciles:
  - README.md#install
---

# Install, verify and uninstall

**Installing a release? Follow the [README](../../README.md#install).** This page is the reference
behind it: what a release contains, what the installer changes on the unit, how to do the base
install by hand, and how to verify or undo it.

> [!IMPORTANT]
> Back up anything you change by hand. The M.I.B. script keeps a `.carplay-stock` copy of every
> config it edits, but a manual install is only as reversible as your own backups.

---

## 📦 What a release contains

`scripts/build_release.sh` packages everything into one ZIP. Its `SD-CARD/` folder holds
`carplay/` (the files below) and `mod/` (the setup script and the two installers it runs).

### Base files (required)

The installer stops before changing anything if one of these eight is missing.

| File | Source in the repo | On-unit path | Mode |
|---|---|---|---|
| `libcarplay_hook.so` | `build/` (`build_hook.sh`) | `/mnt/app/root/hooks/` | 755 |
| `maneuver_render` | `build/` (`build_renderers.sh`) | `/mnt/app/root/hooks/` | 755 |
| `flag_atlas.rgba` | `maneuver_render/resources/` | `/mnt/app/root/hooks/` (read from there by `maneuver_render`) | 644 |
| `carplay_startup.sh`, `carplay_monitor.sh`, `carplay_processes.sh`, `carplay_cleanup.sh` | `deploy/smartphone_integrator/` | `/mnt/app/root/hooks/` | 755 |
| `carplay_hook.jar`, or `carplay_hook_cn.jar` on Chinese firmware | `build/` (`build_java.sh`) | `/mnt/app/eso/hmi/lsd/jars/` (only one of them) | 644 |
| `VERSION` (optional) | `build/` or the packaged release | `/mnt/app/root/hooks/carplay.version` | 644 |
| `carplay_child.json` | `deploy/smartphone_integrator/` | not a file on the unit: spliced into `smartphone_integrator.json` as `children.carplay` | - |
| `dio_manager.json` | not staged | `/mnt/system/etc/eso/production/`, iAP2 message IDs added in place | - |

### Optional parts

Release ZIPs contain all of them. Each is installed only when its files are present.

| Part | Files in `carplay/` | What changes on the unit |
|---|---|---|
| Cluster video ([AltScreen](altscreen-mhi2q.md)) | `libaltscreen111_mhi2q.so`, `altscreen_render` | added to `/mnt/app/root/hooks/` |
| [Android Auto](../android-auto/overview.md) cluster map | `libaa_cluster_hook.so`, `aa_startup.sh`, `aa_child.json` | added to `hooks/`; the `gal` child of `smartphone_integrator.json` is replaced |
| Power-on navigation boost | `nav_boost` | added to `hooks/` |
| Parking view background | `2199999.png` | added to `/mnt/app/eso/hmi/lsd/images/HMIEarlyAppsEvoHigh/` |
| [Audio](../audio/README.md#install) | `audio.mode`, `binpatch.py`, `libcarplay_apac.so`, `scene_masknet_c.bin`, three badge images | with a supported external amplifier, `deva-ctrl-qc.so` is patched on the unit, and `Speaker_cal.acdb` too for 5.1.2 |
| [Wireless](../wireless/README.md) | `wireless/`, `wifi/runtime/`, four `*.py` patchers | `btstack`, `smartphone_integrator`, the Wi-Fi driver and the `pf*.conf` firewall profiles are patched on the unit; the daemon starts from `rc.local`, called by `boot.sh` |

Audio and wireless patch the unit's own binaries. They need M.I.B.'s MicroPython
(`apps/sbin/beta/micropython` on the card) and skip a binary they don't recognize. The
installer keeps the stock version of each patched file next to it as `<file>.carplay-stock`.

For the compiled files see [README - Build](../../README.md#build). The diagram shows the base files:

```mermaid
flowchart TB
  accTitle: Repo folders to on-unit paths
  accDescr: The build, renderer resources and deploy folders are staged into carplay on the SD card; custom.sh copies the files onto the unit, splices the SI child and registers the hook message IDs in dio_manager.json.

  subgraph repo_side [Repo]
    build_dir["build/ hook, renderer, jar"]
    res_dir["maneuver_render/resources/ flag atlas"]
    deploy_dir["deploy/smartphone_integrator/ scripts and SI child"]
  end

  stage["SD carplay/ files + carplay_child.json"]

  subgraph unit_side [Unit after install]
    hooks["/mnt/app/root/hooks/"]
    jars["/mnt/app/eso/hmi/lsd/jars/"]
    si_json["smartphone_integrator.json carplay child replaced"]
    dio_json["dio_manager.json message IDs added"]
  end

  build_dir --> stage
  res_dir --> stage
  deploy_dir --> stage
  stage --> hooks
  stage --> jars
  stage --> si_json
  stage --> dio_json

  classDef primary fill:#dbeafe,stroke:#2563eb,stroke-width:2px,color:#1e3a5f
  classDef success fill:#dcfce7,stroke:#16a34a,stroke-width:2px,color:#14532d
  classDef neutral fill:#f3f4f6,stroke:#6b7280,stroke-width:2px,color:#1f2937
  class build_dir,res_dir,deploy_dir primary
  class stage success
  class hooks,jars,si_json,dio_json neutral
```

**Compatibility.** Requirements:

- an MHI2Q unit with a fully digital instrument cluster (Audi virtual cockpit). The
  [experimental CarPlay and Android Auto maps](../android-auto/overview.md#analogue-dials-with-a-colour-most-map)
  also target analogue clusters with a colour display that already shows the Audi map over MOST.
- the latest firmware available for the unit, flashed before installing.

**The installer checks the firmware train (from 1.9).** The jar replaces HMI classes, and on
firmware whose classes differ the unit stays on the boot logo. This happened with release 1.1 on
`P4171` ([#73](https://github.com/kamgurgul/mib2q-carplay/issues/73)) and `P4246`
([#1](https://github.com/kamgurgul/mib2q-carplay/issues/1)). Before it changes anything, the installer
reads the train from the RCC (`modifyE2P r 3A0 19`) and picks the jar by region:

- `ER`, `US`, `JP` and `KR` get `carplay_hook.jar`, `CN` gets `carplay_hook_cn.jar`
  ([how the CN jar differs](../../java_patch_cn/README.md)). The other jar is removed if it's there.
- The [listed versions](../../README.md#firmware-check) install right away.
- Another version of these regions stops the first run. A second run before the next reboot installs.
- Another region or brand, or a train that can't be read, never installs.

On other firmware, build the jar against the unit's own `lsd.jxe`
([README - Build](../../README.md#build)) and have the
[rescue card](../../mods/rescue_MoreIncredibleBash/README.md) ready.

## 💾 Install with M.I.B. (recommended)

**1. Stage the card.** For a release, follow the [README](../../README.md#2-copy-it-to-the-mib-card).
The card then looks like this:

```text
SD1/
  apps/, esd/, ...             M.I.B.'s own files
  carplay/                     the release files and VERSION
  mod/custom.sh                setup: runs the two installers below
  mod/command.sh               the same for M.I.B. 3.7.1 and older
  mod/install/custom.sh        CarPlay installer, reads ../../carplay/
  mod/menu/custom.sh           CarPlay-RGI menu installer
  mod/ambient/, mod/gem/, ...  M.I.B.'s own files
```

M.I.B. ships its own `mod/` folder, so merge the two. M.I.B. 3.8.0 also ships a placeholder
`mod/custom.sh` that must be overwritten. If it isn't, the script only prints `!!!  all done  !!!`.

The CarPlay installer also runs on its own, without the setup. Merge
`mods/install_MoreIncredibleBash/mod/` into the card's `mod/`. It then reads the release from
`mod/carplay/`, where `scripts/build_all.sh` stages it:

```text
SD1/
  mod/custom.sh                the CarPlay installer itself
  mod/command.sh
  mod/carplay/                 the release files, flat
```

`custom.sh` knows where each file name goes and ignores any other file in the folder. For testing
it also accepts a `root/` tree next to `carplay_child.json`, with each file at its on-unit path
(`root/mnt/app/root/hooks/maneuver_render`). Both layouts can be mixed; the flat files are
installed first. `.gitignore` keeps the staged payload out of git.

**Checks before anything is copied** (`list_payload` in `custom.sh`). The flat release is all or
nothing: `custom.sh` knows the eight names and checks each one on the card by name, so a partly
copied release stops with `FAILED release incomplete, missing in …: <names>` (a new
`carplay_startup.sh` must never run without `carplay_monitor.sh`). The card is never walked for the
flat files. The `root/` tree does need `find`, and QNX fs-dos makes it fail with
`./dir/..: Filename too long` on some FAT cards although its list is complete, so exactly that error
is tolerated and any other `find` error fails the install.

**2. Run it.** Disconnect CarPlay, then **GEM -> M.I.B. -> Advanced Settings** and pick the script
entry your M.I.B. shows:

| M.I.B. | Page | Button | Runs |
|---|---|---|---|
| 3.8.0, and `main` since `e531867` (2024-07-05) | `run_custom_script` | **Run /mod/custom.sh from m.i.b. SD** | `/mod/custom.sh` |
| 3.7.1 and older | `run_individual_script` | **Run individual script** | `/mod/command.sh`, which forwards to `custom.sh` |

Both read the card in slot SD1 (`/net/mmx/fs/sda0`).

The card is FAT and cannot hold a symlink, so `command.sh` is a two-line forwarder; when the M.I.B.
launcher sources it while installing M.I.B. itself, it does nothing. Without `command.sh`, M.I.B.
3.7.1 and older print "Nothing to do!". If the script is started on the RCC it hands itself to the MMX.
`custom.sh`:

1. remounts `/mnt/app` and `/mnt/system` read-write;
2. copies each flat release file to its fixed path and every file under `root/` to the same path
   under `/` as `<file>.carplay-new.<pid>`, next to the file it replaces, and sets its mode (755
   for `.so`, `maneuver_render`, `*.sh`; 644 otherwise). Nothing is live yet;
3. writes the new `smartphone_integrator.json` to a temporary file: the `"carplay"` child replaced
   with `carplay_child.json` (and `"gal"` with `aa_child.json` when the release has Android Auto),
   keeping the trailing comma, refusing if the child count would change;
4. writes the new `dio_manager.json` the same way, with every hook message ID registered (see
   [Route-guidance message IDs](#-route-guidance-message-ids));
5. sets up audio when the release has it: checks for an external amplifier, then patches the
   driver and records the result in `/mnt/app/root/hooks/carplay_audio.env`. With an internal
   amplifier the driver stays stock;
6. only when steps 2 to 5 all worked: renames every file and both configs into place. If a step
   failed, it removes what it staged and stops with `FAILED (install): nothing was replaced
   on the unit.`, so a failed update leaves the previous release running;
7. deletes M.I.B.'s `NavActiveIgnore.jar` / `navignore_*.jar` if present (see [Traps](#-traps)) and
   the 1.5 settings files 1.6 no longer reads (`aa_cluster.keyframe_refocus`, `aa_cluster.turncard`);
8. installs [wireless](../wireless/README.md#install-settings-removal) when the release has it and
   the unit supports it. The first time, this also clears the CarPlay list and the Bluetooth
   pairings, unless `keep_pairings` or `keep_pairings.txt` is in `carplay/` (`reset_pairings`
   forces it on a later install). It then waits 20 seconds for the unit to save. If this step fails, its
   changes are undone and wired CarPlay stays installed;
9. runs `sync` and prints `DONE (install). Reboot the HU to load.`

The release setup then installs the CarPlay-RGI menu and prints
`DONE. mib2q-carplay <version> installed.` The unit does not reboot by itself. Re-running the
setup is safe.

Each config's stock backup (`.carplay-stock`) is never replaced by a patched file. It is taken again
when the live config is stock: a firmware update or a manual restore put it back, so the older
backup would be outdated.

### Installer output

The [README](../../README.md#installer-messages) lists the most common messages. After a successful
install you see `SI json: carplay + gal child patched` (`carplay` alone without Android Auto),
`dio_manager.json: all hook message IDs registered` (or `already registered`) and
`DONE (install)`. A `WARN` line before `FAILED (install)` names the file the installer could
not patch:

| Output | Meaning | What to do |
|---|---|---|
| `FAILED: …/carplay/ not found` | the setup found no `carplay/` in the card root | copy `carplay/` next to `mod/` |
| `no payload in …/carplay (release files or root/ tree)` | neither release files nor `root/` found | stage the card again |
| `FAILED release incomplete, missing in …: <names>` | only part of the release reached the card | copy `carplay/` again |
| `FAILED incomplete audio stage (… of 6 files)`, `FAILED empty audio asset …` | audio files are missing or empty on the card | copy `carplay/` again |
| `FAILED listing payload` | `find` over `root/` failed with an unexpected error | check the card, or use the flat release layout |
| `FAILED copy …` / `FAILED mkdir …` | a file could not be read from the card or written to the unit | check the card and free space, re-run |
| `WARN no carplay_child.json resource` | JSON patch skipped, the hook will never load | copy `carplay/` again and re-run |
| `WARN unsupported carplay layout` / `expected one carplay child` | SI json not in the stock shape; install stopped | edit it by hand ([manual step 3](#3-edit-two-config-files)) |
| `WARN dio_manager.json: …; left as-is` | the ID lists were not found exactly once; install stopped | add the IDs by hand, then re-run |
| `WARN Android Auto: gal child left stock …` and `DONE (install), but no Android Auto cluster map` | the `"gal"` child is not in the stock shape; CarPlay is installed, Android Auto stays stock | edit the `"gal"` child by hand if you want the Android Auto cluster map |
| `WARN wireless CarPlay skipped (…)` | the unit's AirPlay receiver, `btstack`, `smartphone_integrator` or `boot.sh` isn't one the patchers know | nothing: wired CarPlay is installed |
| `WARN no M.I.B. micropython …` | `apps/sbin/beta/micropython` is missing on the card, so wireless is skipped | restore the M.I.B. files on the card and re-run |
| `DONE (install), wired CarPlay only: wireless CarPlay FAILED …` | the wireless step failed. Changes it had already made were undone | read the `FAILED` line above it, then re-run |
| `FAILED (install): partly installed …` | a rename failed after others had gone live (not seen so far) | re-run the install, or uninstall, before rebooting |

Then continue with [Reboot and verify](#-reboot-and-verify).

## 🟢 CarPlay-RGI menu in the Green Engineering Menu

The release setup installs this menu. For a source build, merge
`mods/menu_install_MoreIncredibleBash/mod/` into the card's `mod/` (`scripts/build_all.sh` and
`scripts/build_gem_menu.sh` regenerate it), run it like the installer and reboot.

Open **CarPlay-RGI → Installed version, audio and cluster video status**. The first line
shows the installed version. In the MMI, open **Connection Manager → Options → CarPlay settings**
to see it at the bottom of the menu.

The installer stores the payload's `VERSION` in `/mnt/app/root/hooks/carplay.version`.
If the file is absent, GEM reports `unknown` and the MMI displays the Java build ID.

| button | runs | needs the card |
| --- | --- | --- |
| CarPlay_installation → Install / update CarPlay | install mod | yes, release in `<card>/mod/carplay/` or `<card>/carplay/` |
| Save logs to SD | logging mod | yes, any writable card or USB stick |
| Cluster_map → Cluster video ON / OFF | altscreen_on / altscreen_off | no |
| Route_guidance → Route guidance ON / OFF | rgd_enable / rgd_disable | no |
| CarPlay_diagnostics → Copy stock lsd.jxe to SD | extract_lsd mod | yes |
| CarPlay_diagnostics → DAB cache fix (1/2) and (2/2) | [Check RCC space and confirm cleanup](#dab-cache-fix) | no |
| CarPlay_installation → Uninstall CarPlay | uninstall mod | no |
| CarPlay_installation → Remove this menu | deletes the menu | no |

The scripts live on the unit in `/mnt/app/eso/hmi/engdefs/scripts/carplay/` (the screen is
`/mnt/app/eso/hmi/engdefs/mib2q-carplay.esd`, the folder the HMI reads GEM screens from) and are
byte-identical copies of the mods. **Install / update** updates the program files only. Run the
full setup when the menu or its scripts change. Uninstalling CarPlay
keeps the menu; **Remove this menu** deletes it (gone after the next reboot).

### DAB cache fix

Use this recovery option only on a DAB unit with low RCC storage. The
[MIB Wiki procedure](https://github.com/LateAlways/mibwiki-mirror/blob/main/docs/MHI2%20MHI2Q%20Harman%20Aisin/Recovery/DAB%20Cache%20fix/index.md)
describes slow or repeatedly restarting units with less than 5% free on
`/mnt/efs-persist`. GEM must still be accessible. Back up the unit before deleting anything.

1. Open **CarPlay-RGI → CarPlay_diagnostics → DAB cache fix (1/2)**.
   Review the free space and deletion warning. This step leaves the caches intact.
   If space is adequate, stop here.
2. To proceed, select **DAB cache fix (2/2)** during the same boot. This permanently
   removes the contents of RCC `/HBpersistence/irc`, `/HBpersistence/persistence`
   and MMX `/mnt/ols/rcc/epg`, including subfolders. It also deletes files directly
   under RCC `/HBpersistence/core`. The four folders, their top-level hidden entries
   and subfolders under `core` stay in place. The menu makes no backup.
3. Check the result and remaining space. After **DONE**, select **Reboot unit** in M.I.B.
   The menu never reboots automatically. If cleanup fails, some files may already
   have been removed. Run step 1 again before retrying.

## 🔧 Manual install (without M.I.B.)

This installs the **base files only**: route guidance on the cluster and HUD, and cover art, over
USB. The cluster map video, Android Auto cluster map, audio and wireless need the M.I.B. installer.

You need a **root shell on the unit, over SSH or Telnet**, whichever your
unit has enabled. How you get one and the address to connect to depend on your unit; this guide does
not assume either. Disconnect CarPlay first. Put the release files somewhere on the unit (an SD card
or USB stick works) and `cd` there.

```mermaid
sequenceDiagram
  accTitle: Manual install steps in a root shell
  accDescr: Remount both partitions writable, copy the eight files and set their modes, edit the SI child and dio_manager.json as text, then sync, wait and reboot manually.

  participant you as 🧑 You
  participant app as /mnt/app
  participant sys as /mnt/system
  you->>app: mount -uw, mkdir hooks
  you->>sys: mount -uw
  you->>app: copy .so, renderer, atlas, scripts, jar + chmod
  you->>sys: back up, then replace the carplay child in smartphone_integrator.json
  you->>sys: back up, then add 0x5200-0x5204 to dio_manager.json
  you->>you: sync, wait a few seconds
  you->>you: reboot (normal, not forced)
```

### 1. Make the partitions writable

```bash
mount -uw /mnt/app
mount -uw /mnt/system
mkdir -p /mnt/app/root/hooks
```

### 2. Copy the files

Check the [firmware table](../../README.md#firmware-check) first. Manual copying skips the
installer's firmware check. Set `JAR` below to match the unit and make sure the other JAR
is absent from `/mnt/app/eso/hmi/lsd/jars/`. J9 loads both if you leave both there.

```bash
cp libcarplay_hook.so maneuver_render flag_atlas.rgba /mnt/app/root/hooks/
cp carplay_startup.sh carplay_monitor.sh carplay_processes.sh carplay_cleanup.sh /mnt/app/root/hooks/
chmod 755 /mnt/app/root/hooks/libcarplay_hook.so /mnt/app/root/hooks/maneuver_render /mnt/app/root/hooks/carplay_*.sh
chmod 644 /mnt/app/root/hooks/flag_atlas.rgba
JAR=carplay_hook.jar      # Chinese firmware (MHI2Q_CN_...): JAR=carplay_hook_cn.jar
cp $JAR /mnt/app/eso/hmi/lsd/jars/
chmod 644 /mnt/app/eso/hmi/lsd/jars/$JAR
if [ -s VERSION ]; then
    cp VERSION /mnt/app/root/hooks/carplay.version
    chmod 644 /mnt/app/root/hooks/carplay.version
else
    rm -f /mnt/app/root/hooks/carplay.version
fi
```

To replace a file that is already running (an update over a previous install), copy it to
`<name>.new` in the same folder and `mv` it onto the real name: a `mv` inside one partition is a
rename, so the running process keeps the copy it already opened and nothing ever sees a half-written
file. Do **not** overwrite the stock `/etc/scripts/carplay_cleanup.sh`: ours lives in
`/mnt/app/root/hooks/` and calls the stock one for Audi's mdnsd/PPS teardown.

### 3. Edit two config files

Edit each on the unit, or copy it off, edit it and copy it back. Keep a stock copy first:

```bash
F=/mnt/system/etc/eso/production
cp -p $F/smartphone_integrator.json $F/smartphone_integrator.json.carplay-stock
cp -p $F/dio_manager.json $F/dio_manager.json.carplay-stock
```

The `.carplay-stock` names are the ones the M.I.B. uninstaller restores, so a manual install can
still be removed with it. Skip a `cp` if its `.carplay-stock` file already exists: the live file may
already be patched, and copying it would overwrite the stock backup.

**`smartphone_integrator.json`**: replace the whole `"carplay": { … }` block under `children` with the
contents of `deploy/smartphone_integrator/carplay_child.json`, and keep the comma after it. The stock
block runs `dio_manager` directly; ours runs `carplay_startup.sh`, which scopes `LD_PRELOAD` to its own
`dio_manager` (there is **no** `LD_PRELOAD` in `envs`):

```json
"carplay": {
  "exec": "carplay_startup.sh",
  "path": "/mnt/app/root/hooks",
  "params": "",
  "envs": [
    "LD_LIBRARY_PATH=/mnt/app/root/lib-target:/eso/lib:/mnt/app/usr/lib:/mnt/app/armle/lib:/mnt/app/armle/lib/dll:/mnt/app/armle/usr/lib",
    "IPL_CONFIG_DIR_DIO_MANAGER=/etc/eso/production"
  ],
  "startupTimeout": 10000,
  "stopTimeout": 8000,
  "watchdogTimeout": 60000,
  "disableWatchdog": false,
  "maxSetupRetries": 2,
  "maxRuntimeRetries": 2,
  "decoderUse": false,
  "selfTermination": true,
  "cleanupScript": "/mnt/app/root/hooks/carplay_cleanup.sh",
  "retriesBeforeDowntime": 3,
  "downtime": 30000,
  "restartDelay": 3000,
  "portResetTime": 250
},
```

**`dio_manager.json`**: append the five route-guidance IDs at the end of the two lists. This is the
minimum for route guidance. The M.I.B. installer also adds the IDs for call control, vehicle data and
the app list ([details](#-route-guidance-message-ids)). The stock lists
are the same on every unit, so the two lines change like this:

```json
before:
"MessagesSentByAccessory":["0x5000", "0x5002", "0xAE00", "0xAE02", "0xAE03", "0x4154", "0x4156", "0x4157", "0x4159", "0xFFFB", "0x4C00", "0x4C02", "0x4C03", "0x4C05"],
"MessagesReceivedFromDevice":["0x4E09", "0x4E0A", "0x4E0C", "0x5001", "0xAE01", "0x4155", "0x4158", "0xFFFA", "0xFFFC", "0x4C01", "0x4C04"],

after:
"MessagesSentByAccessory":["0x5000", "0x5002", "0xAE00", "0xAE02", "0xAE03", "0x4154", "0x4156", "0x4157", "0x4159", "0xFFFB", "0x4C00", "0x4C02", "0x4C03", "0x4C05", "0x5200", "0x5203"],
"MessagesReceivedFromDevice":["0x4E09", "0x4E0A", "0x4E0C", "0x5001", "0xAE01", "0x4155", "0x4158", "0xFFFA", "0xFFFC", "0x4C01", "0x4C04", "0x5201", "0x5202", "0x5204"],
```

The file carries `##` comment lines, so edit it as text and never run it through a JSON tool.

### 4. Flush and reboot

```bash
sync
```

Then continue with [Reboot and verify](#-reboot-and-verify).

## 🧭 Route-guidance message IDs

Route guidance needs **two** things; the install provides the second:

1. **The hook's Identify patch** (automatic, at runtime). It adds the route-guidance component
   `0x001E` to the outgoing iAP2 Identify so iOS offers route guidance at all (see
   [iap2-interception](../hook/iap2-interception.md)). It does not touch any message-ID list.
2. **The message-ID registration** in `dio_manager.json`. The Cinemo iAP2 SDK inside `dio_manager`
   only passes listed messages; without the IDs iOS sends route guidance and the SDK drops it before
   the hook sees it, and iOS never sends lane guidance (`0x5204`) unless it is in the received list.

| List | IDs to add | Messages |
|---|---|---|
| `MessagesSentByAccessory` | `0x5200`, `0x5203` | StartRouteGuidanceUpdates, StopRouteGuidanceUpdates |
| `MessagesReceivedFromDevice` | `0x5201`, `0x5202`, `0x5204` | RouteGuidanceUpdate, RouteGuidanceManeuverUpdate, LaneGuidanceInformation |

**In the installer**, `patch_dio()` registers every message ID the hook relies on, not only the
route-guidance ones above. iOS identifies a feature only when every required message of its group is
declared and rejects the group otherwise, so the stock groups are covered too (now playing, power,
location, call state, communications, list updates), along with call control and vehicle status. Each
ID is added only when missing, so a file that something else trimmed gets repaired. An ID found in the
wrong list is moved to the right one: `0x5203` among the received IDs kept CarPlay from starting
(issue #23). The full list is in `DIO_SENT_IDS` / `DIO_RECV_IDS` in `custom.sh`.

It does this in plain ksh: it reads the file line by line, appends each
missing ID before the list's closing `]`, leaves `##` lines alone, refuses to write unless it found
exactly one of each list and all IDs are present afterwards, backs up the stock file as
`dio_manager.json.carplay-stock` and swaps the result in with an atomic rename once the rest of the
install is ready. A live file without `0x5200` is stock (no stock list has it, every release adds
it), so its backup is taken again over an older one; a file an earlier release patched keeps the
first backup. Re-running it is a no-op. `scripts/test_install_dio.sh` (part of `scripts/run_tests.sh`) checks all of that under ksh,
dash and sh.

<details>
<summary>From the host over SSH, when the unit only needs this one step</summary>

Run in a `#!/bin/bash` script (zsh does not word-split), with `HU` set to the unit's SSH target:

```bash
F=/mnt/system/etc/eso/production/dio_manager.json

# 1. Make /mnt/system writable and keep a stock backup once.
ssh -n "$HU" "mount -uw /mnt/system; [ -e $F.carplay-stock ] || cp -p $F $F.carplay-stock"

# 2. Pull the file and add the five IDs on the host. Re-running is a no-op.
ssh -n "$HU" "cat $F" > dio_manager.json
python3 - dio_manager.json <<'PY'
import re, sys
path = sys.argv[1]
text = open(path).read()
add = {"MessagesSentByAccessory": ["0x5200", "0x5203"],
       "MessagesReceivedFromDevice": ["0x5201", "0x5202", "0x5204"]}
for key, ids in add.items():
    m = re.search(r'"%s"\s*:\s*\[([^\]]*)\]' % key, text)
    have = [h.upper() for h in re.findall(r'"(0x[0-9A-Fa-f]+)"', m.group(1))]
    new = [i for i in ids if i.upper() not in have]
    if new:
        text = text[:m.end(1)] + "".join(', "%s"' % i for i in new) + text[m.end(1):]
open(path, "w").write(text)
PY

# 3. Push it back atomically (the unit has no scp), then flush to flash.
ssh "$HU" "cat > $F.new" < dio_manager.json
ssh -n "$HU" "chmod 644 $F.new && mv $F.new $F && sync"

# 4. Verify: all five IDs must be printed.
ssh -n "$HU" "grep -o '\"0x520[0-4]\"' $F"
```

To undo only this step: `ssh -n "$HU" "mount -uw /mnt/system; mv $F.carplay-stock $F; sync"`, then
reboot.

</details>

---

## ✅ Reboot and verify

After `sync`, **wait a few seconds**, then reboot normally. A forced reboot (the MMI button combo)
right after copying can leave files truncated or missing, and nothing loads. The install only becomes
active after the reboot: the jar is on j9's boot classpath, and `dio_manager` reads its config only at
start.

On the unit, the three edits must be visible:

```bash
grep carplay_startup.sh /mnt/system/etc/eso/production/smartphone_integrator.json
grep -o '"0x520[0-4]"' /mnt/system/etc/eso/production/dio_manager.json   # all five IDs
ls -l /mnt/app/root/hooks/ /mnt/app/eso/hmi/lsd/jars/carplay_hook*.jar
```

Then connect the phone and start a route in Apple Maps: the maneuver panel must appear on the cluster
over the stock map, or over the phone's map when AltScreen is installed, with the turn arrow on the
HUD. Logs: `/tmp/carplay_hook.log`, `/tmp/carplay_java.log`, `/tmp/maneuver_render.log`,
`/tmp/carplay_wrapper.log` (see
[README - Logs and diagnostics](../../README.md#logs-and-diagnostics)). If route guidance never appears, check the
`dio_manager.json` grep first: with the IDs missing the SDK drops the messages before the hook, so the
hook logs nothing about them.

## 🗑️ Uninstall

**From the menu:** **CarPlay-RGI → CarPlay_installation → Uninstall CarPlay**. No card is needed.

**With M.I.B.:** merge `extras/MIB-mods/uninstall/mod/` from the release ZIP (in this repository
`mods/uninstall_MoreIncredibleBash/mod/`) into the card's `mod/` and run it like the installer.

Both run the same script and need no release files. It:

- takes the wireless daemon out of `rc.local` and `boot.sh`;
- renames every `*.carplay-stock` under `/mnt/app` and `/mnt/system` back to the original: both JSON
  files, `btstack`, `smartphone_integrator`, the Wi-Fi driver and the firewall profiles. The audio
  driver and calibration are restored only if they are still the versions the installer wrote;
- deletes the files the mod added, `/mnt/persist/carplay` (wireless pairing keys and settings) and
  the renderer's shader cache `/mnt/persist/var/app/luka_carplay_maneuver`;
- prints `DONE (uninstall). Reboot the HU.`

Cleared Bluetooth pairings don't come back. Uninstall **before** updating the MMI firmware:
except for audio, the script doesn't check that a backup matches the firmware now on the unit.

**By hand:** only for the [manual install](#-manual-install-without-mib) above. These commands leave
the wireless, audio, AltScreen and Android Auto parts of an M.I.B. install in place, so use the
script for those.

```bash
mount -uw /mnt/app; mount -uw /mnt/system
F=/mnt/system/etc/eso/production
mv $F/smartphone_integrator.json.carplay-stock $F/smartphone_integrator.json
mv $F/dio_manager.json.carplay-stock $F/dio_manager.json
cd /mnt/app/root/hooks && rm -f libcarplay_hook.so maneuver_render flag_atlas.rgba carplay_startup.sh carplay_monitor.sh carplay_processes.sh carplay_cleanup.sh
rm -f /mnt/app/eso/hmi/lsd/jars/carplay_hook.jar /mnt/app/eso/hmi/lsd/jars/carplay_hook_cn.jar
rm -f /mnt/app/root/hooks/carplay.version
rm -rf /mnt/persist/var/app/luka_carplay_maneuver
sync
```

Then reboot the same careful way.

## 📋 Collect logs

Select **CarPlay-RGI → Save logs to SD (+ verbose on)**, or run the `logging` script the same way as
the uninstaller above. Each run makes `<card>/carplay_logs/NNN/` (numbered: the unit clock is often wrong; `info.txt` records the clock
and whether verbose was on).

**Attach `NNN/`, keep `NNN-private/`.** From 1.9 (from luka-dev) the text files in `NNN/` are cleaned
before the folder appears: phone and Wi-Fi names, Bluetooth and IP addresses, serial numbers, the VIN,
phone numbers, coordinates and destinations become placeholders such as `<name-1>`, the same value
always the same one. What a script can't clean goes to `NNN-private/`: crash and error dumps, pictures,
raw captures and the list of placeholders. Send files from it only when a developer asks, and
privately. The cleaning knows the formats our logs use; look through the folder before you publish it.
A folder named `NNN-pending` is an interrupted save: don't publish it.

`NNN/` holds the `/tmp` logs (`*.log*`, `carplay_*`, `*.pid`, never the
shared-memory objects that also live in `/tmp`), `sloginfo` of MMX and RCC, `pidin`, mounts, network,
the hook and jar listing and the two configs we patch. `NNN-private/core/` holds the cores of
`dio_manager`, `maneuver_render`, `smartphone_integrator` and others. A read-only card is remounted writable. The run ends by creating
`/tmp/carplay_verbose`, so: run once, reconnect the phone and use CarPlay, run again to save the
verbose session. The marker is in RAM and goes away on reboot; hook and Java log read it at every
CarPlay session start. Nothing is deleted on the unit. Checked by `scripts/test_logging_mib.sh`.

## ⚠️ Traps

**Never restart the Java stack on a live unit.** `carplay_hook.jar` sits on j9's `-Xbootclasspath`, so
it does nothing until the JVM restarts, and killing j9 counts as a critical-process death that
restarts the whole system (about 50 s, screen black). A redeployed `libcarplay_hook.so` is picked up by
the next `dio_manager` generation; the jar only by a reboot.

**A card written from a Mac carries `._name` and `.DS_Store` files.** `custom.sh` skips them, so an
AppleDouble `._carplay_hook.jar` never lands on j9's boot classpath.

**M.I.B.'s NavActiveIgnore jar must not sit next to ours.** "NavActiveIgnore on" copies
`navignore_audi.jar` / `navignore_vw.jar` to `lsd/jars/NavActiveIgnore.jar`. It replaces
`org.dsi.ifc.carplay.AppState` so `getAppStateID()` and `getOwner()` always return 0, and the CarPlay
lifecycle loses which resources CarPlay owns. `custom.sh` deletes it (and hand-copied `navignore_*.jar`)
without a backup; after a manual install, delete it yourself.

**The unit's shell is bare QNX 6.5.** Pushing files over SSH (the host-side snippets above) fails in
predictable ways:

| Trap | Fix |
|---|---|
| no `scp` binary on the unit | `ssh host 'cat > /path/file.new' < local`, then `chmod`, `mv`, `sync` |
| sshd rate-limits repeated password logins | one multiplexed master (`ControlMaster=auto`, short `ControlPath`) reused by every call |
| `ssh` inside `while read` eats the loop's stdin | always `ssh -n` (or `< /dev/null`) in loops |
| zsh does not word-split unquoted `$OPTS` | put deploy snippets in a `#!/bin/bash` script |
| login banner prints on STDOUT even for `ssh host cmd` | for binary read-back print a marker first (`echo __BEGIN__; cat f`) and strip up to it |
| no `sha256sum`, `cksum`, `tar`, `base64` | the only end-to-end check is reading the file back and `cmp` locally |

`/mnt/app` and `/mnt/system` stay read-only until `mount -uw`. `/tmp` is `/dev/shmem` and cannot hold
directories.

Runtime ownership after the reboot (who starts `maneuver_render`, why it outlives `dio_manager`) is in
[supervisor-lifecycle](supervisor-lifecycle.md).
