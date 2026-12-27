# Working on Whole

Whole is a native macOS menu-bar utility suite with an agent-facing `whole` CLI. `CLAUDE.md` links here.
This is only the working brief; detailed decisions and research live in `docs/`.

## Commands

CI uses Xcode 27.2 and Mint. Xcode 27.3 is supported locally with `make ci CI_XCODE_VERSION=27.3`.

```sh
make bootstrap  # install pinned XcodeGen
make gen        # regenerate the gitignored Xcode project; never edit it
make build      # Debug; CONFIG=Release make build for Release
make test       # WholeKit and CLI tests
make fmt        # format Swift
make lint       # formatting + design checks
make gallery    # Swift specimens, e.g. PAGE=Agent SCHEME=dark
make design-sync  # regenerate Landing/dist/design.css from Swift
make design-check # check chat colors, generated CSS and the WebKit demo
make design-live  # compare production CSS with the native tokens
make ci         # the full checks on a clean, unsigned checkout of HEAD
make run        # build and launch Debug through LaunchServices
make install    # signed Release to /Applications, CLI + skills links
scripts/release.sh build    # the public download, maintainer only (docs/STACK.md, "Public releases")
```

For installation, copy `Config/Signing.local.xcconfig.example` to `Config/Signing.local.xcconfig` and set a team.
Never sign the app ad-hoc: that resets Full Disk Access. CI builds unsigned.

## Where things go

- `App/` — UI, sampling-clock wiring, and lifecycle only. MainActor by default.
- `Packages/WholeKit/` — logic, sensors, services, IPC, and Swift Testing tests. Nonisolated by default.
- `Packages/WholeKit/Sources/WholeCLICore/` — ArgumentParser commands, testable without the app.
- `Packages/WholeKit/Sources/CWholeShims/` — small read-only C shims used only by WholeKit.
- `Packages/WholeKit/Sources/WholeAwakeHelperCore/` — all the root lid helper links; WholeKit re-exports it. Keep it small.
- `CLI/main.swift` — one-line executable entry point.
- `AwakeHelper/` — the lid helper, Whole's only root process.
- `Rules/` — the reviewed cleaning rules, data shipped inside the app.
- `Skills/` — versioned Agent Skills shipped inside the app.
- `Config/`, `project.yml` — build settings and the XcodeGen spec.
- `Spikes/` — throwaway experiments, outside the app and CI.

The CLI is a thin client: parse → one Unix-socket request → print. Anything requiring state or permissions belongs
in the running app. Launch the app through LaunchServices, never `posix_spawn`.

## Working rules

- Keep changes focused: one issue ≈ one PR, with checks reported. Work is tracked in GitHub issues.
- Put logic in WholeKit and test it with Swift Testing. Inject system calls/filesystem boundaries; use fakes.
- Don't block the main actor or Swift cooperative pool on syscalls. Use the existing owned queues/threads/readers.
- Use the single sampling clock. Expensive reads are on demand, not new timers. Re-measure idle energy for clock work.
- An unreadable sensor is `nil`, never fake zero. The SMC is read-only.
- CLI output follows `docs/CLI.md`; `whole/v1` grows by additive fields only. Every scriptable user capability has
  a command with `--json`. Interactive capture is intentionally not scriptable.
- IPC handlers live in WholeKit behind `IPCRouter`. One request per connection; bound time, output, and child processes.
- Use design tokens/primitives for UI, not local literals. Update the Gallery and [design guide](docs/design/README.md) together.
  Check the matching demo and feature cards, and run `make design-check` for shared changes. Use `LANDING=/path/to/Landing`
  for a separate website checkout. A PR push does not publish the site. Verify an authorized release with `make design-live`.
- Keep diffs minimal and follow existing naming/style. No new dependencies without asking.
- Run `make ci` before a PR and on the commit to be merged. Human-only Mac checks stay pending, never claimed done.

## Disk and cleanup scope

Prioritize the Disk analyzer, a native Safe Quick Clean preview on Disk, and agent-guided investigation.
The bundled `whole-clean` skill works with **Ask your agent**, which copies a generic prompt without paths, filenames, scan data or private context.
Only the button beside a chosen folder adds that folder's path, and it asks the agent to look first even with Full access. Existing Clean commands,
sessions, receipts and logs remain compatible. Review rules and moves, Undo, approvals, agent proposals and expanded
session UI or workflows are retired.

## Safety invariants

- **No arbitrary-path deletion.** Only `CleanEngine` reaches disposal and recovery through `DeletionChokepoint`
  and its owned serial queue. Use the validated home from `userHomeDirectory()`; fail closed, with no environment
  path overrides. Reject Never paths using NFC and full Unicode case folding. Walk no-follow from home and match the
  held parent device/inode before staging or restoring. Non-regenerating directories and every directory going to
  the Trash require a complete recursive contents snapshot.
- **Staging and recovery.** Each flavor uses private 0700 staging and an exclusive nonblocking lock for live runs
  and recovery. Exclusive moves and identity checks also protect plans across flavors. Sync the intent before an exclusive move and verify the staged identity. Recovery opens existing
  staging without creating it, matches the recorded identity, restores exclusively into the original parent
  identity, retains conflicts and never resumes deletion. Live runs recover at launch and before disposal and stop
  if recovery is busy or fails. Use fake homes for all destructive tests; the live disposal and fake-home injection
  seams are internal Debug-only.
- **Plans and gates.** Plans are single-use, expire after 15 minutes on a monotonic clock that counts sleep and can only be narrowed
  by selected item IDs. `clean.safe` and `clean.apply` use the same plan store as `clean.plan`, accept only
  `planId`, `only` and `exclude`, and set the command and CLI origin themselves. Consume the plan synchronously,
  repeat every guard just before each item and skip on unknown. A Debug fixture has an isolated never-live engine.
  `DeletionGates.shipped` enables Safe deletion only (#43). Runtime input cannot change either gate.
  Review requires its separate #118 gate. One closed required gate makes the whole run dry. The app waits for
  the current item and summary before quitting.
- **Rules.** Load the reviewed `Rules/catalog.json` all or nothing. Safe (`delete`) covers truly regenerable data
  only. User logs, unavailable simulators, Docker, simulator runtimes and the Trash are Review-tier `reportOnly`
  and can never be selected, approved or acted on. The Trash is one aggregate and requires full access.
  Templates use literal paths and closed placeholders, with no globs, substrings or any-bundle-ID matches.
  Unknown process state or version blocks. Runtime input cannot add rules, change tiers or loosen guards.
  `clean rules` is static. Whole never runs Docker or connects to it and never runs guidance commands in
  `CleanRulePolicy.manualCommands`.
- **Deferred Review contract.** Any future Review disposal requires #118 and single-use exact-selection approval
  expiring with the plan. Whole must display the selection and require fresh Touch ID or the Mac login password
  through macOS. Whole and the CLI never collect credentials. Cancellation, failure, unavailability, expiry or a
  changed selection denies approval. Presets, flags, TTY answers, chat consent and clicks alone confer no approval,
  and an agent cannot approve its own request. Only a verified trusted host could substitute; none qualifies.
  `clean safe` constrains the plan's selection; asking for user consent remains skill policy.
- **What the user's agent does itself.** `Skills/whole-clean` has the agent offer a numbered list and, after the user's
  OK in the chat, clean all of it: Whole's Safe items through `clean safe`, the rest with the owning tool's command or
  Finder's Trash. That happens outside Whole, which never runs or records it. The skill keeps data that can't be rebuilt
  out of a general OK, and rules out `rm`, `sudo` and force quits. The copied prompt asks to look first, unless the user
  chose **Full access** in Settings (`AgentAccess`, supervised by default, confirmed in an alert). That prompt has the agent
  clean without an offer and ask only about what it can't judge. The choice changes the copied words alone: never Whole's
  rules, plans, gates or CLI, and nothing an agent can read or set through Whole.
- **Logs and receipts.** One run id, start and summary per run. Dry runs leave user objects and staging untouched
  and may write Whole's log, session and receipt. The chokepoint's queue syncs the JSON Lines start before recovery
  or disposal and records each outcome before advancing. Start failure skips all items; a later log failure keeps
  completed outcomes, skips remaining items and returns `logError`. Reads use a bounded reader. Log maintenance
  replaces only the fixed previous segment and trims only an incomplete final record.
  Every run first stores a pending receipt for all items. The queue writes synced intent naming the receipt, then
  moves or removes the item, logs the outcome, updates the receipt and clears the intent in that order. Failure
  keeps the intent and skips the rest (`receiptUnavailable` or `logUnavailable`). Recovery completes the named
  receipt; if it is missing or damaged, keep the object and intent, continue unrelated recovery and block live runs.
  Deleted, trashed, restored and potential bytes are separate estimates. Receipt reads take only a receipt ID and
  return no private names. Restore availability is a snapshot and grants no authority.
- **Sessions and pruning.** A session carries context without an executable plan, approval or credential. Only
  an explicit session plan, a started run or a new **Quick Clean** preview starts one. Reopening a live review,
  opening Disk, plain plans, reads, refreshes and refusals write none. Entry points set origin. Keeps are re-read
  just before each item and protect any containing folder. An unreadable session is reported by ID, fails its plans
  and skips every item in its runs. Debug fixtures use isolated sessions. Prune only verified regular files with
  fixed names in the flavor's private folder, opened no-follow, by age or cap. Keep damaged sessions, sessions
  with live plans and records needed for recovery or restore within retention. Keep every potentially needed
  receipt when intents cannot be read. Pruning never touches caller paths, user objects, logs, staging or Trash.
- **Privacy.** Protected directories cross IPC as totals. A reviewed rule may expose only its own matches, and
  private names (user item names or paths below TCC roots) may cross IPC only in a live clean plan. Whole's own UI
  may show them. Rules that can match there must set `privateNames`. Logs, sessions, receipts, summaries, results,
  progress and errors use fixed labels and permitted item metadata. Redact on read and write and use a keyed path
  digest in sessions. Raw private names may persist only in private 0700 recovery or Trash restore records until
  the item is known to be gone, replaced or restored.
- **Usage sharing.** Off by default, and only the user turns it on, in Whole's own UI: no command or IPC method reads or sets
  it. Count nothing before that, and delete the counts when it's turned off. `UsageReport` is counts by fixed names: never
  an identifier, time of day, argument, path, app name, captured text or network detail. A new field must show in `UsageMessage`.
  `UsageSender` posts it once per finished day to its one fixed address, from the Release app only, and nothing else goes with it.
- **Owning tools.** Cleaning rules never run tools that remove anything. The chokepoint's allowlisted runner uses
  fixed absolute paths, no shell and the disposal gates. An apply command must never let a tool select its targets.
  Simulator operations use only
  `/Library/Developer/PrivateFrameworks/CoreSimulator.framework/Versions/A/Resources/bin/simctl`.
  Before each spawn, lstat the binary and every ancestor for root ownership, no group/other writes and no symlinks. Never use `xcrun` or the Xcode wrapper.
  Debug fake homes disable tools by default.
- Network probes are fixed, bounded, and denied to destinations/routes that are local. Don't add caller-chosen targets
  or direct router/DNS-server probes.
- App quitting is normal `NSRunningApplication.terminate()` only, for one explicitly planned and revalidated app
  instance. Never force quit, signal, suspend, or quit by pid lookup. Quick Clean's one confirmation may name several
  apps: each is its own revalidated target, asked once. Those that stay open are skipped, and a fresh plan follows the
  quits. Dry runs and `whole clean` quit nothing.
- Permission probes must not prompt. Screen Recording and FDA are requested only for a deliberate user action.
- `install.sh` refuses any app not signed with the pinned release certificate. Never change that fingerprint or weaken the check.
- The root helper only manages the lid-closed hold via XPC with the app signed the same way (same team, or the release certificate). Never add another root operation.
- Don't commit signing files, credentials, private scan data, captured user text, or generated Xcode projects.

## Documentation map

[Documentation index](docs/README.md) separates current guidance from historical reports.

| Need | Read |
|---|---|
| Product scope and accepted changes | `docs/VISION.md` |
| Milestones and current position | `docs/ROADMAP.md` |
| Architecture, threat model, build/signing, sensor choices | `docs/STACK.md` |
| Commands, JSON fields, errors, IPC wire protocol | `docs/CLI.md` |
| UI rules, tokens, motion, controls | `docs/design/README.md` |
| Data each designed view needs | `docs/design/DATA-NEEDS.md` |
| Cleaner rules and incident lessons | `docs/research/CLEANING.md` |
| Terminal approval research and limits (#112) | `docs/research/CLEAN-APPROVAL.md` |
| Cleanup coverage and synthetic Mac profiles | `docs/research/CLEAN-COVERAGE.md` |
| Clean plan and run APIs | `docs/research/CLEAN-PLAN-API.md`, `docs/research/CLEAN-RUN-API.md` |
| Disk scanner and tree benchmarks | `docs/research/DISK-SCAN.md`, `docs/research/DISK-TREE.md` |
| Network privacy and diagnosis | `docs/research/NETWORK-DIAGNOSE.md` |
| Idle-cost measurement | `docs/research/IDLE-COST.md` |
| Agent-skill authoring/evaluation | `docs/research/AGENT-SKILLS.md` |
| Verified behavior and pending human checks | `docs/research/ACCEPTANCE.md` |
| Unscheduled ideas | `docs/IDEAS.md` |

Update the relevant document when a decision changes; don't accumulate implementation history here.
