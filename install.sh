#!/bin/bash
# Panoptes-macOS — https://github.com/doug445/Panoptes-macOS
# Copyright (c) 2026 William MacKinnon <spilled-bowline0j@icloud.com>
# SPDX-License-Identifier: MIT
# Panoptes-macOS — install.sh
#
# One installer for the whole stack: dependencies (Homebrew, Cloudflare WARP,
# xbar, ProtonVPN, CLI tools, probesource's probe toolset), then every
# component. Idempotent — re-run any time to repair or update.
#
# Run as your normal user (NOT with sudo). It asks for your password once and
# keeps sudo alive for the root-owned steps; Homebrew must never run as root.
#
# USAGE
#   ./install.sh                     everything
#   ./install.sh --only warp,dns     just those components
#   ./install.sh --skip probesource  everything except those
#   ./install.sh --no-deps           skip dependency installation
#   ./install.sh --list              list components and exit
#   ./uninstall.sh                   reverse it
#
# PLATFORMS
#   Apple Silicon is the primary platform: Homebrew, every component, unchanged.
#   Intel Macs — including OpenCore Legacy Patcher (OCLP) Macs — are supported in a
#   degraded mode: MacPorts exclusively (any installed Homebrew is ignored, since the
#   two coexist; PANOPTES_PKG=homebrew forces the deprecated Homebrew-Intel path), and
#   on macOS older than 14 the current Cloudflare WARP and ProtonVPN releases cannot
#   install, so the tunnel components are skipped while DNS, firewall, monitoring and
#   the menu still work.
#   See lib/pkg.sh.
#
# COMPONENTS (run in this order)
#   deps         package manager (+ Xcode CLT), tools, apps, probesource probe tools
#   firewall     Application Firewall on + stealth mode + logging (netwatch input)
#   objective-see  LuLu (outbound firewall), KnockKnock (persistence scan),
#                BlockBlock (persistence monitor) — need your approval once
#   dns          AdGuard DNS (no-log/no-ECS) + Quad9/Cloudflare fallback
#   sudoers      NOPASSWD rules for the menu's DNS toggle and netcheck — pinned to the exact
#                argument lists they use (re-run after editing dns.conf)
#   warp         WARP registration, tunnel_only mode, MASQUE, connect
#   killswitch   warp-killswitch helper + watchdog + xbar menu (security-toggle)
#   netfix       macOS 27 ARP-cache workaround (installs only if detect.sh says so)
#   netwatch     netwatch LaunchAgent + nettop
#   netcheck     netcheck one-shot report
#   probesource  probesource TUI
#   shell        checkdns + network aliases/functions for zsh
#   profiles     AdGuard DoH + Chromium DoH policy profiles (need your approval)
#   firefox      DoH/ECH/HTTPS-only/TLS user.js for every Firefox profile
#
# Each component that installs a command installs its man page too, in ~/.local/share/man.
set -u
export LC_ALL=C

# Run under Apple's bash whatever invoked us. `bash install.sh` resolves to Homebrew's
# bash on most Macs, and on macOS 27 everything forked from a non-Apple binary sees an
# empty ARP table — netfix's detect.sh would then measure a tainted baseline and the
# killswitch self-test would be blind. Re-exec once; the guard variable stops a loop.
if [ "${BASH:-}" != /bin/bash ] && [ -z "${PANOPTES_REEXEC:-}" ] && [ -x /bin/bash ]; then
    PANOPTES_REEXEC=1 exec /bin/bash "$0" "$@"
fi

HERE="$(cd "$(dirname "$0")" && pwd -P)"
C="$HERE/components"
# shellcheck source=lib/common.sh
. "$HERE/lib/common.sh"
# shellcheck source=lib/pkg.sh
. "$HERE/lib/pkg.sh"
ALL="deps firewall objective-see dns sudoers warp killswitch netfix netwatch netcheck probesource shell profiles firefox"

ADGUARD_DNS="94.140.14.140 94.140.14.141"
FALLBACK1="9.9.9.9"; FALLBACK2="1.1.1.2"   # Quad9; Cloudflare malware-blocking (both validate DNSSEC)
DOH_URL="https://dns.adguard-dns.com/dns-query"   # DoH target for Chromium (policy) and Firefox (TRR)
DOH_BOOTSTRAP="94.140.14.14"                       # its IP, for Firefox bootstrap
# per-machine overrides, also read by the menu-bar plugin, e.g. FALLBACK2=1.1.1.1 (unfiltered) or an
# AdGuard DNS account resolver: DOH_URL=https://d.adguard-dns.com/dns-query/<device-id> DOH_BOOTSTRAP=94.140.14.49
# ---- 4.2 rename: macOS-SecureNetwork-Suite became Panoptes-macOS -----------------
# Per-user paths moved with the name. Carry an existing install across once, before
# anything below reads dns.conf. The sudoers component replaces the old rule files.
for pair in .config/macos-securenetwork-suite:.config/panoptes .local/state/macos-securenetwork-suite:.local/state/panoptes; do
    old="$HOME/${pair%%:*}"; new="$HOME/${pair##*:}"
    if [ -d "$old" ] && [ ! -e "$new" ]; then
        mkdir -p "$(dirname "$new")" && mv "$old" "$new" && ylw "4.2 rename: moved $old -> $new"
    fi
done
if grep -qF '# >>> macOS-SecureNetwork-Suite >>>' "$HOME/.zshrc" 2>/dev/null; then
    /bin/cp -p "$HOME/.zshrc" "$HOME/.zshrc.bak.$(date +%Y%m%d-%H%M%S)"
    /usr/bin/sed -i '' '/# >>> macOS-SecureNetwork-Suite >>>/,/# <<< macOS-SecureNetwork-Suite <<</{s/macos-securenetwork-suite/panoptes/g;s/macOS-SecureNetwork-Suite/Panoptes-macOS/g;}' "$HOME/.zshrc"
    ylw "4.2 rename: ~/.zshrc source block renamed (backup kept)"
fi
for uj in "$HOME/Library/Application Support/Firefox/Profiles"/*/user.js; do
    if [ -f "$uj" ] && grep -qF '// >>> macOS-SecureNetwork-Suite >>>' "$uj"; then
        /usr/bin/sed -i '' -e 's|// >>> macOS-SecureNetwork-Suite >>>|// >>> Panoptes-macOS >>>|' \
                           -e 's|// <<< macOS-SecureNetwork-Suite <<<|// <<< Panoptes-macOS <<<|' "$uj"
        ylw "4.2 rename: Firefox $(basename "$(dirname "$uj")")/user.js block renamed"
    fi
done

DNS_CONF="$HOME/.config/panoptes/dns.conf"
# shellcheck source=/dev/null
[ -f "$DNS_CONF" ] && . "$DNS_CONF"
FALLBACK_DNS="$FALLBACK1 $FALLBACK2"
# dns.conf is trusted (it is yours), but its values end up inside sudoers, XML profiles
# and Firefox prefs, so they must be the shapes those files expect — not free text.
valid_ip4() { printf '%s' "$1" | grep -qE '^([0-9]{1,3}\.){3}[0-9]{1,3}$'; }
check_conf() {
    local v
    for v in FALLBACK1 FALLBACK2 DOH_BOOTSTRAP; do
        val=${!v}; valid_ip4 "$val" || die "dns.conf: $v='$val' is not an IPv4 address"
    done
    for v in $ADGUARD_DNS; do valid_ip4 "$v" || die "ADGUARD_DNS entry '$v' is not an IPv4 address"; done
    printf '%s' "$DOH_URL" | grep -qE '^https://[A-Za-z0-9._~/%-]+(\?[A-Za-z0-9._~/%=-]*)?$' \
        || die "dns.conf: DOH_URL='$DOH_URL' must be an https:// URL made of URL-safe characters"
    printf '%s' "$USER" | grep -qE '^[A-Za-z0-9._-]+$' || die "login name '$USER' has characters the templates cannot carry"
}
check_conf
render() { sed -e "s|@USER@|$USER|g" -e "s|@DOH_URL@|$DOH_URL|g" -e "s|@DOH_BOOTSTRAP@|$DOH_BOOTSTRAP|g" "$1"; }   # fill a .in template (values validated above)

# Generic names; lib/pkg.sh maps them per manager (speedtest -> speedtest-go on Homebrew,
# speedtest-cli on MacPorts).
FORMULAE="bash nmap arp-scan watch speedtest"
# Apps are skipped when already in /Applications. Homebrew installs them as casks;
# without Homebrew they come from the vendor, signature-checked against the Team ID.
APPS="Cloudflare WARP|xbar|ProtonVPN"

SHELL_DIR="$HOME/.config/panoptes"
BIN="$HOME/.local/bin"
MAN="$HOME/.local/share/man"   # man(1) looks here because ~/.local/bin is on PATH
STAMP="$(date +%Y%m%d-%H%M%S)"

# red/grn/ylw/hdr/die/have come from lib/common.sh
# Where profiles are approved: System Preferences (11–12), System Settings (13), and
# System Settings › General › Device Management (14+).
profiles_pane() {
    if os_at_least 14.0; then echo "System Settings › General › Device Management"
    elif os_at_least 13.0; then echo "System Settings › Privacy & Security › Profiles"
    else echo "System Preferences › Profiles"; fi
}

# Where system/network extensions are allowed: Security & Privacy (11–12), Privacy &
# Security (13–14), and Login Items & Extensions › Network Extensions (15+).
ext_pane() {
    if os_at_least 15.0; then echo "System Settings › General › Login Items & Extensions › Network Extensions"
    elif os_at_least 13.0; then echo "System Settings › Privacy & Security (Allow)"
    else echo "System Preferences › Security & Privacy (Allow)"; fi
}

# ---- args -------------------------------------------------------------------
ONLY=""; SKIP=""; NO_DEPS=0
while [ $# -gt 0 ]; do
    case "$1" in
        --only)    [ -n "${2:-}" ] || die "--only needs a list of components (see --list)"
                   ONLY=$(echo "$2" | tr ',' ' '); shift ;;
        --skip)    [ -n "${2:-}" ] || die "--skip needs a list of components (see --list)"
                   SKIP=$(echo "$2" | tr ',' ' '); shift ;;
        --no-deps) NO_DEPS=1 ;;
        --list)    echo "$ALL" | tr ' ' '\n'; exit 0 ;;
        -h|--help) sed -n '2,/^set -u/p' "$0" | sed -e '$d' -e 's/^# \{0,1\}//'; exit 0 ;;
        *)         die "unknown arg: $1 (try --help)" ;;
    esac
    shift
done
[ "$NO_DEPS" -eq 1 ] && SKIP="$SKIP deps"
for c in $ONLY $SKIP; do case " $ALL " in *" $c "*) ;; *) die "unknown component: $c" ;; esac; done
want() {
    case " $SKIP " in *" $1 "*) return 1 ;; esac
    [ -z "$ONLY" ] && return 0
    case " $ONLY " in *" $1 "*) return 0 ;; esac
    return 1
}

# ---- preflight --------------------------------------------------------------
[ "$(uname -s)" = Darwin ] || die "macOS only."
[ "$(id -u)" -ne 0 ] || die "run as your normal user, not root (it asks for sudo when needed)."
pkg_detect || die "package-manager detection failed."
TIER=full; [ "$ARCH" = arm64 ] || TIER=degraded
hdr "Panoptes-macOS"
echo "  macOS $OS_VER ($ARCH), user $USER, packages: $PKG_MGR ($PKG_PREFIX)"
if [ "$TIER" = degraded ]; then
    ylw "  Intel Mac$(is_oclp && echo ' running OpenCore Legacy Patcher'): supported in degraded mode (see install.sh header)."
    os_at_least 14.0 || ylw "  macOS $OS_VER: current WARP/ProtonVPN releases need macOS 14+ — tunnel components will be skipped."
fi
echo "  components: $(for c in $ALL; do want "$c" && printf '%s ' "$c"; done)"

# ---- layout changes (e.g. an Intel Mac's home folder migrated to Apple Silicon) ------
# The layout is CPU + package manager + prefix. Every piece that embeds it (bash-4
# shebangs, the netwatch LaunchAgent, sudoers, the kill-switch helper location and menu,
# probesource) is regenerated from the repo on install, so updating across a layout
# change is the same `git pull && ./install.sh` as any update: the installer notices,
# says so, re-runs every layout-dependent component even under --only, and audits the
# result for paths left over from the old layout.
LAYOUT_STATE="$HOME/.local/state/panoptes/layout"
LAYOUT="$ARCH $PKG_MGR $PKG_PREFIX"
PREV_LAYOUT=$(cat "$LAYOUT_STATE" 2>/dev/null || true)
LAYOUT_COMPS="sudoers killswitch netwatch netcheck probesource"
CONVERTING=0
if [ -n "$PREV_LAYOUT" ] && [ "$PREV_LAYOUT" != "$LAYOUT" ]; then
    CONVERTING=1
    ylw "  Layout changed since the last install: [$PREV_LAYOUT] -> [$LAYOUT]"
    ylw "  Converting: every layout-dependent component is regenerated for this Mac."
    if [ -n "$ONLY" ]; then
        for c in $LAYOUT_COMPS; do case " $ONLY " in *" $c "*) ;; *) ONLY="$ONLY $c" ;; esac; done
    fi
    for c in $LAYOUT_COMPS; do
        case " $SKIP " in *" $c "*) ylw "  WARNING: --skip $c keeps that component on the old layout" ;; esac
    done
fi

# One password prompt, then keep the timestamp fresh for the whole run.
sudo -v || die "sudo is required."
( while kill -0 $$ 2>/dev/null; do sudo -n true 2>/dev/null; sleep 50; done ) &
KEEPALIVE=$!
trap 'kill $KEEPALIVE 2>/dev/null' EXIT

FAILED=""
fail() { red "  ✗ $*"; FAILED="$FAILED\n  - $*"; }


# Copy SRC to DEST, keeping a dated backup if DEST exists and differs.
put() {
    local src="$1" dest="$2" mode="${3:-755}"
    mkdir -p "$(dirname "$dest")"
    if [ -f "$dest" ] && ! cmp -s "$src" "$dest"; then
        cp -p "$dest" "$dest.bak.$STAMP" && ylw "  backed up $dest -> $dest.bak.$STAMP"
    fi
    cp "$src" "$dest" && chmod "$mode" "$dest"
}

# The man page(s) of the tools a component has just installed.
put_man() { man_put "$HERE/man" "$MAN" "$@" && grn "  man pages: $*" || fail "man pages: $*"; }

# Bash-4 scripts are shipped with an Apple-silicon shebang; point it at this
# machine's bash >= 4 (Homebrew's or MacPorts'). Unchanged on Apple Silicon.
put_bash4() {
    local tmp b4
    b4=$(pkg_bash4); [ -n "$b4" ] || b4="$PKG_PREFIX/bin/bash"
    tmp=$(mktemp)
    sed "1s|^#!/opt/homebrew/bin/bash|#!$b4|" "$1" > "$tmp"
    put "$tmp" "$2" 755
    rm -f "$tmp"
}

# ---- deps -------------------------------------------------------------------
if want deps; then
    hdr "Dependencies"
    case "$PKG_MGR" in
        homebrew) have brew || ylw "  Homebrew not found — installing (also installs the Xcode Command Line Tools)" ;;
        macports) [ -x /opt/local/bin/port ] || ylw "  MacPorts not found — installing the signed release for macOS $OS_VER" ;;
    esac
    pkg_bootstrap || die "$PKG_MGR install failed."
    case "$PKG_MGR" in
        homebrew) grn "  Homebrew: $(brew --version | head -1)" ;;
        macports) grn "  MacPorts: $(/opt/local/bin/port version 2>/dev/null)" ;;
    esac

    # shellcheck disable=SC2086  # word splitting is the package list
    if pkg_install $FORMULAE; then grn "  tools present: $FORMULAE"; else fail "$PKG_MGR install of some tools (see above)"; fi

    _ifs=$IFS; IFS='|'
    for app in $APPS; do
        IFS=$_ifs
        app_install "$app"; rc=$?
        case $rc in 0|2) ;; *) fail "install $app" ;; esac     # 2 = not supported on this macOS
        IFS='|'
    done
    IFS=$_ifs

    if want probesource; then
        echo "  probesource probe toolset (nmap, tshark, p0f, masscan, ... + GNU userland)"
        bash "$C/probesource/install.sh" --deps-only </dev/null || fail "probesource dependencies"
    fi
fi

# ---- firewall ---------------------------------------------------------------
if want firewall; then
    hdr "Application Firewall"
    ALF=/usr/libexec/ApplicationFirewall/socketfilterfw
    sudo "$ALF" --setglobalstate on  >/dev/null
    sudo "$ALF" --setstealthmode on  >/dev/null
    sudo "$ALF" --setloggingmode on  >/dev/null
    "$ALF" --getglobalstate | sed 's/^/  /'
    "$ALF" --getstealthmode | sed 's/^/  /'
fi

# ---- objective-see ------------------------------------------------------------
# Objective-See's free, open-source host tools: LuLu blocks unknown outbound connections
# (Application Firewall above only covers inbound), BlockBlock alerts on new persistence,
# KnockKnock lists what is already persistent. Installed after deps so LuLu's first-run
# "allow installed applications" covers WARP, ProtonVPN and xbar.
if want objective-see; then
    hdr "Objective-See: LuLu, KnockKnock, BlockBlock"
    OS_UNTRUSTED=""
    for app in LuLu KnockKnock BlockBlock; do
        app_install "$app"; rc=$?
        case $rc in 0|2) ;; *) fail "install $app" ;; esac
        [ "$rc" -eq 3 ] && OS_UNTRUSTED="$OS_UNTRUSTED $app"   # present but NOT Objective-See's: never launch it
    done
    trusted_os() { case " $OS_UNTRUSTED " in *" $1 "*) return 1 ;; esac; return 0; }
    if [ -d /Applications/LuLu.app ] && trusted_os LuLu; then
        if systemextensionsctl list 2>/dev/null | grep -F com.objective-see.lulu.extension | grep -q 'activated enabled'; then
            grn "  LuLu network extension active"
        else
            pgrep -x LuLu >/dev/null || open -a LuLu
            ylw "  LuLu: finish its setup window (tick \"allow installed applications\"), then allow its"
            ylw "    extension in $(ext_pane)"
        fi
    fi
    if [ -d "$(app_path BlockBlock)" ] && trusted_os BlockBlock; then
        if launchctl print system/com.objective-see.blockblock 2>/dev/null | grep -q 'state = running'; then
            grn "  BlockBlock daemon running"
        else
            ylw "  BlockBlock: give it Full Disk Access (System Settings › Privacy & Security), then re-run"
        fi
    fi
    [ -d /Applications/KnockKnock.app ] && trusted_os KnockKnock && echo "  KnockKnock: run it now and after installing anything — it scans on demand, nothing runs in the background"
fi

# ---- dns --------------------------------------------------------------------
if want dns; then
    hdr "AdGuard DNS"
    # Same services the menu toggles; every other service keeps DHCP DNS.
    networksetup -listallnetworkservices | tail -n +2 | sed 's/^\*//' | while IFS= read -r svc; do
        case "$svc" in
            Wi-Fi|"iPhone USB")
                sudo networksetup -setdnsservers "$svc" $ADGUARD_DNS $FALLBACK_DNS \
                    && grn "  $svc -> $(networksetup -getdnsservers "$svc" | tr '\n' ' ')" ;;
        esac
    done
    sudo dscacheutil -flushcache; sudo killall -HUP mDNSResponder
fi

# ---- sudoers ----------------------------------------------------------------
if want sudoers; then
    hdr "sudoers rules"
    # The menu's DNS toggle sets exactly two server lists on exactly two services (see
    # components/menubar/security-toggle.5s.sh: set_dns on DNS_SERVICES). The rule names
    # those argument lists verbatim, so no other process running as you can repoint
    # system DNS without a password. Editing dns.conf changes the lists: re-run this component.
    DNS_ON="$ADGUARD_DNS $FALLBACK_DNS"; DNS_OFF="$FALLBACK_DNS"
    for name in panoptes-dns panoptes-netcheck; do
        tmp=$(mktemp)
        sed -e "s|@USER@|$USER|g" -e "s|@DNS_ON@|$DNS_ON|g" -e "s|@DNS_OFF@|$DNS_OFF|g" "$C/sudoers/$name.in" > "$tmp"
        # arp-scan: only with a root-owned binary in a root-owned prefix (MacPorts), and only
        # the exact invocations netcheck/nettop use — never free arguments (-W writes files).
        if [ "$name" = panoptes-netcheck ] && ARPSCAN=$(pkg_bin arp-scan) && [ -n "$ARPSCAN" ] && pkg_root_owned "$ARPSCAN"; then
            printf '%s ALL=(root) NOPASSWD: %s --interface=en[0-9] --localnet --ignoredups, %s --interface=en[1-9][0-9] --localnet --ignoredups, %s --localnet --ignoredups\n' \
                "$USER" "$ARPSCAN" "$ARPSCAN" "$ARPSCAN" >> "$tmp"
            grn "  arp-scan is root-owned ($ARPSCAN) — pinned NOPASSWD rule added"
        fi
        # bputil -d (Startup Security, read-only) on Apple silicon, pinned to the booted
        # volume group: with more than one OS installed a bare -d prompts for one, and a
        # rule naming a variable UUID would be a wildcard. Re-run after reinstalling macOS.
        if [ "$name" = panoptes-netcheck ] && [ "$ARCH" = arm64 ] && [ -x /usr/bin/bputil ]; then
            VGUID=$(/usr/sbin/diskutil info / 2>/dev/null | awk '/APFS Volume Group:/ {print $NF; exit}')
            if printf '%s' "$VGUID" | grep -qE '^[0-9A-F]{8}(-[0-9A-F]{4}){3}-[0-9A-F]{12}$'; then
                printf '%s ALL=(root) NOPASSWD: /usr/bin/bputil -d -v %s\n' "$USER" "$VGUID" >> "$tmp"
                grn "  bputil -d pinned to this Mac's boot volume group ($VGUID)"
            else
                ylw "  could not read the boot volume group — netcheck's Startup Security line will say 'not verified'"
            fi
        fi
        if sudo /usr/sbin/visudo -cf "$tmp" >/dev/null; then
            sudo /usr/bin/install -m 0440 -o root -g wheel "$tmp" "/etc/sudoers.d/$name" \
                && grn "  /etc/sudoers.d/$name"
        else
            fail "generated /etc/sudoers.d/$name failed visudo — not installed"
        fi
        rm -f "$tmp"
    done
    # 4.2 rename: the same rules were installed as securenet-* before; drop those copies.
    for old in securenet-dns securenet-netcheck; do
        if sudo /bin/test -f "/etc/sudoers.d/$old"; then
            sudo /bin/rm -f "/etc/sudoers.d/$old" && grn "  removed pre-4.2 /etc/sudoers.d/$old"
        fi
    done
    # Every other passwordless grant for this login is worth a look: rules left by earlier
    # tooling (pre-suite names like swiftbar-dns or netcheck) are often broader than ours.
    others=$(sudo sh -c "grep -lsE '^${USER}[[:space:]].*NOPASSWD' /etc/sudoers.d/* 2>/dev/null" \
             | grep -vE '/(panoptes-dns|panoptes-netcheck|warp-killswitch)$' || true)
    if [ -n "$others" ]; then
        ylw "  other NOPASSWD rules for $USER exist — review them (sudo cat FILE; sudo rm FILE to drop):"
        printf '%s\n' "$others" | sed 's/^/    /'
    fi
fi

# ---- warp -------------------------------------------------------------------
if want warp; then
    hdr "Cloudflare WARP"
    WARP=/usr/local/bin/warp-cli
    if [ ! -x "$WARP" ] && ! os_at_least 14.0; then
        ylw "  Cloudflare WARP is not available for macOS $OS_VER — skipped (DNS, firewall and monitors still apply)"
    elif [ ! -x "$WARP" ]; then
        fail "warp-cli not found (install Cloudflare WARP: run with the deps component)"
    else
        # Wait for the daemon a fresh install starts.
        for _ in 1 2 3 4 5 6 7 8 9 10; do "$WARP" --accept-tos status >/dev/null 2>&1 && break; sleep 2; done
        # WARP auto-updates delete the registration and reset the mode — this
        # is the same repair, and a no-op when it is already right.
        if "$WARP" --accept-tos registration show >/dev/null 2>&1; then
            grn "  registration present"
        else
            ylw "  no registration — creating a free consumer registration"
            "$WARP" --accept-tos registration new || fail "warp-cli registration new"
        fi
        "$WARP" --accept-tos mode tunnel_only            >/dev/null || fail "warp-cli mode tunnel_only"
        "$WARP" --accept-tos tunnel protocol set MASQUE  >/dev/null || fail "warp-cli tunnel protocol set MASQUE"
        if scutil --nc list 2>/dev/null | grep -i proton | grep -q Connected; then
            ylw "  ProtonVPN is connected — leaving WARP disconnected (they cannot run together)"
        else
            "$WARP" --accept-tos connect >/dev/null
            sleep 4
            trace=$(curl -s -m 8 https://www.cloudflare.com/cdn-cgi/trace | grep '^warp=')
            [ "$trace" = "warp=on" ] && grn "  connected: $trace" || ylw "  connect issued; trace says: ${trace:-unreachable}"
        fi
    fi
fi

# ---- killswitch (+ xbar menu) -------------------------------------------------
if want killswitch; then
    hdr "warp-killswitch + xbar menu"
    # The killswitch installer writes the menu plugin only where the folders exist.
    mkdir -p "$HOME/Library/Application Support/xbar/plugins" "$HOME/Documents/SwiftBar"
    # Apple's bash, never Homebrew's: on macOS 27 a Homebrew-rooted process reads an
    # empty ARP table, which would blind the installer's self-test (see netfix).
    ks_menu=""
    if [ -d /Applications/xbar.app ]; then
        read -r _c xbar_team _m <<EOF
$(app_meta xbar)
EOF
        app_team_ok /Applications/xbar.app "$xbar_team" installed || ks_menu="--no-menu"
    fi
    # shellcheck disable=SC2086  # $ks_menu is one flag or nothing
    sudo /bin/bash "$C/warp-killswitch/install.sh" --user "$USER" $ks_menu || fail "warp-killswitch install"
    # Checked here, not only in deps (which --only/--skip may leave out): an xbar.app that
    # is not xbar's would run the menu plugin, which drives the NOPASSWD kill-switch helper.
    if [ -d /Applications/xbar.app ]; then
        read -r _c xbar_team _m <<EOF
$(app_meta xbar)
EOF
        if app_team_ok /Applications/xbar.app "$xbar_team" installed; then
            pgrep -x xbar >/dev/null || open -g -a xbar
        else
            red "  /Applications/xbar.app is NOT signed by xbar ($xbar_team): menu plugin not installed, xbar not started"
        fi
    fi
fi

# ---- netfix -----------------------------------------------------------------
if want netfix; then
    hdr "macOS 27 ARP-cache workaround"
    # Installs only when detect.sh measures the defect on this machine.
    /bin/sh "$C/macos27-netfix/install.sh" || fail "macos27-netfix install (see output above)"
fi

# ---- netwatch ---------------------------------------------------------------
if want netwatch; then
    hdr "netwatch"
    BASH4=$(pkg_bash4); [ -n "$BASH4" ] || fail "no bash >= 4 in $PKG_PREFIX — netwatch needs it (install the deps component)"
    put_bash4 "$C/netwatch/netwatch" "$BIN/netwatch"
    put_bash4 "$C/netwatch/nettop"   "$BIN/nettop"
    mkdir -p "$HOME/.local/share/netwatch" "$HOME/Library/LaunchAgents"
    PL="$HOME/Library/LaunchAgents/com.netwatch.plist"
    tmp=$(mktemp)
    sed -e "s|@BASH@|${BASH4:-$PKG_PREFIX/bin/bash}|" -e "s|@HOME@|$HOME|g" "$C/netwatch/com.netwatch.plist.in" > "$tmp"
    plutil -lint "$tmp" >/dev/null || fail "generated com.netwatch.plist is invalid"
    put "$tmp" "$PL" 644; rm -f "$tmp"
    launchctl bootout "gui/$(id -u)/com.netwatch" 2>/dev/null
    launchctl bootstrap "gui/$(id -u)" "$PL" && grn "  com.netwatch loaded" || fail "launchctl bootstrap com.netwatch"
    grn "  $BIN/netwatch, $BIN/nettop"
    put_man netwatch nettop
fi

# ---- netcheck ---------------------------------------------------------------
if want netcheck; then
    hdr "netcheck"
    put_bash4 "$C/netcheck/netcheck" "$BIN/netcheck" && grn "  $BIN/netcheck"
    put_man netcheck
fi

# ---- probesource ------------------------------------------------------------
if want probesource; then
    hdr "probesource"
    bash "$C/probesource/install.sh" --no-deps </dev/null || fail "probesource install"
fi

# ---- shell ------------------------------------------------------------------
if want shell; then
    hdr "zsh: checkdns + network aliases"
    put "$C/checkdns/checkdns.zsh"        "$SHELL_DIR/checkdns.zsh" 644
    put "$C/checkdns/network-aliases.zsh" "$SHELL_DIR/network-aliases.zsh" 644
    put_man checkdns network-aliases
    MARK="# >>> Panoptes-macOS >>>"
    if grep -qF "$MARK" "$HOME/.zshrc" 2>/dev/null; then
        grn "  ~/.zshrc already sources the suite"
    elif grep -q '^checkdns()' "$HOME/.zshrc" 2>/dev/null; then
        ylw "  ~/.zshrc already defines checkdns() itself — not adding a second copy."
        ylw "  (files are in $SHELL_DIR if you want to switch to sourcing them)"
    else
        {
            echo ""
            echo "$MARK"
            echo "for _f in \"$SHELL_DIR\"/*.zsh(N); do source \"\$_f\"; done; unset _f"
            echo "# <<< Panoptes-macOS <<<"
        } >> "$HOME/.zshrc"
        grn "  added source block to ~/.zshrc (open a new shell)"
    fi
    case ":$PATH:" in *":$BIN:"*) ;; *) ylw "  NOTE: $BIN is not on PATH — add: export PATH=\"$BIN:\$PATH\"" ;; esac
fi

# ---- profiles ---------------------------------------------------------------
if want profiles; then
    hdr "DoH configuration profiles"
    # `profiles show` without sudo lists this user's profiles, with sudo the
    # device-level ones. A DNS-settings payload is only valid at device level
    # (mdmclient: "profile must be scoped to system"), so AdGuard-DoH carries
    # PayloadScope=System and Device Management asks for an admin password.
    # The paths must not exist yet: `profiles show -output` silently writes
    # nothing to a file that already exists.
    prof_tmp=$(mktemp -d); usr_plist="$prof_tmp/user.plist"; sys_plist="$prof_tmp/system.plist"
    /usr/bin/profiles show -type configuration -output "$usr_plist" >/dev/null 2>&1 || :
    sudo /usr/bin/profiles show -type configuration -output "$sys_plist" >/dev/null 2>&1 || :
    installed_ids=$(cat "$usr_plist" "$sys_plist" 2>/dev/null | grep -A1 -F '<key>ProfileIdentifier</key>' | sed -n 's/.*<string>\(.*\)<\/string>.*/\1/p')
    # name of an installed device profile that already sets encrypted DNS (DoH/DoT)
    encrypted_dns_profile() {
        i=0
        while name=$(/usr/libexec/PlistBuddy -c "Print :_computerlevel:$i:ProfileDisplayName" "$sys_plist" 2>/dev/null); do
            j=0
            while ptype=$(/usr/libexec/PlistBuddy -c "Print :_computerlevel:$i:ProfileItems:$j:PayloadType" "$sys_plist" 2>/dev/null); do
                if [ "$ptype" = com.apple.dnsSettings.managed ]; then
                    case "$(/usr/libexec/PlistBuddy -c "Print :_computerlevel:$i:ProfileItems:$j:PayloadContent:DNSSettings:DNSProtocol" "$sys_plist" 2>/dev/null)" in
                        HTTPS|TLS) printf '%s\n' "$name"; return 0 ;;
                    esac
                fi
                j=$((j + 1))
            done
            i=$((i + 1))
        done
        return 1
    }
    # both profiles are templates (login name, DoH target) rendered next to the shell files
    render_dir="$HOME/.config/panoptes"; mkdir -p "$render_dir"
    for p in AdGuard-DoH chrome-doh-policy; do
        f="$render_dir/$p.mobileconfig"
        render "$C/profiles/$p.mobileconfig.in" > "$f"
        id=$(/usr/libexec/PlistBuddy -c 'Print :PayloadIdentifier' "$f")
        if printf '%s\n' "$installed_ids" | grep -qxF "$id"; then
            if [ "$p" = chrome-doh-policy ] && ! grep -qF "<string>$DOH_URL</string>" "$usr_plist"; then
                open "$f"
                ylw "  $p installed but its DoH target changed — re-approve it in $(profiles_pane)"
            else
                grn "  $p installed ($id)"
            fi
        elif [ "$p" = AdGuard-DoH ] && other=$(encrypted_dns_profile); then
            grn "  $p not needed — encrypted DNS is already set by the device profile \"$other\""
            echo "    (to switch to AdGuard public DoH, remove that profile and open $f)"
        else
            open "$f"
            ylw "  $p queued — approve it in $(profiles_pane)"
            [ "$p" = AdGuard-DoH ] && echo "    (device-level profile: approving it asks for an administrator password)"
        fi
    done
    rm -rf "$prof_tmp"
fi

# ---- firefox ----------------------------------------------------------------
if want firefox; then
    hdr "Firefox user.js"
    FF="$HOME/Library/Application Support/Firefox/Profiles"
    if [ ! -d "$FF" ]; then
        ylw "  no Firefox profiles — skipped"
    else
        FMARK="// >>> Panoptes-macOS >>>"; FEND="// <<< Panoptes-macOS <<<"
        ff_tmp=$(mktemp -d); render "$C/firefox/user.js.in" > "$ff_tmp/block"
        for prof in "$FF"/*/; do
            uj="${prof}user.js"
            if grep -qF "$FMARK" "$uj" 2>/dev/null; then
                awk -v s="$FMARK" -v e="$FEND" '$0==s{f=1;next} $0==e{f=0} f' "$uj" > "$ff_tmp/current"
                if cmp -s "$ff_tmp/current" "$ff_tmp/block"; then
                    grn "  $(basename "$prof"): already configured"
                else
                    # replace the marked block in place (DoH target or prefs changed)
                    awk -v s="$FMARK" -v e="$FEND" -v blk="$ff_tmp/block" '
                        $0==s { print; while ((getline l < blk) > 0) print l; f=1; next }
                        $0==e { f=0 }
                        !f' "$uj" > "$ff_tmp/new" && /bin/cp -f "$ff_tmp/new" "$uj"
                    grn "  $(basename "$prof"): user.js block updated (restart Firefox)"
                fi
            elif grep -qF 'network.trr.uri' "$uj" 2>/dev/null; then
                ylw "  $(basename "$prof"): has its own DoH settings — left alone"
            else
                { echo "$FMARK"; cat "$ff_tmp/block"; echo "$FEND"; } >> "$uj"
                grn "  $(basename "$prof"): user.js updated (restart Firefox)"
            fi
        done
        rm -rf "$ff_tmp"
    fi
fi

# ---- summary ----------------------------------------------------------------
hdr "Verify"
# Paths from another layout left in anything the suite installed (after a conversion
# they would mean a component was skipped; on a normal run this is a cheap sanity check).
case "$PKG_MGR:$ARCH" in
    homebrew:arm64) foreign='/opt/local/|/usr/local/bin/bash' ;;
    homebrew:*)     foreign='/opt/local/|/opt/homebrew/' ;;
    macports:*)     foreign='/opt/homebrew/|/usr/local/bin/bash' ;;
esac
stale=""
for f in "$BIN/netwatch" "$BIN/nettop" "$BIN/netcheck" "$BIN/probesource" \
         "$HOME/Library/LaunchAgents/com.netwatch.plist"; do
    [ -f "$f" ] || continue
    if [ "$f" = "$HOME/Library/LaunchAgents/com.netwatch.plist" ]; then
        bad=$(/usr/libexec/PlistBuddy -c 'Print :ProgramArguments:0' "$f" 2>/dev/null | grep -E "$foreign" || true)
    else
        bad=$(head -1 "$f" | grep -E "$foreign" || true)
    fi
    [ -n "$bad" ] && stale="$stale\n    $f: $bad"
done
if sudo grep -qE "$foreign" /etc/sudoers.d/panoptes-netcheck 2>/dev/null; then stale="$stale\n    /etc/sudoers.d/panoptes-netcheck"; fi
# Since 4.1 the helper lives only in /Library/PrivilegedHelperTools; /usr/local/bin holds a
# link. A regular file there is a pre-4.1 helper copy the killswitch component would have replaced.
if [ -f /usr/local/bin/warp-killswitch ] && [ ! -L /usr/local/bin/warp-killswitch ]; then
    stale="$stale\n    /usr/local/bin/warp-killswitch (pre-4.1 helper copy; the helper now lives in /Library/PrivilegedHelperTools)"
fi
if [ -n "$stale" ]; then
    fail "paths from another layout remain (re-run without --only/--skip):$(printf '%b' "$stale")"
else
    grn "  layout audit clean: everything installed matches [$LAYOUT]"
    [ "$CONVERTING" -eq 1 ] && grn "  converted from [$PREV_LAYOUT]"
fi
KS=/Library/PrivilegedHelperTools/warp-killswitch
[ -x "$KS" ] && sudo "$KS" status 2>/dev/null | sed 's/^/  /'
[ -f "$HOME/Library/LaunchAgents/com.netwatch.arpcache.plist" ] && /bin/sh "$C/macos27-netfix/verify.sh" | sed 's/^/  /'
echo
if [ -n "$FAILED" ]; then
    red "Finished with problems:"; printf '%b\n' "$FAILED"; exit 1
fi
mkdir -p "$(dirname "$LAYOUT_STATE")" && printf '%s\n' "$LAYOUT" > "$LAYOUT_STATE"
grn "Panoptes-macOS installed ($TIER mode, $PKG_MGR)."
[ "$TIER" = degraded ] && ylw "  Degraded mode: run netcheck — its PLATFORM INTEGRITY section shows what this Mac lacks."
echo "  Menu bar: xbar › Security Toggle     CLI: netcheck · checkdns · nettop · probesource"
echo "  Every command has a man page, for example:  man netcheck"
echo "  Objective-See: LuLu (outbound alerts) · BlockBlock (persistence alerts) · KnockKnock (scan on demand)"
