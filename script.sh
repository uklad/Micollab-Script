#!/bin/bash
#
# MiCollab Patch Installer
# https://github.com/uklad/Micollab-Script
#
# Checks which Mitel security patches a MiCollab server needs, installs the ones
# you tick, verifies them and prints a status report.
#
#   curl -fsSL https://github.com/uklad/Micollab-Script/raw/main/script.sh | bash
#
# Optional settings (put them before "bash", e.g. "| MENU_LINES=ascii bash"):
#   MENU_LINES=auto|unicode|ascii|acs   how the menu draws its borders (auto)
#
# Command-line options (after "bash -s --", e.g. "| bash -s -- --force"):
#   --force     option 11 (AWV Endpoint Block): run Mitel's install.sh --force,
#               on any MiCollab version, and install again even if it is there
#   -h, --help  show these options
#
# Layout of this file:
#   1. Settings         - version, download location, paths on the server
#   2. Options          - what each menu option is and which versions need it
#   3. Output helpers
#   4. Download helpers
#   5. Installed checks - what each patch changes, and whether it's there
#   6. Installers       - one function per patch, following Mitel's steps
#   7. Service restarts
#   8. Menu             - dialog theme, PuTTY line drawing, sizing
#   9. Status report
#  10. main()           - runs everything; called on the last line, so nothing
#                         happens until the whole script has been downloaded

# ============================================================================
# 1. Settings
# ============================================================================
SCRIPT_VERSION="3.6.3"

FORCE_EB=0                            # --force: force-install option 11

REPO_URL="https://github.com/uklad/Micollab-Script"
PATCH_URL="$REPO_URL/raw/refs/heads/main/patches"

# Patches are downloaded and extracted into a new root-only folder, made on the
# first download (not /tmp, where another local user could plant or swap files).
# It is kept: Mitel's revert files are found there afterwards.
WORK_DIR=""
WORK_PARENT="/root"

# SHA256 of every file under patches/. A download that doesn't match is never
# extracted or run. Update this when a patch file is added or replaced:
#   for f in $(git ls-files patches); do echo "  ['${f#patches/}']='$(sha256sum < $f | cut -c1-64)'"; done
declare -A PATCH_SHA256=(
  ['CVE-2024-35287/NPM-4630_Fix_Patch_20.8.tar.gz']='27e2a2420358dea341c4c9506449edfd379e4db6b0fb89f037c250fc414cbcd5'
  ['CVE-2024-41713/security_CVE-2024-41713_MiCollab.tar.gz']='50faed293afbef81d113719a804931e609efcdf4ef66054ae237418326e2c1e9'
  ['CVE-2024-41714/9.7_SP1_patch.zip']='a87d08d8a9a63427dfaab3b7a453c320ca6950b1fbad2b5d1ba43caf33d67d2f'
  ['CVE-2024-41714/9.8_GA_patch.zip']='70f52747287ec1f98846cd628b9e93b0bd985ae710c016ee411e6333431f5de1'
  ['CVE-2024-41714/9.8_SP1_patch.zip']='027ff9ad7e31660bbeb9c479121cec7a8db58a7a01d1bf683261c03ab99d4829'
  ['CVE-2024-47223/patch.zip']='bbbea9157a668f42e6f2b7fe8341346aadefd11b31bd3674ec577b5b1f28e73a'
  ['CVE-2025-52914/Patch_Micollab-10.0_SP1_FP1.tar.gz']='b0f0e8cc94975f48bd59de0bebc7e00e06cf3fa5146ec393b635cdd8d43327ef'
  ['CVE-2025-52914/Patch_Micollab-9.8_SP3.tar.gz']='bbd3eb5374b9cc9e20e5b999aed9c8d101b3af655ea4bf36af614e3942af76d6'
  ['MISA-2026-0006/AWV-11157_FixPatch_MAS_10.2SP1FP2_14July26.zip']='129da5f1b8c5f6a0f911bbb5d8535e009e9f85b646f5f97ad80330135ab4f79d'
  ['MISA-2026-0006/AWV-11157_FixPatch_MAS_9.8SP3FP1_10July26.zip']='812f7ee2eaf859338bd766da251e85b03cdb42ef29f7fd6cad200c1c3727b35a'
  ['MISA-2026-0012/AWV-11322_FixPatch_MAS_10.3_HF1.zip']='d4bd9801762340ab3304f191a32839563d92da963c40a224a845c91a370d3ec4'
  ['MISA-2026-0012/MiCollab-10.3-AWC-Endpoint-Block-1.0.tar.gz']='5478630a3ca3f8015c88d09a62ae4e199d62de0f6cbbfa82c7ca0ca7f8dd54e6'
  ['MISA-2026-0015/micollab-harden-v3.0_build4.zip']='d2579a32b957eb6116423b0c1ada11673092291050184b905e4d43d2571fcb98'
)

# Paths on the MiCollab server
SVC_CMD="/sbin/e-smith/service"
DB_CMD="/sbin/e-smith/db"
SIGNAL_EVENT="/sbin/e-smith/signal-event"
RC7_DIR="/etc/rc.d/rc7.d"             # MSL boot runlevel: S* links to e-smith-service
AWV_ENABLE_SCRIPT="/root/awv-enable.sh"  # written by option 13: turns AWV back on
NPM_REV_FILE="/usr/vm/config/Revision"
HTTPD_CONF="/etc/httpd/conf/httpd.conf"
CVE_41713_TEMPLATE="/etc/e-smith/templates/etc/httpd/conf/httpd.conf/VirtualHosts/26npm-ivr-rewrite"
TDC_VIEWS="/etc/e-smith/web/django/servermanager/ucdiag/tdc/views.py"
UCS_FEEDBACK="/usr/ucs/feedback/feedback.py"
NPM_STARTNPM="/usr/vm/bin/startnpm"
declare -A CS_LIB=(
  [3]='/var/lib/tomcat7/webapps/ChangeSettingsPortlet/WEB-INF/lib'
  [8]='/var/lib/tomcat9/webapps/ChangeSettingsPortlet/WEB-INF/lib'
)
EB_DIR="/root"                        # Endpoint Block is extracted here, so its
                                      # verify.sh / uninstall.sh stay on the server
EB_OVERRIDE="/etc/awv-web-endpoints-enabled"
declare -A EB_TEMPLATE_SHA256=(
  ["/etc/e-smith/templates-custom/etc/httpd/conf/httpd.conf/VirtualHosts/26AWVBlockEndpoints"]='5076ec55c2e44439ef01bcc7e4f097bbf7791aa90569728f301841489fe31041'
  ["/etc/e-smith/templates-custom/etc/httpd/conf/httpd.conf/99awcBlockEndpoints"]='1d7360da1fa2b3d30f3432b2c8fbed5177d6196c78c88d9b89ae633cd7344930'
  ["/etc/e-smith/templates-custom/etc/rc.d/init.d/masq/90local_chk10BlockAWVPorts"]='920c3c422bff703db10725b60cddad2ab945c1d4c3d3942617f71b81a3d6c597'
)
EB_CPCTL_ORIG="/root/awc-endpoint-block-patch/cpctl-access.orig"   # cpctl value the Endpoint Block replaced

# MiCollab Harden (option 12, MISA-2026-0015): micollab-harden-v3.0, which
# replaces micollab-lockdown V1.x / V2.0. Extracted to LD_DIR, as in Mitel's
# installation guide, so test / status / uninstall can be run later.
LD_DIR="/root"
LD_ZIP="micollab-harden-v3.0_build4.zip"
LD_PKG="micollab-harden-v3.0"         # folder inside the zip
LD_SCRIPT="micollab-harden-v3.0"
LD_SCRIPT_SHA256="86aaec927cd6df29e9e89a654e71a67ffef256836704ccc61a0cc4a0ad5daa35"   # build 4, from Mitel's zip (KB000129466 v5.0)
LD_VERSION="3.0"                      # version and build the script stores
LD_BUILD=4
# The oldest build that needs no reinstall (KB000129466 v5.0): build 4 only
# fixes the verification tests on MiCollab 9.8.3.203, so build 3 is fine elsewhere
ld_min_build() { if [ "$MasVersion" = 9.8.3.203 ]; then echo 4; else echo 3; fi; }
LD_DBKEY="micollab-harden"            # its record in the configuration db
LD_OLD_DBKEY="micollab-lockdown"      # the record of micollab-lockdown V1.x / V2.0
LD_LATE_ACTION="/etc/e-smith/events/actions/micollab-harden-late"
LD_PROXY_SERVICE="micollab-wsp-proxy" # filter proxy in front of TCP 36008
LD_HF1="10.3.0.105"                   # MiCollab 10.3 HF1
# MiCollab versions the script supports: 10.3 and later, exactly 10.2.1.205,
# exactly 9.8.3.203 (Mitel's guide section 2; the script's own mas_supported)
ld_supported() {
  case "$1" in
    10.2.1.205|9.8.3.203) return 0 ;;
    10.[3-9].*|10.[1-9][0-9].*|1[1-9].*|[2-9][0-9].*) return 0 ;;
  esac
  return 1
}
LD_FRAGMENTS=(
  "/etc/e-smith/templates-custom/etc/httpd/conf/httpd.conf/VirtualHosts/05MiCollabHarden"
  "/etc/e-smith/templates-custom/etc/httpd/conf/httpd.conf/SoapVirtualHosts/24MiCollabHarden"
  "/etc/e-smith/templates-custom/etc/httpd/conf/httpd.conf/99MiCollabHarden"
  "/etc/e-smith/templates-custom/etc/rc.d/init.d/masq/90local_chk05MiCollabHarden"
)
LD_ACTION="/etc/e-smith/events/actions/micollab-harden-enforce"
MASQ="/etc/rc.d/init.d/masq"
DB_CONFIG_FILE="/home/e-smith/db/configuration"
TUG_INI="/etc/tug/tug.ini"
ACCESS_LOG="/var/log/httpd/access_log"

# ============================================================================
# 2. Options
# ============================================================================
ALL_OPTIONS="1 2 3 4 5 6 7 8 9 10 11 12 13"
# Mitigations that change how the server works: never ticked for you
NEVER_TICK="11 12 13"

# MiCollab versions each option is for, in version order
declare -A OPT_VERSIONS=(
  [1]='6.0.206.0 - 9.8.2.12, MiVB-X'
  [2]='9.7.1.13 (9.7 SP1)'
  [3]='9.8.x below 9.8.3.103'
  [4]='9.8.0.33 (9.8 GA)'
  [5]='9.8.0.33 - 9.8.1.201'
  [6]='9.8.1.5 (9.8 SP1)'
  [7]='9.8.3.203 (9.8 SP3 FP1)'
  [8]='10.0.x.x'
  [9]='10.2.1.205 (10.2 SP1 FP2)'
  [10]='10.3.0.18 (10.3)'
  [11]='10.2.x / 10.3.x'
  [12]='10.3+, 10.2.1.205, 9.8.3.203'
  [13]='with AWV, below 10.3.0.105'
)
# What each option fixes
declare -A OPT_FIXES=(
  [1]='CVE-2024-41713 (MISA-2024-0029)'
  [2]='CVE-2024-41714 (MISA-2024-0021)'
  [3]='CVE-2025-52914 (MISA-2025-0008)'
  [4]='CVE-2024-41714 (MISA-2024-0021) & CVE-2024-35287 (MISA-2024-0023)'
  [5]='CVE-2024-47223 (MISA-2024-0028)'
  [6]='CVE-2024-41714 (MISA-2024-0021) & CVE-2024-35287 (MISA-2024-0023)'
  [7]='MISA-2026-0006'
  [8]='CVE-2025-52914 (MISA-2025-0008)'
  [9]='MISA-2026-0006'
  [10]='MISA-2026-0012 (CVE-2026-133275, 133303, 133311, 133323, 133324)'
  [11]='MISA-2026-0012 mitigation: AWV Endpoint Block'
  [12]='MISA-2026-0015 mitigation: MiCollab Harden'
  [13]='MISA-2026-0012 mitigation: Disable AWV services'
)
# Side effects to warn about in the menu
declare -A OPT_WARN=(
  [5]='** REBOOT REQUIRED **'
  [7]='restarts AWV'
  [9]='restarts AWV'
  [10]='restarts AWV'
  [11]='** DISABLES AWV - only if AWV is not used **'
  [12]='** BLOCKS INTERNET ACCESS except MiCollab Client - asks for settings **'
  [13]='** STOPS AWV CONFERENCING, also after a reboot **'
)

# Options Mitel recommends for a version ($1). Options 11, 12 and 13 are never
# recommended: they are mitigations that need a decision on site.
recommended_for() {
  local rec=""
  case "$1" in
    9.7.0.27)  rec="1" ;;
    9.7.1.13)  rec="1 2" ;;
    9.7.1.110) rec="1" ;;
    9.8.0.33)  rec="1 4 5" ;;
    9.8.1.5)   rec="1 5 6" ;;
    9.8.1.108) rec="1 5" ;;
    9.8.1.201) rec="1 5" ;;
    9.8.2.12)  rec="1" ;;
    9.8.3.203) rec="7" ;;
    10.2.1.205) rec="9" ;;
    10.3.0.18) rec="10" ;;
  esac
  # CVE-2025-52914 (MISA-2025-0008): fixed in 9.8.3.103 and 10.1.0.10;
  # patches exist for 9.8.x.x (option 3) and 10.0.x.x (option 8)
  case "$1" in
    9.8.*)  version_lt "$1" "9.8.3.103" && rec="$rec 3" ;;
    10.0.*) rec="$rec 8" ;;
  esac
  echo $rec
}

# Highest version each option's issue affects (from Mitel's notes). Later
# releases include the fix and can share some patched files (e.g. 9.8.2.12's
# feedback.py matches a CVE-2024-41714 patch file but its views.py is newer),
# so a partial match there is "not required", not "incomplete". Only options
# whose check can report "incomplete" need an entry.
declare -A AFFECTED_MAX=(
  [1]='9.8.1.201'   # CVE-2024-41713: 9.8 SP1 FP2 and earlier
  [2]='9.8.1.5'     # CVE-2024-41714: 9.8 SP1 and earlier
  [4]='9.8.1.5'
  [6]='9.8.1.5'
)

# MISA-2026-0005 has no patch: every release before 9.8.3.203 (9.x and
# earlier) or 10.2.1.205 (10.x) must be upgraded
needs_misa_2026_0005_upgrade() {
  case "$1" in
    [0-9].*)  version_lt "$1" "9.8.3.203" ;;
    1[0-9].*) version_lt "$1" "10.2.1.205" ;;
    *)        return 1 ;;
  esac
}

# ============================================================================
# 3. Output helpers
# ============================================================================
print_info()    { echo -e "\e[34m[INFO]\e[0m $1"; }
print_success() { echo -e "\e[32m[SUCCESS]\e[0m $1"; }
print_error()   { echo -e "\e[31m[ERROR]\e[0m $1"; }
die()           { print_error "$1"; exit 1; }

# Whole-word list helpers (option numbers go above 9, so "10" must not match "1")
in_list()     { [[ " $2 " == *" $1 "* ]]; }      # in_list ITEM "LIST"
remove_from() { local l=" ${!2} "; printf -v "$2" '%s' "${l// $1 / }"; }   # remove_from ITEM VARNAME

# version_lt A B: true if version A is lower than version B
version_lt() { [ "$1" != "$2" ] && [ "$(printf '%s\n' "$1" "$2" | sort -V | head -n1)" = "$1" ]; }

md5_of()    { [ -f "$1" ] && md5sum < "$1" | awk '{print $1}'; }
sha256_of() { [ -f "$1" ] && sha256sum < "$1" | awk '{print $1}'; }
file_date() { date -r "$1" '+%Y-%m-%d %H:%M' 2>/dev/null; }
# Dates come as "2026-11-17 11:42" or, from the Revision file, as
# "Fri Dec 13 09:15:22 GMT 2024": print either as "YYYY-MM-DD HH:MM"
norm_date() { date -d "$1" '+%Y-%m-%d %H:%M' 2>/dev/null || echo "$1"; }

# Is there a terminal to read answers from? (stdin is the script under curl | bash)
have_tty() { ( : </dev/tty ) 2>/dev/null; }

# Print the MISA-2026-0005 warning. $1 = "flash" to flash it a few times first
# (by redrawing, so it flashes even where the terminal's blink is off, as in
# PuTTY). It is left on screen in bold white on red with the blink attribute.
show_upgrade_warning() {
  local lines=(
    "  WARNING - MISA-2026-0005"
    "  MiCollab $MasVersion must be UPGRADED to address MISA-2026-0005."
    "  All MiCollab systems prior to 9.8.3.203 or 10.2.1.205 must be upgraded."
    "  The patches in this script do not fix MISA-2026-0005."
  )
  local n=${#lines[@]} i l
  echo
  if [ "$1" = flash ] && [ -t 1 ]; then
    for i in 1 2 3 4 5 6; do
      for l in "${lines[@]}"; do printf '\e[1;97;41m%-78s\e[0m\n' "$l"; done   # white on red
      sleep 0.4
      printf '\e[%dA' "$n"
      for l in "${lines[@]}"; do printf '\e[1;31;40m%-78s\e[0m\n' "$l"; done   # red on black
      sleep 0.3
      printf '\e[%dA' "$n"
    done
  fi
  for l in "${lines[@]}"; do printf '\e[1;5;97;41m%-78s\e[0m\n' "$l"; done
  echo
}

# ============================================================================
# 4. Download helpers
# ============================================================================
# Make WORK_DIR (once per run): a new folder only root can open
make_work_dir() {
  [ -n "$WORK_DIR" ] && return 0
  WORK_DIR="$WORK_PARENT/micollab-patches-$(date +%Y%m%d-%H%M%S)"
  ( umask 077; mkdir "$WORK_DIR" ) || die "Failed to create $WORK_DIR"
  print_info "Patches are downloaded to $WORK_DIR"
}

# Download patches/<path> from this repo into WORK_DIR, check its SHA256
# against PATCH_SHA256, and cd there. Sets PATCH_FILE to the file's name.
download_patch() {
  local path="$1" want got rc
  PATCH_FILE="${path##*/}"
  want="${PATCH_SHA256[$path]}"
  [ -n "$want" ] || die "No checksum is pinned for $path. Not downloading it."
  command -v curl >/dev/null 2>&1 || die "curl is not installed, cannot download $PATCH_FILE"
  command -v sha256sum >/dev/null 2>&1 || die "sha256sum is not installed, cannot check $PATCH_FILE"
  make_work_dir
  cd "$WORK_DIR" || die "Failed to change directory to $WORK_DIR"
  rm -f "$PATCH_FILE"
  print_info "Downloading $PATCH_URL/$path"
  curl -fL "$PATCH_URL/$path" -o "$PATCH_FILE"
  rc=$?
  # 35/51/58/60/77/83: TLS or certificate problem, e.g. an old CA bundle on an
  # old MSL. Retry without the certificate check: the SHA256 below still
  # rejects anything but the exact file.
  case "$rc" in
    0) ;;
    35|51|58|60|77|83)
       print_error "TLS certificate check failed (curl exit $rc). Retrying without it; the file is still checked against its pinned SHA256."
       curl -fL --insecure "$PATCH_URL/$path" -o "$PATCH_FILE" || die "Failed to download $PATCH_FILE" ;;
    *) die "Failed to download $PATCH_FILE (curl exit $rc)" ;;
  esac
  got=$(sha256_of "$PATCH_FILE")
  if [ "$got" != "$want" ]; then
    rm -f "$PATCH_FILE"
    die "Checksum mismatch for $PATCH_FILE (got ${got:-nothing}, expected $want). Deleted it, nothing installed from it."
  fi
  print_success "Downloaded $PATCH_FILE to $WORK_DIR (SHA256 verified)"
}

# Extract an archive in the current directory
extract_archive() {
  local file="$1"
  print_info "Extracting $file"
  case "$file" in
    *.tar.gz|*.tgz) tar -zxvf "$file" ;;
    *.tar)          tar -xvf "$file" ;;
    *.zip)          unzip -o "$file" ;;
    *)              die "Unsupported file format: $file" ;;
  esac || die "Failed to extract $file"
  print_success "Extracted $file"
}

download_and_extract() {
  download_patch "$1"
  extract_archive "$PATCH_FILE"
}

# ============================================================================
# 5. Installed checks
#
# Each check looks at what the patch actually changes on the server (files,
# config, packages), not just whether it was run once. Every check_* returns:
#   0 = installed       (CHECK_WHEN = when, if known)
#   1 = not installed
#   2 = incomplete      (CHECK_MISSING = which parts are missing)
#   3 = superseded      (RPMs only: a newer version is installed, CHECK_NEWER)
# ============================================================================
CHECK_WHEN=""; CHECK_MISSING=""; CHECK_NEWER=""
reset_check() { CHECK_WHEN=""; CHECK_MISSING=""; CHECK_NEWER=""; }

# $1 = parts present, $2 = total parts
parts_status() {
  [ "$1" -eq "$2" ] && return 0
  [ "$1" -eq 0 ] && return 1
  return 2
}

# Latest entry for a patch note in the NPM Revision file (what sinfo shows).
# Mitel's patcher.sh writes "date" then "Patch notes: <note>"; removing a patch
# (patcher.sh -r) writes "Patch notes: REVERSED <note>".
# Prints the date and returns 0 if the latest entry is an install.
revision_note_date() {
  [ -r "$NPM_REV_FILE" ] || return 1
  local result
  result=$(awk -v note="$1" '
    /^Patch notes: / && index($0, note) { when = prev; rev = ($0 ~ /REVERSED/) ? 1 : 0; found = 1 }
    { prev = $0 }
    END { if (found) print rev "|" when }' "$NPM_REV_FILE")
  [ -n "$result" ] && [ "${result%%|*}" = 0 ] || return 1
  echo "${result#*|}"
}

# --- Option 1: CVE-2024-41713 (security_CVE-2024-41713_MiCollab.tar.gz)
# patcher.sh writes the Revision note, copies the 26npm-ivr-rewrite template and
# regenerates httpd.conf, which then holds two [R=404] rules. All three must be
# in place: the live httpd.conf rules are the actual protection.
CVE_41713_NOTE="CVE-2024-41713 : Path Traversal Combined Fix Patch"
CVE_41713_RULES=('RewriteRule ^/npm-admin/(.*)..; - [R=404]' 'RewriteRule ^/npm-pwg/(.*)..; - [R=404]')
template_has_rules() {
  local rule
  [ -r "$CVE_41713_TEMPLATE" ] || return 1
  for rule in "${CVE_41713_RULES[@]}"; do
    grep -qF -- "$rule" "$CVE_41713_TEMPLATE" || return 1
  done
}
# Mitel's own check of the live config: grep "npm.*404" httpd.conf must show
# both an npm-admin and an npm-pwg rule
httpd_conf_secure() {
  local lines
  [ -r "$HTTPD_CONF" ] || return 1
  lines=$(grep "npm.*404" "$HTTPD_CONF")
  grep -q "npm-admin" <<< "$lines" && grep -q "npm-pwg" <<< "$lines"
}
check_cve_41713() {
  local have=0
  reset_check
  if CHECK_WHEN=$(revision_note_date "$CVE_41713_NOTE"); then have=$((have+1)); else CHECK_MISSING+="Revision note, "; fi
  if template_has_rules; then have=$((have+1)); else CHECK_MISSING+="26npm-ivr-rewrite template, "; fi
  if httpd_conf_secure;  then have=$((have+1)); else CHECK_MISSING+="httpd.conf npm-admin/npm-pwg 404 rules, "; fi
  CHECK_MISSING="${CHECK_MISSING%, }"
  parts_status "$have" 3
}

# --- Options 2, 4, 6: CVE-2024-41714 (views.py + feedback.py)
# views.py is the same in all three patches; feedback.py differs per version,
# so it decides which option is installed.
VIEWS_MD5="1c4aebbfbf3704b0dc49d95d28afae6e"
declare -A FEEDBACK_MD5=(
  [2]='298f126f3d171b1d20eec5b146745860'   # 9.7_SP1_patch.zip
  [4]='2e80d075e3790f62efefcb033805d02d'   # 9.8_GA_patch.zip
  [6]='e1fa45988c65331f5d022daaabdf6794'   # 9.8_SP1_patch.zip
)
declare -A CVE_41714_ZIP=( [2]='9.7_SP1_patch.zip' [4]='9.8_GA_patch.zip' [6]='9.8_SP1_patch.zip' )
check_cve_41714() {  # $1 = option
  reset_check
  # This option's feedback.py isn't there: not installed (another version's
  # patch may be, which is not "incomplete" for this option)
  [ "$(md5_of "$UCS_FEEDBACK")" = "${FEEDBACK_MD5[$1]}" ] || return 1
  CHECK_WHEN=$(file_date "$UCS_FEEDBACK")
  [ "$(md5_of "$TDC_VIEWS")" = "$VIEWS_MD5" ] && return 0
  CHECK_MISSING="patched views.py"
  return 2
}

# --- Options 4 and 6 also apply CVE-2024-35287 (NPM-4630_Fix_Patch_20.8.tar.gz)
# patcher.sh writes the Revision note and replaces /usr/vm/bin/startnpm.
NPM_4630_NOTE="NPM-4630 - Server Console escape to bash as root."
STARTNPM_MD5="5d5b07cda203b607f31e1d13ccb78476"
check_npm_4630() {
  local have=0
  reset_check
  if CHECK_WHEN=$(revision_note_date "$NPM_4630_NOTE"); then have=$((have+1)); else CHECK_MISSING+="NPM-4630 Revision note, "; fi
  if [ "$(md5_of "$NPM_STARTNPM")" = "$STARTNPM_MD5" ]; then have=$((have+1)); else CHECK_MISSING+="patched startnpm, "; fi
  CHECK_MISSING="${CHECK_MISSING%, }"
  parts_status "$have" 2
}

# Options 4 and 6 = CVE-2024-41714 + CVE-2024-35287
check_41714_and_4630() {  # $1 = option
  local s1 s2 when1 missing1
  check_cve_41714 "$1"; s1=$?; when1="$CHECK_WHEN"; missing1="$CHECK_MISSING"
  # This option's CVE-2024-41714 files aren't there at all: not installed,
  # even if NPM-4630 is (it is shared with the other 9.8 option)
  [ "$s1" -eq 1 ] && return 1
  check_npm_4630; s2=$?
  if [ "$s1" -eq 0 ] && [ "$s2" -eq 0 ]; then CHECK_WHEN="$when1"; return 0; fi
  CHECK_MISSING="${missing1:+$missing1, }$CHECK_MISSING"
  CHECK_MISSING="${CHECK_MISSING%, }"
  CHECK_WHEN="$when1"
  return 2
}

# --- Options 5, 7, 9, 10: RPMs. Package name, the version-release the patch
# installs, the archive it comes in, the RPM inside it, and rpm flags
# (Mitel's 10.2.1.205 instructions use --oldpackage)
declare -A RPM_NAME=( [5]='awc-web' [7]='awc-audio-newupg' [9]='awc-audio-newupg' [10]='awc-audio-newupg' )
declare -A RPM_VR=(   [5]='9.8.1.103-1' [7]='9.8.3.202-2' [9]='10.3.0.7-1' [10]='10.3.0.8-1' )
declare -A RPM_ARCHIVE=(
  [5]='CVE-2024-47223/patch.zip'
  [7]='MISA-2026-0006/AWV-11157_FixPatch_MAS_9.8SP3FP1_10July26.zip'
  [9]='MISA-2026-0006/AWV-11157_FixPatch_MAS_10.2SP1FP2_14July26.zip'
  [10]='MISA-2026-0012/AWV-11322_FixPatch_MAS_10.3_HF1.zip'
)
declare -A RPM_FILE=(
  [5]='awc-web-9.8.1.103-1.i386.rpm'
  [7]='AWV-11157_FixPatch_MAS_9.8SP3FP1_10July26/awc-audio-newupg-9.8.3.202-2.i386.rpm'
  [9]='AWV-11157_FixPatch_MAS_10.2SP1FP2_14July26/awc-audio-newupg-10.3.0.7-1.x86_64.rpm'
  [10]='awc-audio-newupg-10.3.0.8-1.x86_64.rpm'
)
declare -A RPM_FLAGS=( [9]='--oldpackage' )
check_rpm() {  # $1 = option
  local installed epoch
  reset_check
  installed=$(rpm -q --qf '%{VERSION}-%{RELEASE}\n' "${RPM_NAME[$1]}" 2>/dev/null) || return 1
  installed=$(printf '%s\n' "$installed" | sort -V | tail -n1)
  if [ "$installed" = "${RPM_VR[$1]}" ]; then
    epoch=$(rpm -q --qf '%{INSTALLTIME}\n' "${RPM_NAME[$1]}-${RPM_VR[$1]}" 2>/dev/null | head -n1)
    CHECK_WHEN=$(date -d "@$epoch" '+%Y-%m-%d %H:%M' 2>/dev/null)
    return 0
  fi
  if version_lt "${RPM_VR[$1]}" "$installed"; then
    CHECK_NEWER="$installed"
    return 3
  fi
  return 1
}

# --- Options 3 and 8: CVE-2025-52914 (MISA-2025-0008) ChangeSettingsPortlet.
# The patch replaces ChangeSettingsPortlet.jar (original kept as .jar.old) and
# restarts tomcat. Installed when the live jar's MD5 matches the patched jar;
# the install date is the jar's modification time.
CS_JAR="ChangeSettingsPortlet.jar"
declare -A CS_PKG=( [3]='Patch_Micollab-9.8_SP3' [8]='Patch_Micollab-10.0_SP1_FP1' )
declare -A CS_MD5=( [3]='53953ffab753228139435664ca2e292f' [8]='d0485a06226897c0058ffaea27643355' )
check_cs() {  # $1 = option
  local f="${CS_LIB[$1]}/$CS_JAR"
  reset_check
  [ "$(md5_of "$f")" = "${CS_MD5[$1]}" ] || return 1
  CHECK_WHEN=$(file_date "$f")
}

# --- Option 11: AWV Endpoint Block (MISA-2026-0012 mitigation, 10.2 / 10.3).
# Mitel's install.sh puts three templates under templates-custom; installed
# when all three match the package (SHA256) and the "re-open" flag is absent.
EB_PKG="MiCollab-10.3-AWC-Endpoint-Block-1.0"
EB_TGZ_SHA256="5478630a3ca3f8015c88d09a62ae4e199d62de0f6cbbfa82c7ca0ca7f8dd54e6"
check_endpoint_block() {
  local f have=0
  reset_check
  for f in "${!EB_TEMPLATE_SHA256[@]}"; do
    if [ "$(sha256_of "$f")" = "${EB_TEMPLATE_SHA256[$f]}" ]; then
      have=$((have+1)); [ -z "$CHECK_WHEN" ] && CHECK_WHEN=$(file_date "$f")
    else
      CHECK_MISSING+="${f##*/}, "
    fi
  done
  [ "$have" -eq 0 ] && return 1
  [ -e "$EB_OVERRIDE" ] && CHECK_MISSING+="block switched off ($EB_OVERRIDE exists), "
  CHECK_MISSING="${CHECK_MISSING%, }"
  [ -z "$CHECK_MISSING" ] && return 0
  return 2
}

# --- Option 12: MiCollab Harden (MISA-2026-0015).
# micollab-harden keeps its settings in the configuration db record
# micollab-harden (Level, Topology, Version, Build). Installed when that record
# exists, its four template fragments and enforce / late event actions are
# there, the live httpd.conf and masq carry its rules, the TCP 36008 filter
# proxy runs, and the stored version / build is this one (or build 3, see
# ld_min_build).
# micollab-lockdown V1.x / V2.0 (record micollab-lockdown) counts as
# incomplete: micollab-harden installs on top and keeps its settings.
# Sets LD_SETTINGS to a summary of the stored settings.
ld_db()     { "$DB_CMD" configuration getprop "$LD_DBKEY" "$1" 2>/dev/null; }
ld_old_db() { "$DB_CMD" configuration getprop "$LD_OLD_DBKEY" "$1" 2>/dev/null; }
# A stored setting: micollab-harden's, else micollab-lockdown's (upgrade)
ld_setting() {
  local v
  v=$(ld_db "$1"); [ -z "$v" ] && [ -z "$(ld_db Level)" ] && v=$(ld_old_db "$1")
  printf '%s' "$v"
}
check_lockdown() {
  local f build ver newer=0
  reset_check; LD_SETTINGS=""
  if [ -z "$(ld_db Level)" ]; then
    [ -n "$(ld_old_db Level)" ] || return 1
    # micollab-lockdown V1.x / V2.0 only: install micollab-harden on top
    ver=$(ld_old_db Version)
    LD_SETTINGS="micollab-lockdown V${ver:-1.x}, topology $(ld_old_db Topology), level $(ld_old_db Level)"
    CHECK_WHEN=$(file_date "/etc/e-smith/templates-custom/etc/httpd/conf/httpd.conf/99MiCollabLockdown")
    CHECK_MISSING="micollab-lockdown V${ver:-1.x} installed, not micollab-harden $LD_VERSION (install again to upgrade)"
    return 2
  fi
  ver=$(ld_db Version); build=$(ld_db Build)
  LD_SETTINGS="micollab-harden ${ver:-?} build ${build:-?}, topology $(ld_db Topology), level $(ld_db Level)"
  CHECK_WHEN=$(file_date "${LD_FRAGMENTS[0]}")
  for f in "${LD_FRAGMENTS[@]}"; do [ -f "$f" ] || CHECK_MISSING+="${f##*/}, "; done
  [ -x "$LD_ACTION" ] || CHECK_MISSING+="enforce hook, "
  [ -x "$LD_LATE_ACTION" ] || CHECK_MISSING+="late event action, "
  grep -q "micollab-harden: server-wide rules" "$HTTPD_CONF" 2>/dev/null || CHECK_MISSING+="httpd.conf rules, "
  grep -q "micollab-harden: LAN-side" "$MASQ" 2>/dev/null || CHECK_MISSING+="masq rules, "
  if command -v systemctl >/dev/null 2>&1; then
    [ "$(systemctl is-active "$LD_PROXY_SERVICE" 2>/dev/null)" = active ] || CHECK_MISSING+="WSP filter proxy not running, "
  fi
  # micollab-harden 1.0 (builds 1-2) or an earlier 3.0 build: install again
  if [ -z "$ver" ] || version_lt "$ver" "$LD_VERSION"; then
    CHECK_MISSING+="${ver:-an earlier version} installed, not $LD_VERSION (install again to upgrade), "
  elif [ "$ver" = "$LD_VERSION" ] && [[ "$build" =~ ^[0-9]+$ ]] && [ "$build" -lt "$(ld_min_build)" ]; then
    CHECK_MISSING+="build $build installed, not $LD_BUILD (install again), "
  elif version_lt "$LD_VERSION" "$ver" || { [[ "$build" =~ ^[0-9]+$ ]] && [ "$build" -gt "$LD_BUILD" ]; }; then
    newer=1
  fi
  CHECK_MISSING="${CHECK_MISSING%, }"
  [ -n "$CHECK_MISSING" ] && return 2
  if [ "$newer" = 1 ]; then
    CHECK_NEWER="$ver build $build"
    return 3
  fi
  return 0
}

# --- Option 13: AWV services disabled (persistent).
# MSL starts a service at boot (an S* link in rc7.d to e-smith-service) only
# when its status in the configuration db is "enabled". Installed when every AWV
# service is "disabled" and none of them is running.
# Mitel 5000 / Axxess integrations also run sipcfgmgr and sipserver
awv_extra_services() {
  local switch_name
  switch_name=$("$DB_CMD" awcconf get SWITCH_NAME 2>/dev/null)
  case "${switch_name,,}" in *5000*|*axxess*) echo "sipcfgmgr sipserver" ;; esac
}
awv_svc_status() { "$DB_CMD" configuration getprop "$1" status 2>/dev/null; }
# True if the server has AWV services in its configuration db
awv_present() {
  local svc
  for svc in $AWV_STOP_ORDER; do [ -n "$(awv_svc_status "$svc")" ] && return 0; done
  return 1
}
# True if an AWV service is running. Most run under daemontools ("run:
# /service/<name>"); awcwss is a Java process whose init script has no status.
awv_svc_running() {
  local out
  if [ "$1" = awcwss ]; then
    # wdstartawcwss and the AWCWSS java. Explicit status: a bare "return" in the
    # EXIT trap (status report) would return the status from before the trap.
    pgrep -f 'awc/wss/' >/dev/null 2>&1 && return 0
    return 1
  fi
  out=$("$SVC_CMD" "$1" status 2>&1 </dev/null | tail -n 1)
  case "$out" in
    run:*) return 0 ;;
    *"not running"*) return 1 ;;
    *" is running"*) return 0 ;;
  esac
  return 1
}
# MiCollab 10.3 HF1 (10.3.0.105) and later disable AWV by default, so option
# 13 is not required there
awv_off_by_default() { ! version_lt "$MasVersion" "$LD_HF1"; }

check_awv_disabled() {
  local svc st ndis=0 enabled="" running=""
  reset_check
  awv_present || return 1
  for svc in $AWV_STOP_ORDER $(awv_extra_services); do
    st=$(awv_svc_status "$svc")
    if [ "$st" = disabled ]; then ndis=$((ndis+1)); else enabled+="$svc ${st:-unset}, "; fi
    awv_svc_running "$svc" && running+="$svc "
  done
  [ "$ndis" -eq 0 ] && return 1
  [ -f "$AWV_ENABLE_SCRIPT" ] && CHECK_WHEN=$(file_date "$AWV_ENABLE_SCRIPT")
  CHECK_MISSING="${enabled%, }"
  [ -n "$running" ] && CHECK_MISSING+="${CHECK_MISSING:+, }still running: ${running% }"
  if awv_off_by_default; then
    # 10.3 HF1 and later disable AWV themselves: services found disabled are
    # Mitel's default, not a half-done option 13. Installed only if option 13
    # ran here (its undo script exists) and everything is off.
    [ -z "$CHECK_MISSING" ] && [ -f "$AWV_ENABLE_SCRIPT" ] && return 0
    reset_check
    return 1
  fi
  [ -z "$CHECK_MISSING" ] && return 0
  return 2
}

# Run the installed check for an option (sets CHECK_* and returns its status)
run_check() {
  case "$1" in
    1)        check_cve_41713 ;;
    2)        check_cve_41714 2 ;;
    4|6)      check_41714_and_4630 "$1" ;;
    5|7|9|10) check_rpm "$1" ;;
    3|8)      check_cs "$1" ;;
    11)       check_endpoint_block ;;
    12)       check_lockdown ;;
    13)       check_awv_disabled ;;
    *)        reset_check; return 1 ;;
  esac
}

# True if this server's version is newer than the last one the option affects
not_affected() { [ -n "${AFFECTED_MAX[$1]}" ] && version_lt "${AFFECTED_MAX[$1]}" "$MasVersion"; }

# Run every check before the menu, print what's installed, and set:
#   STATE[opt] = installed | newer | incomplete | recommended | optional | not-required
#   MENU_STATUS[opt] = the status text shown in the menu
#   PRESELECTED = options ticked in the menu
declare -A STATE MENU_STATUS
check_all_options() {
  local opt rc
  PRESELECTED="$RECOMMENDED"
  for opt in $ALL_OPTIONS; do
    run_check "$opt"; rc=$?
    # A partial match on a version the issue doesn't affect is not an
    # incomplete patch: treat it as not installed
    [ "$rc" = 2 ] && [ "$opt" != 11 ] && not_affected "$opt" && rc=1
    case "$rc" in
      0)
        STATE[$opt]=installed
        if [ -n "$CHECK_WHEN" ]; then
          MENU_STATUS[$opt]="Installed $(date -d "$CHECK_WHEN" '+%Y-%m-%d' 2>/dev/null || echo "${CHECK_WHEN%% *}")"
          print_info "Option $opt - ${OPT_FIXES[$opt]}: installed on $(norm_date "$CHECK_WHEN")"
        else
          MENU_STATUS[$opt]="Installed"
          print_info "Option $opt - ${OPT_FIXES[$opt]}: installed (install date unknown)"
        fi
        remove_from "$opt" PRESELECTED
        ;;
      3)
        STATE[$opt]=newer
        MENU_STATUS[$opt]="Newer $CHECK_NEWER"
        print_info "Option $opt - ${OPT_FIXES[$opt]}: a newer version ($CHECK_NEWER) is installed"
        remove_from "$opt" PRESELECTED
        ;;
      2)
        STATE[$opt]=incomplete
        MENU_STATUS[$opt]="INCOMPLETE"
        print_error "Option $opt - ${OPT_FIXES[$opt]}: only partly installed - missing: $CHECK_MISSING"
        # Ticked so the run completes it - except the mitigations (11-13),
        # which change how the server works and are never ticked for you
        ! in_list "$opt" "$NEVER_TICK" && ! in_list "$opt" "$PRESELECTED" && PRESELECTED="$PRESELECTED $opt"
        ;;
      *)
        if in_list "$opt" "$RECOMMENDED"; then
          STATE[$opt]=recommended; MENU_STATUS[$opt]="RECOMMENDED"
        elif { [ "$opt" = 11 ] && { [[ "$MasVersion" == 10.[23].* ]] || [ "$FORCE_EB" = 1 ]; }; } ||
             { [ "$opt" = 12 ] && ld_supported "$MasVersion"; } ||
             { [ "$opt" = 13 ] && awv_present && ! awv_off_by_default; }; then
          STATE[$opt]=optional;    MENU_STATUS[$opt]="Optional"
        else
          STATE[$opt]=not-required; MENU_STATUS[$opt]="Not required"
        fi
        ;;
    esac
  done
}

# ============================================================================
# 6. Installers
#
# Each install_* follows Mitel's instructions for the patch. They exit the
# script on a download/extract/copy error (the status report still prints).
# ============================================================================

# Install an RPM with -Uvh --noscripts. $1 = path to the .rpm (relative to the
# current directory), further arguments are extra rpm flags.
# Sets RPM_INSTALLED=1 only when a package was actually installed.
install_rpm() {
  local rpm_path=$1; shift
  local rpm_file="${rpm_path##*/}"
  RPM_INSTALLED=0
  if rpm -q "${rpm_file%.rpm}" >/dev/null 2>&1; then
    print_info "RPM package $rpm_file is already installed. Skipping."
    return 0
  fi
  print_info "Installing RPM package: $rpm_file"
  rpm -Uvh --noscripts "$@" "$rpm_path" || die "Failed to install RPM: $rpm_file"
  print_success "RPM installed successfully: $rpm_file"
  RPM_INSTALLED=1
}

# Run a Mitel patcher.sh (in the current directory) with its input from the
# terminal. Under "curl | bash" stdin is this script, so a prompt in patcher.sh
# ("run maintenance from Hard Disk?") would read lines of it as its answer.
run_patcher_sh() {
  print_info "Running patcher.sh - when asked to run maintenance from Hard Disk, answer N"
  print_info "It may pause for a few seconds until complete"
  if have_tty; then
    sh patcher.sh </dev/tty
  else
    sh patcher.sh </dev/null   # no terminal (cron/automation): give it no input
  fi || die "Failed to execute patcher.sh"
  print_success "patcher.sh completed"
}

# Option 1: CVE-2024-41713
install_cve_41713() {
  download_and_extract "CVE-2024-41713/security_CVE-2024-41713_MiCollab.tar.gz"
  run_patcher_sh
}

# CVE-2024-41714 for option $1 (2, 4 or 6): replace views.py and feedback.py.
# The originals are kept as views_old.py / feedback_old.py; an existing backup
# is never overwritten, so a re-run can't replace the original with a patched copy.
install_cve_41714_files() {
  local f
  download_and_extract "CVE-2024-41714/${CVE_41714_ZIP[$1]}"
  for f in "$TDC_VIEWS" "$UCS_FEEDBACK"; do
    if [ -e "${f%.py}_old.py" ]; then
      print_info "Keeping existing backup ${f%.py}_old.py"
    else
      print_info "Renaming ${f##*/} to $(basename "${f%.py}_old.py") (backup of the original)"
      mv -f "$f" "${f%.py}_old.py" || die "Failed to rename ${f##*/}"
    fi
    print_info "Copying patched ${f##*/} to ${f%/*}"
    cp -f "$WORK_DIR/${f##*/}" "${f%/*}/" || die "Failed to copy ${f##*/}"
  done
}

# CVE-2024-35287 (NPM-4630), part of options 4 and 6
install_npm_4630() {
  download_and_extract "CVE-2024-35287/NPM-4630_Fix_Patch_20.8.tar.gz"
  run_patcher_sh
}

# Options 2, 4, 6. Options 4 and 6 install only the part(s) that are missing
# (NPM-4630 is shared by both).
install_cve_41714() {
  local opt=$1
  if [ "$opt" = 2 ]; then
    install_cve_41714_files 2
    return
  fi
  if check_cve_41714 "$opt"; then
    print_info "CVE-2024-41714 (MISA-2024-0021) files already in place (option $opt)"
  else
    install_cve_41714_files "$opt"
  fi
  if check_npm_4630; then
    print_info "CVE-2024-35287 (MISA-2024-0023, NPM-4630) already in place (option $opt)"
  else
    install_npm_4630
  fi
}

# Options 5, 7, 9, 10. Option 5 (awc-web) needs a reboot; the AWV RPMs need an
# AWV restart, done once at the end. The archives also hold Mitel's revert RPMs,
# which are left in WORK_DIR unused.
install_rpm_option() {
  local opt=$1
  download_and_extract "${RPM_ARCHIVE[$opt]}"
  # shellcheck disable=SC2086   # RPM_FLAGS is a (possibly empty) word list
  install_rpm "${RPM_FILE[$opt]}" ${RPM_FLAGS[$opt]}
  if [ "$RPM_INSTALLED" = 1 ]; then
    if [ "$opt" = 5 ]; then REBOOT_NEEDED=1; else AWV_RESTART_NEEDED=1; fi
  fi
}

# Options 3 and 8: CVE-2025-52914. Returns 1 if this option doesn't match the
# server (its tomcat lib folder isn't there).
install_cs_patch() {
  local opt=$1 lib="${CS_LIB[$1]}" pkg="${CS_PKG[$1]}" got
  if [ ! -f "$lib/$CS_JAR" ]; then
    print_error "$lib/$CS_JAR not found - option $opt does not match this MiCollab version. Skipping."
    return 1
  fi

  download_and_extract "CVE-2025-52914/$pkg.tar.gz"
  got=$(md5_of "$WORK_DIR/$pkg/$CS_JAR")
  [ "$got" = "${CS_MD5[$opt]}" ] || die "Checksum mismatch for $pkg/$CS_JAR (got $got). Not installing."
  print_success "Checksum verified for $pkg/$CS_JAR"

  if [ -e "$lib/$CS_JAR.old" ]; then
    print_info "$CS_JAR.old already exists - keeping it as the original backup"
  else
    print_info "Renaming $CS_JAR to $CS_JAR.old"
    mv "$lib/$CS_JAR" "$lib/$CS_JAR.old" || die "Failed to rename $CS_JAR"
  fi
  print_info "Copying patched $CS_JAR to $lib"
  cp -f "$WORK_DIR/$pkg/$CS_JAR" "$lib/$CS_JAR" || die "Failed to copy $CS_JAR"
  # Match the original file's owner and permissions
  chown --reference="$lib/$CS_JAR.old" "$lib/$CS_JAR" 2>/dev/null
  chmod --reference="$lib/$CS_JAR.old" "$lib/$CS_JAR" 2>/dev/null
  print_success "CVE-2025-52914 (MISA-2025-0008) patch installed (option $opt)"
  TOMCAT_RESTART_NEEDED=1
}

# Option 11: AWV Endpoint Block. Blocks every AWV web path in Apache and closes
# the AWV ports, so AWV STOPS WORKING. Asks for confirmation first.
# Returns 0 = installed, 1 = wrong version, 2 = not confirmed, 3 = install.sh failed
install_endpoint_block() {
  local flags=() rc
  if [ "$FORCE_EB" = 1 ]; then
    flags=(--force)           # script run with --force: on any version
    print_info "--force given: running the Endpoint Block install with --force on MiCollab $MasVersion"
  else
    case "$MasVersion" in
      10.3.*) ;;
      10.2.*) flags=(--force)   # Mitel: on 10.2.x run ./install.sh --force
              print_info "MiCollab 10.2: running the Endpoint Block install with --force, as Mitel's notes say" ;;
      *)      print_error "The AWV Endpoint Block is for MiCollab 10.2 / 10.3 only (this server: $MasVersion). Run the script with --force to install it anyway. Skipping."
              return 1 ;;
    esac
  fi

  if ! run_dialog --title " AWV Endpoint Block - DISABLES AWV " --defaultno --yesno \
"\Zb\Z1This makes AWV (Audio, Web and Video Conferencing) STOP WORKING.\Zn\n\n\
- AWV web portal, web client, join links and documents are blocked\n\
- AWV audio conferencing stops (SIP / RTP ports are closed)\n\
- Apache restarts once: MiCollab web pages and clients drop for a few seconds\n\n\
Only install this on sites that do NOT use AWV. Take a backup first.\n\
To undo: cd $EB_DIR/$EB_PKG && ./uninstall.sh\n\n\
Install the AWV Endpoint Block now?" 18 "$(dialog_width 84)" 2>/dev/null; then
    clear
    print_info "AWV Endpoint Block not confirmed. Skipping."
    return 2
  fi
  clear

  download_patch "MISA-2026-0012/$EB_PKG.tar.gz"
  [ "$(sha256_of "$PATCH_FILE")" = "$EB_TGZ_SHA256" ] || die "Checksum mismatch for $PATCH_FILE. Not installing."
  print_success "Checksum verified for $PATCH_FILE"
  tar -xzf "$PATCH_FILE" -C "$EB_DIR" || die "Failed to extract $PATCH_FILE to $EB_DIR"
  print_info "Running Mitel's install.sh${flags[*]:+ ${flags[*]}} (from $EB_DIR/$EB_PKG)"
  ( cd "$EB_DIR/$EB_PKG" && ./install.sh "${flags[@]}" </dev/null )
  rc=$?
  if [ "$rc" -ne 0 ]; then
    print_error "Endpoint Block install.sh reported a problem (exit $rc). See /var/log/awc-endpoint-block-patch.log"
    return 3
  fi
  print_success "AWV Endpoint Block installed: AWV is now blocked"
}

# --- Option 12: MiCollab Harden (MISA-2026-0015, KB000129466)
# Mitel's hardening script restricts what untrusted networks can reach to the
# MiCollab Client paths. It needs settings only the technician knows, so
# install_lockdown follows Mitel's "MiCollab-Harden Installation Guide" v3
# (micollab-harden-v3.0 build 4, which replaces micollab-lockdown V1.x / V2.0):
#   section 2  supported versions: 10.3 and later, 10.2.1.205, 9.8.3.203
#   section 4  checklist: the AWV Endpoint Block's verify.sh if it is installed,
#              backup copies, the original Connection Point (cpctl) setting;
#              a missing AWV patch for this version (option 10 / 9 / 7) is
#              shown as a warning. micollab-lockdown need not be removed:
#              micollab-harden installs on top and keeps the stored settings
#   section 5  settings, asked in dialogs: topology, MBG address(es), level,
#              trusted hosts (also on-premises Exchange servers, at level wan
#              too), extra LAN networks. There is no chat option any more
#   section 6  checksum, preview (changes nothing), then install, which ends
#              with the script's own self-test. The first install without
#              micollab-lockdown V2.0 restarts the UC server (up to 5 minutes)
#   section 7  test and status are left to the technician (status can take
#              several minutes)

# External MBG candidates (README 3.2): the [cluster] ip.N nodes in tug.ini,
# without the co-resident MBG (my_ip) and this server's own addresses
ld_mbg_candidates() {
  local own
  [ -r "$TUG_INI" ] || return 0
  own=" 127.0.0.1 $(hostname -I 2>/dev/null) "
  awk -F= '/^\[/ {s=$0} s=="[cluster]" && $1=="my_ip" {print "MY " $2}
           s=="[cluster]" && $1 ~ /^ip\.[0-9]+$/ {print "IP " $2}' "$TUG_INI" |
    awk -v own="$own" '$1=="MY" {my[$2]=1; next} {ip[$2]=1}
                       END {for (i in ip) if (!(i in my) && index(own, " " i " ") == 0) print i}' |
    sort -u | xargs
}

# Top 5 sources of MiCollab Client requests in the Apache log, "IP (count)".
# Behind an MBG the top one should be the external MBG's LAN address.
ld_top_sources() {
  tail -n 20000 "$ACCESS_LOG" 2>/dev/null | awk '$0 ~ /\/ucs\// {print $2}' |
    sort | uniq -c | sort -rn | head -n 5 | awk '{printf "%s (%s)  ", $2, $1}'
}

# A dialog that returns an answer (menu / inputbox): prints it, fails on Cancel
ld_ask() { run_dialog "$@" 3>&1 1>&2 2>&3 3>&-; }
ld_cancelled() {
  clear
  print_info "MiCollab Harden cancelled. Nothing was changed."
}

# The AWV patch option for this MiCollab version (MISA-2026-0012 / -0006)
ld_awv_patch_opt() {
  case "$1" in
    10.3.0.18)  echo 10 ;;
    10.2.1.205) echo 9 ;;
    9.8.3.203)  echo 7 ;;
  esac
}

# Returns 0 = installed, 1 = wrong version, 2 = cancelled, 3 = failed
install_lockdown() {
  local w dir out eb_note awv_note="" up_note="" hf_note="" restart bdir cpctl mode topo level
  local mbg="" allow trusted cands top ts log rc def f a shown popt ver oldver
  local -a args
  w=$(dialog_width 78)
  dir="$LD_DIR/$LD_PKG"

  # --- Guide section 2: supported versions
  if ! ld_supported "$MasVersion"; then
    print_error "MiCollab Harden $LD_VERSION supports MiCollab 10.3 and later, 10.2.1.205 and 9.8.3.203 (this server: $MasVersion). Upgrade first. Skipping."
    return 1
  fi
  case "$MasVersion" in
    10.2.1.205|9.8.3.203)
      print_info "MiCollab $MasVersion has reached end of support: Mitel offers the hardening script there only as a temporary measure. Plan the upgrade to 10.3 HF1 ($LD_HF1) or later." ;;
  esac
  # Builds before 10.3 HF1: MiVB Business Console through the MBG, "Forgot
  # password" and the mobile log upload stay LAN only (guide section 8)
  if version_lt "$MasVersion" "$LD_HF1"; then
    hf_note="\nBefore 10.3 HF1 ($LD_HF1): MiVB Business Console through the MBG, \"Forgot password\" and mobile log upload work from the LAN only. Mitel advises upgrading to 10.3 HF1."
    print_info "MiCollab $MasVersion is older than 10.3 HF1 ($LD_HF1): Mitel advises upgrading. Until then MiVB Business Console through the MBG, \"Forgot password\" and mobile log upload work from the LAN only."
  fi
  # The AWV patch for this version should be in place as well
  popt=$(ld_awv_patch_opt "$MasVersion")
  if [ -n "$popt" ]; then
    check_rpm "$popt"
    case $? in
      0|3) print_success "AWV patch for $MasVersion (option $popt) is installed" ;;
      *)   print_error "The AWV patch for $MasVersion (option $popt) is not installed. Install it as well: the hardening script does not fix the vulnerabilities."
           awv_note="\n\Zb\Z1AWV patch (option $popt) is NOT installed: install it as well.\Zn" ;;
    esac
  fi

  # What is installed now decides the restart (guide section 4)
  restart="The first install restarts the UC server once: all MiCollab Client sessions reconnect, and it can take up to 5 minutes."
  if [ -n "$(ld_db Level)" ]; then
    ver=$(ld_db Version)
    restart="micollab-harden is installed: only the WSP filter proxy restarts (MiCollab Clients reconnect)."
    if [ -z "$ver" ] || version_lt "$ver" "$LD_VERSION" || [ "$(ld_db Build)" != "$LD_BUILD" ]; then
      up_note="\nmicollab-harden ${ver:-?} build $(ld_db Build) is installed: $LD_VERSION build $LD_BUILD replaces it. The stored settings are offered below."
    fi
  elif [ -n "$(ld_old_db Level)" ]; then
    oldver=$(ld_old_db Version)
    up_note="\nmicollab-lockdown V${oldver:-1.x} is installed: micollab-harden installs on top (no need to remove it). The stored settings are offered below."
    [ "$oldver" = 2.0 ] && restart="micollab-lockdown V2.0 is installed: only the WSP filter proxy restarts (MiCollab Clients reconnect)."
    if [ "$(ld_old_db ChatMode)" = total ]; then
      restart="micollab-lockdown used --chat total: native text chat is switched back on, which restarts the UC server (up to 5 minutes)."
    fi
  fi

  # Guide section 4: the AWV Endpoint Block (option 11) goes before the
  # hardening script, and its verify.sh must PASS. At level all a hardening
  # script that is already installed makes verify.sh fail its non-AWV lines,
  # so only warn on a re-run.
  if check_endpoint_block; then
    if [ -x "$EB_DIR/$EB_PKG/verify.sh" ]; then
      print_info "Running the AWV Endpoint Block's verify.sh (it must end with PASS)"
      out=$(cd "$EB_DIR/$EB_PKG" && ./verify.sh </dev/null 2>&1)
      printf '%s\n' "$out" | tail -n 3 | sed 's/^/    | /'
      if grep -q 'verify: PASS' <<< "$out"; then
        eb_note="AWV Endpoint Block (option 11): installed, verify.sh PASS."
      elif [ -n "$(ld_setting Level)" ]; then
        eb_note="AWV Endpoint Block (option 11): installed; verify.sh did not PASS (expected at level all)."
      else
        print_error "The AWV Endpoint Block's verify.sh did not PASS. Fix it before installing the hardening script. Skipping."
        return 3
      fi
    else
      eb_note="AWV Endpoint Block (option 11): installed; run its verify.sh by hand, it must PASS."
    fi
  elif version_lt "$MasVersion" "$LD_HF1"; then
    eb_note="AWV Endpoint Block (option 11): NOT installed. If the customer does not use AWV at all, cancel and install option 11 first."
  else
    eb_note="AWV Endpoint Block (option 11): not installed. On 10.3 HF1 and later AWV is disabled by default."
  fi

  # Backup copies and the original Connection Point setting (guide section 4, step 4)
  bdir="$LD_DIR/harden-prep-$(date +%Y%m%d-%H%M%S)"
  mkdir -p "$bdir" || die "Failed to create $bdir"
  for f in "$HTTPD_CONF" "$MASQ" "$DB_CONFIG_FILE"; do
    cp -a "$f" "$bdir/" 2>/dev/null || print_error "Could not back up $f"
  done
  cpctl=$("$DB_CMD" configuration getprop cpctl access 2>/dev/null)
  {
    echo "cpctl access before micollab-harden: ${cpctl:-unset}"
    [ -f "$EB_CPCTL_ORIG" ] && echo "original value saved by the AWV Endpoint Block: $(cat "$EB_CPCTL_ORIG")"
    echo "Needed if both the AWV Endpoint Block and micollab-harden are removed (guide section 9)."
  } > "$bdir/cpctl-access.txt"
  print_success "Backup copies and the cpctl setting saved in $bdir (take a VM snapshot as well)"

  # The package (guide section 6, steps 1-3): zip checksum (download_patch),
  # the script's checksum from the guide, executable, LF line endings
  download_patch "MISA-2026-0015/$LD_ZIP"
  unzip -o -q "$PATCH_FILE" -d "$LD_DIR" || die "Failed to extract $PATCH_FILE to $LD_DIR"
  [ "$(sha256_of "$dir/$LD_SCRIPT")" = "$LD_SCRIPT_SHA256" ] || die "Checksum mismatch for $LD_SCRIPT (it must match Mitel's build $LD_BUILD). Not installing."
  chmod 755 "$dir/$LD_SCRIPT" || die "Failed to make $LD_SCRIPT executable"
  grep -q $'\r' "$dir/$LD_SCRIPT" && die "$LD_SCRIPT has Windows line endings. Not installing."
  print_success "$LD_SCRIPT build $LD_BUILD checked and extracted to $dir"

  # --- Guide section 5: settings. A re-run (or an upgrade from
  # micollab-lockdown) offers the stored values.
  mode=$("$DB_CMD" configuration get SystemMode 2>/dev/null)
  def=$(ld_setting Topology)
  if [ -z "$def" ]; then
    case "$mode" in servergateway*) def=gateway ;; *) def=mbg ;; esac
  fi
  topo=$(ld_ask --title " MiCollab Harden 1/4: topology " --default-item "$def" --menu \
"How does Internet traffic reach this server? (guide section 5)\n\n\
SystemMode is ${mode:-unknown}. That is only a hint: choose mbg whenever Internet \
traffic comes through an external MBG (Web Proxy).\n\n$eb_note$awv_note$up_note$hf_note" 23 "$w" 2 \
    gateway "MiCollab has its own WAN interface (server-gateway)" \
    mbg     "Internet traffic arrives through an external MBG") || { ld_cancelled; return 2; }

  if [ "$topo" = mbg ]; then
    cands=$(ld_mbg_candidates); top=$(ld_top_sources)
    mbg=$(ld_setting MbgHosts); [ -z "$mbg" ] && mbg="$cands"
    while :; do
      mbg=$(ld_ask --title " MiCollab Harden 2/4: external MBG address(es) " --inputbox \
"LAN-side address of EVERY external MBG that forwards Internet traffic to this server: \
all cluster nodes and every separate MBG, separated by spaces. The list replaces the stored one. \
Not the WAN address, and not the MBG inside MiCollab.\n\n\
MBG cluster nodes (tug.ini): ${cands:-none found}\n\
Top MiCollab Client sources: ${top:-none found}\n\
Behind an MBG the top source should be the MBG." 17 "$w" "$mbg") || { ld_cancelled; return 2; }
      mbg=$(echo $mbg | tr ',' ' ' | xargs)
      [ -n "$mbg" ] && break
    done
  fi

  def=$(ld_setting Level); [ -z "$def" ] && def=wan
  level=$(ld_ask --title " MiCollab Harden 3/4: level " --default-item "$def" --menu \
"Who keeps full access? (guide section 5)" 11 "$w" 2 \
    wan "Internet: MiCollab Client only. LAN: unchanged (recommended)" \
    all "LAN restricted too: only trusted hosts keep full access") || { ld_cancelled; return 2; }

  trusted=$(ld_setting Trusted)
  if [ "$level" = all ]; then
    while :; do
      trusted=$(ld_ask --title " MiCollab Harden 3/4: trusted hosts " --inputbox \
"Hosts that keep full access at level all, separated by spaces: admin workstations, \
MiVB / MX-ONE call servers, peer MiCollab nodes, integration servers, and on-premises \
Exchange servers. \"local\" = all MSL local networks. They must connect directly, not \
through the MBG, and should have fixed addresses.\n\n\
Anyone not listed loses Server Manager." 15 "$w" "$trusted") || { ld_cancelled; return 2; }
      trusted=$(echo $trusted | tr ',' ' ' | xargs)
      [ -n "$trusted" ] && break
    done
  else
    # At level wan too, only --trusted hosts may send Exchange EWS push
    # notifications (on-premises calendar presence; Office 365 is not affected)
    trusted=$(ld_ask --title " MiCollab Harden 3/4: on-premises Exchange (optional) " --inputbox \
"On-premises Exchange server(s) used for calendar presence, separated by spaces. \
Without them calendar presence stops updating. Leave empty for Office 365 or no \
Exchange integration.\n\n\
At level wan these hosts get no other extra access." 13 "$w" "$trusted") || { ld_cancelled; return 2; }
    trusted=$(echo $trusted | tr ',' ' ' | xargs)
  fi

  allow=$(ld_ask --title " MiCollab Harden 4/4: extra LAN networks (optional) " --inputbox \
"VPN pools or other networks that are NOT MSL local networks but should be treated \
as LAN for web access, e.g. 172.16.50.0/24. Leave empty if there are none.\n\n\
For full access, add the pool as an MSL local network instead." 13 "$w" \
    "$(ld_setting AllowFrom)") || { ld_cancelled; return 2; }
  allow=$(echo $allow | tr ',' ' ' | xargs)

  # The list options replace the stored values, so give all three every time:
  # an emptied answer then clears the stored list as well
  args=(--topology "$topo" --level "$level" --mbg "$mbg" --trusted "$trusted" --allow "$allow")
  shown=""                              # the options as you would type them
  for a in "${args[@]}"; do
    if [ -z "$a" ]; then a='""'; elif [[ "$a" == *" "* ]]; then a="\"$a\""; fi
    shown+="$a "
  done
  shown="${shown% }"
  clear

  # --- Guide section 6 step 5: preview, which changes nothing
  ts=$(date +%Y%m%d-%H%M%S)
  log="$dir/preview-$ts.txt"
  print_info "Running: $LD_SCRIPT preview $shown"
  ( cd "$dir" && ./"$LD_SCRIPT" preview "${args[@]}" ) >"$log" 2>&1 </dev/null
  rc=$?
  if [ "$rc" -ne 0 ]; then
    cat "$log"
    print_error "The micollab-harden preview stopped (exit $rc). Nothing was changed. Output saved in $log"
    return 3
  fi
  run_dialog --title " micollab-harden preview - nothing has been changed " --textbox "$log" \
    $((TERM_ROWS - 3)) "$(dialog_width 120)" 2>/dev/null
  if ! run_dialog --title " Install MiCollab Harden? " --defaultno --yesno \
"Settings: $shown\n\n\
In the preview, check: MiCollab (MAS) says (supported); Topology, Level, MBG proxy, Chat, \
Firewall, Visual voicemail, MiVB Console SOAP and Forgot pw/feedback are right; no warning \
that an MBG or LAN address is missing from --mbg.\n\n\
\Zb\Z1$restart Do not press Ctrl+C.\Zn \
Apache and the firewall reload. From the Internet only MiCollab Client keeps working \
(no Server Manager, AWV web, NuPoint web portal).\n\n\
Install now?" 21 "$w" 2>/dev/null; then
    clear
    print_info "MiCollab Harden not confirmed. Nothing was changed (preview saved in $log)."
    return 2
  fi
  clear

  # --- Guide section 6 step 6: install (ends with the script's own self-test;
  # on an error it restores the previous configuration)
  log="$dir/install-$ts.log"
  print_info "Running: $LD_SCRIPT install $shown"
  print_info "$restart Do not press Ctrl+C."
  ( cd "$dir" && ./"$LD_SCRIPT" install "${args[@]}" ) </dev/null 2>&1 | tee "$log"
  rc=${PIPESTATUS[0]}
  if [ "$rc" -ne 0 ]; then
    print_error "micollab-harden install or its self-test reported a problem (exit $rc); it restores the previous configuration. Output saved in $log - raise a ticket with Mitel."
    return 3
  fi
  print_success "MiCollab Harden $LD_VERSION installed (output saved in $log)"
  # Guide section 7
  print_info "In a few minutes, when the services have started: cd $dir && ./$LD_SCRIPT test   (every line must say ok; NO ANSWER = still starting, run it again)"
  print_info "Then: ./$LD_SCRIPT status   (takes several minutes; the first run records known findings - run it twice)"
  [ "$topo" = mbg ] && print_info "On each external MBG: Remote proxy for this server - Associated Apps MiCollab Client, Deployment Unit and MiCollab Unified Messaging only, no remote admin access, no AWV listen port. Then run the check that test prints, from each MBG."
  print_info "From a PC on the Internet: /server-manager/ must return 403 (404 through an MBG), and only TCP 36008 may be open. From the LAN: TCP 9090, 8890 and 5106 must be closed."
  print_info "Remove: cd $dir && ./$LD_SCRIPT uninstall   (also removes micollab-lockdown; restarts the UC server)"
}

# --- Option 13: Disable AWV services (MISA-2026-0012 mitigation)
# Mitel's "Stop AWV services" (Server Manager) does not survive a reboot. This
# sets each AWV service to "disabled" in the configuration db, so e-smith-service
# skips it at boot, stops it (same order as the AWV admin page's Stop All), and
# refreshes the firewall (remoteaccess-update), which closes cpctl's TCP 4443.
# Writes AWV_ENABLE_SCRIPT first, so AWV can be turned back on.
# Returns 0 = done, 1 = no AWV services, 2 = not confirmed, 3 = failed,
# 4 = not required (10.3 HF1 and later disable AWV by default)
install_awv_disable() {
  local svc stop_list start_list links wss failed="" line

  if awv_off_by_default; then
    print_info "Option 13 is not required on MiCollab 10.3 HF1 ($LD_HF1) and later (this server: $MasVersion): AWV is disabled by default. Skipping."
    return 4
  fi
  if [ ! -x "$SVC_CMD" ] || ! awv_present; then
    print_error "No AWV services found on this server (or $SVC_CMD is missing). Skipping."
    return 1
  fi
  stop_list="$AWV_STOP_ORDER $(awv_extra_services)"
  start_list="$AWV_START_ORDER $(awv_extra_services)"

  # Before: which AWV services start at boot, and whether awcwss is running
  links=$(ls -1 "$RC7_DIR" 2>/dev/null | grep -Ei 'awc|eocp|tns|ths|mcud|ivrd|cdr_buf|cpctl|muxer|sipcfg|sipserv' | xargs)
  wss="not running"; awv_svc_running awcwss && wss="running"

  if ! run_dialog --title " Disable AWV - STOPS AWV CONFERENCING " --defaultno --yesno \
"\Zb\Z1This stops AWV (Audio, Web and Video Conferencing) and keeps it off after a reboot.\Zn\n\n\
- Every active audio, web and video conference is dropped\n\
- Each AWV service is set to disabled and stopped:\n\
  ${stop_list% }\n\
- The firewall is refreshed: cpctl's TCP 4443 closes\n\
- AWV patches can still be installed; their AWV restart is skipped while AWV is off\n\n\
Now: boot links in rc7.d: ${links:-none}\n\
     awcwss: $wss\n\n\
This does not block the /awcuser/ web paths Apache serves: keep option 11 or 10.\n\
To undo: $AWV_ENABLE_SCRIPT\n\n\
Disable AWV now?" 22 "$(dialog_width 90)" 2>/dev/null; then
    clear
    print_info "Disable AWV not confirmed. Skipping."
    return 2
  fi
  clear

  # The way back, written before anything changes
  {
    echo "#!/bin/bash"
    echo "# Written by the MiCollab Patch Installer (option 13) on $(date '+%Y-%m-%d %H:%M')."
    echo "# Turns the AWV services back on (start order of the AWV installer) and"
    echo "# refreshes the firewall. Delete this file afterwards."
    echo "for s in ${start_list% }; do"
    echo "  $DB_CMD configuration setprop \$s status enabled"
    echo "  $SVC_CMD \$s start"
    echo "done"
    echo "$SIGNAL_EVENT remoteaccess-update"
  } > "$AWV_ENABLE_SCRIPT" && chmod 750 "$AWV_ENABLE_SCRIPT" \
    || print_error "Could not write $AWV_ENABLE_SCRIPT (to undo, set each service back to enabled and start it)"

  print_info "Disabling and stopping the AWV services (active conferences are dropped)"
  for svc in $stop_list; do
    "$DB_CMD" configuration setprop "$svc" status disabled || failed+=" $svc(setprop)"
    "$SVC_CMD" "$svc" stop </dev/null || print_info "$svc: stop reported an error (it may not have been running)"
  done
  print_info "Refreshing the firewall (signal-event remoteaccess-update)"
  "$SIGNAL_EVENT" remoteaccess-update </dev/null || failed+=" remoteaccess-update"

  # After: the same check as by hand
  for svc in $stop_list; do
    line=$("$SVC_CMD" "$svc" status 2>&1 </dev/null | tail -n 1)
    printf '  %-15s %-9s %s\n' "$svc" "$(awv_svc_status "$svc")" "$line"
  done
  awv_svc_running awcwss && print_error "awcwss (Java) is still running"
  if iptables -S 2>/dev/null | grep -q -- '--dport 4443'; then
    print_info "A firewall rule for TCP 4443 is still present: iptables -S | grep 4443"
  fi

  if [ -n "$failed" ]; then
    print_error "Disable AWV: these steps failed:$failed"
    return 3
  fi
  print_success "AWV services disabled. They stay off after a reboot; check again after the next one."
  print_info "Check from the Internet that https://<server>/awcuser/cgi-bin/ is blocked (option 11 or the patch does that)"
  print_info "To turn AWV back on: $AWV_ENABLE_SCRIPT"
}

# After installing, run the same check again to confirm the patch is in place
verify_option() {
  run_check "$1"
  case $? in
    0|3) print_success "Verified: option $1 is installed${CHECK_WHEN:+ ($(norm_date "$CHECK_WHEN"))}"
         RUN_RESULT[$1]="Installed" ;;
    *)   print_error "Verification FAILED for option $1 - ${CHECK_MISSING:-patch not detected}"
         RUN_RESULT[$1]="Failed"
         VERIFY_FAILED="$VERIFY_FAILED $1" ;;
  esac
}

# Install one option: check again first (an earlier choice may have applied the
# same files), install, then verify. Sets RUN_RESULT[opt].
install_option() {
  local opt=$1
  run_check "$opt"
  local rc=$?
  # --force: install the AWV Endpoint Block again even if it is there
  if [ "$opt" = 11 ] && [ "$FORCE_EB" = 1 ] && [ "$rc" = 0 ]; then
    print_info "Option 11 is already installed; installing it again because of --force"
    rc=1
  fi
  case $rc in
    0) print_info "Option $opt is already installed. Skipping."
       RUN_RESULT[$opt]="Skipped (already installed)"; return ;;
    3) print_info "Option $opt: a newer version ($CHECK_NEWER) is already installed. Skipping, so it isn't downgraded."
       RUN_RESULT[$opt]="Skipped (newer installed)"; return ;;
  esac

  print_info "=== Option $opt: ${OPT_FIXES[$opt]} ==="
  case "$opt" in
    1)        install_cve_41713 ;;
    2|4|6)    install_cve_41714 "$opt" ;;
    5|7|9|10) install_rpm_option "$opt" ;;
    3|8)      install_cs_patch "$opt" || { RUN_RESULT[$opt]="Skipped (wrong version)"; return; } ;;
    11)       install_endpoint_block
              case $? in
                1) RUN_RESULT[11]="Skipped (wrong version)"; return ;;
                2) RUN_RESULT[11]="Skipped (not confirmed)"; return ;;
                3) RUN_RESULT[11]="Failed"; VERIFY_FAILED="$VERIFY_FAILED 11"; return ;;
              esac ;;
    12)       install_lockdown
              case $? in
                1) RUN_RESULT[12]="Skipped (wrong version)"; return ;;
                2) RUN_RESULT[12]="Skipped (not confirmed)"; return ;;
                3) RUN_RESULT[12]="Failed"; VERIFY_FAILED="$VERIFY_FAILED 12"; return ;;
              esac ;;
    13)       install_awv_disable
              case $? in
                1) RUN_RESULT[13]="Skipped (no AWV services)"; return ;;
                4) RUN_RESULT[13]="Skipped (not required)"; return ;;
                2) RUN_RESULT[13]="Skipped (not confirmed)"; return ;;
                3) RUN_RESULT[13]="Failed"; VERIFY_FAILED="$VERIFY_FAILED 13"; return ;;
              esac ;;
    *)        print_error "Invalid choice $opt. Skipping."
              RUN_RESULT[$opt]="Skipped (invalid)"; return ;;
  esac
  verify_option "$opt"
}

# ============================================================================
# 7. Service restarts
# ============================================================================
# AWV conferencing services, controlled through the MSL service wrapper (the
# same one the AWV admin page's Start/Stop uses). Stop order matches the admin
# page's "Stop All" (watchdog first); start order matches the AWV installer
# (watchdog last).
AWV_STOP_ORDER="tnsdvr-monitor ths mcud ivrd cdr_buffer eocpctl tnsd tnsdvr cpctl muxerd awcwss"
AWV_START_ORDER="mcud cdr_buffer ivrd ths tnsd tnsdvr muxerd eocpctl cpctl awcwss tnsdvr-monitor"

# Stop then start the AWV services. This drops every active conference.
restart_awv_services() {
  local stop_list="$AWV_STOP_ORDER" start_list="$AWV_START_ORDER" failed="" svc switch_name

  if [ ! -x "$SVC_CMD" ]; then
    print_error "$SVC_CMD not found - stop/start the AWV services in Server Manager manually"
    return 1
  fi

  # Option 13 keeps AWV off: don't start it again. The patch takes effect
  # when AWV is turned back on ($AWV_ENABLE_SCRIPT).
  if check_awv_disabled; then
    print_info "AWV restart skipped: the AWV services are disabled (option 13). The patch applies when AWV is turned back on."
    return 0
  fi

  # Mitel 5000 / Axxess integrations also run sipcfgmgr and sipserver
  # (stopped last, started last)
  switch_name=$("$DB_CMD" awcconf get SWITCH_NAME 2>/dev/null)
  case "${switch_name,,}" in
    *5000*|*axxess*)
      print_info "Switch type '$switch_name' detected - including sipcfgmgr and sipserver"
      stop_list="$stop_list sipcfgmgr sipserver"
      start_list="$start_list sipcfgmgr sipserver"
      ;;
  esac

  print_info "Stopping AWV services (active conferences will be dropped)"
  for svc in $stop_list; do
    "$SVC_CMD" "$svc" stop </dev/null || failed="$failed $svc(stop)"
  done
  print_info "Starting AWV services"
  for svc in $start_list; do
    "$SVC_CMD" "$svc" start </dev/null || failed="$failed $svc(start)"
  done

  if [ -n "$failed" ]; then
    print_error "Some AWV service commands reported errors:$failed"
    print_error "Check the services in Server Manager (Applications > Audio, Web and Video Conferencing)"
    return 1
  fi
  print_success "AWV services restarted"
}

# Restart what the installed patches need, once each
restart_services() {
  if [ "$AWV_RESTART_NEEDED" = 1 ]; then
    restart_awv_services || { RESTART_FAILED=1; AWV_SVC_FAILED=1; }
  elif in_list 7 "$CHOICES" || in_list 9 "$CHOICES" || in_list 10 "$CHOICES"; then
    print_info "AWV restart skipped: the selected AWV patch was already installed, so nothing changed"
  fi

  # CVE-2025-52914 (Mitel: no user impact restarting this service)
  if [ "$TOMCAT_RESTART_NEEDED" = 1 ]; then
    print_info "Restarting tomcat"
    if service tomcat restart </dev/null; then
      print_success "tomcat restarted"
    else
      print_error "tomcat restart failed - run: service tomcat restart"
      RESTART_FAILED=1
    fi
  fi

  # Not done automatically: Mitel says to reboot when convenient to the customer
  if [ "$REBOOT_NEEDED" = 1 ]; then
    print_info "CVE-2024-47223 (MISA-2024-0028, option 5) needs a reboot to take effect. Reboot the MiCollab server when convenient."
  fi
}

# ============================================================================
# 8. Menu
# ============================================================================
DIALOG_THEME=""
DIALOG_OPTS=()

# Blue screen with a black dialog box, so the red / green / yellow items stay
# readable. Written to a temp file and passed via DIALOGRC; the server's own
# dialog settings are not changed. Only settings that old dialog versions
# (CentOS 6) understand are used: an unknown name stops dialog.
write_dialog_theme() {
  DIALOG_THEME=$(mktemp /tmp/micollab-dialogrc.XXXXXX) || return
  cat > "$DIALOG_THEME" <<'EOF'
use_shadow = ON
use_colors = ON
screen_color = (WHITE,BLUE,ON)
shadow_color = (BLACK,BLACK,ON)
dialog_color = (WHITE,BLACK,OFF)
title_color = (YELLOW,BLACK,ON)
border_color = (CYAN,BLACK,ON)
button_active_color = (WHITE,BLUE,ON)
button_inactive_color = (WHITE,BLACK,OFF)
button_key_active_color = (YELLOW,BLUE,ON)
button_key_inactive_color = (YELLOW,BLACK,ON)
button_label_active_color = (WHITE,BLUE,ON)
button_label_inactive_color = (WHITE,BLACK,ON)
inputbox_color = (WHITE,BLACK,OFF)
inputbox_border_color = (CYAN,BLACK,ON)
searchbox_color = (WHITE,BLACK,OFF)
searchbox_title_color = (YELLOW,BLACK,ON)
searchbox_border_color = (CYAN,BLACK,ON)
position_indicator_color = (YELLOW,BLACK,ON)
menubox_color = (WHITE,BLACK,OFF)
menubox_border_color = (CYAN,BLACK,ON)
item_color = (WHITE,BLACK,OFF)
item_selected_color = (WHITE,BLUE,ON)
tag_color = (CYAN,BLACK,ON)
tag_selected_color = (YELLOW,BLUE,ON)
tag_key_color = (CYAN,BLACK,ON)
tag_key_selected_color = (YELLOW,BLUE,ON)
check_color = (WHITE,BLACK,ON)
check_selected_color = (YELLOW,BLUE,ON)
uarrow_color = (YELLOW,BLACK,ON)
darrow_color = (YELLOW,BLACK,ON)
EOF
}

# Box-drawing lines. dialog/ncurses normally draws them with the VT100
# line-drawing character set, which PuTTY ignores in UTF-8 mode, so the borders
# show as "lqqqk" / "x". In a UTF-8 locale, NCURSES_NO_UTF8_ACS=1 makes ncurses
# send real Unicode box characters instead; otherwise plain ASCII (+-|) is used.
# Override with MENU_LINES=unicode|ascii|acs.
setup_line_drawing() {
  local mode="${MENU_LINES:-auto}" charmap
  if [ "$mode" = auto ]; then
    charmap=$(locale charmap 2>/dev/null)
    if [ "$charmap" = "UTF-8" ]; then mode=unicode; else mode=ascii; fi
  fi
  case "$mode" in
    unicode) export NCURSES_NO_UTF8_ACS=1 ;;
    ascii)
      if dialog --help 2>&1 | grep -q -- '--ascii-lines'; then
        DIALOG_OPTS+=(--ascii-lines)
      else
        export NCURSES_NO_UTF8_ACS=1   # old dialog: best effort
      fi ;;
    acs) ;;                             # ncurses default
  esac
}

# Terminal size (TERM_ROWS x TERM_COLS), defaulting to 24 x 80
get_term_size() {
  local size
  size=$( { stty size </dev/tty; } 2>/dev/null)
  TERM_ROWS=${size% *}; TERM_COLS=${size#* }
  [[ "$TERM_ROWS" =~ ^[0-9]+$ ]] || TERM_ROWS=$(tput lines 2>/dev/null)
  [[ "$TERM_COLS" =~ ^[0-9]+$ ]] || TERM_COLS=$(tput cols 2>/dev/null)
  [[ "$TERM_ROWS" =~ ^[0-9]+$ ]] && [ "$TERM_ROWS" -ge 10 ] || TERM_ROWS=24
  [[ "$TERM_COLS" =~ ^[0-9]+$ ]] && [ "$TERM_COLS" -ge 40 ] || TERM_COLS=80
}

# A dialog width: $1 wanted, at most the terminal width less a margin
dialog_width() {
  local w=$1 max=$((TERM_COLS - 4))
  [ "$w" -gt "$max" ] && w=$max
  echo "$w"
}

# dialog with the theme, line drawing and colour settings
run_dialog() {
  local keys=/dev/stdin
  have_tty && keys=/dev/tty       # keys from the terminal, not the piped script
  DIALOGRC="$DIALOG_THEME" dialog --colors --no-collapse "${DIALOG_OPTS[@]}" \
    --backtitle "MiCollab Patch Installer v$SCRIPT_VERSION  |  $(hostname 2>/dev/null)  |  MiCollab $MasVersion" \
    "$@" <"$keys"
}

# Rows a line of dialog text takes in a box $2 columns wide (\Z codes don't count)
text_rows() {
  local plain inner=$(( $2 - 4 ))
  plain=$(printf '%s' "$1" | sed 's/\\Z.//g')
  echo $(( (${#plain} + inner - 1) / inner ))
}

# Show the checklist and set CHOICES to the ticked options
choose_options() {
  local opt colour state label longest=0 width height list_h text_lines=0 l
  local status_w=0 ver_w=0
  local -a items text

  for opt in $ALL_OPTIONS; do
    [ "${#MENU_STATUS[$opt]}" -gt "$status_w" ] && status_w=${#MENU_STATUS[$opt]}
    [ "${#OPT_VERSIONS[$opt]}" -gt "$ver_w" ] && ver_w=${#OPT_VERSIONS[$opt]}
  done

  # One row per option: status | versions | fixes (+ warning). The important
  # parts come first, so a narrow terminal only cuts off the end of the line.
  for opt in $ALL_OPTIONS; do
    printf -v label "%-${status_w}s  %-${ver_w}s  %s%s" "${MENU_STATUS[$opt]}" "${OPT_VERSIONS[$opt]}" \
      "${OPT_FIXES[$opt]}" "${OPT_WARN[$opt]:+  ${OPT_WARN[$opt]}}"
    [ "${#label}" -gt "$longest" ] && longest=${#label}

    # \Zb bold (bright), \Z1 red, \Z2 green, \Z3 yellow, \Zn reset
    case "${STATE[$opt]}" in
      installed|newer)       colour='\Zb\Z2' ;;   # green
      incomplete|recommended) colour='\Zb\Z1' ;;  # red
      optional)              colour='\Zb\Z6' ;;   # cyan
      *)                     colour='\Zb\Z3' ;;   # yellow
    esac
    state=off; in_list "$opt" "$PRESELECTED" && state=on
    items+=("$opt" "${colour}${label}\\Zn" "$state")
  done

  text=(
    "Space = tick / untick     Enter = install the ticked options"
    "\Zb\Z1Red\Zn = recommended / incomplete   \Zb\Z2Green\Zn = installed   \Zb\Z3Yellow\Zn = not required   \Zb\Z6Cyan\Zn = optional"
  )
  [ "$UPGRADE_WARNING" = 1 ] && \
    text+=("\Zb\Zr\Z1 UPGRADE REQUIRED - MISA-2026-0005 (9.8.3.203 / 10.2.1.205 or later) \Zn")

  # Fit the terminal: wide enough for the longest row if possible; high enough
  # for the list (one row per option) + text + borders and buttons (7 rows),
  # less 3 rows for the back title and shadow. The list scrolls if the
  # terminal is short.
  width=$(dialog_width $((longest + 14)))
  for l in "${text[@]}"; do text_lines=$((text_lines + $(text_rows "$l" "$width"))); done
  height=$(( $(wc -w <<< "$ALL_OPTIONS") + text_lines + 7 ))
  [ "$height" -gt $((TERM_ROWS - 3)) ] && height=$((TERM_ROWS - 3))
  list_h=$((height - text_lines - 7))
  [ "$list_h" -lt 3 ] && list_h=3

  printf -v l '%s\\n' "${text[@]}"     # dialog turns "\n" into a line break
  CHOICES=$(run_dialog --title " Patch Selector v$SCRIPT_VERSION - MiCollab $MasVersion " \
    --checklist "${l%\\n}" "$height" "$width" "$list_h" "${items[@]}" 3>&1 1>&2 2>&3 3>&-)
  clear
  CHOICES="${CHOICES//\"/}"   # some dialog versions quote each tag
}

# ============================================================================
# 9. Status report
#
# Printed when the script finishes, also after an error exit or when nothing
# was selected. A plain-text table, one row for every option, columns separated
# by " | " so it splits cleanly into spreadsheet columns.
# ============================================================================
declare -A RUN_RESULT
CURRENT_CHOICE=""

print_report() {
  local opt status when notes run i w line sep=""
  local -a rows widths cols
  local ncol=7 last=6

  # Exited part-way through an install (download or patcher error)
  if [ -n "$CURRENT_CHOICE" ] && [ -z "${RUN_RESULT[$CURRENT_CHOICE]}" ]; then
    RUN_RESULT[$CURRENT_CHOICE]="Failed"
  fi

  # Rows are tab-separated here, then padded to column widths below
  rows=("Option"$'\t'"MiCollab version"$'\t'"Fixes"$'\t'"Status"$'\t'"Installed on"$'\t'"This run"$'\t'"Notes")
  for opt in $ALL_OPTIONS; do
    run_check "$opt"
    case $? in
      0) status="Installed" ;;
      3) status="Newer version installed" ;;
      2) if [ "$opt" != 11 ] && not_affected "$opt"; then status="Not required"; else status="Incomplete"; fi ;;
      *) if in_list "$opt" "$RECOMMENDED"; then status="Not installed"; else status="Not required"; fi ;;
    esac

    when=""
    case "$status" in Installed|Incomplete) [ -n "$CHECK_WHEN" ] && when=$(norm_date "$CHECK_WHEN") ;; esac

    notes=""
    case "$status" in
      Incomplete)                notes="Missing: $CHECK_MISSING" ;;
      "Newer version installed") notes="${RPM_NAME[$opt]}-$CHECK_NEWER" ;;
      "Not installed")           notes="Recommended for $MasVersion" ;;
    esac
    # Option 11 is an optional mitigation, not a patch
    if [ "$opt" = 11 ]; then
      case "$status" in
        Installed) notes="AWV is blocked (uninstall: $EB_DIR/$EB_PKG/uninstall.sh)" ;;
        "Not required")
          if [[ "$MasVersion" == 10.[23].* ]]; then
            status="Not installed"; notes="Optional: only for sites that do not use AWV"
          fi ;;
      esac
    fi
    # Option 12 is an optional mitigation too (10.3+, 10.2.1.205, 9.8.3.203)
    if [ "$opt" = 12 ]; then
      case "$status" in
        Installed|"Newer version installed")
          notes="$LD_SETTINGS (test / status / uninstall: $LD_DIR/$LD_PKG/$LD_SCRIPT)" ;;
        "Not required")
          if ld_supported "$MasVersion"; then
            status="Not installed"; notes="Optional: Mitel advises it for servers reachable from the Internet"
          else
            notes="Needs 10.3 or later, 10.2.1.205 or 9.8.3.203: upgrade, then install"
          fi ;;
      esac
    fi
    # Option 13 is an optional mitigation too (any server with AWV, before
    # 10.3 HF1, which disables AWV by default)
    if [ "$opt" = 13 ]; then
      case "$status" in
        Installed) notes="AWV services disabled, also after a reboot (turn back on: $AWV_ENABLE_SCRIPT)" ;;
        "Not required")
          if awv_off_by_default; then
            notes="Not required on 10.3 HF1 ($LD_HF1) and later: AWV is disabled by default"
          elif awv_present; then
            status="Not installed"; notes="Optional: only for sites that do not use AWV"
          fi ;;
      esac
    fi
    if [ "$opt" = 5 ] && [ "${RUN_RESULT[5]}" = "Installed" ]; then
      notes="${notes:+$notes; }Reboot required"
    fi
    if in_list "$opt" "7 9 10" && [ "${RUN_RESULT[$opt]}" = "Installed" ] && [ "$AWV_SVC_FAILED" = 1 ]; then
      notes="${notes:+$notes; }Check AWV services restarted"
    fi

    run="${RUN_RESULT[$opt]}"
    if [ -z "$run" ]; then
      if in_list "$opt" "$CHOICES"; then run="Not run"; else run="Not selected"; fi
    fi

    # Empty cells are "-" (read -a with a tab IFS would collapse them)
    rows+=("$opt"$'\t'"${OPT_VERSIONS[$opt]}"$'\t'"${OPT_FIXES[$opt]}"$'\t'"$status"$'\t'"${when:--}"$'\t'"$run"$'\t'"${notes:--}")
  done

  # Width of each column
  for ((i = 0; i < ncol; i++)); do widths[i]=0; done
  for line in "${rows[@]}"; do
    IFS=$'\t' read -r -a cols <<< "$line"
    for ((i = 0; i < ncol; i++)); do
      [ "${#cols[i]}" -gt "${widths[i]}" ] && widths[i]=${#cols[i]}
    done
  done
  for ((i = 0; i < ncol; i++)); do
    sep+=$(printf '%*s' "${widths[i]}" '' | tr ' ' '-')
    [ "$i" -lt "$last" ] && sep+="-+-"
  done

  echo
  echo "PATCH STATUS REPORT"
  echo "Hostname:          $(hostname 2>/dev/null)"
  echo "MiCollab version:  $MasVersion"
  echo "Report date:       $(date '+%Y-%m-%d %H:%M')"
  echo "Installer version: $SCRIPT_VERSION"
  if [ "$UPGRADE_WARNING" = 1 ]; then
    echo "MISA-2026-0005:    UPGRADE REQUIRED (all systems prior to 9.8.3.203 or 10.2.1.205)"
  else
    echo "MISA-2026-0005:    No upgrade required"
  fi
  echo
  for ((w = 0; w < ${#rows[@]}; w++)); do
    IFS=$'\t' read -r -a cols <<< "${rows[w]}"
    line=""
    for ((i = 0; i < last; i++)); do
      line+=$(printf '%-*s | ' "${widths[i]}" "${cols[i]}")
    done
    echo "$line${cols[last]}"            # no padding on the last column
    [ "$w" -eq 0 ] && echo "$sep"        # rule under the header row
  done

  # MISA-2026-0005 needs an upgrade, not a patch
  [ "$UPGRADE_WARNING" = 1 ] && show_upgrade_warning flash
}

# ============================================================================
# 10. main
# ============================================================================
REPORT_ON_EXIT=0
on_exit() {
  local rc=$?
  [ "$REPORT_ON_EXIT" = 1 ] && print_report
  [ -n "$WORK_DIR" ] && print_info "Downloaded patches (and Mitel's revert files) are in $WORK_DIR"
  [ -n "$DIALOG_THEME" ] && rm -f "$DIALOG_THEME"
  exit "$rc"
}

usage() {
  cat <<EOF
MiCollab Patch Installer v$SCRIPT_VERSION
Usage: bash script.sh [--force]
       curl -fsSL $REPO_URL/raw/main/script.sh | bash -s -- [--force]
  --force     option 11 (AWV Endpoint Block, $EB_PKG):
              run Mitel's install.sh --force on any MiCollab version, and
              install it again even if it is already installed
  -h, --help  show this help
EOF
}

parse_args() {
  while [ $# -gt 0 ]; do
    case "$1" in
      --force)   FORCE_EB=1 ;;
      -h|--help) usage; exit 0 ;;
      *)         usage >&2; die "Unknown option: $1" ;;
    esac
    shift
  done
}

main() {
  parse_args "$@"
  trap on_exit EXIT
  print_info "MiCollab Patch Installer v$SCRIPT_VERSION"
  [ "$FORCE_EB" = 1 ] && print_info "--force: option 11 ($EB_PKG) will be installed with install.sh --force"

  command -v dialog >/dev/null 2>&1 || die "dialog command could not be found, please install it to continue."

  # MiCollab version
  MasVersion=$(config getprop sysconfig MasVersion) || die "Failed to retrieve MasVersion"
  [ -n "$MasVersion" ] || die "MasVersion is not set or empty"
  print_success "MasVersion Detected as: $MasVersion"

  # What Mitel recommends for this version (used by the menu and the report)
  RECOMMENDED=$(recommended_for "$MasVersion")
  UPGRADE_WARNING=0
  needs_misa_2026_0005_upgrade "$MasVersion" && UPGRADE_WARNING=1
  [ "$UPGRADE_WARNING" = 1 ] && show_upgrade_warning flash

  check_all_options

  get_term_size
  setup_line_drawing
  write_dialog_theme
  choose_options

  # From here on, print the status report however the script ends
  REPORT_ON_EXIT=1

  # Nothing ticked (or Cancel): no changes, just the report of what's installed
  if [ -z "$CHOICES" ]; then
    print_info "No options selected. Nothing installed."
    exit 0
  fi

  for CURRENT_CHOICE in $CHOICES; do
    install_option "$CURRENT_CHOICE"
  done
  CURRENT_CHOICE=""

  restart_services

  [ -n "$VERIFY_FAILED" ] && print_error "These options could not be verified as installed:$VERIFY_FAILED (see errors above)"
  [ "$RESTART_FAILED" = 1 ] && print_error "Patches installed, but a service restart needs checking (see errors above)"
  if [ -n "$VERIFY_FAILED" ] || [ "$RESTART_FAILED" = 1 ]; then
    exit 1
  fi
  print_success "Script completed successfully"
}

main "$@"
