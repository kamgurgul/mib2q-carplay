# CN delta for the Java patch

`java_patch/` replaces whole stock HMI classes. Some of them differ on Chinese firmware, so
that firmware gets its own jar. Each `.patch` here is only the stock difference, applied on
top of the file in `java_patch/`. The approach and the original deltas are
[luka-dev's](https://github.com/luka-dev/mib2q-carplay-rgi).

| Patch | CN stock difference |
|---|---|
| `PartialPopupManagerEvoHigh.patch` | superclass `PartialPopupManager` instead of `AbstractPartialPopupManager` |
| `DisplayManagerMIB2High.patch` | extra display context `dc[34] = {16, 50, 51}` |
| `CarplayDSILifecycleController.patch` | `IDSIResource` getters take no argument, and the transfer priority is `flag ? 2 : 1` |
| `ClusterService.patch` | no satellite-map provider flag, no `updateDestinationInfo(null, 0, 0)` on route end |
| `HighPriorityResourceTracker.patch` | no `ISmartphoneProperties`, no emergency-number methods in the eCall stub, and parking (message 108) only acts for CarPlay phones |
| `ExternalEventsListener.patch` | no `ISmartphoneProperties` |
| `KombiListenerBase.patch` | our own listener stub: six HUD callbacks don't exist in the CN `DSICarKombiListener` |

Two differences need no patch. `ReminderPopupHandler` is patched in the stock bytecode at build time.
`AutomaticDeviceActivator` differs only in where `NO_LASTMODE_ID` is declared.

## Build and checks

| Command | What it does |
|---|---|
| `scripts/build_java.sh` | applies the patches to a copy of `java_patch/` and compiles it against `stock/trains/cn/CN_MU1003_lsd.jar` into `build/carplay_hook_cn.jar` |
| `scripts/test_java_variants.sh` | the patches still apply (no stock jar needed, runs in CI) |
| `scripts/audit_java_variants.sh` | each jar links against every stock HMI it's installed on, and the replaced classes are the same on all of them |
| `scripts/test_java_cn.sh` | the Java suites with the CN jar on a CN HMI |

K1004 (MU1003), P1301 (MU1301) and P1404 (MU1404) share this jar. Their replaced stock classes
are the same. P1002 (MU1002) hasn't been checked because we don't have its `lsd.jxe`.

The patches are strict (`patch -F0`): if an edit in `java_patch/` touches the lines around a CN
difference, the build fails instead of guessing.

## When a patch no longer applies

Regenerate that one patch from the repository root:

```sh
C=de/audi/tghu/navi/app/cluster/ClusterService        # the class named in the build error
T=$(mktemp -d)
cp java_patch/$C.java $T/cn.java
patch $T/cn.java < java_patch_cn/${C##*/}.patch       # then finish the hunks in cn.java.rej by hand
diff -u --label a/$C.java --label b/$C.java java_patch/$C.java $T/cn.java > java_patch_cn/${C##*/}.patch
```

## Adding a firmware

1. Convert its `lsd.jxe` with jxe2jar and put the jar in `stock/trains/base/` or `stock/trains/cn/`.
2. Run `scripts/audit_java_variants.sh`. If it passes, add the train to `train_checked()` in
   `mods/install_MoreIncredibleBash/mod/custom.sh` and to `scripts/test_install_firmware.sh`.
3. If it fails for both jars, that firmware needs its own `java_patch_<name>/`, a build in
   `scripts/build_java.sh` and a jar name in the installer's `java_jar()`.
