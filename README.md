# MiCollab Patch Installer

> [!WARNING]
> **Disclaimer - read before use**
>
> This script and everything in this repository (including `micollab-ioc-check.sh` and the patch files) are provided **"as is", without warranty of any kind**, express or implied, including but not limited to warranties of merchantability, fitness for a particular purpose, accuracy and non-infringement.
>
> - **Not a Mitel product.** This is an independent, unofficial tool. It is not written, supported, endorsed or reviewed by Mitel Networks Corporation or its affiliates ("Mitel"). Mitel product names, advisories and patches are referred to only to identify them. Always follow Mitel's own advisories and knowledge-base articles, and contact Mitel or your Mitel partner for support.
> - **Use at your own risk.** The script changes live servers: it installs patches, changes Apache and firewall configuration, and stops or restarts services. It can cause outages, data loss or security problems. Test it first, take a backup and a VM snapshot, and run it only in a maintenance window, on systems you are authorised to change.
> - **No liability.** To the fullest extent permitted by law, neither the author(s) and contributors of this repository nor Mitel shall be liable for any direct, indirect, incidental, special, consequential or exemplary damages (including loss of service, data, revenue or profit, or security breaches) arising from the use of, or inability to use, this script or its output, even if advised of the possibility of such damages.
> - **Indemnity.** By downloading or running this script you agree to indemnify, defend and hold harmless the author(s) and contributors of this repository, and Mitel, from and against any claims, losses, liabilities, damages, costs and expenses (including reasonable legal fees) arising from your use or misuse of it.
> - **No guarantee of security.** A clean result from the installed checks or from `micollab-ioc-check.sh` does not prove a server is patched or uncompromised.
>
> If you do not accept these terms, do not use this script.

A bash script (v3.6.0) for Mitel MiCollab servers. It:

- checks which Mitel security patches the server needs,
- installs the ones you tick,
- verifies each install,
- prints a status report you can paste into a spreadsheet.

It covers MiCollab 6.0 to 10.3:

| Advisory | CVE(s) | Option(s) |
|---|---|---|
| MISA-2024-0021 | CVE-2024-41714 | 2, 4, 6 |
| MISA-2024-0023 | CVE-2024-35287 | 4, 6 |
| MISA-2024-0028 | CVE-2024-47223 | 5 |
| MISA-2024-0029 | CVE-2024-41713 (also corrects CVE-2025-52913 / MISA-2025-0007) | 1 |
| MISA-2025-0008 | CVE-2025-52914 | 3, 8 |
| MISA-2026-0006 | - | 7, 9 |
| MISA-2026-0012 | CVE-2026-133275, CVE-2026-133303, CVE-2026-133311, CVE-2026-133323, CVE-2026-133324 | 10, plus the optional mitigations in 11 (AWV Endpoint Block) and 13 (Disable AWV services) |
| MISA-2026-0015 | - (actively exploited; fixed in MiCollab 10.3 HF1, 10.3.0.105: upgrade) | 12: Mitel's MiCollab Harden v3.0 hardening script (10.3 and later, 10.2.1.205, 9.8.3.203) |
| MISA-2026-0005 | - | No patch; the script warns when the server must be upgraded |

See [Advisories not covered](#advisories-not-covered) for the MiCollab advisories the script has no option for.

## Contents
- [Quick start](#quick-start)
  - [Offline: options 10-13 without GitHub](#offline-options-10-13-without-github) (and the complete offline version)
- [Requirements](#requirements)
- [What it does](#what-it-does)
- [What it doesn't do](#what-it-doesnt-do)
- [The menu](#the-menu)
- [Options](#options)
- [Preselection by version](#preselection-by-version)
- [MISA-2026-0005 upgrade warning](#misa-2026-0005-upgrade-warning)
- [Advisories not covered](#advisories-not-covered)
- [Installed checks](#installed-checks)
- [Status report](#status-report)
- [Notes per option: install, check, revert](#notes-per-option-install-check-revert)
- [Repository layout](#repository-layout)
- [Maintaining the script](#maintaining-the-script)

## Quick start
Take an MSL backup first, then run this as root on the MiCollab server:
```
curl -fsSL https://github.com/uklad/Micollab-Script/raw/main/script.sh | bash
```
GitHub caches the raw file for up to 5 minutes, so straight after a change you may get the previous version. Adding a timestamp to the URL skips the cache:
```
curl -fsSL "https://raw.githubusercontent.com/uklad/Micollab-Script/main/script.sh?$(date +%s)" | bash
```
The first line the script prints shows which version you got, e.g. `MiCollab Patch Installer v3.1.0`. The menu title shows it too.

To only see what's installed, run it and press **Cancel** (or tick nothing). Nothing is changed, and you still get the [status report](#status-report).

### Offline: options 10-13 without GitHub
For a server that can't reach GitHub, `micollab-mitigations-offline.sh` holds options 10, 11, 12 and 13 (the MISA-2026-0012 patch, the AWV Endpoint Block, MiCollab Harden and Disable AWV services) in one file, with Mitel's three packages inside it. It runs the same code as `script.sh` and nothing is downloaded.
1. Download [`micollab-mitigations-offline.sh`](https://github.com/uklad/Micollab-Script/raw/main/micollab-mitigations-offline.sh) (about 15 MB).
2. Copy it to the server, e.g. to `/root` with WinSCP. Use binary transfer mode so the line endings stay LF.
3. As root: `bash /root/micollab-mitigations-offline.sh` (add `--force` for option 11's force install).

Each package is checked against its pinned SHA256 as it is unpacked, so a damaged copy stops with a checksum error before anything is installed.

**Complete offline version (all options 1-13).** `micollab-patch-installer-offline-full.sh` is the whole installer with all 13 Mitel packages inside, about 95 MB. That's too large to keep in this repository, so build it yourself from a clone (Git Bash on Windows works):
```
bash tools/build-offline.sh --full
```
Copy it to the server in **binary** mode (it ends in a tar archive of the packages; don't open it in a text editor), then as root: `bash /root/micollab-patch-installer-offline-full.sh` (add `--force` for option 11's force install). It works like `script.sh`, with the same menu, checks and report, and every package is SHA256-checked as it is unpacked.

## Requirements
- Run as **root** on the MiCollab server.
- `dialog` for the menu. The script stops with an error if it isn't installed.
- `curl` to download the patch files from this repository, so the server needs HTTPS access to `github.com`.
- A **maintenance window** for options 7, 9, 10, 11, 12 and 13. They restart or stop AWV, or restart Apache or the firewall (see [Notes per option](#notes-per-option-install-check-revert)).
- For option 12: the network details Mitel's hardening script needs (topology, the external MBG's LAN address, trusted hosts). The script asks for them.

## What it does
1. **Detects the MiCollab version** (`config getprop sysconfig MasVersion`) and works out which patches Mitel recommends for it.
2. **Checks what is already installed.** It looks at what each patch actually changes on the server: files (by MD5/SHA256), the NPM Revision record that `sinfo` shows, the live `httpd.conf` rules, and RPM package versions. See [Installed checks](#installed-checks).
3. **Shows a colour-coded menu.** Recommended and incomplete patches are already ticked.
4. **Installs the patches you tick**, following Mitel's instructions for each one:
   - It downloads the files from this repo into a new root-only folder, `/root/micollab-patches-<date-time>`, and checks every download against a SHA256 pinned in the script before it is extracted or run. A file that does not match is deleted and nothing is installed from it.
   - It keeps the original files as backups.
   - It skips patches that are already installed, and never downgrades an RPM.
5. **Restarts what the patches need**, once at the end: the AWV services after an AWV patch, and tomcat after the ChangeSettingsPortlet patch.
6. **Verifies every install** with the same check. If anything didn't apply, it lists it and exits with an error.
7. **Prints a status report** as a plain-text table, however the script ends.

## What it doesn't do
- **It doesn't revert patches.** You revert by hand; the steps are in [Notes per option](#notes-per-option-install-check-revert).
- **It doesn't reboot.** Option 5 needs a reboot, and the script reminds you at the end.
- **It doesn't upgrade MiCollab.** Where Mitel only offers an upgrade, you have to upgrade instead. This covers MISA-2026-0005, and MISA-2026-0006 on 10.0 - 10.2 other than 10.2.1.205.
- **It doesn't apply the MBG or Server Manager mitigations** in Mitel's advisories, or the network-level mitigations for versions the hardening script doesn't support (MISA-2026-0015 Mitigations, Scenarios 1 to 5). The exceptions are the AWV Endpoint Block (option 11), the MiCollab Lockdown (option 12) and Disable AWV (option 13, a persistent form of "Stop AWV services"), which you must tick and confirm yourself.
- **It doesn't check for signs of compromise.** MISA-2026-0015 asks you to check logs and alerts for exploitation **before** applying any mitigation; do that first.
- **It doesn't answer Mitel's prompts for you.** Options 1, 4 and 6 run Mitel's `patcher.sh`, which asks whether to run maintenance from Hard Disk: answer **N**.
- **It doesn't take a backup.** Take an MSL backup first, as Mitel advises.

## The menu
```
+------------------ Patch Selector v3.2.0 - MiCollab 9.8.1.5 ------------------+
| Space = tick / untick     Enter = install the ticked options                  |
| Red = recommended / incomplete   Green = installed   Yellow = not required    |
| Cyan = optional                                                               |
|  UPGRADE REQUIRED - MISA-2026-0005 (9.8.3.203 / 10.2.1.205 or later)          |
| +---------------------------------------------------------------------------+ |
| |[X] 1  RECOMMENDED           6.0.206.0 - 9.8.2.12, MiVB-X  CVE-2024-4171  | |
| |[ ] 2  Not required          9.7.1.13 (9.7 SP1)            CVE-2024-4171  | |
| |[ ] 5  Installed 2024-11-17  9.8.0.33 - 9.8.1.201          CVE-2024-4722  | |
| |                                  ...                                      | |
| +---------------------------------------------------------------------------+ |
|                         <  OK  >          <Cancel>                            |
+-------------------------------------------------------------------------------+
```
Each row starts with the option's status, then the MiCollab versions it is for, then what it fixes and any warning. On a narrow terminal, only the end of the row is cut off. Widen the PuTTY window to see the whole row.

**Colours** (blue background, black box):
- **Red** - recommended for this version, or **incomplete**. These are ticked for you.
- **Green** - installed (with the date), or a newer version is installed. These are skipped if you tick them.
- **Yellow** - not required for this version.
- **Cyan** - optional: the AWV Endpoint Block (option 11) on 10.2 / 10.3, MiCollab Harden (option 12) on 10.3 and later, 10.2.1.205 and 9.8.3.203, and Disable AWV (option 13) on any server with AWV. They are never ticked for you.

**Size:** the menu fits itself to the terminal and is as wide as the window allows. It works in a standard 80 x 24 PuTTY window, where the list scrolls if needed.

**Borders in PuTTY.** dialog normally draws its borders with the VT100 line-drawing character set. PuTTY ignores that set in its default UTF-8 mode, so the borders come out as `lqqqqk` and `x`. The script avoids this:
- When the server's locale is UTF-8, it sets `NCURSES_NO_UTF8_ACS=1`, so real Unicode box characters are sent.
- Otherwise it uses dialog's `--ascii-lines` (`+`, `-` and `|`).

If the borders still look wrong, choose the style with `MENU_LINES`:
```
curl -fsSL https://github.com/uklad/Micollab-Script/raw/main/script.sh | MENU_LINES=ascii bash
```
| `MENU_LINES` | Borders |
|---|---|
| `auto` (default) | Unicode on a UTF-8 locale, ASCII otherwise |
| `unicode` | Unicode box characters. Needs PuTTY's *Window > Translation > Remote character set* to be UTF-8 |
| `ascii` | `+ - \|`, which work in any terminal |
| `acs` | dialog's own default (VT100 line drawing). Works in PuTTY with *Enable VT100 line drawing even in UTF-8 mode* ticked |

The theme is written to a temporary file and passed to dialog with `DIALOGRC` just for this run. The server's own dialog settings are not changed.

## Options
| # | MiCollab version(s) | Fixes | Notes |
|---|---|---|---|
| 1 | 6.0.206.0 - 9.8.2.12 (6.0 to 9.8 SP2), MiVB-X | CVE-2024-41713 (MISA-2024-0029) | Runs Mitel's `patcher.sh` |
| 2 | 9.7.1.13 (9.7 SP1) | CVE-2024-41714 (MISA-2024-0021) | |
| 3 | 9.8.x below 9.8.3.103 | CVE-2025-52914 (MISA-2025-0008) | Restarts tomcat (no user impact) |
| 4 | 9.8.0.33 (9.8 GA) | CVE-2024-41714 (MISA-2024-0021) & CVE-2024-35287 (MISA-2024-0023) | Runs Mitel's `patcher.sh` |
| 5 | 9.8.0.33 - 9.8.1.201 (9.8 GA to SP1 FP2) | CVE-2024-47223 (MISA-2024-0028) | **Reboot required** |
| 6 | 9.8.1.5 (9.8 SP1) | CVE-2024-41714 (MISA-2024-0021) & CVE-2024-35287 (MISA-2024-0023) | Runs Mitel's `patcher.sh` |
| 7 | 9.8.3.203 (9.8 SP3 FP1) | MISA-2026-0006 | **Restarts AWV** |
| 8 | 10.0.x.x | CVE-2025-52914 (MISA-2025-0008) | Restarts tomcat (no user impact) |
| 9 | 10.2.1.205 (10.2 SP1 FP2) | MISA-2026-0006 | **Restarts AWV** |
| 10 | 10.3.0.18 (10.3) | MISA-2026-0012 (CVE-2026-133275, 133303, 133311, 133323, 133324) | **Restarts AWV** |
| 11 | 10.2.x / 10.3.x | MISA-2026-0012 mitigation: AWV Endpoint Block | **Disables AWV.** Only for sites that don't use AWV |
| 12 | 10.3+, 10.2.1.205, 9.8.3.203 | MISA-2026-0015 mitigation: MiCollab Harden | **Blocks Internet access except MiCollab Client.** Asks for settings, shows a preview; the first install may restart the UC server |
| 13 | any with AWV | MISA-2026-0012 mitigation: Disable AWV services | **Stops AWV conferencing, also after a reboot.** Only for sites that don't use AWV. Writes `/root/awv-enable.sh` to undo |

## Preselection by version
| MiCollab version | Ticked option(s) |
|---|---|
| 9.7.0.27 | 1 |
| 9.7.1.13 | 1, 2 |
| 9.7.1.110 | 1 |
| 9.8.0.33 | 1, 3, 4, 5 |
| 9.8.1.5 | 1, 3, 5, 6 |
| 9.8.1.108 | 1, 3, 5 |
| 9.8.1.201 | 1, 3, 5 |
| 9.8.2.12 | 1, 3 |
| Any other 9.8.x below 9.8.3.103 (e.g. 9.8.3.1) | 3 |
| 9.8.3.203 | 7 |
| 10.0.x.x | 8 |
| 10.2.1.205 | 9 |
| 10.3.0.18 | 10 |
| Any other version | none |

How the checks change what is ticked:
- Options that are already installed are unticked.
- Incomplete options are ticked.
- Options 11 and 12 are never ticked, even when incomplete.
- On MiCollab 6.0 - 9.6 and MiVB-X, tick **option 1** yourself. It is only ticked automatically on the versions above.

## MISA-2026-0005 upgrade warning
All MiCollab systems before **9.8.3.203** (9.x and earlier) or **10.2.1.205** (10.x) must be **upgraded** to address MISA-2026-0005. No patch in this script fixes it. On those versions the script:
- flashes a red warning when it starts,
- shows `UPGRADE REQUIRED` in the menu,
- adds an `MISA-2026-0005: UPGRADE REQUIRED` line to the status report,
- flashes the warning again after the report.

The flashing works by redrawing the text, so it shows even where the terminal's own blinking is turned off, as it is in PuTTY by default.

## Advisories not covered
Checked against [Mitel's security advisories](https://www.mitel.com/support/security-advisories) on 2026-12-04. The script has no option for these MiCollab advisories. Every version they affect is older than 9.8.3.203 / 10.2.1.205, so the script already shows the [MISA-2026-0005 upgrade warning](#misa-2026-0005-upgrade-warning) on those servers. Upgrading fixes all of them.

**Mitel has a patch, but it isn't in this script.** Get the patch from the KB article if the server can't be upgraded yet:

| Advisory | CVE | Issue | Affected | Mitel's patch is for | KB article |
|---|---|---|---|---|---|
| MISA-2026-0002 | CVE requested | AWV SQL injection and privilege escalation (critical) | 10.2.0.24 and earlier | 9.8.0.33 - 9.8.3.103 and 10.0.0.26 - 10.2.0.24 | KB000127339 |
| MISA-2024-0027 | CVE-2024-47912 | AWV authentication bypass: conference recordings can be listened to or deleted (high) | 9.8.1.201 and earlier | 9.7 and later | KB000116491 |

**Fixed only by upgrading (no patch):**

| Advisory | CVE | Issue | Fixed in |
|---|---|---|---|
| MISA-2024-0029 | CVE-2024-55550 | Local file read (low) | Mostly mitigated in 9.8.2.12 |
| MISA-2024-0026 | CVE-2024-47189 | AWV API SQL injection | 9.8.2.12 |
| MISA-2024-0025 | CVE-2024-47224 | AWV CRLF injection | 9.8.2.12 |
| 24-0022 | CVE-2024-41712 | Web Conferencing command injection | Later than 9.8.1.5 |
| 24-0015, 24-0016 | CVE-2024-35314, CVE-2024-35315 | Desktop client argument injection / privilege escalation | Later than 9.7.1.110 |
| 24-0013, 24-0014 | CVE-2024-35285, CVE-2024-35286 | NPM command injection / SQL injection | Later than 9.8.0.33 |

**MISA-2026-0015 on other versions:** the hardening script (option 12) runs on 10.3 and later, 10.2.1.205 and 9.8.3.203. Other versions should be upgraded. Until then, Mitel's "MISA-2026-0015 Mitigations" document (KB000129466, Scenarios 1 to 4) describes network-level mitigations. These apply to MiVB SVI too. The script doesn't apply them.

**Operating-system and library advisories:**
- MISA-2026-0003 and MISA-2026-0004 (Linux kernel) affect MiCollab 10.x. The fix is an OS update, see KB000127609 and KB000127880.
- MISA-2026-0014 (OpenJDK): Mitel is still investigating MiCollab.
- MISA-2026-0008 (PHP) and MISA-2026-0010 (Brotli): MiCollab is not affected.

## Installed checks
Every option is checked before the menu opens. The same check runs again just before an option is installed, so a patch applied by an earlier choice isn't applied twice. It runs once more afterwards to **verify** the install.

| Option(s) | Counts as installed when |
|---|---|
| 1 | **All three** are present:<br>- The latest `/usr/vm/config/Revision` entry (what `sinfo` shows) is `CVE-2024-41713 : Path Traversal Combined Fix Patch`, and not `REVERSED`.<br>- The `26npm-ivr-rewrite` template holds both `[R=404]` rules (`/npm-admin`, `/npm-pwg`).<br>- The live `httpd.conf` passes Mitel's check: `grep "npm.*404" /etc/httpd/conf/httpd.conf` shows an npm-admin rule and an npm-pwg rule. |
| 2, 4, 6 | `views.py` and `feedback.py` match the patched files by MD5. `feedback.py` is different for each version, so it decides which of the three options is installed. |
| 4, 6 (also) | CVE-2024-35287 / NPM-4630: the latest Revision entry is `NPM-4630 - Server Console escape to bash as root.` and `/usr/vm/bin/startnpm` matches the patched file by MD5. |
| 5, 7, 9, 10 | The exact RPM version is installed, **or a newer one** (shown as `Newer x`). The option is then skipped, so the package is never downgraded. |
| 3, 8 | The live `ChangeSettingsPortlet.jar` matches the patched jar by MD5. |
| 11 | All three files that Mitel's `install.sh` puts under `/etc/e-smith/templates-custom` match the package by SHA256: `26AWVBlockEndpoints`, `99awcBlockEndpoints` and `90local_chk10BlockAWVPorts`. Mitel's "temporarily re-open" flag, `/etc/awv-web-endpoints-enabled`, must also be absent. |
| 12 | The `micollab-harden` record in the configuration db has a Level, **and** all of these are there: its four template fragments (`05MiCollabHarden`, `24MiCollabHarden`, `99MiCollabHarden`, `90local_chk05MiCollabHarden`), the `micollab-harden-enforce` and `micollab-harden-late` event actions, its rules in the live `httpd.conf` and `masq`, the `micollab-wsp-proxy` service running, and the stored version is 3.0 build 3. Only a `micollab-lockdown` record (V1.0 / V1.1 / V2.0), micollab-harden 1.0, or an older build counts as incomplete (install again to upgrade); a newer one as `Newer`. |
| 13 | Every AWV service (`tnsdvr-monitor ths mcud ivrd cdr_buffer eocpctl tnsd tnsdvr cpctl muxerd awcwss`, plus `sipcfgmgr sipserver` on Mitel 5000 / Axxess) has `status` `disabled` in the configuration db, **and** none of them is running (`run: /service/<name>`, or an `awc/wss/` process for `awcwss`). The installed date is the date of `/root/awv-enable.sh`. |

**Incomplete** means only some parts were found. The option is shown in red and ticked (except options 11, 12 and 13), so running the script completes it. Options 4 and 6 then install only the part that is missing.

An option is only flagged as incomplete on versions the issue affects:
- option 1 up to 9.8.1.201,
- options 2, 4 and 6 up to 9.8.1.5.

Later releases include the fix and can share some patched files. For example, 9.8.2.12's `feedback.py` matches a CVE-2024-41714 patch file while its `views.py` is newer. A partial match on those versions is shown as not required.

## Status report
The report prints when the script finishes. It also prints if the script stops early with an error, or if you tick nothing or press Cancel. Each option is checked again for the report, so it shows the server's state at the end of the run.

```
PATCH STATUS REPORT
Hostname:          mcollab01
MiCollab version:  9.8.1.5
Report date:       2026-12-01 12:22
Installer version: 3.2.0
MISA-2026-0005:    UPGRADE REQUIRED (all systems prior to 9.8.3.203 or 10.2.1.205)

Option | MiCollab version             | Fixes                                                             | Status        | Installed on     | This run     | Notes
-------+------------------------------+-------------------------------------------------------------------+---------------+------------------+--------------+----------------
1      | 6.0.206.0 - 9.8.2.12, MiVB-X | CVE-2024-41713 (MISA-2024-0029)                                   | Installed     | 2026-12-01 12:22 | Installed    | -
2      | 9.7.1.13 (9.7 SP1)           | CVE-2024-41714 (MISA-2024-0021)                                   | Not required  | -                | Not selected | -
3      | 9.8.x below 9.8.3.103        | CVE-2025-52914 (MISA-2025-0008)                                   | Installed     | 2026-12-01 12:22 | Installed    | -
4      | 9.8.0.33 (9.8 GA)            | CVE-2024-41714 (MISA-2024-0021) & CVE-2024-35287 (MISA-2024-0023) | Not required  | -                | Not selected | -
5      | 9.8.0.33 - 9.8.1.201         | CVE-2024-47223 (MISA-2024-0028)                                   | Installed     | 2024-11-17 10:40 | Installed    | Reboot required
6      | 9.8.1.5 (9.8 SP1)            | CVE-2024-41714 (MISA-2024-0021) & CVE-2024-35287 (MISA-2024-0023) | Installed     | 2026-12-01 12:22 | Installed    | -
7      | 9.8.3.203 (9.8 SP3 FP1)      | MISA-2026-0006                                                    | Not required  | -                | Not selected | -
8      | 10.0.x.x                     | CVE-2025-52914 (MISA-2025-0008)                                   | Not required  | -                | Not selected | -
9      | 10.2.1.205 (10.2 SP1 FP2)    | MISA-2026-0006                                                    | Not required  | -                | Not selected | -
10     | 10.3.0.18 (10.3)             | MISA-2026-0012 (CVE-2026-133275, 133303, 133311, 133323, 133324)  | Not required  | -                | Not selected | -
11     | 10.2.x / 10.3.x              | MISA-2026-0012 mitigation: AWV Endpoint Block                     | Not required  | -                | Not selected | -
12     | 10.3+, 10.2.1.205, 9.8.3.203 | MISA-2026-0015 mitigation: MiCollab Harden                        | Not required  | -                | Not selected | Needs 10.3 or later, 10.2.1.205 or 9.8.3.203: upgrade, then install
13     | any with AWV                 | MISA-2026-0012 mitigation: Disable AWV services                   | Not installed | -                | Not selected | Optional: only for sites that do not use AWV
```

| Column | Values |
|---|---|
| Status | `Installed`, `Newer version installed`, `Incomplete`, `Not installed` (recommended or optional, but not installed), `Not required` |
| Installed on | `YYYY-MM-DD HH:MM` where the script can tell, `-` otherwise |
| This run | `Installed`, `Failed`, `Skipped (already installed)`, `Skipped (newer installed)`, `Skipped (wrong version)`, `Skipped (not confirmed)`, `Skipped (no AWV services)`, `Not run`, `Not selected` |
| Notes | What is missing (`Incomplete`), the newer package version, `Recommended for <version>`, `Reboot required`, a failed AWV restart, option 11's and option 13's state, and option 12's settings (topology, level, chat) |

**Into a spreadsheet:** copy the table and paste it into Excel or Google Sheets. Then split it into columns with `|` as the separator: **Data > Text to Columns** in Excel, **Data > Split text to columns** in Google Sheets.

## Notes per option: install, check, revert
None of these revert steps are run by the script; you do them by hand. Downloads are extracted to `/root/micollab-patches-<date-time>` (the script prints the folder at the end), so the revert files Mitel includes are found there afterwards.

### Option 1 - CVE-2024-41713 (MISA-2024-0029)
- **Install:** runs Mitel's `patcher.sh` from `security_CVE-2024-41713_MiCollab.tar.gz`. When it asks to run maintenance from Hard Disk, answer **N**.
- **Check:** `sinfo`, and `grep "npm.*404" /etc/httpd/conf/httpd.conf`, which must show an npm-admin and an npm-pwg rule.

### Options 2, 4, 6 - CVE-2024-41714 (MISA-2024-0021), with CVE-2024-35287 (MISA-2024-0023) on 4 and 6
- **Install:** copies the patched `views.py` and `feedback.py` into place. The originals are kept as `views_old.py` and `feedback_old.py`, and an existing backup is never overwritten, so the original survives a re-run. Options 4 and 6 also run the NPM-4630 `patcher.sh` (answer **N** to the maintenance prompt).
- **Revert:** rename the `_old.py` files back.

### Option 5 - CVE-2024-47223 (MISA-2024-0028)
- **Install:** installs `awc-web-9.8.1.103-1.i386.rpm` with `rpm -Uvh --noscripts`, as in Mitel's instructions. The same RPM is used for every 9.8 system from GA to SP1 FP2.
- **Reboot:** it **needs a reboot** to take effect. The script reminds you but doesn't reboot, because Mitel says to reboot when convenient for the customer. The issue is fixed without a patch in 9.8.2.12 and later.
- **Revert:** from the download folder (`/root/micollab-patches-<date-time>`), run the command for your version, then reboot:
  ```
  # 9.8 SP1 FP2
  rpm -Uvh --noscripts --oldpackage awc-web-9.8.1.102-1.i386.rpm
  # 9.8 SP1 and 9.8 GA
  rpm -Uvh --noscripts --oldpackage awc-web-9.8.0.8-1.i386.rpm
  ```

### Options 3 and 8 - CVE-2025-52914 (MISA-2025-0008)
- **Install:** replaces `ChangeSettingsPortlet.jar` in `/var/lib/tomcat7/webapps/ChangeSettingsPortlet/WEB-INF/lib` (9.8, option 3) or `/var/lib/tomcat9/...` (10.0, option 8):
  - The original is renamed to `ChangeSettingsPortlet.jar.old`. An existing `.old` file is kept.
  - The patched jar's MD5 is checked before it is copied in.
  - tomcat is restarted once at the end. Mitel says this has no user impact.
- **Wrong version:** if the lib folder doesn't exist, the option doesn't match this version and is skipped.
- **Fixed without a patch:** in 9.8 SP3 FP1 (9.8.3.103), 10.1 (10.1.0.10) and later.
- **Revert:** in the lib folder, rename `ChangeSettingsPortlet.jar` to `ChangeSettingsPortlet.jar.new` and `ChangeSettingsPortlet.jar.old` to `ChangeSettingsPortlet.jar`. Then run `service tomcat restart`.

### Options 7, 9 and 10 - MISA-2026-0006 and MISA-2026-0012 (AWV)
| Option | RPM installed | Command |
|---|---|---|
| 7 (9.8.3.203) | `awc-audio-newupg-9.8.3.202-2` | `rpm -Uvh --noscripts awc-audio-newupg-9.8.3.202-2.i386.rpm` |
| 9 (10.2.1.205) | `awc-audio-newupg-10.3.0.7-1` | `rpm -Uvh --noscripts --oldpackage awc-audio-newupg-10.3.0.7-1.x86_64.rpm` |
| 10 (10.3.0.18) | `awc-audio-newupg-10.3.0.8-1` | `rpm -Uvh --noscripts awc-audio-newupg-10.3.0.8-1.x86_64.rpm` |

- **AWV restart:** after installing, the script **stops and starts the 11 AWV services**, using `/sbin/e-smith/service`, the wrapper the AWV admin page uses.
  - It does this once, even when several AWV options are ticked, and only if an RPM was actually installed.
  - **This drops every active audio, web and video conference.**
  - On Mitel 5000 / Axxess integrations (from `db awcconf get SWITCH_NAME`), it also restarts `sipcfgmgr` and `sipserver`.
  - If any service reports an error, the script exits non-zero. Check the services in Server Manager.
- **Check:** `rpm -q awc-audio-newupg`.
- **Upgrade instead:** MISA-2026-0006 affects 9.8.3.203 and earlier, and 10.0 to 10.2 SP1 FP2, but patches only exist for 9.8.3.203 and 10.2.1.205. Other versions should upgrade to 10.3, preferably 10.3 HF1 (10.3.0.105). Systems on 10.2 or earlier should upgrade to 10.3 before applying the MISA-2026-0012 patch.
- **Revert:** run the matching command from the extracted folder inside the download folder (`/root/micollab-patches-<date-time>`). Then stop and start the AWV services in Server Manager.
  ```
  # Option 7 (from AWV-11157_FixPatch_MAS_9.8SP3FP1_10July26)
  rpm -Uvh --noscripts --oldpackage awc-audio-newupg-9.8.3.201-1.i386.rpm
  # Option 9 (from AWV-11157_FixPatch_MAS_10.2SP1FP2_14July26)
  rpm -Uvh --noscripts --oldpackage awc-audio-newupg-10.2.1.201-1.x86_64.rpm
  # Option 10 (from /root/micollab-patches-<date-time>)
  rpm -Uvh --noscripts --oldpackage awc-audio-newupg-10.3.0.7-1.x86_64.rpm
  ```

### Option 11 - AWV Endpoint Block (MISA-2026-0012 mitigation)
Installs Mitel's `MiCollab-10.3-AWC-Endpoint-Block-1.0` package. It is only for sites that **do not use AWV**, because it **makes AWV stop working**:
- Apache returns 403 for every AWV web path (`/awc/`, `/awcuser/`, `/awv/`, `/call/`, `/wd/` and others) on every Apache port.
- The firewall closes the AWV ports, including 4443 and the SIP/RTP ports, so AWV audio conferencing stops too.
- Apache restarts once, so MiCollab web pages and clients drop for a few seconds.

How the script handles it:
- **Confirmation:** the option is never ticked for you. After you tick it, the script asks you to confirm, and the default answer is **No**.
- **Versions:** it runs on 10.3.x, and on 10.2.x with `--force` as Mitel's notes say. On any other version it is skipped.
- **Force install:** run the script with `--force` to run Mitel's `install.sh --force` on any version, and to install the package again even if it is already installed. You still tick option 11 and confirm it:
  ```
  curl -fsSL https://github.com/uklad/Micollab-Script/raw/main/script.sh | bash -s -- --force
  ```
- **Install:** the script checks the download's SHA256, extracts it to `/root/MiCollab-10.3-AWC-Endpoint-Block-1.0` and runs Mitel's `install.sh`. That checks its own files, backs up the configuration, and ends by running `verify.sh`.
- **Errors:** if `install.sh` reports a problem, the script exits with an error. Mitel's log is `/var/log/awc-endpoint-block-patch.log`.
- **Check:** `cd /root/MiCollab-10.3-AWC-Endpoint-Block-1.0 && ./verify.sh`
- **Undo** (re-enables AWV, restarts Apache again): `cd /root/MiCollab-10.3-AWC-Endpoint-Block-1.0 && ./uninstall.sh`

Mitel's `README.txt` in that folder also covers manual removal and how to re-open AWV temporarily.

### Option 12 - MiCollab Harden (MISA-2026-0015 mitigation)
MISA-2026-0015 says MiCollab vulnerabilities are **being actively exploited**. Mitel has released MiCollab **10.3 HF1 (10.3.0.105)**, which fixes them. Upgrade where you can: the hardening script reduces exposure, but it doesn't fix the vulnerabilities. Mitel's hardening script is `micollab-harden-v3.0` build 3 (package `micollab-harden-v3.0_build3.zip`, KB000129466, "MiCollab-Harden Installation Guide" v3). It replaces micollab-lockdown V1.0, V1.1 and V2.0. It restricts what untrusted networks can reach to the MiCollab Client paths:
- **Keeps working:** MiCollab Client (desktop, web, mobile, HTTPS only) and its real-time connection on TCP 36008, softphone and emergency calls (also through the MBG), NuPoint voicemail dial-in, AWV audio conferencing (unless option 11 is installed), CloudLink chat, native text chat, and **visual voicemail** (from the LAN and through the MBG; with topology `gateway`, from the Internet only when NuPoint's `AllowAccessAllEndUserApps` is set).
- **Only on 10.3 HF1 and later, from outside:** MiVB Business Console presence and user messaging through the MBG, MiCollab Client "Forgot password", and log upload from the mobile client. On older builds these work from the LAN only. They start working from outside after an upgrade, without reinstalling the script.
- **Blocked from the Internet:** Server Manager and every admin page, AWV web pages, the NuPoint web portal and SOAP / NP View interfaces, management APIs, contact pictures (clients show initials), XMPP federation, and every other web path. At level `all` the same applies to the LAN, except for the trusted hosts.
- **Blocked for everyone:** native chat file attachments (existing ones are moved to `/opt/intertel/data/im-quarantine/`), some requests that need no login, everything except GET on TCP 36008, and TCP 9090, 8890 and 5106 for every host except the server itself (trusted hosts included).
- On-premises Exchange (EWS) calendar push is accepted only from trusted hosts, at both levels. `status` also runs integrity checks (cron, SSH keys, sudoers, programs in temporary folders, `rpm -V`).

**Supported versions:** MiCollab **10.3 and later** (including 10.3.0.18 and 10.3 HF1), exactly **10.2.1.205**, and exactly **9.8.3.203**. On 10.2.1.205 and 9.8.3.203, which have reached end of support, Mitel offers it only as a temporary measure: plan the upgrade. On any other version the option is skipped. Not for MiVB SVI.

**Before you tick it:** check the server for signs of compromise. On 10.3.0.18 and earlier, if the customer doesn't use AWV at all, install option 11 first; the AWV Endpoint Block goes before the hardening script. On 10.3 HF1, AWV is disabled by default. Install the AWV patch for the version as well (option 10 on 10.3.0.18, 9 on 10.2.1.205, 7 on 9.8.3.203).

The script follows Mitel's installation guide in order:
1. **Checks (guide sections 2 and 4).**
   - The version must be supported (see above). On builds older than 10.3 HF1 the script says which features stay LAN only and that Mitel advises the upgrade.
   - If the AWV patch for this version isn't installed, the script says so and shows it in the first question. It doesn't stop.
   - If option 11 is installed, the script runs its `verify.sh`, which must end with `PASS`.
   - If micollab-lockdown V1.0, V1.1 or V2.0 is installed, it doesn't need removing: micollab-harden installs on top, takes over its settings and removes its files. The questions offer the stored settings.
   - It saves backup copies of `httpd.conf`, `masq` and the configuration db, plus the current Connection Point (`cpctl access`) setting, in `/root/harden-prep-<date-time>/`. Take a VM snapshot as well.
   - It downloads the package (pinned SHA256), checks `micollab-harden-v3.0` against the SHA256 in Mitel's guide, and extracts it to `/root/micollab-harden-v3.0`.
2. **Settings (guide section 5).** Four questions. Each offers the stored value:
   - **Topology:** `gateway` (MiCollab has its own WAN interface) or `mbg` (Internet traffic comes through an external MBG). The default comes from `SystemMode`, but that's only a hint: choose `mbg` whenever an external MBG forwards Internet traffic.
   - **MBG address(es)**, for `mbg` only: the LAN-side address of **every** external MBG. The question lists the MBG cluster nodes from `/etc/tug/tug.ini` and the top sources of MiCollab Client traffic in the Apache log; behind an MBG, the top source should be the MBG. Internet traffic through an MBG that's left out is not blocked.
   - **Level:** `wan` (recommended: protects against the Internet, LAN unchanged) or `all` (LAN restricted too). `all` asks for the **trusted hosts**: admin workstations, call servers, peer MiCollab nodes, integration and Exchange servers, or `local`. `wan` asks for on-premises **Exchange servers** instead (optional; without them calendar presence stops updating; not needed for Office 365).
   - **Extra LAN networks** (optional): VPN pools that aren't MSL local networks.
   
   There is no chat question any more: micollab-harden always blocks attachments only. A server where micollab-lockdown used `--chat total` gets native text chat back, which restarts the UC server.
   The three lists (`--mbg`, `--trusted`, `--allow`) are always passed, so an answer you empty also clears the stored list.
3. **Preview (guide section 6, step 5).** The script runs `micollab-harden-v3.0 preview` with your settings and shows the output. Nothing has changed yet. Check that `MiCollab (MAS)` says `(supported)`; check the topology, level, MBG proxy, firewall, visual voicemail, MiVB Console SOAP and Forgot pw/feedback lines; and check that no warning says an MBG or LAN address is missing. Then confirm; the default answer is **No**.
4. **Install (guide section 6, step 6).** It runs `micollab-harden-v3.0 install`. On a server without micollab-lockdown V2.0, **the first install restarts the UC server** (all MiCollab Client sessions reconnect) and can pause for up to 5 minutes; on top of V2.0 only the TCP 36008 filter proxy restarts. Don't press Ctrl+C. It ends with its own self-test; on an error it restores the previous configuration, and the option is reported as `Failed`.

Logs: the preview and install output are saved in `/root/micollab-harden-v3.0/` (`preview-<date-time>.txt`, `install-<date-time>.log`).

**After installing** (guide section 7), you have to:
- Wait a few minutes, then run `./micollab-harden-v3.0 test` (every line must say `ok`; `NO ANSWER` means a service is still starting, so run it again later; on 9.8.3.203 the TCP 36008 checks show HTTP 000, which is expected there) and `./micollab-harden-v3.0 status`. `status` can take several minutes. The first run records programs in temporary folders and `rpm -V` differences as known; review that list, then run `status` again.
- Behind an MBG: on each external MBG, the Remote proxy entry for this server should have **MiCollab Client**, **Deployment Unit** and **MiCollab Unified Messaging** (needed for visual voicemail) ticked, and nothing else: no remote administrative access and no AWV listen port. Then run, from each MBG's command line, the check that `test` prints at the end.
- Test from a PC **on the Internet**: `/server-manager/` must return **403** (through an MBG, 403 or 404) and `/ucs/micollab/` must open the login page. Only TCP 36008 may be open. From any LAN PC, TCP 9090, 8890 and 5106 must be closed.
- Do the functional checks: MiCollab Client sign-in (also SSO) from the LAN and the Internet, presence and chat, softphone and emergency calls, QR code / email deployment, NuPoint dial-in, visual voicemail. Server Manager's "MiCollab Client Deployment test from public internet" now fails with 403; that's expected (KB000129584).
- After every MiCollab upgrade, run `test` and `status` again.

**Check, change, remove** (from `/root/micollab-harden-v3.0`):
```
./micollab-harden-v3.0 test        # local self-test
./micollab-harden-v3.0 status      # settings, files, firewall records, filter proxy, integrity checks
./micollab-harden-v3.0 preview --topology mbg --level wan --mbg "10.1.1.10"   # then install with the same options to change settings
./micollab-harden-v3.0 uninstall   # removes it (and any micollab-lockdown installation); restarts the UC server
```
- Ticking option 12 again when micollab-harden 3.0 build 3 is installed skips it. To change the settings, run `install` by hand with the new options; list options (`--mbg`, `--allow`, `--trusted`) replace the stored values, so always give the complete list.
- To remove both micollab-harden and the AWV Endpoint Block, uninstall micollab-harden first. Then check that `cpctl access` is back to the value saved in `/root/harden-prep-*/cpctl-access.txt` (Mitel's guide section 9).

### Option 13 - Disable AWV services (MISA-2026-0012 mitigation)
MISA-2026-0012 lets sites that can't patch yet stop AWV with Server Manager's **Stop AWV services**, but that doesn't survive a reboot. Option 13 does the same, and keeps AWV off after a reboot. Only for sites that **do not use AWV**: every active audio, web and video conference is dropped, and AWV stays down until you turn it back on.

How it works: MSL starts a service at boot (an `S*` link in `/etc/rc.d/rc7.d` to `e-smith-service`) only if its `status` in the configuration db is `enabled`. Most AWV services run under daemontools with a `down` file, so nothing else starts them.

How the script handles it:
- **Confirmation:** the option is never ticked for you. The confirmation shows which AWV services have boot links and whether `awcwss` is running. The default answer is **No**.
- **Undo first:** it writes `/root/awv-enable.sh`, which sets each service back to `enabled`, starts it (in the AWV installer's order) and refreshes the firewall.
- **Disable:** for each service, in the order of the AWV admin page's Stop All:
  ```
  for s in tnsdvr-monitor ths mcud ivrd cdr_buffer eocpctl tnsd tnsdvr cpctl muxerd awcwss; do /sbin/e-smith/config setprop $s status disabled; /sbin/e-smith/service $s stop; done; /sbin/e-smith/signal-event remoteaccess-update
  ```
  On Mitel 5000 / Axxess integrations (`db awcconf get SWITCH_NAME`), `sipcfgmgr` and `sipserver` are included. `remoteaccess-update` rebuilds the firewall, which closes `cpctl`'s TCP 4443.
- **Check:** it prints each service's db status and `service <name> status`, warns if `awcwss` is still running or a TCP 4443 firewall rule is left, then runs the installed check.
- **AWV patches:** options 7, 9 and 10 still install, but their AWV restart is skipped while AWV is disabled. The patch takes effect when AWV is turned back on.

**It doesn't block the AWV web paths** (`/awcuser/cgi-bin/`, `/awcuser/pictures/`) that Apache serves, which is where MISA-2026-0012 was exploited. Use it as well as option 10 (the patch) or option 11 (the Endpoint Block), not instead of them. After installing, test from the Internet that `https://<server>/awcuser/cgi-bin/` is blocked.

**Check by hand,** now and after the next reboot. Every service should show `disabled` and `down`, and the last two commands should print nothing:
```
for s in tnsdvr-monitor ths mcud ivrd cdr_buffer eocpctl tnsd tnsdvr cpctl muxerd awcwss; do echo "$s: $(/sbin/e-smith/config getprop $s status)"; /sbin/e-smith/service $s status 2>&1 | tail -n1; done; ps -ef | grep -i [a]wcwss; iptables -S | grep 4443
```
`eocpctl` shows `eocp (no pid file) is not running` and `awcwss` shows a usage line: their init scripts have no daemontools status. `systemctl is-enabled awcwss eocpctl` says `disabled` whatever the setting, because it checks runlevel 5, not MSL's runlevel 7; ignore it.

**Undo:** `/root/awv-enable.sh`, then delete it. Other things can also turn AWV back on: the AWV admin page's **Start All**, an AWV patch or a MiCollab upgrade. Run the check again after any of them.

## Repository layout
```
Micollab-Script/
|-- script.sh            the installer (run with curl | bash)
|-- micollab-mitigations-offline.sh
|                        options 10-13 with their packages inside, for servers
|                        without GitHub access (generated, do not edit)
|-- tools/build-offline.sh
|                        builds micollab-mitigations-offline.sh from script.sh;
|                        --full builds micollab-patch-installer-offline-full.sh
|                        (all options, about 95 MB, not committed: .gitignore)
|-- README.md            this file
|-- CHANGELOG.md         what changed in each version
|-- .gitattributes       keeps script.sh with Unix (LF) line endings
`-- patches/             Mitel's patch files, one folder per advisory / CVE
    |-- CVE-2024-35287/  NPM-4630_Fix_Patch_20.8.tar.gz                    (options 4, 6)
    |-- CVE-2024-41713/  security_CVE-2024-41713_MiCollab.tar.gz           (option 1)
    |-- CVE-2024-41714/  9.7_SP1_patch.zip, 9.8_GA_patch.zip,
    |                    9.8_SP1_patch.zip                                 (options 2, 4, 6)
    |-- CVE-2024-47223/  patch.zip                                         (option 5)
    |-- CVE-2025-52914/  Patch_Micollab-9.8_SP3.tar.gz,
    |                    Patch_Micollab-10.0_SP1_FP1.tar.gz                (options 3, 8)
    |-- MISA-2026-0006/  AWV-11157_FixPatch_MAS_9.8SP3FP1_10July26.zip,
    |                    AWV-11157_FixPatch_MAS_10.2SP1FP2_14July26.zip    (options 7, 9)
    |-- MISA-2026-0012/  AWV-11322_FixPatch_MAS_10.3_HF1.zip,              (option 10)
    |                    MiCollab-10.3-AWC-Endpoint-Block-1.0.tar.gz       (option 11)
    `-- MISA-2026-0015/  micollab-harden-v3.0_build3.zip                   (option 12)
```
The script downloads files from `https://github.com/uklad/Micollab-Script/raw/refs/heads/main/patches/...`. Copies of the script from before v3.0.0 used the old locations, so use the current script.

## Maintaining the script
`script.sh` is split into numbered sections:

| Section | Contents |
|---|---|
| 1. Settings | Version, download URL, every path on the server |
| 2. Options | The menu text, what's recommended per version, the affected-version limits |
| 3-4 | Output and download helpers |
| 5. Installed checks | One `check_*` per patch |
| 6. Installers | One `install_*` per patch |
| 7. Service restarts | |
| 8. Menu | Theme, line drawing, sizing |
| 9. Status report | |
| 10. `main()` | Runs everything |

`main()` is called on the last line, so a partly downloaded script never runs.

To add a patch:
1. Put the file under `patches/<advisory>/`, and add its SHA256 to `PATCH_SHA256` in `script.sh` (the comment above it has the command). A file without a pinned checksum is never downloaded.
2. Add the option number to `ALL_OPTIONS`, and add it to `OPT_VERSIONS`, `OPT_FIXES` and, if needed, `OPT_WARN` and `recommended_for()`.
3. Write a `check_*` function and add it to `run_check()`.
4. Write an `install_*` function and add it to `install_option()`. For an RPM patch, add entries to the `RPM_*` arrays and the option number to the RPM case in `run_check()` and `install_option()`.
5. Bump `SCRIPT_VERSION`, and update this README and `CHANGELOG.md`.

After changing `script.sh`, or the option 10, 11 or 12 package, rebuild the offline file with `bash tools/build-offline.sh` (Git Bash on Windows works) and commit it with the change. It checks each package against `PATCH_SHA256` before embedding it. The complete version (`--full`) takes every package pinned in `PATCH_SHA256`, so a new patch is included automatically; build it when you need it.

Keep `script.sh` with LF line endings (`.gitattributes` enforces this). A CRLF copy fails under bash on the server.
