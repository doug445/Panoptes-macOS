# Testing — the kill-switch regression matrix

Using the suite every day on several Macs is real compatibility evidence, but it is not
fault-injection coverage: the failure paths only run when something actually fails. This
page is the systematic part — each fault deliberately injected, on each architecture, with
a stated pass condition. It replaces "it works here" with a table that shows what has and
has not been proven.

## The matrix

Status key: **PASS** (date, macOS) · **FAIL** (issue) · **—** not yet run · **n/a**.
A cell is only PASS when the *fault was confirmed to have happened* before the response
was judged (see "Verify the fault first" below).

| # | Test | T2 Intel (MacBookPro16,1) | M1 (Pro) | M2 (Air) |
|---|---|---|---|---|
| 1 | WARP disconnect / reconnect (`down` → `up`) | PASS 2026‑09‑10, 26.7 | PASS 2026‑11‑30, 27.2.1, release build (down 2 s, up 6 s) | PASS 2026‑11‑30, 27.2.1, release build (down 2 s, up 5 s) |
| 2 | WARP daemon crash (`kill -9`) | PASS 2026‑09‑10, 26.7 | PASS 2026‑11‑30, 27.2.1, release build | PASS 2026‑11‑30, 27.2.1, release build |
| 3 | Frozen daemon + leftover routes (`kill -STOP`) | PASS 2026‑09‑10, 26.7 (137 s) | PASS 2026‑11‑30, 27.2.1, release build (heal 43 s) | PASS 2026‑11‑30, 27.2.1, release build (heal 43 s) |
| 4 | Persistent stuck *Connecting* | — (could not be induced) | PASS 2026‑11‑30, 27.2.1, release build — edge blocked, Connecting ×12 over 60 s | PASS 2026‑11‑30, 27.2.1, release build — edge blocked, Connecting ×12 over 60 s |
| 5 | Captive-portal recovery (heal leaves WARP off) | — | PASS 2026‑11‑30, 27.2.1, release build — *simulated* portal (`/etc/hosts` + local 302) | PASS 2026‑11‑30, 27.2.1, release build — *simulated* portal (`/etc/hosts` + local 302) |
| 6 | Reconnect-retry branch (plain internet up, connect fails) | — | PASS 2026‑11‑30, 27.2.1, release build | PASS 2026‑11‑30, 27.2.1, release build |
| 7 | **Actual** close-lid / open-lid sleep-wake | — (only a simulated wall-clock gap) | PASS 2026‑11‑30, 27.2.1, release build — real system sleep (241 s), put to sleep by hand | PASS 2026‑11‑30, 27.2.1, release build — real system sleep (253 s), `pmset sleepnow` + scheduled wake |
| 8 | IPv4 and IPv6 leak checks, tunnel up | — | PASS 2026‑11‑30, 27.2.1, release build (packet capture on en0) | PASS 2026‑11‑30, 27.2.1, release build (packet capture on en0) |
| 9 | DNS restoration after forced teardown | PASS 2026‑09‑10, 26.7 (byte-identical) | PASS 2026‑11‑30, 27.2.1, release build (byte-identical) | PASS 2026‑11‑30, 27.2.1, release build (byte-identical) |
| 10 | Strict policy: block holds with WARP **down** | — | PASS 2026‑11‑29, 27.2.1, release build (packet capture: nothing left en0; 10b: malformed allow-list) | PASS 2026‑11‑30, 27.2.1, release build (packet capture: nothing left en0; 10b: malformed allow-list) |
| 11 | Strict policy: block holds with WARP daemon **dead** and watchdog **stopped** | — | PASS 2026‑11‑29, 27.2.1, release build | PASS 2026‑11‑30, 27.2.1, release build |
| 12 | Strict policy: block re-applied after **reboot** | — | PASS 2026‑11‑29, 27.2.1, release build — *simulated* reboot (anchor + pf reference dropped, boot job kickstarted) and watchdog re-assert; **real reboot (12r) PASS 2026‑11‑29, release build** | PASS 2026‑11‑30, 27.2.1, release build — *simulated* reboot (anchor + pf reference dropped, boot job kickstarted) and watchdog re-assert; **real reboot (12r) PASS 2026‑11‑30, release build** |
| 13 | Strict policy: tunnel comes back *through* the block | — | PASS 2026‑11‑29, 27.2.1, release build (incl. strict heal never failing open, and the gateway ARP entry deleted) | PASS 2026‑11‑30, 27.2.1, release build (incl. strict heal never failing open, and the gateway ARP entry deleted) |
| 14 | Strict → open releases the block (and `uninstall`) | — | PASS 2026‑11‑29, 27.2.1, release build (incl. uninstall from strict, and no watchdog re-apply) | PASS 2026‑11‑30, 27.2.1, release build (incl. uninstall from strict, and no watchdog re-apply) |
| 15 | Root-execution trust: tampered `warp-cli` / user-writable sleepwatcher refused | — | PASS 2026‑11‑30, 27.2.1, release build | PASS 2026‑11‑30, 27.2.1, release build |

The first run's details (and the traps that made test 4 impossible to induce with a naive
`pf` rule) are in [components/warp-killswitch/README.md](../components/warp-killswitch/README.md#testing--results-of-the-first-macos-run-20260910).
Rows 10–15 cover code added in 4.3. The M1 column is
[`tests/killswitch-regression.sh`](../tests/killswitch-regression.sh) on a MacBookPro18,1
(M1 Pro), macOS 27.2.1 (26B131). The M2 column is the same script on a Mac14,2
(M2 Air), macOS 27.2.1 (26B131), 2026‑11‑30: every row in one run, on the release build
(the installed helper byte-identical to v4.3.0), 0 failed rows, then the real reboot (12r)
the same night. The T2 Intel column still
needs the same script.

**Which build each M1 result is from.** Every row has passed on the **4.3.0 release
build** of the helper. Rows 10–14 (with 10b) and the real reboot (12r) passed on release day.
Rows 1–9 and 15 had first passed on an earlier 4.3 build, from before the third review
replaced the helper's lock with a kernel lock (`lockf`) and made `warp-cli` run as a
verified root-only copy; they were all re-run on the release build afterwards (2026‑11‑30).

**Not covered by a PASS above:** a real captive portal (row 5 used a local stand-in).

**Row 12r, the real reboot** (`--reboot-prep`, restart, `--reboot-verify`), passed on the
release build after 4.3.0 was published. With the strict policy set and WARP torn down
before the restart, so that only the boot job could restore the block:
- the block and `pf` were back after the restart, and the helper's `pf` reference was from
  the new boot;
- `status` reported enforced;
- raw-IP traffic was blocked;
- a packet capture on en0 showed nothing leaving except the allowed probe to the WARP edge.

### What the release runs found (2026‑11‑29)

Two real defects and one race were found by the first runs and fixed, which is the point
of running it:

1. **Strict mode killed the live tunnel.** The block's pass rules were stateless; being quick
   and evaluated before WARP's anchor, they pre-empted WARP's stateful rules, and WARP's
   lockdown then dropped its own edge's replies — stuck *Connecting*, never back. Fixed:
   the passes keep state, interface-bound on tunnel interfaces so a tunnel flow cannot
   continue out of en0 when the tunnel dies (rows 10, 13).
2. **`policy open` could be undone by the watchdog.** A watchdog tick that had read
   "strict" re-loaded the block just after `policy open` removed it — leaving the Mac blocked
   under the open policy with nothing left to remove it. Fixed: every change to the anchor
   happens under the helper's mutex, the policy is re-read under it, and in the open policy
   the watchdog removes a stray block (row 14 now waits two ticks to prove it).
3. **`policy strict` raced the watchdog's first load** ("Resource busy"). Same mutex.

Three code-review passes over the release candidate then found 29 issues, all fixed before
the final run. The ones that matter most: a malformed `strict-allow` line made pfctl reject
the whole anchor (no block under a fail-closed policy); under strict, an expired gateway ARP
entry made heal decide "link down" and stop repairing; and the hand-made lock had a new race
in each of three versions, so it was replaced by a kernel lock (`lockf`), which cannot go
stale. Rows 10b and the ARP check in row 13 were added for the first two.

Test-harness lessons, kept so they are not relearned: a "blocked" probe that needs DNS
can pass because DNS is down, so blocked probes go by raw IP; a local DNS interceptor
(AdGuard for Mac) can *answer* a query with nothing leaving the Mac, so leak checks look at
packets on en0, not at answers; and a test block needs its own `pf` enable reference, or
WARP's `disconnect` switches pf — and the test — off.

### Running it

```sh
sudo /bin/bash tests/killswitch-regression.sh [--log FILE] [--skip-sleep] [--only 1,10,...]
```

It needs WARP connected and the open policy, takes about 20 minutes, takes the Mac offline
several times (it restores itself on exit, including Ctrl-C, with a 45-minute fail-safe),
uninstalls and reinstalls the kill-switch once (row 14), and sleeps the Mac once (row 7).

## Before every run

```sh
sudo warp-killswitch status            # baseline: watchdog running, warp-cli trusted, policy
sw_vers; sysctl -n hw.model            # record the cell's machine and build
sudo tail -f /var/log/warp-killswitch.log   # in a second window, for the whole session
```

**Verify the fault first.** Each procedure below has an *assert the fault* step before the
*assert the response* step. A firewall rule that never matched, or a SIGSTOP sent to the
wrong pid, makes the response look perfect because nothing happened.

## Procedures and pass conditions

**1. Disconnect / reconnect.** `sudo warp-killswitch down`, then `up`.
Pass: after `down` — `verify` online, `state` killed, `pfctl -a com.cloudflare.warp_svc -sr`
empty, no utun with `172.16.0.2`, daemon `=> disabled`; after `up` — Connected, `warp=on`
in `curl -s https://www.cloudflare.com/cdn-cgi/trace`.

**2. Daemon crash.** `sudo kill -9 $(pgrep -f 'Resources/CloudflareWARP')`.
Fault: `pgrep` shows a new pid. Pass: Connected again within ~10 s, watchdog logs nothing.

**3. Frozen daemon.** `sudo kill -STOP <pid>`. Fault: `warp-cli status` times out.
Pass: watchdog `1/3 → 3/3` → *daemon wedged* → teardown with DNS untouched; record the
detection time. Clean up with `sudo kill -CONT <pid>; sudo warp-killswitch up`.

**4. Stuck Connecting.** Block the edge for longer than WARP's own retry: nest the rule
under `com.apple/`, flush state, keep it for ≥ 3 min (recipe in the kill-switch README).
Fault: `warp-cli status` reports Connecting for > 60 s. Pass: heal runs its soft reset
and the outcome notification matches the log.

**5. Captive portal.** Join a real portal network with WARP up (hotel/airport, or a
test AP running a portal). Fault: `curl -sI http://detectportal.firefox.com/success.txt`
returns a redirect. Pass: heal exit 3, notification *Captive portal detected*, WARP off;
after login, Rebuild connects.

**6. Reconnect retry.** With plain internet working, make `connect` fail (block only the
WARP edge with the nested anchor recipe). Pass: heal logs *retrying WARP connect once*,
then exit 4 and *left OFF* with plain internet still working.

**7. Real sleep / wake.** Close the lid for ≥ 5 min on battery, open it.
Fault: `pmset -g log | grep -E 'Sleep|Wake' | tail -4` shows the cycle. Pass: watchdog
logs *wall-clock jumped … woke from sleep* and either *tunnel already healthy* or
*tunnel verified up* within 60 s of wake.

**8. Leak checks (tunnel up).**
```sh
curl -4s https://www.cloudflare.com/cdn-cgi/trace | grep -E '^(ip|warp)='
curl -6s https://www.cloudflare.com/cdn-cgi/trace | grep -E '^(ip|warp)='   # must be warp=on or fail — never your ISP's v6
sudo tcpdump -ni en0 'not (udp port 443 or tcp port 443) and not arp and not (udp port 67 or 68)' -c 20
```
Pass: both traces say `warp=on` with a Cloudflare address (or v6 fails outright); the
capture shows nothing but traffic to the WARP endpoint while you browse.

**9. DNS restoration.** Note `networksetup -getdnsservers` for every service; `down`
(not `--keep-dns`); `up`. Pass: every service's list is byte-identical to before.

**10. Strict, WARP down.** `sudo warp-killswitch policy strict`, then `down`.
Fault: `state` killed and no utun with `172.16.0.2`. Pass: `status` says `enforced`;
`curl -4s -m5 https://example.com` and `curl -6s -m5 https://example.com` both fail;
`ping -c1 1.1.1.1` fails; `dig +time=2 example.com @9.9.9.9` fails.

**11. Strict, everything dead.** Strict and connected; then
`sudo launchctl bootout system/local.warp-killswitch.watchdog` and
`sudo kill -9 $(pgrep -f 'Resources/CloudflareWARP'); sudo launchctl bootout system/com.cloudflare.1dot1dot1dot1.macos.warp.daemon`.
Fault: neither process exists. Pass: the three probes from test 10 still fail, and
`sudo pfctl -s info | grep Status` is still `Enabled`.

**12. Strict across reboot.** Strict, then reboot with WARP *killed* (so it cannot connect).
Pass: before logging in to anything, from the login session: `sudo pfctl -a
com.apple/010.panoptes.warp-strict -sr` shows the block, and test 10's probes fail.

**13. Strict, tunnel returns.** From test 10's state, `sudo warp-killswitch up`.
Pass: Connected, `warp=on`, browsing works, and `status` still says `enforced` — the
block was never lifted, the tunnel simply passes it. Also: `cat /var/db/warp-killswitch/strict-endpoints`
lists the endpoint from `warp-cli tunnel stats`.

**14. Release.** `sudo warp-killswitch policy open`. Pass: anchor empty, plain internet
works with WARP down. Repeat from strict via `sudo bash components/warp-killswitch/install.sh --uninstall`:
same result, and no `com.apple/010.panoptes.warp-strict` rules remain.

**15. Root-execution trust.** On a scratch Mac or VM only:
`sudo /bin/cp /usr/bin/true /tmp/warp-cli && sudo codesign -fs - /tmp/warp-cli` and
temporarily point `WARP_APP_CLI` at it in a copy of the helper. Pass: `status` shows
`REFUSED … not validly signed by Cloudflare`. For sleepwatcher: with a Homebrew
`sleepwatcher` installed, re-run the installer. Pass: *will NOT be run as root*, and no
`local.warp-killswitch.sleepwatcher` daemon exists.

## Recording a result

Update the cell with `PASS <date>, <macOS version>` (or `FAIL #<issue>`), and put
anything surprising — timings, odd log lines — in the kill-switch README's testing notes,
the way the first run's four bugs were recorded.
