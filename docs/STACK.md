# Whole architecture

[Product scope](VISION.md) · [Repository layout and working rules](../AGENTS.md) · [CLI contract](CLI.md) · [Acceptance evidence](research/ACCEPTANCE.md)

Whole targets macOS 26 and later. The macOS app and helper require full Xcode. CI selects Xcode 27.2.
Use `make ci CI_XCODE_VERSION=27.3` for a local Xcode 27.3 run. See the [build instructions](../README.md#build-from-source).

## Architecture decisions

| Area | Decision | Why |
|---|---|---|
| Language | **Swift 6.4, Swift 6 language mode.** No Rust. | Every feature is Apple-framework or C interop. The sensor reads need only a few hundred lines of C. |
| App basics | **App Sandbox off, Hardened Runtime on** (app and CLI), `LSUIElement = YES`. | The cleaner, SMC and process reads can't run sandboxed. Hardened Runtime is required for notarization and blocks `DYLD_INSERT_LIBRARIES`. `LSUIElement` stops a Dock flash at launch. |
| Menu bar | **AppKit `NSStatusItem`** per item, with a stable `autosaveName`. Activity chips and the ring are a single AppKit template image. Only visible changes redraw the item. | `MenuBarExtra` can't open or close from code, has a limited label, and has redraw bugs. An `NSHostingView` inside a status button is where the macOS 27 mouse bugs are. |
| Popovers | **A borderless, non-activating `NSPanel` with an `NSGlassEffectView` background** (`MenuBarPanel`) in a view clipped to the glass's rounded shape (unclipped, the window shadow outlines a rectangle), hosting SwiftUI, sized before it is shown, dropped down like the system's menu bar extras (no arrow; `PanelPlacement`: the content's left edge on the icon's left edge, as Wi-Fi's menu does, or the right edges near the screen's right side, top 1 pt under the menu bar), following the content's height with a frame animation matched to the content's, built lazily on open and **released on close**. On macOS 27 an `NSStatusItemExpandedInterfaceDelegate` session opens it, and macOS draws and holds the item's highlight; a click on the item while it's open reaches only the global mouse monitor, which cancels the session. On macOS 26 the button's target/action (on mouse-down) toggles it. It closes on Escape, a click elsewhere (global mouse monitor, ignoring the item's column up to the screen edge when no session holds the item), another app activating, and the item moving (Command-drag). Open and close raise one pair of events, and a trend opening and closing in it another pair, which the sampler listens to. | Looks like the system's menu bar extras, and a non-activating panel becomes key without activating the app, so Escape and buttons work and the frontmost app keeps its menu bar. **Tried and dropped in #3:** `NSPopover` (arrow, and a `.transient` popover closes itself just before the item's click, which then reopens it; an inactive app's popover isn't key). The session was dropped too, for sticking open after fast clicks; the global monitor fixes that (checked on 27.2 with seven fast clicks), and without it the system's pressed highlight showed behind the item's own on every click. Memory recovered by releasing the panel is **measured, not assumed** (see the perf budget). |
| Liquid Glass | SwiftUI `glassEffect` / `GlassEffectContainer` / `.buttonStyle(.glass)` **sparingly**, on controls and navigation, not on every card. No glass-on-glass. | Apple guidance, and glass sampling cost is per container. |
| Charts | Sparklines via SwiftUI `Canvas`/`Path`. Swift Charts only in the main window. | Swift Charts is reported slow for real-time updates. |
| Main window | SwiftUI in an `NSWindow` (`NSHostingController`, `sizingOptions = []`), a transparent title bar over an empty unified toolbar, and a floating glass bar at the bottom drawn in SwiftUI, with the pages and what the page can do. Dock icon toggled with `setActivationPolicy`: `DockIconPolicy` in WholeKit (status-bar, panel, borderless and tiny windows don't count, a minimized one does; back to `.accessory` only after the last real window closes). Becoming `.regular` doesn't bring the app or its menu bar forward on macOS 26 and 27, so it activates on the next pass. | No Dock icon unless a window is open (decided). **Tried in #33:** `NavigationSplitView` in a hand-made window and `NSSplitViewController` with a sidebar item both give macOS 27's full-height sidebar (Finder's too), not the floating one the design wanted then. That one was built, and replaced by the bar. |
| Sampling | **One shared clock** (`DispatchSourceTimer` with leeway of about 10%). **3 s** for the trends' history while the popover is closed and for its overview (a glance doesn't need more), **1 s while a trend is open**, for that trend's metric only (its chart and per-core detail are the one view that's watched): the clock ticks at 1 s and each tick reads the open trend's metric (CPU: load, temperature, per-core; GPU: load, temperature; RAM: memory) plus any other one whose 3 s have passed since its last read (`SamplingCadence`, `MonitorState.metricsDue`, by time, not tick counts), so the other gauges and their trends stay at 3 s. The Monitor also reads GPU load and memory on the clock (one I/O Registry property and `host_statistics64`, about 50 µs and 0.4 M instructions together, against about 22 M for a menu bar title change, when the item still had live text), so their trends have history when the popover opens, like the CPU's and the temperatures'. The disk's free space for the scan's own refresh is one `statfs` on the clock, every 30 s, or 10 s while the Disk page shows (a refresh is about 30 s of processor time at background priority, and with no window open it keeps only the overview in memory). Heavy detail runs only while it's shown: the disk (every 10 s) while the popover is open, per-core load while the CPU trend is open (a trend's first read runs when it opens or switches, for its metric only). Trends keep the last three minutes on a time axis, so values 3 s and 1 s apart mix; a pause longer than that starts them over. Pauses on sleep, display sleep, screen lock and fast user switching (`NSWorkspace` + `com.apple.screenIsLocked`), and re-primes delta sensors on resume. Backs off to 6 s (2 s for an open trend's metric) on Low Power Mode or a `serious` `thermalState`, and to 10 s (5 s) on `critical`. All of it is `SamplingPolicy` in WholeKit; `whole status` reports the state. | Keeps idle cost near zero: the cost was per menu bar text change ([IDLE-COST.md](research/IDLE-COST.md)), and the item is a static ring at rest, so a closed popover costs only the cheap reads. Explicit activities add chips only while running or awaiting acknowledgement; events and the existing clock update them only when their text changes. |
| Metrics APIs | Aggregate CPU load: `host_statistics(HOST_CPU_LOAD_INFO)` (one aggregate, no allocation). Per-core in the popover: `host_processor_info` (+ `vm_deallocate`). GPU: IOAccelerator `PerformanceStatistics`. Memory: `host_statistics64` + `kern.memorystatus_vm_pressure_level`. Temperatures and fans: **SMC via IOKit with dynamic key discovery** (`Tp*`/`Te*`/`Tg*`) and an `IOHIDEventSystemClient` fallback. Network: `sysctl(IFMIB_IFDATA)` per interface, 64-bit counters (#73 measured `NET_RT_IFLIST2`'s `if_data64` cut to 32 bits on macOS 27, and 200 times the cost); per-app traffic from `nettop -P -L 1 -t external` (no public API), only while it's shown; the speed test is `networkQuality` on a pseudo-terminal. Processes: `proc_listallpids` + `proc_pid_rusage(V6)`, with Mach ticks converted. **No power or wattage figures in v1** (IOReport energy counters broke on macOS 27). | Public APIs where they exist. Private SMC/HID reads are fine for Developer ID and notarized apps. |
| Disk scanner | `getattrlistbulk` through a small C shim (`ATTR_FILE_ALLOCSIZE`, `LINKCOUNT`, clone flags). Main pass omits `ATTR_CMNEXT_PRIVATESIZE` and defaults to one worker per performance core (see [benchmark decision](research/DISK-SCAN.md#decision)). Hard links (`LINKCOUNT` > 1) counted once, deduped by volume + `ATTR_CMN_FILEID` (not `LINKID`, which identifies the name, not the file). "Apparent" vs "reclaimable" (`PRIVATESIZE`) reported separately. Skip `SF_DATALESS`, and each worker thread calls `setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, …_OFF)` so nothing downloads from iCloud. **Blocking syscalls run only on a bounded pool of owned threads**, with results returned through an `AsyncStream`. `@concurrent` is used only for in-memory aggregation, never around a syscall. Doesn't cross volumes or follow symlinks. Files in the tree and FSEvents rescans: [DISK-TREE.md](research/DISK-TREE.md#decision). | `FileManager` makes one syscall per file. `@concurrent` runs on the Swift cooperative pool, which blocking syscalls would starve. |
| Threat model | The Unix socket is in a 0700 directory. Any process running as the user can reach it and invoke the real CLI. The API limits authority through reviewed rules, single-use plans, narrow-only selection, the Never denylist and the deletion gates. A live plan ID does not prove a user asked for cleanup. Protected folders are aggregates over IPC except for the exact matches of a reviewed rule. Private names may appear only in live clean plans and Whole's own UI. Logs, sessions, receipts, summaries, run results, progress and errors redact them. On disk, raw private names are limited to private 0700 recovery or restore records while needed. | Peer signatures and PID checks add no protection against a process invoking the real CLI. The API constrains mistaken or prompt-injected agents. Same-user malware already has the user's filesystem access. See [cleanup boundaries](#cleanup-boundaries). |
| CLI ↔ app IPC | **Unix domain socket** at `~/Library/Application Support/Whole/ipc.sock` (`WholeAstraTools/` for this Debug build, dir 0700, short names because `sun_path` is limited to 104 bytes, 103 usable). `WholeAstraTools/` is 7 bytes longer than `WholeDev/`, so for a 51–57 byte home it names the socket `s` instead; every other flavor and path keeps `ipc.sock`, and a path too long either way fails clearly. After the version handshake, **one request per connection** with length-prefixed JSON frames up to 4 MiB and read/write timeouts. See [CLI.md](CLI.md#wire-protocol) for the wire protocol. The server lives in WholeKit, **off `MainActor`**. For single-instance enforcement the app takes an `flock` on `<dir>/app.lock`. Only the lock holder deletes a stale socket and binds. | Not `$TMPDIR`: `dirhelper` deletes files there that go untouched for days, which would unlink the socket under a running app. Not `Caches`: cleaners purge it. `progress` frames carry a method-defined `data` payload (`disk.analyze` is the first user, #32), added without a protocol bump. |
| App launch from CLI | `NSWorkspace.openApplication(at:configuration:)` with `activates = false`, then `connect()` with backoff (each retry ≤ 0.5 s, give up after 10 s total, since the first launch after a rebuild goes through Gatekeeper checks). **Never `posix_spawn` the app binary.** `make run` also launches through `open`, not by running the binary. | LaunchServices makes the app its own "responsible process", so its Full Disk Access applies. A spawned app, or one run from Xcode's ⌘R, inherits the parent's TCC identity. |
| CLI binary | `Whole.app/Contents/Helpers/whole`, swift-argument-parser 1.8.x, with an **embedded `Info.plist`** (`CREATE_INFOPLIST_SECTION_IN_BINARY`) so it gets a real signing identifier. It finds its own app by resolving `realpath` to the enclosing `.app`, falling back to the bundle ID. Exposed on PATH by a Homebrew cask `binary` stanza, or by a settings button that creates a symlink. | Prevents a version mismatch between the CLI and the app. |
| Build flavors | **Debug = `dev.whole.app.debug.astratools`**, display name "Whole Astra Tools". Its embedded `dev.whole.cli.debug.astratools` uses the same `WholeAstraTools/` socket directory. Regular developer tools keep `WholeDev/`. Release = `dev.whole.app` with `Whole/`. Each has its own lock and TCC grants. | A dev build and an installed build can run side by side without fighting over the socket or each other's permissions. |
| Concurrency | App target: default `MainActor` isolation (SE-0466). WholeKit: nonisolated by default. Plan store, operations log and deletion chokepoint are `actor`s; **a plan is marked in-use synchronously before the first `await` in `apply`** (actor reentrancy). DTOs are `Sendable` value types shared by CLI and app. IOKit/C handles are wrapped in `@unchecked Sendable` classes, each confined to one serial queue. | Swift 6.2+ idioms. |
| Clean disposal | `DeletionChokepoint` serializes blocking filesystem work on an owned queue. `DeletionItem` binds path, device, inode, mtime, kind, disposal and reclaimable-byte estimate. Non-regenerating directories, and every directory going to the Trash, also bind a complete recursive contents snapshot; Quick Clean checks a temporary metadata fingerprint for changes in regenerable directories. No-follow, fd-relative walks reject Never paths, items inside app bundles, and device changes. App bundles may be planned items or descendants, but planning a bundle itself is reserved for reviewed cleaner rules (#40) and the uninstaller (M5); Photos libraries and VM paths remain forbidden throughout. Policy comparisons use NFC and full Unicode case folding; relocated Photos libraries are refused in any component. Paths with relative components or trailing or repeated slashes are invalid. The expected parent is re-walked no-follow from the validated home with device checks and must match the held parent device/inode immediately before staging or restoring; the residual move race is accepted under the user-account threat model. Before an exclusive staging rename, a recovery intent containing object and parent identities is written and synced, including its directory. A synced final-step marker precedes any irreversible removal or Trash move; recovery reports a missing disposed object distinctly from a lost staged object. Private 0700 `DeletionStaging/{Objects,Records}` lives under each flavor's Application Support directory (`Whole` or `WholeDev`), with a separate staging lock. Exclusive renames and identity checks protect planned items across flavors. Live runs and recovery hold an exclusive nonblocking `flock` on the staging directory; a busy owner skips the run, and dry runs never create or change staging (they briefly lock an existing one to read which receipts its intents name, #109). Only a staged identity match permits depth-first unlink or exclusive rename into the same-volume Trash. Trash inspection is report-only. Whole never deletes inside `~/.Trash`. Any reconsideration of Undo would require the exact trashed identity and the original parent identity from the private restore record, no-follow parent reopening and exclusive restoration. Trash preserves the original name; collisions use an exclusive name bounded by the directory's name limit. Extensions are preserved when the collision suffix fits, otherwise the whole original name is truncated as a stem. Recovery only opens existing staging and never creates it on a fresh home. It restores with `RENAME_EXCL` only after checking staged-object and parent identities and reopening no-follow ancestors; occupied names get a unique restored name saved in the retained conflict record, unavailable parents leave objects staged. Failed staging renames discard their unused intents; recovery also clears an intent whose unstaged original still matches. Items whose recovery record or worst-case operations log entry would exceed its cap are skipped before staging. Every result identifies its original path, or a staged token when its record is unreadable. Release uses the shipped gates. Fake-home injection is internal to Debug. #43 covers Safe only; Review moves require the separate #118 gate; each outcome is synced to the flavor's operations log, then to the run's [receipt](#clean-receipts), before its recovery record is cleared. | #37. Deleted bytes are caller-supplied reclaimable estimates; trashed bytes are separate. Free-space change is measured with `fstatfs` and includes unrelated volume activity. No path override environment variables or real-Trash APIs. |
| Build system | **SwiftPM package for WholeKit + XcodeGen (`project.yml`) for the app shell.** The generated `.xcodeproj` is **gitignored**. A **`Makefile` is the single entry point** for agents and humans: `make gen, build, test, fmt, run`. Build settings live in `.xcconfig` files. XcodeGen is version-pinned with **Mint** (`Mintfile`), the same version locally and in CI. **Exit rule:** if XcodeGen can't embed and sign `Contents/Helpers/whole` in PR 1, commit the `.xcodeproj` with synced folders and drop XcodeGen. | About 90% of the code builds and tests with plain `swift build/test`. Agents edit a short YAML file, not `project.pbxproj`. Low lock-in thanks to the exit rule. Tuist is more machinery than we need. Pure SwiftPM needs a 700-line packaging script. |
| Dependencies | swift-argument-parser. Sparkle 2.10.x added at first release. **Nothing else.** | Lightweight, small attack surface. |
| Testing | **Swift Testing.** Sensors behind injectable system calls (a `Calls` struct of closures, so tests pass fakes), the filesystem behind protocols. Clean and uninstall tests run against a per-test **fake home**, with the root injected only in test builds. A **hostile-path corpus** for the deletion chokepoint. | Deletion bugs come from unusual paths. Sensors may not exist on CI VMs. |
| Lint and format | **`swift-format`** (ships with the toolchain), config committed, run by `make fmt` and checked in CI. No SwiftLint. | Zero extra tools to pin. |
| Signing | Dev: a stable **Apple Development** certificate (free personal team) in a gitignored `Config/Signing.local.xcconfig`. Never ad-hoc locally. **CI and contributors without the file build with `CODE_SIGNING_ALLOWED = NO`** (compile and test only). Public releases: Whole's own self-signed certificate ([Public releases](#public-releases)). | Ad-hoc signatures change every build, which resets TCC grants. No signing identity in the repo, so forks build. |
| CI | **One job** on `xcode-27` with Xcode 27.2 selected explicitly: `swift test` for WholeKit, then `make gen build` unsigned, then the `swift-format` check. No caching until it's slow. **`make ci`** (`scripts/ci.sh`) runs the same job locally on a clean, unsigned checkout of a commit; run it before a PR and on the commit to be merged. The release workflow (sign → notarize → staple → DMG → Sparkle appcast → Homebrew tap bump) is written when the Developer ID exists. | Simple. Split it only when it gets slow. |
| Keep awake | **IOKit power assertions** (`PreventUserIdleSystemSleep` and `PreventUserIdleDisplaySleep`, named `Whole: Keep awake`) held by the app, ended by one continuous-clock sleep until the end. **Lid closed: a privileged launch daemon** (`whole-awake-helper`, `SMAppService.daemon`, allowed once by the user in Login Items) that runs `pmset -a disablesleep 1/0` for as long as the app's XPC connection holds it; only the app signed the same way may connect (`setConnectionCodeSigningRequirement`, `LidHelperTrust`: the same Apple team, or for the public download the same release certificate). | The system releases assertions when a process dies, so a crash can't keep the Mac awake. No assertion stops lid-close sleep without an external display: only the root-only `SleepDisabled` setting does, so it needs a helper. Closing the lid leaves the display assertion in effect without requesting display sleep. Tying the hold to the connection, a marker file reconciled at the daemon's start (it runs at load, so every boot) and never turning off a `SleepDisabled` it didn't set keep a crash or a user's own `pmset` setting safe. A sudoers rule or an admin prompt per use were the alternatives: worse. |
| Agent docs | `AGENTS.md` (`CLAUDE.md` is a symlink to it) with the make targets, architecture map, threat model, and the safety rules for deletion code. | Most of the code will be written by agents. |

The status item draws the ring and activity labels in one template image. On macOS 27, the system highlights
the item during an expanded-interface session. The template supplies the selection on macOS 26 and when
onboarding opens the panel without a session. A new session immediately clears any template highlight,
including a fade in progress. macOS draws the session's highlight outside the image and, when the item's width
changes, widens it at the old position over the neighboring items before moving the item. So before any width change
with the panel open, the item cancels the session but keeps the panel, crossfades to the template selection for the
rest of that panel, and starts resizing once the system highlight has faded. The template capsule expands after macOS
makes room and contracts before the item releases the space. AppKit owns tint and hit testing. The panel keeps its left edge during resizes and aligns with the ring
on the next opening.

## Release checks

Exercise cold and warm CLI startup, malformed and stalled requests, separate Debug and Release instances,
and permission persistence across a signed upgrade. Test the macOS 26 fallback on hardware before release,
including popover dismissal and the return to the idle sampling interval.

For sampling changes, measure the installed app with the panel closed for five minutes. Record energy
(target below 1 mW) and memory before opening, during use and after closing. Follow the
[idle measurement protocol](research/IDLE-COST.md) and investigate regressions.

## App lifecycle and permission boundaries

Launch the installed app through LaunchServices. The CLI connects to that running app, which owns permission checks.
Use `whole doctor --json` to verify the app, protocol, permissions and skill links. Historical startup, isolation and
permission measurements live in [the original acceptance report](research/SKELETON.md).

- **Full Disk Access probe** (`ProtectedRootsAccessProbe`) opens each of a few protected folders (`open` with `O_DIRECTORY | O_NOFOLLOW_ANY` under the unresolved home, so a symlink anywhere in the path fails unfollowed, after a mount-table check that skips network and removable volumes; `fstat`,
  close; nothing listed) and answers `readable`, `denied` (`EPERM`) or `unknown` per folder; a mix is `partial`. It
  checks only folders that Full Disk Access alone gates and that macOS refuses **silently**: Mail, Messages, Safari,
  call history (`Application Support/CallHistoryDB`), device backups (`Application Support/MobileSync`) and the Trash.
  Desktop, Documents, Downloads (Files and Folders), iCloud Drive and file providers, other apps' containers (App
  Data), Photos libraries, removable and network volumes, and the Contacts, Calendars, Reminders and Home stores can
  make macOS show a consent prompt instead of failing, so the probe never opens them: it runs on every
  `didBecomeActive` and must never prompt. A folder that stays closed even with Full Disk Access or opens without it
  would turn a full grant or a denial into a spurious `partial` on 27.2, which has no per-folder grants, so only
  folders known to follow the grant are checked: not the system's data stores (`Library/Biome`, `Library/Trial`,
  `Library/DuetExpertCenter` and the like, which may be data vaults that stay closed), not SIP's `com.apple.TCC`
  (absent from the home folder on 27.2), and not `Library/Assistant`, which opens without it. Measured on 27.2 from a
  process without Full Disk Access: all six returned `EPERM` at once, and `Library/Assistant` opened. Still to check on a granted build (#34's maintainer checks):
  all six open with Full Disk Access, and which folders 27.3's partial grant covers.
- The threat model accepts that any same-user process can drive `whole`. That holds only while the API has no
  arbitrary-path delete and no listing inside TCC-protected roots. Any new command has to keep both properties.

### Cleaning rules

`CleanCatalog` loads all of `Rules/catalog.json` or none. It refuses unknown keys at any level, unknown tiers or
disposals (an owning tool included), a tier and disposal pair outside the table in [CLI.md](CLI.md#whole-clean-rules), a
Safe rule that doesn't regenerate or has no process guard, a missing explanation, and overlapping templates. Templates
are literal, from a few known roots, with four closed placeholders for one folder name each. There is no "any bundle ID"
placeholder: a folder in `~/Library/Caches` isn't proof that its contents regenerate, so each app's cache is its own
reviewed rule.

Disk reuses the scanned tree to identify standard cache locations and Chromium-style layouts (at least
two of Cache, Code Cache and GPUCache under an app, sessionData or recognized profile). This hint has no
route to disposal. In Application Support the catalog loader binds exact web cache leaves to the reviewed
bundle, executable, helper prefix and SingletonLock. sccache uses only its default compiler cache.
ccache covers only the 16 hexadecimal shards under its macOS cache, preserving root configuration and temporary files.
See [coverage research](research/CLEAN-COVERAGE.md).

The loader tests every template against `DeletionPolicy` (the Never denylist) in both directions, against
`ProtectedRoots` (a rule below one must set `privateNames`, and can't be Safe) and, for Safe, against
`CleanRulePolicy.notSafe`: logs, simulators, Archives, Spotlight, FontRegistry, CloudKit, Finder, browser binaries, model
weights and similar. These lists are Swift code, so editing the catalog can't loosen them.

`CleanRuleMatcher` finds matches read-only on an owned queue, with the chokepoint's no-follow walks, device checks and
policy. It returns identities and blocks, never permission. Blocks: an app running or in an unknown state, a process
running from inside, changed too recently, kept as one of the newest, an unreadable version. A refused or unreadable
place makes the result incomplete. `CleanPlanner` (#41) drives the matcher for read-only planning. Choices in the first catalog:

- **Project names** in DerivedData may appear in a live plan. Disk IPC aggregates DerivedData, including progress and retained scans. Sessions keep a keyed digest, and logs and receipts
  use fixed labels. Readers also redact project paths in older records.
- **DerivedData** matches each project's `Build` and index and the shared module caches, not the whole folder: a
  project's `Logs` hold test results, which are records, and its `SourcePackages` may not be downloadable again.
- **Device support** orders versions numerically per system folder and keeps every folder of the newest two. Links and
  unreadable names never count as kept.
- **Not covered**, because Whole can't yet prove the owner is closed or the data regenerates: Homebrew, Go fuzzing inputs (only the two-digit lowercase hexadecimal build shards are covered), CoreSimulator caches, Safari (TCC-protected) and apps without a reviewed rule.
- **User logs** are one allocated-size total; **unavailable simulators** are a count with simctl's `dataPathSize`.
  Anything unreadable or ambiguous makes the value nil, never 0.
- **Simulator runtimes** (#48) come from `simctl runtime list -j`, through the same fixed path, ancestor checks, timeout
  and output limit as the device list. Only each entry's identifier and size are decoded, never its paths.
- **The Trash** (#48) is one allocated-size total of `~/.Trash`, read only when the non-prompting probe reports a full
  grant. It stays on the Never list: no rule can have a template there.
- **Docker** (#48) has no size. Its command is usually user-owned and reached through a link, so the trust check would
  refuse it, and its context can point at another computer. Whole never runs it or connects to its socket; it only
  checks with `lstat` whether a known install path exists. Reading the size would need a reviewed, local-only exception,
  which is a maintainer decision and isn't made.
- **Guidance:** every `reportOnly` rule says how the user can free the space. A command it shows must be in
  `CleanRulePolicy.manualCommands` (Swift code): simulator commands use only the fixed `simctl` path, and the Trash has
  Finder steps and no command. Whole runs none of them.

### Clean plans

`CleanPlanner` and `CleanPlans` (#41) build and hold read-only cleanup plans in WholeKit. Planning never prompts for
permissions. Protected places open only when `ProtectedRootsAccessProbe` reports `granted`. Planning leaves user
files, staging and the operations log untouched. It reads simulators and runtimes through `simulatorList()` and
`simulatorRuntimes()`. An explicit session plan can update its
[session](#clean-sessions). See [Clean runs](#clean-runs) for the closed deletion gates.

- **Resolution and privacy:** `CleanPlanner` searches every rule, merges duplicate paths under the stricter tier and
  union of blocks, shares blocks across hard-linked names of one file, promotes any Safe folder containing a Review
  match to Review, examines and measures each candidate through `DeletionChokepoint.examine` (including a complete
  contents snapshot for Review directories), enforces per-rule budgets, blocks outer folders that overlap a scan gap or
  contain any blocked, dismissed, or informational item, and merges nested items into a selected outer folder. Only a
  top-level item in `~/Downloads` may show its name in a live plan (`pathRedacted: false`); deeper paths or items below
  other protected roots redact to the closest allowed folder (`pathRedacted: true`).
- **Store, expiry, and summaries:** `CleanPlans` (an `actor`) holds at most **4 live plans** in memory (dropped on
  quit; a live plan is never evicted for a new one, and a 5th fails with `clean-plans-busy`). Each plan is single-use
  and expires after **15 minutes** on `ContinuousClock` (counting sleep; wall-clock changes never extend it). Checking,
  narrowing, and marking a plan used (`use`, for `CleanEngine`) happens synchronously inside the actor before any `await`.
  Discarding an app preview on rescan releases its slot. A CLI plan is revoked if the server cannot finish writing
  its reply. A completed socket write does not confirm that the client read it.
  `CleanPlanSummaryStore` persists each preset's last `CleanPlanSummary` (no item ids, paths, or private names) in
  `UserDefaults` (`WholeCleanSummary.<preset>`); `CleanPresetSetting` (`WholeCleanPreset`) is owned by the review
  window (#44/#45) and is never read or written by planning.
- **IPC and Debug fixture isolation:** IPC exposes `clean.plan` (`{preset, session?: "new"|id, fixture?: true}` where
  `fixture: true` is Debug-only, streaming `CleanPlanProgress` with no paths, CLI client timeout **120 s**),
  `clean.show` (`{planId}`), and `clean.plan.last` (`{preset}` → `{preset, summary: CleanPlanSummary | null}`). In
  `#if DEBUG` only (absent from Release), `CleanPlanFixture` creates a fresh private temporary home (`mkdtemp`, no
  caller-supplied path), runs a non-live chokepoint, and uses an isolated summary store so real `UserDefaults` summaries
  are never overwritten. Its sessions and their key are in that home too.
- **Bounds (`CleanPlanLimits`, `CleanPlans`, `CleanRuleMatcher`):**

| Limit | Value | Over it |
|---|---|---|
| Items and encoded bytes per rule | 500 items, 256 KiB | `overBudget`, keeps largest that fit, exact `omittedCount`; omitted items block overlapping outer folders |
| Matches per rule | 10,000 | `searchLimit`, `omittedCount: null`, rule's items blocked |
| Contents snapshot per item / per plan | 100,000 / 200,000 entries | Item blocked as `tooLarge` (with size) |
| Entries measured per item | 5,000,000 | Item blocked as `tooLarge` (without size) |
| Live plans | 4, for 15 minutes each | `clean-plans-busy` |
| Encoded plan reply | 4 MiB IPC frame | `reply-too-large` (nothing kept) |
| App `clean.plan` deadline | 110 s | Includes time queued behind another plan. |
| CLI `clean.plan` client timeout | 120 s | `timeout` ends the client wait. Cancellation before the app saves a plan leaves the prior summary intact. A timeout alone cannot rule out a completed save. |

Details and memory/timing notes: [CLEAN-PLAN-API.md](research/CLEAN-PLAN-API.md). Live app and CLI runs are
recorded in [ACCEPTANCE.md](research/ACCEPTANCE.md#maintainer-confirmation-december-24-2026). The step-by-step #41
checks for cancellation, expiry and Debug `--fixture` isolation have no recorded result.

### Public releases

`install.sh` at the repository root installs or updates Whole from the latest GitHub release. `scripts/release.sh` builds it.

- **Updates.** Opening the window or panel checks the latest GitHub release when due (24 hours after success, one
  hour after failure). A manual check bypasses the delay. The ephemeral request for Whole.json sends no installed
  version or device identifier. It accepts only GitHub release hosts, with a 10-second and 256 KiB limit per request.
  The first release lacks this asset, so a 404 falls back to GitHub's latest release API. The manifest contains
  plain text, numeric version and GitHub logins. It supplies no installation commands or download URLs.
  After confirmation, the app downloads Whole.zip for that exact tag, checks the public signature and version on
  both bundles, exchanges them atomically, and quits normally before reopening through LaunchServices. Only public
  copies in Applications are eligible. No admin helper, CLI relinking or new skill links. Keep Awake stops on quit.
- **Signing.** There's no Developer ID, so releases aren't notarized. Every one is signed with the same self-signed
  certificate, whose fingerprint is in `install.sh`: another signature is refused, before the download is copied and
  again before the swap. The app's designated requirement is its identifier and that certificate, so macOS can keep the
  user's permissions through updates. The private key is in its own keychain on the maintainer's Mac. It can't be
  replaced without breaking updates and those permissions, so it needs a backup.
- **Gatekeeper.** `curl` doesn't quarantine what it downloads, so macOS doesn't ask for a notarized app. A browser does,
  so macOS stops that copy the first time: the user clicks Done, then **Open Anyway** in Privacy & Security.
- **Disk image.** The website offers `Whole.dmg`, the same signed app beside a link to Applications, from
  `releases/latest/download/Whole.dmg`, so every release needs one. Its page shows the Open Anyway step, its size and
  version: update them there for a release. The script and in-app updater use the zip.
- **Lid helper.** The download has no Apple team, so the app and its root helper recognize each other by this exact
  certificate instead (`LidHelperTrust`): each accepts only the other's identifier signed with it. The user allows the
  helper once in Login Items, as with a build from source. Without a team, macOS ties that approval to the helper's
  exact code directory: it refuses an updated helper (`Launch Constraint Violation`), drops the approval and leaves a
  dead launchd job that blocks the next one. So Whole removes the last build's registration before registering its own
  (`LidHelper.registered`), at launch after an update or when the user asks for the lid.
- **No debugging.** Release builds have no `get-task-allow`, and `release.sh` checks it: a debugger attached to Whole
  would get its Full Disk Access.
- **Limits.** The script never uses `sudo`, replaces only a copy signed with the same certificate (a build from source
  has to be moved away first), puts the previous copy back if the swap fails and leaves other files' names alone.
- **Checks.** The Install workflow runs the command on a clean Mac after each release: install, CLI, the
  onboarding on a new install and not after an update, update over a running copy, and refusal of a changed and a re-signed app.

Before publishing, write one to four short lines in `docs/releases/<version>.txt` (110 characters each). The publish script gets GitHub commit authors since the previous tag and adds the summary as Whole.json. Building the DMG uses Finder to style its private installation window.

To release: set the version in `Config/Base.xcconfig` and `Whole.swift`, merge, then on `main` run
`scripts/release.sh build` and `scripts/release.sh publish --generate-notes`.

### Disk and agent guidance

The [CLI workflow](CLI.md#agent-cleanup-workflow) uses the saved Disk overview and `DiskAnalyzeService` for folder
measurements, including optional reclaimable estimates and protected-root aggregates. Disk measurements grant no
cleanup eligibility in Whole. Agents can investigate unfamiliar storage and explain uncertainty; only the reviewed catalog
can produce a Clean candidate. After the user's OK the skill has the agent clean the rest itself, with the owning tool or
Finder's Trash. Whole takes no part in that. **Full access** in Agents or Settings (`AgentAccess`) only picks which prompt is copied.

Native Quick Clean uses the existing planner and engine to preview and permanently remove selected Safe items.
`make install` links all four bundled skills. **Ask your agent** copies a generic prompt for use in
the user's chosen agent. It contains no paths, filenames, scan data or private context and does not launch a model. The button beside one
folder is the exception: the user picked that folder, so its prompt has the path, quoted as data, and nothing else from the scan.

### Clean sessions

`CleanSessionStore` (#108, an `actor`) remembers a cleanup across restarts; `CleanSessions` connects it to plans and
runs, and `CleanSessionService` serves it over IPC. A session is context only: it stores no executable plan, snapshot,
approval or credential, and an old plan or item id stays refused. Built in WholeKit, IPC and the CLI. The app prunes at
launch. Opening Quick Clean starts or joins one (`CleanReviewController`). Routine CLI runs handle their own session
bookkeeping. [CLI.md](CLI.md#whole-clean-session) defines the session commands and fields.

- **Storage:** one JSON file per session in `Library/Application Support/<Whole|WholeDev|WholeAstraTools>/CleanSessions` (0700), with a
  lock and a random 32-byte key (all 0600). Folders are walked and files opened without following links; owner, type,
  mode and a single link are checked. Every change happens under an exclusive `flock`, as a synced temporary file
  renamed over exactly the file that was read, so concurrent app and CLI changes lose nothing. Blocking I/O runs on an
  owned queue.
- **Privacy:** an item of a rule with `privateNames`, or below a TCC-protected root, is stored without its name or path:
  only a fixed label (`"Old Downloads item"` or `"Protected item"`), its identity, sizes and dates, and an HMAC-SHA256
  digest of the path, so a guessed name can't be confirmed without the key. Redaction runs on every write and read,
  whatever the caller or file says. Other items keep the path their reviewed rule produced. As elsewhere, this is no
  defense against malware running as the user, which can read the key.
- **Provenance:** each plan, run and dismissal records `origin`, `app` or `cli`, set by the entry point; a request that
  tries to set it is refused. The store also has an optional `unverifiedClientName`, cleaned of control characters and
  cut to 128 bytes. No entry point passes one yet, and it must never decide anything.
- **Keeps:** a dismissal is matched by inode, kind, creation time and path (device only without a creation time, since a
  volume's number can change at restart). What replaced or moved away from its path is offered again, but a folder
  containing the kept object stays blocked, wherever the object is. Planning reads the keeps at its start; a run reads
  them again after every other guard, right before each item. They count only in their session, and never change a live
  plan: restoring an item shows in the next plan.
- **Fails closed:** a plan in a session that can't be read or written isn't kept. A run whose session can't be read
  skips every item (`guardUnknown`). With a lost or replaced key, planning or running in a session with dismissals fails
  the same way, never "nothing kept". A damaged session is named and never pruned; an unsafe folder is refused, and so
  is an oversized or incomplete listing, never shown in part. Storage trouble never blocks a plain plan, nor a run whose
  new session can't be written: nothing can be kept in that one.
- **Dry runs** write Whole's own session file, operations log and [receipts](#clean-receipts), and nothing else.
- Whole writes a new session and its first plan together. Compaction trims old history and duplicate candidate
  records while retaining keeps, each object's last entry and every ID from the latest, live and running plans.
  Session plans reserve space for keeps and a run. Detail replies count both trimmed and unsent entries in
  `omittedCount`. Completing a run does not remove candidates from session history.

| Limit | Value | Over it |
|---|---|---|
| Inactivity | 30 days | Not found at once; file removed at the next prune |
| Sessions and total size | 64, 16 MiB | Least recently active dropped first, never one with a live plan |
| One session file | 2 MiB | If compaction cannot make room, the change is refused with `reply-too-large` |
| One scan of the folder | 4,096 entries, 34 MiB | `clean-session-storage-unavailable`, nothing removed |
| Waiting for the lock | 2 s | `timeout` |
| Encoded reply | 4 MiB IPC frame | Oldest entries left out, counted in `omittedCount` |

### Cleanup boundaries

Review moves, Undo, approval surfaces, agent proposals and expanded sessions are outside the delivery scope.
Both gates stay independent. The Safe gate (#43) leaves Review closed. Report-only items remain informational.
The Never denylist protects Documents, Desktop, Photos, Mail, Keychains, cloud storage, VM and agent data, iOS
backups, SIP paths and app bundle contents. The reviewed catalog and `DeletionPolicy` define the exact paths.

- Any future Review move requires #118 and exact-selection approval of the live plan. Whole must display the
  selection and require fresh Touch ID or the Mac login password via macOS. Whole and the CLI never collect
  credentials. The approval and plan must be consumed together in one synchronous step. Cancellation, failure,
  unavailable authentication, expiry and changed selection fail closed. Presets, flags, TTY answers, chat consent
  and clicks alone confer no approval. No evaluated terminal host qualifies to substitute for native approval.
  See [terminal approval research](research/CLEAN-APPROVAL.md).
- Any reconsideration of agent candidates would require bounded, expiring Whole-issued IDs bound to the measured
  scope and object identity, independent admission and rechecks, a separate provenance-aware gate beyond #118,
  and its own dry-run week.
  Unknown or changed items fail closed. Agent rationale cannot change eligibility. An admitted item would remain
  Review-only and subject to Never, privacy, overlap, identity, snapshot and exact-selection checks.
- For a future reviewed old-Downloads rule (#36, #46), only explicitly matched top-level names may cross IPC,
  only in a live plan. Folders appear as one item with an aggregate size. All other replies keep the protected
  root aggregated or redact private names to fixed labels. The plan exception gives same-user processes access to
  the matching names while the plan is live, including processes macOS would otherwise prevent from listing them.
- Future uninstallers must trash the whole bundle first, skip apps that require admin rights, and remove leftovers
  only after checking no other copy shares the bundle ID, including when the first copy is already in the Trash.
  Only exact bundle ID, signed app group or Team ID plus bundle ID may preselect leftovers. Name matches and Team
  ID alone confer no authority. Preferences and HTTPStorages stay excluded.

### Clean runs

`CleanEngine` (#42) runs a plan. The app has one, and `CleanRunService` serves it over IPC. Release permits
permanent deletion of eligible Safe items. API and result details in [CLEAN-RUN-API.md](research/CLEAN-RUN-API.md).

- **IPC:** `clean.safe` and `clean.apply` take `{planId, only?: [id], exclude?: [id]}` and reply with `CleanRunResult`,
  streaming `CleanRunProgress`. Any other field, an invented approval included, is a `usage` error with nothing run. The
  method sets the command, and the origin is always `cli`. They use the plan store of `clean.plan`. A Debug fixture plan
  runs in its made-up home with an engine that's never live.
- **Time:** each item's guards have 60 s. The run has no deadline of its own, since it's never abandoned: a client that
  stops waiting closes the connection, which stops the run as below.
- **Gates:** `DeletionGates.shipped` holds two constants, `safeDeletion` (#43) on and `reviewTrash` (#118) off. Nothing
  at runtime changes them and Release ignores any others. A run is live only if every item's gate is on; otherwise all
  of it is dry. Release registers both run commands regardless of gate state. A local Debug override for live
  Quick Clean keeps those commands off IPC.
- **Once:** the plan is used up in `CleanPlans`' synchronous step. A refusal or an earlier cancellation leaves it live.
  After that there's one run id, one start entry and one summary, whatever happens.
- **Final disposal check:** process probes precede the last Keep read. A concurrent Keep write invalidates the decision.
  Once disposal reserves the session, Keep changes for that session fail until the current item finishes. Failed
  restores block new disposal while independent recovery records continue.
- **Guards:** right before each item, on the chokepoint's held queue, `CleanPlanner.recheck` repeats every guard of every
  rule that matched the item or anything nested in it, dismissals and access included. Unknown, or 60 s without an
  answer, skips the item. Process guards run again after the walk, before staging or a dry-run success.
  Both walks reject dataless and locked entries, nonempty unwritable folders and trees over the entry limit.
  Both check kept descendants. For Safe caches, each walk compares the count and an order-independent sum of
  process-local hashes of exact path bytes, inode, mode, size and nanosecond mtime with the preview. This detects
  ordinary changes without retaining names. It cannot prove file contents or prevent concurrent writes after a check.
  Anything that goes to the Trash is compared with its full snapshot, even if it regenerates.
- **Stopping:** a client that goes away, or quitting, lets the current item finish and skips the rest. The app waits for
  that and the summary before it terminates, without a limit, and refuses new runs.
- **Recovery:** with a gate on, at launch and before the first item of every live run, as its own run in the log. If it's
  busy, can't read staging, can't log or can't complete a [receipt](#clean-receipts), the run touches nothing. With both
  off it's never called.

### Clean receipts

A receipt (#109) says what one run did, item by item, after the operations log has rotated. `DeletionReceipts` writes it
on the chokepoint's queue; `CleanReceiptStore` (an `actor`) reads it for `CleanReceiptService`. Built in WholeKit, IPC and
the CLI. Receipts are read-only to callers. Dry runs record only potential savings.
[CLI.md](CLI.md#whole-clean-receipt) defines the receipt commands and fields.

- **Storage:** one file per receipt in `Library/Application Support/<Whole|WholeDev|WholeAstraTools>/CleanReceipts` (0700, files 0600),
  with the walks, checks and `flock` of [sessions](#clean-sessions). It's the receipt on one line, then one line per
  change, each synced. A rewrite is a synced temporary file renamed over exactly the file that was read. A torn last
  line is ignored, then trimmed by the next append.
- **Before anything runs:** after the log's start entry, the receipt is stored with every item `pending`, and room for
  every outcome is set aside. If that fails, every item is skipped (`receiptUnavailable`), in a dry run too.
- **Order for each item:** the synced recovery intent, which names the receipt; the move or removal; the outcome in the
  log, then in the receipt; only then is the intent cleared. A Trash move also syncs the original path, parent, Trash
  name, identity and, for a folder, a contents digest before each name it tries. If the receipt can't be written, the
  intent stays and the remaining items are skipped, but the log still gets them. A receipt that lacks an outcome never
  gets an `endedAt`, and neither does an interrupted run's.
- **Recovery** completes the receipt an intent names, from the log or from what it finds, writing no outcome twice. An
  item that was moved but is no longer in the Trash stays `trashed`, with `restore` `unavailable`. If the Trash can't be
  checked, the intent stays.
- **A missing or damaged receipt** blocks the item whose intent names it: the object and intent stay where they are, as
  a conflict. Recovery goes on to other receipts, but **live runs touch nothing while it's so**. If the log or the whole
  receipt folder can't be used, recovery stops there. Intents from before #109 name no receipt and recover as they did.
- **Accounting:** totals are computed from the items on every read. Deleted, trashed, restored and potential bytes are
  separate estimates, never added together; measured free space is apart from all of them. `trashedBytes` never changes
  later. A dry run has only potential bytes. A partly removed item is in no sum.
- **Privacy:** a private item has only its fixed label in the receipt. The raw names that undo will need exist in the
  intent, and in the receipt only while the item is `available`. They're dropped once it's known to be gone, replaced
  or put back. No reply, log entry or error has a private name or an item's name in the Trash.
- **Maintenance:** at launch, whatever the gates, Whole drops expired receipts and looks for each `available` item in
  the Trash by name and identity, without prompting. Without access nothing changes. There's no timer, so a name can
  stay until the next launch. A new run also drops expired receipts and makes room.
- **Never dropped:** a receipt that an intent names. If the intents can't be read, that covers every live receipt that
  never ended or has a conflict, and every damaged one. To make room, the oldest with nothing `available` go first; a
  damaged one goes only by age, from its file's date.

| Limit | Value | Over it |
|---|---|---|
| Age | 90 days from the start of the run | Not found at once, `available` items included; file removed at the next launch or run |
| Receipts and total size | 512, 64 MiB | Oldest dropped first. If all that's left is `available` or protected, the run touches nothing (`clean-receipt-storage-full`) |
| Runs that move items to the Trash | 64 receipts and 16 MiB less | Keeps room for Safe runs |
| One receipt | 16 MiB | The run touches nothing (`reply-too-large`) |
| One scan of the folder | 4,096 entries, 144 MiB | `clean-receipt-storage-unavailable`, nothing removed |
| Waiting for the lock | 2 s | `timeout` |
| Encoded reply | 4 MiB IPC frame | Last items left out, counted in `omittedItems` |

The receipts of five live Safe runs matched the log
([ACCEPTANCE.md](research/ACCEPTANCE.md#maintainer-confirmation-december-24-2026)). Trash moves are exercised only by
tests in fake homes.

### Process checks and owning tools

`CleanProcessCheck` returns running, not running or unknown on its owned bounded reader. Only not running permits
cleaning. Each preview lazily shares app and process lists for up to two seconds from the start of each read.
Missing evidence still blocks. A new preview starts fresh, and execution always repeats the checks with live sources
for each item. Guards in one pass share enumeration. The second pass after the file walk always starts fresh. Lock reads and PID probes always run directly.
Injected app/process snapshots mark partial enumerations explicitly; any positive match wins. Running apps
without a bundle ID (agents, daemons) don't make a bundle-ID check unknown. Executable names match exactly;
absolute paths match their raw spelling, `realpath` result or the same stat device/inode, following symlinks.
ENOENT also permits exact basename matches against process names and paths; other target resolution or stat errors
are unknown. Each process path is identified once. Unknown: a same-named process (name, 15- or 16-byte kernel short
name or path basename) without a path or whose path is missing, unreadable or, for the user's own, another file (an old version
left running by an upgrade); and any of the user's own whose path is unreadable. Other users' private paths and
deleted or unreadable binaries under other names are ignored, so they don't make every check unknown. A target that
resolves to a differently named file (a version-named install such as `bin/tool -> versions/1.2.3`) is a renamed
alias: an update may repoint it while the old version runs, so the user's own processes beside the resolved file, or
without a path, are also unknown. Same-name matching also uses the resolved file's name (`python3 -> python3.15`).
Paths under Desktop, Documents, Downloads, iCloud Drive, `Library/CloudStorage` or `/Volumes` are never resolved or
stat'ed, so a check can't raise a Files and Folders prompt: a protected target is unknown, and a protected process
path counts only by its name or place; roots compare without case. No single path can name a product's versions (a
`python3` relink from 3.14 to 3.15, or CPython's `Python.app` framework launcher), so targets can also carry family
name prefixes: any process whose short name or path basename starts with one is running. #40's rules supply them for
interpreters and other versioned families. A target can also name a folder (`within`): a process whose executable is
below it is running, and one of the user's own without a readable path is unknown.
Executable targets must be native binaries: an interpreted script's process reports its interpreter's path, and
telling a script apart would mean reading the target, which can prompt for a protected folder. #40's reviewed rules
therefore name bundle IDs, native executables or the interpreter's owner, never a script path. Exited processes and zombies
confirmed by sysctl do not make an enumeration incomplete. Browser `SingletonLock` is read with `readlink`, never
followed or changed: only a
missing lock is negative evidence; a local-host live pid or EPERM is positive, and every other case is unknown.
Callers must check at planning and immediately before each item; wiring belongs to #40/#41.

`DeletionChokepoint.runOwningTool` allows only the real binary at
`/Library/Developer/PrivateFrameworks/CoreSimulator.framework/Versions/A/Resources/bin/simctl`, with
`list devices -j` or `delete <UUID>`. In the Clean pilot (#40), **no cleaning rule runs a tool that removes
anything**—unavailable simulators are informational (`reportOnly` disposal, Review tier), using only the read-only
`list devices -j` path; `delete <UUID>` stays in the chokepoint unused by any rule until a separate reviewed change
enables it. Before every spawn, lstat validates the binary and every ancestor:
root-owned, no group/other write bits, regular file for the binary and directories for ancestors, with no symlinks.
Missing or untrusted tools fail closed. No xcrun or Xcode wrapper runs. Planning lists decode the same
SimulatorList JSON as deletion checks.
Read-only listing is allowed in dry mode; a dry delete reports `dry run` before any tool check; deletion shares disposal's live gate, serial queue and flavor staging
lock, retained until the child is reaped and then released with an explicit `LOCK_UN` before close, so a concurrent
spawn's transient descriptor copy can't keep it held. Public construction and Release remain dry. Each planned UUID is listed
again immediately before deletion and must still exist with `isAvailable == false`; missing, available, ambiguous
or unreadable entries skip. Between this final check and `delete <UUID>`, a device could become available; simctl
has no conditional delete, so this window is accepted like #37's move race and kept as short as possible by listing
immediately before each delete.
A delete whose child never started (no pipe, spawn or slot) is skipped without reconciliation.
After an unsuccessful delete, another list reports deleted if absent; if still present, a non-zero exit is failed
and a client ended by a signal (a crash included), timeout, output limit or read failure is a conflict because
deletion may still be in progress.
Listing or decoding failure remains a conflict with an unknown outcome. New unplanned UUIDs never become candidates.
ChildProcess bounds each child to 15 seconds
plus its existing kill/reap grace and 4 MiB output, with no shell or PATH lookup. The entire inherited environment is
replaced by `PATH=/usr/bin:/bin`, `LANG=C`, `LC_ALL=C`; no developer/toolchain or dynamic-loader overrides survive.
A fake tool path and validation are injectable only internally in Debug; the test initializer defaults to a disabled
tool with no path. Start, item and summary records use the existing synced
log failure ordering. UUID item identifiers are `simulator:<UUID>`; as with filesystem items, the log publishes them
only with supplied rule provenance. Read-only list outcomes are skipped with `read only`; dry deletes log `dry run`
and spawn nothing. Byte estimates are omitted because simctl does not report reclaimed bytes.

### Operations log

Log and staging paths use `userHomeDirectory()` and the running flavor's support folder. An unavailable home fails
closed: reads are unavailable, planned items skip with `operations log unavailable`, and no fallback path is used.

`OperationsLog` is an actor with a two-second bounded blocking reader. The chokepoint's serial queue calls the
`OperationsLogWriter` synchronously, fsyncing a start entry before disposal/recovery and each outcome before
clearing its recovery record or proceeding. A failed start skips all planned items without staging; later failures
retain completed outcomes, keep the unlogged recovery record, and skip remaining planned items. Non-throwing `run`
and `recover` return `DeletionRun` with additive `logError` and `skippedReason`. Empty recovery runs (no staging,
zero records and objects, dry worker, or unavailable home) and busy recovery runs (`skippedReason` set to
`"another clean is running"`, `logError` nil) write no log entries and create no log directory. Recovery stops on a
logging failure and leaves unprocessed objects staged. After syncing its own start, recovery removes only verified abandoned `.update-*` files. Unknown entries or failed removal block disposal. Recovery reads the retained log
once: a record whose disposal is already logged under its `operationID` is cleared silently; an unlogged one stays a
retained conflict, reported by each recovery like other retained records. A record that names a receipt is completed
instead: see [Clean receipts](#clean-receipts). A record with a saved restored name that can't be verified is retained. A
rollback that removed nothing persists its cleared progress markers (best effort) before restoring. Dry runs write only Whole's own records, never changing user objects
or staging. File contents are synced per append; each writer syncs the home-to-`OperationsLog` directory chain once
on its first append, and later appends sync directories only on creation or rotation. A fixed advisory lock serializes
independent readers and writers on their owned filesystem queues; writers take a nonblocking exclusive lock with
bounded retry (~2 s) rather than blocking indefinitely, while IPC read deadlines still apply while a writer holds the
lock. Recovery records carry optional plan/rule/byte metadata, preserving old records. Item `path` and `location` are
persisted in the log only when the item or recovery record carries a non-nil `rule` (older records without `rule` omit
them too). Private names never enter `OperationsLog`: the chokepoint logs an item of a private-names rule with a fixed
label instead, and the log's writer and reader drop any path below a TCC-protected root (`CleanPrivacy`). Errors other
than the chokepoint's own are logged as `unexpected error`, since their text can hold a path. Internal record/staging names
are not item paths in log replies. `clean.log` is read-only and never invokes recovery.

Whole retains current and previous 512 KiB segments in its private Application Support `OperationsLog` directory,
with a 32 KiB entry cap. Rotation replaces only the fixed previous segment. Reads ignore a torn trailing line;
append checks the last byte and reads at most 32 KiB of tail to repair that fragment. Malformed completed lines
are skipped and counted in the snapshot's `skippedLines`, preserving readable entries on either side. These bounded,
app-owned metadata maintenance operations are the only exception to the user-object deletion chokepoint.
Run summaries separate estimated deleted/trashed/skipped/failed/conflict bytes from measured volume free-space
change. Retention may split a run; a crash may leave durable item records without a final summary.
