# Changelog

All notable changes to Panoptes-macOS (macOS-SecureNetwork-Suite until 4.1) are recorded here.
This project follows [Semantic Versioning](https://semver.org/).

## [4.4.0] — 2026-12-30 — man pages for every command

### Added
- **Man pages for every command**, in `man/`: `netcheck`, `netwatch`, `nettop`,
  `probesource`, `checkdns`, `security-toggle`, `arp-cache-dump`, `network-aliases` (section
  1) and `warp-killswitch` (section 8). They give the options, exit statuses, files and
  examples. `man myip`, `man port_check` and the other zsh shortcuts lead to
  `network-aliases(1)`; `arp` and `route` keep the system's own pages.
- **`install.sh` installs each page with its command**, in `~/.local/share/man`, and
  `uninstall.sh` removes it. The component installers do the same on their own.
- `tests/man-test.sh` (a command without a page, or an option its page does not name, fails
  the build), `tests/tools-test.sh` (one check for each bug below), and a macOS CI job.

### Fixed
- **`warp-killswitch down` ignored unknown options**, so a mistyped `--keep-dns` switched
  every network service to DHCP DNS. It now stops with exit status 2 before changing anything.
- **`install.sh --only` without a list installed everything.** `--only` and `--skip` now
  require one.
- **`netcheck` stopped at the DNS section when DNS was down**, without a word and without the
  rest of the report. Other checks could end it the same way, for example when no program
  listens on a TCP port. If it ever stops early now, it says where.
- **`netcheck` said that netwatch was running when only the ARP-cache agent was.**
- **`nettop` never showed a host name**, only the address again.
- `probesource`: the per-process test ran the suite's own `nettop` instead of Apple's, and
  several tests printed nothing where they should say that nothing was found.
- `resolve` printed a line of the forward answer as "Reverse". It now looks up every address.
- `checknet` reported AdGuard as unreachable when any earlier step failed, for example
  without WARP.
- README: the alias is `route`, not `routes`.

## [4.3.0] — 2026-11-29 — review fixes: root-execution trust, fail-closed policy, honest reporting

Fixes from an external review of 4.2.1. probesource is unchanged (the review's
probesource suggestions were deliberately not taken up in this release).

### Security
- **The root helper trusted `warp-cli` through `/usr/local/bin`** (Critical). It ran
  `/usr/local/bin/warp-cli`, falling back to a `PATH` lookup that began with
  `/usr/local/bin` — a user-owned directory on any Mac that ever had an Intel Homebrew
  and on many Apple-silicon Macs, where the symlink can be repointed. It now runs only
  the in-bundle binary, after checking its directory chain is root-only (with the single
  stock exception of `/Applications`, `root:admin 0775`) and that `codesign` proves
  Cloudflare's Developer ID (`68WVV388M8`); re-checked whenever the file changes. The
  helper's and its installer's `PATH` no longer include `/usr/local/bin` at all.
- **The optional sleepwatcher LaunchDaemon ran whatever `sleepwatcher` it found as root**
  (Critical), including Homebrew's under the user-owned `/opt/homebrew`. Now only a binary
  whose whole directory chain is root-only qualifies (in practice MacPorts); the daemon runs
  the helper, which repeats that check at every start before exec'ing it; an existing hook
  pointing at a user-writable binary is removed on reinstall.
- **App identity is checked the same way however an app arrived.** An app that was already
  installed, and an app Homebrew just installed, used to be accepted without any check; they
  now go through the same `codesign` requirement as a vendor download — and that requirement
  now proves the certificate chains to Apple's Developer ID anchor (`-R`) instead of reading
  the Team ID a certificate merely claims. Installed apps are checked without `--strict`,
  which Finder's own `FinderInfo` xattr trips on otherwise intact apps.

### Added
- **Failure policy for the kill-switch: `open` (fail-open recovery, the default and the
  previous behaviour) or `strict` (fail-closed privacy).** Strict loads a `pf` anchor of the
  suite's own that blocks all non-tunnel outbound traffic (DHCP, IPv6 ND and the WARP edge
  excepted, never port 53), holds its own `pf` enable reference, is re-asserted by the
  watchdog and re-applied at boot by `local.warp-killswitch.policy`. `warp-killswitch policy
  [open|strict]`, `enforce`; installer `--policy`. Changing it always needs the password.
  The menu shows the policy and refuses ProtonVPN *Connect* under strict.
- `uninstall.sh --full`: a guided cleanup, one prompt per item the default uninstall
  leaves in place (DNS, profiles, ALF stealth/logging, ALF itself, Firefox `user.js`, WARP
  via Cloudflare's uninstaller, KnockKnock, logs and state).
- `docs/TESTING.md`: the kill-switch regression matrix across T2 Intel, M1 and M2, with
  procedures and pass conditions, including the cases the first run left open.
- `tests/killswitch-regression.sh`: the matrix, automated — every row injects its fault,
  checks the fault happened, then checks the response; restores the Mac on exit. Every row
  passes on an M1 Pro, macOS 27.2.1 — the strict rows (10–14) on the release build, the rest
  on an earlier 4.3 build (see `docs/TESTING.md` for which is which). A real captive portal
  and a real reboot (`--reboot-prep` / `--reboot-verify`) were still to be run at release.
  The real reboot passed on the release build later the same day, and every other row was
  re-run on the release build the next day; see `docs/TESTING.md`. The M2 (Air) column
  passed on the release build on 2026-11-30, including the real reboot (12r).
  CI lints `tests/` like everything else.

### Fixed during the release runs
- Strict mode's pass rules were stateless and pre-empted WARP's stateful rules, so WARP's
  lockdown dropped its own edge's replies and the tunnel could not come back. They keep
  state now, interface-bound on tunnel interfaces.
- A watchdog tick could re-load the strict block just after `policy open` removed it. Every
  change to the anchor now happens under the helper's mutex, and in the open policy the
  watchdog removes any stray block.

### Fixed after two code reviews of the release candidate
- Strict mode: an expired gateway ARP entry read as "link down" (the ARP-forcing probe
  cannot pass the block), so a dead daemon was never healed. The link is judged by interface
  state when the block makes ARP unforceable.
- A malformed `strict-allow` line made pfctl reject the whole anchor — no block under a
  fail-closed policy. Entries are validated properly (octets, prefixes, IPv6 group rules),
  and a load that still fails falls back to the block without the exceptions, never to none.
- The helper's mutex is now a kernel lock (`/usr/bin/lockf` on the root-only
  `/var/run/warp-killswitch.lock`), released by the kernel the instant its holder exits. The
  hand-made mkdir + pid lock it replaces had, across three reviews, a fresh race in every
  version: stale takeover by two contenders, pid reuse after a reboot silently disabling the
  strict guard, a clock step looking like a new boot. Every state-changing command re-runs
  itself under the lock via its real root-only path, never through the `/usr/local/bin` link.
- `warp-cli` runs as a verified root-only copy, closing the window between checking the
  bundle's file and executing it.
- Mac App Store copies of the listed apps are accepted (Apple's App Store signature plus the
  vendor's Team ID); an app that fails the identity check is no longer launched by the
  installer (xbar, LuLu, BlockBlock).
- netcheck no longer stops scanning profiles at one without a display name; netcheck and the
  uninstaller no longer need `plutil -extract … raw` (macOS 12+).
- Uninstall stops the watchdog and boot job before lifting the block, and lifts it directly
  if the helper cannot.

### Changed
- **netcheck reports three states** — verified, not in place, *not verified* — plus
  weakened; a check that could not run is no longer shown as a pass.
  - New: **patch level**, comparing the running build with the newest public release of
    that major in Apple's update catalog; the old line now says only that the *generation*
    is supported.
  - New: **Startup Security on Apple silicon** (Full / Reduced / Permissive, via `bputil -d -v <boot volume group>`, so a second installed OS such as the Asahi stub cannot make it prompt).
  - FileVault is reported as *encryption* status, with recovery-key existence on its own line.
  - The encrypted-DNS check no longer passes on the word `DNSSettings`: it reads protocol and
    server from the installed profile, compares with the suite's resolver, checks macOS loaded
    it, and states that which resolver actually answers is not verifiable.
  - `/etc/sudoers.d/panoptes-netcheck` now pins `profiles show -type configuration -output
    stdout-xml`, `bputil -d -v <this Mac's boot volume group>` (Apple silicon) and `fdesetup has{personal,institutional}recoverykey` (all
    read-only) in place of `profiles show -type configuration`. Re-run
    `./install.sh --only sudoers,netcheck`.
- **netwatch** calls 5 blocked attempts from one source a *Probe Burst* unless they span
  at least 3 distinct destination ports (*Port Scan Detected*); sends one informational
  *New Network Identity* notice per new network, saying whether the BSSID was available;
  says so when no gateway identity can be read; and documents itself as a host sensor and
  a gateway-change heuristic, not an IDS or evil-twin detector.
- xbar plugin 3.4 (policy line, strict-aware labels).

## [4.2.1] — 2026-10-24 — kill-switch installer messages

### Fixed
- `components/warp-killswitch/install.sh` still called the colour helpers by
  their pre-4.1 names (`c_red`, `c_grn`, `c_ylw`) after 4.1 moved them into
  `lib/common.sh` as `red`, `grn`, `ylw`. The installer ran to completion and
  installed everything correctly (the script does not `set -e`), but every
  coloured status line it should have printed came out as
  `c_grn: command not found`. Found on the first 4.2.0 upgrade run; the
  installer's own `status` and `Verify` output confirmed the helper, rules and
  watchdog were right.
- CI now fails on any call to those removed names, so a helper rename cannot
  slip past `shellcheck` again (it does not check for undefined functions).

## [4.2.0] — 2026-10-24 — renamed Panoptes-macOS

The suite is now **Panoptes-macOS — macOS Secure Network**, the macOS
counterpart of [Panoptes](https://github.com/doug445/Panoptes) for Linux, and
wears the same mark. The old name, macOS-SecureNetwork-Suite, was generic.
GitHub redirects the old repository address and git remotes. This is the first
release under the new name and the first after the 4.1 **full security audit**
by **Claude Fable 5.1, Anthropic's most capable model**, the maintainer's
assistant on this single-maintainer project. Fable made the rename under the
audit's rules: nothing the audit fixed is touched, every renamed path is
migrated by the installer, every legacy name is still recognised, CI is green.

### Changed
- Repository: `doug445/macOS-SecureNetwork-Suite` → `doug445/Panoptes-macOS`.
  The old address redirects; run
  `git remote set-url origin https://github.com/doug445/Panoptes-macOS.git`
  to stop depending on that. The guides moved to
  `https://doug445.github.io/Panoptes-macOS/`; the old Pages address does not
  redirect.
- Per-user directories: `~/.config/macos-securenetwork-suite` →
  `~/.config/panoptes` and `~/.local/state/macos-securenetwork-suite` →
  `~/.local/state/panoptes`. The installer moves an existing directory once,
  with its `dns.conf`, rendered profiles and state markers.
- sudoers files: `/etc/sudoers.d/securenet-dns` and `securenet-netcheck` →
  `panoptes-dns` and `panoptes-netcheck`, same pinned rules. The `sudoers`
  component removes the old files after installing the new ones.
- The marked blocks in `~/.zshrc` and Firefox `user.js` carry the new name;
  the installer renames existing blocks in place (`.zshrc` backup kept).
- Environment overrides: `PANOPTES_PKG` and `PANOPTES_PROTON_ID` replace
  `SECURENET_PKG` and `SECURENET_PROTON_ID`; the old names are still honoured.
- xbar plugin 3.3 (new state directory).

### Added
- `docs/brand/panoptes-macos-logo-dark.svg`: the Panoptes mark with the
  tagline "macOS Secure Network" set in Monaco Bold, at the top of the README,
  and a README note on Argus Panoptes, the hundred-eyed watchman the suite is
  named for.
- `uninstall.sh` removes both the current and the pre-4.2 names.

## [4.1.0] — 2026-10-24 — full security audit release

A **full security audit** and code review of the suite by **Claude Fable 5.1,
Anthropic's most capable model**. This is a single-maintainer project; Fable is
the maintainer's assistant on it and was asked to audit the whole thing
adversarially, as due diligence on a project that installs a passwordless root helper, sudoers rules, LaunchDaemons
and a network monitor on people's Macs. Every line of every script was read,
every privilege boundary traced, every finding fixed in the open. The full
brief, with severities and the reasoning behind each fix, is at the end of the
[README](README.md#full-security-audit-41--claude-fable-51). Upgrading is the usual
`git pull && ./install.sh`; the installer regenerates everything below.

### Security

- **The menu's DNS sudoers rule is pinned to exact argument lists.** It was
  `networksetup -setdnsservers *`, which let any process running as you point
  system DNS anywhere, on any service, without a password — the one thing a
  private-DNS suite must not allow. The rule now names the two services the menu
  manages and the two server lists it sets (AdGuard on, fallback off), rendered
  from `dns.conf` at install time. Edit `dns.conf` → `./install.sh --only sudoers`.
- **The kill-switch helper always lives in `/Library/PrivilegedHelperTools`.**
  It used to sit in `/usr/local/bin` whenever that directory was root-owned at
  install time — a judgement about a moment. An Intel Homebrew installed or
  migrated later chowns `/usr/local/bin` to the user, and the NOPASSWD rule would
  have pointed into a user-writable directory. Apple's helper directory is
  root-only by construction; the installer refuses to proceed if it is not, the
  helper's `status` re-checks its own path, and `/usr/local/bin/warp-killswitch`
  is now a convenience symlink that nothing privileged references. The
  installer no longer chowns `/usr/local` either.
- **The kill-switch sudoers rule is pinned too**: `down`, `down --keep-dns`,
  `up`, `heal manual`, `status`, `state`, `verify` — what the menu calls, and
  nothing else, passwordless.
- **Root never writes into your home.** The kill-switch installer copied the
  menu plugin and its backups into `~/Library` and `~/Documents` as root; a
  symlink planted at one of those paths would have been followed and its target
  overwritten with root's permissions. Every such write now runs as the menu
  owner.
- **Nothing is spliced into AppleScript source any more.** netwatch's
  notifications were built as `display notification "$body"` with only the
  double quotes escaped, and the body carries the Wi-Fi SSID — a value chosen
  by whoever runs the access point. The menu, the helper and probesource had
  the same pattern with internal text. All of them now pass text as osascript
  arguments (`on run argv`), and CI fails on any reintroduction.
- **`dns.conf` values are validated** before they reach sudoers, the XML
  profiles or Firefox's `user.js`: IPv4 addresses must be addresses, the DoH URL
  must be an `https://` URL made of URL-safe characters.
- **probesource no longer `source`s its scan-state files**; they are parsed as
  key=value data.
- **SSIDs are sanitised** before they enter netwatch's identity fingerprint
  (`|` is its field separator) or its state file (`printf`, not `echo`).
- **A NOPASSWD `arp-scan` rule is never written for a symlink.**

### Added

- **Audit trail.** Every teardown, rebuild and manual heal logs who asked
  (`caller=<sudo user> via=<parent process>`), so a surprise entry in
  `/var/log/warp-killswitch.log` can be traced.
- **The installer lists other passwordless rules.** After writing its own, the
  `sudoers` component prints any other `/etc/sudoers.d` file that grants your
  login NOPASSWD — rules left by earlier tooling are usually broader than the
  suite's — and tells you how to review or drop them.
- **CI: sudoers templates and the embedded kill-switch rule are rendered and
  checked with `visudo`, and rejected if they contain a wildcard.** CI also
  greps for shell text inside AppleScript source.
- **[SECURITY.md](SECURITY.md)**: threat model, what the NOPASSWD rules do and
  do not permit, accepted trade-offs, and how to report an issue.
- **CVE scrub: declared free.** The tree vendors no third-party code, so no CVE
  can attach to it; every external fetch was enumerated and is either
  signature-verified or documented; GitHub Actions are now pinned to a commit SHA
  rather than a movable tag. Details in the README brief and SECURITY.md.

### Changed

- **The repository is more modular.** The root helper is its own file,
  `components/warp-killswitch/warp-killswitch`, installed verbatim, instead of a
  630-line heredoc inside its installer (which shrinks from 1,022 to about 390
  lines); CI lints it directly. Output helpers and the root-only-path check that
  the installer, `lib/pkg.sh` and the kill-switch installer each carried their own
  copy of now live once in `lib/common.sh`.
- **[CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md)** added, with a summary in the README.

### Fixed

- The helper's lock could never be reclaimed if its owner died between taking
  the lock and recording its pid; the pid is now written inside the acquire step.
- `uninstall.sh` ran the kill-switch uninstaller under whichever `bash` was on
  PATH; it now uses `/bin/bash` like the installer.
- `netcheck` suggested the deprecated `launchctl load`; it now suggests
  `launchctl bootstrap`.

## [4.0.0] — 2026-10-23

### Changed

- **A plain `./install.sh` now installs more than network plumbing.** The new
  `objective-see` component is on by default. It adds three apps, a network
  extension (LuLu) and a root daemon (BlockBlock), and it asks you to approve
  two macOS permissions. That changes what the suite puts on a Mac, so this is
  a major release. `./install.sh --skip objective-see` keeps the 3.x footprint.

### Added

- **`objective-see` component: LuLu, KnockKnock and BlockBlock.** These are
  Objective-See's free, open-source host tools. LuLu is an outbound firewall,
  complementing the inbound-only Application Firewall. BlockBlock alerts on new
  persistence, and KnockKnock scans for existing persistence on demand.
  On Homebrew they install as casks. Otherwise (MacPorts/Intel) the latest
  GitHub release is downloaded and used only if it is signed by Objective-See's
  Team ID `VBG97UB4TA`, the same rule the other vendor apps follow. Already
  installed copies are left as they are. The component runs after `deps`, so
  LuLu's first-run *allow installed applications* covers WARP, ProtonVPN and
  xbar. It then opens LuLu if its network extension isn't active and says where
  to approve it, and checks that BlockBlock's daemon is running.
  `--skip objective-see` leaves them out; `uninstall.sh` leaves them in place
  (`lib/pkg.sh` `app_meta`, `app_path`, `app_install`).

### Fixed

- **`warp-killswitch status` no longer reports `sleep hook : missing` as if
  something were broken.** The sleepwatcher hook is optional and installed only
  if sleepwatcher already exists. Without it, the watchdog spots a wake from
  the gap in wall-clock time and reconnects WARP. The line now reads
  `not used — watchdog detects wake`.

## [3.1.2] — 2026-10-19

### Fixed

- **netcheck hung after the SIP line on Macs with a second macOS install.**
  With another installation on the disk, such as the Asahi Linux stub,
  `csrutil authenticated-root status` asks which one to check and waits on
  the terminal; netcheck hid the prompt, so it looked frozen. The sealed-volume
  check now reads `diskutil info /`, which reports the booted volume without
  asking. `csrutil` remains a fallback with stdin closed, and only its status
  line counts, so the prompt text can't be read as "NOT sealed".

## [3.1.1] — 2026-10-18

### Fixed

- **Layout audit no longer fails on the live kill-switch helper on Apple
  Silicon.** A Mac migrated from Intel can keep the old Intel Homebrew in
  `/usr/local`, leaving `/usr/local/bin` user-writable, so the helper rightly
  installs to `/Library/PrivilegedHelperTools` with a link in `/usr/local/bin`.
  The audit treated that as an Intel-era leftover; it now flags the copy only
  when `/usr/local/bin` doesn't link to it.

## [3.1.0] — 2026-10-16

### Changed

- **Intel is now MacPorts-exclusive.** On Intel (x86_64) the suite uses MacPorts
  and ignores any Homebrew that is installed, rather than falling back to an
  existing `/usr/local` Homebrew. Because MacPorts (`/opt/local`) and Homebrew
  (`/usr/local`) coexist, the suite bootstraps MacPorts alongside your Homebrew
  without disturbing it. Apple Silicon is unaffected — it still uses Homebrew,
  unchanged. (`lib/pkg.sh` `pkg_detect`.)

### Added

- **probesource builds `ike-scan` and `hping3` from upstream on MacPorts/Intel.**
  Both ports fail to build on the current Apple clang toolchain (C23), so
  `components/probesource/install.sh` now builds them from source: ike-scan with
  `-std=gnu17` against MacPorts `openssl3`; hping3 `--no-tcl` with the Makefile
  lib path repointed to `/opt/local`. Gated to MacPorts — on Homebrew (Apple
  Silicon and Intel) ike-scan stays a formula and hping3 stays skipped.

### Deprecated

- **`SECURENET_PKG=homebrew` on Intel.** Retained as an explicit escape hatch to
  force the old Homebrew-Intel path, but it now prints a deprecation warning and
  will be removed when Homebrew ends Intel support (~Sept 2027). Homebrew moved
  Intel to Tier 3 in Sept 2026 (no new x86_64 bottles).

## [3.0.1] — 2026-10-15

### Fixed

- **netwatch "Degraded" notification storm.** The ARP-cache staleness guard
  runs inside `$(...)`/`| awk` subshells, so its "already warned" variable
  never reached the main loop and the notification repeated on every 10 s
  poll. The rate limit now lives in a marker file
  (`~/.local/share/netwatch/arp_stale_notified`) and repeats at most hourly;
  recovery is logged as `INFO arp cache fresh again`.
- **Idle ARP table read as a dead publisher.** `arp-cache-dump` withheld empty
  results, so on a hotspot whose gateway never completes ARP the cache mtime
  froze and tripped the 120 s limit with the agent running fine. It now
  publishes an empty table; only a failed `arp(8)` leaves the cache untouched.
- **Gateway-identity false alerts on a vanished MAC.** An ARP entry expiring or
  sitting `(incomplete)` produced `gateway MAC aa:bb -> none` and `none -> aa:bb`
  alerts on consecutive polls. An unknown MAC on the same network now keeps the
  baseline; a MAC first learned after baseline is logged, not alerted.

## [3.0.0] — 2026-10-13

Intel and OpenCore Legacy Patcher support. Apple Silicon behaviour is unchanged:
it still installs through Homebrew, with the same tools, apps and paths.

### Breaking

- **Intel Macs default to MacPorts.** Homebrew stopped building x86_64 bottles
  in September 2026, so on Intel every formula compiled from source. A new
  package layer (`lib/pkg.sh`) installs MacPorts from its signed release when
  neither manager is present, prefers MacPorts when both are, and still uses an
  existing Homebrew when MacPorts is absent. `SECURENET_PKG=macports|homebrew`
  forces the choice on Intel; it is ignored on Apple Silicon.
- **The kill-switch helper moves out of a user-writable `/usr/local/bin`.** The
  helper runs as root through a NOPASSWD rule and four LaunchDaemons, and a
  user who can write its directory can replace it. When Homebrew on Intel keeps
  `/usr/local/bin` user-writable, the helper now installs to
  `/Library/PrivilegedHelperTools/warp-killswitch` (sudoers, daemons and menu
  follow; `/usr/local/bin` gets a link). When nothing needs `/usr/local/bin`
  writable, it is returned to `root:wheel`. Apple Silicon is unaffected:
  `/usr/local/bin` is already root-owned there.

### Added

- **OpenCore Legacy Patcher and macOS 11–13 support (degraded mode).** DNS, the
  DoH profiles, Firefox/Chromium ECH, the firewall, netwatch, netcheck, nettop,
  probesource, checkdns and the menu work on Intel Macs from macOS 11. Current
  Cloudflare WARP and ProtonVPN releases need macOS 14: WARP is skipped with an
  explanation below that, and ProtonVPN installs the newest release whose
  minimum macOS the Mac meets, if any.
- **`netcheck` PLATFORM INTEGRITY section**: whether this macOS still gets
  Apple security updates, OCLP detection and version, SIP, the sealed system
  volume, AMFI boot-args, T2 Secure Boot level, Gatekeeper and FileVault — the
  protections OCLP trades away, stated plainly.
- **Apps without Homebrew**: Cloudflare WARP, xbar and ProtonVPN download from
  their vendors and install only when the signature matches the vendor Team ID.
- **arp-scan NOPASSWD rule on MacPorts**, pinned to the exact invocations
  netcheck and nettop use, added only when the binary and its whole directory
  chain are root-owned. Homebrew machines keep prompting, as before.
- **Transparent layout changes for updaters.** The installer records the layout
  it installed (CPU, package manager, prefix). When it changes — typically an
  Intel Mac's home folder migrated to Apple Silicon — `git pull && ./install.sh`
  says so, re-runs every layout-dependent component (sudoers, kill-switch and
  menu, netwatch, netcheck, probesource) even under `--only`, and ends with an
  audit that fails if any installed file still names the old layout's paths
  (e.g. a `/opt/local/bin/bash` shebang, the pinned MacPorts `arp-scan` rule, or
  the Intel-era helper in `/Library/PrivilegedHelperTools`).
- README: a prominent notice that **Homebrew dropped Intel Macs in September
  2026** and why the suite moved Intel to MacPorts; a *Migrating an Intel Mac
  off Homebrew* guide; the *Intel and OpenCore Legacy Patcher Macs* section,
  with a plain caution that OCLP trades away protections the suite cannot
  restore (also shown by `netcheck` on OCLP Macs); OCLP entries in
  TROUBLESHOOTING; an *Updating* section.

### Changed

- **Second DNS fallback is now `1.1.1.2`** (Cloudflare's malware-blocking
  resolver, still DNSSEC-validating) on every platform, in the installer and
  the menu. `FALLBACK2=1.1.1.1` in `dns.conf` restores the unfiltered one.

### Fixed

- **checkdns mDNS and DNS-SD checks always reported "inconclusive"**: they
  called a `_tmo` helper that was never defined. It now exists (perl alarm;
  macOS has no `timeout`).
- **checkdns ECH handshake could never pass**: it ran `curl --ech hard` without
  `--doh-url` (curl only obtains ECH keys over DoH) against `cloudflare.com`,
  which publishes no ECH key. It now finds an ECH-capable curl, fetches keys
  over the configured DoH resolver and reads tls-ech.dev's verdict; the DNS
  check uses `crypto.cloudflare.com`. The unverified "macOS 13+ libnetwork
  supports ECH" claim is replaced by the accurate per-client note.
- **netwatch identity tracking on macOS 14.4+/15**: `ipconfig getsummary`
  prints `<redacted>` for SSID/BSSID without verbose mode; that string was
  taken as a real value, so every network looked the same and the
  `networksetup` fallback never ran. It is now treated as unknown.
- **netcheck private-MAC check** told macOS 11–14 users to enable a setting
  that only exists from macOS 15; it now says it is unavailable there.
- **LAN scans and `localip` assumed Wi-Fi/`en0`**: they now use the
  default-route interface (skipping VPN `utun`s), which matters on Intel
  iMacs and minis where `en0` is Ethernet.
- **Menu Accessibility link** opened nothing on macOS 11–12 (Ventura pane ID);
  approval paths in installer messages are worded per macOS version.
- **zsh functions broken by a `route` alias**: zsh expands aliases inside
  function bodies at definition time, and the suite's own aliases file defines
  `alias route='netstat -rn'` — so `checkdns`' default-interface lookup and
  `localip` ran `netstat -rn -n get default` in any shell where that alias
  already existed. They now call `/sbin/route`.
- **`speedtest` alias** assumed speedtest-go's `--unix`; it now detects
  speedtest-go or speedtest-cli (MacPorts) and uses the right flags.
- MacPorts paths added where only Homebrew's were probed: netwatch LaunchAgent
  `PATH`, the macOS 27 netfix interpreter lists, sleepwatcher, OUI vendor
  databases.

## [2.2.1] — 2026-10-13

### Fixed

- **README** restored after the 2.2.0 edit garbled it, and the rendered-profile
  and `dns.conf` rows moved into the *What gets installed where* table (they
  had sat above the title since 2.1.0). The 2.2.0 tag still carries the
  garbled README; use this one.

### Changed

- The "Registration Missing" entries in the README and troubleshooting doc
  now say they apply only to WARP builds before the 2026.8 series. Current
  builds keep the registration across updates and relaunch showing
  *Connected*, so the `warp-cli` re-registration is no longer needed there.

## [2.2.0] — 2026-10-13

### Added

- **`DOH_URL` / `DOH_BOOTSTRAP` overrides** in `dns.conf`. The Chromium DoH
  policy profile and the Firefox `user.js` are now templates
  (`chrome-doh-policy.mobileconfig.in`, `user.js.in`) rendered with the DoH
  target, so a machine with an AdGuard DNS account can point its browsers at
  the account resolver (`https://d.adguard-dns.com/dns-query/<device-id>`)
  instead of the public one. Without that, the AdGuard dashboard reports the
  Mac as "not connected" because its check runs in the browser.

### Changed

- The installer re-queues the Chromium policy profile when its installed DoH
  target differs from the rendered one, and rewrites the marked block in an
  existing Firefox `user.js` when it differs; a `user.js` that had its own
  `network.trr.uri` before the suite is still left alone.
- Firefox's default DoH target is now the same public resolver as Chromium's
  (`https://dns.adguard-dns.com/dns-query`) instead of the unfiltered IP URL.

## [2.1.0] — 2026-10-13

### Added

- **Per-machine overrides** in `~/.config/macos-securenetwork-suite/dns.conf`,
  sourced by both the installer and the menu-bar plugin. Set
  `FALLBACK2=1.1.1.2` there to use Cloudflare's malware-blocking resolver as
  the second fallback; re-running the installer keeps it.

## [2.0.2] — 2026-10-13

### Changed

- **The AdGuard DoH profile is a template.** `AdGuard-DoH.mobileconfig.in`
  takes its profile identifier and organization from the login name at
  install time (`com.<user>.dns.adguard-doh`), rendered to
  `~/.config/macos-securenetwork-suite/`, instead of carrying one person's
  name in the repository.

## [2.0.1] — 2026-10-13

### Fixed

- **Re-running the installer queued an AdGuard DoH profile that could not be
  approved** — Device Management failed with *"The 'VPN Service' payload could
  not be installed. The VPN service could not be created"* (mdmclient error
  -319). A DNS-settings payload is only valid at device level and the profile
  did not say so, so it was installed for the user and NetworkExtension
  refused it (*"profile must be scoped to system"*). The profile now carries
  `PayloadScope = System`; Device Management asks for an administrator
  password when you approve it. It also has its own UUIDs instead of sharing
  placeholders with the Chromium policy profile.
- **The installer never saw the Chromium DoH policy as installed** and queued
  it on every run: it only looked at device-level profiles and that one is a
  user profile. It now checks both lists, from a fresh temp file, because
  `profiles show -output` silently writes nothing to a file that already
  exists.
- **An existing encrypted-DNS profile is respected.** macOS keeps only one
  DNS-settings profile active, so installing the suite's profile on a Mac that
  already had one (an AdGuard DNS account profile, for example) silently
  disabled the other. The installer now skips its own profile when a device
  profile already provides DoH or DoT, and names it.

## [2.0.0] — 2026-10-13

A major version because the menu's behaviour changed in ways you will notice:
ProtonVPN now parks the WARP stack instead of sharing the machine with it, and
Rebuild re-applies the AdGuard DNS policy instead of restoring whatever DNS
happened to be set before the teardown.

### Fixed

- **The ProtonVPN items in the menu did nothing.** ProtonVPN 6.x registers its
  VPN service with the system, but `scutil --nc start` on it returns 0 and the
  connection never leaves *Disconnected* — the WireGuard system extension only
  connects when the app itself asks. The menu now drives the app: it opens the
  window in the background and clicks its **Quick Connect** / **Disconnect**
  button through System Events, waits for the service to report the new state,
  and hides the window again. This needs xbar in *System Settings › Privacy &
  Security › Accessibility*; without it the menu brings the app to the front,
  says what to click, and offers a one-click way to open that settings pane.
- **Connecting ProtonVPN with WARP merely disconnected blackholed the Mac.**
  Reproduced 2026-10-13: ProtonVPN came up fine, but afterwards the WARP daemon
  stopped answering its control socket while its lockdown firewall stayed up,
  and raw internet died until a manual Tear Down. ProtonVPN *Connect* therefore
  **parks** WARP first (`warp-killswitch down --keep-dns`: daemon stopped and
  disabled, DNS untouched, watchdog standing by) and *Disconnect* rebuilds it.
  The title shows 🟣 while ProtonVPN is up; a parked-but-idle WARP shows as
  ⏸️ with a *Rebuild WARP now* item, distinct from a deliberate 💀 teardown.
- **Rebuild appeared to leave the icons stale.** It restored DNS *verbatim* from
  the teardown backup — and if AdGuard had been toggled off before the
  teardown, it came back off. The menu's Rebuild now applies the suite's DNS
  policy (AdGuard + Quad9 + Cloudflare) after the helper's restore. The helper's
  own `up` is unchanged and still restores verbatim for CLI use.
- **Actions now wait for the verified end state** (tunnel address present,
  DNS servers set, VPN service status) and then explicitly ask xbar to re-run
  the plugin, so a refresh can never show the moment before the change.
  `warp_status` matches the exact tunnel address rather than any string
  containing `172.16.0.2`; `proton_status` reads the service's status directly
  instead of grepping the service list.
- `checkdns` depended on coreutils `timeout`, which a stock Mac does not have;
  it now bounds `dns-sd` itself. Its ECH probe also misread a stock `curl`
  (no `--ech` option at all) as "ECH hard mode failed".
- `alias route='netstat -rn'` shadowed the real `route`, so `route -n get
  default` broke in an interactive shell. It is `routes` now.
- `install.sh` ran the kill-switch installer with whatever `bash` was first on
  `PATH` — Homebrew's on most Macs, which on macOS 27 reads an empty ARP table
  and blinds the installer's self-test. It re-executes itself under
  `/bin/bash` and calls the component installers with `/bin/bash` explicitly.
- Homebrew has deprecated `speedtest-cli` (disabled 2027-01-18). The `deps`
  component installs `speedtest-go` instead; the `speedtest` alias uses it.

### Added

- **The macOS 27 ARP-cache agent retires itself once Apple fixes the defect.**
  `arp-cache-dump` fingerprints the macOS build, kernel and Homebrew
  interpreters, re-runs `detect.sh` when any of them change (and daily), and
  after three consecutive NOT AFFECTED verdicts ten minutes apart runs
  `uninstall.sh` on itself, posts a notification and records why in
  `~/.local/share/netwatch/selfcheck.log`. `detect.sh` reports *inconclusive*
  rather than NOT AFFECTED when the ARP table could not be measured, so the
  agent cannot retire on a false "fixed". `AUTO_UNINSTALL=0` opts out.
  Tested here by driving the confirmation counter: the agent removed its own
  LaunchAgent, helper and cache from inside the launchd job.

### Changed

- **One copy of the menu.** `components/menubar/security-toggle.5s.sh` is the
  only source; the kill-switch installer copies it to both xbar locations
  instead of carrying a second, embedded copy that drifted.
- **README rewritten** in the shape of [Panoptes](https://github.com/doug445/Panoptes):
  badges, why the suite exists, what ECH is and what macOS can and cannot do
  about it, a menu-bar section with a screenshot and a table of every title
  state, captive-portal procedure, how it compares, FAQ, caveats.
- `CHANGELOG.md`, a `lint` GitHub Actions workflow (shellcheck at warning
  level over every bash/sh tool including the helper embedded in the
  kill-switch installer, zsh syntax, XML well-formedness of the profiles and
  launchd template, SPDX header check) and SPDX MIT headers on every tool.
- Code audit: shellcheck clean at warning level across the tree (unused
  variables removed or surfaced — the identification summary now prints the
  HTTP banner and netwatch hit count it already parsed; intentional word
  splitting carries an inline directive with its reason).

## [1.0.0] — 2026-10-11

Initial import of the macOS secure-network stack: AdGuard DNS, DoH profiles,
Firefox `user.js`, Cloudflare WARP with the v3 kill-switch / watchdog, the xbar
Security Toggle menu, netwatch, netcheck, nettop, probesource, checkdns, the
macOS 27 ARP-cache workaround, and one installer with dependency bootstrap.
