# Menu bar and popover

[Whole design system](README.md)

## 2. Popover structure

A dense but calm panel, read from top to bottom.

- **Visible tabs.** Monitor always appears. Settings → Menu Bar → Tools controls Network and Awake.
  The Quick Capture switch also controls its global shortcut and footer button.
  The switches in Speed Test and Keep Awake edit those same preferences. Both start enabled. With only Monitor,
  the header shows Whole and the bundle’s short version above the divider. Hiding the active tab returns to Monitor and leaves active tests and timers running.
  The popover binds ⌘R only when Network is visible.
- **Header:** the switcher between the popover's sections (`SectionSwitcher`): **Monitor** (with the Mac model's
  symbol), **Network** (`network`) and **Awake** (`cup.and.heat.waves`, Keep awake). Each segment is its symbol and name in the label
  style; the selected one a Liquid Glass capsule with the selected fill and primary ink, the others secondary and
  clear. Hover brightens the label. One glass capsule slides behind the
  labels when the section changes (`WholeMotion.expand`), the only glass in the switcher, so there's no
  `GlassEffectContainer`. Classic moves the same capsule with its solid fill and hairline. Segments have 8 × 4 pt
  inside and sit 2 pt apart. Two or three visible tabs divide the full width between the surface edges equally.
  Each label is centered in its hit area.
  The labels keep 10 pt above and below. Number shortcuts follow the visible tabs in order.
  Within a single popover session, Monitor restores its drawer and Network restores Trend or Apps.
  Hidden sections stop sampling their details. Gauge titles and the disk headline stay clear of chevrons.
  It replaced the Mac's name (`Alex’s MacBook Air`), which said nothing the user didn't know. The header is drawn
  once and stays still while the sections change under it.
- **Hero row:** the main values (three gauge cards for the Monitor).
- **Detail:** opens on demand under what was clicked: a trend (or, from Free, the apps using the most) under the hero
  row, cleaning and the largest folders under the disk. One at a time.
- **Headline section:** one big number with its bar (free disk space).
- **Update notice.** Update Whole replaces Open Whole in the same shortcut button. ⌘↩ opens the confirmation
  sheet and never installs on its own. Quick Capture keeps its label. In the window, Update and its version replace the idle Quick Clean action. Both open the
  same confirmation sheet. The window action glints once, the sheet draws its marks and the buttons give on press.
  Reduce Motion skips these effects. Not Now hides that version outside Settings. The bottom-right Settings action always offers the known update or Check for Updates, without a glint. Active clean previews and runs keep their controls.
- **Geometric corners.** The panel and its selected tab use circular arcs with the same center, 12 and 6 pt radii
  at a 6 pt inset. Squircle keeps its continuous panel and capsule controls.
- **Footer:** Settings (⌘,) and Quick Capture on the left, **Open Whole ⌘ ↩** (the window, at Disk) on the right. Quick
  Capture closes the panel and starts a capture at once; resting on it shows what it does and its shortcut as `Keycap`s
  (`wholeTip(_:keys:)`), while that shortcut is on. Turning off Quick Capture in Tools removes the footer button too.
  Each opens the named window page. Disk can start the initial scan when no saved scan exists. The version lives in Settings.
  The Disk shortcut uses the same keycaps as the operation controls. It highlights on hover with a rounded fill (the
  clear ladder's hover fill, drawn into its padding so nothing moves) that
  sits around the button, 4 pt around the keycaps (8 pt before the name); the keycaps themselves end on the content
  edge (`PanelGrid`), with the bars and values above them. Quit has no button: ⌘Q still quits while the panel is open, and the window's app
  menu has it. **10 pt** above and below, room for that highlight. Header and footer stay slim next to the content:
  12 and 10 pt felt tall, 8 and 6 pt cramped.
- **Concentric corners.** The panel's corners are **18 pt**, about the system's own panels'. Anything that sits on
  it, a card or a hover highlight, keeps **6 pt** from its edges and the dividers (Apple's menu rows' inset) and has
  18 − 6 = **12 pt** corners, so its curves run parallel to the panel's. An 8 pt-cornered highlight 8 pt from one edge
  and 4 pt from the other looked pasted on.
- Sections are separated by **full-width hairline dividers**, edge to edge. Sections use **14 pt** side padding, the
  text inset of Apple's menu bar panels.
- Width is **340 pt**. The height follows the content.
- **The popover grid** (`PanelGrid`). The **surface edge**, 6 pt in, takes gauge cards, tab fills and row
  highlights. The **content edge**, 14 pt in, takes text, values, icons, plots, blocks, bars and controls at rest.
  **A list row has no fill under the pointer:** it would be wider than the line above it, the bar and the footer. What
  the row does answers instead, inside the content edges: an app's Quit appears, and in Quick Clean the icon's tile and
  the tick light up (and `See all`, on the last row). Only the hidden disk drawer's rows still have the fill.
  Use the 8 pt step inside a surface to bring its content back onto the text line (§9). In Network and Awake
  that step also sets the two-column inset beside the gauge. Compact lists share a 68 pt value column at the
  trailing content edge, with the share bar immediately before it.
- **Vertical spacing.** Use 2 pt between compact list rows and between a line and its secondary line. Use 4 pt
  between duration cells, and 6 pt from a chart label to its plot or from the last plot to its time caption. Use 10 pt
  from a detail header to its first chart or list row (`PanelGrid.headerBottom`, smaller than the chart-to-chart gap so
  the header still groups with its content), around plain sections, below the last line of a trend, and above and below
  the footer. Use 14 pt from a divider to a detail header (`PanelGrid.headerTop`), between charts and before a breakdown
  group. Cards and compact row fills stop 6 pt from dividers (and 6 pt under the disk drawer's `PanelFooter`).

**The usage question** (`UsageQuestion`) sits over the footer once, for whoever finished the onboarding before it had the
page: what's asked, **See what's shared** (the window's sheet), **No Thanks** and **Share**. A yes says thanks in the same
room; then the panel's edge comes up over it, and the section above doesn't move. Closing the panel isn't an answer.

## 3. The panel

- A borderless, non-activating glass panel that **drops down like the system's menu bar extras** (Control
  Center's Wi-Fi, Battery, Focus; `PanelPlacement`), its top **1 pt** under the menu bar. Sideways, **its content
  lines up with the menu bar icon**, as Wi-Fi's does: the content's left edge (the 14 pt section inset: the header's
  icon, the disk's figures, the footer) is on the ring's left edge, so the panel reaches past the item. When that
  would run off the screen's right edge, it **slides left only as far as it must** (8 pt from the edge), as a status
  item's menu does; it never flips to the ring's other side, so more or fewer items in the bar move it a few points, not
  across the icon. Always kept on screen, with the menu bar found from the item when the bar is hidden. **Once open it
  never slides sideways**: as it grows or shrinks (a trend), and as the item changes width (a live activity appearing
  or ending) or moves, its top edge and x stay put, so its controls never move from under the pointer. The next
  opening lines it up with the ring again. It has no arrow. The panel background is the **one glass element**, with no glass on glass,
  except for **small, floating, transient overlays**: a tip (`TipPanel`, the disk bar's `BarTip`) is glass over the
  glass, at the maintainer's pick, because it floats for a moment and goes when the pointer leaves. Nothing that
  stays (a card, a row, a notice) is glass.
- It toggles on mouse-down on the item. It closes on Escape, on a click elsewhere, when another app activates,
  and when the item moves. It takes the first click (`acceptsFirstMouse`), so a card responds to the click
  that lands on it.
- It fades in over 0.12 s on open and out over 0.1 s on close, ease out (`WholeMotion.panelFadeIn`, `panelFadeOut`);
  under Reduce Motion it just shows and goes. It's built on open and released on close, once its fade-out ends.
  The closing view keeps a copy of its last monitor readings, so its disk and per-core figures fade with the
  window even though closing immediately ends the live detail session.
- It follows its content's height, and **its frame is the only thing that animates**. The content fills the
  panel: the header and gauges stay at the top, the disk and footer ride the bottom edge, and the trend sits in a
  drawer between them, clipped, that the frame uncovers as it grows. Animating the layout in SwiftUI alongside
  the frame drifted (the footer floated off the bottom edge, leaving empty glass), and a SwiftUI animation on the
  open also grew the trend in sideways.

## 4. Monitor popover

### Menu bar item

Whole's ring alone (`MenuBarIcon`): an ellipse with a flatter one cut out lower down, a hole seen at an angle, the
far rim a band about 0.4 of its height and the near rim about 1 pt. 21 × 10 pt in an 18 pt tall image, a template
image, so it takes the menu bar's color. While the panel is open the item is selected. On macOS 26 the status template
draws a translucent capsule behind the ring. Its ends expand toward the activities after the system makes room. On
exit, the text fades first, then the capsule contracts before the status item releases the space. On macOS 27 macOS
draws the highlight for a click's expanded-interface session, and the template draws none. The panel the onboarding
opens has no session, so the template draws its capsule there; a session beginning removes it at once, mid-fade too,
so it never overlaps the system's. At rest this is the same plain ring, with no title, overlay or extra sampling. CPU
and temperature values remain in the popover.

Activity chips appear beside the ring whenever their activity runs, including while the popover is open. They
appear on the right by default, ordered disk, speed test, Keep awake. Settings can place them on the left, hide
them, or show symbols or values alone. A background disk refresh shows no chip and no Done: nobody started it. Disk uses `internaldrive` and the Disk section's whole percentage (`42%`, `—` until known). Speed
uses `network`, `↓ 233 Mbps` during download and `↓ 233 ↑ 41 Mbps` during upload, rounded to whole Mbps; missing
rates stay `—`, positive rates below half a Mbps read `<1`. Keep awake uses `cup.and.heat.waves` and `1h 24m`, `24m`,
`<1m` or `∞`, drawn with the `infinity` symbol as in the Awake gauge, never the font's small character. The chips use system menu-bar type with monospaced digits and matching SF Symbols at their natural
aspect ratio and baseline. There are no chip backgrounds or borders. `MenuBarMetrics` sets the 6 pt ring gap, 8 pt
chip gap and 4 pt gap between a symbol and its value. AppKit supplies the ink, including when pressed.

Live readings come first. Activities that finish naturally share one `Done` at the end. **Both** groups their
symbols before the word, in disk, speed test, Keep awake order. **Icon** uses the same group with a single
checkmark. **Value** shows only `Done` for the group. VoiceOver names each finished activity in every mode.

Opening the popover immediately clears the finished group, including its symbols. Live readings stay visible.
Showing the key window's Disk section acknowledges only the disk scan. Finishing with the
popover open, or finishing a scan with that Disk section on screen, produces no Done. A restart, stop,
cancellation or failure removes only that activity from the group. CLI awake and speed-test runs share the app's
models. A CLI disk analysis is separate and does not appear here.

`MenuBarActivity` in WholeKit owns ordering, acknowledgement, text and the one-second rate throttle. Existing model
events feed it synchronously on the main actor. The shared sampling clock flushes pending speed values and checks
awake minutes, with no additional timer. Equal presentations leave the button alone. `MenuBarActivityContent`
draws the ring and chips as one template image. The native status button tints the whole item, and the original
ring image and sizing return at rest. Routine rate and percentage updates share measured digit slots.
Three simultaneous icon-and-value activities use the small system font to leave room for their symbols.
When the item grows, AppKit seats the wider template before the labels appear. The ring compensates
for that move on the left. A shorter left-hand layout usually fades through the resize. When a live reading
disappears beside an existing Done, the label stays visible as the item shrinks. In Value mode, a change to
which activities are done updates VoiceOver without fading the same label again. Settings clears
the label before moving the ring. Reduce Motion skips the decorative fades and slide. The selected pill covers the ring and chips. An open panel keeps its left edge during a width change (kept on screen) and lines up with the
ring again on the next opening (§3). Command-dragging the item dismisses the panel. A value changing during a fade
is picked up on completion without restarting the fade.

For a native regression recording, `-WholeDebugStatusSequence YES` cycles through left and right
layouts, changing rates, three simultaneous activities, styles and idle without starting real work.
Debug screenshots use `-WholeDebugMenuBarActivity idle|disk|starting|download|speed|awake|short|forever|mixed|pair|done|all`.
Use `-WholeDebugMenuBarAlone YES` to run the item on its own and `-WholeMenuBarActivityPosition` and
`-WholeMenuBarActivityShow` to supply preferences at launch. Gallery **Menu bar** shows the Settings card, all
position and display combinations with running, mixed and finished activities, and individual activity states in both schemes.

### Gauge cards

Click a gauge to toggle its inspection drawer. Switching metrics preserves the open Trend or Apps mode;
opening from closed selects Trend. The drawer header has a compact Trend / Apps segmented control.
Apps retains the resource explanation tooltip and reads on the existing 3 s clock; Trend selects the
existing 1 s metric sampling and detaches the consumers model. VoiceOver offers a named Top apps action.
The CPU's cores are drawn as icon tiles and the memory as the disk's bar. In Full motion, charts and breakdown
rows appear together with the drawer, already filled; there is no separate build-in or stagger. Reduced reveals them
together over 200 ms (§8).

- The order is **CPU, RAM, GPU**. It's "RAM", not "Memory".
- Three **equal cards**, each filling a third of the row, **6 pt** from the panel's edges and the dividers above
  and below, the same edge inset as every highlight, so their corners are concentric with the panel's, and **5 pt
  apart**: the panel's glass rim takes 1 pt of the edge inset, so 6 pt between them read wider than at the edges.
  **No vertical dividers between cards** (tried twice, rejected both times).
- A card is a rounded rectangle (12 pt radius, continuous, concentric with the panel's corners). Its fill is the
  clear ladder's: the text color at 4.5 % on hover (and while held: a click never darkens it), 8 % when its trend
  is open, and nothing otherwise. The ring has 10 pt above it and 6 pt before its label, with 14 pt below the label.
- The gauge is a **270° arc of 28 ticks**, open at the bottom, **72 pt** across. Ticks are thin and short (2 pt
  wide, 10 pt long with their round caps), so the ring stays light next to the number. Lit ticks take their color
  from where they sit on the arc (the disk's blue, green, yellow, orange, red), so a high value reads warm.
  Unlit ticks use the track color.
- Inside: the percentage in the value style with a small `%` in the unit style, secondary, bounded to 46 pt
  (`GaugeView.innerWidth`) with a 0.55 minimum scale factor (`gaugeCenterFit()`) so wide center values never crowd the
  ticks. In the arc's open
  bottom: the temperature as `75°C`, caption style, secondary. **No thermometer icon.** RAM shows no
  temperature.
- Under the gauge: the name, in the label style, secondary, and **primary while its trend is open**, so the
  selected card reads as selected by its name as well as its fill. The ring, number, temperature and name read as
  one unit; otherwise the number is the only primary text in the card.
### Trend (click a card)

- Clicking a card opens its trend under the cards. Clicking it again closes it. Clicking another card
  **cross-fades** to that card's trend (it never morphs one into the other, which made shared labels like "now"
  jump).
- **Detail header** (`DetailHeader`, shared with Network): sits 14 pt below the divider (`PanelGrid.headerTop`) and
  10 pt above the first chart or list row (`PanelGrid.headerBottom`). The title (`CPU activity`, `Using the most CPU`)
  is the drawer's group title in `WholeType.label` in primary ink (12 pt medium, as a `SwitchRow`'s title), clearly above the secondary
  `RowHeader` chart names below it. The Trend | Apps toggle (`ExpandingSegmentedControl`) sits on the trailing content
  edge at 20 pt tall (`PanelGrid.detailControlHeight` 16 pt + 2 pt `segmentInset`, `WholeType.unit`), aligned to the
  title's first text baseline.
- **Small multiples, never a dual axis.** Load and temperature are separate charts, each on its own scale: load
  0–100 %, temperature fitted to its values (at least 10 °C tall, rounded out to 5 °C).
- Each chart is **its name on the left, one number line on the right, and the line.** The number line is
  `peak 83%  avg 22%` (labels quieter than the values, set apart by space rather than a dot), or the value under
  the crosshair while hovering. There are **no axes, gridlines or legends**, and no dots except for a reading
  with gaps on both sides.
- The line is 1.75 pt with round caps and joins, from one content edge to the other. It curves smoothly through every
  reading and never past one (`ChartCurve`), so it draws no peak that wasn't read. Its wash is the same color, 30 % at
  the line's highest point and gone at the bottom: the chart has no hard edge there. Load is blue, temperature orange.
- **One time caption** under the charts, fixed: `3 min ago` on the left and `now` on the right.
- **The time axis is real time** (each value keeps when it was recorded) and **fixed: the last three minutes,
  ending now** (`TrendStyle.span`, `MonitorState.trendWindow`). It's redrawn on every
  tick, so the lines move left as time passes, and values that stopped coming drift left instead of looking fresh.
  A short history isn't stretched: its line starts partway across, where the readings begin, so the caption is
  always true. The charts in a trend share that axis. A metric's values are 3 s apart, and 1 s apart while its own
  trend is open, so the open trend's line gets denser toward the right; it's still plotted by time. The other
  metrics stay 3 s apart, so switching to one shows its line at 3 s up to the switch. After a pause longer than
  the trend window (sleep, a locked screen) the trends start over; a shorter pause shows as a break in the line.
- **Hover:** the crosshair **snaps to the reading nearest the pointer** (in either chart; gaps don't count), so it
  never marks a moment between readings or the empty stretch before the first one: there it sits on the first
  reading. A solid hairline across each chart at that reading's time, muted (the text color at 20 %), breaking
  8 pt above and below the dot so it never touches it; a 6 pt dot on each line at its value from that tick, with no
  halo; and the headers switch to those values. A line fading out at its ends and a halo around the dot were tried
  and dropped. A line with a gap at that tick shows `—` in its header and gets no
  dot. The reading's age shows in the middle of the time caption (`12 s ago`; nothing when it's `now`, already on
  the right).
- For its first two reads (failed ones included), a chart shows `Collecting…` (Rounded caption, secondary, as every
  transient state). A sensor that can't be read then
  leaves its chart blank, with `—` in the header.
- CPU, GPU and RAM loads and both temperatures are read on the clock and kept all the time, so every trend
  opens with its line already drawn (principle 8: these reads are cheap). Each trend keeps the trend window by
  time, so the span doesn't shrink while the faster ticks of an open trend come in.

### Breakdown rows (under the charts)

Each row has a header like the charts, with its name on the left and one useful number on the right. The time caption
sits 14 pt above that header, and the header 6 pt from what's under it.

- **Cores (CPU):** one tile per core in the kernel's order, 28 pt tall and 4 pt apart, made as an app icon's tile is
  (`IconTile`): 7 pt corners, a hairline, and a 2 pt rim around the load standing in it. Blue, and
  **orange when the core is saturated (≥ 90 %)**. The header shows `busiest 46%`, the one thing the CPU
  average hides (a single pegged thread).
- **Memory (RAM):** the disk's bar of capsules, for app, wired, compressed and cached memory, in **shades of the load
  blue from full to faint** (100, 70, 48 and 30 %), then free space as track. The header shows the memory
  pressure (the warning's or the critical's text step). **No legend:** a part's name and amount are its tip under the
  pointer, with the rest muted, as on the disk's bar (`PartTip`, drawn by `HighlightBar`). The part lights in full blue: cached memory's
  faint blue would look like app memory's, muted. A legend of five lines under
  the bar was dropped.

### Disk

- The headline, bar and caption share the 14 pt content inset. Leave 10 pt between them and 10 pt to either divider.
- **The popover's is compact** (`DiskSection(compact: true)`): the headline with `of 245.1 GB` on its right, the bar, and
  the cleaning line right under it ("Quick Clean in the popover" below). Purgeable space counts as used there: only
  macOS can free it, so it isn't something to act on. A scan keeps the same two lines, `38.4 GB analyzed` and
  `of 200.1 GB used`. The rest of this list describes the window's, with its purgeable space and line under the bar.
- The headline is free space (`37.3 GB` in the value style, the gauges' size, so it doesn't outweigh them), then
  `available` in body, secondary. On the right: `2.8 GB purgeable` in the purgeable text green, with the amount in
  the title style (the body size, semibold). With no estimate it reads
  `— purgeable` in secondary, never as if nothing were purgeable; with an estimate of zero it's hidden.
- The bar is 20 pt tall in the popover and 28 pt in the window, about five and a half times a tick’s width.
  The popover has 56 capsule segments 2 pt apart. The window fits more at a 7 pt pitch. Before a scan, blue indicates used space, green purgeable space, and the track free space. Any part that isn't empty
  gets at least one segment. Below 10 % free, the used segments turn orange and the free-space headline takes the
  warning's text step: the figure and its `available`, never the total beside it (in the window too).
- **After a scan** (the disk analyzer's last one, from the popover or the window), the used segments are split by
  **category** (Apps, Documents, Media, Developer, System, Other; "Disk analyzer" below), largest first and System last, in their
  colors (§6), and the used space the scan didn't cover follows in a quiet gray. The popover's bar is the live
  reading, the categories are the scan's shares of it, colored by size (§6). A low disk then turns only the headline
  orange: the categories keep their colors. There's no legend: the bar explains itself on hover.
- **Hovering the bar** (popover and window, not while a scan runs) picks the part under the pointer, found by
  segment ranges: its segments stay as they are, other groups fade to half strength in place (`WholeOpacity.unpicked`,
  `WholeMotion.diskFocus`; none under Reduce Motion), and a one-line `BarTip` floats 6 pt over the bar, centered on the
  part and kept inside the bar's width: the part's dot, its name and its size (`● Media 13.3 GB`), nothing else. Moving
  to another part, the tip glides there as one piece (`WholeMotion.tipGlide`) with its words changed at once: cross-faded,
  two names read over each other. While the popover's panel changes height the bar keeps what it shows
  (`DiskSection.holdsHover`), as the pointer is reported a few points off until it's still. It's
  glass over whatever it happens to overlap (the headline, the purgeable amount): nothing fades, hides or moves, so
  every figure around the bar stays visible. Every part has
  one: each category, Not scanned or Hidden, Used (without a scan), Purgeable and Free. The ticks keep their height and position throughout.
  In the new window the headline names the pointed category. Clicking a category in either bar
  pins the hover preview in place, strengthening the category fill while the label and used space stay aligned. Opening Search keeps
  the category and replaces the size with an editable field showing “Search…”. Choosing a category
  inside Search keeps the field active.
  VoiceOver reads every part as the section's value (prefixed with `Low disk space` when below 10 % free), and in the window the bar takes keyboard focus (the same
  neutral ring, 3 pt around it), ← → stepping
  through the parts' tips. Debug: `-WholeDebugBarHover 2` starts with that part hovered, for screenshots.
- Under the bar: `206 GB used of 245 GB`, mono caption, secondary. Used is what the blue segments show:
  neither free nor purgeable (all of the occupied space when there's no purgeable estimate).
- **While the disk analyzer scans** (started here or in the window, drawer open or not), the section is the scan's
  progress, one bar in the popover, never a second one: the headline says what it has found so far, `38.4 GB
  analyzed` (the value style, `analyzed` in the word style `available` uses; it rolls its digits as it grows, at the
  scan's pace, a few times a second at most), with nothing on the right; the bar lights that share of the volume's
  used space in blue, the rest track; and the line under it says the rest, `of 200 GB used · 1,398,667 items`. Every
  line keeps its height, so nothing moves as a scan starts or ends, and free, purgeable and `used of` come back with
  the end (a stop or a failure too). The window's scan reads the same way.
- **A click on the section opens its drawer** (below), and another closes it, as a gauge opens its trend. It has no
  hover highlight (tried: it competed with the cards) and no selected fill: the open drawer under it says it. Open
  Whole in the footer is the way to the window.

### Consumers drawer (Apps mode)

- It opens **in the trend's place under the gauges**, the same drawer: a trend and the apps switch by cross-fading in
  place; the disk's drawer is a close, then an open, as with a trend. One drawer at a time; clicking its selected gauge closes it.
- **The top line:** what the list is, short and plain, in `WholeType.label` in primary ink (12 pt medium, matching
  `DetailHeader` and a `SwitchRow`'s title), one line
  for every resource, so switching between them moves nothing: `Using the most RAM`, `Using the most CPU`, `Using
  the most GPU` (non-GPU read failures use `WholeColors.errorText`; GPU unavailability stays secondary). Its `wholeTip` says what the values mean and what Quit does: `Quitting an app frees what it uses.
  macOS reclaims cached memory on its own.` (RAM), `Recent CPU use: one full core is 100 %, so an app busy on several
  goes past it. Quitting an app ends its work.` (CPU), `Approximate GPU time, by app, from the driver's counters.
  Quitting an app ends its work.` (GPU). No promise of a faster Mac.
- **The rows:** up to six `ConsumerRow`s, largest first, as Quick Clean's: the
  app's Finder icon on its 24 pt tile (`IconTile`; a gear for a process outside any app), its name, its share of the top row as `ShareSegments`,
  and its value in mono (`1.2 GB` in binary units as Activity Monitor; `34 %`, `180 %` for CPU on several cores;
  `12 %` GPU). Helpers count for their app (a browser's helper apps and updater too). A row Whole doesn't offer to quit (macOS's own processes, other users',
  Whole, Finder, the Dock, the menu bar, Control Center, the login window) has no Quit. Nor has a row
  adding up more than one copy of an app (two instances of one bundle, or one bundle id in two places): a Quit
  couldn't say which copy it means, so its note says why, `2 copies`.
- **Quit:** under the pointer, an icon-only Quit (`xmark.circle`) comes in at the row's end, on the content edge where
  Quick Clean's ticks are, and the value makes 22 pt of room for it inside its own column. Nothing else moves. (Tried: the
  word Quit between the name and the bar. It read as part of neither, and cut long names.)
  Its accessible action is named `Quit <app>`. Clicking elsewhere on the row does nothing. The outcome is the row's note (caption, secondary): `quitting…`, then `quit`, `still running` (it may be
  asking to save), `asked to quit` (the request went out and Whole couldn't tell what came of it), `refused` or `not
  quit` (it wasn't the same app any more). Each is announced to VoiceOver, but an outcome only while its drawer is
  the one selected and shown (`MonitorModel.consumers`, cleared as the drawer starts closing, another is selected, or
  the panel closes: a drawer fading out never speaks) and its row there still names the launch it was asked of
  (`ConsumerQuits.finish(_:launch:outcome:shown:)`), so a result that comes after a reading showed the app relaunched
  is never spoken over it. VoiceOver reaches Quit as a named action on the row. The list is read again right after. Quit and its outcome belong to one
  launch of the app (its pid and start time, `ConsumerQuits`, `QuitHover`), not to the row, whose place and id stay
  when the app quits and opens again: a relaunched app never shows the last launch's note or loses its Quit to it, and
  if the app under the pointer is relaunched, Quit hides until the pointer leaves the row and comes back.
- **While the pointer is over the list, the rows keep their order** (values update in place, a quit row stays with
  its note); the new order comes when it leaves. A row never moves under the pointer between a hover and a click.
- Before the first reading (CPU and GPU take half a second), the rows' place is held and shows `PendingDots`; a Mac
  with no GPU counters says `This Mac doesn’t report GPU time by app`. After that it refreshes on the clock's ticks
  (3 s), only while it's open.
- **Debug:** `-WholeDebugPanel dark -WholeDebugPanelDrawer free-cpu` (`free-ram`, `free-gpu`). Gallery page **Free**.
  With `-WholeDebugHidden YES` (any panel or the window, through `open -n -g`) the panel opens behind the desktop picture, next to a
  running copy, so it can be captured by its window without getting in the way. No system pointer reaches it there:
  `-WholeDebugPointer "3:170,240 3.5:170,274 5:click 6:key51cmd"` moves and clicks a pretend one and presses keys
  by their code (seconds after opening, points
  from the panel's top left). Views therefore listen with `pointerOver` and `pointerMoves` (`Design/Pointer.swift`),
  never `.onHover` or `.onContinuousHover`.

### Disk drawer (click the disk)

- It opens **directly under the disk**, which stays put with the gauges while the panel grows; only the footer rides
  the bottom edge. One drawer at a time: opening it closes a trend, and a gauge closes it. VoiceOver hints `"Shows
  the app caches"` / `"Hides the app caches"`.
- **The scan line and the folders are hidden for now** (`StatusPanelView.showsFolders`): the drawer has only what Quick
  Clean would clear. ⌘D still scans and ⌘ . stops, the disk section shows the progress, and the folders are in the window. The rest
  of this list describes them for when they're shown.
- **What Quick Clean would clear comes first**, right under its line ("Quick Clean in the popover" below), with or
  without a disk scan, then a full-width divider.
- **The scan line** under it is laid out as a footer (`PanelFooter`, 6 pt under it when rows follow): `Scanned 2 h ago` on the
  left (a Rounded label status line with `.monospacedDigit()`, secondary, worked out when the drawer opens and when a scan finishes, never by a
  timer; short enough never to truncate), and **Rescan ⌘ D** on the right as a `ShortcutButton`, where a footer puts
  its action (its highlight 6 pt from the panel's edge). Rescan scans the startup
  disk again, as ⌘D does in the window. `Largest in Home · scanned 2 h ago` was tried: too long beside
  Rescan, it truncated.
- **The rows:** the disk's **five largest folders**, largest first, as compact `SizeRow`s (their segments
  against the biggest of them): the root's subfolders with the path to the home folder opened, so `Users` gives way
  to the other users' folders and `Shared`, and the home folder to its own (`DiskBrowser.largestFolders`): `Library
  30 GB`, `private 26 GB`, `System 22.8 GB`, `Applications 22.3 GB`, `Documents 21 GB`. `Users` alone would only say
  where the home folder is. They're 6 pt from the panel's edges and the divider below, so their highlights sit like
  the cards'. A row is a `.still` button with the cards' hover and press: it opens the window's Disk section **at that
  folder** (the browser inside it when it has subfolders, otherwise selected in its folder) and closes the panel.
  Every row opens, which its hover highlight says (as a menu item's), with no chevron slot: the rows sit on the panel's list columns (`PanelGrid`), their bars and sizes where the Monitor's and the Network's apps put theirs.
- **No scan yet:** only the top line, `No scan yet` and **Scan Macintosh HD ⌘ D** (the startup disk's name; `Scan
  stopped` in secondary after a stopped first scan, or `Couldn’t scan` in `WholeColors.errorText` after a failed one). A failed or stopped rescan labels the previous scan with its time above the retained rows.
- **While a scan runs:** the progress is the disk section above (`analyzed`, its bar, its counts). The top line says
  `Scanning now…` (the Rounded label status line, as `Scanned 2 h ago`) with **Stop ⌘ .** in Rescan's place (leaving esc dedicated to closing the panel while the scan continues). The
  last scan's rows stay under it, dimmed to 40 % (`WholeOpacity.dimmed`, fading with `WholeMotion.dim`) and disabled,
  until the new one finishes; a stop or a failure keeps them. With no last scan it's only that line. A first try gave the drawer its own `Scanning…` block with a second segment bar
  under the disk's: two bars read as two things.
- Closing the popover never stops a scan; it runs to its end (or to Stop) and shows in the drawer and the window.
- **Debug:** `-WholeDebugPanel dark -WholeDebugPanelDrawer disk -WholeDebugDiskScan disk` opens the panel with the
  drawer on a scan made by hand (`home` for a scan of the home folder alone, `scanning`, `rescanning` over the disk
  scan, `live` for a real one; none for No scan yet), optionally paired with `-WholeDebugClean` ("Quick Clean on the Disk page"
  below); `-WholeDebugPanelDrawer cpu|ram|gpu` opens a trend instead.
