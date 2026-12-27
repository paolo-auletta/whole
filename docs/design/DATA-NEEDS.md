# Data behind the views

[Design system](README.md) · [CLI fields and errors](../CLI.md) · [Architecture](../STACK.md)

## Shared behavior

- **C1 · Freshness.** Show the timestamp of the sample, scan, test or plan. A saved result keeps its original date. Unavailable readings stay unknown.
- **C2 · Progress.** Use the operation’s existing phase and counters. Coalesce UI updates on the shared sampling clock. A stalled or partial operation must remain distinguishable from a completed one.
- **C3 · Privacy.** The app can show local names. General IPC listings aggregate protected roots. Only a live Clean plan may expose matching private names. Keep them out of saved summaries, errors, progress, logs, receipts, chat prompts and site fixtures.
- **C4 · Cleanup.** Group candidates by the reviewed catalog. Show measured and estimated savings separately. A preview, an aggregate and a run receipt answer different questions.

## Sources

| Surface | Native source | Scriptable counterpart |
| --- | --- | --- |
| Monitor and trends | Monitor model, sensor samples and timestamped history | `whole status` and `whole sys stats` provide snapshots. Chart history stays in the app. |
| Consumers | Resource snapshots grouped by app instance | `whole sys consumers` and the separate planned quit flow |
| Network | Live rates, per-app traffic and the last speed test | `whole net` commands for throughput, tests and diagnosis |
| Keep Awake | Session duration, remaining time and separate lid-helper state | `whole awake` reports both the session and the hold |
| Quick Capture | Shortcut, permission, selected screen region and recognized text | `whole status` reports settings. Only an interactive selection starts capture. |
| Menu bar | Running scan, speed test and awake session, plus activity preferences | Status and operation replies. Layout and acknowledgement stay in the app. |
| Settings and Agents | Permission probes, login state, installed skills and local prompt choice | `whole doctor` verifies installation. Copying a prompt is a local action. |

## Disk analyzer

Use the saved scan for the overview. A new measurement reports coverage, omissions, category totals, folder sizes and time. The list and sunburst share one tree and one ranking. A category’s hue follows its size in the root. System stays gray. Keep uncovered space separate from available space.

Use `whole disk` for the saved overview and `whole disk analyze` for a fresh measurement. See the [scan benchmark](../research/DISK-SCAN.md) and [tree study](../research/DISK-TREE.md) for historical tradeoffs.

## Quick Clean and agent cleanup

The popover and window use the same Safe planner. A preview can narrow the selection. Quitting an app requires revalidation and a fresh plan. A live run reports outcomes, estimates and the measured volume delta separately. Review and Trash entries are informational.

The prompt carries no scan results, filenames or paths. Supervised and Full access govern what the user asks an external agent to do. The engine’s gates are independent. See [cleanup workflow](../CLI.md#agent-cleanup-workflow), [plans](../research/CLEAN-PLAN-API.md) and [runs](../research/CLEAN-RUN-API.md).

## Anonymous usage

Off until the user turns it on in the onboarding, the popover's one question or Settings. `UsageRecorder` then keeps two weeks of totals in `UserDefaults`: whether Whole was opened, how often each of five features was used, and `whole` requests by name. Turning it off deletes them. `UsageReport` is the whole message: the day, version, weeks since sharing began, active days, features and commands. It has no identifier, time, path, app name, captured text or network detail, and `UsageMessage` shows every field.

`UsageSender` posts each finished day once to `https://whole.paolo.sh/api/usage`, at launch or within an hour of midnight, on the sampling clock. A day that fails waits up to a week. The site keeps only known names, adds the counts to everyone's daily totals and stores neither the message nor anything about its sender. A new feature or command must be added there too (`lib/usage.ts` of the admin site), or it's dropped. A Debug build sends only where `-WholeDebugUsageAddress` says.
