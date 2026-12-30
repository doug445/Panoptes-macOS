#!/bin/bash
# Panoptes-macOS — https://github.com/doug445/Panoptes-macOS
# Copyright (c) 2026 William MacKinnon <spilled-bowline0j@icloud.com>
# SPDX-License-Identifier: MIT
# Panoptes-macOS — uninstall.sh
#
# Removes what install.sh put in place. Run as your normal user.
#
#   ./uninstall.sh          remove Panoptes itself (conservative — the default)
#   ./uninstall.sh --full   then walk through everything the default run leaves behind,
#                           one prompt per item, each defaulting to NO
#
# Removed by default: warp-killswitch (helper, watchdog, re-dispatch and policy daemons,
# sudoers; resets the failure policy to open so no strict block survives the helper;
# rebuilds WARP first if it is killed; restores the pre-killswitch menu plugin), the
# macOS 27 ARP-cache agent, the netwatch LaunchAgent, netwatch / nettop / netcheck /
# probesource from ~/.local/bin, all man pages, the suite's sudoers rules and the ~/.zshrc source block.
#
# Left alone by default, because removing them could cut you off or is yours to decide:
# DNS server settings, the Application Firewall, WARP itself, Homebrew/MacPorts and
# everything they installed, LuLu / KnockKnock / BlockBlock, configuration profiles,
# Firefox user.js, and all logs and state. Removing Panoptes is not the same as restoring
# the Mac's original configuration — that is what --full is for. It asks about each item
# separately; the safe answer (keep) is always the default.
set -u
HERE="$(cd "$(dirname "$0")" && pwd -P)"
C="$HERE/components"
# shellcheck source=lib/common.sh
. "$HERE/lib/common.sh"
FULL=0
case "${1:-}" in
    --full) FULL=1 ;;
    "") ;;
    -h|--help) /usr/bin/sed -n '2,/^set -u/p' "$0" | /usr/bin/sed -e '$d' -e 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown argument: $1 (try --help)" >&2; exit 2 ;;
esac
[ "$(id -u)" -ne 0 ] || { echo "run as your normal user, not root." >&2; exit 1; }
sudo -v || exit 1

# Profile identifiers are read from the templates before ~/.config/panoptes goes away.
# PlistBuddy, not `plutil -extract ... raw` (macOS 12+): the suite still installs on 11.
profile_id() {
    local t; t=$(/usr/bin/mktemp)
    /usr/bin/sed "s|@USER@|$USER|g" "$C/profiles/$1.mobileconfig.in" > "$t"
    /usr/libexec/PlistBuddy -c 'Print :PayloadIdentifier' "$t" 2>/dev/null
    /bin/rm -f "$t"
}
PROFILE_IDS="$(profile_id AdGuard-DoH) $(profile_id chrome-doh-policy)"

echo "== warp-killswitch"
sudo /bin/bash "$C/warp-killswitch/install.sh" --uninstall --user "$USER"

echo "== macOS 27 ARP-cache workaround"
[ -f "$HOME/Library/LaunchAgents/com.netwatch.arpcache.plist" ] && /bin/sh "$C/macos27-netfix/uninstall.sh"

echo "== netwatch / netcheck / probesource"
launchctl bootout "gui/$(id -u)/com.netwatch" 2>/dev/null
/bin/rm -f "$HOME/Library/LaunchAgents/com.netwatch.plist"
for b in netwatch nettop netcheck probesource; do /bin/rm -f "$HOME/.local/bin/$b"; done
man_drop "$HOME/.local/share/man" netwatch nettop netcheck probesource checkdns network-aliases

echo "== sudoers"
sudo /bin/rm -f /etc/sudoers.d/panoptes-dns /etc/sudoers.d/panoptes-netcheck \
    /etc/sudoers.d/securenet-dns /etc/sudoers.d/securenet-netcheck   # securenet-*: pre-4.2 names

echo "== zsh"
for name in Panoptes-macOS macOS-SecureNetwork-Suite; do   # the block carried the old name before 4.2
    if grep -qF "# >>> $name >>>" "$HOME/.zshrc" 2>/dev/null; then
        /bin/cp -p "$HOME/.zshrc" "$HOME/.zshrc.bak.$(date +%Y%m%d-%H%M%S)"
        /usr/bin/sed -i '' "/# >>> $name >>>/,/# <<< $name <<</d" "$HOME/.zshrc"
    fi
done
/bin/rm -rf "$HOME/.config/panoptes" "$HOME/.config/macos-securenetwork-suite"

if [ "$FULL" -eq 0 ]; then
    echo
    echo "Done — Panoptes itself is removed. Left in place: DNS settings, firewall, WARP,"
    echo "Homebrew/MacPorts packages, LuLu/KnockKnock/BlockBlock, configuration profiles,"
    echo "Firefox user.js, and logs under ~/.local/share and /var/log."
    echo "To review and restore each of those one at a time: ./uninstall.sh --full"
    exit 0
fi

# ---- --full: guided cleanup ---------------------------------------------------------
# Each item explains what it changes and what you lose, then asks. Anything but y/yes keeps it.
ask() {
    local a
    printf '\n\033[1m%s\033[0m\n' "$1"
    shift
    printf '  %s\n' "$@"
    printf '  Remove/restore this? [y/N] '
    read -r a </dev/tty || a=""
    case "$a" in y|Y|yes|YES) return 0 ;; *) echo "  kept."; return 1 ;; esac
}

echo
echo "== Guided full cleanup — restoring macOS's own configuration, one item at a time"

if ask "DNS servers" \
    "Wi-Fi and iPhone USB were set to AdGuard ($(networksetup -getdnsservers Wi-Fi 2>/dev/null | tr '\n' ' '))." \
    "Restoring sets them back to whatever DHCP hands out (usually your router or ISP)."; then
    for svc in Wi-Fi "iPhone USB"; do sudo networksetup -setdnsservers "$svc" empty 2>/dev/null && echo "  $svc: DHCP DNS"; done
    sudo dscacheutil -flushcache; sudo killall -HUP mDNSResponder
fi

if ask "Encrypted-DNS configuration profiles" \
    "The suite's profiles: $PROFILE_IDS" \
    "Without them Safari/WebKit lose DoH (and with it ECH), and Chromium its DoH policy."; then
    for id in $PROFILE_IDS; do
        if sudo /usr/bin/profiles remove -identifier "$id" >/dev/null 2>&1 \
            || /usr/bin/profiles remove -identifier "$id" >/dev/null 2>&1; then echo "  removed $id"
        else echo "  $id: not installed, or macOS requires removing it by hand (System Settings › General › Device Management)"; fi
    done
fi

ALF=/usr/libexec/ApplicationFirewall/socketfilterfw
if ask "Application Firewall: stealth mode and logging" \
    "Stealth mode makes the Mac ignore pings and closed-port probes; logging feeds netwatch." \
    "This turns both off but leaves the firewall itself ON (the next question)."; then
    sudo "$ALF" --setstealthmode off >/dev/null; sudo "$ALF" --setloggingmode off >/dev/null
    "$ALF" --getstealthmode | sed 's/^/  /'
fi
if ask "Application Firewall itself" \
    "macOS ships with it off. Turning it off removes all inbound filtering of listening apps." \
    "Most people should answer N here."; then
    sudo "$ALF" --setglobalstate off >/dev/null; "$ALF" --getglobalstate | sed 's/^/  /'
fi

if [ -d "$HOME/Library/Application Support/Firefox/Profiles" ] && ask "Firefox user.js block" \
    "Each profile's user.js has a block between '// >>> Panoptes-macOS >>>' markers (DoH, ECH, HTTPS-only, TLS 1.2+)." \
    "Removing it returns those prefs to Firefox's defaults at the next start (a dated backup is kept)."; then
    for uj in "$HOME/Library/Application Support/Firefox/Profiles"/*/user.js; do
        for name in Panoptes-macOS macOS-SecureNetwork-Suite; do
            if [ -f "$uj" ] && grep -qF "// >>> $name >>>" "$uj"; then
                /bin/cp -p "$uj" "$uj.bak.$(date +%Y%m%d-%H%M%S)"
                /usr/bin/sed -i '' "\\|// >>> $name >>>|,\\|// <<< $name <<<|d" "$uj"
                echo "  $(basename "$(dirname "$uj")"): block removed"
            fi
        done
    done
fi

WARP_UNINST="/Applications/Cloudflare WARP.app/Contents/Resources/uninstall.sh"
if [ -x "$WARP_UNINST" ] && ask "Cloudflare WARP" \
    "Runs Cloudflare's own uninstaller (daemon, network extension, app, registration)." \
    "Your traffic is no longer tunnelled afterwards."; then
    sudo "$WARP_UNINST"
fi

if [ -d /Applications/KnockKnock.app ] && ask "KnockKnock" \
    "An on-demand scanner with nothing running in the background; removing it is moving the app to the Bin."; then
    /usr/bin/osascript -e 'tell application "Finder" to delete POSIX file "/Applications/KnockKnock.app"' >/dev/null && echo "  moved to the Bin"
fi
if [ -d /Applications/LuLu.app ] || [ -d /Library/Objective-See/BlockBlock ]; then
    echo
    echo "LuLu / BlockBlock: not removed here. LuLu runs a network extension and BlockBlock a daemon;"
    echo "  dragging the app to the Bin leaves those behind. Use each one's own uninstaller"
    echo "  (download its installer from objective-see.org and choose Uninstall)."
fi

if ask "Logs and state" \
    "$HOME/.local/share/netwatch, $HOME/.local/share/probesource, $HOME/.local/state/panoptes," \
    "/var/db/warp-killswitch and /var/log/warp-*.log — the record of what the suite saw and did."; then
    /bin/rm -rf "$HOME/.local/share/netwatch" "$HOME/.local/share/probesource" "$HOME/.local/state/panoptes" \
        "$HOME/.local/state/macos-securenetwork-suite"
    sudo /bin/rm -rf /var/db/warp-killswitch
    sudo /bin/rm -f /var/log/warp-killswitch.log /var/log/warp-killswitch.log.1 /var/log/warp-watchdog.log /var/log/warp-killswitch-dispatch.log
    echo "  removed"
fi

echo
echo "Not touched even by --full: Homebrew/MacPorts and the packages they installed (other"
echo "software may depend on them — see the README section 'Migrating an Intel Mac off Homebrew'), xbar and"
echo "ProtonVPN (ordinary apps: move them to the Bin if you no longer want them)."
