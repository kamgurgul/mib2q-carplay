# mib2q-carplay 1.9 - changelog (unreleased)

Changes since [1.8](CHANGELOG-1.8.md). See the [1.9 release notes](RELEASE_NOTES-1.9.md)
for upgrade instructions.

## Green Engineering Menu

- **[DAB cache fix](../deploy/install.md#dab-cache-fix)** under **CarPlay-RGI → CarPlay_diagnostics**
  lets you check free space on the RCC persistence partition and confirm cleanup separately.
  Each cleanup attempt requires a fresh check. The menu reports the remaining space and
  prompts you to reboot manually. Host tests passed. In-car validation is pending.
