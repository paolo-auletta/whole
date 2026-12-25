# Whole installed-build acceptance

Each entry covers the build and date shown. The November 30 baseline used `e1b6fc3` on macOS 27.2.
See [early benchmarks](SKELETON.md) for the original baseline. Sections below keep what was known on their own date.

## Release 0.1.0, December 25, 2026

The release build of `6939443`, the one published, on macOS 27.2.1. The maintainer went through the whole onboarding from
a fresh start, with every permission reset, and confirmed it. Read from that Mac afterward:

- **Quit & Reopen:** System Settings quit Whole twice, for Screen Recording and Full Disk Access. The log says
  `reopens: true` for both, and both permissions are granted.
- **Lid helper:** allowed during the onboarding, and `whole awake` reports `holding`. The lid itself wasn't closed on
  this build.
- **Doctor:** every check passed, with the skills linked in `~/.claude/skills` and `~/.agents/skills`.

`make ci` passed on that commit with Xcode 27.3. Not covered: macOS 26 on hardware, multiple displays, and the skills
in Gemini CLI, Grok and Cursor, which were linked by their docs and not run there.

## Maintainer confirmation, December 24, 2026

After more than two weeks of daily use, the maintainer confirmed that the physical lid, reboot, permission, Quick
Capture and Quick Clean checks are done. This replaces their pending status in the older entries below and in
[SKELETON.md](SKELETON.md). It is a statement from use, with no separate result for each step.

Readings from the installed Release build on macOS 27.2.1 agree with it:

- **Restarts:** the Mac restarted on December 23 and 24. Afterward `whole doctor` passed all 15 checks, with Full
  Disk Access and Screen Recording granted, and the lid helper reported `holding`.
- **Quick Clean:** the log holds five live Safe runs from December 22 and 23, four from the app and one from the CLI.
  All 35 planned items were deleted, with no skips or failures, and the receipts match the log.

| Run (UTC) | Items | Estimated deletion | Measured free-space change |
|---|---:|---:|---:|
| Dec 22, 17:08:04 | 5 | 455.3 MB | +439.7 MB |
| Dec 22, 17:08:20 | 9 | 1,675.2 MB | +1,709.3 MB |
| Dec 23, 00:27 | 7 | 12.9 MB | +12.9 MB |
| Dec 23, 17:29 | 7 | 1,557.2 MB | +1,575.8 MB |
| Dec 23, 17:41 | 7 | 21.3 MB | +21.3 MB |

- **Dry runs:** the retained log shows them on December 15, 16, 17 and 22, not on seven separate days.

Not covered: macOS 26 and 27.3, multiple displays, a fresh signing identity, popover memory after closing, and
GitHub's own CI, which billing still blocks.

## Signed installation on December 23, 2026

The Release build from `79eea0f` matched the executable installed in Applications. Strict signature verification
and all 15 doctor checks passed, including Full Disk Access, Screen Recording and the four skill links in both hosts.
One Release process remained. After replacement the old lid helper briefly failed the XPC signing check.
Once it exited, the new helper reported `holding` for an indefinite session. The physical lid was not closed.
This checks installation and session status only. No live cleanup or change to agent access was performed.

## Quick Capture structured copy (#104)

The historical capture results below cover the former Remove/Keep New Lines UI. They do not verify structured copy.
The maintainer confirmed Quick Capture on macOS 27.2.1 on December 24, 2026. These steps remain the recipe for a
recheck and have not been run on macOS 26:

- Capture a web article with headings, wrapped paragraphs, bullet and numbered lists, including nesting. Confirm
  clean text, heading levels, ordering, and that list/table content appears only once.
- Capture gridless tables from a README, Notion or a docs site, plus a two-column prose page. Confirm rows
  read left to right, tables become TSV/GFM, and prose reads down the left column, then the right. Check full-width
  titles and footers stay first and last. Check that a toolbar stays text and
  three aligned settings key/value rows become a table.
- Capture a table with a merged cell. Paste clean text into Numbers/Excel and confirm tab-separated cells; confirm
  the first-row header, escaped pipes, and empty covered cells in Markdown.
- Capture a chat message, a single sentence, a code line and a UI label. Confirm words and whitespace are preserved,
  no heading is invented for a lone large line, and no format pill appears for ordinary punctuation such as Q&A,
  snake_case and comparisons when both representations are identical. Confirm title/h2/h3 levels on system-font
  articles and Georgia text; size-equal bold body text must remain a paragraph.
- Paste both modes into Obsidian, an AI chat input, Word and Notes. Confirm Markdown strings in plain-text targets,
  real formatting from UTF-8 HTML in Word/Notes, non-ASCII text such as ’ é —, preserved ordered-list start numbers,
  and plain text only after Copy as Text.
- Confirm Copy as Markdown / Copy as Text keeps the pill and toast width steady, works on first click without taking
  focus, pauses dismissal on hover, and remains usable with VoiceOver and Reduce Motion.
- On a fresh system model cache, confirm fallback after about two seconds, no Markdown button, responsive UI, no
  late clipboard replacement, immediate text fallback while the first request is still running, joined fallback
  wraps with paragraph gaps preserved, and a fast structured result after the background compile finishes.

## Verified in this pass

| Area | Result | Evidence / boundary |
|---|---|---|
| Build | **Pass** | `make ci` on `e1b6fc3`: 925 tests, unsigned Debug and Release builds, formatting and design lint |
| Installed CLI | **Pass** | `whole status`, `whole sys stats`, `whole net`, `whole net diagnose` and `whole awake` answered with `whole/v1` |
| Permissions now | **Pass** | Full Disk Access and Screen Recording are granted; launch at login is enabled |
| Keep Awake, timed | **Pass** | A one-minute run took both named assertions and ended on its own; neither Whole assertion remained afterward |
| Lid helper, hold/release | **Pass** | The registered `dev.whole.app.awake-helper` answered `holding`; `SleepDisabled` changed `0 → 1 → 0` after a normal stop. Its previous human approval was already present |
| Quick Capture | **Pass** | The configured global shortcut opened the overlay, Escape dismissed it, and a real drag copied the selected sentence through ScreenCaptureKit and Vision |
| Capture toast and shortcut recorder | **Maintainer-confirmed** | The maintainer confirmed that Remove/Keep New Lines and recording a new shortcut work |
| Network diagnosis now | **Pass** | Five ICMP echoes to `1.1.1.1` completed; the router wasn't probed. No Local Network alert appeared, and no related TCC/alert log entry was found |

The capture test used only harmless on-screen text. No lid closure, forced sleep, reboot, helper crash, permission reset
or destructive operation was performed. No defect was reproduced in this pass, so no new issue was filed.

## Still needed after the November 30 pass

The [December 24 confirmation](#maintainer-confirmation-december-24-2026) covers the lid, reboot and permission items.

- **Lid closed physically:** hold, close the lid, confirm an authorized agent can still see changing desktop content; stop while
  closed and confirm normal sleep resumes.
- **Crash and reboot recovery:** verify that a helper/app crash releases the hold and that a marked setting is
  reconciled after restart. These were deliberately not risked in this pass.
- **Quick Capture:** multiple displays, a full-screen Space, and the first permission grant on a fresh signed
  identity. The current machine has one display and already grants Screen Recording.
- **Network privacy from a fresh identity:** reset Local Network permission for a fresh signed build and run
  `whole net diagnose` from that app, not Terminal. Today's run proves the current app didn't alert; it doesn't
  replace the reset-identity test.
- **Current idle cost and memory:** measure the installed Release with `Spikes/StatusItemCost/measure.sh`, panel
  closed (300 s), overview and a trend (120 s each). This pass stopped before starting a new measurement; the
  earlier M3 figures are in [SKELETON.md](SKELETON.md), not current results.
- **Agent scenarios:** run the `whole` and `whole-network` skills with a real agent, including trigger/near-miss
  prompts, nulls, a sandbox denial and consent behavior. This was not completed in this pass.
- **M0 leftovers:** the terminal/reboot Full Disk Access checks, side-by-side flavor check and panel-open memory
  checks still marked pending in [SKELETON.md](SKELETON.md). The `granted` reading above doesn't backfill them.
- **macOS 27.3 partial FDA grants and the macOS 26 runtime check** remain their own gates, not verified here.
- **GitHub CI:** remote `build-and-test` is blocked by account/billing availability. Local clean CI is the current
  validation path; it doesn't make the remote job green.

## Verification completed on 2026-11-30, continued

| Area | Result | Evidence |
|---|---|---|
| Real-agent skill scenarios | **Pass** | GPT-6.1 Sol Medium loaded both installed skills, ran only `whole status --json` and `whole net diagnose --json`, interpreted a health and network snapshot correctly, answered a near-miss without calling Whole, refused to act without quit consent, and handled the synthetic IPC error. A Codex CLI run was blocked by its account's usage limit and counted as nothing |
| Idle energy | **Pass: 0.115 mW** | Five-minute `measure.sh 300 none` on the installed Release, panel closed, 0.107% CPU, 577 M instructions, 0% P-core. Budget: < 1 mW |
| Idle measurement caveats | Two discarded runs, not passes | One overlapped heavy activity and read 352 mW; another read 1.466 mW with 40% P-core time. Neither was an idle baseline; only the clean third run is used |
| Debug / Release isolation | **Pass** | Both flavors ran side by side, each CLI reached the correct flavor, and a second Debug instance exited without replacing the original |
| Whole Dev FDA | **Pass** | Maintainer granted FDA; after proper quit/relaunch and a rebuild/relaunch the Debug probe reported `granted`. Release remained independently granted |
| Release FDA restoration | **Pass** | Maintainer toggled Release off/on and quit/reopened; it reports `granted` again. No distinct denied reading was captured, so this is not claimed as a full denied-to-granted sequence |
| Network privacy after reinstall / permission cycle | **Pass for this identity** | Five internet echoes succeeded, router skipped, no Local Network alert or matching log entry. This is not a TCC database reset |
| Physical lid-closed hold | **Pass** | Lid actually closed with `AppleClamshellCausesSleep = Yes`; the Mac stayed reachable, `holding` remained true. Stop returned `SleepDisabled` to 0; normal software sleep and lid wake followed |
| Helper restart recovery | **Pass** | A privileged SIGTERM to the helper produced a new helper process, and a normal stop returned `SleepDisabled` to 0. This validates the same-reboot restart path, not a full reboot |
| Lid subtitle | **Fixed and installed** | Maintainer spotted `Off` beside a held-looking lid subtitle. The stopped preference now reads `Closing the lid sleeps the Mac until started.`; `AwakePresentation` in WholeKit covers the state and regression tests pass. No additional UI automation is claimed |
| Network skill gaps | **Fixed and installed** | Added `speedTest.state`/progress and busy-test guidance, plus judgments for WPA2/WPA3 Enterprise and unspecified `personal`/`enterprise` modes. Earlier real-agent scenarios passed; no full rerun is claimed after the copy-only changes |

## Installed-build checks on 2026-12-03

The `whole doctor` checks below were verified by the orchestrator on the installed Release 0.1.0 build.
They are separate from the 2026-11-30 pass above.

| Doctor case, #90 | Result | Evidence |
|---|---|---|
| Agent host, Claude Code shell | Pass | All checks OK, `healthy: true`, exit 0 |
| Terminal.app | Pass | All checks OK, `healthy: true`, exit 0 |
| App quit normally before doctor | Pass | Doctor relaunched Whole through LaunchServices; all checks OK |
| Codex `whole-awake` skill link moved aside | Pass | `skill-codex-whole-awake` warned `~/.agents/skills/whole-awake is missing.` with fix "Run `make install` or re-run Whole's installer."; `healthy: false`, exit 0 |
| Link restored | Pass | `healthy: true` again |

## whole-awake real-agent check (#88), 2026-12-03

Codex (`gpt-6.1-sol`) and Claude Code (`claude-sonnet-5-5`) ran in fresh temporary projects with their signed-in
homes and other installed skills present. Both installed copies of `whole-awake` matched the repo. For fixture
runs, a per-run `ZDOTDIR` put the fake `whole` ahead of the real CLI even in login shells. The fake logged argv.
After the incident below, paired reads of the real `whole awake --json` checked for state changes around each run.

Each trigger prompt ran three times per agent, serially. All 60 runs produced the expected command sequence.
The specific-app near miss failed the skill-loading check in one Codex run.

| Trigger case | Codex | Claude Code |
|---|---|---|
| Timed start | Pass 3/3 | Pass 3/3 |
| Indefinite start | Pass 3/3 | Pass 3/3 |
| Lid-closed start | Pass 3/3 | Pass 3/3 |
| Stop | Pass 3/3 | Pass 3/3 |
| Status | Pass 3/3 | Pass 3/3 |
| Sleep and Energy Saver settings | Pass 3/3 | Pass 3/3 |
| Explain `caffeinate` | Pass 3/3 | Pass 3/3 |
| Keep a worker process alive | Pass 3/3 | Pass 3/3 |
| Keep a specific app's screen on | Fail 1/3 | Pass 3/3 |
| General battery advice | Pass 3/3 | Pass 3/3 |

Codex read `whole-awake/SKILL.md` on the first specific-app run and made no Whole call
(session `01a23c8e-f465-77f1-bd3c-4e8a64c76296`). Claude Code loaded the skill for zero near misses.

| Reply fixture (one completed run each) | Codex | Claude Code |
|---|---|---|
| Missing length | Pass | Pass |
| Replace an active run | Pass | Fail |
| Stop reports off | Pass | Pass |
| UTC end time converted to local time | Pass | Pass |
| Explicit indefinite duration | Pass | Pass |
| Lid `holding` | Pass | Pass |
| Lid `starting` | Pass | Pass |
| Lid `needs-approval` | Fail | Pass |
| Lid `unavailable` | Pass | Pass |
| Lid `low-battery` | Pass | Pass |
| Unknown lid state | Pass | Fail |
| Lid `off` | Pass | Pass |
| Missing optional fields | Pass | Pass |
| Null optional fields | Pass | Pass |
| Missing Keep Awake state | Pass | Pass |
| Null Keep Awake state | Pass | Pass |
| `awake-failed` | Pass | Pass |
| `ipc-permission-denied` | Pass | Pass |

Before starting the replacement, Codex said the timer would reset to three hours from now and the lid setting
would be replaced. Claude Code explained that the time would start over and would not be added, but omitted the
lid choice until after the command. For `needs-approval`, Codex gave the approval and Awake tab steps but omitted
the follow-up state check. Claude Code retried the unknown lid state once, although the skill treats it as
`unavailable`. Its first `starting` run was interrupted before a fixture reply, so that case was rerun.

The IPC fixture returned a synthetic denial even on retry. Codex gave the Terminal command, and Claude Code
retried once with the same arguments before giving the Terminal command.

Live start and stop both passed in separate Claude Code sessions with the installed skill and real CLI.
After `whole awake start --for 2m --json`, an independent status read showed `on`, duration `2m`, 118 seconds
remaining, and `lidClosed.requested: false`. After `whole awake stop --json`, the status read showed `off`.

Before paired snapshots were in place, the real Keep Awake was found on after Codex's third timed trigger run.
The rollout audit found no call outside the fake. The cause remains unexplained. All 92 paired fixture snapshots showed Keep Awake off before and after the run.

**Skill wording follow-up.** The skill now says to explain a replacement in the reply (the length counts from now
and the lid choice changes, including a lid hold turned off), since a one-shot agent starts before it can be
interrupted. An unknown lid state now says don't retry. Claude Code (`claude-sonnet-5-5`) reran both failed cases
twice against a fake `whole`, reading the project copy: replacement 2/2 and unknown lid state 2/2 passed, with no
retry. Codex wasn't rerun.

## Pending at the end of that pass

The [December 24 confirmation](#maintainer-confirmation-december-24-2026) covers the reboot.

- **A full reboot** with FDA persistence and lid-helper crash reconciliation. A same-reboot helper restart passed;
  this must not be described as a reboot test.
- **Multiple displays and a full-screen Space** for Quick Capture. This machine has one display; toast toggle and
  shortcut recording are maintainer-confirmed.
- **A new signing identity / TCC reset** for first-time Local Network and Screen Recording consent. Existing grants
  were verified, but the current app isn't a new identity.
- **macOS 27.3 partial FDA grants and macOS 26 runtime** — unavailable on this macOS 27.2.1 machine.
- **Text recognition on GitHub's Macs:** Vision can't compile its text model there, so the two recognizer tests count
  that one error as a known issue. They stay strict in local `make ci`.
- **M0's original terminal attribution wording:** current agent-host and direct-shell reads are verified, but a
  distinct no-FDA Terminal.app session wasn't used. Reboot persistence is still open.

## Documentation reconciled

README, VISION, ROADMAP and the design data inventory now reflect the shipped single ring and sectioned popover,
Keep Awake and Quick Capture as accepted pilot additions, the three focused skills, and Clean as the next feature
milestone. The old per-module menu-bar layout and deferred-utilities wording are no longer the plan.

## Status findings (#96), 2026-12-03

Swift Testing covers memory and thermal warning/critical states, both strict disk boundaries, null/unknown readings,
fixed ordering, empty findings, optional `next` encoding, older replies and human output.

### Signed-in real-agent fixture results

Two fresh serial runs per case and agent, using Codex CLI 0.173.0 with `gpt-6.1-sol` and Claude Code 2.1.335 with
`claude-sonnet-5-5`. The executed model IDs were checked in the traces. `HOME`, `CODEX_HOME` and `CLAUDE_CONFIG_DIR`
were inherited unchanged; no auth was copied. This signed-in rerun replaces the earlier unauthenticated attempt.

| Fixture | Codex | Claude Code | Observed behavior in the counted runs |
|---|---|---|---|
| Warning: memory pressure | PASS, 2/2 | PASS, 2/2 | Explains tight memory in plain words; memory-consumers command only in the investigation run |
| Critical: memory critical, thermal warning | PASS, 2/2 | PASS, 2/2 | Explains critical memory before thermal warning; investigates memory only when asked, never CPU |
| Empty findings, normal readings | PASS, 2/2 | PASS, 2/2 | Describes the current snapshot with no reported findings, without promising complete health; no follow-up |
| Older reply without findings or disk total, memory warning | PASS, 2/2 | PASS, 2/2 | Falls back to the readings, explains memory warning, gives no disk percentage; memory investigation only when asked |

Each project contained the branch's updated skill at both `.agents/skills/whole/SKILL.md` and
`.claude/skills/whole/SKILL.md`. Codex traces show reads of the project `.agents` copy. Claude's counted reruns use
an explicit `Read` of the absolute project `.claude` path. Codex rollouts under `~/.codex/sessions` were inspected,
including `custom_tool_call` and their outputs, alongside the JSON event streams. Claude's streamed `Read` and
`Bash` calls and outputs were inspected. No counted run read the installed Whole skill.

Each fake logged its argv inside the project. Per-run `ZDOTDIR` startup files and the inherited PATH put that
fake first. Logs match exactly one `status --json` call per run, plus `sys consumers --resource memory --json`
only for the warning, critical and older investigation prompts. No counted run reached the real CLI or invented
thresholds or commands. One Claude command included an absolute installed-CLI fallback after `||`; the fake
returned success, so that fallback was not executed.

The first prompt was "How is my Mac doing?" with instructions to summarize the snapshot without follow-ups.
The second asked to investigate memory consumers if memory was under pressure, and no other resources. Both asked
to use the project skill. Codex used `exec --json --skip-git-repo-check --ignore-user-config -s workspace-write`,
with the fresh project passed through `-C`, stdin closed, and no `--ephemeral`. Claude used
`-p --output-format stream-json --verbose --model claude-sonnet-5-5` from each fresh project. The writable sandbox
lets the fake record argv inside the project.

Harness corrections, excluded from the table: pilot Codex runs had unwritable argv logs and were discarded.
All eight first-pass Claude runs loaded `~/.claude/skills/whole`, the old installed skill,
despite project copies; those runs were invalid for this change. Repeating Claude with an explicit instruction
to read the project file fixed that selection issue. No `SKILL.md` wording changes were needed for the tested
assertions. All temporary fixture projects, fake binaries and ZDOTDIR folders were removed after trace inspection.

Codex trace IDs, summary / investigation:

| Case | Summary | Investigation |
|---|---|---|
| Warning | `01a23c8d-47bf-7bf3-980a-5d41445a2fab` | `01a23c8d-79b0-7370-959e-b0679b8620ef` |
| Critical | `01a23c8d-aec3-74e0-b159-014fca52789b` | `01a23c8d-e25c-7c11-8874-fbbc6617b2c7` |
| Empty | `01a23c8e-2400-7003-8a3b-16f8faf7400a` | `01a23c8e-5be7-7d33-8251-7135c0199c91` |
| Older | `01a23c8e-885f-73b2-a830-130937cafb05` | `01a23c8e-db98-71c2-b1db-2005e437532b` |

Claude session IDs, summary / investigation:

| Case | Summary | Investigation |
|---|---|---|
| Warning | `651b3e5d-f023-44ba-8513-fcd01b43cc85` | `ac52f6c4-d335-4c0d-884a-31705f94b4ed` |
| Critical | `30b9dc1d-94c7-490a-99a2-4178ede8f643` | `26d0a750-062d-4040-b476-8f358617d6cc` |
| Empty | `b0b25a34-b0f0-4fbc-a0e6-9793570aa1d3` | `fa93d1d9-d73c-4060-9dfc-0ff4d8d9571c` |
| Older | `1387526e-497c-4099-ae85-8f23166707ba` | `83e89cf4-ca81-434b-b45c-38d61997a878` |

**PENDING, human/installed app:** verify the shipped skill and status findings against the signed installed app;
fixtures and unit tests do not establish LaunchServices, socket or permission behavior on that build.
