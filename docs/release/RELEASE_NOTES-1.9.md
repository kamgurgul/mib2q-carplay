# mib2q-carplay 1.9 (unreleased)

## DAB cache fix

If your DAB-equipped head unit slows down or reboots repeatedly and you can still open
GEM, go to **CarPlay-RGI → CarPlay_diagnostics → DAB cache fix (1/2)**. This checks
free space on the RCC persistence partition without deleting files. If space is adequate,
stop here.

**Back up the unit before selecting step 2.** It permanently deletes radio cache data,
persistence files, programme guide data and core dumps. After cleanup, check the remaining
space and reboot the head unit from M.I.B. See the
[cleanup instructions](https://github.com/kamgurgul/mib2q-carplay/blob/master/docs/deploy/install.md#dab-cache-fix)
for the exact folders. This feature has passed host tests and still needs in-car validation.

## Upgrading from 1.8

Run the [full setup](https://github.com/kamgurgul/mib2q-carplay#update) with both
`carplay/` and `mod/` from `SD-CARD/` to install the new menu buttons. The menu's
**Install / update CarPlay** button leaves the menu unchanged. Installing the update
doesn't clear any DAB data.
