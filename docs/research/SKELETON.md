# Research: Walking skeleton acceptance checks (M0)

> Results of the STACK §3 acceptance checks for #5, the M0 exit
> gate. Run 2026-11-24 on an Apple M4 (16 GB), macOS 27.2, Xcode 27.2, on `main` at `61993a4` plus the #5 branch.
> Builds are signed with a stable Apple Development certificate.

## Summary

| Check | Result | Who |
|---|---|---|
| `make install` (signed Release, `whole` on PATH, refuses unsigned) | **Pass** | agent |
| Cold and warm round trip | **Pass** | agent |
| FDA attribution from an agent host, before and after the grant | **Pass** | agent, grant by maintainer |
| FDA survives a rebuild and reinstall (agent host) | **Pass** | agent |
| FDA attribution from a terminal | Maintainer-confirmed, [Dec 24](ACCEPTANCE.md#maintainer-confirmation-december-24-2026) | maintainer |
| FDA survives a Mac restart | Maintainer-confirmed, [Dec 24](ACCEPTANCE.md#maintainer-confirmation-december-24-2026) | maintainer |
| Debug and Release side by side; second copy exits | Pending | maintainer |
| Protocol guardrails | **Pass** (automated tests, #4) | CI and local |
| Idle cost | **Pass: 0.70 mW** against < 1 mW (0.69 mW with the Monitor, #10). The original < 0.1% CPU target was replaced, see [IDLE-COST.md](IDLE-COST.md) (#20) | agent |
| Memory with the panel closed, open, closed again | Closed: 18 MB. Open and closed again: Pending | maintainer |
| Memory with the window never opened, open, closed again (#33) | **14 → 34 → 34 MB**, no window objects left after closing; see Performance | agent |

**M0 status:** the riskiest assumption holds. With neither the caller nor anything else in the chain holding Full
Disk Access, the app launched through the CLI gets the grant that only Whole has, and keeps it across a new
signature. The maintainer confirmed the permission and restart checks on December 24, 2026. The
side-by-side confirmation and memory with the panel open and closed again have no recorded result. Idle
cost was investigated in #20 and is within the revised budget.

## `make install`

`make install` builds Release and checks that the app and its helper are signed by the team in
`Config/Signing.local.xcconfig`. It then checks everything it will touch, including that an existing
`/Applications/Whole.app` has the same designated requirement as the new build (the grant is tied to it, and it names
the signing certificate). It stages a verified copy next to the destination, quits the running Release copy, swaps
the copies (putting the previous one back if that fails), links `~/.local/bin/whole` to `Contents/Helpers/whole`
(`BINDIR=` overrides) and relaunches Whole if it quit it. If the install fails after the quit, it relaunches only a
bundle it knows (see the fault cases below). Logic:
[`scripts/install.sh`](../../scripts/install.sh).

Refused with exit 1, nothing changed (scratch `DEST` and `BINDIR`):

- Signing config: no `Config/Signing.local.xcconfig`, `CODE_SIGNING_ALLOWED = NO`, the `YOURTEAMID` placeholder, or
  an ad-hoc identity (`-`). Refused before building.
- The build: a Debug bundle, an unsigned one, an ad-hoc-signed one, one modified after signing, one signed by a team
  other than the configured one.
- The destination: a relative path or one not ending in `.app`, the build itself, a symlink, a file, another app, a
  bundle whose `Info.plist` says `dev.whole.app` but isn't signed as Whole, a copy that isn't writable by the user,
  a parent that isn't writable, a second install running at the same time.
- The link: a relative `BINDIR`, a `BINDIR` that is a file, a regular file at `whole`, a symlink to something other
  than a `Whole.app` helper or this install's own.

Installed, exit 0:

- A fresh directory (with trailing slashes on `DEST` and `BINDIR`), a reinstall over its own copy, a new nested
  `BINDIR`, a dangling `whole` link and one into another `Whole.app` (both replaced), a `DEST` named
  `Alternate.app` installed twice.
- A reinstall with a running copy: "quitting the running Whole (pid 86598)", then "relaunched Whole". Running
  copies are found by name, then matched by bundle ID, or found by holding the Release lock file (a copy whose
  bundle was moved after launch: quit, and the new copy launched). A running Whole Dev is left alone.
- `/Applications/Whole.app` is signed `dev.whole.app` and its helper `dev.whole.cli`, by the same team.
  `command -v whole` → `~/.local/bin/whole`. `whole status --json` still reports `granted` after the swap.

Faults injected into an instrumented copy of the script (exit 1, or 130 for Ctrl-C):

- Verification fails after the swap: the previous copy is back (same inode) and relaunched, since it was running.
- Verification fails and the failed copy can't be moved aside: the previous copy is kept in the staging directory,
  whose path is printed, rather than deleted.
- Something appears at a fresh `DEST` while staging: refused, left alone.
- The `whole` link becomes a regular file or a directory while staging: the app is installed, the link is left
  alone, and the install reports it.
- Ctrl-C right after the new copy is staged and verified (before the quit): the lock, staging directory and
  temporary link are removed.
- Ctrl-C right after the previous copy is moved into the staging directory: the previous copy is kept there and its
  path printed; nothing at `DEST` until it's moved back.
- The running copy doesn't quit within 5 s: refused, and nothing is relaunched.
- `DEST` replaced by a different bundle after Whole quit from it: refused, `DEST` is not opened, and the install says
  Whole wasn't restarted.
- A failed install to a fresh `Alternate.app` while another copy runs: that copy is relaunched.
- `DEST` spelled differently from the running copy (`…/apps/./Whole.app`), and the failed new copy stuck there: not
  opened, "not restarted".
- Ctrl-C during the quit wait, or while `DEST` is checked again, after Whole exited: `DEST` is untouched, so the copy
  that was running is relaunched.
- The running copy moved after launch and a Debug build put at its old path, then a failed install elsewhere: the
  Debug build is not opened.

After a failure, `make install` relaunches Whole only if it actually quit, and only a bundle it knows: the new copy
once verified, the copy that was running if the install never touched it, or the previous copy it put back. Each is
checked again before it's opened: whatever is at that path must be a correctly signed Release Whole of this team (if
another such build was put at a moved copy's old path, that one is opened). Otherwise it says Whole wasn't
restarted.

In every tested case, nothing is left behind except where noted. An install killed with `SIGKILL` leaves its lock
directory, and the next run says which one to remove.

Not exercised: replacing a copy signed with another certificate (refused unless `ALLOW_GRANT_RESET=1`), because only
one certificate is available here.

## Cold and warm round trip

From the agent host, with the Release app not running:

```
$ whole status --json          # cold, 2026-11-24T18:01:57Z, 0.67 s wall
{"data":{"app":{"flavor":"release","version":"0.1.0"},"cpu":{"sampledAt":null,"usagePercent":null},"permissions":{"fullDiskAccess":"denied"}},"ok":true,"schema":"whole/v1"}
$ whole status --json          # warm, 3 s later
{"data":{"app":{"flavor":"release","version":"0.1.0"},"cpu":{"sampledAt":"2026-11-24T18:02:00Z","usagePercent":34},"permissions":{"fullDiskAccess":"denied"}},"ok":true,"schema":"whole/v1"}
```

Exit 0 both times, nothing on stderr. On the cold call `cpu` is an object whose two fields are `null`, as documented
(the first sample comes about 2 s after launch).

## Full Disk Access attribution

**The agent host.** Claude Code running inside a desktop app. Its shell has no Full Disk Access: opening
`~/Library/Mail` from it fails with `EPERM`. The probe: on this Mac the user `TCC.db` doesn't exist, so the answer
comes from `~/Library/Mail` ([CLI.md](../CLI.md#whole-status)).

| Step | `permissions.fullDiskAccess` | When |
|---|---|---|
| Cold call, nothing granted to Whole | `denied` | 18:01:57Z |
| Maintainer grants Full Disk Access to Whole only (System Settings quits the app) | | |
| Cold call | `granted` | 18:05:34Z |
| Rebuild with a new signature (CDHash `e75fe44…` → `06ec051…`), `make install`, quit, cold call | `granted` | 18:06:08Z |

So the grant follows the LaunchServices-launched app, not the caller, and survives a new build signed with the same
certificate. Whole Dev (Debug) is a separate identity with its own grant; it reported `granted` at the same time because
the maintainer had granted it earlier.

**Recipe (maintainer-confirmed December 24, 2026):**

- From a terminal (Terminal or iTerm) that has no Full Disk Access (`ls ~/Library/Mail` fails with "Operation not
  permitted"):
  1. Remove Whole from Full Disk Access, quit Whole, run `whole status --json`: expect `denied`.
  2. Grant Full Disk Access to Whole only, quit Whole, run it again: expect `granted`.
  3. `make install` (a rebuild), quit Whole, run it again: expect `granted`.
- After a Mac restart: cold `whole status --json` from the terminal and from the agent host, expect `granted`.

## Isolation

- With Whole Dev (PID 59085) and the installed Whole (PID 86354) both running, `whole` on PATH answered with
  `"flavor":"release"`, and the Debug build's own CLI answered with `"flavor":"debug"`.
- `open -n /Applications/Whole.app` three times. Each second copy logged "Single-instance lock is held by another
  instance of Whole; pid … exits" (PIDs 86778, 27184, 27559) and was gone. The original kept answering `status`.
- The same check for the Debug flavor ran in #4 (PR #19, "Checks").
- **Pending (maintainer):** confirm both flavors side by side on your Mac (`whole status` and the Debug build's
  `Contents/Helpers/whole status` report different flavors).

## Protocol guardrails

Covered by #4's automated tests over real sockets (`make test`,
PR #19):

- Oversized and zero-length frames:
  [`FrameCodecTests`](../../Packages/WholeKit/Tests/WholeKitTests/FrameCodecTests.swift),
  [`IPCServerTests`](../../Packages/WholeKit/Tests/WholeKitTests/IPCServerTests.swift).
- Version mismatch in both directions, with the "update" text:
  [`IPCHostTests`](../../Packages/WholeKit/Tests/WholeKitTests/IPCHostTests.swift),
  [`StartupTests`](../../Packages/WholeKit/Tests/WholeCLICoreTests/StartupTests.swift).
- A stalled and a byte-trickling client closed at the deadline while another client is answered: `IPCServerTests`.
- A second server instance refused: `IPCHostTests`.

## Performance

**Idle CPU** (installed Release, panel closed, process CPU time over 60 s windows):

| Window | Average |
|---|---|
| 1 | 0.68% |
| 2 | 1.02% |
| 3 | 0.40% |

This was over the original < 0.1% target. #20 found that CPU
time was the wrong measure and that the cost is AppKit redrawing the item when its text changes. The budget is now
energy: Whole averages **0.70 mW** against < 1 mW over 5 minutes (`main` at `7d900ee`). See
[IDLE-COST.md](IDLE-COST.md).

Re-measured with the Monitor (#10, `CPU% · temp` title, redesigned panel), installed Release build launched by
LaunchServices, M4, macOS 27.2, load average 3–4, counters from `proc_pid_rusage`:

| State | Window | Average power | CPU | Wakeups |
|---|---|---|---|---|
| Panel closed (the budget) | 300 s | **0.69 mW** | 0.50% | 4.3/s |
| Panel open, overview | 120 s | 2.3–2.4 mW | 1.4% | 7.1/s |
| Panel open, CPU or RAM chart | 120 s | 3.3–3.4 mW | 1.7% | 9.3/s |
| Panel open, the panel before the redesign | 120 s | 2.7 mW | 1.5% | 9.1/s |

All on efficiency cores (P-core share 0–3%). The temperature in the title doesn't raise the idle cost. An open panel
costs 3–5× idle because it samples every second and redraws on each sample; the redesigned overview costs less than
the old panel, and a chart adds about 1 mW while it's shown.

**Memory** (`footprint`): 18 MB with the panel closed (peak 19 MB). **Pending (maintainer):** open the panel,
measure, close it, measure again, to confirm "release on close".

**Memory with the window** (#33, `footprint`, the installed signed Release build launched by LaunchServices, window
at its default 860 × 560, opened by clicking the popover's disk section and closed with its close button):

| State | Footprint |
|---|---|
| Never opened (the popover never opened either) | 14 MB |
| The popover alone, open, then closed (for comparison) | 31 MB, then 27 MB |
| Window open (the popover opened it, then closed) | 34 MB |
| Window closed again | 34 MB |
| Three more open and close cycles, closed after each | 35, 38, 40 MB |

The window is released on close: `heap` finds no `NSWindow`, `NSHostingView` or `NSToolbar` left, only the
controller and its section state, which live with the app. Across one open and close cycle the live heap grows by about
150 KB, mostly Metal pipeline caches (`AGX…RenderPipeline`), so there is no per-window leak. The rest of the footprint
that stays is the allocator keeping freed pages (the live heap is 13 MB of the 34) and the trends' history filling up
to its three minutes; `malloc_zone_pressure_relief` on close didn't change it, so it isn't called. A large window
costs more while it's open (a zoomed 1710 × 1074 window peaked at 97 MB and left 47 MB). The Dock icon appeared within
half a second of the window and went with it (`lsappinfo`: `Foreground`, then `UIElement`).

**Re-measured at M3** (below): the idle energy with the panel closed is 0.13 mW, so the per-tick GPU and memory reads
didn't add a measurable cost. The original note: Since the figures above, the Monitor also reads GPU load (the IOAccelerator
`PerformanceStatistics` property) and memory (`host_statistics64` plus two sysctls) on every tick with the panel
closed, so the GPU and RAM trends open with history. Timed in a loop on the M4 (an optimized copy of the two
reads): about 30–50 µs and 0.36 M instructions for the GPU read, 2–4 µs and 0.04 M for memory. That's under 2% of
one title change (about 22 M instructions), so the expected change is within noise (well under 0.05 mW), but
it isn't measured yet. The reads don't touch the title, so they don't add the AppKit redraw that dominates.

**Pending (maintainer): re-measure all three states after the cadence change.** The clock now ticks every 3 s with
the panel closed and with the panel's overview open (it was 2 s closed and 1 s with the panel open), and every 1 s
only while a trend is open, which is also the only time per-core load is read. The figures above were taken at the
old cadence. Since the cost follows title changes per minute, expect the closed panel to drop by up to a third (about
0.69 to 0.5 mW) and the open overview by more, with the chart about where it was. Measure the installed, signed
Release build launched by LaunchServices with `Spikes/StatusItemCost/measure.sh`: panel closed (300 s), panel open on
the overview (120 s), panel open on the CPU chart (120 s).

### M3 idle measurement (#35)

The installed, signed Release build of `e52c84e` (after #36), launched by LaunchServices (`make install`'s relaunch,
parent `launchd`). Apple M4 (Mac16,12), macOS 27.2, on AC power, under normal desktop use (load average 1.5–2). The
panel and the window were never opened after launch, and a saved disk scan was on disk (`disk-scan.bin`, 3.7 MB).
Measured with `Spikes/StatusItemCost/measure.sh 300 none` after a 60 s settle, beside the spike's `none` copy (a bare
status item that never changes) as the floor.

| Process | Window | Average power | CPU | Instructions | On P-cores |
|---|---|---|---|---|---|
| `none` | 300 s | 0.003 mW | 0.005% | 10 M | 0% |
| **Whole** | 300 s | **0.128 mW** | 0.098% | 571 M (1.9 M/s) | 0% |
| Whole (an earlier 180 s run) | 180 s | 0.099 mW | 0.114% | 342 M (1.9 M/s) | 0% |

**Energy: well under the 1 mW budget,** about a fifth of M1's 0.69 mW. The menu bar item is now the ring alone and
never changes, so the AppKit redraw that cost about 22 M instructions per title change is gone. What's left is the
3 s clock and its cheap reads.

**Memory: a regression, #66.** `phys_footprint` is **96 MB with a 124 MB peak just after launch**, against 14–18 MB
at M1 and #33. Since #62 the app loads the saved scan at launch and keeps its tree for the app's life, even if
nothing ever shows it. `heap` on the idle app: one `[DiskFolder]` of 45.7 MB, 155,742 `[Int]` child lists (12.9 MB)
and 101,385 names (7.1 MB), about 66 MB of tree before the allocator's overhead. #66 proposes loading the tree only
when the drawer or the window needs it.

**After #66** (the overview at launch, the tree only when it's browsed; same build setup, a saved scan on disk): the
`[DiskFolder]` tree is gone from the idle heap. The footprint is 18 MB for the first 25 s or so, M1's figure, then a
spike to a 93 MB peak leaves it at 36 MB. The spike comes the same with no saved scan at all (51 MB at 60 s, 98 MB
peak), so it isn't the disk tree: #68.

**#68: the spike was outside activity, not idle.** Measured again on the installed signed Release build of 19055f3,
launched by LaunchServices (`make install`'s `open -g`, and a plain quit and `open -g`), with `footprint` every 5–10 s
and the app's on-screen windows listed at each sample:
- **Idle, nothing touched:** flat **17–18 MB** for the whole run, in three runs of 70–150 s (one right after a fresh
  `make install`, one after a plain relaunch). No spike at 25 s or later. A Debug copy with `MallocStackLogging=lite`
  stays flat too (23 MB, the logging included).
- **`whole status` at 20 s:** +1 MB (18 MB), no spike.
- **`whole disk analyze ~` at 20 s** (9 s, a scan over IPC): 18 → **45 MB**, then 40 MB at 70 s and back to **25 MB**
  at 140 s. The scan's memory is given back; nothing grows after it.
- **The window or the panel opened during a run:** 88 MB within 5 s and a 229 MB peak, settling at 113 MB with the
  Disk section open (`heap`: the saved scan's tree, 155k `[Int]` child lists, 101k names and one 43.7 MB
  `[DiskFolder]`, as #66 expects once the scan is browsed).

So the first #68 run caught something using the app partway through, most likely a `whole` request (the agent's
own checks, or a scan) or the panel (the graphics memory it saw means something was drawn), not anything the idle
app does on its own. Two runs here were thrown off the same way by the maintainer using the app meanwhile. **The
idle footprint is M1's, 17–18 MB.** For later runs: list the app's windows at each sample, and keep `whole` and the
menu bar untouched for the run.

**Pending (maintainer):** the panel-open states at the new cadence (the overview and the CPU chart, 120 s each), as
in the note above. They need clicks on the menu bar item.

### Network (#73)

The Network section reads the interfaces' byte counters on every tick, popover closed too, so its download and upload
charts open with three minutes of history. Measured on the M4, macOS 27.2:

| Read | Time | Instructions | When |
|---|---|---|---|
| `sysctl(IFMIB_IFDATA)`, every interface (`ThroughputSensor`, optimized copy, 5,000 reads) | 14 µs | 0.26 M | Every tick: 3 s, 1 s while the Network section shows |
| `sysctl(NET_RT_IFLIST2)`, for comparison (dropped) | 75 µs | 1.5 M | |
| `nettop -P -L 1 -x -t external` (`NetworkAppsSensor`) | about 0.1 s | 90–100 M (8.5 M of it starting a process) | Only while a Network chart's drawer is open: a second after it opens, then every 3 s |

`NET_RT_IFLIST2` was the plan (STACK §1), but on macOS 27 its `if_data64` counters come back cut to 32 bits (an
interface at 120 GB reads 4.1 GB), and it builds every routing message. `IFMIB_IFDATA` reads one interface's full
64-bit counters at about a microsecond. Without `-t external`, `nettop` waits 5 s before printing; with a sampling
interval (`-L 2 -s 1`) it busy-loops (20 G instructions in a second), so the app takes two one-shot reads and
subtracts.

At the 3 s base interval the counters add about 0.09 M instructions a second (optimized), against 1.9 M/s for the idle
app at M3: under 5 %.

**A/B, panel closed** (Debug builds of this branch and of `main` at `19055f3`, copies with their own bundle IDs so they
ran side by side without the shared Whole Dev lock, launched by LaunchServices with `-WholeLaunchedInBackground YES`,
counters from `proc_pid_rusage`, the same 60 s window, all on efficiency cores):

| Build | Instructions | Average power | Wakeups |
|---|---|---|---|
| `main` | 2.6 M/s | 0.21 mW | 0.3/s |
| This branch | 3.1 M/s | 0.24 mW | 0.3/s |

About 0.5 M instructions a second more in Debug, unoptimized (the read costs 0.4–0.6 M a tick there, and the two new
three-minute histories), and no more wakeups: the read rides the existing tick. Two longer windows were spoiled by the
panels being used meanwhile (a speed test animating `PendingDots`, and other requests on the shared Whole Dev), so
they're not reported. While the Network section shows, the clock ticks every second for the network; `nettop` runs
every 3 s (about 30 M instructions a second) only while one of its charts is open; a running speed test redraws the gauge and the
figures as its progress changes, only while it runs (a figure it hasn't measured is a still `—`, no longer `PendingDots`,
which redrew every frame).

**Pending (maintainer):** the installed Release build's idle energy with `Spikes/StatusItemCost/measure.sh 300 none`
after the merge (expected within noise of M3's 0.13 mW), and the panel open on the Network section (120 s).
