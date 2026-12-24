# Clean plans: WholeKit API and design note (#41)

Implementation reference for #41 (read-only clean planning, overlap resolution, single-use plan store, saved per-preset
summaries, IPC methods, and `whole clean plan` / `whole clean show`), plus the internal seam for #42 (`safe` / `apply`)
and the window (#44, #45). User-facing wire contract: [CLI.md](../CLI.md#whole-clean-plan-and-whole-clean-show).
Architecture and bounds: [STACK.md](../STACK.md#clean-plans). Planning leaves user files untouched.
Explicit session plans save [session history](../STACK.md#clean-sessions) (#108). [Runs](CLEAN-RUN-API.md)
can permanently delete eligible Safe items in Release. Review remains disabled. Dry runs also write receipts. The
[current Disk and agent workflow](../STACK.md#disk-and-agent-guidance) uses this API with existing plan and item IDs.

## Use

```swift
let chokepoint = DeletionChokepoint(flavor: flavor)
let planner = CleanPlanner(
    catalog: catalog,                    // CleanCatalog(data:), as CleanRulesService loads it
    sources: .init(apps: …),             // as for CleanProcessCheck
    chokepoint: chokepoint,              // the app's only one
    access: { await probe.check().fullDiskAccess })  // ProtectedRootsAccessProbe
let plans = CleanPlans(planner: planner, summaries: .defaults(.standard))  // one for the whole app
```

| Call on `CleanPlans` (actor) | IPC / CLI | Notes |
|---|---|---|
| `plan(_ preset = .balanced, progress:) async throws -> CleanPlan` | `clean.plan` / `whole clean plan` | The CLI passes its own default (`balanced`), never the remembered preset. Cancelling the task stops the search, keeps nothing, and leaves the last summary unchanged |
| `show(_ id) throws -> CleanPlan` | `clean.show` / `whole clean show` | Identical to what `plan` returned |
| `lastSummary(_ preset) -> CleanPlanSummary?` | `clean.plan.last` / `whole clean plan --last` | `nonisolated`, reads `UserDefaults` only. IPC wraps as `{"preset", "summary": CleanPlanSummary \| null}` |
| `use(_ id, for:, only:, exclude:) throws -> CleanPlanUse` | `clean.safe`, `clean.apply` through `CleanEngine` | Internal. See below |

`CleanPlan`, `CleanPlanSummary` and `CleanPlanProgress` are `Codable` and are the JSON: pass them to `WholeJSON.value(of:)`.
`CleanPresetSetting(defaults:)` is the remembered preset. Only the review area on the Disk page saves it.

## JSON

- **Plan:** `id`, `preset`, `checkedAt`, `expiresAt`, `sessionID` (omitted for plain plans), `complete`, `coverage[]`, `items[]`, `totals`.
- **Item:** `id`, `target`, `description`, `group{id,name,symbol}`, `rule`, `source`, `tier`, `regenerates`, `disposal`,
  `explanation{why,afterRemoval,unknown,whyNotActing,guidance,commands[]}`, `reclaimableBytes`, `apparentBytes`,
  `sizeReason`, `modifiedAt`, `count`,
  `selected`, `authorization`, `reason`, `reasonApp`, `unblockedByQuitting[]`,
  `nested[]{id,rule,reclaimableBytes}`.
- **Target:** `{"type":"file", path, pathRedacted, device, inode, kind, modifiedSeconds, modifiedNanoseconds}` or
  `{"type":"informational"}`.
- **Coverage** includes `rule`, `name`, `status`, `reason`, `omittedCount` and, since #119, `tier` and `disposal`.
  Older summaries without the latter two fields have unknown tier availability. `openAppSafeBytes` is the Safe bytes
  blocked only by open apps.
- **Open apps:** `unblockedByQuitting` has the bundle ids to quit when open apps are all that blocks a Safe item. The item
  stays blocked and can't be run from that plan. A tool without an app or anything running inside the item keeps it
  null, except a catalog guard reviewed as the app's `helperOf` (Xcode's build service), which quits with that app.
  Quick Clean asks the person, quits the apps normally (`CleanAppQuits`), makes a fresh plan and narrows it to the picked items, matched by rule, path, device and inode.
  Quick Clean keeps caches for apps it cannot safely ask to quit, including multiple copies and unreadable targets.
  Skip also protects every app still waiting for confirmation of departure, even if it exits before the new plan.
- **Totals:** `eligible{safeBytes,reviewBytes,safeItems,reviewItems,unknownSizeItems}`,
  `selected{safeBytes,reviewBytes,estimatedDeletedBytes,estimatedTrashedBytes,items,unknownSizeItems,groups[]}`,
  `blocked` and `reportOnly` `{bytes,items,unknownSizeItems}`. A group row is per tier.
- **Progress:** `phase` (`finding`, `measuring`), `done`, `total`. No path.

Sizes, `modifiedAt` and `omittedCount` are `null` when unknown. Other absent fields are omitted.

| Enum | Values |
|---|---|
| `preset` | `light`, `balanced`, `deep` |
| `source` | `rule` |
| `tier` | `safe`, `review` |
| `disposal` | `delete`, `trash`, `reportOnly` |
| `authorization` | `automatic`, `approval`, `none` |
| `reason` | `notTicked`, `reportOnly`, or a block: `dismissed`, `appRunning`, `processUnknown`, `ownerUnknown`, `guardUnknown`, `tooRecent`, `keptNewest`, `otherVolume`, `refused`, `incomplete`, `tooLarge`, `trashUnavailable`, `containsKept` (shown in this order when there are several) |
| `sizeReason` | `notFound`, `notMeasured`, `notReported`, `toolMissing`, `needsPermission`, `readFailed` |
| coverage `status` | `complete`, `unreadable`, `needsPermission`, `incomplete` |
| coverage `reason` | `readFailed`, `searchLimit`, `overBudget`, `itemUnreadable` |

All but `preset` decode an unknown value as `unknown`. Use `item.isExecutable`, which is false for any of them, rather
than `selected` alone. `appRunning` without `reasonApp` means a program is running from inside the item.

| Error | When |
|---|---|
| `clean-plan-not-found`, `clean-plan-expired`, `clean-plan-used` | By id. Whole forgets older reasons and everything at quit, then says not found |
| `clean-plans-busy` | Four plans are live. A live plan is never dropped for a new one |
| `reply-too-large` | The whole reply doesn't fit a frame. Nothing is kept |
| `clean-selection-invalid`, `approval-required` | From `use` only |

## IPC, CLI, and Debug fixture

- **IPC methods:**
  - `clean.plan` with `{"preset": "light"|"balanced"|"deep"}` (and optional `"fixture": true` in Debug builds only)
    replies with `CleanPlan` and streams `CleanPlanProgress` frames (`phase`, `done`, `total`; never paths or names).
    Running in the request's task means a client disconnect cancels the scan and keeps nothing.
  - `clean.show` with `{"planId": "<id>"}` replies with the live `CleanPlan`.
  - `clean.plan.last` with `{"preset": "light"|"balanced"|"deep"}` replies with
    `{"preset": "<preset>", "summary": <CleanPlanSummary | null>}` without scanning.
- **CLI (`CleanPlanCommand.swift`):**
  - `whole clean plan [--preset light|balanced|deep] [--last] [--json]` (default `balanced`; client timeout **120 s**
    for `clean.plan`; Ctrl-C cancels; progress on terminal stderr).
  - `whole clean show <plan-id> [--json]` (`<plan-id>`: 1–256 UTF-8 bytes, no ASCII control characters).
  - Terminal output escapes control characters including U+2028 and U+2029 (the fixture's disguised name exercises
    U+2028), reports incomplete coverage and which rules aren't complete, and prints unknown (`null`) sizes explicitly.
  - `clean.plan` and `clean.show` are the only replies that may include a top-level `~/Downloads` item name
    (`pathRedacted: false`); deeper paths or items below other protected roots redact to the closest allowed folder
    (`pathRedacted: true`). Summaries (`--last`), progress frames, and errors never contain item paths or private names.
- **Debug fixture isolation (`#if DEBUG`, absent from Release):** `whole clean plan --fixture` (invalid with `--last`,
  exit 64) sends `{"preset": ..., "fixture": true}` to `clean.plan`. `CleanPlanFixture.make(summaries:)` creates a
  fresh private temporary home (`mkdtemp`, no caller-supplied path), runs a non-live chokepoint over synthetic rules,
  and uses an isolated summary store so real `UserDefaults` summaries are never overwritten.

## Consumption by the run engine

- `use` checks the plan and the selection and uses the plan up in one synchronous step. A refusal leaves the plan live. It
  refuses Review items. Review approval is outside the current scope. With `.safe` only Safe items can be named or
  chosen. `CleanEngine` is its only caller.
- `CleanPlanUse.items[]` has `deletion` (ready for the chokepoint), `object.rules` and `nested[].rules` (every guard to
  check again) and `nested[].candidate` (identities). Dispose of `deletion` only: the nested items are inside it.
- The chokepoint compares a Review folder's date and complete contents whatever `regenerates` says.
- `deletion.estimatedBytes` is nil when the size is unknown.

## How it decides

1. Each rule is searched. Places that couldn't be looked at are kept as gaps. Protected places aren't opened without full
   access (`partial` isn't enough).
2. Matches on one path become one object, with the stricter tier and every block. Names of one hard-linked file share
   their blocks.
3. A folder with a Review match in it becomes Review.
4. `DeletionChokepoint.examine` runs disposal's own policy, walk and identity checks, read-only, and measures the item. For
   Review folders it also takes the contents.
5. Each rule keeps its largest items within its budget. The rest become gaps.
6. A folder is blocked by a gap it overlaps, or by anything blocked, dismissed or informational in it.
7. The preset ticks. A ticked folder absorbs what's in it, as one item.

Planning uses `simulatorList()`, not `runOwningTool(.listSimulators)`, because that one writes to the operations log.

## Limits

`CleanPlanLimits`, and constants in `CleanPlans` and `CleanRuleMatcher`.

| Limit | Value | Over it |
|---|---|---|
| Items, and encoded bytes, per rule | 500, 256 KiB (#46) | `overBudget`, with the exact count left out |
| Matches per rule | 10,000 | `searchLimit`, count unknown, the rule's items blocked |
| Contents snapshot per item, per plan | 100,000 and 200,000 entries | The item is `tooLarge`, with its size |
| Entries measured per item | 5,000,000 | The item is `tooLarge`, without a size |
| Live plans | 4, for 15 minutes each | `clean-plans-busy` |
| Encoded reply | 4 MiB frame | `reply-too-large` |
| App `clean.plan` deadline | 110 s | Includes time queued behind another plan. |
| CLI `clean.plan` client timeout | 120 s | `timeout` ends the client wait. Cancellation before the app saves a plan leaves the prior summary intact. A timeout alone cannot rule out a completed save. |

**Measured** 2026-12-15 on the development Mac (macOS 27.2), optimized build, one folder of 100,101 entries (empty files,
paths about ten levels deep): 1.8 s with a snapshot and about 35 MB of memory for it, so 18 µs and 350 bytes per entry.
Four plans at the limit hold about 280 MB. Before `DeletionPolicy` folded its lists once instead of for every entry,
the same walk took 9.6 s.

## Known limits

- **Light and Balanced tick the same items.** VISION defines no difference between them yet.
- The shipped catalog has no `trash` rule and refuses overlapping templates, so Review, nesting and merging are covered by
  fixtures only until #46 and #47.
- A hard-linked file counts once, also when a link outside the plan would keep its space in use. Files that share
  blocks as clones count only what's private to each, so removing both can free more.
- No reason produces `ownerUnknown` yet. Simulator rows have a count, not the devices' ids.
- Plain plans ignore session keeps. A resumed plan reads its session’s keeps, and a run checks again before each item.
- Popover refreshes (#44) use `refreshSummary`, which saves the summary and keeps no plan, so they take none of the four
  places. They do share the one scan queue, so `clean.plan` can wait for one.

## Installed-build checks

Live runs are recorded in [ACCEPTANCE.md](ACCEPTANCE.md#maintainer-confirmation-december-24-2026). The steps below
have no result of their own on a real signed
build (and Debug build for `--fixture`):

- **Cold and warm `whole clean plan` / `--last` / `show`:** confirm `whole clean plan --json` returns a valid `CleanPlan`,
  `whole clean show <id> --json` returns the identical payload without rescanning, and `whole clean plan --last --json`
  returns the persisted `CleanPlanSummary` (without items or paths) across an app restart.
- **No permission prompts and no log/filesystem side effects:** run with and without Full Disk Access; confirm no macOS
  permission prompt appears, `needsPermission` coverage appears when FDA is not `granted`, and `whole clean log` gains
  no entries.
- **Progress, cancellation, capacity, and expiry:** confirm stderr progress updates on a terminal and clears on exit,
  Ctrl-C cancels an in-flight scan without saving a plan or overwriting `--last`, a 5th concurrent live plan returns
  `clean-plans-busy`, and `show` returns `clean-plan-expired` after 15 minutes (or `clean-plan-not-found` after quit).
- **Debug `--fixture` isolation:** in a Debug build, confirm `whole clean plan --fixture` exercises Safe, Review,
  blocked, incomplete, `needsPermission`, `reportOnly`, and U+2028 disguised names without touching the real home or
  overwriting real `--last` summaries, and confirm `--fixture` is absent from Release builds.
