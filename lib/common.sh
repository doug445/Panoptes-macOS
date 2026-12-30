#!/bin/bash
# Panoptes-macOS — https://github.com/doug445/Panoptes-macOS
# Copyright (c) 2026 William MacKinnon <spilled-bowline0j@icloud.com>
# SPDX-License-Identifier: MIT
#
# lib/common.sh — helpers shared by install.sh, lib/pkg.sh and the component installers.
# Sourced, never executed. Stock bash 3.2 only. Safe to source more than once.
#
#   red/grn/ylw MSG   coloured line        hdr MSG   section banner
#   die MSG           red ERROR + exit 1   have CMD  0 if CMD is on PATH
#   root_only_chain PATH
#       0 if PATH is not a symlink and PATH plus every directory above it is root-owned
#       and neither group- nor world-writable. This is the test anything root runs without
#       a password (a sudoers target, a LaunchDaemon program, the kill-switch helper and
#       its directory) must pass: a user who can write any link in the chain can replace
#       the file and run their own code as root.
#   man_put SRCDIR MANROOT NAME...   install man pages (0644, no root)
#   man_drop MANROOT NAME...         remove them
#       A page that names further commands on its NAME line (network-aliases) gets a link
#       for each, so `man myip` works. A link of ours is recognised by where it points; a
#       page of that name from anywhere else is never touched.

red() { printf '\033[31m%s\033[0m\n' "$*"; }
grn() { printf '\033[32m%s\033[0m\n' "$*"; }
ylw() { printf '\033[33m%s\033[0m\n' "$*"; }
hdr() { printf '\n\033[1;36m══ %s ══\033[0m\n' "$*"; }
die() { red "ERROR: $*"; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

root_only_chain() {
    local p="$1" mode
    [ -e "$p" ] || return 1
    [ -L "$p" ] && return 1
    while :; do
        [ "$(/usr/bin/stat -f %u "$p")" = 0 ] || return 1
        mode=$(/usr/bin/stat -f %Lp "$p")
        case "$mode" in *[2367]?|*?[2367]) return 1 ;; esac   # group- or world-writable
        [ "$p" = / ] && return 0
        p=$(/usr/bin/dirname "$p")
    done
}

man_drop() {
    local root="$1" name f l; shift
    for name in "$@"; do
        for f in "$root"/man[0-9]/"$name".[0-9]; do
            [ -e "$f" ] || [ -L "$f" ] || continue
            for l in "${f%/*}"/*; do
                if [ -L "$l" ] && [ "$(/usr/bin/readlink "$l")" = "${f##*/}" ]; then /bin/rm -f "$l"; fi
            done
            /bin/rm -f "$f"
        done
    done
    return 0
}
man_put() {
    local src="$1" root="$2" name page file sec dir other rc=0; shift 2
    for name in "$@"; do
        page=""
        for file in "$src/$name".[0-9]; do [ -f "$file" ] && page="$file"; done
        [ -n "$page" ] || { red "  no man page for $name in $src"; rc=1; continue; }
        file="${page##*/}"; sec="${file##*.}"; dir="$root/man$sec"
        man_drop "$root" "$name"              # also drops links for names the page no longer has
        /bin/mkdir -p "$dir" && /usr/bin/install -m 0644 "$page" "$dir/$file" || { rc=1; continue; }
        for other in $(/usr/bin/sed -n '/^\.SH NAME/{n;s/ \\- .*//;s/\\-/-/g;s/,//g;p;}' "$page"); do
            [ "$other" = "$name" ] || [ -e "$dir/$other.$sec" ] || /bin/ln -s "$file" "$dir/$other.$sec" || rc=1
        done
    done
    return $rc
}
