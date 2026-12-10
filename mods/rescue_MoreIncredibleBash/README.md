# Rescue card: head unit stuck on the boot logo

For a unit whose HMI no longer boots after a CarPlay install: the splash screen keeps coming
back, and GEM and M.I.B. can't be reached. This SD card removes the CarPlay jar without opening
the unit. If an older installer patched `usblauncher_otg.lua`, it also puts the stock file back,
and it puts back the stock display manager library if the installer patched it (touch cursor).

The card comes from [luka-dev/mib2q-carplay-rgi](https://github.com/luka-dev/mib2q-carplay-rgi/tree/main/rescue_MoreIncredibleBash).
It was confirmed on a car there on 2026-09-26
([upstream issue #24](https://github.com/luka-dev/mib2q-carplay-rgi/issues/24)).

## What is in this folder

| File | Goes to | What it does |
| --- | --- | --- |
| `Swdlautorun.txt` (empty) | SD card root | Turns on SWDL autorun, so the card's script runs at start-up while GEM and M.I.B. can't be opened. M.I.B. ships it switched off as `_Swdlautorun.txt` |
| `Launcher/stuff.sh` | `Launcher/` on the card, replacing M.I.B.'s | M.I.B. 3.7.1's own script with three blocks added at the start (see below) |

The three added blocks:

1. They delete `carplay_hook.jar` and `carplay_hook_cn.jar` from `/mnt/app/eso/hmi/lsd/jars`.
   This is the file the HMI loads, and it is where this project's installer puts its jar.
2. They copy `/mnt/system/etc/usblauncher_otg.lua.carplay-stock` over `usblauncher_otg.lua`, but
   only when that backup exists. This project's installer does not patch that file, so this
   only matters on a unit that once had luka-dev's installer. The backup is kept.
3. They copy `/mnt/app/eso/lib/libdm_modMain.so.carplay-stock` over `libdm_modMain.so`, but only
   when that backup exists. This project's installer leaves it when it patches the display
   manager's alpha blending for the touch cursor ring (1.6). The backup is kept, and the card
   copy from the install is in `carplay_backup/libdm_modMain.so.stock` on the release card.

After that, M.I.B.'s normal steps run: its backup, then its launcher.

## Prepare the SD card

1. Put the **M.I.B. 3.7.1** build
   ([release](https://github.com/Mr-MIBonk/M.I.B._More-Incredible-Bash/releases/tag/V3.7.1)) on a
   FAT32 SD card, as usual. Use this version: `stuff.sh` here is 3.7.1's script.
2. Copy this folder's files over it, replacing the existing ones:
   - `Swdlautorun.txt` into the card root;
   - `Launcher/stuff.sh` into `Launcher/`.

## Use

1. Battery off.
2. Insert the SD card.
3. Battery on.
4. Ignition on, or start the engine.
5. Wait. On the confirmed car the screen went splash → black → splash → black, and then a hard
   reset with the button combination was needed.
6. The red SWDL menu appears. Press **Continue**, then **Cancel**, and remove the SD card.
7. The HMI boots normally, without CarPlay.

## Afterwards

- The rescue removes only the jar. The rest of the install is still on the unit: the hooks in
  `/mnt/app/root/hooks/`, and the patched `smartphone_integrator.json` and `dio_manager.json`.
  Either run the uninstaller (`mods/uninstall_MoreIncredibleBash/`, which puts back the
  `.carplay-stock` backups), or install a fixed release again.
- Keep this card as a separate rescue card. Every time it runs, it deletes the CarPlay jar
  again. To use the card for anything else, delete `Swdlautorun.txt` and put back M.I.B.'s own
  `Launcher/stuff.sh`.

## License

`Launcher/stuff.sh` is M.I.B.'s script
([Mr-MIBonk/M.I.B._More-Incredible-Bash](https://github.com/Mr-MIBonk/M.I.B._More-Incredible-Bash),
GPL-2.0) with the rescue blocks added by luka-dev. It is kept unchanged here.
