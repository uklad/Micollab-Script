#!/bin/bash
#
# Builds micollab-mitigations-offline.sh: options 10, 11, 12 and 13 of script.sh
# (MISA-2026-0012 patch, AWV Endpoint Block, MiCollab Lockdown, Disable AWV
# services) in a single file that runs on a MiCollab server without
# connecting to GitHub.
#
# The output is script.sh itself, with:
#   - the menu limited to options 10, 11, 12 and 13
#   - Mitel's three packages (option 10 patch, Endpoint Block, Lockdown)
#     embedded as base64
#   - download_patch() replaced: it unpacks the package from the file instead
#     of downloading it, then checks the same pinned SHA256 as script.sh
#
# Run from the repo root after changing script.sh or any of the packages:
#   bash tools/build-offline.sh
# Then commit script.sh and micollab-mitigations-offline.sh together.
#
# With --full it builds micollab-patch-installer-offline-full.sh instead: ALL
# options (1-13) with every package script.sh pins (about 90 MB). The
# packages are appended after the script as a plain tar archive (base64 would
# take the file over GitHub's 100 MB limit), so that file is NOT committed:
# it is in .gitignore. Build it when you need it and copy it to the server.

set -euo pipefail
cd "$(dirname "$0")/.."

SRC=script.sh
FULL=0
case "${1:-}" in
  "")     ;;
  --full) FULL=1 ;;
  *)      echo "Usage: bash tools/build-offline.sh [--full]" >&2; exit 1 ;;
esac

if [ "$FULL" = 1 ]; then
  OUT=micollab-patch-installer-offline-full.sh
  # every package script.sh pins a checksum for
  mapfile -t PACKAGES < <(sed -n "s/^  \['\([^']*\)'\]='[0-9a-f]\{64\}'.*/\1/p" "$SRC")
  [ "${#PACKAGES[@]}" -gt 0 ] || { echo "build-offline: no PATCH_SHA256 entries in $SRC" >&2; exit 1; }
else
  OUT=micollab-mitigations-offline.sh
  PACKAGES=(
    "MISA-2026-0012/AWV-11322_FixPatch_MAS_10.3_HF1.zip"
    "MISA-2026-0012/MiCollab-10.3-AWC-Endpoint-Block-1.0.tar.gz"
    "MISA-2026-0015/micollab-lockdown_V2.0_build5.zip"
  )
fi

die() { echo "build-offline: $*" >&2; exit 1; }

[ "$(tail -n 1 "$SRC")" = 'main "$@"' ] || die "$SRC must end with the line: main \"\$@\""
version=$(sed -n 's/^SCRIPT_VERSION="\(.*\)"$/\1/p' "$SRC")
[ -n "$version" ] || die "SCRIPT_VERSION not found in $SRC"
commit=$(git rev-parse --short HEAD 2>/dev/null || echo unknown)
git diff --quiet -- "$SRC" "${PACKAGES[@]/#/patches/}" 2>/dev/null || commit="$commit+uncommitted"

# Each package must match the checksum script.sh pins for it
for p in "${PACKAGES[@]}"; do
  [ -f "patches/$p" ] || die "patches/$p not found"
  want=$(grep -F "['$p']=" "$SRC" | sed "s/.*='\([0-9a-f]*\)'.*/\1/")
  got=$(sha256sum < "patches/$p" | cut -c1-64)
  [ -n "$want" ] || die "no PATCH_SHA256 entry for $p in $SRC"
  [ "$got" = "$want" ] || die "patches/$p does not match its PATCH_SHA256 in $SRC"
done

if [ "$FULL" = 1 ]; then
{
  cat <<EOF
#!/bin/bash
#
# MiCollab Patch Installer - complete offline version
# https://github.com/uklad/Micollab-Script
#
# GENERATED FILE - do not edit. Built by tools/build-offline.sh --full from
# script.sh v$version (commit $commit).
#
# All options (1-13) of the MiCollab Patch Installer, for servers that can't
# reach GitHub. Every Mitel package the script uses is appended to this file
# as a tar archive, after the __MICOLLAB_PAYLOAD__ line. Nothing is
# downloaded; each package is checked against the same pinned SHA256 as
# script.sh before it is used.
#
# Copy this file to the server in BINARY mode (WinSCP: Transfer settings -
# Binary) and never open it in a text editor. Then as root:
#   bash micollab-patch-installer-offline-full.sh [--force]
#
EOF
  sed '1d;$d' "$SRC"

  cat <<'EOF'

# ============================================================================
# Complete offline build (tools/build-offline.sh --full): packages are read
# from the tar archive at the end of this file instead of downloaded
# ============================================================================
SCRIPT_VERSION="$SCRIPT_VERSION-offline-full"

# This file's absolute path, worked out now: download_patch changes directory
OFFLINE_SELF=$(readlink -f "$0" 2>/dev/null || echo "$0")

# Print an embedded package (patches/<path>) to stdout
offline_payload() {
  local line
  [ -r "$OFFLINE_SELF" ] || return 1
  line=$(grep -an '^__MICOLLAB_PAYLOAD__$' "$OFFLINE_SELF" | head -n 1 | cut -d: -f1)
  [ -n "$line" ] || return 1
  tail -n +"$((line + 1))" "$OFFLINE_SELF" | tar -xOf - "patches/$1" 2>/dev/null
}

# Same contract as script.sh's download_patch: write patches/<path> into
# WORK_DIR, check its pinned SHA256, cd there, set PATCH_FILE
download_patch() {
  local path="$1" want got
  PATCH_FILE="${path##*/}"
  want="${PATCH_SHA256[$path]}"
  [ -n "$want" ] || die "No checksum is pinned for $path."
  command -v tar >/dev/null 2>&1 || die "tar is not installed, cannot unpack $PATCH_FILE"
  command -v sha256sum >/dev/null 2>&1 || die "sha256sum is not installed, cannot check $PATCH_FILE"
  make_work_dir
  cd "$WORK_DIR" || die "Failed to change directory to $WORK_DIR"
  if ! offline_payload "$path" > "$PATCH_FILE"; then
    rm -f "$PATCH_FILE"
    die "$PATCH_FILE could not be unpacked from $OFFLINE_SELF. The file is damaged: copy it again in binary mode."
  fi
  got=$(sha256_of "$PATCH_FILE")
  if [ "$got" != "$want" ]; then
    rm -f "$PATCH_FILE"
    die "Checksum mismatch for the embedded $PATCH_FILE (got ${got:-nothing}). This file is damaged: copy it again in binary mode."
  fi
  print_success "Unpacked $PATCH_FILE to $WORK_DIR (SHA256 verified)"
}

usage() {
  cat <<USAGE
MiCollab Patch Installer - complete offline version v$SCRIPT_VERSION
All options (1-13). Nothing is downloaded: every Mitel package is inside
this file.
Usage: bash micollab-patch-installer-offline-full.sh [--force]
  --force     option 11 (AWV Endpoint Block, $EB_PKG):
              run Mitel's install.sh --force on any MiCollab version, and
              install it again even if it is already installed
  -h, --help  show this help
USAGE
}

main "$@"
exit $?
EOF
} > "$OUT.script"
  bash -n "$OUT.script" || die "syntax check of the output failed"
  # Bash stops at "exit" above and never reads the archive after the marker
  { cat "$OUT.script"; printf '__MICOLLAB_PAYLOAD__\n'
    tar -cf - --owner=0 --group=0 --numeric-owner "${PACKAGES[@]/#/patches/}"; } > "$OUT.tmp"
  rm -f "$OUT.script"
else
{
  cat <<EOF
#!/bin/bash
#
# MiCollab mitigations - offline installer
# https://github.com/uklad/Micollab-Script
#
# GENERATED FILE - do not edit. Built by tools/build-offline.sh from
# script.sh v$version (commit $commit).
#
# Options 10, 11, 12 and 13 of the MiCollab Patch Installer, for servers
# that can't reach GitHub. Mitel's packages are inside this file; nothing is
# downloaded:
#   10  MISA-2026-0012 patch for MiCollab 10.3.0.18 (AWV-11322 HF1, awc-audio-newupg-10.3.0.8)
#   11  MISA-2026-0012 mitigation: AWV Endpoint Block (MiCollab-10.3-AWC-Endpoint-Block-1.0)
#   12  MISA-2026-0015 mitigation: MiCollab Lockdown (micollab-lockdown_V2.0 build 5)
#   13  MISA-2026-0012 mitigation: Disable AWV services
#
# Copy this file to the server (keep LF line endings, e.g. WinSCP in binary
# mode), then as root:
#   bash micollab-mitigations-offline.sh [--force]
#
EOF
  # script.sh without its shebang and its final 'main "$@"'
  sed '1d;$d' "$SRC"

  cat <<'EOF'

# ============================================================================
# Offline build (tools/build-offline.sh): only options 10-13, packages
# embedded below instead of downloaded
# ============================================================================
SCRIPT_VERSION="$SCRIPT_VERSION-offline"
ALL_OPTIONS="10 11 12 13"

# script.sh's own recommendations, limited to the options in this file
eval "full_recommended_for() $(declare -f recommended_for | tail -n +2)"
recommended_for() {
  local opt out=""
  for opt in $(full_recommended_for "$1"); do
    in_list "$opt" "$ALL_OPTIONS" && out+="$opt "
  done
  echo "${out% }"
}

# Print an embedded package (patches/<path>) to stdout
offline_payload() {
  case "$1" in
EOF
  for p in "${PACKAGES[@]}"; do
    printf "    '%s')\n      base64 -d <<'PAYLOAD_END'\n" "$p"
    base64 -w 76 < "patches/$p"
    printf "PAYLOAD_END\n      ;;\n"
  done
  cat <<'EOF'
    *) return 1 ;;
  esac
}

# Same contract as script.sh's download_patch: write patches/<path> into
# WORK_DIR, check its pinned SHA256, cd there, set PATCH_FILE
download_patch() {
  local path="$1" want got
  PATCH_FILE="${path##*/}"
  want="${PATCH_SHA256[$path]}"
  [ -n "$want" ] || die "No checksum is pinned for $path."
  command -v base64 >/dev/null 2>&1 || die "base64 is not installed, cannot unpack $PATCH_FILE"
  command -v sha256sum >/dev/null 2>&1 || die "sha256sum is not installed, cannot check $PATCH_FILE"
  make_work_dir
  cd "$WORK_DIR" || die "Failed to change directory to $WORK_DIR"
  offline_payload "$path" > "$PATCH_FILE" || die "$PATCH_FILE is not embedded in this file"
  got=$(sha256_of "$PATCH_FILE")
  if [ "$got" != "$want" ]; then
    rm -f "$PATCH_FILE"
    die "Checksum mismatch for the embedded $PATCH_FILE (got ${got:-nothing}). This file is damaged: copy it again (binary mode, LF line endings)."
  fi
  print_success "Unpacked $PATCH_FILE to $WORK_DIR (SHA256 verified)"
}

usage() {
  cat <<USAGE
MiCollab mitigations - offline installer v$SCRIPT_VERSION
Options 10-13 (MISA-2026-0012 patch, AWV Endpoint Block, MiCollab Lockdown,
Disable AWV services).
Nothing is downloaded: Mitel's packages are inside this file.
Usage: bash micollab-mitigations-offline.sh [--force]
  --force     option 11 (AWV Endpoint Block, $EB_PKG):
              run Mitel's install.sh --force on any MiCollab version, and
              install it again even if it is already installed
  -h, --help  show this help
USAGE
}

main "$@"
EOF
} > "$OUT.tmp"

bash -n "$OUT.tmp" || die "syntax check of the output failed"
fi
mv "$OUT.tmp" "$OUT"
chmod 755 "$OUT" 2>/dev/null || true
echo "Built $OUT from script.sh v$version (commit $commit), ${#PACKAGES[@]} packages, $(wc -c < "$OUT") bytes"
