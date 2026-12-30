#!/bin/bash
# Panoptes-macOS — https://github.com/doug445/Panoptes-macOS
# Copyright (c) 2026 William MacKinnon <spilled-bowline0j@icloud.com>
# SPDX-License-Identifier: MIT
#
# Checks the man pages: one for every command, clean in mandoc, naming every command,
# option and action the code accepts, installed by install.sh and removed by uninstall.sh.
#
# Installs only into a temporary home, with sudo and launchctl stubbed: nothing on this
# Mac changes, and no password is needed. macOS only; needs a bash >= 4 from the package
# manager (the tools do).   Usage: bash tests/man-test.sh
set -u
export LC_ALL=C
cd "$(dirname "$0")/.." || exit 1

fail=0
bad() { echo "FAIL: $*"; fail=1; }
tmp="$(mktemp -d)" || exit 1
trap 'rm -rf "$tmp"' EXIT

# has PAGE WORD — the page, without its markup, contains WORD as a whole word
has() { sed -e 's/\\f[BIR]//g' -e 's/\\-/-/g' "$1" | grep -qE -- "(^|[^A-Za-z0-9_-])$2([^A-Za-z0-9_-]|\$)"; }

# ── One page per command, and no page without a command ──────────────────
# Commands are the files without an extension, plus the zsh files and the menu plugin.
cmds="$(for f in $(find components -type f ! -name '*.*') components/checkdns/*.zsh components/menubar/*.sh; do
    f="${f##*/}"; echo "${f%%.*}"; done | sort)"
pages="$(for p in man/*; do p="${p##*/}"; echo "${p%.[0-9]}"; done | sort)"
[ "$cmds" = "$pages" ] || bad "commands and pages differ: $(diff <(echo "$cmds") <(echo "$pages") | grep '^[<>]' | tr '\n' ' ')"

# ── The page itself ──────────────────────────────────────────────────────
for p in man/*; do
    f="${p##*/}"; sec="${f##*.}"; name="${f%.[0-9]}"
    out="$(mandoc -T lint -W warning "$p" 2>&1 </dev/null)"; [ -z "$out" ] || bad "$out"
    th="$(sed -n 's/\\-/-/g; s/^\.TH \([^ ]*\) \([^ ]*\) .*/\1 \2/p' "$p")"
    [ "$th" = "$(echo "$name" | tr '[:lower:]' '[:upper:]') $sec" ] || bad "$p: .TH says '$th'"
    sed -n '/^\.SH NAME/{n;s/\\-/-/g;p;}' "$p" | grep -qE "^$name(, [a-z0-9_-]+)* - ." || bad "$p: bad NAME line"
    grep -A1 '^\.SH AUTHOR' "$p" | grep -q '^William MacKinnon ' || bad "$p: no AUTHOR"
    for ref in $(sed -e 's/\\f[BIR]//g' -e 's/\\-/-/g' "$p" | grep -oE '[a-z][a-z0-9.-]*\([0-9]\)' | sort -u); do
        r="${ref%(*}"; s="${ref##*(}"
        ls "man/$r".[0-9] >/dev/null 2>&1 || continue
        [ -f "man/$r.${s%)}" ] || bad "$p refers to $ref, which does not exist"
    done
done

# ── What the code accepts is in the page ─────────────────────────────────
ks=components/warp-killswitch/warp-killswitch
words="$(sed -n '/^case "\${1:-}" in/,/^esac/p' "$ks" | grep -oE '^    [a-z][a-z-]*\)' | tr -d ' )')
$(grep -oE -- '--(keep-dns|fast)' "$ks" | sort -u)"
[ "$(echo "$words" | wc -l)" -ge 14 ] || bad "could not read the commands of warp-killswitch"
for w in $words; do has man/warp-killswitch.8 "$w" || bad "warp-killswitch.8 does not mention $w"; done

words="$(sed -n '/^case "\${1:-}" in/,/^esac/p' components/menubar/security-toggle.5s.sh | grep -oE '^  [a-z_]+\)' | tr -d ' )')"
[ -n "$words" ] || bad "could not read the actions of security-toggle"
for w in $words; do has man/security-toggle.1 "$w" || bad "security-toggle.1 does not mention $w"; done

aliases="$(sed -nE 's/^(alias|function) ([a-z0-9_]+).*/\2/p; s/^([a-z0-9_]+)\(\).*/\1/p' components/checkdns/network-aliases.zsh)"
[ -n "$aliases" ] || bad "could not read network-aliases.zsh"
for w in $aliases; do has man/network-aliases.1 "$w" || bad "network-aliases.1 does not mention $w"; done

# ── install.sh puts them in place, uninstall.sh takes them away ──────────
mkdir -p "$tmp/home" "$tmp/stub"
# `sudo -v` / `sudo -n true` succeed; anything else "fails" without running.
# shellcheck disable=SC2016  # $1 belongs to the stub
printf '#!/bin/sh\ncase "$1" in -v|-n) exit 0 ;; esac\nexit 1\n' > "$tmp/stub/sudo"
printf '#!/bin/sh\nexit 0\n' > "$tmp/stub/launchctl"
chmod +x "$tmp/stub/sudo" "$tmp/stub/launchctl"
sandbox() { env HOME="$tmp/home" PATH="$tmp/stub:$PATH" "$@" </dev/null >"$tmp/log" 2>&1; }
M="$tmp/home/.local/share/man"
where() { MANPATH="$M" man -w "$1" </dev/null 2>/dev/null; }

mkdir -p "$M/man1"; echo "someone else's" > "$M/man1/scan.1"
sandbox ./install.sh --only netwatch,netcheck,probesource,shell || { cat "$tmp/log"; bad "install.sh failed"; }
for n in netwatch nettop netcheck probesource checkdns network-aliases; do
    cmp -s "man/$n.1" "$M/man1/$n.1" || bad "install.sh did not install $n.1"
    [ -n "$(where "$n")" ] || bad "man does not find $n"
done
for n in $aliases; do
    case "$n" in arp|route) [ ! -e "$M/man1/$n.1" ] || bad "$n.1 would hide the system's page"; continue ;; scan) continue ;; esac
    [ "$(readlink "$M/man1/$n.1")" = network-aliases.1 ] || bad "no link for $n.1"
    [ -n "$(where "$n")" ] || bad "man does not find $n"
done
[ "$(cat "$M/man1/scan.1")" = "someone else's" ] || bad "install.sh replaced a page that is not ours"
sandbox ./install.sh --only netcheck,shell || bad "a second install.sh failed"

# These two installers need root or the macOS 27 defect; check that they name their pages.
grep -q '^put_man warp-killswitch 8' components/warp-killswitch/install.sh || bad "warp-killswitch.8 is not installed"
grep -q '^    put_man security-toggle 1' components/warp-killswitch/install.sh || bad "security-toggle.1 is not installed"
grep -q 'cp "$MAN_PAGE"' components/macos27-netfix/install.sh || bad "arp-cache-dump.1 is not installed"
cp man/arp-cache-dump.1 "$M/man1/"
sandbox sh components/macos27-netfix/uninstall.sh
[ ! -e "$M/man1/arp-cache-dump.1" ] || bad "netfix/uninstall.sh leaves arp-cache-dump.1"

sandbox ./uninstall.sh || { cat "$tmp/log"; bad "uninstall.sh failed"; }
left="$(find "$M" ! -type d ! -name scan.1)"
[ -z "$left" ] || bad "uninstall.sh leaves behind: $left"
[ -f "$M/man1/scan.1" ] || bad "uninstall.sh removed a page that is not ours"

[ "$fail" -eq 0 ] && echo "man pages: all checks passed"
exit "$fail"
