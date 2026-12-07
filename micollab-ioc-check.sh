#!/bin/bash
#------------------------------------------------------------------------------
# micollab-ioc-check.sh  v1.0  (2026-12-07)
#
# Read-only compromise assessment for Mitel MiCollab (MSL) servers, covering
#   MISA-2026-0012  AWV CVE-2026-133275/-133303/-133311/-133323/-133324 (CISA KEV)
#   MISA-2026-0015  MiCollab / MiVB SVI, actively exploited, no CVEs or IOCs yet
#
# Indicator sources
#   [A]  Accenture APEX Labs, "When patch day comes too late" (MISA-2026-0012)
#        https://accenture.github.io/cyber-intelligence/micollab-exploitation/
#   [F]  Field Effect, "Active exploitation of Mitel MiCollab AWV vulnerabilities"
#   [L]  INFERRED from Mitel's micollab-lockdown (KB000129466, build 3): paths the
#        lockdown singles out as unauthenticated attack surface. Mitel has NOT
#        published these as MISA-2026-0015 IOCs. Treat hits as leads, not proof.
#   [G]  Generic Linux / web-shell compromise heuristics.
#
# The script changes NOTHING on the server. It writes only to its output
# directory (default /root/micollab-ioc-<host>-<time>/) and packs that into a
# .tar.gz for your incident-response team.
#
# A clean result does NOT prove the server was not compromised: the actor in [A]
# reset system logs and filtered web-shell requests from the local logs. Compare
# with MBG, firewall, proxy and WAF logs (use --log-dir), and check the domain
# controllers (see the checklist at the end of the report).
#
# Usage (as root on the MiCollab server):
#   bash micollab-ioc-check.sh [--since YYYY-MM-DD] [--out DIR]
#                              [--log-dir DIR]... [--full-rpm-verify] [--quick]
#   --since            start of the hunt window (default 2026-11-01; [A] hunts
#                      from 2026-11-06, earliest confirmed exploitation 2026-11-15)
#   --log-dir DIR      extra directory of web logs to hunt in, e.g. a copy of the
#                      MBG's /var/log/httpd. Can be given more than once.
#   --full-rpm-verify  rpm -Va over every package (slow, 5-15 minutes)
#   --quick            skip the whole-filesystem searches
#
# Exit codes: 0 nothing found, 1 warnings only, 2 high, 3 critical, 9 error
#------------------------------------------------------------------------------
set -u
export LC_ALL=C
VERSION="1.0"
PROG=${0##*/}

SINCE="2026-11-01"
OUT=""
EXTRA_LOG_DIRS=()
FULL_RPM=0
QUICK=0
FORCE=0

while [ $# -gt 0 ]; do
  case "$1" in
    --since)           SINCE="$2"; shift 2 ;;
    --out)             OUT="$2"; shift 2 ;;
    --log-dir)         EXTRA_LOG_DIRS+=("$2"); shift 2 ;;
    --full-rpm-verify) FULL_RPM=1; shift ;;
    --quick)           QUICK=1; shift ;;
    --force)           FORCE=1; shift ;;   # run on a non-MSL host (log review only)
    -h|--help)         sed -n '2,40p' "$0"; exit 0 ;;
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
# Indicators
#------------------------------------------------------------------------------
# [A] network indicators (re-fanged for matching)
IOC_IP_RE='204\.76\.203\.(204|216)'
IOC_DOMAIN_RE='204-76-203-204\.sslip\.io|freeware-peter-desktop-parker\.trycloudflare\.com'
IOC_SUPPORT_RE='trycloudflare\.com|sslip\.io|api\.ipify\.org|ifconfig\.me|/bkup/|/bkdl/'
IOC_CERT_SHA256="df2184dda5ca97d0c8589640ac1eb9392dfab8cc990f51949099ce757f47397f"
# [A] host artefacts in /tmp
IOC_FILE_RE='(^|/)(roast[^/]*\.py|mkccache\.py|testcreds2?\.py|relay_one\.exp|relay\.py|[^/]*_batch_[^/]*\.tgz|shell\.(asp|jsp)|t\.cgi)$'
# [A]/[G] tooling seen after initial access
TOOL_RE='(^|[/ ])(smbclient|ldapsearch|sshpass|expect|impacket|secretsdump|GetUserSPNs|ntlmrelayx|wmiexec|psexec|chisel|cloudflared|ngrok|socat|ncat|nc|frpc|gost)( |$)'
# History / script content worth flagging
CMD_RE="$IOC_IP_RE|$IOC_SUPPORT_RE|/dev/tcp/|curl[^|;]*(-T|--upload-file|-X ?PUT)|ldapsearch|smbclient|sshpass|GetUserSPNs|kerberoast|roast[a-z]*\.py|mkccache|testcreds|base64 -d|nohup .*&|chattr \+i|history -c|unset HISTFILE|HISTFILE=/dev/null|> */var/log/|truncate .*/var/log|shred .*log"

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
sock() {  # sock tcp-all|listen : socket table without header, with owning process
  if have ss; then
    case $1 in tcp-all) ss -tanp 2>/dev/null ;; listen) ss -tulnp 2>/dev/null ;; esac | tail -n +2
  else
    case $1 in tcp-all) netstat -tanp 2>/dev/null ;; listen) netstat -tulnp 2>/dev/null ;; esac | tail -n +3
  fi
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

#------------------------------------------------------------------------------
# 0. System
#------------------------------------------------------------------------------
section "0. System"
DB_CMD=""
for c in /sbin/e-smith/db /usr/sbin/db db; do have "$c" && { DB_CMD=$c; break; }; done
MasVersion=""
if [ -n "$DB_CMD" ]; then
  MasVersion=$("$DB_CMD" configuration getprop sysconfig MasVersion 2>/dev/null)
fi
[ -z "$MasVersion" ] && have config && MasVersion=$(config getprop sysconfig MasVersion 2>/dev/null)
if [ -z "$MasVersion" ] && [ "$FORCE" -eq 0 ]; then
  echo "This does not look like a MiCollab (MSL) server (no MasVersion). Use --force to review logs only." >&2
  exit 9
fi
SYSMODE=$([ -n "$DB_CMD" ] && "$DB_CMD" configuration get SystemMode 2>/dev/null)
say "Script          : $PROG v$VERSION"
say "Host            : $(hostname -f 2>/dev/null || hostname)"
say "MiCollab        : ${MasVersion:-unknown}   SystemMode: ${SYSMODE:-unknown}"
say "OS / kernel     : $(cat /etc/redhat-release 2>/dev/null) / $(uname -r)"
say "Now             : $(date '+%Y-%m-%d %H:%M:%S %Z')   Up since: $(uptime -s 2>/dev/null)"
say "Hunt window     : from $SINCE"
say "Output          : $OUT"
{ uname -a; uptime; df -h; ip -o addr 2>/dev/null; } > "$EV/system.txt" 2>&1

#------------------------------------------------------------------------------
# 1. Patch and mitigation state (exposure context, not compromise)
#------------------------------------------------------------------------------
section "1. Patch and mitigation state"
AWV_PATCH_EPOCH=""
if rpm -q awc-audio-newupg >/dev/null 2>&1; then
  awv=$(rpm -q --qf '%{VERSION}-%{RELEASE} %{INSTALLTIME}\n' awc-audio-newupg | sort -V | tail -n1)
  awv_vr=${awv% *}; AWV_PATCH_EPOCH=${awv#* }
  awv_when=$(date -d "@$AWV_PATCH_EPOCH" '+%Y-%m-%d %H:%M')
  if [ "$(printf '%s\n%s\n' "$awv_vr" "10.3.0.8-1" | sort -V | head -n1)" = "10.3.0.8-1" ]; then
    finding OK   PATCH-0012 "awc-audio-newupg $awv_vr installed $awv_when (MISA-2026-0012 fix, KB000129195)"
    if [ "$AWV_PATCH_EPOCH" -gt "$(date -d 2026-11-15 +%s)" ]; then
      finding INFO PATCH-0012 "The fix went in after exploitation started (2026-11-15). Exposure window: 2026-11-15 to $awv_when. Hunt that window closely."
    fi
  else
    finding HIGH PATCH-0012 "awc-audio-newupg $awv_vr is older than the MISA-2026-0012 fix (10.3.0.8-1). AWV is exploitable unless blocked."
  fi
else
  finding INFO PATCH-0012 "awc-audio-newupg not installed (no AWV, or a release outside MISA-2026-0012 scope)"
fi

EB_TPL=/etc/e-smith/templates-custom/etc/httpd/conf/httpd.conf/VirtualHosts/26AWVBlockEndpoints
if [ -f "$EB_TPL" ]; then
  if [ -e /etc/awv-web-endpoints-enabled ]; then
    finding WARN MITIG-EB "AWV Endpoint Block is installed but switched OFF (/etc/awv-web-endpoints-enabled exists)"
  else
    finding OK MITIG-EB "AWV Endpoint Block installed $(stat -c %y "$EB_TPL" | cut -d. -f1)"
  fi
else
  finding INFO MITIG-EB "AWV Endpoint Block not installed"
fi

LD_LEVEL=$([ -n "$DB_CMD" ] && "$DB_CMD" configuration getprop micollab-lockdown Level 2>/dev/null)
if [ -n "$LD_LEVEL" ]; then
  finding OK MITIG-0015 "MiCollab Lockdown installed: level $LD_LEVEL, topology $("$DB_CMD" configuration getprop micollab-lockdown Topology), build $("$DB_CMD" configuration getprop micollab-lockdown Build)"
  grep -q "micollab-lockdown: server-wide rules" /etc/httpd/conf/httpd.conf 2>/dev/null \
    || finding WARN MITIG-0015 "Lockdown record exists but its rules are missing from the live httpd.conf"
  q=$("$DB_CMD" configuration getprop micollab-lockdown LastQuarantine 2>/dev/null)
  [ -n "$q" ] && finding INFO MITIG-0015 "The lockdown quarantined chat attachments to $q. They are reviewed in section 4."
else
  case "$MasVersion" in
    10.3.0.18|10.3.0.1[0-7]|10.[0-2].*|9.*|8.*|7.*|6.*)
      finding WARN MITIG-0015 "MiCollab Lockdown NOT installed. MiCollab $MasVersion is in MISA-2026-0015 scope (actively exploited, no patch yet)." ;;
    *) finding INFO MITIG-0015 "MiCollab Lockdown not installed" ;;
  esac
fi

#------------------------------------------------------------------------------
# 2. Collect logs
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
SYSLOGS=()
while IFS= read -r f; do SYSLOGS+=("$f"); done < <(ls -1d /var/log/messages* /var/log/secure* /var/log/cron* /var/log/audit/audit.log* 2>/dev/null | sort -u)
ALLLOGS=()
while IFS= read -r f; do ALLLOGS+=("$f"); done < <(find /var/log -type f -size -2G 2>/dev/null | sort; for d in "${EXTRA_LOG_DIRS[@]+"${EXTRA_LOG_DIRS[@]}"}"; do find "$d" -type f; done)

printf '%s\n' "${WEBLOGS[@]+"${WEBLOGS[@]}"}" > "$EV/weblogs-in-scope.txt"
say "Web access logs : ${#WEBLOGS[@]} file(s) (list in evidence/weblogs-in-scope.txt)"
say "System logs     : ${#SYSLOGS[@]} file(s)"
[ ${#WEBLOGS[@]} -eq 0 ] && finding HIGH LOGS "No web access logs found. Request hunting is impossible on this host. Use --log-dir with MBG/proxy logs."
[ ${#EXTRA_LOG_DIRS[@]} -eq 0 ] && finding INFO LOGS "No --log-dir given. If an MBG Web Proxy fronts this server, the local logs show the MBG as source IP and the attacker may have edited them. Also hunt the MBG/firewall/WAF logs."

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
  [ "$bad" -gt 0 ] && finding WARN LOGS "$bad web log line(s) not in Apache common/combined format were skipped (see evidence/web-requests.psv rows with no time)"
  in_win=$(awk -F'|' -v s="$SINCE_EPOCH" '$1>=s' "$WEBALL" | wc -l)
  first=$(head -n1 "$WEBALL" | cut -d'|' -f1); last=$(tail -n1 "$WEBALL" | cut -d'|' -f1)
  say "Web requests    : $(wc -l < "$WEBALL") parsed, $in_win in the hunt window"
  [ -n "$first" ] && say "Web log span    : $(date -d "@$first" '+%F %T' 2>/dev/null) to $(date -d "@$last" '+%F %T' 2>/dev/null)"
  if [ -n "$first" ] && [ "$first" -gt "$SINCE_EPOCH" ]; then
    finding WARN LOGS "Web logs only start at $(date -d "@$first" '+%F %T'), after $SINCE. Older logs have rotated away or been removed, so part of the window cannot be checked."
  fi
else
  : > "$WEBALL"
fi
# Helper: requests in the hunt window that match an awk condition
win() { "$AWK" -F'|' -v s="$SINCE_EPOCH" "\$1>=s && ($1)" "$WEBALL"; }
fmt() { "$AWK" -F'|' '{ cmd="date -d @" $1 " \"+%F %T\""; cmd | getline d; close(cmd); printf "%s %-15s %-6s %s %s \"%s\" [%s]\n", d, $2, $3, $5, $4, $6, $7 }'; }

#------------------------------------------------------------------------------
# 3. Known MISA-2026-0012 indicators [A][F]
#------------------------------------------------------------------------------
section "3. Known indicators (MISA-2026-0012 campaign) [A][F]"

# 3.1 IOC IPs / domains anywhere in logs
if [ ${#ALLLOGS[@]} -gt 0 ]; then
  for f in "${ALLLOGS[@]}"; do zcat_all "$f" | grep -E -n "$IOC_IP_RE|$IOC_DOMAIN_RE" | sed "s|^|${f}:|"; done > "$EV/ioc-network-in-logs.txt" 2>/dev/null
fi
if [ -s "$EV/ioc-network-in-logs.txt" ]; then
  finding CRIT IOC-NET "Known actor IP/domain found in logs ($(wc -l < "$EV/ioc-network-in-logs.txt") lines)"
  sample "$EV/ioc-network-in-logs.txt"
else
  finding OK IOC-NET "No known actor IPs/domains in local logs"
fi
for f in "${ALLLOGS[@]+"${ALLLOGS[@]}"}"; do zcat_all "$f" | grep -E -n "trycloudflare\.com|sslip\.io|api\.ipify\.org|ifconfig\.me" | sed "s|^|${f}:|"; done > "$EV/ioc-egress-services.txt" 2>/dev/null
[ -s "$EV/ioc-egress-services.txt" ] && { finding HIGH IOC-NET "IP-echo or quick-tunnel service referenced in logs (used by the actor for egress checks / exfil)"; sample "$EV/ioc-egress-services.txt"; }

# 3.2 Live connections / config
sock tcp-all > "$EV/connections.txt"
if grep -E -q "$IOC_IP_RE" "$EV/connections.txt"; then
  finding CRIT IOC-NET "LIVE connection to a known actor IP right now"; grep -E "$IOC_IP_RE" "$EV/connections.txt" | tee -a "$REPORT"
fi
grep -E -q "$IOC_IP_RE|$IOC_DOMAIN_RE" /etc/hosts /etc/resolv.conf 2>/dev/null && finding CRIT IOC-NET "Actor IP/domain in /etc/hosts or resolv.conf"

# 3.3 Web shell requests in logs
win '($4 ~ /\/pictures\// && tolower($4) ~ /\.(asp|aspx|jsp|jspx|php|cgi|pl|py|sh|war)([?;\/]|$)/) || tolower($4) ~ /shell\.(asp|jsp)/ || ($4 ~ /\/pictures\// && $4 ~ /[?&]c=/)' \
  | fmt > "$EV/web-shell-requests.txt"
if [ -s "$EV/web-shell-requests.txt" ]; then
  finding CRIT WEBSHELL-LOG "$(wc -l < "$EV/web-shell-requests.txt") request(s) for scripts under /pictures/ or shell.asp/.jsp (web-shell execution in [A])"
  sample "$EV/web-shell-requests.txt" 10
else
  finding OK WEBSHELL-LOG "No /pictures/*/shell.* or script requests under /pictures/"
fi

# 3.4 curl and other scripted clients against MiCollab web apps
win 'tolower($6) ~ /^(curl|wget|python|go-http-client|libwww|java\/|okhttp|httpie|nuclei|zgrab|masscan)/ && $4 ~ /^\/(awc|awcuser|awv|pictures|vcs|wd|call|slides|axis2-AWC|awcwss|ucs|npm|np-view|server-manager|ReconcileWizard)/' \
  | fmt > "$EV/web-scripted-clients.txt"
if [ -s "$EV/web-scripted-clients.txt" ]; then
  if grep -q 'curl/8\.14\.1' "$EV/web-scripted-clients.txt"; then
    finding CRIT UA "curl/8.14.1 (the web-shell client in [A]) seen against MiCollab paths"
  else
    finding HIGH UA "Scripted HTTP clients (curl, python, Go, ...) against MiCollab paths: $(wc -l < "$EV/web-scripted-clients.txt") requests"
  fi
  sample "$EV/web-scripted-clients.txt" 8
fi

# 3.5 AWV CGI POSTs (initial access in [A]); summarise sources
win '$3=="POST" && $4 ~ /^\/+awcuser\/+cgi-bin\//' | fmt > "$EV/web-awcuser-cgi-posts.txt"
if [ -s "$EV/web-awcuser-cgi-posts.txt" ]; then
  finding WARN AWV-CGI "$(wc -l < "$EV/web-awcuser-cgi-posts.txt") POSTs to /awcuser/cgi-bin/ in the window. Legitimate portal use also does this; check the sources and times below against your users. Pay most attention to requests before the patch time."
  awk '{print $3}' "$EV/web-awcuser-cgi-posts.txt" | sort | uniq -c | sort -rn | head -n 10 | sed 's/^/        sources: /' | tee -a "$REPORT"
fi
# 3.6 PUT/DELETE/unusual methods, and upload followed by a new /pictures/ file
win '$3 ~ /^(PUT|DELETE|PROPFIND|MKCOL|MOVE|COPY|TRACE|CONNECT|PATCH)$/' | fmt > "$EV/web-unusual-methods.txt"
[ -s "$EV/web-unusual-methods.txt" ] && { finding WARN METHOD "Unusual HTTP methods: $(wc -l < "$EV/web-unusual-methods.txt") requests"; sample "$EV/web-unusual-methods.txt"; }

win '$4 ~ /\/pictures\// && $5 ~ /^2/ && tolower($4) !~ /\.(jpe?g|png|gif|bmp|ico|svg|webp)([?;]|$)/' | fmt | grep -vxF -f "$EV/web-shell-requests.txt" > "$EV/web-pictures-non-image.txt"
[ -s "$EV/web-pictures-non-image.txt" ] && { finding HIGH WEBSHELL-LOG "Successful non-image requests under /pictures/"; sample "$EV/web-pictures-non-image.txt"; }

#------------------------------------------------------------------------------
# 4. MISA-2026-0015 attack surface [L] (inferred from Mitel's lockdown)
#------------------------------------------------------------------------------
section "4. MISA-2026-0015 attack surface [L] (inferred, not published IOCs)"
say "Mitel has published no MISA-2026-0015 IOCs. The lockdown script names these unauthenticated surfaces;"
say "requests to them from outside the LAN before the lockdown went in are worth reviewing."

LD_EPOCH=""
[ -n "$LD_LEVEL" ] && LD_EPOCH=$(stat -c %Y /etc/e-smith/templates-custom/etc/httpd/conf/httpd.conf/99MiCollabLockdown 2>/dev/null)
hunt015() {  # id level description awk-condition
  local id=$1 lvl=$2 desc=$3 cond=$4 f="$EV/web-0015-$1.txt" n
  win "$cond" | fmt > "$f"
  n=$(wc -l < "$f")
  if [ "$n" -gt 0 ]; then
    finding "$lvl" "0015-$id" "$desc: $n request(s)"
    awk '{print $3}' "$f" | sort | uniq -c | sort -rn | head -n 5 | sed 's/^/        sources: /' | tee -a "$REPORT"
    sample "$f" 4
  else
    rm -f "$f"; finding OK "0015-$id" "$desc: none"
  fi
}
# Exchange push notification servlet: XXE with text/xml bodies (body/content type not in access logs)
hunt015 EXCHNOTIF WARN "POSTs to /ucs/ExchangeNotif (lockdown: unauthenticated XXE with XML bodies; legit Exchange Online/Graph also posts here)" \
  '$3=="POST" && tolower($4) ~ /^\/+ucs\/+exchangenotif/'
# Native chat attachment upload / download (CLAB-7772) - always blocked by the lockdown
hunt015 IMFILES HIGH "Requests to native chat attachment paths /ucs/im or /ucs/fs/ucs/im (lockdown blocks for every source)" \
  'tolower($4) ~ /^\/+(ucs\/+fs\/+)?ucs\/+im([\/;?]|$)/'
# Unauthenticated JSON servlets the lockdown denies
hunt015 JSONOPEN HIGH "JsonOpenServlet / JsonLoginCheckerServlet (unauthenticated; lockdown denies)" \
  '$4 ~ /JsonOpenServlet|JsonLoginCheckerServlet/'
# Path-parameter / traversal tricks (also CVE-2024-41713 style ..;/)
hunt015 TRAVERSAL HIGH "Path-parameter or traversal tricks (;/..;  ..;/  %2e%2e  %252e  JsonServlet;)" \
  'tolower($4) ~ /(\.\.;|;\/\.\.|%2e%2e|%252e|\.\.%2f|%2f\.\.|jsonservlet;|\/\/\.\.\/)/'
# Account lookup endpoint - enumeration shows as volume and GETs
hunt015 CLAUTH WARN "GET/HEAD to /ucs/v1/clauthstatus or /ucs/ws/service/password (lockdown allows POST only)" \
  '$3!="POST" && $4 ~ /^\/+ucs\/+(v1\/+clauthstatus|ws\/+service\/+password)/'
win '$3=="POST" && $4 ~ /^\/+ucs\/+v1\/+clauthstatus/' | "$AWK" -F'|' '{print strftime("%Y-%m-%d",$1), $2}' | sort | uniq -c | awk '$1>=200' > "$EV/web-0015-clauth-volume.txt"
[ -s "$EV/web-0015-clauth-volume.txt" ] && { finding WARN "0015-CLAUTHVOL" "200+ clauthstatus POSTs from one source in a day (possible account enumeration)"; sample "$EV/web-0015-clauth-volume.txt"; }
# Admin consoles and APIs that should never be reached from outside
hunt015 ADMIN WARN "Admin/API paths hit (server-manager, Keycloak master/admin, swagger, ucs/peer, ucs/fs/dn, ReconcileWizard, npm-admin, npm-pwg)" \
  '$5 !~ /^(403|404)$/ && $4 ~ /^\/+(server-manager|ucs\/+keycloak\/+(admin|realms\/+master)|ucs\/+(rest|unauth)\/+api\/+swagger|ucs\/+peer|ucs\/+fs\/+(dn|notif)|ReconcileWizard|npm-admin|npm-pwg|ucsconfig|mslrest|massat|Bulkuserprovisioning)/'

if [ -n "$LD_EPOCH" ]; then
  say "Lockdown installed $(date -d "@$LD_EPOCH" '+%F %T'). Hits after that time should show 403; anything else means the rules are not effective."
fi

# Quarantined / current chat attachments: look for scripts and executables
for d in /opt/intertel/data/im/files /opt/intertel/data/im-quarantine; do
  [ -d "$d" ] || continue
  find "$d" -type f 2>/dev/null | while IFS= read -r f; do
    t=$(ftype "$f")
    case "$f|$t" in
      *.jsp\|*|*.jspx\|*|*.asp\|*|*.php\|*|*.sh\|*|*.py\|*|*.pl\|*|*.war\|*|*.jar\|*|*.class\|*|*ELF*|*script*|*"Java archive"*|*"Zip archive"*)
        echo "$f | $t" ;;
    esac
  done > "$EV/im-attachments-suspicious.txt"
  if [ -s "$EV/im-attachments-suspicious.txt" ]; then
    finding HIGH "0015-IMFILES" "Script/executable/archive files among chat attachments in $d"
    sample "$EV/im-attachments-suspicious.txt" 10
    cut -d'|' -f1 "$EV/im-attachments-suspicious.txt" | sed 's/ *$//' | while IFS= read -r f; do preserve "$f"; done
  fi
done

#------------------------------------------------------------------------------
# 5. Web shells and planted files on disk [A][G]
#------------------------------------------------------------------------------
section "5. Web shells and planted files on disk"
SCRIPT_EXT_RE='\.(asp|aspx|jsp|jspx|php[0-9]?|phtml|cgi|pl|py|sh|war|jar|class|so|exp)$'

# 5.1 every directory named pictures (AWV stores user pictures there)
PICDIRS=$(find / -xdev \( -path /proc -o -path /sys -o -path /dev -o -path /run -o -path "$OUT" -o -path /usr/share/doc -o -path /usr/share/texlive \
           -o -path /usr/share/texmf -o -path /usr/share/icons -o -path /usr/share/backgrounds -o -path '/usr/lib*/python*' \) -prune \
           -o -type d -iname pictures -print 2>/dev/null)
: > "$EV/pictures-findings.txt"
for d in $PICDIRS; do
  find "$d" -type f 2>/dev/null | while IFS= read -r f; do
    if echo "$f" | grep -Eiq "$SCRIPT_EXT_RE"; then
      echo "SCRIPT   $f"
    else
      if have file; then
        t=$(ftype "$f")
        case "$t" in *image*|*bitmap*|*icon*|empty) ;; *) echo "NONIMAGE $f | $t" ;; esac
      elif ! echo "$f" | grep -Eiq '\.(jpe?g|png|gif|bmp|ico|svg|webp)$'; then
        echo "NONIMAGE $f | (extension only)"
      fi
    fi
  done >> "$EV/pictures-findings.txt"
  find "$d" -mindepth 1 -type d \( -iname '*java*' -o -iname 'tmp' -o -iname 'lib' -o -iname 'bin' -o -iname '.*' \) 2>/dev/null | sed 's/^/DIR      /' >> "$EV/pictures-findings.txt"
done
say "pictures directories: ${PICDIRS:-none found}"
if grep -q '^SCRIPT' "$EV/pictures-findings.txt"; then
  finding CRIT WEBSHELL-DISK "Script files inside a pictures directory ([A]: shell.asp web shell)"
  sample "$EV/pictures-findings.txt" 15
elif [ -s "$EV/pictures-findings.txt" ]; then
  finding HIGH WEBSHELL-DISK "Non-image files or working directories inside a pictures directory ([A]: Java working dirs). Check they belong."
  sample "$EV/pictures-findings.txt" 15
  grep -E '^(SCRIPT|NONIMAGE)' "$EV/pictures-findings.txt" | head -n 200 | sed -E 's/^[A-Z]+ +//; s/ \| .*//' | while IFS= read -r f; do preserve "$f"; done
else
  finding OK WEBSHELL-DISK "Pictures directories hold only images"
fi

# 5.2 shell.asp / shell.jsp / t.cgi anywhere
if [ "$QUICK" -eq 0 ]; then
  find / -xdev \( -path /proc -o -path /sys -o -path "$OUT" \) -prune -o -type f \( -iname 'shell.asp' -o -iname 'shell.jsp' -o -iname 'shell.aspx' -o -iname 't.cgi' \) -print 2>/dev/null > "$EV/shell-names.txt"
  if [ -s "$EV/shell-names.txt" ]; then
    finding CRIT WEBSHELL-DISK "Files named like the web shells in [A]"; sample "$EV/shell-names.txt" 10
    while IFS= read -r f; do preserve "$f"; done < "$EV/shell-names.txt"
  fi
fi

# 5.3 web-served directories (Apache Alias/DocumentRoot, Tomcat webapps): new script files not owned by any RPM
WEBDIRS=$( { grep -hE '^\s*(DocumentRoot|Alias|ScriptAlias)\s' /etc/httpd/conf/httpd.conf /etc/httpd/conf.d/*.conf 2>/dev/null \
            | awk '{print $NF}' | tr -d '"'; \
            find / -xdev \( -path /proc -o -path /sys \) -prune -o -type d -name webapps -print 2>/dev/null; } \
          | while IFS= read -r p; do [ -d "$p" ] && echo "${p%/}"; [ -f "$p" ] && dirname "$p"; done | sort -u)
echo "$WEBDIRS" > "$EV/web-served-dirs.txt"
: > "$EV/webdir-new-scripts.txt"
for d in $WEBDIRS; do
  find "$d" -xdev -type f -newermt "$SINCE" 2>/dev/null | grep -Ei "$SCRIPT_EXT_RE|/[^/.]+$" | head -n 2000
done | sort -u > "$EV/webdir-new-files.tmp"
if [ -s "$EV/webdir-new-files.tmp" ]; then
  # rpm -qf in batches; keep the files no package owns
  xargs -r -d '\n' -n 200 rpm -qf 2>/dev/null < "$EV/webdir-new-files.tmp" | grep 'is not owned by any package' \
    | sed -E 's/^file (.*) is not owned by any package$/\1/' > "$EV/webdir-new-scripts.txt"
fi
rm -f "$EV/webdir-new-files.tmp"
if [ -s "$EV/webdir-new-scripts.txt" ]; then
  finding HIGH WEBDIR "Script/executable files created since $SINCE in web-served directories and owned by no package (Tomcat compiles JSPs into 'work' dirs; check anything else)"
  sample "$EV/webdir-new-scripts.txt" 15
  grep -v '/work/' "$EV/webdir-new-scripts.txt" | head -n 200 | while IFS= read -r f; do preserve "$f"; done
else
  finding OK WEBDIR "No new unowned scripts in web-served directories"
fi

#------------------------------------------------------------------------------
# 6. Attacker tooling, staging and archives [A]
#------------------------------------------------------------------------------
section "6. Attacker tooling and staging files"
STAGE_DIRS="/tmp /var/tmp /dev/shm /root /home /usr/local /opt /var/www /srv"
find $STAGE_DIRS -xdev -type f -newermt "$SINCE" 2>/dev/null | grep -Ev "^$OUT" > "$EV/staging-new-files.tmp"
grep -E "$IOC_FILE_RE" "$EV/staging-new-files.tmp" > "$EV/ioc-files.txt"
find /tmp /var/tmp /dev/shm -xdev -type f 2>/dev/null | grep -Ev "^$OUT" | grep -E "$IOC_FILE_RE" >> "$EV/ioc-files.txt"
sort -u -o "$EV/ioc-files.txt" "$EV/ioc-files.txt"
if [ -s "$EV/ioc-files.txt" ]; then
  finding CRIT IOC-FILE "File names from [A] (roast*.py, mkccache.py, testcreds*.py, relay*.py/.exp, *_batch_*.tgz)"
  sample "$EV/ioc-files.txt" 15
  while IFS= read -r f; do preserve "$f"; done < "$EV/ioc-files.txt"
else
  finding OK IOC-FILE "No [A] tool or archive file names"
fi
# Archives, scripts, binaries and JDBC drivers in temp dirs
find /tmp /var/tmp /dev/shm -xdev -type f \( -iname '*.tgz' -o -iname '*.tar*' -o -iname '*.zip' -o -iname '*.7z' -o -iname '*.py' -o -iname '*.exp' \
     -o -iname '*.sh' -o -iname '*.jar' -o -iname '*.class' -o -iname '*.ccache' -o -iname 'krb5cc*' -o -iname '*.kirbi' -o -perm -u+x \) 2>/dev/null | grep -Ev "^$OUT" \
  | while IFS= read -r f; do printf '%s | %s | %s\n' "$(stat -c '%y %U' -- "$f" | cut -c1-19,36-)" "$f" "$(ftype "$f" | cut -c1-60)"; done \
  | sort > "$EV/tmp-suspicious.txt"
if [ -s "$EV/tmp-suspicious.txt" ]; then
  if grep -Eiq 'jdbc|mysql-connector|postgresql-[0-9]|mssql-jdbc|ojdbc|\.ccache|krb5cc|kirbi|\.tgz' "$EV/tmp-suspicious.txt"; then
    finding HIGH TMP "JDBC drivers, Kerberos tickets or .tgz archives in temp dirs ([A]: DB dump tooling, Kerberoasting, exfil archives)"
  else
    finding WARN TMP "Scripts/executables/archives in temp dirs: $(wc -l < "$EV/tmp-suspicious.txt") (review list)"
  fi
  sample "$EV/tmp-suspicious.txt" 12
fi
find /tmp /var/tmp /dev/shm -xdev -mindepth 1 -maxdepth 3 -type d -name '.*' 2>/dev/null | grep -Ev "^$OUT|/\.(git|X11-unix|ICE-unix|font-unix|XIM-unix|Test-unix)$" > "$EV/tmp-hidden-dirs.txt"
[ -s "$EV/tmp-hidden-dirs.txt" ] && { finding WARN TMP "Hidden directories in temp dirs"; sample "$EV/tmp-hidden-dirs.txt"; }
# Tool binaries present on a voice server that normally has none of them
: > "$EV/tools-present.txt"
for t in sshpass expect smbclient ldapsearch socat ncat nc nmap masscan chisel cloudflared ngrok frpc gost; do
  p=$(command -v "$t" 2>/dev/null) || continue
  owner=$(rpm -qf "$p" 2>/dev/null); [ $? -ne 0 ] && owner="NOT OWNED BY ANY PACKAGE"
  echo "$t -> $p ($owner, $(stat -c %y "$p" | cut -c1-16))" >> "$EV/tools-present.txt"
done
find / -xdev \( -path /proc -o -path /sys \) -prune -o -type d \( -iname 'impacket*' -o -iname 'site-packages' \) -newermt "$SINCE" -print 2>/dev/null >> "$EV/tools-present.txt"
if grep -q 'NOT OWNED\|impacket' "$EV/tools-present.txt"; then
  finding HIGH TOOLS "Offensive tooling present that no package installed"; sample "$EV/tools-present.txt" 10
elif [ -s "$EV/tools-present.txt" ]; then
  finding INFO TOOLS "Network/LDAP/SMB tools present (installed by a package; check that they belong)"; sample "$EV/tools-present.txt" 10
fi
rm -f "$EV/staging-new-files.tmp"

#------------------------------------------------------------------------------
# 7. Running processes and network [A][G]
#------------------------------------------------------------------------------
section "7. Processes and connections"
ps -eo pid,ppid,user,lstart,etime,args --sort=start_time > "$EV/processes.txt" 2>/dev/null
: > "$EV/proc-suspicious.txt"
for p in /proc/[0-9]*; do
  pid=${p#/proc/}
  case "$SELF_PIDS" in *" $pid "*) continue ;; esac
  [ "$(awk '/^PPid:/{print $2}' "$p/status" 2>/dev/null)" = "$$" ] && continue
  exe=$(readlink "$p/exe" 2>/dev/null) || continue
  cwd=$(readlink "$p/cwd" 2>/dev/null)
  cmd=$(tr '\0' ' ' < "$p/cmdline" 2>/dev/null | cut -c1-300)
  why=""
  case "$exe" in *" (deleted)"*) why+="deleted-exe ";; /tmp/*|/var/tmp/*|/dev/shm/*) why+="exe-in-tmp ";; esac
  case "$cwd" in /tmp*|/var/tmp*|/dev/shm*|*pictures*) why+="cwd=$cwd ";; esac
  echo "$cmd" | grep -Eq "$TOOL_RE" && why+="tool "
  echo "$cmd" | grep -Eq '/dev/tcp/|bash -i|sh -i|nohup|while true|curl .*(-T|PUT)|python[0-9.]* -c|perl -e|base64 -d|'"$IOC_IP_RE" && why+="cmdline "
  # a shell whose parent is the web server or tomcat
  pp=$(awk '/^PPid:/{print $2}' "$p/status" 2>/dev/null)
  pexe=$(readlink "/proc/$pp/exe" 2>/dev/null)
  case "$exe|$pexe" in
    */bash\|*httpd*|*/sh\|*httpd*|*/bash\|*java*|*/sh\|*java*|*/python*\|*httpd*|*/python*\|*java*|*/perl\|*httpd*|*/curl\|*java*|*/curl\|*httpd*)
      why+="shell-spawned-by-${pexe##*/} " ;;
  esac
  [ -n "$why" ] && printf '%s pid=%s user=%s exe=%s :: %s\n' "$why" "$pid" "$(stat -c %U "$p" 2>/dev/null)" "$exe" "$cmd" >> "$EV/proc-suspicious.txt"
done
if [ -s "$EV/proc-suspicious.txt" ]; then
  if grep -Eq 'deleted-exe|exe-in-tmp|shell-spawned|cmdline' "$EV/proc-suspicious.txt"; then
    finding CRIT PROC "Suspicious running processes (deleted/temp binaries, shells spawned by httpd/tomcat, reverse-shell or upload command lines)"
  else
    finding HIGH PROC "Offensive or network tools running"
  fi
  sample "$EV/proc-suspicious.txt" 15
else
  finding OK PROC "No suspicious running processes"
fi
# Established outbound sessions to public addresses, with the owning process
awk '/ESTAB/ { if ($1=="tcp" || $1=="tcp6") print $5, $7; else print $5, $6 }' "$EV/connections.txt" \
  | grep -Ev '^(10\.|127\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.|169\.254\.|\[?::1|\[?fe80|\[?fd)' > "$EV/outbound-public.txt"
if [ -s "$EV/outbound-public.txt" ]; then
  finding INFO NET "Established sessions to public addresses: $(wc -l < "$EV/outbound-public.txt") (check against MBG, SIP trunk, CloudLink/*.mitel.io, Microsoft, licensing)"
  awk '{print $1}' "$EV/outbound-public.txt" | sed -E 's/:[0-9]+$//' | sort | uniq -c | sort -rn | head -n 10 | sed 's/^/        /' | tee -a "$REPORT"
  grep -E 'curl|wget|python|perl|bash|sh"|nc"|socat|ssh"' "$EV/outbound-public.txt" > "$EV/outbound-by-shell.txt"
  [ -s "$EV/outbound-by-shell.txt" ] && { finding CRIT NET "Outbound public connection owned by curl/python/shell/nc"; sample "$EV/outbound-by-shell.txt"; }
fi
# Listeners that no package explains (bind shells, tunnels)
sock listen > "$EV/listeners.txt"
grep -E '"(nc|ncat|socat|python[0-9.]*|perl|bash|sh|chisel|cloudflared|ngrok|frpc|gost)"' "$EV/listeners.txt" > "$EV/listeners-suspicious.txt"
[ -s "$EV/listeners-suspicious.txt" ] && { finding CRIT NET "Listening socket owned by a shell/interpreter/tunnel tool"; sample "$EV/listeners-suspicious.txt"; }

#------------------------------------------------------------------------------
# 8. Persistence and accounts [G]
#------------------------------------------------------------------------------
section "8. Persistence and accounts"
awk -F: '$3==0 && $1!="root"' /etc/passwd > "$EV/uid0.txt"
[ -s "$EV/uid0.txt" ] && { finding CRIT ACCOUNT "Extra UID 0 account(s)"; sample "$EV/uid0.txt"; }
for f in /etc/passwd /etc/shadow /etc/group /etc/sudoers; do
  newer_than_since "$f" && finding WARN ACCOUNT "$f changed since $SINCE ($(stat -c %y "$f" | cut -c1-19)). Compare with your change records."
done
ls -1 /etc/sudoers.d 2>/dev/null | while read -r f; do newer_than_since "/etc/sudoers.d/$f" && echo "/etc/sudoers.d/$f"; done > "$EV/sudoers-new.txt"
[ -s "$EV/sudoers-new.txt" ] && { finding HIGH ACCOUNT "New/changed sudoers.d files"; sample "$EV/sudoers-new.txt"; }
# SSH keys
find / -xdev \( -path /proc -o -path /sys \) -prune -o -type f \( -name authorized_keys -o -name authorized_keys2 \) -print 2>/dev/null \
  | while IFS= read -r f; do printf '%s | %s keys | %s\n' "$(stat -c %y "$f" | cut -c1-19)" "$(grep -c . "$f")" "$f"; done > "$EV/authorized-keys.txt"
awk -F' \\| ' -v s="$SINCE" '$1>=s' "$EV/authorized-keys.txt" > "$EV/authorized-keys-new.txt"
[ -s "$EV/authorized-keys-new.txt" ] && { finding HIGH PERSIST "authorized_keys changed since $SINCE"; sample "$EV/authorized-keys-new.txt"; }
while IFS= read -r line; do f=${line##*| }; preserve "$f"; done < "$EV/authorized-keys-new.txt"
# Cron
{ ls -1d /var/spool/cron/* /etc/crontab /etc/cron.d/* /etc/cron.hourly/* /etc/cron.daily/* /etc/cron.weekly/* /etc/cron.monthly/* /etc/anacrontab 2>/dev/null; } \
  | while IFS= read -r f; do
      [ -f "$f" ] || continue
      bad=$(grep -En "curl|wget|/dev/tcp|base64|nohup|python[0-9.]* -c|perl -e|/tmp/|/dev/shm|$IOC_IP_RE|trycloudflare|sslip" "$f" 2>/dev/null | head -n 3)
      new=""; newer_than_since "$f" && new="changed $(stat -c %y "$f" | cut -c1-16)"
      [ -n "$bad$new" ] && { printf '%s %s\n' "$f" "$new"; [ -n "$bad" ] && printf '%s\n' "$bad" | sed 's/^/    /'; }
    done > "$EV/cron-review.txt"
if grep -Eq 'curl|wget|/dev/tcp|base64|nohup|/tmp/|/dev/shm|204\.76' "$EV/cron-review.txt"; then
  finding HIGH PERSIST "Cron entries that download, run from temp dirs or open sockets"; sample "$EV/cron-review.txt" 12
elif [ -s "$EV/cron-review.txt" ]; then
  finding INFO PERSIST "Cron files changed since $SINCE (MiCollab updates also change these)"; sample "$EV/cron-review.txt" 8
fi
# Start-up, preload and profile hooks
if [ -s /etc/ld.so.preload ]; then finding CRIT PERSIST "/etc/ld.so.preload is not empty (library preload rootkit technique)"; tee -a "$REPORT" < /etc/ld.so.preload; preserve /etc/ld.so.preload; fi
find /etc/rc.d/rc.local /etc/rc.local /etc/rc.d/init.d /etc/systemd/system /usr/lib/systemd/system /etc/profile.d /etc/bashrc /etc/profile \
     /root/.bashrc /root/.bash_profile /root/.profile /etc/xinetd.d /etc/e-smith/events/actions -xdev -newermt "$SINCE" -type f 2>/dev/null > "$EV/startup-changed.txt"
if [ -s "$EV/startup-changed.txt" ]; then
  xargs -r -d '\n' rpm -qf < "$EV/startup-changed.txt" 2>/dev/null | grep 'not owned' | sed -E 's/^file (.*) is not owned.*/\1/' > "$EV/startup-unowned.txt"
  grep -Ev 'micollab-lockdown|micollab-chat-block|awc-endpoint-block' "$EV/startup-unowned.txt" > "$EV/startup-unowned-review.txt"
  if [ -s "$EV/startup-unowned-review.txt" ]; then
    finding HIGH PERSIST "Start-up scripts/units/profile hooks changed since $SINCE and owned by no package"
    sample "$EV/startup-unowned-review.txt" 12
    while IFS= read -r f; do preserve "$f"; done < "$EV/startup-unowned-review.txt"
  fi
fi
# MSL custom templates: legitimate for Mitel's mitigations, but also a persistence route
find /etc/e-smith/templates-custom -type f -newermt "$SINCE" 2>/dev/null \
  | grep -Ev '(26AWVBlockEndpoints|99awcBlockEndpoints|90local_chk10BlockAWVPorts|MiCollabLockdown|MiCollabChatBlock|micollab-lockdown)' > "$EV/templates-custom-new.txt"
[ -s "$EV/templates-custom-new.txt" ] && { finding WARN PERSIST "templates-custom fragments added/changed since $SINCE that are not Mitel's mitigations (they are re-applied on every config change)"; sample "$EV/templates-custom-new.txt" 10; }
grep -rEl "$IOC_IP_RE|curl |wget |/dev/tcp|nc -e|bash -i" /etc/e-smith/templates-custom 2>/dev/null > "$EV/templates-custom-bad.txt"
[ -s "$EV/templates-custom-bad.txt" ] && { finding CRIT PERSIST "Download/reverse-shell commands inside templates-custom"; sample "$EV/templates-custom-bad.txt"; }
# New SUID/SGID files
if [ "$QUICK" -eq 0 ]; then
  find / -xdev \( -path /proc -o -path /sys \) -prune -o -type f \( -perm -4000 -o -perm -2000 \) -newermt "$SINCE" -print 2>/dev/null > "$EV/suid-new.txt"
  [ -s "$EV/suid-new.txt" ] && { finding HIGH PERSIST "SUID/SGID files created or changed since $SINCE ([A] escalated to root within 30 min)"; sample "$EV/suid-new.txt"; while IFS= read -r f; do preserve "$f"; done < "$EV/suid-new.txt"; }
fi
# Immutable files (chattr +i is used to protect implants)
if have lsattr; then
  lsattr -R /etc /root /tmp /var/tmp /usr/local/bin 2>/dev/null | awk 'NF>=2 && $1 ~ /^[-a-zA-Z]+$/ && length($1)>=10 && index($1,"i")>0' > "$EV/immutable.txt"
  [ -s "$EV/immutable.txt" ] && { finding WARN PERSIST "Files with the immutable attribute set"; sample "$EV/immutable.txt"; }
fi

#------------------------------------------------------------------------------
# 9. Shell history [A][G]
#------------------------------------------------------------------------------
section "9. Shell history"
: > "$EV/history-hits.txt"
for h in /root/.*history /home/*/.*history /home/e-smith/.*history /var/lib/*/.*history /opt/*/.*history; do
  [ -f "$h" ] || continue
  grep -En "$CMD_RE" "$h" 2>/dev/null | sed "s|^|$h:|" >> "$EV/history-hits.txt"
  [ -L "$h" ] && finding HIGH HISTORY "$h is a symlink to $(readlink "$h") (history suppression)"
done
[ -s /root/.bash_history ] || finding WARN HISTORY "/root/.bash_history is missing or empty (cleared, or never used)"
if [ -s "$EV/history-hits.txt" ]; then
  finding HIGH HISTORY "Shell history contains IOC strings or attacker-style commands"; sample "$EV/history-hits.txt" 15
else
  finding OK HISTORY "No IOC strings in shell history"
fi

#------------------------------------------------------------------------------
# 10. Log tampering [A]: system logs reset, web-shell lines filtered
#------------------------------------------------------------------------------
section "10. Log tampering"
for f in /var/log/messages /var/log/secure /var/log/cron /var/log/httpd/access_log /var/log/httpd/error_log /var/log/wtmp /var/log/btmp /var/log/lastlog /var/log/audit/audit.log; do
  if [ ! -e "$f" ]; then
    case "$f" in */audit.log|*/btmp) ;; *) finding WARN LOGTAMPER "$f does not exist" ;; esac
  elif [ ! -s "$f" ]; then
    finding HIGH LOGTAMPER "$f is empty ($(stat -c %y "$f" | cut -c1-19))"
  fi
done
# The first line of the current log should be close to its last rotation
for f in /var/log/messages /var/log/secure; do
  [ -s "$f" ] || continue
  fl=$(head -n1 "$f" | cut -c1-15); rot=$(ls -1t "$f"-* 2>/dev/null | head -n1)
  say "$f starts at '$fl'; newest rotated copy: ${rot:-none} $( [ -n "$rot" ] && stat -c %y "$rot" | cut -c1-16)"
done
# Gaps of 6h+ in syslog and in web requests inside the window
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
  finding HIGH LOGTAMPER "Gaps of 6 hours or more in /var/log/messages inside the window ([A]: system logs were reset)"; sample "$EV/gaps-messages.txt" 10
else
  finding OK LOGTAMPER "No 6h+ gaps in /var/log/messages"
fi
if [ -s "$WEBALL" ]; then
  awk -F'|' -v s="$SINCE_EPOCH" '$1>=s{print $1}' "$WEBALL" | sort -n \
    | "$AWK" 'NR>1 && $1-p>=21600 { printf "%s -> %s (%.1f h)\n", strftime("%F %T",p), strftime("%F %T",$1), ($1-p)/3600 } { p=$1 }' > "$EV/gaps-web.txt"
  [ -s "$EV/gaps-web.txt" ] && { finding WARN LOGTAMPER "Gaps of 6 hours or more in web requests (normal overnight on quiet systems; suspicious on busy ones)"; sample "$EV/gaps-web.txt" 10; }
  # Requests per day, to spot filtered days
  "$AWK" -F'|' -v s="$SINCE_EPOCH" '$1>=s{print strftime("%Y-%m-%d %a",$1)}' "$WEBALL" | sort | uniq -c | awk '{printf "        %s %s %7d\n",$2,$3,$1}' > "$EV/web-requests-per-day.txt"
  say "Web requests per day (look for dips, especially around 15-17 Nov and after 2 Dec):"
  cat "$EV/web-requests-per-day.txt" | tee -a "$REPORT"
fi
# Logging daemons running
for d in rsyslogd syslogd auditd; do pgrep -x "$d" >/dev/null && say "$d running" ; done
pgrep -x rsyslogd >/dev/null || pgrep -x syslogd >/dev/null || finding HIGH LOGTAMPER "No syslog daemon running"
last -xF -n 50 > "$EV/last.txt" 2>/dev/null
lastb -F -n 200 > "$EV/lastb.txt" 2>/dev/null

#------------------------------------------------------------------------------
# 11. Package integrity [G]
#------------------------------------------------------------------------------
section "11. Package integrity"
if [ "$FULL_RPM" -eq 1 ]; then
  say "Running rpm -Va over every package (slow)..."
  rpm -Va > "$EV/rpm-verify.txt" 2>/dev/null
else
  PKGS=$(rpm -qf /bin/ls /bin/ps /bin/netstat /usr/sbin/ss /bin/login /usr/sbin/sshd /usr/bin/ssh /bin/bash /usr/bin/sudo /usr/bin/find \
         /bin/grep /usr/bin/top /usr/bin/lsof /usr/sbin/httpd /usr/bin/crontab /bin/su /usr/bin/passwd /usr/bin/curl 2>/dev/null | grep -v 'not owned' | sort -u)
  PKGS="$PKGS $(rpm -qa 'awc*' 2>/dev/null | tr '\n' ' ')"
  rpm -V $PKGS > "$EV/rpm-verify.txt" 2>/dev/null
fi
# Changed checksum (5) on binaries and libraries is what matters; config (c) changes are normal
grep -E '^..5' "$EV/rpm-verify.txt" | grep -Ev ' c /' | grep -E ' /(s?bin|usr/s?bin|usr/libexec|lib|lib64|usr/lib|usr/lib64|usr/share/awc|opt)/' > "$EV/rpm-changed-binaries.txt"
if [ -s "$EV/rpm-changed-binaries.txt" ]; then
  finding HIGH INTEGRITY "Packaged binaries/libraries whose checksum no longer matches the RPM (trojanised tools, or a patch that replaced files)"
  sample "$EV/rpm-changed-binaries.txt" 15
  awk '{print $NF}' "$EV/rpm-changed-binaries.txt" | while IFS= read -r f; do preserve "$f"; done
else
  finding OK INTEGRITY "Core system and AWV package files verify"
fi

#------------------------------------------------------------------------------
# 12. Recently changed executables anywhere [G]
#------------------------------------------------------------------------------
if [ "$QUICK" -eq 0 ]; then
  section "12. Executables and scripts changed since $SINCE, owned by no package"
  find / -xdev \( -path /proc -o -path /sys -o -path /dev -o -path /run -o -path "$OUT" -o -path /var/lib/rpm -o -path /var/cache \
       -o -path /opt/intertel/data -o -path /var/spool -o -path /home/e-smith/files \) -prune -o -type f -newermt "$SINCE" \
       \( -perm -u+x -o -iname '*.jsp' -o -iname '*.asp' -o -iname '*.php' -o -iname '*.cgi' -o -iname '*.py' -o -iname '*.pl' -o -iname '*.sh' \
          -o -iname '*.war' -o -iname '*.jar' -o -iname '*.class' -o -iname '*.so*' \) -print 2>/dev/null | head -n 20000 > "$EV/changed-exec.tmp"
  xargs -r -d '\n' -n 200 rpm -qf 2>/dev/null < "$EV/changed-exec.tmp" | grep 'is not owned by any package' \
    | sed -E 's/^file (.*) is not owned by any package$/\1/' \
    | grep -Ev '/(work|temp)/Catalina/|micollab-lockdown|awc-endpoint-block|micollab-ioc-|/root/Micollab|/root/patch' > "$EV/changed-exec-unowned.txt"
  rm -f "$EV/changed-exec.tmp"
  n=$(wc -l < "$EV/changed-exec-unowned.txt")
  if [ "$n" -gt 0 ]; then
    finding WARN CHANGED "$n executable/script files changed since $SINCE that no package owns. Review evidence/changed-exec-unowned.txt (Mitel patch payloads also show up here)."
    sample "$EV/changed-exec-unowned.txt" 15
  else
    finding OK CHANGED "No unowned executables changed since $SINCE"
  fi
fi

#------------------------------------------------------------------------------
# Summary
#------------------------------------------------------------------------------
section "Summary"
say "Critical: $N_CRIT   High: $N_HIGH   Warning: $N_WARN"
if [ "$N_CRIT" -gt 0 ]; then
  say ""
  say "RESULT: INDICATORS OF COMPROMISE FOUND. Treat this server as compromised."
  say "  * Do NOT patch, reboot, clean or rebuild yet. Isolate it at the network level and take a forensic image / VM snapshot first."
  say "  * Follow your incident-response procedure. Mitel KB000129466: contain and investigate before any mitigation or upgrade."
elif [ "$N_HIGH" -gt 0 ]; then
  say ""
  say "RESULT: SUSPICIOUS. Review every HIGH finding before you apply mitigations; take a snapshot first."
elif [ "$N_WARN" -gt 0 ]; then
  say ""
  say "RESULT: No direct indicators. Review the warnings."
else
  say ""
  say "RESULT: No indicators found on this host."
fi
cat <<EOF | tee -a "$REPORT"

Checks this script cannot do on the MiCollab server (do them whatever the result):
  1. MBG / firewall / proxy / WAF logs from $SINCE: requests to /awcuser/cgi-bin/ and /pictures/
     that are missing from the MiCollab access log ([A]: the actor filtered web-shell lines locally).
     Run this script with --log-dir pointing at copies of those logs.
  2. Firewall / netflow: outbound from MiCollab (and MBG) to 204.76.203.204 / .216, *.trycloudflare.com,
     *.sslip.io, api.ipify.org, ifconfig.me; long-lived HTTPS sessions and bursts of short HTTPS uploads.
     TLS cert SHA-256 $IOC_CERT_SHA256.
  3. Domain controllers: the MiCollab LDAP connector account binding to several DCs within minutes,
     LDAPS directory exports, SMB admin-share logons, and bursts of RC4 (0x17) Kerberos service-ticket
     requests (event 4769). If any is found, reset the LDAP connector account and every
     Kerberoastable service account, and rotate admin, SIP trunk and file-share credentials.
  4. Backup and database servers reachable from MiCollab: unexpected logons and t.cgi in web roots ([A]).
  5. MiVB SVI is also in MISA-2026-0015 scope. This script is for MiCollab; review SVI separately.

Indicators: [A] accenture.github.io/cyber-intelligence/micollab-exploitation  [F] fieldeffect.com
[L] inferred from Mitel micollab-lockdown build 3 (KB000129466); not published by Mitel as IOCs.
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
