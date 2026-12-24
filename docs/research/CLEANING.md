# Research: How to clean a Mac safely

> Research done 2026-11-24. [Current safety boundaries](../STACK.md#cleanup-boundaries) govern implementation, and
> `Rules/catalog.json` holds the shipped rules. Review moves and Undo are outside the delivery scope.

## Principles

1. **Deterministic rules decide what *can* be deleted.** A rule is a reviewed, versioned data entry. "Cache" is a folder
   name, not a safety label.
2. **Three classes:** regenerable, costly to rebuild and irreplaceable. Irreplaceable data is never a candidate.
3. **Plan → apply must be binding.** `apply` executes a *subset* of a recorded plan and checks every item again: same
   inode, same mtime, no symlink in the path, owning app still closed. It never scans again to find new targets.
4. **One deletion chokepoint.** Every path goes through a single validator that checks each ancestor for symlinks and
   rejects protected roots, bare roots (`~`, `/Library`, `/Applications`), `..` and control characters. A corpus of
   hostile paths tests it.
5. **Process checks have three answers:** running, not running, unknown. Only a conclusive "not running" allows cleaning
   that app's caches. Check again just before deleting.
6. **Regenerable caches are deleted permanently.** Moving them to the Trash frees nothing.
7. **Never run a command that selects its own targets (#39, #40).** No `xcrun simctl delete unavailable`,
   `docker builder prune`, `npm cache clean` or `brew cleanup`. No cleaning rule runs a tool that removes anything. For
   report-only items, Whole shows the size and, where one exists, the command to run outside Whole.
8. **Honest results.** Report freed, skipped and failed bytes separately. Report Available and Purgeable separately too:
   local snapshots count as available but [don't always purge](https://eclecticlight.co/2026/08/24/arent-snapshots-purgeable/),
   so deleting files doesn't always free space.
9. **Never** strip language files or architectures (it breaks code signatures), touch SIP paths, offer a "memory
   cleaner" or delete iOS backups.

macOS manages "System Data" (logs, caches, VM and temporary files) itself
([Apple](https://support.apple.com/guide/mac-help/change-storage-settings-mchl3d437fbc/mac)). Whole never claims to clear it.

## Target catalog

The bundled catalog covers a subset of this research. **Regen** means truly regenerable: the app or tool makes or fetches
it again when needed, with nothing the user made, or may need as a record, lost.

| Category | Paths / method | Regen | Risk / guard | Tier / disposal |
|---|---|---|---|---|
| User caches | `~/Library/Caches/<id>` | yes | Protect Spotlight, FontRegistry, CloudKit, Finder, browser binaries (Playwright, Cypress, Puppeteer, camoufox), model weights; app must not be running | Safe (`delete`) |
| Darwin temp/cache | `$(getconf DARWIN_USER_CACHE_DIR)/<id>` | yes | Live processes may hold the files | Safe (`delete`, age-gated) |
| User logs | `~/Library/Logs` (one total, no file names) | **no** | Old logs don't come back and may be needed for diagnosis; never `~/.claude/projects` | Review (`reportOnly`) |
| Browser caches | Chrome/Brave/Arc/Edge/Firefox cache folders | yes | **Only when the browser is closed** (SingletonLock) | Safe (`delete`) |
| Saved app state | `~/Library/Saved Application State/*.savedState` older than 30 days | yes | | Safe (`delete`) |
| JS package caches | Literal cache folders (npm/Yarn/pnpm store metadata, bun cache; never target-selecting tool commands) | yes | Keep `_npx`, `pnpm/dlx`, Yarn Berry global | Safe (`delete`) |
| Python | Literal cache folders (pip, uv, poetry artifacts, ruff/mypy; never `pip cache purge`) | yes | **Keep virtualenvs** | Safe (`delete`) |
| Rust / Go | `~/.cargo/registry/cache`, `~/.rustup/downloads`, Go build cache folder (never `go clean`) | yes | | Safe (`delete`) |
| Gradle | `~/.gradle/caches` | yes (re-downloads) | Expensive to rebuild; no rule or issue in the pilot | Deferred (not in pilot) |
| Homebrew | Literal Homebrew download cache folder (never `brew cleanup`) | yes | | Safe (`delete`) |
| Xcode build data | DerivedData, Products, `Caches/com.apple.dt.Xcode` | yes | Xcode closed; full rebuild cost | Safe (`delete`) |
| Xcode DeviceSupport | `* DeviceSupport/<ver>` | slow (re-copied from the device when connected) | Keep newest 2 per OS | Safe (`delete`, older ones) |
| Unavailable simulators | Read-only `simctl list devices -j` via #39's fixed CoreSimulator path (count and size; never `xcrun`, never deleted by a rule) | **no** | Can hold app data; a missing runtime may be reinstalled; unreadable size is `null`, never `0` | Review (`reportOnly`) |
| Simulator runtimes | Read-only `simctl runtime list -j` via the same fixed path (count and size); show the user command (`simctl runtime delete`) | re-download | May re-register; some live in SIP paths; Whole runs nothing | Review (`reportOnly`) |
| Xcode Archives | `~/Library/Developer/Xcode/Archives` | **no** | Needed for dSYMs / symbolication | Review (`trash`) |
| Docker | Size unknown (`null`): Whole never runs Docker; show the user command (`docker builder prune` / `image prune`) | yes | **Never `system prune -a` or `--volumes`**; Whole runs nothing | Review (`reportOnly`) |
| Project artifacts | `node_modules`, `target`, `.build`, `.venv`, `Pods`, `dist`, … | yes | Marker-file proof, no git-tracked content, not open, untouched for 30 days | Review (`trash`) |
| Orphan app leftovers | `~/Library/{Caches,Logs}/<id>`, savedState of apps no longer installed | mixed | No rule or issue in the pilot; never Preferences/HTTPStorages (license keys) | Deferred (not in pilot) |
| Trash | `~/.Trash` | n/a | Whole never deletes inside `~/.Trash` (one total with Full Disk Access, and Finder steps) | Review (`reportOnly`) |
| Old Downloads / large files | `~/Downloads`, files over 50 MB | **no** | User data; private names (#36, #46) | Review (`trash`) |
| iOS backups | `MobileSync/Backup` | **no** | Possibly the only copy; never the newest | Never (point the user to Finder) |
| Documents, Desktop, Photos, Mail, Keychains, `Mobile Documents`, VM containers, SIP paths | | **no** | | Never |
| Language files / universal binaries | inside `.app` bundles | — | Breaks code signatures | Never |

## Failures to design against

Known ways cleanup goes wrong, and the guard for each.

| What went wrong | Whole's guard |
|---|---|
| Uninstall fired after a Sparkle update moved the old bundle to the Trash; 2.96 GB of live data deleted | Before acting on a "trashed app", verify no app with that bundle ID is still installed |
| Preferences/HTTPStorages of "uninstalled" apps trashed, so license keys were lost | Orphan cleanup never touches Preferences or HTTPStorages |
| An `mdfind` timeout was cached as "not installed" | An unknown lookup result means skip |
| The display name became a dotdir (`~/.local`, Claude Code data) | Only reverse-DNS IDs and validated name templates |
| Claude Code transcripts deleted as "logs" | Agent folders (`~/.claude`, `~/.codex`, …) on the hard denylist |
| An app's same-named folder in `~/Documents` deleted | Never search Documents or Desktop for leftovers |
| Caches cleaned while their app was running (Kitty, Adobe, Electron, Chrome) | Three-answer process check, re-checked at apply |
| The dry run didn't match the real run (48 GB) | `apply` executes only what is in the plan |
| Stripping binaries broke apps | Never modify `.app` bundles |
| Test environment variables redirected real deletions | No path-override environment variables in release builds |

## Who decides (2026-12-15)

**Whole decides what is safe and how it is removed. The agent adds context about the user's projects** (#106, #107).
Whole contains no model, calls no agent and works fully without one.

- Only a reviewed rule can make something Safe, and explanations are reviewed rule data, never generated. No agent,
  session or runtime setting can add a rule, change a tier, loosen a guard or cross the Never tier.
- `whole clean safe <plan-id>` (#42) limits removal to selected Safe items in a live plan. It does not prove the user
  asked: running it only inside a cleanup the user asked for is skill policy.
- Report-only items are informational. Whole never selects, approves or runs anything for them.
- Plans are single-use and expire after 15 minutes. Resuming a session requires a fresh plan.
