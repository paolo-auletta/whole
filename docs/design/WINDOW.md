# Window and settings

[Whole design system](README.md)

## 10. Window

The window is for heavy tasks (VISION "Menu bar first"): the disk analyzer first, then Agents, Tools and Settings. Press ⌘, to open Settings.

- **Layout:** one page at a time, with the window's bar floating at the bottom (A in the navigation round; below).
  **1140 × 760 pt, capped to the display's visible frame:** it can't be resized, zoomed or go full screen. It's a
  utility: there's nothing to fill a larger window with, and the title, a short list and the bar drift apart. On smaller
  displays it shrinks to fit the screen's `visibleFrame` (above the Dock and below the menu bar, via
  `WindowGrid.fittedFrame`), and regains 1140 × 760 pt when opened on or moved to a display where it fits. Its place is
  remembered; a frame saved at another size is fitted on open, keeping its top-left corner when possible, and refitted
  when the display or screen parameters change. Every page scrolls inside the fitted height (including Disk's list and
  detail column). On macOS 27 a window with a transparent
  title bar jumps by about the new display's origin when a drag crosses displays; `WindowDragAnchor` puts it back
  under the pointer at the point it was pressed, kept below the menu bar of the pointer's display. Each press takes
  a fresh grab.
- **Window grid** (`WindowGrid`, WholeKit, tested) centers each page’s title, content and bottom bar in one 720 pt
  column, leaving at least 28 pt on each side. Disk leaves 20 pt between the list and its 260 pt detail column.
- **Wrapping notices:** `Banner` groups its text block geometry and clears the animation transaction on each text
  view, so a changed width reflows its lines immediately while the block moves with the notice. The banner and page stay visible.
  Never fade a page or group to conceal text reflow. `SettingsCard` fills its column, as the Appearance cards do.
- **Window bar** (`WindowBar`, `PageBar`): two floating glass pieces at the window's bottom, on the column's edges, 44 pt
  tall and 24 pt from the bottom. The left one is **where you are**: Disk, Agents, Tools, Settings (also ⌘,), with the
  selected fill sliding to the one pressed. The right one is **what this page can do**: on Disk, Quick Clean (§4);
  nothing on the others, whose actions sit beside what they act on. Four or five pages at most.
  - **A task takes the bar.** The right piece grows from its own edge and the left one folds to a back arrow (Cancel,
    esc), so a task and the way out of it are always in the same two places and you can't wander off halfway. When it
    ends both go back. Each piece uncovers what it holds (`WindowBarPiece`): nothing inside is squeezed. Only a change
    of step animates.
  - **What scrolls fades out as it gets to it** (`fadesUnderWindowBar()`, on the lists, detail column and scrolling pages) and can be scrolled
    clear of it (`barClearance`, 80 pt), gone before it would show between the bar's pieces. A chart ends above it. Toasts sit above it.
  - **Pill insets** (`PillInsets`, WholeKit, tested; `PillSymbol`), after [Diego Haz's "You have been styling pill buttons
    wrong"](https://x.com/diegohaz/status/2126399656791822658): both ends of a round button have to *look* the same,
    whatever they hold. Text gets the padding and half of what the round end cuts off it; an icon is 2 pt closer, as
    it's taller. A symbol is a step larger than its text (15 pt by 13), all at one size, with what's over and under it
    as its gap to the text, 9 pt at most. Every capsule, the bar's items and `SegmentedControl` use it. Tried: an icon as close to the end
    as to the top, which left Quick Clean 10 pt on its left and 18 on its right; and symbols fitted to one box, which
    made the wide ones tiny.
  - View lists the pages too, with a check on the current one: ⌘1 to ⌘4, in the bar's order.
- **Title bar:** transparent, over an empty unified toolbar so it's taller (66 pt on macOS 27) and the traffic lights
  sit in its middle. The title is hidden (it still names the window in the Window menu and Mission Control). The
  title bar band stays empty apart from the traffic lights. Under it, each page draws its header
  (`WindowSectionHeader`, or `WindowScrollPage` for pages that scroll): the page's title in the page-title style
  (22 pt semibold at regular, scaled) 8 pt below the title bar band (`pageTitleTop`), its status under it (caption,
  secondary: `Scanned at 14:32`, `Scanning…`; a line's room even without one, so every page starts at the same height),
  and any page actions (view switch, Rescan, Stop) on the right of the same row, vertically centered on the title and
  status block, then a section gap before the page. No symbol (the bar names the page with it); title and actions
  sit on the column's two edges at every size. (Putting the title or actions on the traffic lights' row was tried
  and rejected, §11.)
- **Pages that scroll** (`WindowScrollPage`: Agents, Tools, Settings), as System Settings' and Music's: the page's
  title (`WindowPageTitle`) scrolls with its content in the column, and the scroll view runs up under the
  title bar, where what scrolls past **fades out** (clear through the traffic lights' row, `scrollEdgeClear` 45 % of
  the band, then a soft ramp to the band's bottom), the soft edge macOS draws under a toolbar, instead of being cut
  off at a line under a fixed title. The traffic lights stay over it. It's centered
  as one unit (`geometryGroup`): left to animate per view, its texts re-wrapped and trailed their cards. Disk keeps a fixed
  header (`WindowSectionHeader`): its list scrolls in place under it.
- **Settings** (`SettingsSection`): one column of groups (`SettingsGroup`), the same
  at every width. Each group is a title
  (`groupTitle`, 15 pt semibold, scaled) 12 pt over its content, 32 pt between groups (`SettingsGrid`):
  - **Appearance** comes first, then **Menu Bar**, then **Permissions** (Full Disk Access, Screen Recording, Your Agent and Open at Login).
  - **Appearance**: cards (`AppearanceCard`), each with its title inside in the label
    style (secondary) over its choices, 16 pt in from the card's sides (room for the rings), 9 pt between a tile and
    its name, as System Settings lays its own out: **Color Scheme** across the
    column, then **Corners** and **Surface** side by side. A choice (`AppearanceTile`) is a tile sharing its card's width
    with the others, one height in every card (92 pt, scaled with the window), in the card's corners, no border: a
    small picture centered on a blue wallpaper in the manner of macOS's own (`AppearanceWallpaper`: royal blue with broad
    curved bands of sky, deep and pale blue, a step deeper in dark), its name under it. The chosen tile has the
    system's choice ring, 3 pt wide and 2.5 pt out, concentric with the tile (`WholeColors.choiceRing`, the accent
    color: the one place Whole uses it, as System Settings rings its appearance choices), and its name primary and
    semibold (a choice's name is the one label that takes a heavier weight when chosen, as System Settings sets it);
    the others' names regular and secondary; under the pointer a hairline ring.
    - **Color Scheme**: System, Light, Dark (`AppearanceMode`, `WholeAppearanceMode` in the defaults; sets
      `NSApp.appearance` at launch and on change, nil for System). A small window (`MiniWindow`: the traffic lights
      over a wide panel and two below), System's split on a leaning diagonal.
    - **Corners** (Squircle, Geometric): a small card with a title, a line and a button (`MiniCard`), the card in the
      panel's corners and the button in a control's, at 70 / 45 % of the real radii.
    - **Surface** (Liquid Glass, Classic; `SurfaceStyle`, `WholeSurfaceStyle`): one disc drawn by the app's own
      surface (`wholeSurface(.panel, in:)`): real Liquid Glass bending the wallpaper, or Classic's solid fill.
  - **Menu Bar** pairs an example desktop with **Activity Position** (Right, Left or Hidden),
    **Activity Style** (Both, Icon or Value) and **Tools**. Hidden remembers the style and disables its control.
    The picture uses the status item's own template images, the selected appearance, tabs and Quick Capture
    visibility. A sample disk scan and timer illustrate activities. The Monitor gauges, disk categories and
    cache amount are examples. Only onboarding and the real popover use live readings.
    The ring moves while the labels trade places and neighboring extras stay fixed. Reduce Motion switches
    immediately. `PanelPlacement` aligns the panel content with the ring until the screen edge limits it.
    Only the assembled panel casts a shadow. The picture ignores clicks.
  - **Permissions** uses one card (`SettingsCard`) whose rows are split by hairlines inset to
    the rows' text; inside it a `SettingRow` drops its box and symbol (the group's title says what it's about): its
    name in the title style over a caption line, its control on the right, 16 pt in (`windowCardInset`, as the
    appearance cards) and 12 pt above and below (scaled).
  - **Agent access** (`AgentAccessRow`, `AgentAccess`), in Permissions and Agents: **Supervised** (`lock`, the default) or **Full
    access** (`lock.open`), set once. It picks the cleanup prompt that Disk and Agents copy, and the row's caption says what
    the agent will do. Choosing Full access opens `FullAccessDialog`, laid out as Apple's guidelines have an alert: a question,
    one short message, **Don't ask again**, then **Cancel** and a red **Give Access**, equally wide. No button is the default,
    so Return doesn't give it. The choice slides over as the dialog opens and back on Cancel. Tried: a choice at each copy,
    which had to be understood every time; and macOS's own alert, whose symbol is too big for its title and can't be set.
  - The version in Mono, secondary, last.
- **New window.** Tools and Settings open as searchable cards. Use the breadcrumb to return.
  Disk, Tools and Settings share a search field. Opening it reveals the available categories,
  tool states or settings sections. Picking a filter folds away the choices and places
  the filter before the query in the same type, with a quiet fill. On hover its marker becomes a remove
  button. Taking a filter or letting go of it switches everything in one frame, with no fade or slide.
  Clicking a part of the disk bar picks its filter and leaves an open search open. The filter acts as the
  word before the search. With the caret at the start, a fresh ⌫ removes just the filter. Holding ⌫ or
  pressing ⌘⌫ clears only text. Return leaves the live query in place without selecting it. The chip’s
  × keeps the words and shows the choices again. Close Search clears both. Words match in any order, ignoring
  case and accents. Longer terms also match compact abbreviations and adjacent transpositions.
  On and Off follow the tool switches. Hiding a tab leaves a running test or timer and its Stop action available.
  Speed Test and Keep Awake use Quick Capture’s three-step guide layout. Each menu bar switch shares
  a card with the matching agent prompt and Copy button from Agents. Start tests and timers in the popover.
  Speed Test shows the empty Start dial, then a blue download dial and a purple upload dial beside
  their plots. On open, Start presses and each trace draws once, download before upload. The
  Awake guide presses the first Add Time preset and adds its duration to the remaining 45 minutes.
  Both guides use illustrative data and skip playback when disabled or motion is reduced. Live charts show the average until hover selects a reading. Keep Awake uses the timer dial
  over a sunset, dusk and night landscape. Its preset editor sits below the switch and prompt.
- **The disk bar's parts:** the header names the one under the pointer with the same chip and its size, on the Disk page and
  while cleaning (`● Apps  57.1 GB used`, `● To clean  861.6 MB`). The rest of the bar stays at `WholeOpacity.unpicked`;
  while cleaning, what's picked is the lit part until another is pointed at.
- **Tools** (`ToolsSection`): the small things that work anywhere on the Mac, three `ToolCard`s side by side, each its
  symbol, name, how it stands in words, and its one action: **Quick Capture** (Try), **Speed Test** (Test or Stop, and
  the last result) and **Keep Awake** (a switch). They're the popover's own models, so both always say the same. Under
  them, **Quick Capture**'s how-to and settings:
  - `QuickCaptureSteps`, three tiles directly on the page drawn as Settings' are (the same desktop, 92 pt, a
    `1.` before the label): **Press the shortcut** (the current keys, each its own), **Drag over any text** (a
    `MiniWindow`-like window of lines, the capture's square rectangle over two of them, the crosshair on its corner) and
    **Paste it anywhere** (the toast, over a window running off the tile with those two lines pasted in it and a caret).
    On opening, play the shortcut chord, crosshair drag, copy confirmation and paste once. Show the
    finished illustration immediately when disabled or with reduced motion.
    What's captured is the load blue in both, so one thing runs through the steps. Composite each illustration against its wallpaper before dimming. When a tool is off, its artwork uses the deselected Quick Clean icon treatment
    (grayscale and `WholeOpacity.unpicked`). Captions and preferences stay readable.
  - `QuickCaptureSettingsGroup` groups the switch, shortcut and Screen Recording together, with the format options in their own card.
- **Agents** (`AgentsSection`): **Ask your agent** uses `AgentPromptCards` in both window layouts. The first card pairs the disk question with **Cleanup permissions** directly below it. The second groups health, network and Keep Awake. Each **Copy** button copies a plain prompt without paths or scan data (`AgentPrompt`). **On this Mac** shows whether Claude Code and Codex have Whole's skills
  (`AgentSkills`, WholeKit: it only looks whether the files are there). The Disk page keeps its own Ask your agent. The page's symbol is
  `terminal`, where coding agents live; sparkles were rejected (§11).
- **Disk:** the disk analyzer, below.
- **Full Disk Access.** The new window shows a warning icon beside Disk when access is limited. The scan time
  stays above Rescan. After a stop it reads “Scan stopped” and the tip dates the last completed scan. The action explains the missing data on hover. Only a click opens the guide.
  The original window uses a banner below its header.
- It's opened with the popover's Open Whole (⌘↩), a row of the disk drawer (at that folder), or by opening Whole again
  while it runs (Spotlight, a launcher, Finder, the Dock): on the page it was last on, or the onboarding until it's finished.
  The `whole` command never opens it. The Dock icon, the app menu and ⌘Tab come with it and go when
  it closes.

### Disk analyzer

Disk restores the saved overview at launch. Free space is live: the headline, the bar and the menu bar's popover always say
the same. The folders come from the last scan, which refreshes itself with one utility-priority scan on two workers:

- when free space is 1 GB or more away from the last scan's, up or down, for 15 s (`DiskRefreshPolicy`), at most once
  every five minutes while the page shows, every 30 minutes otherwise, and not in Low Power Mode, on a hot Mac or
  without Full Disk Access (macOS would ask about each folder);
- when an agent runs `whole disk rescan` after a cleanup;
- when the Disk page shows and the scan is at least 24 hours old.

A refresh leaves the page as it is: the folders stay usable, the open folder and the selection are kept by path, and only
`Rescanning disk…` takes the scan time's place, with Stop in Rescan's. If the open folder is gone, its nearest
parent opens. It waits while Quick Clean is open. Stop and failure do not schedule retries: only another 1 GB does. A scan the user starts still
takes the page over, as below.
Manual scans also refresh Quick Clean. A watched application opening or quitting invalidates its cache check.
Confirmed deletions update the saved tree and its ancestors without changing the original scan date.

- **Idle:** `ContentUnavailableView` (`No Scan Yet`, one sentence that says nothing is deleted from here; `Scan
  Stopped`, or `Couldn’t Scan` with Whole's error exclamation circle and `errorText`, after a first scan that didn't finish) with one
  capsule: **Scan Macintosh HD** (primary, ⌘D; the startup disk's name). The window offers **one scan, the startup
  disk**: only a scan of a volume's root accounts for all of its used space, by category and as the space it didn't
  find (hidden space: snapshots, other volumes in the container, what couldn't be read), which is what "System Data"
  questions are about. A scan of the home folder was the default at first, with the disk beside it: after it, the
  bar showed most of the disk (116 GB on the maintainer's Mac) as Not scanned, and two scans to choose from asked a
  question the user can't answer. The home folder's own folders are a click away in the list (and in the popover's
  drawer, at the top).
- **Scanning,** the same as the popover: the `DiskSection` is the progress (`DiskSection.Scan`), as System Settings'
  Storage fills its bar: `148 GB analyzed` as its headline, the bar lit in blue for that share of the space used on
  the volume (it fills as the scan goes), and `of 401 GB used · 412,880 items`
  under it. The header pairs `Scanning…` with **Stop** (a secondary capsule, ⌘. via File ▸ Stop Scan or esc via
  `.cancelAction`, which the bar's back button keeps while it shows Quick Clean, except during a clean, when it's
  off) where Rescan goes. A list from an
  earlier scan stays under it, dimmed (fading with `WholeMotion.dim`), until the new one finishes; Stop keeps it.
  Once there's a list, every part keeps its height, so nothing moves as a rescan starts or ends; the first scan
  replaces the empty view, which has no list to keep. (A `ScanProgress` block with a `Scanning…` headline was
  replaced by this, so scanning has one look.)
- **Shared with the popover:** the scan and its result are the app's (`DiskAnalyzerModel`), shown by the window and
  the popover's disk drawer alike. Closing the window doesn't stop a scan, and the result stays for the drawer and
  the next open — and is persisted atomically to Application Support (`DiskScanStore`) as soon as it finishes, so
  relaunching after a quit or force-quit restores the last analysis immediately.
  After a relaunch the drawer, and the window's header and bar, come from the saved scan's overview; the folders load
  when the window's Disk section shows (tens of milliseconds, the list appearing with them) or a drawer
  row opens it.
- **Window filters and shortcuts.** Scope chips use the compact capsule height and curved end insets.
  The text sits half a point above center in a chip and one point above center in the large search prefix.
  Breadcrumb highlights discount the last glyph’s trailing bearing while preserving separator positions.
  The Quick Capture card uses the same keys, spacing and capsule size as its shortcut recorder.
- **Search in the new window.** A category alone filters the tree and sunburst while keeping
  ancestors for navigation. Typing switches to a flat list of matching names and parent paths across
  the scan. Mixed folders qualify when they contain data in the chosen category. Their sizes show
  that category’s share. A file inherits its parent’s category. Prefer exact names, then prefixes,
  substrings and fuzzy matches. Within each group, larger results come first. Show up to 4,096
  matches and the full count. Each size has the same category segments as the main list, relative to
  the largest displayed item in its column. Rows work as on the
  Disk page: a click or ↑ and ↓ select, and a double click or Return opens. Opening a result
  keeps the search, category and scroll position in place and shows it in a column beside the list. The two
  columns are made of the Disk page's own parts: `SizeRow` with its blue selection, `PathLine` with chevrons, and the
  detail. Their widths are that page's too, the other way round: the results are as wide as its detail, and the folder
  is as wide as its list, `WholeMetrics.detailGap` apart. One hairline runs down the middle of that gap from the
  columns' first line and fades under the window bar with the rows (`ColumnRule`). A folder shows its contents by size, within the category but independent of the search words. A file, or a
  folder with nothing to browse, shows its detail instead. In the column a double click
  opens the row in its place, a file's detail under the path too. A row with nothing to browse has no chevron. A folder
  whose files have no known names never opens onto a bare count. Each column has a heading in `emphasis`: **Results** with
  its count beside it, and the path. An × ends the right one, over its rows'
  chevrons, so closing never reads as another step of the path. Without anything to browse there's no path: the item's
  icon, name and folder are the heading, with **Kind** (from the name), **Size** and **Files**, or a file's **Modified**
  date (`DiskItemFacts`, read off the main thread), and Reveal in Finder under them. Both lists scroll in
  `DiskMatches.scrollRoom` more than their rows, which puts the scroll bar beside them, next to the line. The path starts at the result and folds its middle into
  an ellipsis menu only when it doesn't fit; ⌘[ goes up.
  The column slides in from the edge as the results narrow (`WholeMotion.column`), already laid out, and the results'
  share bars close up with them (`ShareFold`). The ×, or esc, slides it back out and leaves the row
  selected. Going deeper replaces the path and rows in one frame. ↑, ↓ and Return work from the search field.
  Changing the words or the category keeps the column open while its result still matches,
  and a rescan opens it again in the new scan, as deep as its folders still go. Another hard link to a file
  counted elsewhere says `hard link` and takes 0 B, as in its folder's total. A result's note is on its folder's line.
  Adding or removing a filter leaves the insertion point where it was in the words.
  Closing search moves the bar and browser together as the filter choices disappear.
  Local app scans keep compressed filenames in memory. Saved scans and scans after a cleanup retain
  folder search and categories. Rescan to search individual files again. No filename index goes to disk or IPC.
- **Done,** top to bottom: `column.bodyTop` under the header (shared with any banner, which
  sits a `blockGap` above the bar); the popover's `DiskSection` (free
  space of the disk's size, the bar, as of the scan's start, its used segments by category, each part named by its
  `BarTip` on hover; purgeable space counts as used here), a `blockGap` over the `Breadcrumbs` (whose Back highlight aligns with the list's `column.edge`, putting its
  chevron on the text line); the folder's subfolders by size as `SizeRow`s (their segments against the biggest row, a
  chevron when it opens), at most 100, the rest as one `N smaller folders` row; the detail of the selection, or of the folder shown
  when nothing is selected (the same layout: its icon, name, path, size and files), in a 260 pt column beside the list (top-padded by `statGap` so its
  first line aligns with the first row's text). The view switch and **Rescan** sit on the page title's row on the right,
  Rescan last, vertically centered on the title and status: a
  secondary capsule (⌘D) that scans the startup disk again; its label never truncates. (It had a menu beside it to pick
  the home folder or the disk, gone with the home folder scan.)
- **Rows:** a folder that couldn't be listed says `couldn’t be read` (`WholeColors.errorText` when unselected, keeping
  white-on-blue ink when selected) after its name and shows `—`, never 0 B; one read
  only in part says `partly read`; a protected root (only in scans that cross IPC) says `protected` and doesn't open.
  The non-error notes are secondary, as the detail's (read-failure notes in the detail also use `errorText`) and the header's. A row is a `.still` button: a click selects (with the
  press), a double click opens (the chevron is only a hint: a click on it selects, as anywhere on the row); VoiceOver's Open is there only on rows that open.
- **Sunburst** (the header's view switch, an icon-only secondary capsule left of Rescan showing the other view's
  symbol, `list.bullet` or `chart.pie`, named by a delayed Whole tip in the new header, as is Rescan; ⌘L, View ▸ Show as Sunburst or Show as List; remembered
  as `WholeDiskView`): the folder shown as a `Sunburst` in the list's place, the breadcrumbs above it and the detail
  beside it exactly as with the list, on the same browser state, so switching keeps the folder and the
  selection. A click on an arc selects its folder however deep (the detail updates as for a row), a click on a gap clears the selection, a double click opens it (it zooms into the middle), a click in
  the hole goes up; ← goes up, esc clears, Return or → opens, ↑ ↓ step through the first ring (the list's rows), and
  a right click has the rows' menu. VoiceOver reads every folder's arc, its name and size, with Open. The layout is
  made off the main actor when the folder or the scan changes (WholeKit's `DiskSunburst.make`: the folders wide
  enough to draw and their subfolders, once), from the scan in memory; no disk reads, no timer. The center shows the
  folder's total, which the detail repeats with nothing selected: the issue asked for both. Beside the detail it takes
  the column's leading inset only, as the list does, and centers vertically with equal `blockGap` clearance below the
  breadcrumbs and above the window bar.
- **Browsing:** a click selects, a double-click or Return opens, ← or Back (⌘[) goes up, ↑ ↓ move the selection,
  esc clears it, → opens. Dragging a row, an arc of the sunburst, a search result, or the detail's icon or name takes a reference to it anywhere
  (`DiskReference`): the item's URL alone, as from Finder (with its path as text too, a chat added it twice). Never SwiftUI's `onDrag`, which copies the
  whole folder into `~/Library/Caches` first. What follows the pointer is a solid capsule with the item's icon and name,
  in its own small window: macOS draws a drag's own image see-through. Without a drop it goes back, fading. The selected row has a blue fill, with no focus outline. The same context menu (`DiskItemMenu`) is on
  every folder and file, in the list, the sunburst, the search's columns, each step of the path, the detail's icon and the popover's drawer (without the toast):
  Open, Ask your agent (folders only, the detail's own question, copied), Reveal in Finder and Copy Path (a toast confirms).
- **Long lists** (`RecycledRows`): the folders, the results and their column keep only the rows on screen and a few
  around them, and a row that scrolls away takes the next one's content. A lazy stack makes every row again, which
  dropped frames in a fast scroll. The rows of one list must be equally tall.
- **Detail:** show the selected item or, with nothing selected, the opened folder. Both start with the item's
  Finder icon (`FileIcon`, `WholeMetrics.diskDetailIcon` at 40 pt, scaled with type size), then its name and path
  (mono, `~` for home, selectable). At the scan root use its Finder name and icon (the volume's, for a scan of the whole disk).
  Below the divider, **Size** shows allocated bytes and **Files** counts files. The third row shows
  **Quick Clean** for the selected or open folder, including caches measured below it. The estimate uses
  the planner’s Safe contributions after deduplication, including caches that require an app to quit.
  A dash means no positive measured estimate is available. Folder totals stay in memory and never enter saved
  summaries or IPC. After a restart, opening Disk can refresh a saved positive total to recover this detail.
  Selection never starts a filesystem walk. At the scan root, **Hidden** or **Not scanned** takes the third row
  when applicable. Read warnings stay in the list and the Size tip. Nothing sits below Reveal in Finder. Beside it, except at
  the scan root, the agent's face copies a question about this folder (`AgentPrompt.investigation`).
- **Status** appears beside Disk in the new window header as one element for VoiceOver with every fact and the duration: when the scan
  ran (`Scanned at 14:32`, `Scanned on 25 Nov`), and nothing else: what a scan couldn't read is nearly always there and
  never something to do. Hovering it shows every fact in a `FactsTip` (`Scanned at 14:32 in 41 s`, `541 folders couldn’t be
  read`, `115 GB hidden: snapshots, other volumes, unreadable`; WholeKit's own sentences, the same as `whole`'s).
- **Categories,** close to Storage settings: **Apps** (Applications folders, a `.app` bundle where it would
  otherwise be Other or Documents, and the data apps keep: `~/Library`'s Application Support, Containers, Group
  Containers, Caches, Saved Application State, WebKit, HTTPStorages, Mail and Messages, `/Library`'s Application
  Support and Caches, and `/private/var/folders`, each user's per-app caches and temporary files), **Documents**
  (Documents, Desktop, Downloads, iCloud Drive and other cloud drives in `~/Library/CloudStorage`, and iPhone and
  iPad backups in `~/Library/Application Support/MobileSync`), **Media** (Pictures, Movies, Music), **Developer**
  (`~/Library/Developer`, `/Library/Developer`, `~/Developer`, package and build caches in `~/Library/Caches`
  (Homebrew, pip, CocoaPods, SwiftPM, Xcode, Yarn, pnpm, Go, Playwright, …), toolchains and environments (`/opt`,
  `/usr/local`, Android's SDK, Docker's data, JetBrains' support files, conda), and every dot-folder in the home
  folder but the Trash), **System** (`/System`, `/usr` and the other root folders, and the rest of `~/Library`,
  `/Library` and `/private`: preferences, logs, macOS's own databases), **Other** (the rest: other users,
  `/Users/Shared`, the Trash, temporary files in `/private/tmp` and `/private/var/tmp`, folders of your own).
  WholeKit's `DiskCategoryRules` (paths, case ignored, `/System/Volumes/Data` taken as `/`) and `DiskCategoryMap`
  (each folder's category and mix, computed once with the browser, no disk reads): a folder takes its parent's
  category unless a more specific rule names it, so `~/Library/Developer` is Developer and `~/Library/Caches` Apps
  inside a System Library, and `~/Library/Caches/Homebrew` Developer inside Apps' Caches. Calling all of `~/Library`
  and `/private` System was tried first: a startup-disk scan then showed System at 77 GB, most of it apps' support
  files and caches and developer temp files, not macOS. The bar's used segments, each row's segments and `whole disk
  analyze`'s `categories` all come from it.
- **Used space the scan didn't cover is never a category,** it's its own quiet gray part, last: **Hidden** after a
  scan of the startup disk (snapshots, other volumes in the container, what couldn't be read: the footer's
  "hidden"), or **Not scanned** after a scan of a folder rather than a volume's root (`DiskUsedBreakdown` keeps it,
  for the debug home scan and a scan made another way). Putting it in System would have been simpler, but it would
  call what the scan can't see System, and make System the biggest category on most Macs for a reason the scan can't
  show. When the scan found
  more than is used now (files deleted since, purgeable files the bar shows apart), the categories are scaled down
  together and nothing is uncovered.
- In a wide window the bar keeps the popover's narrow capsules by having more of them (`SegmentBar.count(fitting:)`),
  not wider ones.
- **Debug:** `-WholeDebugWindow dark -WholeDebugDiskScan disk` opens the window on a finished scan of the startup
  disk made by hand, with hidden space (its folders have their usual names, so the categories are the real rules')
  (`home` for a scan of the home folder alone, with the rest Not scanned; `scanning` for a scan that never moves,
  `rescanning` for one over the disk scan, `refreshing` for the same in the background, `live` for a real scan of the startup disk started at launch); add
  `-WholeDiskView sunburst` for the sunburst, `-WholeDebugSunburstHover 4` to start with that arc hovered, and
  `-WholeDebugClean` and `-WholeDebugQuickClean` for Quick Clean.

### Disk browser visual iteration

The title bar band stays empty apart from the traffic lights; the page header (title, status and
actions) sits below it. In tall windows the body gains up to 28 pt below the header, while compact windows keep their
space for the list. The browser uses a native small overlay scrollbar that
hides when idle, with no dedicated gutter. The disk bar never draws a surrounding focus outline: its active
category highlight and tip identify the part being explored with the keyboard. Blue selection is currently scoped
to the Disk browser; accents for future tools remain undecided.

The detail is beside the list at every width. Both are clipped to the section, so rows never draw over the header.

### Quick capture

Copy text from the screen, set from the window's Tools page. Its shortcut or the popover's footer starts one.

- **Default Format** chooses Plain Text (initially) or Markdown for structured captures. Markdown includes HTML.
  **Switch Format in Preview** independently offers the other format for that capture. It starts on.
  Unformatted captures always use plain text. The former Text Only setting maps to Plain Text with switching off.
- **Its settings** include Copy Text from Screen, Shortcut and Screen Recording.
  The recorder shows the shortcut symbols in a single secondary capsule. When recording it turns primary and
  shows the modifiers held or Type Shortcut, esc cancels, ⌫ restores ⌃⇧⌘O, and a refused combination shows the reason in red.
  Screen Recording’s Allow button asks once, then opens the pane.
- **Overlay:** every screen gets a faint dim (`WholeColors.captureDim`) and a crosshair; the dragged rectangle is cut
  out clear, with a 1 pt light edge inside (`captureEdge`) and a dark hairline outside (`captureOutline`), so it reads
  on any content. Fades in over `WholeMotion.captureOverlayIn`, goes at once. Esc, a right-click, the shortcut again
  or a drag under 4 pt cancels.
- **Toast** (`CaptureToastView`): centered at the top of the capture's screen, 8 pt under the menu bar or the notch,
  on its own surface (glass or Classic's opaque fill, `PanelSurfaceView`; a capsule when it has one line and the
  corner style has capsule controls, otherwise the panel's corners): a symbol, the copied text's first words on
  one line (body, truncated), and a `.pill`: Copy as Markdown, which flips to Copy as Text without dismissing (the
  pill keeps the longer label's width). When enabled, the pill appears for headings, lists and tables, even when the Markdown
  string matches the clean text. No text
  found, Reading text… (after 0.4 s), Couldn’t read the screen, and
  Allow Screen Recording (with Open Settings…) are the other states. Comes down 10 pt fading in, fades out
  (`WholeMotion.captureToast*`), stays 4 s (2.5 s for notices, 8 s with an action), held while hovered, announced to
  VoiceOver. A new capture replaces it. Gallery page **Capture**.
  After a capture started from the popover's footer, and only then, a second line under the copied text says
  `⌃⇧⌘O does this from any app`, the shortcut as `Keycap`s, so it's remembered next time; that toast has the panel's
  corners and stays 8 s. Not when the shortcut is off or another app holds it, nor on a notice.

Default copy is structured text from Vision's on-device document model: soft wraps joined inside paragraphs,
blank lines between headings and paragraphs, recognized list markers and indentation, and tab-separated table rows.
The converter removes duplicate list/table paragraphs by region, recovers tables, then orders solid blocks with
recursive XY-cut. A gutter between overlapping prose blocks takes priority over aligned paragraph breaks.
Alternating blocks that fall between the other side's blocks stay in chronological order. Each prose column
reads top to bottom. Full-width titles and footer paragraphs stay before and after the columns.
Overlapping boxes within a leaf band still form left-to-right visual rows. Heading sizes are
ranked from glyph height and glyph-aware advance width against character-weighted body medians, with at most three
levels. The measured classifier and per-line ratios are in [QUICK-CAPTURE.md](../research/QUICK-CAPTURE.md). A lone
large line remains a paragraph. This is deterministic and uses no LLM, model download, or external service.

Copy as Markdown writes ATX headings, canonical lists, and GFM tables to the plain string pasteboard type, plus an
escaped HTML equivalent, prefixed with a UTF-8 charset declaration, for Word and Notes. Bullets nest by two spaces;
ordered parents use their marker's width
(at least three spaces), as CommonMark requires. The first table row is the header and cells covered by a span stay
empty. Ordered lists retain their first recognized number in Markdown and HTML. Only active Markdown syntax is
escaped; ordinary ampersands, intraword underscores, arithmetic, comparison operators and paths stay readable. HTML
content is always escaped. Copy as Text clears HTML and restores only the clean string.

Outside Vision tables, consecutive rows with aligned cells can form a table. Three or more columns need at
least two rows, and two columns need at least three. At least two rows need multiple single-line cells to set the
column anchors. Wrapped cells can use that grid. One missing cell per row is filled empty only when its column
is unambiguous. Sentence-ending descriptions can form a table when an aligned column consistently contains short
labels. A single row of toolbar labels remains text. Three aligned settings key/value rows can become a table, with the first row as
the Markdown and HTML header.
If document recognition fails, is empty, or takes longer than two seconds, the text recognizer supplies text.
It joins likely wraps, retains line breaks at list markers and preserves larger gaps as paragraph breaks.
This fallback has no format button.
The document request finishes in the background to warm the system cache; it never replaces the fallback clipboard
result later. While that request is still running, later captures go straight to text OCR, without starting another
document request or waiting another two seconds.

Debug: `-WholeDebugCaptureToast structured` shows a sample with headings and a list;
`-WholeDebugCaptureToastMarkdown YES` starts it in Markdown mode. A literal string shows unstructured text;
`notext`, `permission`, `failed`, and `reading` show the other states; `-WholeDebugCaptureToastHint YES` adds the
shortcut's line. The Gallery Capture page includes clean text,
Markdown, a list whose text matches its Markdown, fallback without a button, and a single sentence without a button.

### Onboarding

What Whole does, what to turn on, what that needs, and how it looks, in that order. Built from the window's own
pictures and rows, with our palette, SF Pro Rounded, and filled pills.

- **Its own window,** not resizable, the standard window background with the traffic lights over a transparent title bar,
  movable by its background. It's 940 × 580 pt on every page. Every page
  between the welcome and the last has two sides: a 356 pt column on the window itself (the **page dots**, a two-line
  headline as the window's pages have (`OnboardingTitle`: what matters, then the rest in secondary), short
  rows, and the buttons at the bottom) beside one 484 pt picture, 12 pt in from the window's
  edges. The dots, the title and the buttons keep their places as the pages change. There are no
  sentences: a row is a symbol, a name and its control, 54 pt tall, each in its own borderless card, 8 pt apart (`OnboardingCards`), and a permission's
  hint is a few words (`inOnboardingCard`). **Back** is a secondary pill on the left; on the
  right, a quiet **Skip for Now** (on a permission's page until it's granted) and the **primary** pill with its arrow:
  **Continue →**, **Reopen Whole →**, **Open Whole →**.
- **Welcome:** the app icon in its tile, "Welcome to Whole / Your Mac, one click away" and **Get Started →**, centered.
- **Pick your tools / for the menu bar:** Speed Test, Keep Awake and Quick Capture (`ToolChoices`), all on, a switch
  each: Settings' own preferences, applied at once. Beside them, the panel hangs from the ring (`MenuBarPreview`) with
  the tools that are on. Pointing at a tool lights its card, turns the headline into what it does ("Speed Test / measures your internet")
  and shows its tab; for Quick Capture, which has no tab, the panel's Quick Capture button lights up. The panel's tabs
  can be clicked. The rest of it is a picture with example readings, so a new Mac has something to show and nothing is
  tested or held.
- **Press ⌃⇧⌘O / to copy text** (only while Quick Capture is on; the headline has the current keys): its shortcut with the
  recorder, and Screen Recording, beside its three steps on one desktop. macOS tells a running app about that grant only
  after it reopens, so once Allow… is clicked the row says to choose Quit & Reopen.
- **Stay awake / even with the lid closed** (only while Keep Awake is on, on a Mac with a lid): Background Activity, the
  lid helper's switch in Login Items, beside the panel on its Awake tab, whose lid switch turns on with the grant.
  Allow registers the helper and opens Settings with the guide. "Allowed" means the helper answered, not only that its
  switch is on, so everything picked here works once the onboarding ends.
  The guide opens Login Items already scrolled to Whole's row and rings its switch (`SettingsSwitchRing`, a window right above Settings', so what covers Settings covers it), when Screen
  Recording lets it see where that is: this page comes after Quick Capture's for that. The card says to turn it on, and
  that macOS then asks for Touch ID or the password.
- **See everything / that fills your disk:** Full Disk Access, with a picture of the folders macOS protects, locked until
  it's granted and measured after. A partial grant names the folders Whole still can't read ("Whole still can't read Mail
  and Safari.").
- **A permission's page:** Continue waits for the grant; when it comes, the row says "✓ Allowed" for a beat and the
  onboarding moves on by itself. Skip for Now goes on without it. A permission granted before the onboarding opened needs
  no page.
- **Make it yours / it changes as you pick:** color scheme, corners and surface (`AppearanceChoices`), a small swatch per
  choice, drawn as what it sets. The window and the panel beside them are the preview.
- **Help improve Whole / only if you want to:** one switch, off, over what's never shared (`UsageRow`, `UsageNeverRow`).
  Beside it, all of a day's message (`UsageMessage`), an example: it counts up as the page arrives, gray and "Stays on your
  Mac"; turned on, its rows light one after another and it says "Shared once a day". Continue with the switch off is an
  answer, so nothing asks again. Settings ▸ Permissions has the same rows, and **See What's Shared** opens the message
  with today's real counts.
- **You're set / Whole is in your menu bar, and with your agent** (`OnboardingFinale`): centered, as the welcome, which
  it answers: the two sides leave and two pictures come in, side by side. On the left a pointer goes to the ring and
  clicks it, and the panel opens. On the right, once it has, a question is typed to an agent, sent and answered, and the
  panel turns to the tab it was about; then the next agent in the Dock takes the next question. Claude, ChatGPT, Gemini,
  Grok and Cursor are there by their logos (`App/Resources/Agents`); clicking one asks it. A question about a tool that's
  off isn't asked, and the answers match the panel's example readings. Under Reduce Motion the panel is open and the
  answer is there. Nothing to pick: the installer links the skills for every agent it finds. Open Whole closes the
  window and opens the real popover.
- **Allow opens System Settings on Full Disk Access with a guide over it:** a glass card on the bottom of Settings'
  list pane, 16 pt in from its right and bottom edges, or under or above the window when it's too small. "↑ Drag Whole into the Full Disk Access list above",
  a close button, and the app's tile, to drag into the list. It follows Settings' window, hides while Settings isn't in
  front or a sheet or a prompt covers it (so it never sits over a confirmation), keeps where the user moves it, and
  goes when Settings closes. When access is granted it closes, and Settings stays in front, asking to quit and reopen
  Whole.
  Every other button that opens System Settings brings the same card. Screen Recording's tile drags too, since asking
  doesn't always list Whole there. Login Items already has Whole, so its tile has no hand and doesn't drag: "↑ Add or
  remove Whole in Open at Login above", or, for the lid helper, "↑ Scroll to Background App Activity, turn on Whole".
  Turning on the lid switch (or Start with it on) opens that one by itself when the helper isn't allowed yet; once it
  is, the card closes and the lid is held without another click.
- **Quit & Reopen:** Settings offers to relaunch Whole after a grant. If Settings quits it, Whole opens itself again
  (`PermissionReopen`); the user's own Quit stays a quit. Until the onboarding is finished, or its window
  closed, each launch opens it again on the page it reached, so a grant, a quit or an update never loses it. Full Disk Access works
  at once, but the page still waits for the reopen, as Screen Recording's: its row says to reopen Whole and its button is
  **Reopen Whole →**, for whoever chose Later. The reopened Whole shows "✓ Allowed" for a beat and goes on.
- It opens on its own at the first launch only (a menu bar app has nothing else that says it started). When the
  `whole` command starts Whole in the background first, it waits until the user opens Whole. `install.sh` starts it over
  when there was no copy of Whole to update, even if Whole was on that Mac before; an update never does. Later,
  access is the Disk section's banner.
