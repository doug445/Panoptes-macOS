#!/bin/bash
# Panoptes-macOS — https://github.com/doug445/Panoptes-macOS
# Copyright (c) 2026 William MacKinnon <spilled-bowline0j@icloud.com>
# SPDX-License-Identifier: MIT
#
# One check for each bug that must not come back. Commands the tools call are stubbed
# where the answer matters; nothing on this Mac changes and no root is needed. macOS only;
# needs a bash >= 4 from the package manager.   Usage: bash tests/tools-test.sh
set -u
export LC_ALL=C
cd "$(dirname "$0")/.." || exit 1
[ "$(id -u)" -ne 0 ] || { echo "run as your normal user, not root" >&2; exit 1; }

fail=0
bad() { echo "FAIL: $*"; fail=1; }
tmp="$(mktemp -d)" || exit 1
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/stub" "$tmp/home/.local/share/netwatch"
stub() { printf '#!/bin/sh\n%s\n' "$2" > "$tmp/stub/$1"; chmod +x "$tmp/stub/$1"; }
B4=""; for b in /opt/homebrew/bin/bash /opt/local/bin/bash /usr/local/bin/bash; do [ -x "$b" ] && { B4=$b; break; }; done
[ -n "$B4" ] || { echo "needs a bash >= 4 from Homebrew or MacPorts" >&2; exit 1; }
run() { env HOME="$tmp/home" PATH="$tmp/stub:$PATH" "$@" </dev/null; }

# warp-killswitch: a mistyped --keep-dns was ignored, and DNS went to DHCP
/bin/bash components/warp-killswitch/warp-killswitch down --kep-dns >/dev/null 2>"$tmp/err"
[ $? -eq 2 ] && grep -q 'kep-dns' "$tmp/err" || bad "warp-killswitch down accepts an unknown option"

# install.sh: --only without a list installed everything. sudo is stubbed to fail first, so
# that if the bug is back the installer stops at its password prompt and installs nothing.
stub sudo 'exit 1'
for o in --only --skip; do
    run ./install.sh "$o" 2>&1 | grep -q -e "$o needs a list" || bad "install.sh $o without a list goes on"
done

stub curl 'exit 6'; stub whois 'exit 1'; stub log 'exit 0'
# nettop: the host column repeated the address and never held a name
echo '[2026-01-01 00:00:00] DROP src=192.0.2.7 proto=TCP dpt=22' > "$tmp/home/.local/share/netwatch/events.log"
stub dscacheutil 'case "$*" in *"-a ip_address 192.0.2.7") echo "name: probe.example" ;; *) echo "name: 192.0.2.7" ;; esac'
run "$B4" components/netwatch/nettop 2>/dev/null | grep -q 'probe\.example$' || bad "nettop does not show the host name"

# netcheck: a failed lookup (dig exits 9) ended the report at the DNS section, and the
# ARP-cache agent alone counted as a running netwatch
stub dig 'exit 9'
stub launchctl 'case "$*" in list) echo "- 0 com.netwatch.arpcache" ;; *) exit 113 ;; esac'
run "$B4" components/netcheck/netcheck >"$tmp/out" 2>"$tmp/err" || bad "netcheck fails when DNS is down: $(cat "$tmp/err")"
grep -q 'Public IP' "$tmp/out" || bad "netcheck stops before the end when DNS is down"
grep -A1 'NETWATCH MONITOR' "$tmp/out" | grep -q 'Not running' || bad "netcheck takes com.netwatch.arpcache for netwatch"

# ...and so did any other command that failed, such as lsof when nothing listens
for c in lsof networksetup scutil arp route ifconfig nvram csrutil diskutil spctl fdesetup profiles plutil \
         sysctl ioreg warp-cli arp-scan dscacheutil host; do stub "$c" 'exit 1'; done
run "$B4" components/netcheck/netcheck >"$tmp/out" 2>"$tmp/err" || bad "netcheck fails when its commands do: $(cat "$tmp/err")"
grep -q 'Public IP' "$tmp/out" || bad "netcheck stops before the end when its commands fail"

# probesource: its nettop test ran the suite's own nettop, which comes first on PATH
grep -q 'sudo -n /usr/bin/nettop ' components/probesource/probesource || bad "probesource does not call Apple's nettop by path"

# resolve: for a host name, "Reverse" was the last line of the forward answer
stub dscacheutil 'echo "name: a.example"; echo "ip_address: 192.0.2.8"'
# shellcheck disable=SC2016  # $1 belongs to the stub
stub host 'case "$1" in 192.0.2.8) echo "8.2.0.192.in-addr.arpa domain name pointer b.example." ;; *) echo "wrong" ;; esac'
run zsh -fc 'source components/checkdns/network-aliases.zsh; resolve a.example' | grep -q '^Reverse: .*b\.example' || bad "resolve does not look the address up"

[ "$fail" -eq 0 ] && echo "tools: all checks passed"
exit "$fail"
