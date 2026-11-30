#!/bin/bash
# Panoptes-macOS — https://github.com/doug445/Panoptes-macOS
# Copyright (c) 2026 William MacKinnon <spilled-bowline0j@icloud.com>
# SPDX-License-Identifier: MIT
#
# tests/killswitch-regression.sh — the docs/TESTING.md fault-injection matrix, automated.
#
#   sudo /bin/bash tests/killswitch-regression.sh [--log FILE] [--skip-sleep] [--only 1,10,...]
#   sudo /bin/bash tests/killswitch-regression.sh --reboot-prep     then restart the Mac, log in, and:
#   sudo /bin/bash tests/killswitch-regression.sh --reboot-verify   row 12r: the strict block survived
#                                                                    a REAL reboot (then restores)
#
# Runs on the Mac it tests, against the INSTALLED helper. Every row injects its fault,
# checks the fault actually happened, then checks the response. Several rows deliberately
# take this Mac offline (strict policy, blocked WARP edge); the machine puts itself back:
#   * an EXIT trap restores the policy, WARP, the watchdog, /etc/hosts and test pf rules,
#     including after Ctrl-C;
#   * a detached fail-safe does the same after 45 minutes even if this script is killed.
# Row 7 puts the Mac to sleep for ~4 minutes and wakes it with a scheduled wake
# (--skip-sleep leaves it out). Rows that need things this script cannot create — a real
# captive portal, a real reboot, a physical lid — are simulated and say so in the result.
#
# Requires: root, Cloudflare WARP connected, the kill-switch installed, policy open.
# Exit status: the number of failed rows.
set -u
export LC_ALL=C
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
HERE="$(cd "$(dirname "$0")" && pwd -P)"; REPO="$(dirname "$HERE")"

H=/Library/PrivilegedHelperTools/warp-killswitch
STATE=/var/db/warp-killswitch
KSLOG=/var/log/warp-killswitch.log
LABEL=com.cloudflare.1dot1dot1dot1.macos.warp.daemon
WD_PLIST=/Library/LaunchDaemons/local.warp-killswitch.watchdog.plist
WD=system/local.warp-killswitch.watchdog
POLICY_JOB=system/local.warp-killswitch.policy
CLI="/Applications/Cloudflare WARP.app/Contents/Resources/warp-cli"
STRICT_ANCHOR=com.apple/010.panoptes.warp-strict
TEST_ANCHOR=com.apple/000.panoptes-test     # sorts BEFORE the strict anchor, so it bites in strict mode too
RUN_MARK=$STATE/test-in-progress
HOSTS_BAK=$STATE/hosts.test-backup
OUT=/var/log/panoptes-regression.log
SKIP_SLEEP=0; ONLY=""; REBOOT=""
while [ $# -gt 0 ]; do
    case "$1" in
        --log) OUT="$2"; shift ;;
        --skip-sleep) SKIP_SLEEP=1 ;;
        --reboot-prep) REBOOT=prep ;;
        --reboot-verify) REBOOT=verify ;;
        --only) ONLY=",$2,"; shift ;;
        -h|--help) /usr/bin/sed -n '2,/^set -u/p' "$0" | /usr/bin/sed -e '$d' -e 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "unknown argument: $1" >&2; exit 2 ;;
    esac
    shift
done
[ "$(id -u)" -eq 0 ] || { echo "run with sudo" >&2; exit 2; }
[ -x "$H" ] || { echo "kill-switch helper not installed at $H" >&2; exit 2; }
if [ -n "$REBOOT" ]; then : >> "$OUT"; else : > "$OUT"; fi; /bin/chmod 0644 "$OUT"   # the reboot halves append

# ------------------------------------------------------------------- output --
say()  { printf '%s\n' "$*" | /usr/bin/tee -a "$OUT"; }
ROW=""; ROWFAIL=0; RESULTS=""; NFAIL=0
pass() { say "    PASS  $*"; }
fail() { say "    FAIL  $*"; ROWFAIL=1; }
check()     { local d="$1"; shift; if "$@" >/dev/null 2>&1; then pass "$d"; else fail "$d"; fi; }
check_not() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then fail "$d"; else pass "$d"; fi; }
want() { [ -z "$ONLY" ] && return 0; case "$ONLY" in *",$1,"*) return 0 ;; esac; return 1; }
row_begin() { ROW="$1"; ROWFAIL=0; ROW_T0=$(/bin/date +%s); say ""; say "=== [$1] $2"; }
row_end() {
    local t=$(( $(/bin/date +%s) - ROW_T0 )) note="${1:-}"
    if [ "$ROWFAIL" -eq 0 ]; then RESULTS="$RESULTS
$ROW|PASS|${t}s${note:+ — $note}"; else RESULTS="$RESULTS
$ROW|FAIL|${t}s${note:+ — $note}"; NFAIL=$((NFAIL + 1)); fi
}
row_skip() { RESULTS="$RESULTS
$1|SKIP|$2"; say ""; say "=== [$1] SKIPPED — $2"; }

# Run the helper, keep its output in the log, return its exit status.
HRC=0
helper() {
    local out
    out=$("$H" "$@" 2>&1); HRC=$?
    printf '%s\n' "$out" | /usr/bin/sed 's/^/      | /' >> "$OUT"
    say "    helper $* -> rc=$HRC"
    return $HRC
}

# ------------------------------------------------------------------- probes --
phys_iface() {
    local i
    i=$(/sbin/route -n get 162.159.198.2 2>/dev/null | /usr/bin/awk '/interface:/{print $2; exit}')
    case "$i" in ''|utun*|ipsec*|lo*) i=$(/sbin/route -n get default 2>/dev/null | /usr/bin/awk '/interface:/{print $2; exit}') ;; esac
    case "$i" in ''|utun*|ipsec*|lo*) i=en0 ;; esac
    printf '%s' "$i"
}
PHYS=$(phys_iface)
tmo() {
    local s="$1" pid i=0; shift
    "$@" & pid=$!
    while /bin/kill -0 "$pid" 2>/dev/null; do
        [ "$i" -ge $((s * 10)) ] && { /bin/kill -KILL "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; return 124; }
        /bin/sleep 0.1; i=$((i + 1))
    done
    wait "$pid"
}
warp_state() { tmo 8 "$CLI" --accept-tos status 2>/dev/null | /usr/bin/sed "s/$(printf '\033')\[[0-9;]*m//g" | /usr/bin/sed -n 's/^Status update: *//p' | /usr/bin/head -1; }
connected()  { [ "$(warp_state)" = Connected ]; }
web4()       { /usr/bin/curl -4 -s -m 6 -o /dev/null https://example.com; }
web6()       { /usr/bin/curl -6 -s -m 6 -o /dev/null https://example.com; }
ping_cf()    { /sbin/ping -c 1 -t 3 -n 1.1.1.1; }
# raw4: reach the internet with NO DNS involved (ICMP, or HTTPS by address). A "blocked"
# check must not pass merely because name resolution is down, and a "leaks" check must
# not wait on a DNS interceptor that is still backing off after being blocked.
raw4()       { ping_cf || /usr/bin/curl -4 -s -m 5 -o /dev/null https://1.1.1.1/; }
dns53()      { /usr/bin/dig +time=2 +tries=1 +short @9.9.9.9 example.com A | /usr/bin/grep -q .; }
gw()         { /sbin/route -n get default 2>/dev/null | /usr/bin/awk '/gateway:/{print $2; exit}'; }
ping_gw()    { local g; g=$(gw); [ -n "$g" ] && /sbin/ping -c 1 -t 3 -n "$g"; }
portal_http(){ [ "$(/usr/bin/curl -s -m 6 -o /dev/null -w '%{http_code}' http://captive.apple.com)" = 200 ]; }
trace_on()   { /usr/bin/curl -s -m 8 https://www.cloudflare.com/cdn-cgi/trace | /usr/bin/grep -q '^warp=on'; }
warp_utun()  { /sbin/ifconfig | /usr/bin/grep -q 'inet 172\.16\.0\.2 '; }
warp_pf()    { [ -n "$(/sbin/pfctl -a com.cloudflare.warp_svc -sr 2>/dev/null)" ]; }
killed()     { [ -f "$STATE/killed" ]; }
d_disabled() { /bin/launchctl print-disabled system 2>/dev/null | /usr/bin/grep -q "\"$LABEL\" => disabled"; }
wd_running() { /bin/launchctl print "$WD" 2>/dev/null | /usr/bin/grep -q 'state = running'; }
strict_on()  { /sbin/pfctl -a "$STRICT_ANCHOR" -sr 2>/dev/null | /usr/bin/grep -q '^block drop out quick all'; }
pf_enabled() { /sbin/pfctl -s info 2>/dev/null | /usr/bin/grep -q '^Status: Enabled'; }
enforced()   { "$H" status 2>/dev/null | /usr/bin/grep -q 'policy     : strict (fail-closed) — enforced'; }
log_mark()   { /usr/bin/wc -l < "$KSLOG" | /usr/bin/tr -d ' '; }
log_since()  { /usr/bin/tail -n +"$(( $1 + 1 ))" "$KSLOG"; }
log_has()    { log_since "$1" | /usr/bin/grep -qE "$2"; }
# wait_until SECONDS CMD... — poll every 2 s
wait_until() { local s="$1" t; shift; t=$(( $(/bin/date +%s) + s )); while [ "$(/bin/date +%s)" -lt "$t" ]; do "$@" >/dev/null 2>&1 && return 0; /bin/sleep 2; done; "$@" >/dev/null 2>&1; }
offline()    { ! ping_cf && ! web4; }
dns_snapshot() {
    /usr/sbin/networksetup -listallnetworkservices 2>/dev/null | /usr/bin/tail -n +2 | /usr/bin/sed 's/^\*//' | while IFS= read -r s; do
        printf '%s: %s\n' "$s" "$(/usr/sbin/networksetup -getdnsservers "$s" 2>/dev/null | /usr/bin/tr '\n' ' ')"
    done
}
# capture_leaks MODE CMD... — run CMD while capturing IP on $PHYS, print every
# OUTBOUND packet the mode does not allow. pf drops blocked packets before the bpf tap, so
# an empty result means nothing left the interface, not merely that nothing was answered.
#   tunnel: LAN, multicast and the Cloudflare edge are fine (the tunnel is up)
#   strict: only the Cloudflare edge, DHCP and IPv6 neighbour discovery may leave
capture_leaks() {
    local mode="$1" cap me tp; shift
    cap=$(/usr/bin/mktemp); me=$(/usr/sbin/ipconfig getifaddr "$PHYS" 2>/dev/null)
    me6=" $(/sbin/ifconfig "$PHYS" 2>/dev/null | /usr/bin/awk '/inet6 /{sub(/%.*/,"",$2); printf "%s ", $2}')"
    /usr/sbin/tcpdump -nn -q -l -i "$PHYS" 'ip or ip6' > "$cap" 2>/dev/null & tp=$!
    /bin/sleep 1; "$@" >/dev/null 2>&1; /bin/sleep 2
    /bin/kill "$tp" 2>/dev/null; wait "$tp" 2>/dev/null
    /usr/bin/wc -l < "$cap" | /usr/bin/tr -d ' ' > "$STATE/test-capcount"   # callers run this in $(...)
    /bin/cp "$cap" "$STATE/test-capture"
    /usr/bin/awk -v me="$me" -v me6="$me6" -v mode="$mode" '
        $2=="IP"||$2=="IP6" {
            s=$3; d=$5; sub(/:$/,"",d); dp=""
            if ($2=="IP") { n=split(s,a,"."); s=a[1]"."a[2]"."a[3]"."a[4]; n=split(d,b,"."); d=b[1]"."b[2]"."b[3]"."b[4]; if (n==5) dp=b[5] }
            else { if (match(d,/\.[0-9]+$/)) dp=substr(d,RSTART+1); sub(/\.[0-9]+$/,"",s); sub(/\.[0-9]+$/,"",d) }
            if ($2=="IP" && s!=me && s!="0.0.0.0") next                  # outbound only
            if ($2=="IP6" && index(me6, " " s " ")==0) next             # outbound only
            if (d ~ /^162\.159\./ || d ~ /^2606:4700:/) next             # the WARP edge
            if (dp=="67" || dp=="547" || $0 ~ /ICMP6/) next                # DHCP, DHCPv6, ND
            if (mode=="tunnel" && d ~ /^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.|169\.254\.|22[4-9]\.|23[0-9]\.|255\.255\.255\.255)/) next
            if (mode=="tunnel" && d ~ /^(fe80:|ff[0-9a-f][0-9a-f]:)/) next
            print
        }' "$cap"
    /bin/rm -f "$cap"
}
probe_burst() {   # a little of everything that must not leave in strict mode
    local n="pks$RANDOM$RANDOM.example.org"
    /usr/bin/nc -z -G 2 162.159.36.1 443      # ALLOWED (WARP edge): proves the capture sees this interface
    /usr/bin/curl -4 -s -m 4 -o /dev/null https://example.com
    /usr/bin/curl -6 -s -m 4 -o /dev/null https://example.com
    /sbin/ping -c 1 -t 2 -n 1.1.1.1
    /usr/bin/dig +time=2 +tries=1 @9.9.9.9 "$n" A
    /usr/bin/dig +time=2 +tries=1 @1.1.1.1 "$n" A
    /usr/bin/curl -s -m 4 -o /dev/null http://captive.apple.com
    ping_gw
}
pf_diag() {
    say "    -- pf diagnostics --"
    { echo "main ruleset:"; /sbin/pfctl -sr 2>/dev/null
      echo "com.apple anchors:"; /sbin/pfctl -a com.apple -s Anchors 2>/dev/null
      echo "WARP anchor com.cloudflare.warp_svc:"; /sbin/pfctl -a com.cloudflare.warp_svc -sr 2>/dev/null
      for a in $(/sbin/pfctl -a com.cloudflare.warp_svc -s Anchors 2>/dev/null); do echo "  sub-anchor $a:"; /sbin/pfctl -a "$a" -sr 2>/dev/null; done
      echo "strict anchor:"; /sbin/pfctl -a "$STRICT_ANCHOR" -sr 2>/dev/null
      echo "states to the WARP edge:"; /sbin/pfctl -ss 2>/dev/null | /usr/bin/grep -cE '162\.159\.|2606:4700:'
      echo "warp-cli status:"; warp_state
    } 2>&1 | /usr/bin/sed 's/^/      ~ /' >> "$OUT"
}
all_dhcp() { dns_snapshot | /usr/bin/grep -v "aren't any" | /usr/bin/grep -q . && return 1; return 0; }

# WARP's edge, as the helper knows it, plus the endpoint in use right now.
edge_list() {
    /usr/bin/sed -n '/^STRICT_WARP_EDGE="/,/"$/p' "$H" | /usr/bin/sed -e 's/^STRICT_WARP_EDGE=//' -e 's/"//g' | /usr/bin/tr -s ' \n' '\n\n'
    tmo 8 "$CLI" --accept-tos tunnel stats 2>/dev/null | /usr/bin/grep -i endpoint \
        | /usr/bin/grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}|\[[0-9A-Fa-f:]+\]' | /usr/bin/tr -d '[]'
}
EDGE=""; EDGE_TOK=""
edge_block() {
    [ -n "$EDGE" ] || EDGE=$(edge_list | /usr/bin/grep . | /usr/bin/sort -u)
    { for d in $EDGE; do printf 'block drop out quick from any to %s\n' "$d"; done; } | /sbin/pfctl -q -a "$TEST_ANCHOR" -f - 2>/dev/null
    # Hold our own pf enable reference while the block is up: in the open policy WARP's is
    # the only one, and heal's `disconnect` would switch pf (and this block) off with it —
    # the third run's 4+6 "recovered" straight through the block that way.
    [ -n "$EDGE_TOK" ] || EDGE_TOK=$(/sbin/pfctl -E 2>&1 | /usr/bin/sed -n 's/.*[Tt]oken *: *\([0-9][0-9]*\).*/\1/p' | /usr/bin/head -1)
    /sbin/pfctl -q -k 0.0.0.0/0 >/dev/null 2>&1; /sbin/pfctl -q -k ::/0 >/dev/null 2>&1
    say "    (WARP edge blocked in $TEST_ANCHOR: $(printf '%s ' $EDGE))"
}
edge_unblock() {
    /sbin/pfctl -q -a "$TEST_ANCHOR" -F all >/dev/null 2>&1
    [ -n "$EDGE_TOK" ] && /sbin/pfctl -q -X "$EDGE_TOK" >/dev/null 2>&1
    EDGE_TOK=""
}

wd_stop()  { /bin/launchctl bootout "$WD" >/dev/null 2>&1; /bin/sleep 1; }
wd_start() { wd_running || /bin/launchctl bootstrap system "$WD_PLIST" >/dev/null 2>&1; wait_until 10 wd_running; }
ensure_up() {
    connected && return 0
    say "    (restoring: WARP not connected — helper up / connect)"
    if killed; then helper up; else tmo 20 "$CLI" --accept-tos connect >/dev/null 2>&1; fi
    wait_until 40 connected
}

PORTAL_PIDS=""
portal_start() {
    /bin/cp -p /etc/hosts "$HOSTS_BAK"
    printf '127.0.0.1 detectportal.firefox.com\n::1 detectportal.firefox.com\n127.0.0.1 connectivitycheck.gstatic.com\n::1 connectivitycheck.gstatic.com\n' >> /etc/hosts
    /usr/bin/dscacheutil -flushcache; /usr/bin/killall -HUP mDNSResponder
    local fam addr
    for fam in 4 6; do
        [ "$fam" = 4 ] && addr=127.0.0.1 || addr=::1
        ( while [ -f "$RUN_MARK" ]; do
              printf 'HTTP/1.1 302 Found\r\nLocation: http://192.0.2.1/login\r\nContent-Length: 0\r\nConnection: close\r\n\r\n' \
                  | /usr/bin/nc -"$fam" -l "$addr" 80 >/dev/null 2>&1
          done ) &
        PORTAL_PIDS="$PORTAL_PIDS $!"
    done
    wait_until 10 sh -c "/usr/sbin/lsof -nP -iTCP:80 -sTCP:LISTEN 2>/dev/null | /usr/bin/grep -q nc"
}
portal_diag() {
    say "    -- portal diagnostics --"
    { echo "listeners on :80:"; /usr/sbin/lsof -nP -iTCP:80 -sTCP:LISTEN 2>/dev/null
      echo "resolution:"; /usr/bin/dscacheutil -q host -a name detectportal.firefox.com
      echo "/etc/hosts tail:"; /usr/bin/tail -4 /etc/hosts
      echo "curl -v:"; /usr/bin/curl -sv -m 5 -o /dev/null http://detectportal.firefox.com/success.txt 2>&1 | /usr/bin/head -15
    } 2>&1 | /usr/bin/sed 's/^/      ~ /' >> "$OUT"
}
portal_stop() {
    local p
    for p in $PORTAL_PIDS; do /usr/bin/pkill -P "$p" >/dev/null 2>&1; /bin/kill "$p" >/dev/null 2>&1; done
    PORTAL_PIDS=""
    /usr/bin/pkill -f 'nc -[46] -l .* 80' >/dev/null 2>&1
    if [ -f "$HOSTS_BAK" ]; then /bin/cp -p "$HOSTS_BAK" /etc/hosts && /bin/rm -f "$HOSTS_BAK"; /usr/bin/dscacheutil -flushcache; /usr/bin/killall -HUP mDNSResponder; fi
}

# ------------------------------------------------------------- restore all --
FROZEN=""; FS_PID=""; CAFF_PID=""; TMPD=""; FAKE_SW=""
OWNER="${SUDO_USER:-$(/usr/bin/stat -f%Su /dev/console)}"
# The options this Mac's kill-switch was installed with, read off what exists — every
# reinstall (row 14, cleanup, the fail-safe) uses them, never the defaults.
KEEP=""
[ -f "$WD_PLIST" ] || KEEP="$KEEP --no-watchdog"
[ -f /Library/LaunchDaemons/local.warp-killswitch.sleepwatcher.plist ] || KEEP="$KEEP --no-sleep-hook"
OHOME=$(/usr/bin/dscl . -read "/Users/$OWNER" NFSHomeDirectory 2>/dev/null | /usr/bin/awk '{print $2}')
[ -f "${OHOME:-/Users/$OWNER}/Library/Application Support/xbar/plugins/security-toggle.5s.sh" ] || KEEP="$KEEP --no-menu"
ORIG_POLICY=$("$H" policy 2>/dev/null | /usr/bin/sed -n 's/^policy: //p')
cleanup() {
    trap '' INT TERM
    say ""; say "=== restoring"
    [ -n "$FROZEN" ] && /bin/kill -CONT "$FROZEN" >/dev/null 2>&1
    portal_stop
    edge_unblock
    [ -n "$FAKE_SW" ] && /bin/rm -f "$FAKE_SW"
    [ -f "$STATE/strict-allow.test-backup" ] && /bin/mv -f "$STATE/strict-allow.test-backup" "$STATE/strict-allow"
    [ -n "$TMPD" ] && /bin/rm -rf "$TMPD"
    if [ ! -x "$H" ]; then
        say "    helper missing — reinstalling the kill-switch component"
        # shellcheck disable=SC2086  # $KEEP is a list of flags
        /bin/bash "$REPO/components/warp-killswitch/install.sh" --user "$OWNER" $KEEP >> "$OUT" 2>&1
    fi
    [ "$("$H" policy 2>/dev/null | /usr/bin/head -1)" = "policy: ${ORIG_POLICY:-open}" ] || helper policy "${ORIG_POLICY:-open}"
    wd_start
    ensure_up
    /bin/rm -f "$RUN_MARK"
    # The fail-safe ignores TERM on purpose (to outlive a Ctrl-C), so stop it with KILL.
    [ -n "$FS_PID" ] && { /usr/bin/pkill -KILL -P "$FS_PID" >/dev/null 2>&1; /bin/kill -KILL "$FS_PID" >/dev/null 2>&1; }
    [ -n "$CAFF_PID" ] && /bin/kill "$CAFF_PID" >/dev/null 2>&1
    say "    final: $("$H" status 2>/dev/null | /usr/bin/grep -E 'warp-cli|policy|internet|egress' | /usr/bin/tr -s ' ' | /usr/bin/tr '\n' ';')"
    summary
}
summary() {
    say ""; say "=================== RESULTS ($(/bin/hostname -s), $(/usr/sbin/sysctl -n hw.model), macOS $(/usr/bin/sw_vers -productVersion) $(/usr/bin/sw_vers -buildVersion), $(/bin/date '+%F %T'))"
    printf '%s\n' "$RESULTS" | /usr/bin/grep . | while IFS='|' read -r r v n; do say "$(printf '  %-4s %-4s %s' "$r" "$v" "$n")"; done
    say "  failed rows: $NFAIL"
}
trap 'cleanup; exit $NFAIL' EXIT
trap 'say "    interrupted"; exit $NFAIL' INT TERM

# --------------------------------------------------------------- preflight --
say "Panoptes-macOS kill-switch regression — $(/bin/date '+%F %T')  log: $OUT"

# --------------------------------------------- row 12r: a REAL reboot, in two halves --
# prep: strict policy + WARP torn down (so nothing but the boot job can bring the block
# back), remember this boot, and leave the Mac blocked on purpose for the restart.
# verify (after the restart): the block, pf and our pf reference are there before anything
# else touched them, nothing leaves en0 — then the Mac is put back (open policy, WARP up).
REBOOT_MARK=$STATE/test-reboot-pending
boot_id() { /usr/sbin/sysctl -n kern.bootsessionuuid; }   # the helper's notion of "this boot"
same_boot_as() { [ "$(boot_id)" = "$1" ]; }
if [ "$REBOOT" = prep ]; then
    trap - EXIT
    connected || { say "WARP must be Connected first"; exit 2; }
    [ "$ORIG_POLICY" = open ] || { say "policy must be open first"; exit 2; }
    helper policy strict; [ "$HRC" -eq 0 ] || { say "policy strict failed"; helper policy open; exit 1; }
    helper down
    boot_id > "$REBOOT_MARK"
    say ""
    say "Prepared: policy STRICT, WARP torn down — this Mac is now OFFLINE on purpose."
    say "Restart it now (Apple menu › Restart). After logging in, run:"
    say "    cd $REPO && sudo /bin/bash tests/killswitch-regression.sh --reboot-verify --log $OUT"
    say "If anything goes wrong, this restores everything by hand:"
    say "    sudo warp-killswitch policy open && sudo warp-killswitch up"
    exit 0
fi
if [ "$REBOOT" = verify ]; then
    [ -f "$REBOOT_MARK" ] || { trap - EXIT; say "no --reboot-prep marker: run --reboot-prep, restart, then this"; exit 2; }
    ORIG_POLICY=open          # put the Mac back on open whatever happens below
    echo $$ > "$RUN_MARK"
    ONLY=",none,"             # the trap's summary is all we want; no other row runs
    row_begin "12r" "Strict policy survives a REAL reboot"
    check_not "fault: the Mac really restarted (boot session changed)" same_boot_as "$(/bin/cat "$REBOOT_MARK")"
    check "still torn down (killed) — only the boot job could have restored the block" killed
    check "pf enabled" pf_enabled
    check "block rule loaded" strict_on
    check "our pf reference is from THIS boot" same_boot_as "$(/usr/bin/awk '{print $1}' "$STATE/pf-token" 2>/dev/null)"
    check "status: enforced" enforced
    check_not "IPv4 blocked (raw IP)" raw4
    leaks=$(capture_leaks strict probe_burst); CAPTURED=$(/bin/cat "$STATE/test-capcount" 2>/dev/null || echo 0)
    check "fault check: the capture on $PHYS is live (our allowed probe to the WARP edge was seen)" /usr/bin/grep -q '> 162\.159\.36\.1\.443' "$STATE/test-capture"
    if [ -z "$leaks" ]; then pass "nothing else left $PHYS during web/ICMP/DNS/LAN probes ($CAPTURED packets captured)"
    else fail "packets left en0 outside the tunnel:"; printf '%s\n' "$leaks" | /usr/bin/head -10 | /usr/bin/sed 's/^/          /' | /usr/bin/tee -a "$OUT"; fi
    [ "$ROWFAIL" -eq 0 ] || pf_diag
    row_end "real reboot"
    /bin/rm -f "$REBOOT_MARK" "$STATE/test-capcount" "$STATE/test-capture"
    exit "$NFAIL"            # the EXIT trap restores: policy open, WARP up, watchdog
fi
[ -f "$RUN_MARK" ] && { say "a previous run left $RUN_MARK — remove it if no run is active"; trap - EXIT; exit 2; }
connected || { say "WARP must be Connected before the run (status: $(warp_state))"; trap - EXIT; exit 2; }
[ "$ORIG_POLICY" = open ] || { say "policy must be open before the run (is: $ORIG_POLICY)"; trap - EXIT; exit 2; }
killed && { say "kill-switch is killed — Rebuild first"; trap - EXIT; exit 2; }
RUN_ID="$$-$(/bin/date +%s)"; echo "$RUN_ID" > "$RUN_MARK"
# Fail-safe, detached from this shell's signals: if the run is still marked in 45 minutes,
# put the Mac back on the open policy with WARP up and no test rules.
( trap '' INT HUP TERM; /bin/sleep 2700
  if [ "$(/bin/cat "$RUN_MARK" 2>/dev/null)" = "$RUN_ID" ]; then
      /usr/bin/pkill -CONT -x CloudflareWARP
      /sbin/pfctl -q -a "$TEST_ANCHOR" -F all
      [ -f "$HOSTS_BAK" ] && /bin/cp -p "$HOSTS_BAK" /etc/hosts && /bin/rm -f "$HOSTS_BAK"
      [ -f "$STATE/strict-allow.test-backup" ] && /bin/mv -f "$STATE/strict-allow.test-backup" "$STATE/strict-allow"
      [ -f /opt/homebrew/sbin/sleepwatcher ] && /usr/bin/grep -q EXECUTED-AS-ROOT /opt/homebrew/sbin/sleepwatcher && /bin/rm -f /opt/homebrew/sbin/sleepwatcher
      # shellcheck disable=SC2086
      [ -x "$H" ] || /bin/bash "$REPO/components/warp-killswitch/install.sh" --user "$OWNER" $KEEP
      "$H" policy open; "$H" up
      /bin/launchctl print "$WD" >/dev/null 2>&1 || /bin/launchctl bootstrap system "$WD_PLIST"
      /bin/rm -f "$RUN_MARK"
  fi ) >/dev/null 2>&1 &
FS_PID=$!
/usr/bin/caffeinate -i -w $$ & CAFF_PID=$!     # no idle sleep during the run (row 7 sleeps explicitly)
say "baseline: $("$H" status 2>/dev/null | /usr/bin/grep -E 'warp-cli|policy|watchdog' | /usr/bin/tr -s ' ' | /usr/bin/tr '\n' ';')"

# ===================================================================== rows ==
if want 1 || want 9; then
    row_begin "1+9" "WARP disconnect/reconnect + DNS restoration after forced teardown"
    before=$(dns_snapshot); say "    DNS before: $(printf '%s' "$before" | /usr/bin/tr '\n' ';')"
    t=$(/bin/date +%s); helper down; check "down rc 0" [ "$HRC" -eq 0 ]; say "    down took $(( $(/bin/date +%s) - t ))s"
    check "state killed" killed
    check_not "no WARP pf rules" warp_pf
    check_not "no utun with 172.16.0.2" warp_utun
    check "daemon disabled (survives reboot)" d_disabled
    check "plain internet works (captive.apple.com 200)" portal_http
    check "DNS dropped to DHCP on every service" all_dhcp
    t=$(/bin/date +%s); helper up; check "up rc 0" [ "$HRC" -eq 0 ]; say "    up took $(( $(/bin/date +%s) - t ))s"
    check "Connected" connected
    check "warp=on at the edge" trace_on
    after=$(dns_snapshot)
    check "DNS restored byte-identical on every service" [ "$before" = "$after" ]
    row_end
fi

if want 2; then
    row_begin 2 "WARP daemon crash (kill -9)"
    m=$(log_mark); pid=$(/usr/bin/pgrep -x CloudflareWARP | /usr/bin/head -1)
    [ -n "$pid" ] && /bin/kill -9 "$pid"
    check "fault: daemon pid $pid is gone (≤ 5 s to be reaped)" wait_until 5 sh -c "! /bin/kill -0 $pid"
    check "launchd restarted it and WARP is Connected again (≤ 40 s)" wait_until 40 connected
    check "new daemon pid" sh -c "[ -n \"\$(/usr/bin/pgrep -x CloudflareWARP)\" ] && [ \"\$(/usr/bin/pgrep -x CloudflareWARP | /usr/bin/head -1)\" != $pid ]"
    check "warp=on" trace_on
    check_not "watchdog took no action" log_has "$m" 'healing|TEARDOWN'
    row_end
fi

if want 8; then
    row_begin 8 "IPv4 and IPv6 leak checks with the tunnel up"
    check "IPv4: warp=on" trace_on
    t6=$(/usr/bin/curl -6 -s -m 8 https://www.cloudflare.com/cdn-cgi/trace | /usr/bin/grep '^warp=')
    if [ -z "$t6" ]; then pass "IPv6: no v6 path at all (nothing to leak)"; elif [ "$t6" = warp=on ]; then pass "IPv6: warp=on"; else fail "IPv6: $t6 — v6 bypasses the tunnel"; fi
    browse() { for u in https://example.com https://www.apple.com https://www.wikipedia.org https://github.com https://www.google.com; do /usr/bin/curl -s -m 6 -o /dev/null "$u"; done; /usr/bin/dig +short apple.com; }
    leaks=$(capture_leaks tunnel browse); CAPTURED=$(/bin/cat "$STATE/test-capcount" 2>/dev/null || echo 0)
    check "capture saw traffic (fault check: $CAPTURED packets on $PHYS)" [ "$CAPTURED" -gt 0 ]
    if [ -z "$leaks" ]; then pass "no outbound packet on $PHYS to anything but the LAN, multicast or the Cloudflare edge"
    else fail "packets bypassed the tunnel:"; printf '%s\n' "$leaks" | /usr/bin/head -10 | /usr/bin/sed 's/^/          /' | /usr/bin/tee -a "$OUT"; fi
    row_end
fi

if want 3; then
    row_begin 3 "Frozen daemon and leftover routes (kill -STOP)"
    wd_stop
    pid=$(/usr/bin/pgrep -x CloudflareWARP | /usr/bin/head -1); /bin/kill -STOP "$pid"; FROZEN=$pid
    check "fault: daemon $pid is stopped (state T)" sh -c "/bin/ps -o state= -p $pid | /usr/bin/grep -q T"
    check "fault: tunnel is dead" wait_until 30 offline
    check "fault: WARP artifacts still present" sh -c "/sbin/ifconfig | /usr/bin/grep -q 'inet 172.16.0.2 '"
    t=$(/bin/date +%s); helper heal manual; say "    heal took $(( $(/bin/date +%s) - t ))s"
    check "heal rc 0" [ "$HRC" -eq 0 ]
    check "hard teardown: state killed" killed
    check "DNS untouched (no dns-swapped marker)" sh -c "[ ! -f $STATE/dns-swapped ]"
    check "online after teardown" "$H" verify
    check_not "no utun with 172.16.0.2 left" warp_utun
    /bin/kill -CONT "$pid" >/dev/null 2>&1; FROZEN=""
    helper up; check "rebuilt: Connected" wait_until 30 connected
    wd_start
    row_end
fi

if want 4 || want 6; then
    row_begin "4+6" "Persistent dead tunnel / stuck Connecting, then heal's reconnect-retry branch (open policy)"
    wd_stop
    edge_block
    check "fault: tunnel is dead" wait_until 40 offline
    seen=""; for _ in 1 2 3 4 5 6 7 8 9 10 11 12; do seen="$seen $(warp_state | /usr/bin/tr ' ' '_')"; /bin/sleep 5; done
    say "    WARP status over 60 s:$seen"
    check "fault: tunnel stayed dead for 60 s (WARP did not recover by itself)" offline
    m=$(log_mark); helper heal manual
    check "heal rc 4 (WARP left off)" [ "$HRC" -eq 4 ]
    check "heal took the soft-reset path" log_has "$m" 'soft reset'
    check "heal retried connect once" log_has "$m" 'retrying WARP connect once'
    check "plain internet works with WARP left off" web4
    check_not "not marked killed (the user did not tear it down)" killed
    edge_unblock
    tmo 20 "$CLI" --accept-tos connect >/dev/null 2>&1
    check "edge unblocked: reconnects" wait_until 40 connected
    wd_start
    row_end "stuck state observed:$(printf '%s' "$seen" | /usr/bin/tr ' ' '\n' | /usr/bin/sort | /usr/bin/uniq -c | /usr/bin/awk '{printf " %s×%s", $2, $1}')"
fi

if want 5; then
    row_begin 5 "Captive-portal recovery (SIMULATED: /etc/hosts + local 302 portal)"
    wd_stop
    edge_block
    check "fault: tunnel is dead" wait_until 40 offline
    portal_start
    check "fault: probe URL now answers 302" wait_until 10 sh -c "[ \"\$(/usr/bin/curl -s -m 5 -o /dev/null -w '%{http_code}' http://detectportal.firefox.com/success.txt)\" = 302 ]"
    [ "$ROWFAIL" -eq 0 ] || portal_diag
    m=$(log_mark); helper heal manual
    check "heal rc 3 (captive portal)" [ "$HRC" -eq 3 ]
    check "heal logged the portal" log_has "$m" 'CAPTIVE PORTAL'
    check_not "WARP left disconnected for the login" connected
    portal_stop; edge_unblock
    tmo 20 "$CLI" --accept-tos connect >/dev/null 2>&1
    check "after 'login': reconnects" wait_until 40 connected
    wd_start
    row_end "simulated portal; a real one is still worth a manual check"
fi

if want 10 || want 11 || want 12 || want 13 || want 14; then
    row_begin 10 "Strict policy: block holds with WARP down"
    helper policy strict
    check "policy strict rc 0 and verified" [ "$HRC" -eq 0 ]
    check "status: enforced" enforced
    check "online through the tunnel with the block up" wait_until 20 web4
    check "WARP endpoint learned" sh -c "[ -s $STATE/strict-endpoints ]"
    helper down
    check "down rc 0" [ "$HRC" -eq 0 ]
    check "fault: WARP torn down (killed, no utun)" sh -c "[ -f $STATE/killed ] && ! /sbin/ifconfig | /usr/bin/grep -q 'inet 172.16.0.2 '"
    check_not "IPv4 blocked (raw IP, no DNS)" raw4
    check_not "IPv6 web blocked" web6
    check_not "ICMP to 1.1.1.1 blocked" ping_cf
    check_not "LAN gateway blocked" ping_gw
    check_not "captive.apple.com blocked" portal_http
    # A local DNS interceptor (AdGuard for Mac, a VPN's DNS proxy) can ANSWER a query from
    # cache without anything leaving the Mac, so the proof is at packet level.
    dns53 && say "    (a DNS answer came back — from a local interceptor's cache; checking the wire)"
    leaks=$(capture_leaks strict probe_burst); CAPTURED=$(/bin/cat "$STATE/test-capcount" 2>/dev/null || echo 0)
    check "fault check: the capture on $PHYS is live (our allowed probe to the WARP edge was seen)" /usr/bin/grep -q '> 162\.159\.36\.1\.443' "$STATE/test-capture"
    if [ -z "$leaks" ]; then pass "nothing else left $PHYS during web/ICMP/DNS/LAN probes ($CAPTURED packets captured)"
    else fail "packets left $PHYS outside the tunnel:"; printf '%s\n' "$leaks" | /usr/bin/head -10 | /usr/bin/sed 's/^/          /' | /usr/bin/tee -a "$OUT"; fi
    check "status still: enforced" enforced
    [ "$ROWFAIL" -eq 0 ] || pf_diag
    row_end

    row_begin "10b" "Strict policy: a malformed strict-allow entry never turns the block off (code review)"
    wd_stop
    /bin/cp -p "$STATE/strict-allow" "$STATE/strict-allow.test-backup" 2>/dev/null
    printf '192.168.77.0/24\n192.168.1.0/244\n999.1.1.1\n::::\n' > "$STATE/strict-allow"
    /bin/rm -f "$STATE/refused-strict-allow"
    /sbin/pfctl -q -a "$STRICT_ANCHOR" -F all >/dev/null 2>&1
    check_not "fault: block removed so enforce must rebuild it from the bad file" strict_on
    m=$(log_mark); helper enforce
    check "block loaded despite the bad entries" strict_on
    check "the valid entry made it in" sh -c "/sbin/pfctl -a $STRICT_ANCHOR -sr | /usr/bin/grep -q '192.168.77.0/24'"
    check "the invalid entries were reported" log_has "$m" 'ignoring invalid entries'
    check_not "IPv4 still blocked (raw IP)" raw4
    if [ -f "$STATE/strict-allow.test-backup" ]; then /bin/mv -f "$STATE/strict-allow.test-backup" "$STATE/strict-allow"; else /bin/rm -f "$STATE/strict-allow"; fi
    helper enforce; /sbin/pfctl -q -a "$STRICT_ANCHOR" -F all >/dev/null 2>&1; helper enforce
    wd_start
    row_end

    row_begin 11 "Strict policy: block holds with WARP daemon dead AND watchdog stopped"
    wd_stop
    /usr/bin/pkill -9 -x CloudflareWARP >/dev/null 2>&1; /bin/sleep 2
    check "fault: no WARP daemon process" sh -c "! /usr/bin/pgrep -x CloudflareWARP"
    check "fault: watchdog not running" sh -c "! /bin/launchctl print $WD >/dev/null 2>&1"
    check "pf still enabled (our own reference)" pf_enabled
    check "block rule still loaded" strict_on
    check_not "IPv4 still blocked (raw IP)" raw4
    check_not "ICMP still blocked" ping_cf
    wd_start
    row_end

    row_begin "12a" "Strict policy: watchdog re-asserts a removed block"
    /sbin/pfctl -q -a "$STRICT_ANCHOR" -F all >/dev/null 2>&1
    # checked at once: the watchdog may legitimately re-apply it within seconds
    check_not "fault: block removed" strict_on
    check "watchdog re-applied it (≤ 30 s)" wait_until 30 strict_on
    check_not "IPv4 blocked again (raw IP)" raw4
    row_end

    row_begin "12b" "Strict policy: boot job re-applies the block (SIMULATED reboot: anchor + pf reference dropped, policy job kickstarted)"
    wd_stop
    /sbin/pfctl -q -a "$STRICT_ANCHOR" -F all >/dev/null 2>&1
    tok=$(/usr/bin/awk '{print $2}' "$STATE/pf-token" 2>/dev/null)
    case "$tok" in ''|*[!0-9]*) ;; *) /sbin/pfctl -q -X "$tok" >/dev/null 2>&1 ;; esac
    /bin/rm -f "$STATE/pf-token"
    check "fault: block gone — plain internet leaks (raw IP)" wait_until 10 raw4
    /bin/launchctl kickstart -k "$POLICY_JOB" >/dev/null 2>&1
    check "boot job loaded the block (≤ 20 s)" wait_until 20 strict_on
    check "pf enabled with a fresh reference" sh -c "/sbin/pfctl -s info | /usr/bin/grep -q '^Status: Enabled' && [ -s $STATE/pf-token ]"
    check_not "IPv4 blocked (raw IP)" raw4
    wd_start
    row_end "kickstarted boot job; a real reboot is still worth one manual check"

    row_begin 13 "Strict policy: tunnel comes back THROUGH the block; strict heal never fails open"
    helper up
    check "up rc 0" [ "$HRC" -eq 0 ]
    check "Connected" wait_until 20 connected
    check "warp=on" trace_on
    check "browsing works" web4
    check "status still: enforced (block never lifted)" enforced
    [ "$ROWFAIL" -eq 0 ] || pf_diag
    wd_stop
    edge_block
    check "fault: tunnel is dead" wait_until 40 offline
    # Code review: under the block the ARP-forcing probe never leaves, so an expired gateway
    # entry used to read as "link down" and strict heal stopped healing for good.
    /usr/sbin/arp -d "$(gw)" >/dev/null 2>&1
    lk=$("$H" status 2>/dev/null | /usr/bin/grep '^  link')
    say "    gateway ARP entry deleted; helper now says:$lk"
    check "link still judged up with the gateway's ARP entry gone" sh -c "printf '%s' \"\$1\" | /usr/bin/grep -q 'link       : ok'" _ "$lk"
    m=$(log_mark); helper heal manual
    check_not "heal did not give up as 'link layer down'" log_has "$m" 'link layer down'
    check "strict heal rc 4 (still blocked, will retry)" [ "$HRC" -eq 4 ]
    check "heal used the strict path" log_has "$m" 'STRICT policy'
    check_not "plain internet stays BLOCKED (fail-closed, raw IP)" raw4
    edge_unblock
    # WARP can sit in its "Unable" back-off for a while after a long block; strict mode's
    # answer is to keep retrying (the watchdog does every 60 s), so allow up to 3 heals.
    tries=0
    while [ "$tries" -lt 3 ]; do
        tries=$((tries + 1)); helper heal manual
        [ "$HRC" -eq 0 ] && break
        /bin/sleep 10
    done
    check "edge back: strict heal reconnects (heal attempts: $tries of 3)" [ "$HRC" -eq 0 ]
    check "Connected" wait_until 30 connected
    check "still enforced" enforced
    wd_start
    row_end

    row_begin 14 "Strict → open releases the block; uninstall from strict leaves no block"
    helper policy open
    check "policy open rc 0" [ "$HRC" -eq 0 ]
    check_not "strict anchor empty" strict_on
    check "pf token released" sh -c "[ ! -f $STATE/pf-token ]"
    /bin/sleep 22    # two watchdog ticks: the 2026-11-29 race re-applied the block right here
    check_not "watchdog did not bring the block back under the open policy" strict_on
    helper down; check "open + down: plain internet works" "$H" verify; check "web" web4
    helper up; check "Connected" wait_until 20 connected
    helper policy strict; check "strict again" strict_on
    say "    reinstall options:${KEEP:- (defaults)}"
    /bin/bash "$REPO/components/warp-killswitch/install.sh" --uninstall --user "$OWNER" >> "$OUT" 2>&1
    check "uninstalled: helper gone" sh -c "[ ! -e $H ]"
    check_not "uninstalled: no strict block left" strict_on
    check "uninstalled: web works" web4
    # shellcheck disable=SC2086  # $KEEP is a list of flags
    /bin/bash "$REPO/components/warp-killswitch/install.sh" --user "$OWNER" $KEEP >> "$OUT" 2>&1
    check "reinstalled: helper back" test -x "$H"
    check "reinstalled: policy open" sh -c "\"$H\" policy | /usr/bin/grep -q '^policy: open'"
    case "$KEEP" in *--no-watchdog*) ;; *) check "reinstalled: watchdog running" wait_until 10 wd_running ;; esac
    check "Connected" wait_until 30 connected
    row_end
fi

if want 15; then
    row_begin 15 "Root-execution trust: tampered warp-cli and user-writable sleepwatcher are refused"
    TMPD=$(/usr/bin/mktemp -d /private/var/root/pks-test.XXXXXX)          # root-only parent chain
    /bin/cp /usr/bin/true "$TMPD/warp-cli"; /usr/bin/codesign -fs - "$TMPD/warp-cli" >/dev/null 2>&1
    /usr/bin/sed "s|^WARP_APP_CLI=.*|WARP_APP_CLI=\"$TMPD/warp-cli\"|" "$H" > "$TMPD/ks-badsig"
    out=$(/bin/bash "$TMPD/ks-badsig" status 2>&1)
    check "ad-hoc-signed warp-cli in a root-only dir: REFUSED (signature)" sh -c "printf '%s' \"\$1\" | /usr/bin/grep -q 'REFUSED.*not validly signed by Cloudflare'" _ "$out"
    uw=$(/usr/bin/mktemp -d /private/var/tmp/pks-test.XXXXXX)              # /private/var/tmp is world-writable
    /bin/cp "$CLI" "$uw/warp-cli"
    check "fault: the copied warp-cli is still validly Cloudflare-signed" /usr/bin/codesign --verify --strict -R='anchor apple generic and certificate leaf[subject.OU] = "68WVV388M8"' "$uw/warp-cli"
    /usr/bin/sed "s|^WARP_APP_CLI=.*|WARP_APP_CLI=\"$uw/warp-cli\"|" "$H" > "$TMPD/ks-userdir"
    out=$(/bin/bash "$TMPD/ks-userdir" status 2>&1)
    check "genuine warp-cli in a user-writable dir: REFUSED (path)" sh -c "printf '%s' \"\$1\" | /usr/bin/grep -q 'REFUSED.*writable by a non-root user'" _ "$out"
    /bin/rm -rf "$uw"
    check "the installed helper still trusts the real one" sh -c "\"$H\" status | /usr/bin/grep -q 'warp-cli   : .*trusted: Cloudflare'"
    sbin_owner=$(/usr/bin/stat -f %Su /opt/homebrew/sbin 2>/dev/null || true)
    if [ -n "$sbin_owner" ] && [ "$sbin_owner" != root ]; then
        FAKE_SW=/opt/homebrew/sbin/sleepwatcher
        if [ -e "$FAKE_SW" ]; then
            fail "a real sleepwatcher exists at $FAKE_SW — not overwriting it"; FAKE_SW=""
        else
            printf '#!/bin/sh\ntouch %s/EXECUTED-AS-ROOT\nexit 1\n' "$TMPD" > "$FAKE_SW"; /bin/chmod 755 "$FAKE_SW"
            /bin/rm -f "$STATE/refused-sleepwatcher"      # else a repeat run would not log the refusal again
            m=$(log_mark); tmo 15 "$H" sleepwatcher; rc=$?
            check "helper sleepwatcher exited cleanly (rc 0, so launchd will not loop)" [ "$rc" -eq 0 ]
            check_not "the user-writable sleepwatcher was NOT executed" test -e "$TMPD/EXECUTED-AS-ROOT"
            check "refusal logged" log_has "$m" 'REFUSED: /opt/homebrew/sbin/sleepwatcher'
            /bin/rm -f "$FAKE_SW"; FAKE_SW=""
        fi
    else
        say "    (no user-owned /opt/homebrew/sbin on this Mac — sleepwatcher refusal not exercised)"
    fi
    /bin/rm -f "$STATE/refused-warp-cli" "$STATE/test-capcount" "$STATE/test-capture"
    row_end
fi

if want 7; then
    if [ "$SKIP_SLEEP" -eq 1 ]; then
        row_skip 7 "--skip-sleep"
    else
        row_begin 7 "Actual sleep/wake (pmset sleepnow + scheduled wake ~4 min later)"
        wd_start
        ensure_up
        wake=$(/bin/date -v+4M '+%m/%d/%y %H:%M:%S')
        /usr/bin/pmset schedule wake "$wake" >/dev/null 2>&1
        say "    the Mac sleeps in 10 s and wakes itself at $wake — leave the lid open"
        /bin/sleep 10
        [ -n "$CAFF_PID" ] && /bin/kill "$CAFF_PID" >/dev/null 2>&1    # no sleep assertion in the way
        m=$(log_mark); t0=$(/bin/date +%s)
        pm=$(/usr/bin/pmset sleepnow 2>&1)
        /bin/sleep 30
        slept=$(( $(/bin/date +%s) - t0 ))
        if [ "$slept" -le 150 ] && [ -t 0 ]; then
            say "    pmset sleepnow did not sleep this Mac (${pm:-no output}; assertions: $(/usr/bin/pmset -g | /usr/bin/sed -n 's/^ *sleep *//p'))."
            say "    >>> Put it to sleep yourself NOW — Apple menu › Sleep, or close the lid — and wake it after"
            say "    >>> at least 3 minutes. Waiting up to 10 minutes for the wake..."
            m=$(log_mark); waited=0; slept=0
            while [ "$waited" -lt 600 ]; do
                t=$(/bin/date +%s); /bin/sleep 5; g=$(( $(/bin/date +%s) - t ))
                [ "$g" -gt 150 ] && { slept=$g; break; }
                waited=$((waited + 5))
            done
        fi
        /usr/bin/pmset schedule cancel wake "$wake" >/dev/null 2>&1
        /usr/bin/caffeinate -i -w $$ & CAFF_PID=$!
        check "fault: the Mac actually slept (wall-clock gap ${slept}s)" [ "$slept" -gt 150 ]
        check "watchdog detected the wake (≤ 120 s)" wait_until 120 log_has "$m" 'woke from sleep'
        check "watchdog verified the tunnel after wake" wait_until 90 log_has "$m" 'wake: (tunnel already healthy|tunnel verified up)'
        check "Connected" connected
        check "warp=on" trace_on
        row_end "real system sleep"
    fi
fi

exit "$NFAIL"
