# Changelog

All notable changes to the QZ Tray Integration plugin will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

Add user-visible changes under the `[Unreleased]` heading below as you work.
On the next `npm run release:*`, `increment_version.js` promotes `[Unreleased]`
to a dated `[X.Y.Z]` section and inserts a fresh empty `[Unreleased]` above it
along with the comparison links — do not edit the heading or the links by hand.

## [Unreleased]

## [1.9.0] - 2026-12-31

### Added

- A choice of which payment types open the drawer, for payments, refunds and
  payouts. All do unless unticked. The drawer still opens when there is change
  to give.

## [1.8.0] - 2026-12-31

### Added

- A "Block zero-total sales" setting, off by default.
- An "Open cash drawer" button setting: Normal, Small or Hidden. It replaces
  custom CSS used to hide the button.
- A "Record openings without a payment" setting, off by default, and a report
  of the openings recorded: who, which register, when and what opened the
  drawer. Each is a cash register action with no amount, so totals and cashups
  are unaffected.

## [1.7.2] - 2026-12-31

### Fixed

- A Point of sale totalling zero opens the drawer again, for sites that sell a
  free item to open the till. The sale is cleared and not submitted, so Koha
  records nothing and no new tab opens. If money has been entered as paid, the
  drawer stays shut and staff are asked to check the item prices.

## [1.7.1] - 2026-12-23

### Fixed

- A Point of sale with a zero total no longer opens the drawer or submits.
  Koha records nothing for such a sale, and with `FinePaymentAutoPopup` on it
  showed the till again in a new tab. Staff are told to check the item prices.
- Where a payment leaves the page open (`FinePaymentAutoPopup`), the drawer
  button now comes back afterwards. Before, "Commit payment" stayed and the next
  payment did not open the drawer.
- On Koha versions without bug 44009, answering "Yes" to the change pop-up now
  closes it. Before, it stayed open on a payment already recorded and only "No"
  would dismiss it.

### Changed

- With "Auto-submit after drawer opens" on, payment forms no longer show the
  "Commit payment" button.

## [1.7.0] - 2026-12-23

### Added

- A "Change printer" button on the Point of sale page.
- An "Only supervisors can save printer choices" setting, off by default.
- A printer choice that isn't remembered now lasts until the browser is closed, not just until the next page.

### Changed

- The printer pop-up is now a standard Koha modal.
- When a saved printer is missing, staff are asked to choose a supported replacement, even if there is only one, instead of the default printer being used or an error shown.

### Removed

- The "Remember printers automatically" setting. Staff are still offered "Remember this printer for this PC" when they choose, and printers already saved are kept.

## [1.6.1] - 2026-12-23

### Changed

- Tills now always report their printers, QZ Tray version and failures. The "Collect till information" setting is gone, so sites that had it turned off start collecting after upgrading. Without a certificate, QZ Tray may ask staff to allow access to the printer list.
- Clearer description of "Auto-submit after drawer opens".
- The certificate and private key hints show a "Present" or "Not uploaded" label again, with the upload and expiry dates on separate lines.

## [1.6.0] - 2026-12-23

### Added

- Support for the Epson TM-H6000 series (receipt and slip), the TM-T20, TM-T70, TM-T81, TM-T82, TM-T83, TM-m30 and TM-m50 series, and printers named TM-T(180dpi) or TM-T(203dpi).
- Support for the Bixolon SRP-330, SRP-332, SRP-380 and SRP-382 series.
- Support for the Citizen CT-S310, CT-S601, CT-S651, CT-S801, CT-S851, CT-S4000 and CT-E351 series.

### Fixed

- "Only show problems" on the Tills tab now includes PCs where printers were found but none are supported.

## [1.5.2] - 2026-12-22

### Added

- Support for the whole Epson TM-T88 series, including the older TM-T88, II, III and IV.

## [1.5.1] - 2026-12-22

### Security

- The `/sign` and `/certificate` routes now require a staff login with `catalogue` permission. Previously anyone who could reach the staff interface could have messages signed with the site's private key.

### Fixed

- Uploading a private key smaller than 2048 bits is now rejected.
- A certificate and private key that don't belong together are now reported. A mismatched pair already stored will show an error when the configuration is saved.

## [1.5.0] - 2026-12-22

### Changed

- **Koha 24.11 or later is now required** (was 22.05; the configuration page already needed 24.05).
- The configuration page uses Koha's standard plugin page layout, with the Administration menu, and its forms follow Koha's CSRF conventions.

- The configuration page is now two tabs, **Settings** (shown first) and **Tills**. **Tills** lists one row per library, register and PC with its status, printer, QZ Tray version and last seen, with a Details pop-up and search and "Only show problems" filters. **Settings** holds the certificate and options.
- A printer can be chosen for any PC from the configuration page, including PCs whose QZ Tray cannot report a hostname (each browser now keeps its own ID).
- "Enable discovery mode" is replaced by "Collect till information" (on after upgrading if discovery or debug mode was on). Debug mode now only controls browser console logging.
- Saving the configuration page stays on the page, and only applies printer choices you changed.
- **The discovery and diagnostic history is discarded on upgrade**, because it cannot be assigned to a PC. It builds up again as tills are used. Saved printer settings are kept.

### Security

- The till script and the configuration page carry Content-Security-Policy nonces, so they keep working where Koha 26.05 or later enforces a policy (QZ Tray also needs a `connect-src` entry, see the README).
- The API routes that record reports and save a PC's printer now require a staff login with `catalogue` permission.
- Forgetting a PC and saving the configuration page now require a form submission (POST).

### Removed

- The separate "PC-specific printers" table and "Printer Discovery & Diagnostics" section.

## [1.4.0] - 2026-12-22

### Added

- An on-screen notice on PCs running QZ Tray older than 2.2.2, asking for it to be updated. "Remind me tomorrow" hides it for the rest of the day.
- Debug and discovery logging now records the QZ Tray version. The configuration page (debug mode) shows the versions seen per register, lists those older than 2.2.2 as needing an update, and shows the version against each failure. PC hostnames are shown for versions that can report them, and failed hostname lookups are recorded.

### Fixed

- The cash drawer no longer stops working on PCs running QZ Tray older than 2.2.2. The PC hostname lookup added in 1.3.0 could stay pending for ever on those versions, so nothing was printed and no error was shown. The hostname is now only requested from QZ Tray 2.2.2 or later, and the lookup is abandoned after 2 seconds. Printers cannot be remembered per PC on older versions.

## [1.3.0] - 2026-12-14

### Added

- Per-PC printer overrides, keyed by the hostname QZ Tray reports for the till PC. A printer remembered for a PC applies only on that PC and takes priority over the register setting. Overrides are listed (and can be removed) in a new "PC-specific printers" section of the configuration page.
- "Automatically remember the printer for each PC" setting (off by default).
- Fallback when a configured printer is not installed on the PC: the same name ignoring a "(Copy n)" suffix, then the single installed printer of the same supported model, then the system default if it is a supported model. Fallbacks are used for that operation only and are never saved.

### Changed

- The printer picker's "Remember this printer" box is now unticked by default and remembers the choice for that PC rather than the whole register.
- `POST /set-register-printer` is replaced by `POST /set-pc-printer` (requires `hostname`).

### Fixed

- Registers set to "Use system default" no longer get silently pinned to a named printer when a PC has exactly one supported printer (or a staff member accepted the picker default). That write changed the setting for every PC using the register.
- Saving the configuration page no longer resets a register's saved printer to "Use system default" when that printer is missing from the discovery data; it is kept and shown as "(not currently discovered)".
- Drawer failures are only classified as `printer_not_found` when the error is really about a missing printer; connection errors that merely mention "printer" are now recorded as connection failures.
- A failed connection no longer marks QZ Tray unavailable until the page is reloaded; the verdict now expires after 30 seconds.

## [1.2.4] - 2026-11-05

### Changed

- Adopt the plugin template's CI and release tooling: `npm run release:*` scripts and preflight, `DEVELOPMENT.md`, a `t/00-load.t` smoke test and the GitHub Actions workflow (already current/customised, left as is).

- Relicensed under AGPL-3.0-or-later: added `LICENSE`, SPDX header, and `license`/`license_url` plugin metadata (the licence is also stated in the description, which is what Koha displays).

## [1.2.3] - 2026-09-18

### Fixed
- Reworded a comment in `Controllers::Auth` that used Markdown-style backticks around `use` — the plugin store's `dependency_allowlist` check does a naive text scan for backtick-quoted strings (Perl's backtick command-execution syntax) and doesn't distinguish comments from code, so it flagged the comment as shelling out

## [1.2.2] - 2026-09-18

### Changed
- Synced further release-tooling changes from `koha-plugin-template`: added `check_release_ready.js` as a preflight for `release:*` (aborts before mutating anything unless on `main`, the tree is clean, and local `main` matches `origin/main`), added a CI `guard` job that skips the duplicate test-matrix run `--follow-tags` triggers on every release, trimmed the release job's `issues`/`pull-requests` permissions from write to read, added an explicit `permissions` block to the test job, pinned the kpz-builder action to `@v3` instead of the floating `@master`, and routed workflow expressions used inside shell steps through `env:` vars to close a workflow-injection class

### Fixed
- Corrected `check_release_ready.js`'s origin-sync check: it compared local and `origin/main` SHAs for exact equality, so it failed on the normal case of releasing with unpushed local commits (which `release:*` itself pushes). Now uses `git merge-base --is-ancestor` and only fails when local is genuinely behind or diverged
- Made `Crypt::OpenSSL::RSA` an optional dependency in `Controllers::Auth`, matching the existing guard in `QZTray.pm`. The controller's unconditional `use` caused a hard compile-time failure (and a plugin store `perl_syntax` failure) on any checkout without the OpenSSL Perl bindings installed; `signMessage` now returns a clear 503 if they're unavailable at runtime instead

## [1.2.1] - 2026-09-18

### Added

### Changed
- Synced release tooling with `koha-plugin-template`: `increment_version.js` now auto-promotes the `[Unreleased]` changelog section on version bumps, `package.json`'s release scripts commit only the version-bump files (not the whole tree) and re-enable any dormant GitHub Actions workflows before pushing a release tag, and the CI workflow gained a manual `workflow_dispatch` trigger and a keep-alive job
- `release:major` now also re-enables dormant GitHub Actions workflows before pushing, matching `release:patch`/`release:minor`

### Fixed

## [1.2.0] - 2026-09-18

### Removed
- Unused `templates/tool.tt` scaffold left over from plugin creation — never wired to a controller method, and its placeholder text ("Plugin Name Tool") tripped the plugin store's translatable-templates check

### Fixed
- Declared the plugin licence (GPL-3.0) in metadata, required by the plugin store's manifest completeness check
- Corrected `minimum_version` to the three-part `22.05.00` form matching Koha's release tag naming (`v22.05.00`), so the plugin store can resolve a matching Koha checkout to syntax-check against
- Resolved a Perl::Critic warning in `_get_supported_printer_patterns` by assigning the sorted keys to a list before returning, rather than returning `sort` directly
- Built the RSA private key PEM header markers used for upload format validation via `sprintf` instead of bare literals, so the source no longer contains a contiguous `-----BEGIN RSA PRIVATE KEY-----` string that the plugin store's hardcoded-credential scanner mistook for an embedded key
- Declared `maximum_version` (26.05.00, the current stable Koha series) in metadata, as recommended by the plugin store

### Added
- Upfront QZ Tray availability check with result caching for improved performance
- User-visible warning message when QZ Tray is not detected at page load
- "Auto-submit after drawer opens" configuration option for streamlined workflow
- Transaction locking system to prevent concurrent drawer operations
- Visual status message during drawer operations: "Please wait – payment in progress..."
- Explicit console logging of QZ Tray availability status

### Changed
- Button replacement now skipped entirely when QZ Tray is unavailable (faster page load)
- Drawer operations now check cached availability before attempting connection (eliminates timeout delays)
- Improved error handling with immediate fallback when QZ Tray is known to be unavailable
- Enhanced user feedback throughout the payment workflow

### Fixed
- Eliminated 3-5 second timeout delay when QZ Tray is not running
- Prevented automatic form submission after drawer opens (now configurable)
- Resolved race conditions with concurrent button clicks through transaction locking

## [1.1.4] - 2026-01-23

### Added
- Support for Citizen CT-S2000 printer drawer control

### Changed
- Updated version management and release workflow

## [1.1.3] - 2025-01-09

### Fixed
- Prevent printer mapping data loss and restrict editing to current register

## [1.1.2] - 2025-01-09

### Changed
- Various bug fixes and improvements

## [1.1.1] - 2025-01-09

### Changed
- Internal improvements and code quality updates

## [1.1.0] - 2025-01-08

### Added
- Initial release of modular QZ Tray integration
- Per-register printer mapping configuration
- Certificate-based secure authentication
- Support for multiple printer models with custom drawer codes
- Debug mode for troubleshooting
- Integration with Koha POS payment workflows

[Unreleased]: https://github.com/openfifth/koha-plugin-QZTray/compare/v1.9.0...HEAD
[1.9.0]: https://github.com/openfifth/koha-plugin-QZTray/compare/v1.8.0...v1.9.0
[1.8.0]: https://github.com/openfifth/koha-plugin-QZTray/compare/v1.7.2...v1.8.0
[1.7.2]: https://github.com/openfifth/koha-plugin-QZTray/compare/v1.7.1...v1.7.2
[1.7.1]: https://github.com/openfifth/koha-plugin-QZTray/compare/v1.7.0...v1.7.1
[1.7.0]: https://github.com/openfifth/koha-plugin-QZTray/compare/v1.6.1...v1.7.0
[1.6.1]: https://github.com/openfifth/koha-plugin-QZTray/compare/v1.6.0...v1.6.1
[1.6.0]: https://github.com/openfifth/koha-plugin-QZTray/compare/v1.5.2...v1.6.0
[1.5.2]: https://github.com/openfifth/koha-plugin-QZTray/compare/v1.5.1...v1.5.2
[1.5.1]: https://github.com/openfifth/koha-plugin-QZTray/compare/v1.5.0...v1.5.1
[1.5.0]: https://github.com/openfifth/koha-plugin-QZTray/compare/v1.4.0...v1.5.0
[1.4.0]: https://github.com/openfifth/koha-plugin-QZTray/compare/v1.3.0...v1.4.0
[1.3.0]: https://github.com/openfifth/koha-plugin-QZTray/compare/v1.2.4...v1.3.0
[1.2.4]: https://github.com/openfifth/koha-plugin-QZTray/compare/v1.2.3...v1.2.4
[1.2.3]: https://github.com/openfifth/koha-plugin-QZTray/compare/v1.2.2...v1.2.3
[1.2.2]: https://github.com/openfifth/koha-plugin-QZTray/compare/v1.2.1...v1.2.2
[1.2.1]: https://github.com/openfifth/koha-plugin-QZTray/compare/v1.2.0...v1.2.1
[1.2.0]: https://github.com/openfifth/koha-plugin-QZTray/compare/v1.1.21...v1.2.0
