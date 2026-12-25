# Components and surfaces

[Whole design system](README.md)

## 9. Design system

The tokens and primitives live in `App/Sources/Design`; every view in the popover and the window is built from them.
The Debug **Gallery** shows each one in light or dark (`make gallery SCHEME=dark PAGE=Lists`): a new primitive is reviewed there before a view uses it. Layouts and new
primitives are explored first as HTML sheets with these tokens (fast to compare side by side), then built in SwiftUI.

- **Text line and surface line** (everywhere: the popover, the window, Settings). Each column has two edges, never
  one. **Text sits on the text line**: titles, group titles, labels, values, captions, and meters read with their text
  (the disk bar, share bars). **Anything drawn as an area hangs out past it to the surface line**: cards and grouped
  lists (`SettingsCard`, the appearance cards, quick capture's steps), banners, row highlights: a fill that holds
  text. A plot or a row of blocks with no text inside stays on the text line with its label. That gives each column a
  rhythm (narrower text, wider areas) by one rule, never by eye. In the popover the two lines are `PanelGrid`'s
  content and surface edges (14 and 6 pt), and a row's text lands back on the content edge. In the window cards
  don't hang: their edges are the page title's and the window bar's, and their content sits 16 pt in
  (`windowCardInset`, the same in every card, room for an appearance tile's ring). Cards hung 10 pt out until the bar
  came, whose edge under them made the step look like a mistake.

- **Tokens:** `WholeType` (§5, with `Mono`), `WholeColors` (§6), `WholeFill` (the text color at an opacity: `hover`
  and `surface` 4.5 %, `selected` 8 %, and the contrast fill 88/100 %), `WholeSurface` (Classic's opaque fills:
  `panel` = `windowBackgroundColor`, `bar` the window background 6 % toward the text's color, `card` and `micro` =
  `WholeFill.surface`, `control` and `keycap` = 6 % primary), `WholeInk` (`quiet(selected:)`, `disabled`, `label(enabled:)`), `WholeOpacity` (`dimmed` 40 %,
  `muted` 30 %, a chart's `wash` 14 %), `WholeMetrics` (14 pt section inset; 18 pt panel corners, a 6 pt edge inset
  and 12 pt card and highlight corners, concentric; 8 pt row corners and side padding; keycap corners from the
  shortcut button's padding; 10 and 10 pt header and footer padding; 2 pt between list rows, bar items and
  crumbs, and between a line and the quieter one under it; 10 pt between a section's lines; a quiet box's padding,
  gap and symbol column; tips' and toasts' padding; a 0.5 pt hairline and a 1 pt focus ring; the window bar's
  44 pt height, 34 pt items and 24 pt from the bottom; the window's 52 pt title bar; the onboarding's 356 pt column and its
  640 × 548 pt window), `WholeMotion` and `ReduceMotion` (§8). Each catalog (`WholeType.catalog`,
  `WholeType.Mono.catalog`, `WholeColors.catalog`, `WholeFill.catalog`) drives its Gallery page, so a new token shows
  there.
- **Surfaces:** `SurfaceStyle` (`Liquid Glass` or `Classic`, `WholeSurfaceStyle` in the defaults, carried on
  `WholeTheme.surfaceStyle`). Every SwiftUI surface goes through one chokepoint in `App/Sources/Design/Surface.swift`:
  `.wholeSurface(_:in:active:)` (roles: `panel`, `bar`, `card`, `control`, `keycap`, `micro`) and
  `WholeGlassContainer(spacing:)`. In `.glass` they draw `.glassEffect(.regular / .identity, in:)` and
  `GlassEffectContainer`; in `.classic` they draw `WholeSurface`'s solid fill plus `WholeColors.hairline`
  (`WholeMetrics.hairlineWidth`, nothing when `active` is false) and a plain passthrough container, keeping the same
  `HighlightFill` state ladder over the surface. In AppKit (`MenuBarPanel.clippedGlass`, shared with the capture toast
  and permission guide), `PanelSurfaceView` swaps live between `NSGlassEffectView` and an opaque `windowBackgroundColor`
  layer with a 1 px `separatorColor` border re-resolved on appearance changes.
- **Controls:** the **capsule family** (capsules, pills, keycaps) is built from **Liquid Glass** (or Classic's solid
  fill and hairline through `wholeSurface`), in the control's own shape, so it reads as native next to the panels, in
  the window and on the popover alike: glass on glass is allowed for controls. Same shapes, sizes, insets, type and
  hierarchy as before. One **state ladder** for every control: rest, hover, selected
  (`WholeFill.clear`, and `contrast` for the primary capsule), drawn through `HighlightFill` **over** the glass, and
  **one disabled look**: the glass alone (clear for an inline button) and the label in `WholeInk.disabled`
  (secondary, about 4:1, tested), with no hover or press. **A click never darkens anything:** held, a control keeps its hover fill, and glass's own
  interactive response (`.interactive()`, which scales and glows) isn't used: one look for every control, capsule or
  card, and nothing that moves under Reduce Motion. **The pointing hand** (`clickPointer()`, `.pointerStyle(.link)`)
  is over everything that can be clicked while it's enabled: every Whole button style sets it (a card, a row, a
  bar item, a capsule, a segment, a tile), and the sunburst sets it over an arc. Glass coming and going (a quiet capsule) fades with
  `WholeMotion.hover`. SwiftUI's `.glass` and `.glassProminent` button styles were not used: they bring the accent
  tint, their own sizes and their own press. With Reduce Transparency or Increase Contrast the system draws the glass
  opaque on its own; the labels are the text inks (or sit on the primary capsule's contrast fill), so they stay
  readable. **Selected** is the selected fill and primary ink (a gauge card's name, a bar item's page), never a
  heavier weight. Which to use:
  - In a window, every action is a `CapsuleButtonStyle` (`.capsule`), so they line up at one height: 28 pt glass
    capsules in the emphasis style; **primary** the glass filled in the text color with its label in the window's
    color, a trailing arrow when it leads on (Get Started, Continue; not Scan Macintosh HD, which acts in place);
    **secondary** the glass alone (Back, Allow…, Stop, Rescan, Reveal in Finder); **quiet** clear until hovered, then
    glass (Skip for Now, a close ×); `iconOnly` makes a symbol a circle the capsule's height (the guide's ×). Capsules side
    by side that make one control sit in one `GlassEffectContainer`, so their glass merges.
  - The popover's header is a `SectionSwitcher` (§2): segments of the capsule family, the selected one glass with
    the selected fill. Gallery page **Controls**.
  - The Network section's test line is set as a footer's line, with the footer's `ShortcutButton`: **Test speed ⌘ R**
    and **Stop ⌘ .** (esc closes an open chart drawer, or the popover when no drawer is open). `shortcutEnabled: false`
    disables the shortcut and hides the keycaps (for example while a stopped test's process is exiting): the name alone
    stays. Gallery page **Controls**.
  - In the popover, a footer's action is a `ShortcutButton` (its name and `Keycap`s, small glass chips, `Open Whole
    ⌘ ↩`, the clear ladder drawn into its padding); a card's small action is `.pill` (`Free CPU`, a glass capsule);
    a row's icon-only action is `.inlineQuietCircle` (a consumer row's Quit, in its trailing slot; the window's Reveal
    in Finder, in its chevron slot).
  - Inside a line of text, a link or a symbol is `.inline` (`InlineButtonStyle`: the clear ladder in a row's corners;
    `.inlineQuiet` is secondary until hovered): the breadcrumbs.
  - In the window's bar, `WindowBarItemStyle` (clear until pointed at) and a capsule at the bar's own size
    (`CapsuleButtonStyle.barItem`, 34 pt).
  - What opens a drawer or a row in place is `.still`: the gauge cards, the disk section, a list row.
    It doesn't dim while pressed (`.plain`'s dim flashed the disk's big numbers); it tells its label it's pressed
    (`controlPressed`), and the label keeps its hover highlight. `.still(acts: false)` is the same button while a click
    does nothing (the disk section with nothing to open): no press, no pointing hand, and still its hover and tips.
  - `HighlightFill` draws every hover, selection and press, with the one hover motion. The menu bar item is the one
    exception: it draws the selection inside the template image, which on macOS 27 is only for the panel the
    onboarding opens, or an open panel whose item is about to change width; macOS draws it for a click's session.
  Gallery page **Controls** shows every kind enabled and disabled.
- **Network:** `SpeedGauge` (the speed test's gauge: the running phase's rate and unit on the speedtest.net
  scale, its ticks in that phase's hue, the phase under it; at rest a gauge symbol (`Start` under the pointer) in an unlit ring, a `.still` button on the
  gauge cards' ladder that starts a test), `NetworkCharts` (the download and upload charts, a display in their
  directions' hues) and `NetworkAppsList` (the Apps view: the apps moving the most data both ways as compact
  `SizeRow`s, each bar split download/upload, or its one status line), switched by `DetailHeader` (Trend | Apps, shared
  with the Monitor's drawer), "Network popover" above. `SizeRow` and `ShareSegments` take a `tint` for a share without
  a category mix, or a `split` of colored parts by weight. Gallery pages **Controls** (`SpeedGauge`, the test line's
  `ShortcutButton`s), **Color** (the download and upload speed ramps, `upload`), **Lists** (`NetworkAppsList`) and **Popover** (the section
  in each state, and with its apps shown).
- **Keep awake:** `AwakeGauge` (the time left, a display, in the awake ramp), `ChoiceGrid` (a choice among a few
  values as a grid of segments: `SegmentButtonStyle`, the header's segments, filling their cells over a quiet
  surface, in one `GlassEffectContainer`) and `SwitchRow` (a setting inside a popover section: symbol on an `IconTile`, name, a line
  that may hold an `.inline` action, and the system's small switch). Gallery pages **Controls** (all three) and
  **Popover** (the section in each state).
- **Sections:** `PanelHeader` and `PanelFooter` (§2), `RowHeader` (a name left, mono stats right, or `PendingDots`
  while a value is read on demand — three 3.5 pt dots lifting in a quiet wave via `TimelineView`, static under Reduce
  Motion — or, while a long measurement hasn't reached a value, `measuring`: a still `—` in secondary, since
  `PendingDots` redraw every frame), `SegmentBar` (the
  disk bar's capsules, equatable; `count(fitting:)` gives a wider bar more segments at the popover's 5 pt pitch, never
  fewer than its 56; `lit(_:of:)` for a share of it), `DiskSection` (the popover's disk, with a segment count for
  wider bars, its used segments by category after a scan (`breakdown`, a `DiskUsedBreakdown`), and `DiskSection.Scan`: a running scan as `38.4 GB analyzed`, its share lit on the same bar, and
  `of 200 GB used · 1,398,667 items` under it, every line at its usual height).
- **Sunburst:** `Sunburst`, the disk's second view (Disk analyzer, below), from WholeKit's `DiskSunburst` layout: up
  to 5 rings around a hole of 34 % of the radius, each arc its folder's share of the folder in the hole, largest
  first clockwise from the top; an arc thinner than 0.4 % of a turn folds into its parent's one quiet `N smaller
  folders` arc (the track color), or nothing when those are too thin together. An arc takes its folder's dominant
  category's color (`WholeColors.category`, the scan's ranking), each ring `WholeOpacity.ringStep` (12 %) quieter
  than the one inside it (`WholeOpacity.ring`); a protected folder or one that couldn't be read is the uncovered
  gray. A folder's own files leave its arc's rest empty. `WholeMetrics.arcGap` (1.5 pt) between arcs and rings, the
  surface showing through. The selected arc uses the stepped category outline (§6, `WholeMetrics.arcSelection`,
  2 pt).
  The hole is the folder's name (`WholeType.label` when the hole radius is at least `WholeMetrics.sunburstRoomyHole`,
  70 pt, and `caption` below that; secondary) over its total (Mono body), a `.still` button that goes up, with
  a back chevron and the rows' hover and press in a circle. Hover mutes everything but the hovered arc and what's
  inside it (`WholeOpacity.muted`, as the disk bar) and floats its `BarTip` over the arc's middle, inside the chart.
  Hit testing is a lookup (distance, angle, a binary search of the ring). Gallery page **Sunburst**, live, with the
  header's view switch.
- **Lists:** `SizeRow`: the item's **Finder icon** (`FileIcon`, from `FileIcons`: `NSWorkspace`'s icon read and
  rendered once on a thread of its own with iCloud materialization off, cached by path for the app's life, the generic folder icon until it's ready;
  never read in `body`, where a cold icon cost a scrolling list up to 38 ms a row on the main thread, measured in
  `~/Library/Group Containers`; one read at a time, the rows on screen first; the window reads a folder's row
  icons ahead when the folder shown changes, in place of the last folder's, the model the drawer's when a scan
  finishes; an SF Symbol for what has no file of its own, such
  as hidden space), the name with a note after it (caption: secondary for `partly read` and `protected`, or
  `WholeColors.errorText` via `noteIsError: true` for `couldn’t be read` when unselected, keeping white-on-blue ink when
  selected), its share of the biggest sibling as **`ShareSegments`** (ten
  4 × 12 pt capsules, at least one lit when it isn't empty; with a mix, `SizeRow`'s `mix`, the lit ones are its
  categories' colors, largest first and System last, in proportion, and a category too small for a capsule has none; without one,
  the used blue; drawn by `SegmentBar`), the size in mono, and a chevron when it opens. 5/8 pt
  padding, 8 pt corners, 2 pt apart. Hover and press use the cards' ladder; the disk browser's selection
  is a full blue fill (`WholeColors.diskSelection`) with white text and quieter white notes and chevrons.
  Share ticks turn white on selection, retaining the size encoding; category colors return when deselected. Selection is also the keyboard navigation cue;
  there is no outline around a selected row. `Breadcrumbs`: a back chevron (`.inline`,
  ⌘[, disabled at the root), then the folders from the root to the one shown with small tertiary chevrons between, in
  the body style; the ancestors are `.inlineQuiet` links, the last is text, primary; the middle ones truncate first. `SizeRow` `.compact`, the popover's (the disk drawer):
  a 16 pt icon, 4/8 pt padding, a 56 pt size column, and the cards' 12 pt corners, as it sits 6 pt from the panel's
  edges. `SizeRow`'s `slotAction` draws an icon-only button in its chevron's slot instead of the chevron (the slot's
  width kept, so sizes line up; fading in `WholeMotion.swap`; its symbol ending on the content edge), and `hoverable: false` drops the fill of a row that
  does nothing, or is on the panel. A name or note that's shortened shows its full text in a tip (`truncationTip`); one that shows
  whole has none. `IconTile` is the icon of the panel's lists (`tiled`). `ConsumerRow`, the consumers drawer's (§4): a compact, tiled `SizeRow` with an icon-only
  Quit (`xmark.circle`) on the content edge under the pointer (`edgeAction`), its outcome as the note; its icon alone when
  there's nothing to do. Gallery page **Free**, with the live drawer for each
  resource.
- **Tips:** `TipPanel`: what's under the pointer, explained, on the popover's glass (`glassEffect`, the cards' 12 pt
  corners; glass on glass is allowed here, §3), `WholeMetrics.tipPadding` (8/12/8/12) inside, one line or wrapping up
  to 320 pt via `BoundedTipLayout` (ignoring small overlay anchor proposals so short tips shrink-wrap and multi-line
  tips grow cleanly to their wrapped height), placed by the view that shows it on hover. `BarTip`, a hovered part of a bar, in one line: a `Swatch` and the part's
  name in the label style, secondary, then its size in Geist Mono at `WholeType.Mono.body`; nothing else. `FactsTip`, the footer's status explained: a fact a line in mono
  caption, primary, and a secondary footnote, no title (the status is right under it). `.wholeTip(_:mono:)`: Whole's
  own tooltip, after the pointer rests 0.5 s, for anything a sentence or a path explains (Quick Clean estimates, a path). It
  never covers what it explains: it sits 6 pt above it, or below when there's no room above, and stays inside the
  window or panel (`tipBounds()` on their root), shifted left when it would run off the right edge; it goes as soon as
  the pointer leaves. Never on a menu button: AppKit's menu tracking takes the hover, so the tip stayed (the Rescan
  menu has none; its items say what it does). Debug: `-WholeDebugTips YES` shows every tip at once.
  In the new window header, `headerTip` uses that same delay and centers an opaque, shadowed label with
  the shortcut above its control. The scan status fades while the tip is open. The selected view and
  Close Search skip the hint. The agent button keeps its own speech bubble.
  **The system tooltip (`.help()`) only labels an icon-only button** (Back, a close ×). Gallery page
  **Sections**.
- **Metadata:** `Text(mono:_:)` at a `WholeType.Mono` style: a line of facts, all in Geist Mono with narrowed spaces,
  so a sentence WholeKit wrote reads like `205 GB used of 245 GB`.
- **Progress:** a scan's progress is the `DiskSection` itself (`DiskSection.Scan`), never a bar of its own, and the
  drawer's and the header's Stop. There's no path ticker (§11).
- **Notices:** `Banner`, in a **quiet box** (`quietBox()`, shared with `PermissionRow`: the surface fill and a
  hairline, never tinted, the cards' 12 pt corners, the 14 pt section inset at its sides and 12 pt above and below, so
  a capsule on its right sits as far from the right edge as from the top and bottom). A symbol in the box's 28 pt
  symbol column, in the headline size, **centered on the text** (one line or two): Whole's own warning or error, an
  outlined exclamation circle in `WholeColors.warning` or `WholeColors.error`, or the info circle, secondary, one
  family told apart by glyph and color (a `PermissionRow` puts the permission's symbol there). The heading in the title
  style (or `WholeColors.errorText` for `.error`), 2 pt above its optional second line (caption, secondary,
  `WholeColors.errorText` for `.error`, or the warning's text step for a permission's action hint). 10 pt between the symbol and the text (and at least
  that before the action), and a secondary capsule only when there's something to do: the same `Allow…` in both. `.toast`: a glass capsule at the bottom center for a moment's
  confirmation (`Path copied`), 2 s, announced to VoiceOver; never for something the user has to act on.
- **Empty sections** use SwiftUI's `ContentUnavailableView` with our fonts.
- **Onboarding:** `AppIconTile` (the app icon at 68 pt in a 92 pt tile with 24 pt corners, the hover fill, a
  hairline and a soft shadow); `PageDots` (a 16 × 6 pt pill for the current page, 6 pt dots
  in the track color for the others, 6 pt apart, the pill's width animated); its buttons are `CapsuleButtonStyle` (Controls); `AnyTransition.onboardingPage` (one page leaves, then the next arrives); `PermissionRow`
  (laid out as a `Banner`: the permission's symbol, its name in the title style, a caption hint in the warning's text
  step while there's something to do, `WholeColors.errorText` via `.error` when access couldn't be checked, and Allow…,
  or a green "✓ Allowed" once it's on, fading together with the hint via `WholeMotion.swap`); `MenuBarPreview` (the top
  right of a screen on the wallpaper, the ring highlighted and the panel hanging from it at 1.2 times its size, with the
  chosen tools and look and example readings; only its tabs take clicks, and no keys: `isPanelPicture`);
  `ToolChoices` and `AppearanceChoices` (the tools' switches and the look's swatches, rows for `OnboardingCards`, a card each);
  `ProtectedFoldersPicture` (Messages, Mail and Safari, locked, then measured once access is there; example sizes);
  `GuidePicture` (a picture on the guides' wallpaper);
  `AppTile` (the app's icon at 32 pt and its name on an opaque tile, 48 pt tall, card corners, a hairline: one
  object in the guide, in flight and as the drag image); `GuideCard` (the System Settings card: `↑` and the
  instruction in the title style, an optional quieter second line under it, a close `×` (a quiet icon-only capsule),
  and the tile `edgeInset` from its sides, so its corners are concentric with the card's 18 pt ones); `SwitchRing`
  (around a switch in System Settings: the appearance choices' ring, landing on it, with a pulse that keeps leaving). Gallery page **Onboarding**, with a live onboarding whose
  buttons move between the pages, each page at the window's size, and a reversible permission grant specimen.
- **Guardrails:** `make lint` runs `scripts/lint-design.sh`, which fails on `.buttonStyle(.plain)`, `.help(`,
  `.fontDesign(`, direct `.glassEffect(` or `GlassEffectContainer` outside `Design/Surface.swift` and
  `Design/Gallery.swift`, and, outside `App/Sources/Design`, a weight set by hand or a literal `cornerRadius:` (a
  justified exception says `// design-lint: allow (why)` on its line). `DesignPaletteTests` checks the contrast of every
  color that paints text (§6).
- **When a primitive changes,** its call sites, its Gallery page, this reference and the design index change in the same
  commit.

### Appearance and concentric corners

`WholeAppearance` persists `WholeCornerStyle` and `WholeSurfaceStyle`. Hosting roots observe its theme;
views read `wholeTheme` from the environment. Gallery can override that environment for specimens.
Settings’ appearance pickers (`AppearanceModePicker`, `CornerAppearancePicker`, `SurfaceAppearancePicker`) share
`AppearanceTiles`: Color Scheme's tiles are `MiniWindow`s in that color scheme, Corners' `MiniCard`s in that theme and
Surface's discs drawn by the real surface; selecting one updates the shared appearance live.
`WholeAppearance` also persists `WholeAppearanceMode` (System, Light, Dark) and applies it to the app.
Two surface styles, Liquid Glass and Classic (`SurfaceStyle`), both drawn only through `wholeSurface` /
`WholeGlassContainer` (Surface.swift) and, for the AppKit panels, `PanelSurfaceView`, which follows the style through
`WholeAppearance.surfaceStyleDidChange`. The Gallery's panel specimens use `wholeSurface(.panel, in:)` too.

`CornerMetrics` in WholeKit derives cards from panel radius minus the 6 pt edge inset, the window bar's corners
from its items' plus its padding, and keycaps and segment interiors from their enclosing controls.
Squircle uses capsule controls (panel 18, card and control 12, row 8); Geometric uses tight continuous rounded
rectangles (panel 12, card and control 6, row 4, compact controls 4, micro 3: tightened from 14/8/6 so it reads as
geometric rather than as a slightly less round Squircle). Use `theme.shape(role)`
for clipping, glass, highlights, content shapes, and focus rings. Static metrics remain compatibility tokens.
The popover header has a uniform 6 pt inset and 24 pt section controls.

`SegmentedControl` keeps all choices visible. It shares the track, selection fill and label style of the
expanding control, at a header tab's size: 24 pt options (`SegmentButtonStyle.gridRowHeight`) in `WholeType.label`,
28 pt overall like a capsule button, since at the detail size it read cramped standing on its own. With `equalWidths`,
its segments divide the available width equally so stacked controls line up. Both follow the Surface choice like
the header's tabs: the track is the control surface (`wholeSurface(.control)`: Liquid Glass, or Classic's fill and
hairline) and the selection the tab's capsule. All three pick an option as the pointer goes down, as AppKit's tabs
and segmented controls do; the button's own action stays for the keyboard and VoiceOver.
`ExpandingSegmentedControl` is the popover's quiet Trend | Apps (`DetailHeader`): 20 pt tall overall
(`PanelGrid.detailControlHeight` 16 pt + 2 pt `segmentInset`, `PanelGrid.detailControlPadding` 7 pt horizontal,
`WholeType.unit` 11 pt medium), aligned to the 12 pt `DetailHeader` title's first text baseline. Its options keep their order
(Trend, then Apps). Closed, only the selected one shows, on the trailing edge (the content edge) whichever it is: the
control slides sideways so that option ends there. Under the pointer it opens to its full width on that same edge, so
the other option appears in its own place: with Trend selected, Trend moves left and Apps appears on its right; with
Apps selected, Trend appears on its left (`WholeMotion.expand`). The options are clipped to the track as it's drawn, so the other option is uncovered and covered by the track's edge, never showing outside it (an earlier fade let it appear where the pill wasn't yet).
While it's open the options hold still and a pick only slides the selection, so it stays open under the pointer. It's
quiet like the header's tabs (the control surface as its track, the tab's capsule as its selection, primary ink), never the contrast fill,
which pulled the eye from the values. Every option is always laid out, so its size never changes; the options' places
are worked out from their measured widths, never measured in place, so the labels, the selection and the track move on
one value. Nothing animates until it has been measured once, so it appears in place. (Earlier versions animated the
options' widths in a glass track, and measured the options' places while sliding them: either way the labels and the
track came apart mid-way.) The Monitor's drawer keeps one `DetailHeader` through a Trend/Apps switch (only its title
changes), so the control isn't rebuilt under the pointer.
All three controls move a single selection background with `WholeMotion.expand` and switch immediately with
Reduce Motion. Fixed segments and `SectionSwitcher` resolve the selected label's bounds in the row.
`ExpandingSegmentedControl` uses its existing measured sizes so its track, labels and selection stay together.
The header moves one glass capsule (no glass container: nothing else in it is glass), or one solid capsule in
Classic. The fixed and expanding controls move the selected fill on their glass track. Across these controls
and the window bar, hovering brightens the label only. Pointer and keyboard selection share one moving
background, so no hover fill disappears on press. The Gallery's
**Controls** page shows all three. `ChoiceGrid` uses glass tiles with contrast selection and an optional
double-selection callback. Shortcut hints use one `Keycap` container for the entire combination;
the shortcut recorder uses the same keycap while idle.
