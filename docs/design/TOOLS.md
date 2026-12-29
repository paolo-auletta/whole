# Network, Keep Awake and Quick Clean

[Whole design system](README.md)

## Network popover

The popover's second section (`NetworkPanelView`), under the same header, read top to bottom (the mockups the
maintainer agreed to were the speed test's finished and running states, and option A for the charts' drawer):

- **The speed test**, in the gauges' row (the same height and place as the Monitor's gauges). One gauge for both
  directions, as speedtest.net's: the test measures the **download, then the upload** (`networkQuality -s -M 15`,
  about 15 s, `SpeedTestProgress.Phase`: `starting`, `download`, `upload`; the upload phase starts when the uplink
  first moves, and a test never goes back a phase).
  - **The gauge** (`SpeedGauge`) in the CPU gauge's place and size (the first third of the row, the same ring, ticks
    and paddings) shows **only the phase that runs**: live while it runs, the phase under the ring (`Download`, then
    `Upload`, in the label style, secondary). Its ticks are the phase's chart hue **brightening along the arc**
    (`GaugeTicks(ramp: .download)`, `WholeColors.downloadSpeed(at:)`, then `.upload`, `uploadSpeed`), never the
    load and heat stops, whose red end means trouble. The scale is **speedtest.net's**: the marks 0, 5, 10, 50, 100,
    250, 500, 750 Mbps and 1 Gbps equally spaced along the arc, linear between two marks, clamped at a gigabit
    (`NetworkFormat.gaugeShare`, `gaugeStops`: 75 Mbps lights 3.5 of the 8 steps); any rate above zero lights at
    least one tick. The number in the value style (`350`, `27.6`, `1.25`), rolling as it changes; its unit (`Mbps`,
    `Gbps`) in the arc's open bottom, mono caption, secondary, where the CPU's temperature goes. **Between the phases
    the ticks ease back down and climb again** (`liveAnimation`; at once under Reduce Motion), and at the end of a
    test they go out, in the last phase's hue. **At rest** (no test running) the gauge is an
    unlit ring with a quiet gauge symbol inside (`gauge.with.needle`, secondary, as Awake's resting cup), `Start` in the
    title style under the pointer (as Awake's gauge says), and `Speed test` under it, and **a click on it starts a
    test**, as speedtest.net's GO: the whole card is a `.still` button with the Monitor gauges' hover and press
    (`HighlightFill` in the card's shape), VoiceOver's "Test speed". ⌘R stays Test speed's, on the test line. The
    results are in their rows, never twice. When a test starts the symbol fades out as the live gauge takes over; when it
    ends the ticks go out and it fades back in (`WholeMotion.swap`, at once under Reduce Motion). While a test
    runs, or a stopped one's process exits, it's a display: no hover, no press.
  - **Beside it**, in the other two thirds, three name-and-value rows (`RowHeader`, 6 pt apart), each phase's
    figure in its own place: **Download** (`350 Mbps`), **Upload** (`196 Mbps`) and **Latency** (the idle round trip,
    `26 ms`; its tip: "The delay with the network idle."). Before any test each is `—`. While a test runs, a figure
    it hasn't measured yet is a still `—` in secondary (`RowHeader.Stat.measuring`): the download's figure lands in
    its row when the upload starts (the download's final, as `networkQuality` keeps it), the upload and the latency
    come with the result. Never `PendingDots`: nothing in the section moves on its own through a test; the figures
    change only with its progress. There's no responsiveness: `networkQuality -s` doesn't report it, and an RPM
    figure read as jargon.
  - **The last row**, level with the gauge's label as Awake's action line is (the figures center in the room above it), is set as a footer's line (`PanelFooter`), so it reads like the popover's
    other action lines: on the left, the test's age in Rounded label (`WholeType.label` with `.monospacedDigit()`),
    secondary (`2 min ago`; worked out when the section shows and when a test ends, never by a timer; its tip says it
    absolutely, `Tested at 14:32 in 16 s`), or its state (`Not tested`, `Starting…`, `Downloading…`, `Uploading…`,
    `Stopping…`, `Stopped`, or `Failed` in `WholeColors.errorText`, the last with a tip). On the right, **Test speed
    ⌘ R**, a plain `ShortcutButton` with only its hover highlight, exactly as **Open Whole ⌘ ↩**, its keycaps ending
    where the footer's do; while a test runs, **Stop ⌘ .** in its place (disabled with `shortcutEnabled: false` while a
    stopped test's process exits, with ⌘R doing nothing then either: the action and its shortcut never disagree). Using
    ⌘. for Stop leaves esc dedicated to closing an open chart drawer (or the popover when no drawer is open). Both ⌘R
    and Disk's ⌘D work globally from any popover tab, switching to the owning tab and starting immediately. It isn't in
    the footer itself: the status, Test speed and Open Whole don't fit the panel's 340 pt on one line (`Downloading…`
    with both actions needs about 395 pt).
  - **A failed, stopped or refused test keeps the previous figures.** The status tip and accessibility hint
    give the age of those figures. Offline, timeout, missing result, busy, cooldown and stopping states have distinct labels. A test is stopped at its deadline (25 s, `NetworkQualityTool.deadline`: its 15 s and room to write its
    report) and fails. Its process is then killed; one that outlives SIGKILL (rare: stuck in the kernel) still holds
    the test's slot until it's reaped (`Snapshot.finishing`; `whole net` says `finishing`). It never has a result, so
    the line says `Ending…`, its tip adds "Its process is still exiting: a new test starts once it’s gone.", and Test
    speed stays: a new test waits for that process (`Starting…`).
  - A test never runs on its own: only Test speed (or `whole net speedtest`) starts one.
- **The detail** under the speed test is switched as the Monitor's gauge drawer is: the shared `DetailHeader`, what it
  shows on the left (the time basis, or `Using the most network` with its tip) and the **Trend | Apps** segmented
  control on the right, on the content edge. Esc goes back to Trend. The two cross-fade in place under the still
  header (`WholeMotion.drawer`) while the panel's frame follows the new height. The charts are no longer buttons:
  an earlier version opened a direction's apps from a click on its chart, with a hover fill, a selected fill and a
  `Apps ›` disclosure on the title, which read as a second, different way to open a detail (rejected, §11).
- **Trend** (`NetworkCharts`): download, then upload, over the last three minutes, the trend's charts (§4, §7) on one
  time axis with the crosshair, each in its direction's hue: download the load blue (`WholeColors.download`), upload a
  violet beside it (`WholeColors.upload`). Each rate sits above its plot, marked `avg` at rest. Hovering over either
  plot shows both rates at that instant and the age of the sample under the crosshair in the time footer. The scale runs from zero to a round 1, 2 or 5 step over the peak, at least 1 Mbps, so a quiet line stays
  low. They're read on the clock with the popover closed (cheap counters), so they open with their history, and every
  second while the section shows. They appear whole with their section: no build-in. A display: no hover, press or
  selected fill; only the crosshair follows the pointer.
- **Apps** (`NetworkAppsList`): the five apps moving the most data **both ways together**, busiest first, as compact
  `SizeRow`s on the popover's list columns (`PanelGrid`): the app's Finder icon, its name, its share of the busiest as
  `ShareSegments` split into its download (blue) and upload (violet) in proportion, as the charts are colored, and
  its total rate in mono on the content edge; the row's one tip gives its full name over each way's own rate (`↓ 2.1 Mbps   ↑ 40 Kbps`). Rows
  show, they don't open: no hover, no chevron slot. The five rows' place is held from the start
  (`NetworkAppsSensor.limit`): `PendingDots` until the second read, `No network activity measured` with none seen
  (`nettop` counts open sockets, so one that opened and closed between two reads isn't seen), `Couldn’t read the
  apps using the network` in `errorText` when `nettop` can't be read. The apps are read only while Apps shows
  (`onApps`, `MonitorState.beginApps()` ranking by the total), each showing a session of its own.
- **The footer** is the Monitor's: Settings, Quick Capture and **Open Whole ⌘ ↩**.
- **Debug:** `-WholeDebugPanel dark -WholeDebugPanelSection network` opens the panel on it, with
  `-WholeDebugNetworkApps YES` its apps shown. Without the lock (next to a dev copy):
  `-WholeDebugPopoverSwitch dark -WholeDebugPanelSection network` shows it still in a real `MenuBarPanel`, read live
  (the harness's own reads, `GalleryClock`), with the same `-WholeDebugNetworkApps` (and `-WholeDebugPanelDrawer` for
  the Monitor's), and `-WholeDebugSpeedTest none|starting|running|uploading|stopping|stopped|failed|finishing|done`
  pinning the speed test's state (no real test runs behind it), or `simulate` playing a made-up test over and over
  (the gauge through both phases). `-WholeDebugSpeedGaugeHover YES` shows the gauge hovered.

## Keep awake (the Awake section)

Keep the Mac awake for a while, or until stopped: power assertions, and when asked, a helper that
keeps it awake with the lid closed. One `KeepAwakeCoordinator` for the app, shared with `whole awake`.

- **The first row** has the gauges' height, so the shared divider under it doesn't move between sections.
  - **The gauge** (`AwakeGauge`) in the CPU gauge's place and size: the same ring in the **awake ramp** (the orange
    brightening into the yellow along the arc, `WholeColors.awake`: a gold ring means awake and nothing else). Timed, it's lit to the share
    of the length left and empties as the time runs out; inside, the time left in the value style, rounded up so it
    never reads 0 (`1:24`, `42`, `40`), its unit in the arc's open bottom (`h`, `min`, `s`, mono caption, where the
    CPU's temperature goes) and the concrete end time under the ring. Until stopped: every tick lit, `∞`, and the start time. Off: unlit ticks
    and a resting cup (`cup.and.saucer`, secondary), `Off`. Clicking the resting gauge starts the selected duration. Its card highlights on hover and press, and the cup fades to Start on hover. The running gauge remains a display.
    **Starting and stopping are one motion** (`SweepTicks`): the ring sweeps on in gold behind a soft edge seven ticks
    wide (`WholeMotion.sweep`, 0.7 s) while the cup blurs into the time (`melt`, 0.35 s); a stop, or the time running
    out, winds the light back the way it came in 0.45 s and the cup returns. Either turns round midway. It redraws only when its text
    or a lit tick would change (`AwakeSchedule`, a `TimelineView` schedule: once a minute or less, every second in the
    last minute), only while the section shows; never off or until stopped.
  - **The lengths** (`ChoiceGrid`, 3 × 2 with 4 pt gutters): `15 min`, `30 min`, `1 h`, `2 h`, `∞` (until stopped) and `Custom` (which
    replaces the grid with an editor of the same height). The chosen preset uses the selected fill.
    Double-clicking a preset starts it immediately. Custom opens on one click.
    Center the editable duration over the orange marker. The ruler and the Back chevron share the cup's
    centerline, with Back directly above the Return keycap. Drag left to add time.
    The longer marks show quarter and half hours. Label whole hours, plus 30 min near the start.
    Click the duration to type minutes, `5h35` or `5:35`. Return commits the field and Escape cancels the edit.
    With the ruler focused, Left and Right step five minutes, Up and Down step one, as VoiceOver
    adjustment does. **Scrolling** (`AwakeRulerMotion`): the ruler follows the fingers point for point when slow, sideways
    as a drag or up and down, and further for its travel the faster and longer the swipe. It keeps the trackpad's
    momentum, or a released drag's speed, and slows straight onto a five-minute mark, never turning back. Touching it
    stops it, the ends give and spring back, and a Force Touch trackpad taps at the marks. Short marks fade at speed.
    Under Reduce Motion it follows the fingers and stops at once. A wheel moves a mark a notch; keys, VoiceOver and a typed length
    move it at once. The length is
    saved when the ruler rests. Back returns to presets with the selected duration. Start uses it immediately.
    Settings keeps separate hour and minute steppers for editing saved presets.
    While Keep awake runs on a timed length, the grid shows quick extension pills (`+15 min`, `+30 min`, `+1 h`) that
    add time without restarting assertions or the lid hold. These are the initial values. Tools → Keep Awake
    edits both grids in reading order. Four starting durations and three extensions accept one minute through
    one week. Each grid keeps its own order, rejects duplicates, and has its own Reset. Custom and ∞ can move.
    The editor mirrors the menu grid within a two-row Settings card. The plain tiles have no outline. Each tile covers a fixed recessed slot, revealed as the tile lifts and covered again as its replacement lands.
    The lifted tile tracks the pointer while its neighbors make room, then settles into the open slot.
    Changed groups show Reset between the description and grid. The grid keeps its trailing alignment. Drag to reorder within a group or use
    Move earlier and Move later from the context menu or VoiceOver. Suggested times and the picker change
    a draft until Save. Cancel and dismissal discard it. Editing a time never changes a running session.
  - **The action line** sits at least 10 pt below the choices. It shows `Keeping awake`, `Lid stay-awake on` when holding the lid, `No timer` for indefinite sessions, or `Sleeps as usual` (Rounded label, secondary; `Couldn’t start` in `WholeColors.errorText` if macOS refused), then **Start ↩**
    or **Stop ⌘ .**: a footer's `ShortcutButton`, no capsule. Not esc: it closes the panel, and Keep awake runs for
    hours, so a habit shouldn't stop it.
- **The lid row** (`SwitchRow`) has 10 pt above and below, with the icon, on the lists' 24 pt `IconTile`, and
  the switch on the content edges and 2 pt between the title and its caption. It shows `laptopcomputer`, **Stay awake with the lid closed**, and the system's small switch.
  In a build without the lid helper (the public download) it's off and disabled, and the line is `Not in this version of Whole yet.`
  Remembered; while Keep awake runs it holds or lets go at once. Its line says what happens now: `Closing the lid
  sleeps the Mac.`, `Closing the lid sleeps the Mac until started.` (off, with the preference remembered), `Lid hold on. Display idle sleep blocked.`, `Battery at or below
  10%: lid sleeps Mac.`, `Whole’s helper couldn’t be reached.`, or, when the helper needs allowing, `Allow Whole in
  Login Items.` with **Open Settings…** (`.inline`) on its own line under it.
- **The menu bar item** keeps the plain ring. While Keep awake runs, the default activity chip shows
  `cup.and.heat.waves` with the remaining time or `∞`, including with the popover open. Natural expiry shows `Done` until acknowledged. Stop
  removes the chip. See "Menu bar item" for the Appearance choices.
- **The footer** is the Monitor's.
- **Debug:** `-WholeDebugPanel dark -WholeDebugPanelSection awake`; pinned states (nothing held):
  `-WholeDebugAwake off|timed|forever|lid|approval|lowbattery`, in the full app or with `-WholeDebugPopoverSwitch
  dark -WholeDebugPanelSection awake`. Gallery **Popover** shows every state.

## Quick Clean in the popover

One line right under the disk's bar (`QuickCleanLine`), from the amount to the result, without opening the window.
Every step has the same place and height: what it's about on the left, its one action on the right. Its list is
in the disk's drawer (`QuickCleanList`), and the panel's frame opens it.

- **At rest:** the three largest apps' icons in a stack (`QuickCleanStack`), `410.1 MB in caches` and **Quick Clean**.
  The amount includes open apps' caches ("Open apps" below). The line stays visible with the drawer closed.
  With no cache rows, Disk stays closed and the line offers **Rescan Disk**.
- **The icons** sit on a 24 pt tile each, the footer's circles' size: a thin rim around the artwork, a faint fill and a
  hairline. The stack has the largest in front and each next one a little smaller with 11 pt showing on its right, and
  a 1.5 pt gap cut out around each. The rows have the same tile at the same size. A command-line tool has a terminal,
  and an app that's gone an empty tile.
- **With the disk open**, the apps behind the amount are listed under it, largest first, one row per app
  (`CleanContributor`: all its rules together), as compact `SizeRow`s. **Six rows at most**, with no scrolling or pages:
  the last then stands for all the others (`15 more`), and a click on it opens the Disk page's list, where all of
  them are.
- **Opening it is one move:** the stack folds behind its front icon and fades (0.07 s), the amount slides to the content
  edge ahead of the frame (`WholeMotion.drawerLead`), and the rows' icons fade in where they belong
  (`WholeMotion.iconFade`). Closing is the reverse. Tried: each icon travelling to its row; it was too much movement for
  something opened many times a day. Reduced motion keeps only the fades.
- **Quick Clean** makes a plan (a spinner beside **Cancel**; the amount stays), then the same rows get a tick each in
  place of their bars, all on, and a line under them laid out as a footer: `410.1 MB selected` and **Clean ⌘ ⌫**. The
  last row's tick is for all it stands for. With the disk closed, only this list opens; closing the disk over it keeps
  it and its ticks. Opening a gauge ends it. A double click on Quick Clean never also runs it.
- **The run** keeps the list, dimmed, until it ends. Then what it cleared goes, the panel closes up, and the line
  says the result with **Done**. When nothing is left, Done turns the same line into
  `Nothing to clean` and **Rescan Disk ⌘ D**.
- **Debug** defaults to a dry run. The button
  reads **Dry Run**. The result says `410.1 MB would be cleared` over `Dry run. No files were removed.`, or what was skipped; the
  disk's figures don't move. Only Debug with an explicit `-WholeDebugQuickClean demo` rehearses the real thing (`CleanRehearsal`): **Clean**, `410.1 MB
  cleaned`, and the amount, the disk's figure and its bar follow until the next scan. Nothing is removed there either.
- A plan expires after about 15 minutes: `This list is out of date`, **Check Again**.
- **Rescan** (⌘D) prepares a single-use measurement for a new Quick Clean preview for up to 15 minutes, including the time spent in the preview.
  It creates no session or live plan until Quick Clean opens. It reads the caches again with the disk, and drops a list made before it. Until the scan
  ends the line says `Checking caches…`, with no icons, rows or action: the last amount is the old disk's. The new
  one comes with the scan's result.
- Nothing to clear, an unknown amount and a failed check are said in words, never `0 B`. When a Safe rule couldn't finish,
  a warning under the rows says so, with **Permissions…** for missing access.
- In Release, **Clean** rechecks the selected Safe items, permanently deletes eligible caches and reports deleted
  and skipped counts. Estimated size removed is separate
  from the volume’s free-space change. Review items remain excluded.
- **Ask your agent** appears in the window only.
- Closing the popover ends a check or a list. A run goes on, and the next popover shows its result.
- The popover and the Disk page share one Quick Clean (`QuickCleanRun`): the same list, ticks and run, so with both open
  they're the same thing seen twice, and cleaning from either empties both. Each opens and closes on its own
  (`QuickCleanFlow`, `CleanPlaces` in WholeKit, tested): the list ends with the last of them, and one opened while the
  other picks or runs joins it. Tried: a list each, where cleaning in one left the other saying `Nothing to clean`.
- **Debug & Gallery:** `-WholeDebugQuickClean closed|loading|ready|waiting|expired|running|finished|empty|failed` with
  `-WholeDebugPanel dark -WholeDebugDiskScan disk` pins a step, and its buttons move between them. Gallery **Popover**
  shows every step, and every summary state with the disk open. `-WholeDebugQuickClean demo` plays all of it over 20
  made-up apps (`demo2`, `demo6`: that many), which come back each time the popover closes. Both pin the Disk page too.
  The demo's Discord, Figma and Safari are open. It never asks the real apps: they pretend to quit, and Discord shows a made-up
  unsaved-changes alert first, so staying open can be tried.

## Open apps

An open app's caches are in the same list and amount as the others, ticked, with a small **Open** after the name while
choosing. On the Disk page the column says `Open. Cleaning asks it to quit first.` Tried: a `Ready to clean` and an `Available
after quitting` section, which made people sort out what Whole can ask for itself.

- **Clean** with an open app picked first shows macOS's own alert on that window (`OpenAppsAlert`): `Quit 3 apps to clean
  their caches?`, every app's name, and **Quit & Clean**, **Skip Open Apps** (left out when nothing else is picked) and
  **Cancel**, which goes back to the list with its ticks. Nothing is asked to quit before that answer. macOS makes Whole
  the active app for the alert: the popover stays open under it, and the app it opened over is active again once it closes.
- **Waiting:** each app gets one normal quit request and can show its own dialog. The line and the window's bar say
  `Waiting for Figma to quit…` (or how many) with **Skip**, which stops waiting. An app still named there when Skip is
  hit counts as skipped and keeps its caches, even if it quits a moment later (or its helpers were still
  closing); the apps already gone are cleaned. Whole waits a minute at most, never asks twice and never force quits.
- **Then** Whole checks the caches again and cleans what was picked and is free now. The rest is kept, and the result says so:
  `Kept the caches for Discord.` It doesn't say why, since the app may have stayed open or the wait was skipped.
- **Dry Run** quits nothing and shows no alert: `Discord is open. Cleaning would ask it to quit first.`
- An app Whole may not ask (two copies running, or one the quit rules protect) counts as one that stayed open.

## Quick Clean on the Disk page

The same feature as in the popover, in place on the window's **Disk page**: the right piece of the window's bar
(`PageBar`, "Window bar" in §10) with the disk's bar and the list above it (`DiskPageBar`, `DiskCleanList`). No
page, tab, sheet or shortcut of its own. Nothing about the disk is said twice.

- **At rest** the piece is one button: the icons, **Quick Clean** and `7.2 GB`. With nothing to clean, or while the disk
  is scanned, there's no piece. A check, a missing amount and a failed one are said there in words.
- **Checking** happens in the button: after 0.15 s (`WholeMotion.barWait`) a spinner takes the amount's place, at its
  width, and esc cancels. The bar grows only once, when the list is ready. (A `Checking caches…` step that filled the bar
  for half a second changed its content twice.)
- **Choosing:** the button grows across the bar and the pages fold into a back arrow, which is Cancel (esc). It holds
  what's picked (`CacheMeter`: a bar of it as tall as the button, with the same 5 pt segments, from the piece's round end, whose
  curve its first ticks follow with their own round tips (`SegmentBar.leadingRadius`), one shade of the load blue an app, in the list's order,
  what isn't ticked in the track's gray) and **Clean ⌘ ⌫** where the eye already is. `7.2 GB selected` is over the bar's
  end, beside the button: the ticks fade out over the 110 pt before it, easing at both ends, and none is behind the words
  (faint ones there were tried, and made them harder to read). Pointing at an app there, the words fade away and the
  whole bar is there: the tip says the app's size, and a lit tick through a word looks like a mistake. They're back as the pointer
  leaves. The bar grows under the pointer that pressed **Quick Clean**, so it doesn't answer it until it has
  (`WholeMotion.barGrowth`). From the list they stay, to be watched while ticking. The amount keeps the whole's unit and width (`DiskFormat.steady`: 7.2, 0.9,
  0.0 GB), so nothing moves as it changes. Tried: a 16 pt bar far from a bare figure, which floated in the middle; a
  24 pt one after the amount; a block an app, with and without icons; the whole piece as the fill; ticks that
  blur under the words (a box of blue). Above it nothing moves:
  - the disk's headline and bar (28 pt tall in the window) stay, with the space to clean lit at the end of what's used and the rest muted
    (`DiskSection.cleanable`, at least one segment), so how much it is of the disk is there to see;
  - the apps take the folders' place, all ticked, under `Clean app caches` where the folder's name was, with its Back.
- The new window shows **Apps with caches** and the live selection count, e.g. **12 of 21 selected**.
  Both numbers count the individual apps before small ones are grouped.
- **All of them are listed**, largest first, with no pages. Only those under 1 MB share one last row, `3 small ones`
  (`CleanContributor.foldingSmall`: two or more, never an unknown size), and pointing at it names them. Rules that
  couldn't be checked in full follow, with why.
- **The column beside the list** says what the app last pointed at holds: its parts by size, or when its caches last
  changed. It stays when the pointer leaves, as a selected
  folder does. There are no item paths.
- **The bar and the list are one thing** (`CleanFocus`): pointing at a row lights its part of the bar and dims the
  others, and pointing at the bar lights the row and names the part (`PartTip`).
- **Ticking:** a press ticks a row, and dragging over more gives them all what the first one got; going back gives a row
  what it had (`PickSweep`, `SweepSelection`, tested). The same in the popover, where a drag can end on the last row but
  not start on it. ↑ ↓ move, Space ticks. A row left out fades and its icon loses its color (`IconTile.on`), which no
  icon does on its own.
- The header keeps Rescan and hides the view switch while picking. Rescan drops the list and is disabled during cleaning.
- **The run** dims the list. In live Quick Clean the bar drains from the right as the engine reports deleted bytes
  (`WholeMotion.cleanProgress`). Whole refreshes free space and the cache summary, the folders come back, the pages unfold, and the piece says
  `✓ 7.2 GB cleaned` for 2.6 s before it goes (`WholeMotion.barResult`, counted only while the window can be seen).
  A check that finds nothing says `Nothing to clean` the same way and goes too.
  A result with something to read (a dry run, an item that was skipped, an expired list, a failure) keeps the
  whole bar until it's answered: **Done**, **Check Again** or **Try Again**.
- **The change is one hand-off** (`WholeMotion.handoff`): the old list goes in 0.1 s and the new one comes right
  behind it, while the disk's bar only changes colors. Tried: the caches' headline and bar in the disk's place, which hid
  how full the disk is and left the window's bar mostly empty.
- **Leaving the page** ends a check or a list. Minimizing or covering the window keeps the list. A folder opened from
  the popover's drawer closes it. A rescan drops a list made before it.
- **Ask your agent** is a primary button on Disk, Agents and Tools. Agents and Tools copy the Mac health prompt. On Disk it
  copies a plain-text prompt to use the `whole-clean` skill: look first, offer a numbered list, then clean what the user says
  yes to. With **Full access** (Agents or Settings) it cleans straight away. The prompt contains no paths, item names or scan data. Its face and what it says are in "The agent's face" (§8).
- **No amount, in words:** never a `0 B` or a lone `—`. A missing permission adds **Permissions…**, which opens Whole's
  Settings and never prompts macOS; the page leaves it out while its own Full Disk Access banner is shown. Skipped
  rules are in the amount's tip only. Only static catalog names, never private
  labels or paths.
- **Shared passive viewer lifecycle:** `CleanSummaryController` (wrapped by `CleanSummaryModel`) tracks active
  `CleanSummaryViewer` instances across both `.popover` (the Monitor section's appear/disappear plus immediate
  `clean.close(.popover)` in `popoverClosed()` before fade-out) and `.window` (`MainWindowController`, open only while
  `section == .disk` and `window.occlusionState.contains(.visible)`, updated on section, occlusion, key, and close
  changes). Opening a viewer loads the remembered preset's (`CleanPresetSetting`, never modified by viewing) last
  summary immediately. A fresh summary (< 15 min) is reused unless Disk needs to rebuild missing folder totals
  for a positive estimate. Missing or stale data triggers a passive refresh through
  `CleanPlanService.refreshSummary` (without taking a live plan slot, creating a session, writing to `OperationsLog`, or
  requesting permissions). One refresh serves both surfaces; closing one keeps the other's refresh running; closing the
  last visible surface cancels any in-flight refresh and keeps the previous summary. Each viewer carries a unique ID so
  a fading-out popover's late `onDisappear` never cancels a newly opened popover's refresh. A failed check is not
  retried merely by bringing an already-visible window forward, only when shown anew.
- **Debug & Gallery:** `-WholeDebugClean fresh|skipped|unknown|stale|checking|missing|permission|partial|failed|empty|fixture`
  pins the summary in both places (or exercises `CleanPlanFixture`, a made-up home, with `fixture`), and
  `-WholeDebugQuickClean` the step. Gallery **Window** shows the page at each step.
