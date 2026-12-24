# Research: Idle cost of the menu bar item

> Investigation for #20, run 2026-11-24 on an Apple M4 (16 GB),
> macOS 27.2, two displays, with the installed Release build of `main` at `7d900ee`. Code in
> [`Spikes/StatusItemCost/`](../../Spikes/StatusItemCost/) (throwaway; not in the app, WholeKit, lint or CI).

## TL;DR

**The < 0.1% idle CPU target measured the wrong thing, and Whole's own code isn't what costs.** At idle Whole
averages **0.70 mW** of energy. Almost all of that goes to AppKit redrawing the status item each time its text
changes.

1. **Cost scales with title changes, not ticks.** Each change of the status item's text costs about **22 M
   instructions (about 1.7 mJ)**, mostly AppKit rendering the item's snapshot ("replicant") for each display. A tick
   that leaves the text alone costs almost nothing: a copy that never changes its text uses 0.007 mW and 0.006% CPU.
   With a live CPU readout that changes most ticks, 0.1% CPU can't be met at a 2 s interval.
2. **Whole costs what a bare status item costs.** A minimal app that sets the same title the same way uses
   0.68 mW against Whole's 0.70 mW. The `CPUSampleBox` write, the observable model, the IPC socket and the item's
   setup (autosave name, fixed width, target/action) make no measurable difference. There's nothing in Whole's code
   left to fix.
3. **`ps` CPU time overstates Whole by about 1.5×, and points the wrong way.** Launched through LaunchServices,
   Whole runs entirely on efficiency cores. The same work launched from a terminal runs 60–70% on performance cores:
   it shows *less* CPU time (0.22% against 0.39%) but uses **4× the energy** (2.74 mW against 0.68 mW). The earlier
   "2.2× a bare status item" finding was this effect, not extra work in Whole.

**Decision:** replace the CPU-percent target with an energy budget measured from the process's own counters
(`proc_pid_rusage`): **< 1 mW average over 5 minutes, panel closed, at the default 2 s interval.** Whole passes at
0.70 mW. Keep recording CPU time alongside it, and measure the installed app launched by LaunchServices, never a
copy started from a terminal. STACK §3 is updated to match. The remaining lever is how often the title changes;
that belongs to power-aware sampling (#7), not to this issue.

## Method

[`measure.sh`](../../Spikes/StatusItemCost/measure.sh) runs several copies of a small `LSUIElement` app
(`statuscost`), each with a different title policy, launched with `open -n` the way the installed Whole is. It
measures them side by side, plus the running `/Applications/Whole.app`, over the same window. Running everything at
once means each copy reads the same CPU load, so the title changes about as often in each copy that updates it.

Each copy sets up its item like Whole: an autosave name, a fixed width sized for the widest value, monospaced-digit
`attributedTitle`, and a target/action. Then it reads `host_statistics(HOST_CPU_LOAD_INFO)` on a main-queue
`DispatchSourceTimer` every 2 s, with 10% leeway, like Whole's clock.

| Policy | What it does |
|---|---|
| `none` | Never touches the title after launch: the cost of the clock and the CPU read alone. |
| `change` | Sets `attributedTitle` only when the text changes. This is what Whole does. |
| `step2` | Like `change`, but the shown value moves only when the reading is 2 or more points away from it. |
| `every` | Sets `attributedTitle` on every tick, even when the text is the same. |

The counters come from [`rusage`](../../Spikes/StatusItemCost/Sources/rusage/main.swift), which reads
`proc_pid_rusage(RUSAGE_INFO_V6)` at the start and end of the window: CPU time, instructions retired, cycles,
cycles on performance cores, and energy (`ri_energy_nj`). On SIGTERM each copy reports its tick and title change
counts.

```sh
Spikes/StatusItemCost/measure.sh 300 "none change step2 every"   # policies, 5 minutes
BARE=1 Spikes/StatusItemCost/measure.sh                          # adds `change` launched from the shell
INTERVAL=5 Spikes/StatusItemCost/measure.sh 300 change           # another tick interval
```

## Results

### Title policies, 2 s interval, 300 s window

Normal desktop use in the background (load average 3–5), panel closed, nothing clicked.

| Process | CPU (`ps`) | Instructions | Cycles | On P-cores | Average power | Title changes |
|---|---|---|---|---|---|---|
| `none` | 0.006% | 19 M | 28 M | 0% | 0.007 mW | 0 / 156 ticks |
| `step2` | 0.254% | 1,795 M | 1,392 M | 0% | 0.507 mW | 82 / 156 |
| `change` | 0.389% | 2,561 M | 1,940 M | 0% | 0.676 mW | ~117 / 156 |
| **Whole** | **0.407%** | **2,590 M** | **2,033 M** | **0%** | **0.698 mW** | (same readings as `change`) |
| `every` | 0.516% | 3,390 M | 2,613 M | 0% | 0.918 mW | 156 / 156 |
| `change`, launched from the shell | 0.216% | 2,505 M | 1,677 M | 61% | 2.740 mW | ~117 / 156 |

Cost per title change is steady across policies: 21.9 M instructions for `change`, 21.9 M for `step2`, 21.7 M for
`every`. Energy per change is about 1.7 mJ on efficiency cores.

### Tick interval

`change` at a 5 s interval over a separate 300 s window, with Whole (2 s) measured alongside:

| Process | Interval | CPU (`ps`) | Instructions | Average power | Title changes |
|---|---|---|---|---|---|
| `change` | 5 s | 0.213% | 1,188 M | 0.268 mW | 54 / 62 ticks |
| Whole | 2 s | 0.501% | 2,878 M | 0.647 mW | (not counted) |

Again 22 M instructions per change. Energy follows title changes per minute, so a back-off from 2 s to 5 s cuts the
idle cost by about 2.5×.

### Where the time goes

A 30 s `sample` (1 ms) of each process, run side by side:

- Most main-thread work is `-[NSStatusItem _updateReplicants]` → `_redrawReplicantSnapshot:sourceView:` →
  `-[NSView _cacheDisplayInRect:toBitmapImageRep:]`: AppKit draws the item into a bitmap for each display's menu bar.
  The rest is Core Animation commits (`CA::Transaction::commit`, driven by `UC::DriverCore`) and `NSButtonCell`
  drawing the title.
- No SwiftUI frames at all while the panel is closed. The panel's hosting view is released on close, as designed.
- The timer callback itself (CPU read, formatting, `CPUSampleBox` write) is a few samples in 30 s.

### Ruled out

Each of these was measured side by side against a copy without it, and none changed CPU time beyond run-to-run
noise (±0.01%): the autosave name; a fixed width exactly equal to the fitting size instead of padded; the
button's target/action with `sendAction(on: .leftMouseDown)`; plain `title` instead of `attributedTitle`;
exponential smoothing of the reading (α 0.3 changed the title 57 times against 59, no saving). How long Whole had
been running didn't matter either: a freshly launched Whole measured the same.

What did change CPU time was the launch path. In one 120 s run, the same bundle launched with `open` reported 0.38%
CPU, its executable run directly from the shell 0.16%, and the bare binary from the shell 0.17%. So the bundle
isn't the difference; LaunchServices is. In a second 120 s run, the `open`-launched copy and the shell copy retired
the same instructions (1,162 M against 1,198 M), but the first ran 0% of its cycles on performance cores and the
second 69%, using 0.96 mW against 3.47 mW.

## Decision

1. **Budget in energy, not CPU percent.** On Apple silicon, CPU time depends on which cores the scheduler picks,
   and that depends on how the process was launched. Energy (`ri_energy_nj`) and instructions retired don't. The
   new budget, recorded and not a merge gate, as before: **< 1 mW average over 5 minutes with the panel closed, at
   the default interval**, measured on the installed app with `Spikes/StatusItemCost/measure.sh`. CPU time stays in
   the report with a note on which cores it ran on.
2. **No code change for #20.** Whole matches a bare status item. The per-change cost is AppKit's, and the only way
   to cut it is to change the title less often.
3. **Changing the title less often is a product decision, left for #7.** The `step2` dead band saved 25% of the
   energy here, at the cost of a readout up to 1 point off. Longer intervals save more (see "Tick interval"). #7
   already pauses sampling on sleep, display sleep and lock, and backs off on Low Power Mode and thermal pressure.
   Those are the states where saving matters most. A dead band, if we want one, fits there.

## Caveats

- One machine (M4, two displays). Each extra display adds a replicant to redraw, so the per-change cost should grow
  with the number of displays. Not measured on one display.
- Energy figures are the kernel's per-process estimate (`ri_energy_nj`), not wall power. They're good for comparing
  processes on the same machine, not for an absolute battery-life claim.
- Background load changes how often the text changes. On a quieter machine the readout changes less and the cost
  drops; these runs were under normal desktop load (load average 3–5), so they're closer to a typical case than to
  the best one.

## Activity chips (#94)

On 2026-12-02, the unsigned Debug build with the panel and activity fixes ran through LaunchServices on an Apple
M4 with one display and macOS 27.2.1. The popover and window were closed, all activities were off, and the sampling
clock stayed at 3 s. After a 10 s warm-up, the same spike's `rusage` tool recorded the app's counters across 300 s.

| Build | CPU time | P-core cycles | Average power |
|---|---:|---:|---:|
| Main, prior 300 s baseline | 0.140% | 0 | 0.156 mW |
| Activity branch | 0.134% | 0 | 0.145 mW |

The branch was 0.011 mW below the prior baseline in this run. The later Settings-only changes do not enter the
closed-window sampling path.

## Clean energy and CLI (#119)

[`Spikes/CleanCost/measure.py`](../../Spikes/CleanCost/measure.py) applies the same method to Clean. It compares idle,
`clean plan --last` reads and, only with `--plans`, fresh plans, and reports the app and the `whole` process separately.
**No results yet:** it has only been run against stubs.

```sh
APP=/Applications/Whole.app
Spikes/CleanCost/measure.py --cli "$APP/Contents/Helpers/whole" --pid "$(pgrep -f "^$APP/Contents/MacOS/Whole")" --plans 3
python3 Spikes/CleanCost/test_measure.py   # stubs only, never touches Whole
```

- It measures an app that is already running and refuses a CLI from another bundle, a build replaced since launch, a
  parent other than launchd, or a socket owned by another process. If the app quits, it stops before the next call.
- `--plans` scans the real home read-only and replaces that preset's saved summary. At most 3 plans are made, leaving
  one of the 4 slots free if none was taken; they expire after 15 minutes. `clean-plans-busy` ends that phase.
- Replies are parsed in memory and dropped. Only totals are printed, and nothing is written to disk.

Limits, besides the caveats above:

- "Above idle" subtracts the mean of an idle window before and one after. Title changes vary with load, so the idle
  drift is printed beside it; a smaller cost can't be told from zero.
- Work done for Whole by macOS services isn't counted. The app's finished child processes are counted as CPU only.
- The CLI starts from a terminal, so it may use performance cores. CLI and app CPU times aren't comparable; compare
  energy and instructions.
- Up to 3 plans are too few for percentiles, and the first may read a colder file cache. Nothing clears the cache, so
  it isn't a true cold run.
- A parent of launchd is needed for a LaunchServices launch but doesn't prove it. If the app quits just as a call
  starts, the CLI can still relaunch it; the run then stops.

### Quick Clean release check (#43), 2026-12-16

Signed Release at `3c96a6f`, installed and launched by LaunchServices on Apple M4, macOS 27.2.1.
After a completed read-only plan and the package tests, `Spikes/StatusItemCost/measure.sh 300 none`
reported 0.362% CPU, 44% P-core cycles and 3.512 mW for Whole. The static control used 0.005 mW.
The same process measured 17 MB before and 38 MB after with `footprint`. Whole reported a 3 s sampling
interval after the window. The script's 2 s setting applies to its control. No CLI calls or scans were
initiated by the tester in the window.

This exceeds the 1 mW target. Window visibility and other activity were not independently verified.
Repeat with confirmed closed surfaces and a matched baseline before attributing the difference to Clean.
The open and reclosed popover footprint check remains pending. Earlier 180 s samples (0.451 and
3.307 mW) overlapped development work and are unsuitable as acceptance baselines.

### Isolating interaction from idle, 2026-12-16

The 3.512 mW window above ran from approximately 12:07:30 to 12:12:30 local time. The installed Whole process recorded
seven AppKit `sendAction:` events at 12:07:38. That sample included interaction and cannot establish idle cost.

In a second 300 s diagnostic recording of the same process, the mean was 4.243 mW. One 10 s interval
containing AppKit actions at 12:27:05–07 measured 123.399 mW and 4,240 million instructions. The other
29 intervals averaged 0.130 mW. The next interval was already back to 0.159 mW. One brief burst can
account for a five-minute average above target. The diagnostic does not identify which control was used.
Do not discard individual high samples to pass the budget. Measure a separate uninterrupted window.

Signed Release `df39688` on the same Mac, after installation through LaunchServices and a completed
read-only plan, passed the five-minute closed-panel target on 2026-12-16. The full
`Spikes/StatusItemCost/measure.sh 300 none` window measured **0.124 mW**, 0.121% CPU, 619.2 million
instructions and 0% P-core cycles. The static control measured 0.004 mW. Whole’s footprint went from
17 MB to 16 MB. A separate observer sampled the on-screen window list once per second throughout
the run and saw no Whole window. No intervals were dropped. The open-panel footprint remains unverified.

An earlier repeat produced only a control row. An unanchored process match could include shell commands
mentioning the bundle, and the counter reader silently skipped a multi-PID argument. The script now
matches the executable at the start of the command, rejects multiple instances and checks the counter rows.
