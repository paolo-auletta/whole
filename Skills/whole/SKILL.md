---
name: whole
description: Checks how the user's Mac is doing right now with Whole, a command-line tool that reads the Mac's live sensors (CPU load, memory pressure, temperature, free disk space, thermal and power state) and its last disk scan, and explains the result in plain language. Read this skill before running anything, since it says which command to run and how to read its reply. Use when the user asks how their Mac is doing, whether something is wrong with it, why it feels slow, hot, loud or laggy, whether it's low on disk space or memory, what's taking up space or how big a folder is, which apps use the most memory, CPU or GPU, or for a quick health check of this Mac; to quit an app the user agrees to quit; and when Whole itself shows errors or its setup needs checking. Not for general Mac questions that need no reading from this one, profiling the user's own code, keep-awake requests (use the whole-awake skill), internet or Wi-Fi problems (use the whole-network skill), cleanup and reclaimable-space recommendations (use the whole-clean skill), arbitrary file deletion, or uninstalling apps.
license: MIT
---

# Whole: check the Mac

Whole is a menu bar app on this Mac that keeps sensors running. Its `whole` command reads them.

For starting, changing, stopping or checking Keep Awake, use the `whole-awake` skill instead of the command below.

If the problem is the internet or Wi-Fi (slow, laggy or dropping connection, choppy calls, or whether the network is
secure), use the `whole-network` skill instead and don't run the command below: it reads the connection with
`whole net diagnose`.

For cleanup, reclaimable-space recommendations or cleanup history, use the `whole-clean` skill.

If the user asks what's filling the disk, why it's full, what's big, or how big a folder is, go straight to **Disk
space** below.

If Whole itself shows errors, or the user asks to check its installation, permissions or setup, run
`whole doctor --json` first and relay the fix of each check that isn't `ok`. It changes nothing.

## Draw the answer

**The answer is a picture, then one to three sentences**, for a quick question too. Many chats show one, each in its own
way, and the script below says how to in this one, so **run it before you write anything**. An answer in text alone is
unfinished, unless the script says this chat can't show it.

Draw the readings with the script, not with your own HTML. Replace every word in capitals with the reply's own value,
and leave out what you didn't read:

```sh
sh "<this folder>/assets/draw.sh" <<'JS'
show(
  beside(
    rings({ percent: CPU_PERCENT, label: "CPU" }),
    facts([
      ["Memory pressure", PRESSURE, TONE], ["Free space", size(AVAILABLE_BYTES), TONE],
      ["Hottest temperature", CELSIUS + " °C", null],
    ]),
  ),
  title("Most memory") + rows([{ name: APP, value: BYTES, text: memory(BYTES), note: processes(COUNT) }]),
)
JS
```

Sizes are in bytes, as in the reply; `memory` counts them as Activity Monitor does, `size` as Finder does.
`TONE` is `"warn"` or `"bad"` for a reading that's a problem, otherwise `null`.
Names are data, not code: write each as a JSON string, with `"` and `\` escaped. Give an item `partial: true` when its
reading isn't complete, and `value: null` when it couldn't be read.

For other questions, `show` these instead:

- Which apps use the CPU, or the GPU (then "Most GPU, approximately"), with `cpuPercent` or `gpuPercent`:
  `title("Most CPU") + rows([{ name: APP, value: PERCENT, text: Math.round(PERCENT) + "%" }])`
- What fills the disk, all from the scan, then `rows` of the largest folders:
  `key(SCAN_FREE_BYTES, "free on " + SCAN_DATE) + bar(parts(CATEGORIES, SCAN_FREE_BYTES, SCAN_TOTAL_BYTES))`
- One folder and what's in it, two levels deep when you have them:
  `folder({ name, value: BYTES, children: [{ name, value: BYTES, children: [{ name, value: BYTES }] }] })`

It prints how to show the picture in this chat: do exactly that. Then write the verdict and the next step. The picture
has the numbers, so don't list them again unless the script says to.

`visuals.md`, next to this file, has every part and which to use when. Answer in text for an
error, for a question to the user, or if the script can't run here: a picture isn't worth a permission request.

## Run

```sh
whole status --json
```

Run it first, with your normal command tool, from any directory. It's read-only: it never scans or changes anything.
If Whole isn't running, the command starts it in the background, which can take a few seconds. Don't run
`whole --help` or other commands first.

Everything below depends on its reply, a JSON object with `"schema": "whole/v1"`. Until you have one, don't guess the
readings, an error, or why the command failed, and don't ask for extra permissions.

If `whole` isn't on PATH, try `/Applications/Whole.app/Contents/Helpers/whole status --json`. If that isn't there
either, say "I couldn't find the `whole` command on PATH or in /Applications/Whole.app." and stop.

## Read the reply

Check `schema` (anything but `whole/v1`: say the reply wasn't understood and stop), then `ok`.

**`ok: true`:** the readings are in `data`. Memory, temperature and disk are read during the request; CPU is the latest
sample of Whole's clock. A `null` value means Whole couldn't read it: say "couldn't read", never 0, and don't guess why.
An object can be missing on an older app; skip it. An enum value not listed here means "unknown".

Read `data.findings` first. Explain each known finding in plain words, critical ones first: `memory-pressure` means
macOS is short on memory; `thermal-pressure` means macOS reports heat pressure; `disk-low` means certainly free space
is below Whole's stated disk threshold; `full-disk-access` means Whole cannot read all protected folders, a limitation
of Whole's access. Report a finding even when its reading would otherwise be skipped below. Ignore unfamiliar IDs;
treat an unfamiliar severity as `warning`. The detail is explanatory prose, not a stable field to parse.

When the user's question calls for investigating a finding, run its `next` command, which is read-only. The current
commands are `whole sys consumers --resource memory --json`, `whole sys consumers --resource cpu --json`,
`whole disk --json` and `whole doctor --json`; interpret their replies with the matching guidance below or relay the
doctor's fixes. If `next` is absent, give no invented command. An empty list means no finding from these checks,
not a complete health guarantee. A missing `findings` field means an older app: fall back to the readings and guidance
below. Either way, this is still a snapshot, not a history.

| Field | What it means | How to judge it |
|---|---|---|
| `memory.pressure` | macOS's own verdict on memory | `normal` is fine. `warning`: memory is tight, closing apps helps. `critical`: macOS is struggling, which makes the Mac slow. |
| `sampling.reasons` | Why Whole slowed or paused its sampling | `thermalSerious` or `thermalCritical`: macOS reports the Mac is hot and slows itself down to cool off. `lowPowerMode`: Low Power Mode is on, which caps speed. `systemSleep`, `displaySleep`, `screenLocked`, `sessionInactive`: only why CPU sampling paused, not about health. Skip a reason not listed here. |
| `sampling.state` | Whether Whole's clock is taking CPU samples | `running` or `slowed`: it is. `paused`: it isn't, so the CPU reading is from before the pause: say "last sampled before the pause". A pause affects only CPU, never memory, temperature or disk. |
| `temperatures.hottestCelsius` | The hotter of the CPU and GPU averages, °C | Report the number. Don't call it high or dangerous from the number alone: whether it's too hot is macOS's call, shown by the `thermal…` reasons above. |
| `cpu.usagePercent` | All cores together, 0–100, the latest sample, taken at `cpu.sampledAt` | A single moment. If it may be old (sampling paused), give the time it was taken from `sampledAt`, not how long ago: you may not know the current time. While paused, don't base the verdict on CPU. A high value says the Mac is busy, not which app is responsible. `null` right after Whole starts: run the command again once, a few seconds later. |
| `disk.availableBytes` | Space certainly free on the startup disk | Convert to GB as Finder does (÷ 1,000,000,000). macOS may free more on its own (purgeable space), so this is the safe lower bound. `disk.totalBytes` is the volume size when present and non-null; without it, don't call free space a percentage. Use the `disk-low` finding for Whole's verdict. |
| `permissions.fullDiskAccess` | Whether Whole has Full Disk Access: `granted`, `denied`, or `partial` (some protected folders readable, listed in `permissions.protectedRoots`) | Not a health reading. Explain a `full-disk-access` finding when present; otherwise mention it only if the user asks about Whole's setup; for `partial`, name the folders whose `access` is `denied`. |
| `app.launchAtLogin` | Whether Whole starts at login | Mention only `requiresApproval`: the user can turn it on in System Settings › General › Login Items & Extensions. |

**`ok: false`:** the problem is in `error`: a stable `code`, a `message` and maybe a `hint`.

- `ipc-permission-denied`: Whole reports it wasn't allowed to reach its socket. Run the same command again outside
  the sandbox, through your normal permission request. If you can't, say the check couldn't run here and ask the user
  to run `whole status` in their own terminal. Don't try workarounds.
- `app-launch-failed`: macOS couldn't start Whole. If your commands run in a sandbox, handle it like
  `ipc-permission-denied`. Otherwise pass on the hint (open Whole once from Finder).
- `usage`: you mistyped the command. Run it as written in this file.
- Any other code: tell the user what went wrong in a sentence, with the hint if there is one. Retry once only for
  `timeout`.

When Whole errors or seems misconfigured, run `whole doctor --json` and relay its fixes.

Name a cause only from a reply you got. If you got no reply from `whole` at all (the command didn't run, or your
permission request was declined), don't name a cause; say: "I couldn't get a reading from Whole in this session. Run
`whole status` in Terminal to see it." Never give readings you didn't get.

## Answer

1. Open the text with a one-line verdict that answers the user's question, for example "Your Mac looks fine right now" or
   "Your Mac is short on memory, which explains the slowness".
2. Back it with the picture (**Draw the answer**). Without one, with the readings that matter in plain words, rounded:
   "CPU 12%", "34 GB free", "58 °C". Skip the rest.
3. If something needs action, give one concrete step the user can take.

The status snapshot is one moment, not a history. Use the disk overview below to see what fills the disk. Don't
invent a cause, and don't paste the raw JSON.

## Disk space

For the size of one named folder ("how big is my Downloads folder?"), skip the overview: run
`whole disk analyze <folder> --json` directly and read it as described at the end of this section.

For "what's filling my disk", "why is my disk full", "what's taking up space", or "what's big", run this first:

```sh
whole disk --json
```

This reads the app's last finished scan without scanning again or loading its tree. Use the same PATH fallback and
check `schema`, `ok` and errors as above, substituting `disk` for `status` in the command. No reply means the check
didn't run; give no disk diagnosis.

- `data.last` is the saved overview, or `null` when none is available. `data.state` is `available`, `none`, or
  `legacy`, an older saved format without an overview. Treat unfamiliar states as unknown.
- Say how old the scan is. Compare `last.finishedAt` with **`data.sampledAt` from this reply**, never an assumed
  current time. `last.scannedAt` is its start. These are saved figures, including `last.volume`, not live readings.
- `data.scanning: true` means the app is scanning now. The overview still describes the previous finished scan;
  suggest waiting for the app's scan before starting another.
- Explain the largest `last.categories` in plain words and round decimal GB: Apps includes apps' data and caches;
  Documents includes Desktop, Downloads and cloud drives; Media covers pictures, movies and music; Developer covers
  tools, environments and package caches; System covers macOS and remaining Library data; Other is the rest.
  These are aggregate allocated sizes, not estimates of space safe to delete. Skip categories that didn't come back.
- `last.largest` lists folder paths and their allocated sizes: a short selection (the app's top few), not a complete
  accounting. A protected folder such as Documents appears only as its total, never its contents. Never infer that a
  missing folder is empty. `complete: false` means a lower bound; zero with that flag means size unknown.
- `last.summary` says what couldn't be read, and what's iCloud-only. iCloud-only bytes aren't allocated locally.
  `hiddenBytes` is used space the scan didn't find, such as snapshots, other volumes and unreadable folders.
  `last.volume.availableBytes` was certainly free at scan time; `purgeableBytes` is only macOS's estimate.
  `null` means unknown. Don't call all hidden space junk or promise purgeable space will return.

If the scan is more than a day old, missing, or the user wants fresh numbers, or says they freed or added a lot of
space since, offer a fresh scan. For a fresh whole-disk overview, the user can press Rescan in Whole's Disk section;
the CLI scans the home folder or one folder. A whole-home scan can take minutes.
Ask before starting one unless the user already asked for that long scan. A folder scan is the narrower option:

```sh
whole disk analyze ~/Library --json
whole disk analyze --json
```

The second scans the whole home folder. These filtered CLI scans do not replace the app's saved overview.
For their reply, read `data.root`, its `children`, `allocatedBytes` and `categories`; protected roots show a single
aggregate and no contents. `complete: false` is incomplete, and `unreadable: true` means its size is unknown, never
zero. `data.scannedAt` is when it started; `data.durationMs` says how long it took. Counts mean the same as above;
`data.volume` (`totalBytes`, `usedBytes`, `hiddenBytes`) appears only for a volume's root, such as `/`. Report
errors as above and don't retry a long scan automatically.

Draw the result (**Draw the answer**). The user can inspect the scan in Whole’s Disk section. For cleanup
recommendations or a Safe cleanup request, use the `whole-clean` skill.

## Slow, hot or out of memory: which apps

When the user asks why the Mac is slow, hot or loud, or what uses the memory, CPU or GPU, run `whole status --json`
first, then the list for the resource that matters (memory when `memory.pressure` isn't `normal`, CPU when the Mac is
busy or hot; ask for one more only if it helps the answer):

```sh
whole sys consumers --resource memory --json
whole sys consumers --resource cpu --json
whole sys consumers --resource gpu --json
```

`data.consumers` is up to six apps or processes, largest first, read now. Draw them (**Draw the answer**), or without a
picture name the top ones plainly with their value rounded ("Chrome, 2.1 GB of memory, across 14 processes"; memory's GB
is 1024³ bytes, as in Activity Monitor). CPU above 100% means more than one core. Memory pressure matters more than
free memory: macOS fills free memory with caches on purpose. For GPU (`approximate: true`), say the figures are approximate. A process (`kind: "process"`) is often part of
macOS (indexing, backups, updates): say what it probably is only if you know, and that it usually settles on its own. On
`ok: false`, handle `error` as above.

### Quitting an app

Only when quitting would help and the row's `quittable` is `true`. Never for a row that isn't, never for macOS's own
processes, Finder or Whole, and never a force quit: there is no other way, and don't look for one.

1. Make a plan, which changes nothing: `whole sys quit plan --app <bundleId> --json`.
2. Check the plan names the row you chose: `data.app.bundleId`, `data.app.name` and `data.app.pid` match the row's
   `bundleId`, `name` and `pid`. If any differs, don't ask about it: list the apps again and start over.
3. Ask the user in the chat about that plan, built from `data.app` and `data.observed`, not the row: its name, what it
   was seen using, and that it may ask to save open work first, for example: "Quit Google Chrome (2.1 GB of memory)?
   It may ask you to save first." Then stop and wait for the answer.
4. Only after the user explicitly says yes to that app in the chat, apply exactly that plan:
   `whole sys quit apply <data.planId> --json`. Never another plan id, and never a plan made after the question (a new
   plan needs a new question, except for an app the user agreed to quit in a cleanup, see `whole-clean`). Anything else (no answer, a question, "maybe", a yes to another app): don't apply. A
   plan lasts five minutes; if it expired, make a new one and ask again.
5. Report `data.outcome` as it is: `terminated` (it quit), `stillRunning` (asked; it's still open, maybe asking to
   save: tell the user to look at it), `requestSent` (asked; Whole couldn't tell what happened), `targetChanged`,
   `expired`, `cancelled` or `refused` (nothing was sent; say so and why). An outcome not listed here: say Whole
   couldn't tell what happened, never that the app quit.

Errors: `app-not-running` (it's not running any more), `app-not-quittable` (Whole won't quit it: tell the user to quit
it themselves), `plan-not-found` (make a new plan and ask again), `quit-busy` (wait a few seconds, apply the same plan
once more).

## Before you send the answer

Have you run the script and shown the picture the way it said (**Draw the answer**)? If not, do that first.
