# Micollab Patch Installer
A bash script (v2.4.0) that checks which Mitel security patches a MiCollab server needs, applies the ones you choose, and verifies them. It covers CVE-2024-35287 (MISA-2024-0023), CVE-2024-41713 (MISA-2024-0029), CVE-2024-41714 (MISA-2024-0021), CVE-2024-47223 (MISA-2024-0028), CVE-2025-52914 (MISA-2025-0008), MISA-2026-0006 and MISA-2026-0012 (CVE-2026-133275, CVE-2026-133303, CVE-2026-133311, CVE-2026-133323, CVE-2026-133324) on MiCollab 6.0 - 10.3.

## What it does
1. **Detects the MiCollab version** (`config getprop sysconfig MasVersion`) and ticks the patches Mitel recommends for it.
2. **Checks what is already installed** by looking at what each patch actually changes on the server: files (by MD5), the NPM Revision record that `sinfo` shows, the live `httpd.conf` rules, and RPM package versions. See [Installed checks](#installed-checks).
3. **Shows a colour-coded menu**, in version order, titled with the script and MiCollab versions:
   - green: installed (with the date), or a newer version is installed
   - red: recommended for this version, or only partly installed
   - yellow: not required for this version
4. **Installs the patches you tick**, following Mitel's instructions for each. It downloads them from this repo with `curl`, checks the download where Mitel supplies a checksum, and keeps the original files as backups. Patches that are already installed are skipped, and RPMs are never downgraded.
5. **Restarts what each patch needs:** the AWV services after the AWV patches, and tomcat after the ChangeSettingsPortlet patch, once each at the end.
6. **Verifies every install** with the same check, and exits with an error listing anything that didn't apply.
7. **Prints a status report** at the end, as a plain-text table. See [Status report](#status-report).

## What it doesn't do
- **It doesn't revert patches.** Reverting is manual; the steps for each patch are in [More notes](#more-notes).
- **It doesn't reboot the server.** CVE-2024-47223 (MISA-2024-0028, option 5) needs a reboot, and the script reminds you at the end.
- **It doesn't upgrade MiCollab.** Where Mitel only offers an upgrade for your version (e.g. MISA-2026-0006 on 10.0 - 10.2 other than 10.2.1.205), you need to upgrade instead.
- **It doesn't apply the MBG or Server Manager mitigations** in Mitel's advisories, such as disabling the AWV proxy rule. The one exception is the AWV Endpoint Block (option 11), which you have to tick and confirm yourself.
- **It doesn't answer Mitel's own prompts for you.** Options 1, 4 and 6 run a Mitel `patcher.sh` that asks whether to run maintenance from Hard Disk: answer **N**.
- **It doesn't make a backup.** Take an MSL backup before running it, as Mitel advises.

## MISA-2026-0005 upgrade warning
All MiCollab systems prior to **9.8.3.203** (9.x and earlier) or **10.2.1.205** (10.x) must be **upgraded** to address MISA-2026-0005; no patch in this script fixes it. On those versions the script:
- flashes a red warning when it starts,
- repeats the warning in the menu text,
- adds an `MISA-2026-0005: UPGRADE REQUIRED` line to the status report,
- flashes the warning again after the report.

The flashing redraws the text, so it works even where the terminal's own blinking is turned off (as in PuTTY by default).

## Installation
Script will check the current MiCollab version and preselect the recommended patch(es).
```
curl -fsSL https://github.com/uklad/Micollab-Script/raw/main/script.sh | bash
```
The MiCollab version is checked automatically via `config getprop sysconfig MasVersion`, and the appropriate patch(es) are pre-selected in the checklist. You can still tick/untick options manually before confirming.

GitHub caches the raw file for up to 5 minutes, so straight after a change you may get the previous version. To make sure you get the latest, add a timestamp to the URL. This skips the cache:
```
curl -fsSL "https://raw.githubusercontent.com/uklad/Micollab-Script/main/script.sh?$(date +%s)" | bash
```
The first line the script prints (and the menu title) shows which version you got, e.g. `MiCollab Patch Installer v2.3.0`.

## Preselection by version

| MiCollab Version | Preselected Option(s) |
|---|---|
| 9.7.0.27 | 1 |
| 9.7.1.13 | 1, 2 |
| 9.7.1.110 | 1 |
| 9.8.0.33 | 1, 3, 4, 5 |
| 9.8.1.5 | 1, 3, 5, 6 |
| 9.8.1.108 | 1, 3, 5 |
| 9.8.1.201 | 1, 3, 5 |
| 9.8.2.12 | 1, 3 |
| Any other 9.8.x.x below 9.8.3.103 (e.g. 9.8.3.1) | 3 |
| 9.8.3.203 | 7 |
| 10.0.x.x | 8 |
| 10.2.1.205 | 9 |
| 10.3.0.18 | 10 |
| Any other version | none |

Option 11 (AWV Endpoint Block) is never preselected, on any version.

For MiCollab 6.0 - 9.6 and MiVB-X, manually select **option 1** for the CVE-2024-41713 (MISA-2024-0029) patch (it is only auto-preselected on the versions listed above).

## Menu options

Options are listed in version order, by the first version each one applies to.

| # | Description |
|---|---|
| 1 | 6.0 to 9.8 SP2 + MiVB-X (6.0.206.0 - 9.8.2.12) - CVE-2024-41713 (MISA-2024-0029) |
| 2 | 9.7 SP1 (9.7.1.13) - CVE-2024-41714 (MISA-2024-0021) |
| 3 | 9.8 (9.8.x.x below 9.8.3.103) - CVE-2025-52914 (MISA-2025-0008) |
| 4 | 9.8 GA (9.8.0.33) - CVE-2024-41714 (MISA-2024-0021) & CVE-2024-35287 (MISA-2024-0023) |
| 5 | 9.8 GA to 9.8 SP1FP2 (9.8.0.33 - 9.8.1.201) - CVE-2024-47223 (MISA-2024-0028) — **reboot required** |
| 6 | 9.8 SP1 (9.8.1.5) - CVE-2024-41714 (MISA-2024-0021) & CVE-2024-35287 (MISA-2024-0023) |
| 7 | 9.8 SP3FP1 (9.8.3.203) - MISA-2026-0006 |
| 8 | 10.0 (10.0.x.x) - CVE-2025-52914 (MISA-2025-0008) |
| 9 | 10.2 SP1FP2 (10.2.1.205) - MISA-2026-0006 |
| 10 | 10.3 (10.3.0.18) - MISA-2026-0012 (CVE-2026-133275, CVE-2026-133303, CVE-2026-133311, CVE-2026-133323, CVE-2026-133324) |
| 11 | 10.2 / 10.3 AWV Endpoint Block - MISA-2026-0012 mitigation — **disables AWV; only for sites that don't use AWV** |

## Notes
- Requires `curl` (used to download the script and the patch files).
- Requires `dialog` to be installed on the server; the script will exit with an error if it's not found.

## Installed checks

Before the menu opens, every option is checked against what its patch actually changes on the server. The same check runs again just before an option is installed (so a patch applied by an earlier choice isn't applied twice), and once more afterwards to **verify** it. If verification fails, the script lists the missing parts and exits with an error.

| Option(s) | Patch | Counts as installed when |
|---|---|---|
| 1 | CVE-2024-41713 (MISA-2024-0029) | **All three** are present: the latest `/usr/vm/config/Revision` entry (what `sinfo` shows) is `CVE-2024-41713 : Path Traversal Combined Fix Patch` and not `REVERSED`; the `26npm-ivr-rewrite` template holds both `[R=404]` rules for `/npm-admin` and `/npm-pwg`; and the live `/etc/httpd/conf/httpd.conf` passes Mitel's verification (`grep "npm.*404" /etc/httpd/conf/httpd.conf` shows both an npm-admin and an npm-pwg rule) |
| 2, 4, 6 | CVE-2024-41714 (MISA-2024-0021) | The installed `views.py` and `feedback.py` match the patched files by MD5. `feedback.py` differs per version, so it decides which of the three options is installed |
| 4, 6 | + CVE-2024-35287 (MISA-2024-0023, NPM-4630) | The latest Revision entry is `NPM-4630 - Server Console escape to bash as root.` and `/usr/vm/bin/startnpm` matches the patched file by MD5 |
| 5, 7, 9, 10 | RPMs | The exact package version is installed, **or a newer version** of the same package is (shown as `[NEWER x INSTALLED]`; the option is skipped so the package is never downgraded) |
| 3, 8 | CVE-2025-52914 (MISA-2025-0008) | The live `ChangeSettingsPortlet.jar` matches the patched jar by MD5 |
| 11 | AWV Endpoint Block | All three templates that Mitel's `install.sh` puts under `/etc/e-smith/templates-custom` (`26AWVBlockEndpoints`, `99awcBlockEndpoints`, `90local_chk10BlockAWVPorts`) match the package by SHA256, and `/etc/awv-web-endpoints-enabled` (Mitel's "temporarily re-open" flag) does not exist. If the flag exists, the option shows as incomplete but is still not ticked |

Menu colours:
- **Green:** installed, with the date (e.g. `[INSTALLED 2026-11-17]`), or superseded by a newer version. Not ticked, and skipped if you tick it.
- **Red:** recommended for this version, or **incomplete**. An option where only some parts are found is labelled `[INCOMPLETE - missing: …]` and ticked, so running the script completes it. Options 4 and 6 then install only the missing part. This only applies on versions the issue affects: CVE-2024-41713 (MISA-2024-0029, option 1) up to 9.8 SP1 FP2 (9.8.1.201), and CVE-2024-41714 (MISA-2024-0021, options 2, 4, 6) up to 9.8.1.5. Later releases include the fix and may share some patched files (for example, 9.8.2.12's `feedback.py` matches a CVE-2024-41714 (MISA-2024-0021) patch file while its `views.py` is newer), so a partial match there is shown as not required.
- **Yellow:** not required for this version.

Mitel notes the CVE-2024-41713 (MISA-2024-0029) patch also corrects CVE-2025-52913 (MISA-2025-0007).

## Status report

When the script finishes, it prints a plain-text status report. It also prints one if the script stops early with an error, and if you tick nothing (or press Cancel). That way you can run the script just to report on a server: nothing is installed and it exits normally. Each option is checked again for the report, so it shows the server's state at the end of the run.

```
PATCH STATUS REPORT
Hostname:          mcollab01
MiCollab version:  9.8.1.5
Report date:       2026-11-24 11:56
Installer version: 2.4.0
MISA-2026-0005:    UPGRADE REQUIRED (all systems prior to 9.8.3.203 or 10.2.1.205)

Option | Patch                                                                                                     | Status        | Installed on     | This run     | Notes
-------+-----------------------------------------------------------------------------------------------------------+---------------+------------------+--------------+------------------------
1      | 6.0 to 9.8 SP2 + MiVB-X (6.0.206.0 - 9.8.2.12) CVE-2024-41713 (MISA-2024-0029)                            | Installed     | 2024-12-13 09:15 | Not selected | -
2      | 9.7 SP1 (9.7.1.13) CVE-2024-41714 (MISA-2024-0021)                                                        | Not required  | -                | Not selected | -
3      | 9.8 (9.8.x.x below 9.8.3.103) CVE-2025-52914 (MISA-2025-0008)                                             | Not installed | -                | Not selected | Recommended for 9.8.1.5
4      | 9.8 GA (9.8.0.33) CVE-2024-41714 (MISA-2024-0021) & CVE-2024-35287 (MISA-2024-0023)                       | Not required  | -                | Not selected | -
5      | 9.8 GA to 9.8 SP1FP2 (9.8.0.33 - 9.8.1.201) CVE-2024-47223 (MISA-2024-0028) - ** Reboot Required **       | Installed     | 2024-11-17 10:40 | Not selected | -
6      | 9.8 SP1 (9.8.1.5) CVE-2024-41714 (MISA-2024-0021) & CVE-2024-35287 (MISA-2024-0023)                       | Not installed | -                | Not selected | Recommended for 9.8.1.5
7      | 9.8 SP3FP1 (9.8.3.203) MISA-2026-0006                                                                     | Not required  | -                | Not selected | -
8      | 10.0 (10.0.x.x) CVE-2025-52914 (MISA-2025-0008)                                                           | Not required  | -                | Not selected | -
9      | 10.2 SP1FP2 (10.2.1.205) MISA-2026-0006                                                                   | Not required  | -                | Not selected | -
10     | 10.3 (10.3.0.18) MISA-2026-0012 (CVE-2026-133275, 133303, 133311, 133323, 133324)                         | Not required  | -                | Not selected | -
11     | 10.2 / 10.3 AWV Endpoint Block (MISA-2026-0012 mitigation) - ** DISABLES AWV - only if AWV is not used ** | Not required  | -                | Not selected | -
```

- **Rows:** one for every option (1 - 10), including the ones this version doesn't need, which show as `Not required`.
- **Status:** `Installed`, `Newer version installed`, `Incomplete`, `Not installed` (recommended but not installed) or `Not required`.
- **Installed on:** the install date, as `YYYY-MM-DD HH:MM`, where the script can tell it (`-` otherwise).
- **This run:** what happened in this run. The values are `Installed`, `Skipped (already installed)`, `Skipped (newer installed)`, `Skipped (wrong version)`, `Failed` and `Not selected`.
- **Notes:** the missing parts for `Incomplete` and the newer package version. They also say `Reboot required` after option 5 is installed, and flag a failed AWV restart.

Columns are separated by ` | `. To split the table into spreadsheet columns, paste it and use **Text to Columns** (Excel) or **Split text to columns** (Google Sheets) with `|` as the separator.

## More notes
- The CVE-2024-41714 (MISA-2024-0021) options keep the original files as `views_old.py` and `feedback_old.py`. An existing backup is never overwritten, so the original survives a re-run.
- The script may pause for a few seconds at points during installation. Options 1, 4 and 6 run a Mitel `patcher.sh` that asks whether to run maintenance from Hard Disk: answer **N**.
- **Option 5 (CVE-2024-47223 / MISA-2024-0028)** installs `awc-web-9.8.1.103-1.i386.rpm` with `rpm -Uvh --noscripts`, as in Mitel's instructions. The same RPM is used for every 9.8 system from GA to SP1FP2. It **requires a reboot** to take effect; the script reminds you at the end but does not reboot, since Mitel says to reboot when convenient. `patch.zip` also contains the revert RPMs, which are extracted to `/tmp` but not installed. The issue is fixed without a patch in 9.8.2.12 and later.
- **To revert option 5**, from `/tmp` run the command for your version, then reboot (reverting is manual and not done by the script):
  ```
  # 9.8 SP1FP2
  rpm -Uvh --noscripts --oldpackage awc-web-9.8.1.102-1.i386.rpm
  # 9.8 SP1 and 9.8 GA
  rpm -Uvh --noscripts --oldpackage awc-web-9.8.0.8-1.i386.rpm
  ```
- Options 7 and 9 (MISA-2026-0006) each download a zip containing two RPMs: the patch, and the original version for reverting. The script installs only the patch, as in Mitel's instructions:
  - Option 7 (9.8.3.203): `rpm -Uvh --noscripts awc-audio-newupg-9.8.3.202-2.i386.rpm`
  - Option 9 (10.2.1.205): `rpm -Uvh --noscripts --oldpackage awc-audio-newupg-10.3.0.7-1.x86_64.rpm`

  To verify, run `rpm -q awc-audio-newupg`. `9.8.3.202-2` or `10.3.0.7-1` means the patch is installed; `9.8.3.201-1` or `10.2.1.201-1` means it is not. MISA-2026-0006 affects 10.0 (10.0.0.26) to 10.2 SP1 FP2 and 9.8.3.203 and earlier, but patches only exist for 10.2.1.205 and 9.8.3.203: other versions should upgrade to 10.3 (10.3.0.18).
- **To revert option 7 or 9**, from the extracted folder in `/tmp` (`AWV-11157_FixPatch_MAS_9.8SP3FP1_10July26` or `AWV-11157_FixPatch_MAS_10.2SP1FP2_14July26`) run the matching command, then stop/start the AWV services in Server Manager (reverting is manual and not done by the script):
  ```
  rpm -Uvh --noscripts --oldpackage awc-audio-newupg-9.8.3.201-1.i386.rpm
  rpm -Uvh --noscripts --oldpackage awc-audio-newupg-10.2.1.201-1.x86_64.rpm
  ```
- Option 10 (MISA-2026-0012) downloads `AWV-11322_FixPatch_MAS_10.3_HF1.zip` and installs `awc-audio-newupg-10.3.0.8-1.x86_64.rpm`. The GA `awc-audio-newupg-10.3.0.7-1.x86_64.rpm` is also extracted to `/tmp` for rollback.
- **Options 7, 9 and 10 restart AWV automatically.** Once all selected patches are installed, the script stops and then starts the 11 AWV services using `/sbin/e-smith/service`, the same wrapper the AWV admin page uses. It does this once, even if several AWV options are selected, and only if an RPM was actually installed. **This drops every active audio, web and video conference**, so run it in a maintenance window. On Mitel 5000 / Axxess integrations (detected from `db awcconf get SWITCH_NAME`), `sipcfgmgr` and `sipserver` are restarted too. If any service reports an error, the script says so and exits non-zero; check the services in Server Manager.
- **To revert option 10** to the 10.3 GA version, run the following from `/tmp`, then stop/start the AWV services in Server Manager (reverting is manual and not done by the script):
  ```
  rpm -Uvh --noscripts --oldpackage awc-audio-newupg-10.3.0.7-1.x86_64.rpm
  ```
- Systems on MiCollab 10.2 or earlier should upgrade to 10.3 (10.3.0.18) before applying the MISA-2026-0012 patch.
- **Option 11 (AWV Endpoint Block, MISA-2026-0012 mitigation)** installs Mitel's `MiCollab-10.3-AWC-Endpoint-Block-1.0` package. It is for sites that **do not use AWV**, and it **makes AWV stop working**:
  - Apache returns 403 for every AWV web path (`/awc/`, `/awcuser/`, `/awv/`, `/call/`, `/wd/` and others) on every Apache port.
  - The firewall closes the AWV ports, including 4443 and the SIP/RTP ports, so AWV audio conferencing stops too.
  - Apache is restarted once, so MiCollab web pages and clients drop for a few seconds.

  The option is never ticked automatically, and after you tick it the script asks you to confirm (the default answer is No). It runs only on 10.3.x, and on 10.2.x with `--force` as Mitel's notes say; on other versions it is skipped. The script checks the download's SHA256, extracts it to `/root/MiCollab-10.3-AWC-Endpoint-Block-1.0` and runs Mitel's `install.sh`, which checks its own files, backs up the configuration, and ends by running `verify.sh`. If `install.sh` reports a problem, the script exits with an error. Mitel's log is `/var/log/awc-endpoint-block-patch.log`.
- **To check option 11** at any time: `cd /root/MiCollab-10.3-AWC-Endpoint-Block-1.0 && ./verify.sh`. **To undo it** and re-enable AWV: `cd /root/MiCollab-10.3-AWC-Endpoint-Block-1.0 && ./uninstall.sh` (this restarts Apache again). Mitel's `README.txt` in that folder also covers manual removal and temporarily re-opening AWV.
- **Options 3 and 8 (CVE-2025-52914 / MISA-2025-0008)** replace `ChangeSettingsPortlet.jar` in `/var/lib/tomcat7/webapps/ChangeSettingsPortlet/WEB-INF/lib` (9.8, option 3) or `/var/lib/tomcat9/...` (10.0, option 8). The original is renamed to `ChangeSettingsPortlet.jar.old` (an existing `.old` is kept), the patched jar's MD5 is verified before it is copied in, and tomcat is restarted once at the end (Mitel: no user impact). The patch counts as applied when the installed jar's MD5 matches the patched jar; the date shown is the jar's modification time. If the lib folder for the option doesn't exist (wrong option for this version), it is skipped with an error. The issue is fixed without a patch in 9.8 SP3 FP1 (9.8.3.103) and 10.1 (10.1.0.10) and later.
- **To revert option 3 or 8**, in the lib folder above rename `ChangeSettingsPortlet.jar` to `ChangeSettingsPortlet.jar.new`, rename `ChangeSettingsPortlet.jar.old` to `ChangeSettingsPortlet.jar`, then run `service tomcat restart` (reverting is manual and not done by the script).
