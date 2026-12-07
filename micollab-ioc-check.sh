#!/bin/bash
#------------------------------------------------------------------------------
# micollab-ioc-check.sh  v1.1  (2026-12-07)
#
# Read-only compromise check for Mitel MiCollab (MSL) servers, using ONLY the
# indicators and artifacts published by Accenture APEX Labs for the
# MISA-2026-0012 (AWV) exploitation campaign:
#
#   "When patch day comes too late: MiCollab flaws exploited before disclosure"
#   https://accenture.github.io/cyber-intelligence/micollab-exploitation/
#
# What Accenture reports: exploitation through the AWV component (web shell
# /pictures/*/shell.asp?c=...) from 15 Nov 2026 at one victim, a second victim
# calling the actor's server from 9 Nov, root within 30 minutes, the LDAP
# connector's credentials used against domain controllers, Kerberoasting, and
# data uploaded to 204.76.203.204 with HTTP PUT to /bkup/.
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
#   bash micollab-ioc-check.sh [--since YYYY-MM-DD] [--out DIR] [--log-dir DIR]... [--quick]
#   --since        start of the hunt window (default 2026-11-06, the earliest
#                  "hunt from" date Accenture gives for the actor's servers)
#   --log-dir DIR  extra directory of web logs to hunt in, e.g. a copy of the
#                  MBG's or reverse proxy's logs. Can be given more than once.
#   --quick        skip the whole-filesystem search for web-shell file names
#   --force        run on a host without MiCollab (log review only)
#
# Exit codes: 0 nothing found, 1 warnings only, 2 high, 3 critical, 9 error
#------------------------------------------------------------------------------
set -u
export LC_ALL=C
VERSION="1.1"
PROG=${0##*/}
SOURCE_URL="https://accenture.github.io/cyber-intelligence/micollab-exploitation/"

usage() {
  cat <<EOF
$PROG v$VERSION - MiCollab compromise check using Accenture APEX Labs' indicators
  $SOURCE_URL

Usage (as root): bash $PROG [--since YYYY-MM-DD] [--out DIR] [--log-dir DIR]... [--quick] [--force]
  --since        start of the hunt window (default 2026-11-06)
  --out DIR      output directory (default /root/micollab-ioc-<host>-<time>)
  --log-dir DIR  extra web logs to hunt in (MBG / reverse proxy / WAF copies); repeatable
  --quick        skip the whole-filesystem search for web-shell file names
  --force        run on a host without MiCollab (log review only)
Exit codes: 0 nothing found, 1 warnings, 2 high, 3 critical, 9 error
EOF
}

SINCE="2026-11-06"
OUT=""
EXTRA_LOG_DIRS=()
QUICK=0
FORCE=0

while [ $# -gt 0 ]; do
  case "$1" in
    --since)   SINCE="$2"; shift 2 ;;
    --out)     OUT="$2"; shift 2 ;;
    --log-dir) EXTRA_LOG_DIRS+=("$2"); shift 2 ;;
    --quick)   QUICK=1; shift ;;
    --force)   FORCE=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1 (see --help)" >&2; exit 9 ;;
  esac
done

date -d "$SINCE" >/dev/null 2>&1 || { echo "Bad --since date: $SINCE" >&2; exit 9; }
SINCE_EPOCH=$(date -d "$SINCE" +%s)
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
# Tools the actor ran on the MiCollab server (Impacket scripts included)
TOOL_RE='(^|[/ ])(smbclient|ldapsearch|expect|sshpass|impacket[^ ]*|GetUserSPNs(\.py)?|secretsdump(\.py)?|ntlmrelayx(\.py)?)( |$)'
# Shell history / command lines worth flagging
CMD_RE="$IOC_IP_RE|$IOC_DOMAIN_RE|$IOC_PATH_RE|$EGRESS_RE|$MAVEN_RE|/dev/tcp/|nohup |curl[^|;]*(-T|--upload-file|-X ?PUT)|smbclient|ldapsearch|sshpass|expect |impacket|GetUserSPNs|roast[a-z]*\.py|mkccache|testcreds|relay_one|relay\.py"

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
grep_logs() {  # regex outfile
  local f
  for f in "${ALLLOGS[@]+"${ALLLOGS[@]}"}"; do
    zcat_all "$f" | grep -E -n -- "$1" | sed "s|^|${f}:|"
  done > "$2" 2>/dev/null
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
say "Indicators      : Accenture APEX Labs, $SOURCE_URL"
say "Host            : $(hostname -f 2>/dev/null || hostname)"
say "MiCollab        : ${MasVersion:-unknown}"
say "OS / kernel     : $(cat /etc/redhat-release 2>/dev/null) / $(uname -r)"
say "Now             : $(date '+%Y-%m-%d %H:%M:%S %Z')   Up since: $(uptime -s 2>/dev/null)"
say "Hunt window     : from $SINCE"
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
  for f in "${WEBLOGS[@]}"; do
    zcat_all "$f" | "$AWK" -v F="${f##*/}" '
      BEGIN{ split("Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec",m," "); for(i=1;i<=12;i++) M[m[i]]=i }
      {
        ip=$1; ts=""
        if (match($0,/\[[0-9][0-9]\/[A-Z][a-z][a-z]\/[0-9][0-9][0-9][0-9]:[0-9:]+/)) {
          t=substr($0,RSTART+1,RLENGTH-1); split(t,a,/[\/:]/)
          ts=mktime(a[3]" "M[a[2]]" "a[1]" "a[4]" "a[5]" "a[6])
        }
        n=split($0,q,"\""); req=q[2]; ua=(n>=6)?q[6]:""
        split(req,r," "); meth=r[1]; uri=r[2]
        st=""; if (n>=3) { split(q[3],s," "); st=s[1] }
        gsub(/\|/,"%7C",uri); gsub(/\|/,"%7C",ua)
        print ts "|" ip "|" meth "|" uri "|" st "|" ua "|" F
      }'
  done | sort -t'|' -k1,1n > "$WEBALL"
  bad=$(awk -F'|' '$1==""' "$WEBALL" | wc -l)
  [ "$bad" -gt 0 ] && finding WARN LOGS "$bad web log line(s) not in Apache common/combined format were skipped"
  in_win=$(awk -F'|' -v s="$SINCE_EPOCH" '$1>=s' "$WEBALL" | wc -l)
  first=$(awk -F'|' '$1!=""{print $1; exit}' "$WEBALL"); last=$(tail -n1 "$WEBALL" | cut -d'|' -f1)
  say "Web requests    : $(wc -l < "$WEBALL") parsed, $in_win in the hunt window"
  [ -n "$first" ] && say "Web log span    : $(date -d "@$first" '+%F %T' 2>/dev/null) to $(date -d "@$last" '+%F %T' 2>/dev/null)"
  if [ -n "$first" ] && [ "$first" -gt "$SINCE_EPOCH" ]; then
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
grep_logs "$IOC_IP_RE|$IOC_DOMAIN_RE" "$EV/ioc-network-in-logs.txt"
if [ -s "$EV/ioc-network-in-logs.txt" ]; then
  finding CRIT IOC-NET "Actor IP/domain (204.76.203.204/.216, 204-76-203-204.sslip.io, the trycloudflare tunnel) found in logs: $(wc -l < "$EV/ioc-network-in-logs.txt") lines. Check the dates: matches before 2026-11-06 (.204) or 2026-11-12 (.216) belong to earlier tenants."
  sample "$EV/ioc-network-in-logs.txt"
else
  finding OK IOC-NET "No actor IPs/domains in local logs"
fi
grep_logs "$IOC_PATH_RE" "$EV/ioc-paths-in-logs.txt"
[ -s "$EV/ioc-paths-in-logs.txt" ] && { finding WARN IOC-NET "/bkup/ or /bkdl/ (the actor's exfiltration and tool-download paths) in logs: check whether these go to the actor's server"; sample "$EV/ioc-paths-in-logs.txt"; }
grep_logs "$EGRESS_RE" "$EV/ioc-egress-services.txt"
[ -s "$EV/ioc-egress-services.txt" ] && { finding HIGH IOC-NET "IP-echo (api.ipify.org, ifconfig.me) or Cloudflare quick tunnel (trycloudflare.com) in logs: the actor used these for egress checks and an alternate upload path"; sample "$EV/ioc-egress-services.txt"; }
grep_logs "$MAVEN_RE" "$EV/ioc-maven.txt"
[ -s "$EV/ioc-maven.txt" ] && { finding HIGH IOC-NET "repo1.maven.org in logs: the actor downloaded JDBC drivers from Maven Central for its database-dump tooling"; sample "$EV/ioc-maven.txt"; }

sock > "$EV/connections.txt"
if grep -E -q "$IOC_IP_RE" "$EV/connections.txt"; then
  finding CRIT IOC-NET "LIVE connection to the actor's server right now"; grep -E "$IOC_IP_RE" "$EV/connections.txt" | tee -a "$REPORT"
else
  finding OK IOC-NET "No live connection to the actor's servers"
fi
grep -E -q "$IOC_IP_RE|$IOC_DOMAIN_RE" /etc/hosts /etc/resolv.conf 2>/dev/null && finding CRIT IOC-NET "Actor IP/domain in /etc/hosts or /etc/resolv.conf"
# Accenture: a victim's MiCollab held round-the-clock HTTPS to the actor server
awk '/ESTAB/ { if ($1=="tcp" || $1=="tcp6") print $5, $7; else print $5, $6 }' "$EV/connections.txt" \
  | grep -Ev '^(10\.|127\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.|169\.254\.|\[?::1|\[?fe80|\[?fd)' > "$EV/outbound-public.txt"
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
  finding CRIT WEBSHELL-LOG "$(wc -l < "$EV/web-shell-requests.txt") request(s) for shell.asp/shell.jsp or scripts under /pictures/ (the web shell)"
  sample "$EV/web-shell-requests.txt" 10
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
  $3=="POST" && tolower($4) ~ /^\/+awcuser\/+cgi-bin\// { post[$2]=$1; next }
  tolower($4) ~ /\/pictures\// && ($2 in post) && $1-post[$2] <= 3600 { print }' "$WEBALL" | fmt > "$EV/web-cgi-then-pictures.txt"
if [ -s "$EV/web-cgi-then-pictures.txt" ]; then
  finding HIGH AWV-CGI "Source(s) that POSTed to /awcuser/cgi-bin/ and then requested files under /pictures/ within an hour (Accenture's exploitation pattern)"
  sample "$EV/web-cgi-then-pictures.txt" 10
else
  finding OK AWV-CGI "No /awcuser/cgi-bin/ POST followed by /pictures/ requests from the same source"
fi
# 4.3 Successful non-image requests under /pictures/
win 'tolower($4) ~ /\/pictures\// && $5 ~ /^2/ && tolower($4) !~ /\.(jpe?g|png|gif|bmp|ico|svg|webp)([?;]|$)/' | fmt \
  | grep -vxF -f "$EV/web-shell-requests.txt" > "$EV/web-pictures-non-image.txt"
[ -s "$EV/web-pictures-non-image.txt" ] && { finding HIGH WEBSHELL-LOG "Successful non-image requests under /pictures/"; sample "$EV/web-pictures-non-image.txt"; }
# 4.4 User agent of the web-shell commands (supporting only)
win '$6 ~ /^curl\/8\.14\.1/' | fmt > "$EV/web-ua-curl-8.14.1.txt"
[ -s "$EV/web-ua-curl-8.14.1.txt" ] && { finding HIGH UA "curl/8.14.1 (the web-shell client, supporting indicator): $(wc -l < "$EV/web-ua-curl-8.14.1.txt") requests"; sample "$EV/web-ua-curl-8.14.1.txt" 8; }
# 4.5 Server Manager access (a VPN browser hit the login page a minute before
# the exploitation; admin sessions that don't match known admins)
win 'tolower($4) ~ /^\/+server-manager/' | "$AWK" '{print $0}' > "$EV/web-server-manager.raw"
if [ -s "$EV/web-server-manager.raw" ]; then
  fmt < "$EV/web-server-manager.raw" > "$EV/web-server-manager.txt"
  finding INFO SERVER-MANAGER "Server Manager requests in the window: $(wc -l < "$EV/web-server-manager.txt"). Check every source is a known administrator."
  awk -F'|' '{print $2}' "$EV/web-server-manager.raw" | sort | uniq -c | sort -rn | head -n 10 | sed 's/^/        sources: /' | tee -a "$REPORT"
fi
rm -f "$EV/web-server-manager.raw"

#------------------------------------------------------------------------------
# 5. Web shell and Java tooling on disk
#------------------------------------------------------------------------------
section "5. Web shell and Java tooling on disk"
SCRIPT_EXT_RE='\.(asp|aspx|jsp|jspx|php[0-9]?|phtml|cgi|pl|py|sh|jar|class|exp)$'
PICDIRS=$(find / -xdev \( -path /proc -o -path /sys -o -path /dev -o -path /run -o -path "$OUT" -o -path /usr/share/doc -o -path /usr/share/texlive \
           -o -path /usr/share/texmf -o -path /usr/share/icons -o -path /usr/share/backgrounds -o -path '/usr/lib*/python*' \) -prune \
           -o -type d -iname pictures -print 2>/dev/null)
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
  find / -xdev \( -path /proc -o -path /sys -o -path "$OUT" \) -prune -o -type f \( -iname 'shell.asp' -o -iname 'shell.jsp' \) -print 2>/dev/null > "$EV/shell-names.txt"
  if [ -s "$EV/shell-names.txt" ]; then
    finding CRIT WEBSHELL-DISK "Files named shell.asp / shell.jsp"; sample "$EV/shell-names.txt" 10
    while IFS= read -r f; do preserve "$f"; done < "$EV/shell-names.txt"
  else
    finding OK WEBSHELL-DISK "No files named shell.asp / shell.jsp"
  fi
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
find / -xdev \( -path /proc -o -path /sys -o -path "$OUT" \) -prune -o -iname 'impacket*' -print 2>/dev/null | head -n 50 >> "$EV/tools-present.txt"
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
  echo "$cmd" | grep -Eq "/dev/tcp/|nohup |while true|curl .*(-T|PUT)|$IOC_IP_RE|$IOC_DOMAIN_RE|$EGRESS_RE|roast|mkccache|testcreds|relay" && why+="cmdline "
  case "$cwd" in /tmp*|/var/tmp*|/dev/shm*|*pictures*) why+="cwd=$cwd ";; esac
  [ -n "$why" ] && printf '%s pid=%s user=%s exe=%s :: %s\n' "$why" "$pid" "$(stat -c %U "$p" 2>/dev/null)" "$exe" "$cmd" >> "$EV/proc-suspicious.txt"
done
if [ -s "$EV/proc-suspicious.txt" ]; then
  if grep -Eq '^(tool |cmdline )|cmdline|pictures' "$EV/proc-suspicious.txt"; then
    finding CRIT PROC "Processes matching the actor's tooling (smbclient/ldapsearch/expect/sshpass/Impacket, /dev/tcp probes, nohup loops, PUT uploads, or running in a pictures folder)"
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
: > "$EV/history-hits.txt"
for h in /root/.*history /home/*/.*history /home/e-smith/.*history /var/lib/*/.*history /opt/*/.*history; do
  [ -f "$h" ] || continue
  grep -En "$CMD_RE" "$h" 2>/dev/null | sed "s|^|$h:|" >> "$EV/history-hits.txt"
done
if [ -s "$EV/history-hits.txt" ]; then
  finding HIGH HISTORY "Shell history contains the actor's infrastructure, tools or command patterns"; sample "$EV/history-hits.txt" 15
else
  finding OK HISTORY "No actor indicators in shell history"
fi
for f in /etc/passwd /etc/shadow /etc/group; do
  newer_than_since "$f" && finding WARN ACCOUNT "$f changed since $SINCE ($(stat -c %y "$f" | cut -c1-19)). Accenture: review new accounts."
done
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
  fl=$(head -n1 "$f" | cut -c1-15); rot=$(ls -1t "$f"-* 2>/dev/null | head -n1)
  say "$f starts at '$fl'; newest rotated copy: ${rot:-none} $( [ -n "$rot" ] && stat -c %y "$rot" | cut -c1-16)"
done
syslog_gaps() {
  zcat_all "$@" | "$AWK" -v y="$(date +%Y)" -v s="$SINCE_EPOCH" '
    BEGIN{ split("Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec",m," "); for(i=1;i<=12;i++) M[m[i]]=i }
    ($1 in M) { split($3,t,":"); e=mktime(y" "M[$1]" "$2" "t[1]" "t[2]" "t[3]); if (e>systime()+86400) e=mktime((y-1)" "M[$1]" "$2" "t[1]" "t[2]" "t[3]); if (e>=s) print e }' \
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
  awk -F'|' -v s="$SINCE_EPOCH" '$1!="" && $1>=s{print $1}' "$WEBALL" | sort -n \
    | "$AWK" 'NR>1 && $1-p>=21600 { printf "%s -> %s (%.1f h)\n", strftime("%F %T",p), strftime("%F %T",$1), ($1-p)/3600 } { p=$1 }' > "$EV/gaps-web.txt"
  [ -s "$EV/gaps-web.txt" ] && { finding WARN LOGTAMPER "Gaps of 6 hours or more in web requests (normal overnight on quiet systems; the actor filtered its web-shell requests)"; sample "$EV/gaps-web.txt" 10; }
  "$AWK" -F'|' -v s="$SINCE_EPOCH" '$1!="" && $1>=s{print strftime("%Y-%m-%d %a",$1)}' "$WEBALL" | sort | uniq -c | awk '{printf "        %s %s %7d\n",$2,$3,$1}' > "$EV/web-requests-per-day.txt"
  say "Web requests per day (look for dips, especially from 15 Nov):"
  tee -a "$REPORT" < "$EV/web-requests-per-day.txt"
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
  1. Upstream logs (reverse proxy / MBG web proxy / WAF) from $SINCE: requests to /awcuser/cgi-bin/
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
  3. Domain controllers: MiCollab's LDAP connector account authenticating to many domain controllers
     within minutes, LDAPS directory exports, a network logon over an SMB admin share, and bursts of
     RC4 Kerberos service-ticket requests (Kerberoasting).
  4. Server Manager administrator sessions that do not match known administrators.
  5. Backup and line-of-business database servers reachable from MiCollab: unexpected logons, t.cgi in
     a web root, and database dumps.

Indicators: Accenture APEX Labs, $SOURCE_URL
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
