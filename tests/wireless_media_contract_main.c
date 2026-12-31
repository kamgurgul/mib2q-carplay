/* Leaf of upstream's tests/wireless_owner_setup_test.c (hook/wireless/wireless_hook.c with
 * fixtures), which also drives tests/wireless_media_contract_test.c (hook/wireless/media.c).
 * Its "altscreen" suite needs upstream's in-hook AltScreen module, which this fork does not have. */
#include <stdio.h>

int run_altscreen_owner_tests(void) {
    fputs("altscreen owner suite: no in-hook AltScreen module in this build\n", stderr);
    return 1;
}
