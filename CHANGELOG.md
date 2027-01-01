# Changelog

## 3.6.3
- **Option 12 now installs MiCollab Harden v3.0 build 4** (`micollab-harden-v3.0_build4.zip`), which replaces build 3 (KB000129466 v5.0). It fixes the verification tests, which could not complete on MiCollab 9.8 SP3 FP2 (9.8.3.203).
- **Build 3 still counts as installed**, as Mitel says no action is needed where it installed successfully. Only on 9.8.3.203 is it shown as `Incomplete` until build 4 is installed.
- `micollab-mitigations-offline.sh` rebuilt with build 4.

## 3.6.2
- **Fix:** on MiCollab 10.3 HF1 (10.3.0.105) and later, option 13 showed as `INCOMPLETE`: HF1 disables some AWV services itself, which the check took for a half-done option 13. On those versions it is now `Not required`, unless option 13 was run there (its `/root/awv-enable.sh` exists) and every AWV service is off.

## 3.6.1
- **Option 13 (Disable AWV services) is not required on MiCollab 10.3 HF1 (10.3.0.105) and later**, where AWV is disabled by default. It is shown as `Not required` in the menu and report, and is skipped (`Skipped (not required)`) if ticked.

## 3.6.0
- **Option 12 now installs MiCollab Harden v3.0 build 3** (`micollab-harden-v3.0_build3.zip`), which replaces micollab-lockdown V2.0, following Mitel's "MiCollab-Harden Installation Guide" v3:
  - **Upgrade from micollab-lockdown V1.0 / V1.1 / V2.0:** the installed check shows it as `Incomplete` until micollab-harden is installed on top. The questions offer the stored micollab-lockdown settings.
  - **No chat question:** micollab-harden always blocks attachments only. A server where micollab-lockdown used `--chat total` gets native text chat back (UC server restart); the confirm dialog says so.
  - **Restart warning matches the situation:** the UC server restarts on a first install, but only the TCP 36008 filter proxy restarts on top of micollab-lockdown V2.0 or micollab-harden.
  - **10.3 HF1 (10.3.0.105):** on older builds the script notes that MiVB Business Console through the MBG, "Forgot password" and mobile log upload stay LAN only, and that Mitel advises the upgrade. On 10.3 HF1 the AWV Endpoint Block note says AWV is disabled by default.
  - **Lists always passed:** `--mbg`, `--trusted` and `--allow` are always given, so emptying an answer also clears the stored list.
  - **Installed check:** looks at the `micollab-harden` record, fragments, event actions, httpd.conf / masq rules and the `micollab-wsp-proxy` service. `micollab-harden-v3.0` must match the SHA256 in Mitel's guide.
- Option 12 is now called "MiCollab Harden" in the menu and report. Backups go to `/root/harden-prep-<date-time>/`.
- Both offline installers rebuilt with the new package.

## Complete offline version (with 3.5.0)
- `tools/build-offline.sh --full` builds `micollab-patch-installer-offline-full.sh`: all options (1-13) with every pinned Mitel package appended as a tar archive (about 95 MB). Each package is SHA256-checked as it is unpacked. Too large for the repository, so it is built locally and listed in `.gitignore`.

## 3.5.0
- **Option 12 now installs MiCollab Lockdown V2.0 build 5** (`micollab-lockdown_V2.0_build5.zip`), which replaces V1.1, following Mitel's "MiCollab Lockdown V2.0 Installation Guide":
  - **Versions:** 10.3 and later, 10.2.1.205 and 9.8.3.203 (was 10.3.0.18 only). On 10.2.1.205 and 9.8.3.203 the script notes that Mitel offers it only as a temporary measure there.
  - **AWV patch no longer required first:** a missing AWV patch for the version (option 10, 9 or 7) is shown as a warning instead of skipping option 12.
  - **Upgrade from V1.0 / V1.1:** installs on top; the installed check shows V1.x (or an older V2.0 build) as `Incomplete` until V2.0 build 5 is installed, and the questions offer the stored settings.
  - **Trusted hosts at level wan:** V2.0 accepts on-premises Exchange (EWS) calendar push only from `--trusted`, so level `wan` now asks for the Exchange servers (optional).
  - **Checks:** `micollab-lockdown_V2.0` must match the SHA256 in Mitel's guide. The installed check also needs V2.0's late event action and its TCP 36008 filter proxy (`micollab-wsp-proxy`) running.
  - **Install:** warns that the first V2.0 install restarts the UC server and can take up to 5 minutes; afterwards it lists the guide's section 7 steps (`test`, `status` twice, MBG Web Proxy settings, Internet checks).
- `micollab-mitigations-offline.sh` rebuilt with the V2.0 package.

## Offline installer (with 3.4.0)
- **`micollab-mitigations-offline.sh`**: options 10, 11, 12 and 13 in one file for servers that cannot reach GitHub. Mitel's three packages (`AWV-11322_FixPatch_MAS_10.3_HF1.zip`, `MiCollab-10.3-AWC-Endpoint-Block-1.0.tar.gz`, `micollab-lockdown_V1.1.zip`) are embedded and checked against the same pinned SHA256 when unpacked. About 15 MB.
- It is generated from `script.sh` by `tools/build-offline.sh`, so it runs the same code: only the option list and the download step differ. Option 10 is still marked recommended on 10.3.0.18, and `--force` works as in `script.sh`.

## 3.4.0
- **Every patch download is checked against a pinned SHA256** (`PATCH_SHA256` in the script) before it is extracted or run. Before, only options 3, 8, 11 and 12 were checked. A file that doesn't match is deleted and the script stops. A file with no pinned checksum is never downloaded.
- **Downloads check the TLS certificate.** `curl --insecure` is gone. If the certificate check fails (e.g. an old CA bundle on an old MSL), the script says so and retries without it; the pinned SHA256 still rejects anything but the exact file.
- **Downloads go to a new root-only folder**, `/root/micollab-patches-<date-time>`, instead of `/tmp`, where another local user could plant or swap files before root ran them. The folder is kept for Mitel's revert files, and the script prints where it is at the end.

## 3.3.0
- **`--force` command-line option** for option 11 (`MiCollab-10.3-AWC-Endpoint-Block-1.0`). Run with `curl ... | bash -s -- --force`:
  - Runs Mitel's `install.sh --force` on any MiCollab version, not just 10.2 (10.3 normally runs without it). Option 11 shows as `Optional` in the menu on every version.
  - Installs the Endpoint Block again even if it is already installed.
  - Still never ticked for you, and still asks for confirmation.
- `-h` / `--help` lists the options. An unknown option stops the script before it changes anything.

## 3.2.0
- **Option 13: Disable AWV services (MISA-2026-0012 mitigation).** A persistent form of Server Manager's "Stop AWV services", for sites that don't use AWV:
  - Sets each AWV service to `disabled` in the configuration db, so it isn't started at boot, stops it in the admin page's Stop All order, and refreshes the firewall (`remoteaccess-update`), which closes TCP 4443. Includes `sipcfgmgr` / `sipserver` on Mitel 5000 / Axxess.
  - Writes `/root/awv-enable.sh` first, to turn AWV back on.
  - Never ticked for you; asks for confirmation (default No). Its installed check reads each service's db status and whether it is running.
  - While AWV is disabled, the AWV restart after options 7, 9 and 10 is skipped.
  - The same commands were run by hand on a 10.3.0.18 server and held across a reboot.
- README: disclaimer at the top (as is, not a Mitel product, no liability, indemnity for the author(s) and Mitel).

## 3.1.0
- **Option 12: MiCollab Lockdown (MISA-2026-0015).** Runs Mitel's hardening script `micollab-lockdown_V1.0` (package V1.1, KB000129466) on 10.3.0.18, following its README:
  - Checks first (what the separate `lockdown_prep.sh` did): the version, that option 10 (the MISA-2026-0012 patch) is installed, the AWV Endpoint Block's `verify.sh` if it is installed, the package checksums. It also saves backup copies and the original Connection Point setting.
  - Asks for the settings in dialogs: topology, the MBG address(es) (with the MBG cluster nodes and top client sources as hints), level, trusted hosts, extra LAN networks, and native chat mode.
  - Shows the lockdown's preview, asks for confirmation (default No), then installs. The install ends with the lockdown's own self-test.
  - Never ticked for you, like option 11. Its installed check reads the lockdown's configuration db record, template fragments, enforce hook and live rules.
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
