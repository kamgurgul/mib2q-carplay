/* Entry for upstream's tests/wireless_media_contract_test.c (hook/wireless/media.c with
 * fixtures). Upstream drives it from its wireless_owner_setup_test.c, together with its
 * in-hook AltScreen module, which this fork does not have; the media suite stands alone. */
int run_media_contract_tests(void);
int main(void) {
    return run_media_contract_tests();
}
