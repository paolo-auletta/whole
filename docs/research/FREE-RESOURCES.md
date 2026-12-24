# Freeing memory, CPU and GPU on macOS

Research for #74 (the gauges' Free pill), 2026-11-27, macOS 27.2
on Apple silicon (M4, 16 GiB). Two research passes, one on memory and one on CPU and GPU, combined here. Target: a
signed, hardened, non-sandboxed user app with no admin prompt or privileged helper, whose IPC any process of the user
can call (AGENTS.md, "Threat model and safety rules").

## Decision

macOS gives a normal app **no honest way to free RAM, CPU or GPU on other apps' behalf.** The tools that make a
"free" number go up need root (`purge`), create real pressure (`memory_pressure`), or harm the apps they touch (force
quit, `SIGSTOP`, renice). So Free became: **show the heaviest apps for that resource, and let the user quit the ones
they choose,** with a normal quit (`NSRunningApplication.terminate()`) only. Agents get the same through plan → apply,
one app at a time.

What shipped (AGENTS.md, docs/CLI.md, docs/design/README.md "Consumers drawer"):

- Memory is each process's `phys_footprint` (`proc_pid_rusage`, `RUSAGE_INFO_V4`), what Activity Monitor's Memory
  column shows. CPU is user + system time between two readings over the wall time between them, one fully busy core
  being 100 % (Activity Monitor's convention). GPU is the driver's per-client GPU time over wall time, labeled
  approximate. A value that can't be read (another user's process) isn't listed, never listed as zero.
- Helpers count for their app, by the executable's path (below). Quit is offered only for a current-user app with a
  window or a menu bar item, outside macOS's own folders, never Whole, Finder, the Dock, SystemUIServer, Control
  Center or the login window, and only while one copy of it runs (one bundle id, or one bundle path in canonical
  form): two copies of one bundle add up in one row, which is read-only (`2 copies`), since a Quit couldn't say which
  one it means. That's settled when the row or the plan is made, from the running apps alone ("One instance, never
  its copies" below). The quit goes to the very `NSRunningApplication` the row or the plan was made from, never to one
  looked up again by pid: AppKit addresses an instance by its launch, so an app that quit and left its pid to another
  process can't pass the quit on, and another copy never receives it. Right before the request, Whole checks that
  instance only (not terminated, the same pid and start time, the same bundle id and path, still one it quits), then,
  after the last of those reads, whether the caller is still there and the plan still valid.
- A quit plan resolves its app from the list of running apps, then reads only that app's identity (uid, start, path;
  no `proc_pid_rusage`) before anything is measured, so a refused plan costs no process reads. At most 4 applies are
  at work at once (`quit-busy` beyond that), so a stalled quit can't collect work as callers come and go.
- The drawer line's tip says what Quit does and doesn't promise: "Quitting an app frees what it uses. macOS
  reclaims cached memory on its own."

## How macOS memory works

Activity Monitor describes memory pressure as how efficiently RAM serves current needs, from free memory, swap rate,
wired memory and file cache; green means memory is used efficiently. Apple says unused memory doesn't necessarily
improve performance. [Apple: View memory usage](https://support.apple.com/en-au/guide/activity-monitor/actmntr1004/mac),
[Apple: Check if your Mac needs more RAM](https://support.apple.com/en-tm/guide/activity-monitor/actmntr34865/10.14/mac/15.0).

- **Free pages** are unused; the number can be small while macOS runs normally.
- **File-backed and cached pages** hold clean file data; macOS drops and re-reads them as needed. Keeping them speeds
  later reads.
- **Inactive pages** are a recency class, not a pile to empty; XNU counts them as available.
- **Purgeable pages** are memory an app marked disposable; only the owner knows it can be recomputed.
  [Apple: Caching and purgeable memory](https://developer.apple.com/library/archive/documentation/Performance/Conceptual/ManagingMemory/Articles/CachingandPurgeableMemory.html)
- **Compressed pages** are dirty memory the VM compressed instead of swapping. [WWDC21: Detect and diagnose memory
  issues](https://developer.apple.com/videos/play/wwdc2021/10180/), [XNU: memory pressure
  notifications](https://github.com/apple-oss-distributions/xnu/blob/main/doc/vm/memorystatus_notify.md)
- **Wired memory** stays in RAM; no app can reclaim it.
- **Swap used** alone isn't a problem; its rate and the pressure are.

"Available" in XNU's model includes reclaimable queues and compressed memory, so it isn't `vm_stat`'s `Pages free`.
The memorystatus subsystem notifies, freezes and kills under severe shortage; an app shouldn't try to invoke it.
[XNU: memorystatus](https://github.com/apple-oss-distributions/xnu/blob/main/doc/vm/memorystatus.md),
[Apple: Jetsam event reports](https://developer.apple.com/documentation/xcode/identifying-high-memory-use-with-jetsam-event-reports)

On Apple silicon, GPU memory is system memory: there's no VRAM pool to clear, and the I/O Registry's allocation
figures are driver accounting, not memory an app can reclaim. [Apple: Metal storage
modes](https://developer.apple.com/documentation/metal/choosing-a-resource-storage-mode-for-intel-and-amd-gpus),
[Apple: Metal on unified memory](https://developer.apple.com/videos/play/tech-talks/10580/)

## Levers a user-level app has

| Lever | Privilege | What it really does | Through Whole's IPC? |
|---|---|---|---|
| `purge` | Root on modern macOS | Empties the disk buffer cache; doesn't touch `malloc`'d memory. Cache refills, next reads are slower. [`purge(8)`](https://man.freebsd.org/cgi/man.cgi?apropos=0&manpath=macOS+26.7&query=purge&sektion=8), [Ask Different](https://apple.stackexchange.com/questions/106622/why-does-os-x-mavericks-block-the-purge-command-in-terminal) | No: needs root, no user benefit |
| `memory_pressure -l/-p` | None | Allocates until pressure: a stress tool. Causes compression, swap, stalls. [`memory_pressure(1)`](https://manp.gs/mac/1/memory_pressure) | No: any caller could stress the Mac |
| `memory_pressure -S`, `kern.memorystatus_*` | Root; private sysctls | Simulated notifications, frees nothing. [tool source](https://github.com/unofficial-opensource-apple/system_cmds/blob/master/memory_pressure.tproj/memory_pressure.c) | No |
| `DISPATCH_SOURCE_TYPE_MEMORYPRESSURE` | None | Observes pressure; for trimming the app's own caches. [Apple](https://developer.apple.com/documentation/dispatch/dispatchsource/makememorypressuresource%28eventmask%3Aqueue%3A%29) | Read-only, own caches only |
| `malloc_zone_pressure_relief`, `madvise(MADV_FREE)`, `NSPurgeableData`, `NSCache` | None | The calling process's own memory only. [libmalloc](https://github.com/apple-oss-distributions/libmalloc/blob/main/include/malloc/malloc.h), [`madvise(2)`](https://developer.apple.com/library/archive/documentation/System/Conceptual/ManPages_iPhoneOS/man2/madvise.2.html) | Irrelevant to other apps |
| App Nap | Automatic | Lowers an eligible background app's CPU, timers and I/O; not a control and not a memory purge. [Apple: App Nap](https://developer.apple.com/library/archive/documentation/Performance/Conceptual/power_efficiency_guidelines_osx/AppNap.html) | No |
| `NSRunningApplication.terminate()` | None for a non-sandboxed app on a same-user app | Asks the app to quit normally: it may save, ask, or decline. `true` means sent, not exited. [Apple](https://developer.apple.com/documentation/appkit/nsrunningapplication/terminate%28%29) | **Yes, narrowly:** one app the user (or a plan) names, re-checked |
| `forceTerminate()`, `SIGKILL` | Same-user signal | Kills without the save path: data loss. [Apple](https://developer.apple.com/documentation/appkit/nsrunningapplication/forceterminate%28%29), [Activity Monitor: quit or force quit](https://support.apple.com/guide/activity-monitor/actmntr1002/mac) | Never |
| `SIGTERM` | Same-user signal | Catchable, but not Cocoa's quit path. [`kill(2)`](https://developer.apple.com/library/archive/documentation/System/Conceptual/ManPages_iPhoneOS/man2/kill.2.html) | Never |
| `SIGSTOP`/`SIGCONT` | Same-user signal | Freezes every thread: the app looks hung, locks and network stall, queued GPU work may still run. | Never |
| `setpriority`/renice, `taskpolicy -b` | Same-user, lower only | Scheduler preference under contention, not a cap; delays sync and downloads. [`setpriority(2)`](https://developer.apple.com/library/archive/documentation/System/Conceptual/ManPages_iPhoneOS/man2/setpriority.2.html), [`taskpolicy(8)`](https://keith.github.io/xcode-man-pages/taskpolicy.8.html), [XNU `kern_resource.c`](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/kern/kern_resource.c) | Not v1: surprising, low certainty |
| `terminateAutomaticallyTerminableApplications()` | None | Closes invisible apps as under pressure; meant for installers. [Apple](https://developer.apple.com/documentation/appkit/nsrunningapplication/terminateautomaticallyterminableapplications%28%29) | No |
| Mach task control, `task_suspend` | Debugger entitlement, often admin | Out of reach. [Apple: debugger entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.cs.debugger) | No |
| GPU role | `com.apple.private.set-gpu-role` | Private. [XNU](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/kern/kern_resource.c) | No |

There's no public API to stop another app's GPU command stream or flush the GPU; quitting the app that submits the
work is the practical lever, and work already queued may finish.

**System processes aren't targets.** Other users' processes, root daemons, `kernel_task` (it makes the CPU less
available to cool the Mac; [Apple](https://support.apple.com/en-us/102172)) and WindowServer (the display path) are
outside a user app's authority or would break the desktop. `mds_stores`, `backupd` and `photoanalysisd` do work the
user expects, and `launchd` may relaunch them. [Apple: launchd jobs](https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/BPSystemStartup/Chapters/CreatingLaunchdJobs.html)

## Readings

**CPU.** `proc_pidinfo(PROC_PIDTASKINFO)` and `proc_pid_rusage` give cumulative user and system time per process;
two readings over the wall time between them give a rate. One core fully busy is 100 %, so a multithreaded app can
pass 100 %. Measured here: `rusage_info` times are in **Mach absolute time units** (41.67 ns on Apple silicon,
timebase 125/3), not nanoseconds, so they're converted with `mach_timebase_info`. For other users' processes
`proc_pid_rusage` and `PROC_PIDTBSDINFO` fail (310 of 893 processes here); `PROC_PIDT_SHORTBSDINFO` and
`proc_pidpath` work for all. A full table read (893 processes: list, short info, BSD info, rusage, path) took
about 2 ms. [XNU `proc_info.h`](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/sys/proc_info.h),
[XNU `resource.h`](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/sys/resource.h),
[Apple `rusage_info_v4`](https://developer.apple.com/documentation/kernel/rusage_info_v4)

Activity Monitor's Energy Impact weighs CPU, GPU, disk and network by an unpublished formula, so Whole never calls
its CPU figure that. `powermetrics` (root) calls its per-process energy a rough proxy.
[Apple Energy Efficiency Guide](https://developer.apple.com/library/archive/documentation/Performance/Conceptual/power_efficiency_guidelines_osx/MonitoringEnergyUsage.html),
[`powermetrics(1)`](https://keith.github.io/xcode-man-pages/powermetrics.1.html)

**Memory.** `ri_phys_footprint` from `proc_pid_rusage` (`RUSAGE_INFO_V4`): what Activity Monitor's Memory column
shows, for the user's own processes.

**GPU.** Under each `IOAccelerator` (`AGXAcceleratorG16G` here), the `AGXDeviceUserClient` children carry
`IOUserClientCreator` (`pid 403, WindowServer`) and `AppUsage`, one entry per command queue with
`accumulatedGPUTime` in nanoseconds. Sampling the sum twice gives a client's GPU time over the window, of the whole
GPU. These are undocumented driver properties, not API: Apple documents Activity Monitor's GPU column but not its
source. So Whole labels GPU **approximate**, counts a client only when the same registry entry with the same pid is
in both readings and its counter didn't go down, and shows nothing rather than a guess. A client counts only when
every one of its queues has a valid counter (a non-negative integer); a client without one has no reading, never a
zero, and an accelerator under which no client has a usable counter makes GPU unavailable (`nil`), not a list of
zeros. A client's creator that
isn't readable as a process (WindowServer, another user) is listed by the driver's name, never quittable.
[Activity Monitor: processes](https://support.apple.com/guide/activity-monitor/view-information-about-processes-actmntr1001/mac),
[GPU History](https://support.apple.com/guide/activity-monitor/actm9329b315/mac)

## Grouping

Coalitions would aggregate an app's helpers and XPC work, but XNU says their resource interfaces are for `launchd` and
its tests; `responsibility_get_pid_responsible_for_pid` is private. [XNU coalitions](https://github.com/apple-oss-distributions/xnu/blob/main/doc/observability/coalitions.md)
The public, reliable signal is the executable's path (`proc_pidpath`, readable for every process): Chrome's helpers
live inside `Google Chrome.app`. Whole takes the `.app` folders on the path and picks the innermost one that's a
app of its own: a Dock app (`NSRunningApplication.activationPolicy` regular), or a menu bar app or agent (accessory)
that isn't inside another app's bundle. So an app nested in another (Instruments in Xcode) is its own row, while a
browser's helper apps, background-only or accessory (Helium's `Helium Helper (Aperitif).app`, its Sparkle updater,
measured here), count for the browser and are never quit on their own;
else the outermost bundle (helpers of an app that isn't running, listed but not quittable); else the process alone,
named by its executable (the kernel's `p_comm` is cut to 16 bytes). XPC services launched by `launchd` for an app
from inside its bundle group with it; system services from `/System` don't.

## One instance, never its copies

A quit is `NSRunningApplication.terminate()` on one retained instance: the one the row or the plan was made from,
checked right before the request to be the same launch (the same pid and start time, the same bundle id and bundle
path, not terminated) and still one Whole quits. That call reaches that launch and nothing else. Another copy of the
app, running already or launched after the plan, never receives it, so quitting the planned instance is exactly what
the user agreed to, whatever else runs by then.

Why a row with two copies has no Quit is clarity, not safety: the row adds both copies up, so "quit this" wouldn't say
which one. That's a property of the row, decided when the row or the plan is made, from the list of running apps alone
(`QuitRules.copies`: the same bundle id ignoring case, or the same bundle path in canonical form, any kind of app). A
plan for an app with two copies is refused (`app-not-quittable`). A copy that launches after the plan doesn't make
the plan ambiguous: it named one launch, and only that launch is asked.

**What was tried and dropped.** Review rounds 3 to 5 of PR #78 added a check at apply time that looked for any other
copy, from reads made then rather than AppKit's list (which lags behind a launch): the process table, LaunchServices
per pid, the Info.plists of the bundles the user's processes run from, and the exec path in `KERN_PROCARGS2` for a
process whose kernel path couldn't be read. Each round found holes in it, and each came from those reads: an exec path
the process itself controls; bundle ids compared ignoring case on a case-sensitive volume; a copy starting during the
reads; an Info.plist read entering a protected folder or a volume through another spelling of its path; and a stalled
read holding up the quit queue. Closing those meant more reads, and each brought its own. It also guarded against
nothing the request could do: `terminate()` never reaches another copy. So it's gone, with every read it added, and
the checks at apply read only the target's own process (`ProcessTable.identity`) and no file.

## Why "free" numbers mislead

A cleaner can make "free" go up by dropping file cache or creating pressure: a counter change, not proof anything
runs faster; the cache refills.

## Snapshot from the research Mac (read-only)

`vm_stat` (16 KiB pages): free about 124 MiB, inactive 4.23 GiB, active 4.23 GiB, wired 2.88 GiB, purgeable 297 MiB,
file-backed 2.79 GiB, anonymous 5.69 GiB, compressor 3.93 GiB; swap 545 MiB of 2 GiB; `memory_pressure` (no
options) said 55 % free. One IORegistry sample: device utilization 27 %. Point-in-time counters, not a benchmark. No
`purge`, pressure, `sudo`, signal or quit was run for this research.

## Measuring an action honestly

Test on a Mac under real pressure: record pressure, `vm_stat` deltas, swap and per-process footprint, and the task
the user cares about, before and at about 5, 30 and 120 s after, against a no-action control. A rise in free pages is
not a pass; the action helps only if sustained pressure drops and the work gets faster without more page faults or
swap.

## Copy

- Don't promise a system-wide reduction or a faster Mac. Quitting an app ends its work and frees what it held; a
  quit request may be declined or ask to save; queued GPU work may finish.
- Popover: the drawer's line is short ("Using the most memory", "Using the most CPU", "Using the most GPU"); its tip
  says what the values mean and what Quit does: "Quitting an app frees what it uses. macOS reclaims cached memory on
  its own." (RAM); "Recent CPU use: one full core is 100 %, so an app busy on several goes past it. Quitting an app
  ends its work." (CPU); "Approximate GPU time, by app, from the driver's counters. Quitting an app ends its work."
  (GPU). Quit is an icon-only button in the row's chevron slot, labeled "Quit <app>".
- Outcomes per row: `quitting…`, `quit`, `still running` (it may be asking to save), `asked to quit` (sent, and Whole
  couldn't tell what came of it), `refused`, `not quit`. Each belongs to the launch it was asked of, never shown on a
  relaunch of the app in the same row. A row with two copies of its app says `2 copies` and has no Quit.

## Open questions

- AGX client counters on later macOS builds: re-check the property names on each major release; with none readable,
  the GPU list says so instead of guessing.
- A read-only memory-pressure explanation (pressure, compression, swap) may still be worth a line in the RAM trend.
