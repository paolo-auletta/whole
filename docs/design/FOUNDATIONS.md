# Foundations

[Whole design system](README.md)

## 1. Principles

These come first. Every specific rule below follows from one of them.

1. **Cut the noise. Make it clean.** Each element has to earn its place, and removing comes before adding. When
   a view feels busy, take away labels, axes, dots, borders and colors until it stops. Minimal doesn't mean
   incomplete: what's left still answers the question.
2. **Never show the same number twice.** Each fact appears once per view. The gauge shows the value now, so the
   trend under it shows something else (the average over the span), not the value now again.
3. **Glanceable first, detail on demand.** The menu bar answers in one look, the popover in a second, and a
   click opens the detail (a trend). Nothing is hidden that the user needs, and nothing is shown before it's
   needed.
4. **Honest data.** A value that can't be read is `—`, never a fake zero. A gap (a failed read, a pause) breaks
   a line. Time is real time, not sample slots. A chart's axis is the span its labels say; a short history
   starts partway across instead of being stretched to fill it.
5. **Native, not themed.** macOS 26 Liquid Glass, an Apple system font (SF Pro Rounded), system-like panels. It should
   look like part of macOS, at Apple's level of polish.
6. **Color carries meaning.** A color is there to say something (load, heat, reclaimable space, a warning), never
   to decorate. One meaning, one color, everywhere. The disk's categories are the one exception: their colors follow
   their size, as Storage settings' (§6).
7. **Calm motion.** Short, eased and in sync. Things fade or grow in place; nothing slides around that the user
   didn't move.
8. **Every picture means something.** A backdrop, a gradient, a glow or an illustration is there only when it shows
   something real (a desktop behind a window, a step being done, the material a choice picks), never for its own
   sake. Show only what's needed, drawn with the real parts (the real surface, keycap, toast), never a painted fake.
9. **One structure, by rule.** Every column has a text line and a surface line (§9): text on one, areas hanging to
   the other. Cards share one inner padding; pictures share one height. Widths and indents come from the rule,
   never by eye, and a change is checked against it in both color schemes and both corner styles.
10. **Simple, then polished.** The plainest version that shows the point comes first; polish is proportion,
   alignment, crispness (draw at size, never scale a raster up), contrast that holds in light and dark, and corners
   that follow the theme. Adding detail is not polish. Reference: System Settings' appearance
   pane.
11. **Idle cost is a design constraint.** A visual never adds costly sampling when the popover is closed
   (AGENTS.md, STACK). Beyond what the menu bar itself needs, only cheap, fixed-cost reads run every tick, so
   a trend opens with its history (GPU load and memory). Anything heavier is read only while it's shown: the disk
   while the popover is open, per-core load while the CPU trend is. Values refresh every 3 s; only the open trend's
   metric refreshes every second, everything else (the other gauges and their trends)
   stays at 3 s.

## 5. Typography

**SF Pro Rounded** (the system font's rounded design, `.system(size:weight:design: .rounded)`) for the whole
popover: softer next to the round gauges, and still Apple's own. Fixed sizes on a short ladder, so the gauges, their
numbers and the disk headline keep their proportions (`WholeType`):

| Role | Weight | Size | Used for |
|---|---|---|---|
| Value | Semibold | 19 pt | A gauge's percentage, free disk space |
| Headline | Semibold | 17 pt | Window only: an empty section's title (`No Scan Yet`) |
| Title | Semibold | 13 pt | Header and section titles, a notice's heading, a figure that leads its words (`2.8 GB purgeable`) |
| Emphasis | Medium | 13 pt | A capsule's label, the window bar's items |
| Body | Regular | 13 pt | Words beside a value ("available", "purgeable"), a list's rows |
| Label | Medium | 12 pt | Gauge names, row headers, human status and error lines (with `.monospacedDigit()` when digits appear), a footer's action |
| Strong | Semibold | 12 pt | A popover detail’s title, a confirmation (`✓ Allowed`), the symbol in an action (a capsule's arrow, a close ×) |
| Unit | Medium | 11 pt | Core inspection, the `%` after a gauge's percentage, a keycap's key, compact `SegmentedControl` options |
| Chevron | Semibold | 11 pt | A row's or a menu's chevron |
| Caption | Regular | 11 pt | Secondary words in Rounded: a row's note, a notice's second line, the legend's names |
| Micro | Medium | 10 pt | The breadcrumbs' separators |

A weight is never set by hand (`.weight`, `.fontWeight`): a style that needs another weight is a style of its own.
`WholeType.catalog` lists them all, and the Gallery's Type page shows it.

- **Structured data and technical readouts are Geist Mono** (`WholeType.Mono`): measurements, stats, sizes, counts,
  temperatures, and units (`avg 46%`, `206 GB used of 245 GB`, a gauge's temperature, memory
  legend amounts), file paths, `FactsTip` detail lines (`541 folders couldn’t be read`),
  and version stamps (`Whole 0.1.0`). Human UI copy — names, titles, headline numbers, drawer headings including the sample age, status lines
  (`Scanned 2 h ago`, `Scanned at 14:32`, `Scanning…`, `Collecting…`), timestamps outside a chart, banners, and error
  or warning messages — stays **SF Pro Rounded** (with `.monospacedDigit()` where digits change in place). **One face
  per text run:** a run is all mono or all Rounded, never both (at 10-12 pt two faces in one run read as a mistake). A
  name-and-value row (`RowHeader`, `SizeRow`, the memory legend) pairs a Rounded name with a Mono value, each its own
  run. Geist Mono (Vercel, SIL OFL 1.1) ships inside the app with its license (`Contents/Resources/Fonts`) and is
  registered for the app's process only. It's regular, half a point under the size it stands in for, which matches the
  two x-heights (0.53 em against SF's 0.51):

  | Style | Size | Stands in for | Used for |
  |---|---|---|---|
  | `Mono.body` | 12.5 pt | body | A value that leads a small panel (a `BarTip`'s size) |
  | `Mono.label` | 11.5 pt | label | Row stats, list sizes, version stamps |
  | `Mono.caption` | 10.5 pt | caption | Used of total, a temperature, legend amounts, paths, a tip's structured facts, a scan's counts |
  | `Mono.micro` | 9.5 pt | micro | Compact metadata |

  Every mono text is set with `Text(mono:_:)` (there's no other API), which narrows its spaces from the face's full
  cell (0.6 em, three times SF's 0.2) to 0.3 em (`WholeType.Mono.space`): the full cell opened a hole in `210 GB` and
  between words.
- No `.fontDesign` on a container: it overrides the explicit fonts below it, Geist Mono included. Every text sets its font
  from `WholeType`.

- Numbers that change in place use **monospaced digits** (Geist Mono is monospaced already).
- There are two text inks: primary for values and what's selected, secondary for names, units, notes, labels in a
  stat, a tip's quieter parts, **transient states** (`Working…`, `Checking…`,
  `Collecting…`, in the place and style of what they wait for) and a **disabled** control's label. Tertiary reads at
  about 2:1, so it's for glyphs only (a chevron, an info symbol, the drag hand). Text wears a data color only for a
  warning, an error (`errorText`), or the purgeable amount, and then its text step (§6).
- **Casing:** titles are title case (a window section's empty state, `No Scan Yet`, `Couldn’t Scan`; buttons and menu
  items); status lines, notes and sentences are sentence case (`No scan yet`, `Couldn’t scan`). UI strings use the
  curly apostrophe (’).
- Units are spelled the way macOS does: `75°C`, `16.0 GB` (binary for memory, like Activity Monitor) and
  `37.3 GB` (decimal for disk, like Finder).

## 6. Color

**One set of hues, the system's a step softer** (`WholeColors`, steps in `DesignPalette`): blue, green, yellow, orange
and red paint the gauges, the charts, Keep awake and every warning. They have 75 % of the system colors' chroma and sit a
fifth of the way toward one lightness (Oklab), so nothing glares. With Increase Contrast they are the system's own. **Disk
space is the one exception** (`WholeColors.category`, `WholeColors.Disk`): the bar, the rows, the sunburst, the filters'
dots and the tips keep the system's full strength, in the popover and on the Disk page. (Only the bar kept it at first: one
category then had two reds on one page.) What Quick Clean picks (`WholeColors.toClean`) is the load blue, on the disk bar
too: the full-strength blue there is a category's. A new color is one of these, or a mix of them. The website's demo
(`Landing/`) and the skills' pictures (`Skills/whole/assets/visuals.html`) split them the same way. (At full
strength everywhere the small ticks looked neon; the same colors at 75 % opacity turned brown on dark and washed out on
light; 55 % chroma read as dusty. The maintainer chose this one.) (The gauges once had their own, deeper in light mode: next to the disk's bar they read brown and muddy, rejected.)

- **Text never wears a data color.** Values and labels use the text inks. A colored swatch, line or block beside
  them carries the meaning. The exceptions are warnings, errors, and the purgeable amount, which is a call to action, and
  they paint words only through a **text step**, deeper in light mode, that reads at 4.5:1 on the window, a quiet box
  and the glass. The text steps live in WholeKit (`DesignPalette`), where `DesignPaletteTests` checks every one, and
  the inks and the capsules' labels, on every surface in both appearances.
- **Meanings:**

  | Role | Data mark | Readable text |
  | --- | --- | --- |
  | Load, used space, memory, download | `load` (blue) | Standard ink |
  | Upload | `upload` (violet) | Standard ink |
  | Reclaimable space | `purgeable` (green) | `purgeableText`, also used for granted permissions |
  | Heat and low space | `warning` (orange) | `warningText` |
  | Failure | `critical` (red) | `criticalText` |

  The onboarding's primary pill is filled in the **text color** (`WholeFill.contrast`: 88 %, 100 % under the pointer
  and while held), its label in the window's color (`WholeColors.onContrast`): white on dark, black on light, never the system blue. Hairlines are the system separator (`WholeColors.hairline`).
  The temperature line and the warning are one orange: two nearly equal oranges read as a mistake.

- **Parts of one whole** use **shades of one hue** (the load blue at 100, 70, 48 and 30 %), never several hues.
  Gray alone was tried for charts and breakdowns and rejected as too neutral.
- **Track** (empty, free, unlit, everywhere): black at 10 % in light mode, white at 12 % in dark mode.
- **Network directions:** download is the load blue (`WholeColors.download`); upload is a violet beside it
  (`WholeColors.upload`, `systemIndigo` 35 % toward `systemPurple`, softened like the rest, since indigo alone
  read as a second blue in dark mode), so the two charts read apart and neither reads as a warning.
  It never paints words.
- **Speed test gauge:** the running phase's chart hue, brightening along the arc from 20 % toward black, through itself, to
  35 % toward white (`WholeColors.downloadSpeed(at:)`, `Ramp.download`; `uploadSpeed(at:)`, `Ramp.upload`). A fast
  connection isn't a warning, so it never takes the gauge arc's warm end. Gallery page **Color**.
- **Gauge arc** (`WholeColors.gauge(at:)`): the disk's five hues, coolest first, evenly spaced: blue at 0, green at 0.25,
  yellow at 0.5, orange at 0.75, red at 1. Each holds a fifth of the way toward its neighbor and eases into it in between,
  so the ticks flow and each hue still shows. Mixed perceptually (Oklab): plain RGB takes green to orange
  through brown. (Hard blocks and one color per gauge by its level were compared in the app; the maintainer chose this
  one.)
- **Keep awake's gauge** (`WholeColors.awake(at:)`): the orange into the yellow. Its light in a drawing is `lamplight`, the
  same gold, paler.
- **Disk categories** (`WholeColors.category`, after a scan: the disk bar's used segments, a row's segments, a
  sunburst arc, a filter's and a `BarTip`'s dot) are colored **by size**, as Storage settings colors its bar: the largest
  category takes the first step of `WholeColors.Disk.categorySequence` (red, orange, yellow, green, blue), the next the
  second, and so on, so the bar, largest first with System last (`DiskCategoryTotals.barOrder`, as
  Storage settings puts its gray parts last), reads as one gradient on any Mac.
  System is always `systemGray`, as macOS's own space is in Storage settings. The ranking (`DiskCategoryRanking`,
  WholeKit) is made once from the scan root's mix, so the bar, every row's segments and the tips agree for that scan;
  a rescan that changes the order changes the colors. Used space the scan didn't cover is `WholeColors.uncovered`,
  the System gray at 55 %: quieter than any category, still clearly above the track. They're the one place a hue says
  rank rather than a meaning: red and orange there aren't warnings, and the hover tip names each part. (Fixed system colors per category, then hues picked for their order,
  were tried first: neighbors jumped around the color wheel; the maintainer chose Storage settings' sequence.)
- **Sunburst selection** uses an opaque step of the arc's category tint (`WholeColors.arcSelection`).
  Mix the tint 22 % toward black in light mode and 35 % toward white in dark mode: a step from its own color, never a near-black or near-white line (48 / 72 % read as a heavy dark frame). Protected, unreadable and
  folded arcs use System gray as the base. The outline uses the same step at every ring depth. Disk list rows
  retain the blue selection fill (`WholeColors.diskSelection`).
- **Warnings** (orange, or red when critical) appear only for real warnings: memory pressure, disk under 10 %
  free, a saturated core. The menu bar has no other color.

## 7. Charts

These are the dataviz rules, applied to Whole:

- One axis per chart. Two measures on different scales get two charts.
- A single series has no legend: its name is the title.
- Label sparingly. There's no number on every point: the heading names the time period and the values
  sit above the lines in each row header. Hover replaces the averages with the selected readings.
- Lines are thin with a light wash. There are no gridlines or axes in the popover's trends.
- A gap breaks the line. A single isolated point still shows.
- Color follows the measure, not its position. Load is always blue, temperature always orange, and throughput takes
  its direction's hue: download the load blue, upload violet (`WholeColors.download`, `upload`), in the Network
  charts and the apps' shares alike.

## 8. Motion

### The agent's face

**Ask your agent** has two eyes and is its own head (`AskAgentButton`, `AgentFace`): the whole circle beside Quick Clean, the
pill's round end when it's alone. It replaces a chat symbol. Eyes only: no mouth, outline or color.

- **They mean something.** They follow the pointer (`AgentGaze`), and look up at the page when there's none. They watch Quick
  Clean's bar while it runs, and smile when it's done or the prompt is copied. Under the pointer they open wider; held, they
  half close.
- **They blink** every 3 to 6 seconds, sometimes twice, and only while the window can be seen. Nothing redraws in between.
  This is the bar's one idle motion: the glint (`shimmer`) that ran round the button is gone from it.
- **Wide to round:** the words fade first, then the pill closes up with the bar's spring and the eyes ride its end. Quick
  Clean comes from under that edge (`WholeMotion.barPiece`).
- **Copied:** the eyes shut, then bend into a smile as `Ask your agent` blurs into `Prompt copied`, in one width. The circle
  says both in a bubble over it (`WholeMotion.bubble`).
- **Reduced** motion keeps the eyes still and only switches them to the smile.

Settings > Appearance > Reduce Motion is a switch (`ReduceMotionRow`, a `SettingRow` in a `SettingsCard` under the
appearance cards): off is **Full** (default), on is **Reduced**, persisted as
`WholeMotionStyle` in the same defaults as Color Scheme. `WholeAppearance.motionStyle` is observable;
SwiftUI bodies track reads through `WholeMotion`, and AppKit reads the same tokens when starting an animation.
The Gallery's Motion specimen exposes the same switch for comparing its live controls, charts and toast.
No sampling cadence changes. The system Accessibility Reduce Motion preference takes precedence in both styles,
including the existing 200 ms onboarding crossfade exception.

The detailed descriptions below describe Full. Reduced changes only these behaviors:

| Motion | Full | Reduced |
| --- | --- | --- |
| Live readings | 300 ms spring and numeric rolling | Immediate, inherited content animation cleared |
| Pending dots | Three-dot wave | Static, timeline paused |
| Initial gauge/bar fill | 500 ms smooth | 200 ms strong ease-out |
| Trend drawer | Finished charts and breakdown carried by 220 ms drawer | Charts and breakdown reveal together over 200 ms; drawer remains 220 ms |
| Segmented selection and size updates | Existing 280 ms smooth | Immediate |
| Awake duration wheel steps | 120 ms numeric rolling | Immediate |
| File-list selected fill | 120 ms fade | Immediate; hover still fades |
| Expanding control | Hover and keyboard open/close animate | Only pointer entry animates; exit and focus immediate |
| Window bar: a piece growing or shrinking (`WholeMotion.bar`) | 380 ms spring, bounce 0.14; contents blur through (`barSwap`) | Immediate |
| Copy confirmation toast | Fade with 8 pt offset | Fade in place |
| Sunburst reveal | 500 ms smooth | 200 ms strong ease-out |
| Sunburst zoom | 500 ms smooth | 200 ms smooth |
| Onboarding pages | 100 ms out, then 240 ms in | 200 ms cross-fade |
| Menu bar Settings preview | 300 ms spring | 200 ms spring |

The strong ease-out is a timing curve with control points 0.23, 1, 0.32, 1. Hover, tip, swap, dim,
panel fades, menu bar activity, capture feedback, permission-guide flight and wait durations retain their
existing values. Permission hint/action hand-overs remain synchronized in both styles. Reduced is an app
preference; it does not change the system Accessibility setting. Pending human checks include interactive
feel, light/dark rendering and system Reduce Motion. No energy measurement is claimed for this preference.


- Opening, closing and switching a trend take **0.22 s, ease in-out**: the panel's frame, which uncovers or
  covers the trend while the disk and footer move with the bottom edge.
- The disk's drawer opens and closes the same way, with only the footer on the bottom edge: the disk stays put and
  the frame uncovers the rows under it. No fade. **Switching between a trend and the disk's drawer is a close, then an
  open** (0.44 s in all): the open drawer shuts with the frame's usual close, then the other opens from there. The
  disk sits under the trend in one and over its drawer in the other, so done at once it would jump by the trend's
  height; in two steps nothing moves but the panel's edge. A gauge shows as selected at once (the disk has no
  selected look: its drawer says it).
- The trend fades in as it opens, and switching metrics cross-fades. Closing only covers it. The divider under the
  gauges doesn't fade: it's there as soon as the frame uncovers the drawer and stays through a switch and a close,
  while the disk's divider moves with the bottom edge.
- The Network's Trend and Apps cross-fade the same way as the Monitor's drawer switch (`WholeMotion.drawer`), under
  the still `DetailHeader`, while the panel's frame follows. In both, `WholeMotion.detailTransition` fades out
  the old body over the first 110 ms. The next one starts fading in at 55 ms and finishes with the frame.
  This keeps app names and chart labels from competing at half opacity.
- The panel fades in over 0.12 s and out over 0.1 s, ease out. The drawer's frame takes `WholeMotion.drawer`.
- **The fill on open:** every time the panel opens, the gauges' lit ticks fill up from empty to their
  value together, and the disk bar from half its lit segments (filling all of it took too long). It's a
  **critically damped spring with a 0.5 s response** (`.smooth(duration: 0.5)`, no overshoot): half the ticks are lit after about 0.15 s, then a long tail, the last few settling
  slowly until about 0.5 s. Ticks and segments light one by one (whole ticks, no partial ones), in proportion to
  the value, so every part finishes at the same moment, with no stagger. The bar fills used, then purgeable. A part
  without a value yet fills when its first one arrives. It runs once per open.
  The main window presents the complete disk snapshot at its final segment count on the first frame.
  Assigning initial window focus leaves the category preview idle.
- **New readings ease in** while the panel is open: the lit ticks and the bar's segments go from the old count to
  the new one, one by one, with the same spring, shorter (**0.3 s**). The disk's figures
  (available, purgeable, used of total) roll their digits. Only when what's shown changes; a value appearing or
  going missing just switches.
- **The gauges' percentages and temperatures roll their digits** too (`numericText`, 0.3 s), only when the shown
  number changes. It's the most visible motion, and it costs: every animated frame redraws the panel's text. Measured
  A/B with the per-process counters (panel open and untouched, two 30 s pairs, Debug build), instant against rolling:
  overview (3 s) 38 → 131 M instructions/s and 3.9 → 13 mW; RAM trend 55 → 162 M/s and 5.8 → 17 mW; CPU trend
  (its numbers every second) 83 → 306 M/s and 9.3 → 32 mW. Kept: it only costs while the panel is open, which is
  seconds at a time, and the closed menu bar item is unaffected. Earlier, at a 1 s tick for every gauge, it was
  about 12 times the panel's energy; the 3 s cadence with only the open trend at 1 s brought it to 3–4 times.
- **Switching the popover's section** (Monitor, Network): the chrome both share stays perfectly still: the header,
  the divider under it, the divider under the first row (the gauges and the speed test are the same height) and the
  footer with its divider, drawn once for both, the footer riding the panel's bottom edge. Only the sections' own
  content changes, at once and in place, as the tab is pressed (not on release, as AppKit's tabs), while the panel's
  frame grows or shrinks
  to the new one (`WholeMotion.drawer`) and the new section hangs from the header, uncovered by the frame. When each
  section drew its own dividers and footer, the whole panel read as reloaded, and the Monitor's empty trend drawer
  took the taller panel's room, so its disk row and divider slid up from below with the frame. Cross-fading the
  sections (the old one out in 0.08 s, the new one in 0.04 s later) stacked half-faded sections when the tabs were
  clicked fast, and the gauges filling again on every switch (`OpenFill`) and the tabs acting on release added to it,
  so the content trailed the clicks. The gauges now fill only as the popover opens (`fillsOnOpen`). A plain cross-fade of the whole panel showed both sections and
  two headers at once, and a taller section overflowing the panel was centered, so everything jumped up until the
  frame caught up. Nothing under Reduce Motion.
- **The trend arrives as one group.** The panel frame leads, carrying the finished charts and
  breakdown rows; the existing drawer fade runs with it, all on `WholeMotion.drawer` (0.22 s, ease in-out).
  Full motion has no child reveal, stagger or delayed fill on a metric switch. Late per-core readings appear directly,
  new history readings append, and the crosshair works throughout. Header and dividers keep their existing places.
  Reduce Motion switches the frame and content immediately.
- **Every hover moves alike:** a card's, a row's, a bar item's and a button's highlight fades in and out over
  0.12 s, ease out (`WholeMotion.hover`), and so does a change of selection or press, because they all draw through
  `HighlightFill`. Some hovers were instant and others faded: inconsistent. A tip fades in and out with
  `WholeMotion.tip` (the bar's other parts mute with it), a chart's Apps cue fades with
  `WholeMotion.swap` (and a consumer row's Quit in its trailing slot), what waits on something else dims with
  `WholeMotion.dim` (the last scan's rows in the drawer and the window), and a toast rises and fades in and out over 0.2 s (`WholeMotion.toast`).
  `WholeMotion` names every one: an `Animation` for SwiftUI, a `TimeInterval` for AppKit and Core Animation, a
  `Duration` for a wait.
- **The onboarding's window never changes size.** It grew after the welcome, and however the pages met in it, a moving
  window with changing content read as a glitch. Now the picture leads, sliding in solid from outside it over 0.65 s, the words follow
  with 20 pt, and the welcome has gone in 0.14 s (`WholeMotion.arrival`). Back takes everything out at once, faster.
- **The onboarding hands over, never overlaps** (`WholeMotion.handOver`, `AnyTransition.onboardingPage`): what leaves fades out in 100 ms, then the
  next page fades in over 240 ms, 10 pt into place from the side the user is going to. What's the same on both
  sides stays still: the wallpaper under every picture, the panel's header and footer. The panel's height moves
  with `WholeMotion.page`, and its gauges are already full. On "You're set" the pointer takes 0.7 s to the ring
  (`WholeMotion.ringReach`) and the panel opens on its click. The page dots' pill, the
  buttons and their labels move with the page. Under Reduce Motion it's a plain 0.2 s cross-fade
  (`WholeMotion.crossfade`). A permission grant hands over its hint and Allow/"✓ Allowed" action together in place
  (`WholeMotion.handOver`: the old words gone in 70 ms, then the new ones), as do the buttons' labels, with no scale or layout spring. Its icon and title don't animate, though a hint that wrapped to two lines
  leaves the row a line shorter once the fade ends; Reduce Motion switches both at once. A permission's page holds the grant for 1.2 s (`WholeMotion.grantBeat`), then moves on to the next one.
- **The tile's flight:** clicking Allow lifts a copy of the app's tile out of the row (0.18 s, rising
  12 pt, scale 0.7 → 0.8, fading in) while System Settings opens; once the guide card is on screen it arcs over to
  its place in the card (0.62 s, ease in-out cubic, a quadratic arc above both ends by a quarter of the distance, at
  most 160 pt, scale to 1, blurred up to 6 pt mid-air), and the card fades in over the second half. It's given up
  after 4 s without Settings. A display link moves it only while it flies.
- With Reduce Motion, none of this runs: the panel shows and goes and its frame switches, values show at once, the
  trend appears whole, hover fills, tips, dims and toasts just switch, the title bar strip switches, and the guide
  just appears (a cancelled drag doesn't fly back). It goes through one helper, `ReduceMotion` (`.wholeAnimation` in
  SwiftUI, `ReduceMotion.run` and `isOn` in AppKit). **The one exception is the onboarding's page change,** which
  cross-fades (`WholeMotion.crossfade`, 0.2 s): a page that just switched reads as a glitch.
- **The disk's sunburst zooms** (`SunburstZoom`): opening a folder widens
  its arc's wedge to the whole circle while every ring moves in a level, so the folder's own arc slides into the hole
  and its subfolders become the first ring, and the folders around it fade out; going up (the hole, Back, a crumb)
  runs the same zoom backwards, the folder shrinking into its wedge as its siblings fade in around it
  (`WholeMotion.sunburstZoom`, 0.5 s, critically damped). Every ring moves on that one curve, and the zoom is
  fastest at its start and calmest at its end, either way: into a folder its wedge's share of the circle grows
  linearly with the animation, out of it the window's width does (`DiskSunburst.ZoomWindow`). The first version
  narrowed the window linearly both ways, which left most of the zoom in to the spring's last tenth, so it sped up
  as it settled. Arcs only one of the two charts draws (a thin folder the wider chart folds, a ring coming in past
  the edge) fade with it, and rings pushed past the circle are clipped to it, so the zoom starts exactly on the old
  chart and ends exactly on the new one; the still chart takes over when the animation is done. It always shows
  where the new folder is in the old one; a sweep from nothing on every click (tried first) said nothing about where
  you went. The chart's first appearance and a new scan sweep the rings in instead: the finished chart revealed
  clockwise from the top behind one edge, every ring at once (`WholeMotion.sunburst`). The first version swept each
  ring's angles, each ring 8 % after the one inside it, so the outer rings started as a spike at the top, raced to
  catch up, and their thin arcs flickered as they were squeezed. Both draw every frame for their half second (whole
  steps of a spring came further apart as it settled, so the end stuttered), one fill per color and ring. The
  selection, hover and tip wait for the zoom to end.
- Nothing else moves.
