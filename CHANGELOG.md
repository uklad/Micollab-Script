# Changelog

## Unreleased
- README: new "Advisories not covered" section, from a check against Mitel's advisory list on 2026-12-04. It lists MISA-2026-0002 and MISA-2024-0027 (Mitel patches not in the script), the upgrade-only advisories, and the OS / library advisories.

## 3.0.0
- **Menu works in PuTTY:**
  - Borders use Unicode box characters on a UTF-8 locale (`NCURSES_NO_UTF8_ACS=1`), and ASCII otherwise. This replaces the `lqqqk` / `x` characters PuTTY showed.
  - `MENU_LINES=unicode|ascii|acs` overrides the border style.
- **Menu theme:** blue background again, with a black box so the red / green / yellow rows stay readable. The selected row is highlighted in blue.
- **Menu fits the terminal:**
  - Its width and height come from the window size, so it works in 80 x 24.
  - Each row starts with its status (`RECOMMENDED`, `Installed <date>`, `Newer <version>`, `INCOMPLETE`, `Not required`, `Optional`), then the versions, then what it fixes. A narrow window cuts off only the end of the row.
- **New cyan colour** for the optional AWV Endpoint Block (option 11) on 10.2 / 10.3.
- **Status report** has separate `MiCollab version` and `Fixes` columns.
- **Patch files moved** into `patches/`. The CVE-2024-41714 zips no longer have spaces in their names.
- **Script reorganised** into numbered sections, with all server paths and option data at the top. Everything runs from `main()`, so a partly downloaded script never runs.
- **Small fixes:**
  - Backup names are printed correctly (`views_old.py`).
  - Install and verify dates are always shown as `YYYY-MM-DD HH:MM`.
- **Repository:** `CHANGELOG.md` and `.gitattributes` added. `.gitattributes` keeps `script.sh` with LF line endings.

## 2.4.0
- Option 11: AWV Endpoint Block (MISA-2026-0012 mitigation). It is never ticked automatically, and it asks for confirmation.

## 2.3.1
- The MISA-2026-0012 CVE numbers are shown on option 10.

## 2.3.0
- A flashing MISA-2026-0005 upgrade warning on releases before 9.8.3.203 / 10.2.1.205.
- The README has a cache-busting install command.

## 2.2.x
- A plain-text status report at the end of every run. It lists every option, including those not required, and also prints when nothing is selected.
- MISA numbers are shown beside the CVEs.

## 2.1.0 and earlier
- Installed checks for every patch, and verification after each install.
- The menu is colour-coded and in version order.
- AWV and tomcat restarts are automatic.
- Added the CVE-2025-52914, MISA-2026-0006 and MISA-2026-0012 patches.
