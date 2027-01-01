# MiCollab Patch Installer

> [!WARNING]
> **Disclaimer - read before use**
>
> - **Not a Mitel product.** This is an independent, unofficial tool. Mitel did not write, review or endorse it and does not support it. Always follow Mitel's own advisories and KB articles, and go to Mitel or your Mitel partner for support.
> - **Use at your own risk.** The script changes live servers: it installs patches, changes Apache and firewall settings, and stops or restarts services. It can cause outages or data loss. Take a backup and a VM snapshot first, use a maintenance window, and only run it on servers you are allowed to change.
> - **No warranty, no liability.** Everything here (the scripts and the patch files) is provided "as is", without any warranty. To the extent the law allows, neither the authors nor Mitel are liable for any damage or loss caused by using it, and by using it you agree not to hold them responsible.
> - **No guarantee of security.** A clean result from this script or from `micollab-ioc-check.sh` does not prove a server is patched or has not been compromised.
>
> If you don't accept this, don't use the script.

A bash script (v3.6.3) for Mitel MiCollab servers (6.0 to 10.3). It checks which Mitel security patches the server needs, installs the ones you tick, verifies them, and prints a status report.

## Contents
- [Quick start](#quick-start)
- [Before you run it](#before-you-run-it)
- [Options](#options)
- [The menu and the report](#the-menu-and-the-report)
- [Notes per option](#notes-per-option)
- [Advisories not covered](#advisories-not-covered)
- [For maintainers](#for-maintainers)

## Quick start
As root on the MiCollab server, after taking an MSL backup:
```
curl -fsSL "https://raw.githubusercontent.com/uklad/Micollab-Script/main/script.sh?$(date +%s)" | bash
```
(The `?$(date +%s)` part skips GitHub's 5-minute cache, so you always get the latest version.)

To only see what's installed, press **Cancel** in the menu. Nothing is changed and you still get the report.

**No internet access on the server?** Use an offline version. Copy it to `/root` in **binary** mode (e.g. WinSCP) and run it with `bash`:
- [`micollab-mitigations-offline.sh`](https://github.com/uklad/Micollab-Script/raw/main/micollab-mitigations-offline.sh) (about 15 MB): options 10 to 13 only.
- `micollab-patch-installer-offline-full.sh` (about 95 MB): all options. It's too big for GitHub, so build it from a clone with `bash tools/build-offline.sh --full` (Git Bash on Windows works).

Both have Mitel's packages inside, checked by SHA256 as they are unpacked. A damaged copy stops with an error before anything is installed.

## Before you run it
- Run it as **root**. It needs `dialog`, and `curl` with HTTPS access to `github.com` (not for the offline versions).
- **Check for signs of compromise first** (MISA-2026-0015 asks for this). The script doesn't do it.
- Plan a **maintenance window** for options 7 and 9 to 13: they restart or stop AWV, or restart Apache, the firewall or the UC server.
- Options 1, 4 and 6 run Mitel's `patcher.sh`. When it asks to run maintenance from Hard Disk, answer **N**.
- The script **does not**: take a backup, reboot (option 5 needs one), revert patches, upgrade MiCollab, or apply the MBG / network mitigations from Mitel's advisories.

## Options
| # | MiCollab version | Fixes | Ticked for you on | Impact |
|---|---|---|---|---|
| 1 | 6.0.206.0 - 9.8.2.12, MiVB-X | CVE-2024-41713 (MISA-2024-0029) | 9.7.0.27, 9.7.1.13, 9.7.1.110, 9.8.0.33 - 9.8.2.12 | Runs Mitel's `patcher.sh`. On 6.0 - 9.6 and MiVB-X, tick it yourself |
| 2 | 9.7.1.13 | CVE-2024-41714 (MISA-2024-0021) | 9.7.1.13 | |
| 3 | 9.8.x below 9.8.3.103 | CVE-2025-52914 (MISA-2025-0008) | those versions | Restarts tomcat (no user impact) |
| 4 | 9.8.0.33 | CVE-2024-41714 + CVE-2024-35287 (MISA-2024-0021 / 0023) | 9.8.0.33 | Runs Mitel's `patcher.sh` |
| 5 | 9.8.0.33 - 9.8.1.201 | CVE-2024-47223 (MISA-2024-0028) | those versions | **Reboot required** |
| 6 | 9.8.1.5 | CVE-2024-41714 + CVE-2024-35287 (MISA-2024-0021 / 0023) | 9.8.1.5 | Runs Mitel's `patcher.sh` |
| 7 | 9.8.3.203 | MISA-2026-0006 | 9.8.3.203 | **Restarts AWV** |
| 8 | 10.0.x.x | CVE-2025-52914 (MISA-2025-0008) | 10.0.x.x | Restarts tomcat (no user impact) |
| 9 | 10.2.1.205 | MISA-2026-0006 | 10.2.1.205 | **Restarts AWV** |
| 10 | 10.3.0.18 | MISA-2026-0012 (CVE-2026-133275, 133303, 133311, 133323, 133324) | 10.3.0.18 | **Restarts AWV** |
| 11 | 10.2.x / 10.3.x | MISA-2026-0012 mitigation: AWV Endpoint Block | never | **Disables AWV.** Only for sites that don't use AWV |
| 12 | 10.3 and later, 10.2.1.205, 9.8.3.203 | MISA-2026-0015 mitigation: MiCollab Harden | never | **Blocks Internet access except MiCollab Client.** Asks for settings first |
| 13 | with AWV, below 10.3.0.105 | MISA-2026-0012 mitigation: Disable AWV services | never (not required on 10.3 HF1 and later) | **Stops AWV, also after a reboot.** Only for sites that don't use AWV |

**MISA-2026-0015** (actively exploited) is fixed by upgrading to **MiCollab 10.3 HF1 (10.3.0.105)**. Option 12 reduces exposure but doesn't fix it.

**MISA-2026-0005:** every server older than 9.8.3.203 (9.x) or 10.2.1.205 (10.x) must be **upgraded**; no patch fixes it. The script shows a flashing `UPGRADE REQUIRED` warning on those versions.

Options that are already installed are skipped, and an RPM is never downgraded. An option that is only partly installed is shown as **Incomplete** and ticked, so running the script again completes it.

## The menu and the report
**Menu colours:** red = recommended or incomplete (ticked for you), green = installed, yellow = not required, cyan = optional (options 11 to 13, never ticked for you).

If the menu borders look wrong in PuTTY (`lqqqk`), run it with `| MENU_LINES=ascii bash` instead of `| bash`.

**What the script does when you press OK:**
1. Downloads each file into a new root-only folder, `/root/micollab-patches-<date-time>`, and checks it against the SHA256 pinned in the script. A file that doesn't match is deleted and not used.
2. Installs it as Mitel's instructions say, keeping the original files as backups.
3. Restarts AWV or tomcat once at the end, if a patch needs it.
4. Checks every install again. If anything didn't apply, it says so and exits with an error.

**Status report:** printed at the end, however the script ends. One line per option:
```
Option | MiCollab version  | Fixes                           | Status       | Installed on     | This run     | Notes
1      | 6.0.206.0 - ...   | CVE-2024-41713 (MISA-2024-0029) | Installed    | 2026-12-01 12:22 | Installed    | -
5      | 9.8.0.33 - ...    | CVE-2024-47223 (MISA-2024-0028) | Installed    | 2024-11-17 10:40 | Installed    | Reboot required
```
To put it in a spreadsheet, paste it into Excel or Google Sheets and split the text into columns on `|`.

## Notes per option
The script doesn't revert anything. To revert, use the files in the download folder, `/root/micollab-patches-<date-time>`.

### Option 1 - CVE-2024-41713
Runs Mitel's `patcher.sh`. Check with `sinfo`, and with `grep "npm.*404" /etc/httpd/conf/httpd.conf` (it must show an npm-admin and an npm-pwg rule).

### Options 2, 4, 6 - CVE-2024-41714 (and CVE-2024-35287 on 4 and 6)
Replaces `views.py` and `feedback.py`. The originals are kept as `views_old.py` and `feedback_old.py`; to revert, rename them back. Options 4 and 6 also run the NPM-4630 `patcher.sh`.

### Option 5 - CVE-2024-47223
Installs `awc-web-9.8.1.103-1` with `rpm -Uvh --noscripts`. **Reboot** when convenient. To revert, then reboot:
```
rpm -Uvh --noscripts --oldpackage awc-web-9.8.1.102-1.i386.rpm   # 9.8 SP1 FP2
rpm -Uvh --noscripts --oldpackage awc-web-9.8.0.8-1.i386.rpm     # 9.8 GA and SP1
```

### Options 3 and 8 - CVE-2025-52914
Replaces `ChangeSettingsPortlet.jar` (tomcat7 on 9.8, tomcat9 on 10.0) and restarts tomcat. The original is kept as `ChangeSettingsPortlet.jar.old`; to revert, put it back and run `service tomcat restart`.

### Options 7, 9, 10 - AWV patches (MISA-2026-0006, MISA-2026-0012)
Installs `awc-audio-newupg` (9.8.3.202-2, 10.3.0.7-1 or 10.3.0.8-1), then stops and starts the AWV services once. **This drops every active conference.** Check with `rpm -q awc-audio-newupg`. To revert, from the extracted folder:
```
rpm -Uvh --noscripts --oldpackage awc-audio-newupg-9.8.3.201-1.i386.rpm     # option 7
rpm -Uvh --noscripts --oldpackage awc-audio-newupg-10.2.1.201-1.x86_64.rpm  # option 9
rpm -Uvh --noscripts --oldpackage awc-audio-newupg-10.3.0.7-1.x86_64.rpm    # option 10
```
Then restart AWV in Server Manager. Versions without a patch should upgrade, ideally to 10.3 HF1.

### Option 11 - AWV Endpoint Block
Mitel's `MiCollab-10.3-AWC-Endpoint-Block-1.0`. It **stops AWV working**: AWV web pages return 403, the AWV ports are closed, and Apache restarts once. You must confirm it (the default is No).
- Runs on 10.3.x, and on 10.2.x with Mitel's `--force`. To force it on any version, or to reinstall it, add `--force`:
  ```
  curl -fsSL https://github.com/uklad/Micollab-Script/raw/main/script.sh | bash -s -- --force
  ```
- Check: `cd /root/MiCollab-10.3-AWC-Endpoint-Block-1.0 && ./verify.sh`
- Undo: `./uninstall.sh` in the same folder (restarts Apache).

### Option 12 - MiCollab Harden (MISA-2026-0015)
Mitel's hardening script `micollab-harden-v3.0` build 4 (KB000129466). It replaces micollab-lockdown V1.x and V2.0; if one of those is installed, Harden installs on top and keeps its settings.

**Already on build 3?** Nothing to do, except on MiCollab 9.8 SP3 FP2 (9.8.3.203): install option 12 again there, because build 3's verification tests could not complete.

**What it does:** from the Internet, only MiCollab Client keeps working (HTTPS only). Calls, NuPoint dial-in, CloudLink chat, native text chat and visual voicemail keep working. Server Manager, AWV web, the NuPoint web portal and all other web pages are blocked. Chat file attachments are blocked for everyone. On builds before 10.3 HF1, MiVB Business Console through the MBG, "Forgot password" and mobile log upload work from the LAN only.

**Before you tick it:** on 10.3.0.18 and earlier, if the site doesn't use AWV, install option 11 first. Install the AWV patch for the version too (option 10, 9 or 7).

**What the script does:**
1. Saves copies of `httpd.conf`, `masq`, the configuration db and the `cpctl access` setting in `/root/harden-prep-<date-time>/`.
2. Asks 4 questions, offering the stored values:
   - **Topology:** `mbg` if Internet traffic comes through an external MBG, otherwise `gateway`.
   - **MBG addresses:** the LAN-side address of every external MBG.
   - **Level:** `wan` (recommended, LAN unchanged) or `all` (LAN restricted too, except trusted hosts). Also asks for on-premises Exchange servers or trusted hosts.
   - **Extra LAN networks**, e.g. VPN pools (optional).
3. Runs a **preview** (changes nothing) and shows it. You confirm (the default is No).
4. Installs. The first install restarts the UC server (up to 5 minutes; don't press Ctrl+C). On top of lockdown V2.0 only the MiCollab Client connection on TCP 36008 restarts.

**Afterwards, from `/root/micollab-harden-v3.0`:**
```
./micollab-harden-v3.0 test        # after a few minutes: every line must say ok
./micollab-harden-v3.0 status      # takes minutes; run it twice after an install
./micollab-harden-v3.0 uninstall   # removes it (restarts the UC server)
```
- Behind an MBG: on each MBG, tick only MiCollab Client, Deployment Unit and MiCollab Unified Messaging for this server, with no remote admin access.
- From the Internet: `/server-manager/` must return 403 (or 404 through an MBG), and only TCP 36008 may be open.
- Test sign-in, calls, chat, deployment and voicemail. Run `test` and `status` again after every MiCollab upgrade.
- To remove both Harden and the AWV Endpoint Block, uninstall Harden first.

### Option 13 - Disable AWV services
Not required on 10.3 HF1 (10.3.0.105) and later, where AWV is disabled by default: the option is skipped there. On older versions it does the same as Server Manager's **Stop AWV services**, but it also survives a reboot: it sets each AWV service to `disabled`, stops it, and refreshes the firewall. Only for sites that **don't use AWV**. You must confirm it (the default is No).
- It writes `/root/awv-enable.sh` first. Run that to turn AWV back on.
- It doesn't block the AWV web paths where MISA-2026-0012 was exploited, so use it as well as option 10 or 11, not instead of them.
- AWV can come back after **Start All** on the AWV page, an AWV patch or a MiCollab upgrade. Check again after any of those.

## Advisories not covered
Checked against [Mitel's security advisories](https://www.mitel.com/support/security-advisories) on 2026-12-04. All of these only affect versions older than 9.8.3.203 / 10.2.1.205, so **upgrading fixes them** (the script already warns about the upgrade on those versions).
- **Mitel has a patch, but it isn't in this script:** MISA-2026-0002 (AWV SQL injection, KB000127339), MISA-2024-0027 (AWV recordings, KB000116491).
- **Fixed only by upgrading:** MISA-2024-0025, -0026 and -0029 (CVE-2024-55550), 24-0013 to 24-0016, 24-0022.
- **MISA-2026-0015 on versions option 12 doesn't support, and MiVB SVI:** Mitel's "MISA-2026-0015 Mitigations" document (KB000129466, Scenarios 1 to 5) describes network-level mitigations. The script doesn't apply them.
- **OS and library advisories:** MISA-2026-0003 / -0004 (Linux kernel; OS update, KB000127609, KB000127880). MISA-2026-0014 (OpenJDK) is still being investigated. MISA-2026-0008 and -0010 don't affect MiCollab.

## For maintainers
```
script.sh                         the installer
micollab-mitigations-offline.sh   options 10-13 offline (generated: bash tools/build-offline.sh)
tools/build-offline.sh            builds the offline files (--full: all options, not committed)
patches/<advisory or CVE>/        Mitel's patch files
CHANGELOG.md                      what changed in each version
```
To add a patch:
1. Put the file under `patches/<advisory>/` and add its SHA256 to `PATCH_SHA256` in `script.sh`. A file without a pinned checksum is never downloaded.
2. Add the option to `ALL_OPTIONS`, `OPT_VERSIONS`, `OPT_FIXES`, and if needed `OPT_WARN` and `recommended_for()`.
3. Write a `check_*` function (add it to `run_check()`) and an `install_*` function (add it to `install_option()`).
4. Bump `SCRIPT_VERSION`, update this README and `CHANGELOG.md`, and rebuild the offline file with `bash tools/build-offline.sh`.

Keep `script.sh` with LF line endings (`.gitattributes` enforces this). `main()` is called on the last line, so a partly downloaded script never runs.
