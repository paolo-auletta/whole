# Clean runs: WholeKit API (#42, receipts #109)

What runs `whole clean safe` and `whole clean apply`: the engine, its IPC methods and the app's lifecycle calls. Release
enables Safe deletion only. Plans: [CLEAN-PLAN-API.md](CLEAN-PLAN-API.md).

## Use

```swift
let engine = CleanEngine(flavor: flavor)  // one for the whole app; cheap, reads nothing until used
let result = try await engine.run(
    .init(planID: id, command: .safe, only: nil, exclude: []), of: plans, origin: .cli
) { progress in … }
```

| Call on `CleanEngine` (actor) | Who calls it |
|---|---|
| `run(_:of:origin:progress:) async throws -> CleanRunResult` | `CleanRunService`, with one IPC method for each command, and later the review area on the Disk page. The entry point sets `command` and `origin`; never read them from the request |
| `startLaunchRecovery()` | The app, once at launch. Returns at once. Recovers only with a gate on, then looks after stored receipts whatever the gates are |
| `quit() async` | The app, in `applicationShouldTerminate`. Refuses new runs, finishes the current item, waits for the summary |
| `CleanPlanFixture.engine(for:)` (Debug) | For a fixture plan: always dry, with its log and receipts in the made-up home |

`plans` must be the app's one `CleanPlans`, which `CleanPlanService` builds lazily. `owner(of:)` (internal) gives the store
that has a plan, and says if it's the Debug fixture's.

**A throw is always a refusal with nothing run and the plan still usable.** `WholeError` codes: `clean-plan-not-found`,
`clean-plan-expired`, `clean-plan-used`, `clean-selection-invalid`, `approval-required`. `CancellationError` means the
caller went away, or Whole is quitting, before the plan was used up. After that there's always a result.

To stop a run when a client disconnects, cancel the task that called `run`.

## IPC

`clean.safe` and `clean.apply` (`CleanRunService`) take the same parameters:

```json
{"planId": "<id>", "only": ["<item id>"], "exclude": ["<item id>"]}
```

- `only` and `exclude` are optional lists of strings. `null` isn't a list. **`"only": []` selects nothing**, and still uses
  the plan up, so leave `only` out for the whole selection.
- Any other field (`approval`, `force`, `origin`, `fixture`, …) and any wrong type is `usage`, before anything is loaded. The
  message repeats nothing from the request.
- The reply is `CleanRunResult`, and each `progress` frame a `CleanRunProgress`. Frames are coalesced: any can be missing.
- The method is the command, and the origin is always `cli`.
- Refusals are the codes above. While Whole quits it's `internal`, with the plan unused.
- **No deadline in the app.** A client that times out closes its connection, and that stops the run after the current item.
  The CLI needs a generous timeout, and shouldn't say that nothing happened: `clean.log` with the plan's id has the result.
- A plan made with `"fixture": true` is recognized by its id. It runs with `CleanPlanFixture.engine(for:)`, never the real
  engine, whose log doesn't see it.

## Result

`CleanRunResult`, `CleanRunItem`, `CleanRunTotals` and `CleanRunProgress` are `Codable` and are the JSON.

- `runID` (the same in the log), `planID`, `command` (`safe`, `apply`), `origin` (`app`, `cli`).
- `dryRun`, and `closedGates[]` with the switches that made it so: `safeDeletion`, `reviewTrash`.
- `stopped`: why items were left without being looked at: `clientDisconnected`, `appQuitting`, `recoveryBusy`,
  `recoveryFailed`, `logUnavailable`, `receiptUnavailable`. Absent otherwise.
- `items[]`: `id` (the plan's), `rule`, `label` (fixed text), `tier`, `disposal`, `outcome`, `reason`, `reasonApp`,
  `estimatedBytes` (`null` when unknown).
  - `outcome`: `deleted`, `trashed`, `wouldDelete`, `wouldTrash`, `skipped`, `failed`, `conflict`.
  - `reason`: the guards (`appRunning`, `processUnknown`, `guardUnknown`, `tooRecent`, `keptNewest`, `dismissed`,
    `containsKept`, `trashUnavailable`), the item (`changed`, `refused`, `otherVolume`), the run (those of `stopped`,
    `anotherRun`, `stagingUnavailable`), `systemError`, and for conflicts `keptInStaging`, `restoredBeside`,
    `partlyRemoved`. The log has the exact text.
- `totals`: for each outcome `{bytes, items, unknownSizeItems}`.
- `freeSpaceChange` (`null` for a dry run), `logFailed`, and `recovery` `{runID, restored, conflicts}` when a live run
  first had something to restore.
- `sessionID`, and `receiptID` for the run's [receipt](#receipts). Each is absent when there's none. Without a receipt
  nothing was touched.
- `receiptError`: a `WholeError` code for why the receipt is missing (no `receiptID`) or lacks part of the run. On a live
  run it's also why an earlier run's receipt couldn't be completed, and then nothing was touched.
- `succeeded` (not in the JSON) is the exit code: only a live run that had items and removed none exits 1.

Strings are extensible and decode as `unknown`. Nothing here holds a path or a private name.

## How a run goes

1. `CleanPlans.use` checks the plan, the selection and cancellation, and uses the plan up, in one synchronous step.
   Today it refuses Review. In #111's explicit interactive `apply` mode, Whole authenticates the exact selection
   first, then checks and consumes the internal approval with the plan in that same synchronous step. Ordinary
   `apply` stays noninteractive.
2. For a live run only: waits for launch recovery, then recovers again as its own run in the log. Retained conflicts don't
   block it. If recovery is busy, can't read staging, can't log or can't complete a receipt, every item is skipped.
3. One job on the chokepoint's serial queue takes all the items: a synced start entry, the receipt with every item
   `pending`, the items in plan order, a summary, and the receipt's end.
4. For each item: `CleanPlanner.recheck` repeats every guard of every rule that matched it and everything nested in it,
   the processes last. It runs while the queue is held, so nothing comes between the answer and the disposal. After 60 s
   it counts as unknown. Then the chokepoint's own checks, the disposal, the log entry and the receipt's outcome.

`recheck` covers the guards the catalog has today. A new one (open files, Git tracking, recent projects: #46, #47) goes
beside the others in `CleanRuleMatcher`, so planning and running share it.

## Receipts

Storage, privacy, retention and limits: [STACK.md](../STACK.md#clean-receipts). Commands and JSON:
[CLI.md](../CLI.md#whole-clean-receipt).

- **Dry runs** store one too, and so can drop older ones. If it can't be stored, every item is skipped with
  `receiptUnavailable`. `logUnavailable` is only for the log, and `receiptError` has the cause.
- **If the receipt fails partway**, the finished items keep their real outcome in `CleanRunResult`, any intent of the
  current item stays for recovery, and the rest are skipped. If the log fails instead, the receipt stops there too: the items
  it lacks stay `pending`, with `logFailed` set and no `receiptError`.
- **If an intent names a missing or damaged receipt**, recovery moves nothing for it: the staged object and the intent
  stay, as a conflict. It goes on to the others, but every live run then skips all its items (`receiptUnavailable`, with
  `clean-receipt-not-found` or `clean-receipt-corrupt`) until that's resolved. Dry runs aren't affected.
- **Undo is retired.** `CleanReceiptWriter.eligibility` and `settleRestore` are its seam, and `available` is only
  what was last seen: undo must check again. `kind: "undo"`, `undoes`, `restoredBytes` and `approvalID` (#111) are in the
  format, but nothing sets them yet.

## Shipped gates

`DeletionGates.shipped` is the only source of both switches, and Release enables `safeDeletion` (#43).
`reviewTrash` remains off (#118). The app already calls `startLaunchRecovery()` at launch and `quit()`.

## Known limits

- **Whole has no way to repair or give up on a missing or damaged receipt** that an intent names. It's never dropped, so it
  blocks live runs until someone steps in. This matters from #43 on.
- **Quitting has no time limit** while an item is being removed: ⌘Q and logout wait for it and the summary. Dry runs
  remove nothing, so this matters from #43 on.
- A run that ends because Whole quits has its result in the log and its receipt, but the reply may not reach the client
  before the socket closes.
- The app's two lifecycle calls are only built, not tested: the engine's side of both is.
