# Design history

[Whole design system](README.md)

These alternatives explain past choices. Use the current component and surface guides when building a view.

## 11. Tried and rejected

These are kept so they aren't tried again without a reason:

- **Vertical dividers between the gauge cards** (twice): they clash with the cards' highlight.
- **A dual-axis chart** (load and temperature on one plot): it misreads. It's now small multiples.
- **All-gray charts and breakdowns:** too neutral. Load is blue and temperature orange.
- **Several hues for the memory breakdown:** it's shades of one hue.
- **A thermometer icon** in the gauges: noise.
- **Plain SF Pro with the system text styles** (Large Title 26 pt for the disk, Title 1 22 pt in 88 pt gauges):
  the numbers and the disk headline outweighed everything else. It's SF Pro Rounded on a fixed, smaller scale.
- **The dataviz reference palette** (`#2a78d6` blue, `#eb6834` orange, `#1baf7a` aqua): not pleasing in the
  popover. It's the system's hues a step softer, and full strength for disk space (§6).
- **Repeating the value now in the trend headers:** it's the average and peak instead.
- **Averages, peaks, axis labels and end dots all at once:** too much. It's one number line per chart.
- **A popover centered under its item** (and, before that, right-aligned): neither is how macOS drops its own
  menu bar panels. It hangs from the item, its content on the icon's edge.
- **Taller and slimmer header and footer** (12/10 pt and 8/6 pt above and below): too tall, then cramped. It's
  10 pt above and below both.
- **Gauge numbers that switch at once** (to save energy): they looked cheap next to the easing ticks. They roll;
  the cost is measured in Motion.
- **A time axis fitted to the readings there are:** a short history filled the width, and the caption had to give
  exact ages (`4 min 59 s ago`, `21 s ago … 14 s ago`). The axis is a fixed three minutes ending now.
- **A crosshair that follows the pointer freely:** with few readings it marked moments between them. It snaps to
  the nearest reading.
- **Moving the glass into SwiftUI** to fix the expand animation: not needed. Pinning the content to the top at
  the panel's height fixed it.
- **The onboarding inside the main window** (its sidebar hidden, at the main window's size): too big and empty for
  a few short pages. It has its own small window.
- **An onboarding that only asked for Full Disk Access:** nobody was told about the tools or the look, and Quick
  Capture asked for Screen Recording at its first use. The tools, their permission and the appearance have a page each.
- **Cards and tiles in the onboarding** (a tall picture per tool, Settings' appearance cards at 560 pt): boxes inside
  boxes, clumped, and nothing showed what a choice changed. The pages have short rows, a card each, beside one large picture that follows them.
- **Segmented controls for the look in the onboarding:** a form. Swatches show each choice as what it is.
- **A last page of tips** ("Click the ring", "Open Settings"): generic.
- **A last page touring the tools on the live panel:** a second Tools page, empty on a new Mac. It shows the one thing to
  remember: a click on the ring opens the panel.
- **One card around all of an onboarding page's rows:** each row is a choice of its own, so each has its own card.
- **A sentence under every onboarding title and row:** too much to read. The headline says it, and changes with the tool
  under the pointer.
- **Apple's blue default button and a plain cross-fade for the onboarding:** too stock. Its
  primary is a contrast pill with an arrow.
- **Onboarding pages that blur over each other, in a window growing with them:** two pages readable at once. One leaves,
  then the next arrives.
- **A hero card for a window's state** (a lit gradient card, a glassy orb, a round glowing button): loud and not native. Empty sections are `ContentUnavailableView`; a scan shows its progress in place.
- **A big tick ring as the scan's progress:** acceptable but disliked. The disk bar fills (`DiskSection.Scan`).
- **A disk bar that stays used / purgeable / free after a scan** (the M3 decision, #35): a category split was put
  off because it needed a root-to-category map that only a whole-disk scan fills, and M4a's rule groups to name the
  categories. Revisited at the maintainer's ask: categories are path rules of their own (`DiskCategoryRules`, not
  M4a's cleanup rules), a home scan's bar shows the rest as Not scanned instead of leaving it unexplained, and the
  used segments are now split by category (Disk analyzer).
- **Uncovered space counted as System** (after a home scan, everything outside the home folder): simpler, but it
  calls the apps and the rest of the disk System. It's its own gray part, Not scanned or Hidden.
- **A scan of the home folder, the window's default, with the startup disk beside it** (Scan Home Folder and Scan
  Macintosh HD, and a menu on Rescan for either): after a home scan the bar showed the rest of the disk, 116 GB on
  the maintainer's Mac, as Not scanned, and two scans asked a question the user can't answer. The window scans the
  startup disk alone; the home folder's folders are in the list and at the top of the drawer.
- **The scan root's five largest folders in the drawer, for a scan of `/`:** `Users` first, which is only the way to
  the home folder. The path to the home folder is opened instead (`DiskBrowser.largestFolders`).
- **A legend of the category colors** (a dot, a name and a size per part, under the window's bar and in the popover's
  drawer, then moved to the bottom): it wrapped onto a second line in the window's default width and in the drawer,
  and dropping sizes or names to fit made it say less; either way it added a line of clutter. The bar explains its
  parts on hover instead (`BarTip`).
- **The popover's 56 segments stretched across the window:** each wider than tall, they round into dots. A wider bar
  has more segments instead.
- **Filling the list in as folders finish while scanning:** the scan sends the tree only at the end. The last list
  stays dimmed under the progress instead.
- **Tinted banners** (a tinted card with a symbol tile, or glass with a colored edge): busy. Banners are System
  Settings' quiet box.
- **The system's multicolor warning triangle in banners** (`exclamationmark.triangle.fill`, yellow): stock, and a
  color outside Whole's palette. The warning symbol is the outlined exclamation circle in the warning color, the info
  circle's family.
- **Size bars in list rows** (thin capsules against the biggest sibling): disliked. Rows show ten small segments.
- **Colored squircle icons per folder, and a fill behind the row as its share:** passed over for Finder's own icons
  and the segments.
- **SF Mono, then Menlo, for metadata:** Menlo looked better than SF Mono next to SF Pro Rounded; Geist Mono
  replaced Menlo at the maintainer's pick.
- **Mono values with rounded words in one line** (`210 GB` mono, `used of` rounded), and Geist Mono's full-cell
  space: two faces in one small line looked off, and the 0.6 em space opened holes. Whole lines went mono with
  0.3 em spaces.
- **A title bar strip always shown in full screen** (opaque, and twice as tall with the toolbar): it took room from
  the content. It hides until the pointer reaches the top. A fade in over the content was tried too: it should
  slide and push the content down, as Helium's toolbar does.
- **A path ticker while scanning** (`ScanStatus`: the folder being read, in the window's header beside Stop, then at
  the end of the disk section's counts line, and beside the drawer's Stop): in the header it pulled the eye to the
  corner, and anywhere it was a line that never stopped changing. The disk section's figures and counts say enough;
  it's gone.
- **A two-line bar tip with what the part is a share of** (`of 401 GB used`): more than a hover needs; the line under
  the bar says the total. It's one line, the part's name and size.
- **Fading the headline out under the bar's tip** (the tip on the headline's line): it hid the figures the user was
  reading, in the window and the popover. The tip floats over them as glass, and they stay.
- **A notice's symbol on its first line** (top-aligned): it looked off beside two lines. It's centered on the text.
- **A breadcrumb, a sidebar item or a selected card set in a heavier weight:** selection is the fill and primary
  ink, so nothing changes width as it's selected.
- **A footer that lists every fact** (`541 folders couldn’t be read · 3 other items couldn’t be read · 12.3 GB an…`,
  `Scanned on 25 Nov 2026 at 22:25 in 41 s`): too much text, and it truncated. It's one status with the facts on
  hover, and a short time.
- **Standard macOS buttons in the window** (the M3 rule, "in the window, actions are standard buttons", and Rescan as
  a pull-down `Menu`): next to the onboarding's capsules they looked off, Reveal in Finder sat wrong on either side of
  the detail, and their heights didn't line up with the header. Every window action is a `CapsuleButtonStyle`
  capsule.
- **A sidebar in the window:** first the system's (`NavigationSplitView`, `NSSplitViewController`), full height with the
  accent-colored selection, then a floating glass one with a toggle (⌘B). With four or five pages it was a 208 pt column
  mostly empty, it kept the window from fitting half a screen, and the page still needed a footer for its actions. The
  window's bar does both.
- **Sparkles for Agents:** the symbol every AI feature has, and it says nothing. `terminal` is where they're used.
- **Pushing the window's content down for the full-screen title bar** (a custom reveal that slid the strip and padded
  the content by its height, as Safari and Helium do): the page jumped on every reveal, its bottom was cut off, and its
  header could stay under the menu bar. macOS's own `.autoHideToolbar` slides the strip over still content.
- **A window as large as the screen.** With one column everything stayed small in the middle; with columns and text that
  grew in steps the rows got too long to read; and with the bar raised to keep the page together, it floated over nothing.
  The window has one size instead.
- **Placeholder pages for unbuilt tools** (Cleanup and Applications under Clean, with a `Planned` tag and a page
  saying what they would do): noise for something you can't use. A tool joins when it
  ships.
- **A free-space summary at the old sidebar's bottom** (the startup disk's name, `87.3 GB free` and a
  bar, over a divider above Settings): clutter. Navigation moves between pages; the Disk page already says it.
- **The page's title and subtitle on the traffic lights' row:** two lines in the title bar's height pressed the
  title against the window's top edge. The title sits under the title bar.
- **Actions on the traffic lights' row:** putting a page's actions (the Disk view switch and Rescan/Stop) up in the
  title bar band left them stranded far from the page title and content. The title bar band stays empty apart from the
  traffic lights; page actions sit on the page title's row on the right, vertically centered on
  the title and status block.
- **Settings' groups beside their descriptions from the large step**, and steps taken from the page's own width: the
  page switched between one and two columns, and every text resized, as the old sidebar hid or showed. Settings is one
  column at every width.
- **Corner previews as a glass panel with a "Button" and an "A | B" control:** read as a mock-up, not a look.
  Then too-detailed miniatures of the Disk window (traffic-light colors, a 48-capsule disk bar, share bars) read as
  noise at that size, and a 1.5 pt ring in the primary ink around the chosen one was too strong. Now a skeleton of
  the Disk window, and the selected fill.
- **One width for everything in a column** (titles, cards, charts and tiles all on the same edges): flat and
  unfinished, nothing to tell text from an area. Text and areas now sit on two lines (§9, "Text line and surface
  line").
- **Settings' appearance pickers stacked, each on three columns:** Color Scheme across the column with Corners and
  Surface side by side, each on its own tiles, reads as System Settings does and takes half the height.
- **Plots and the cores' blocks hanging out to the popover's surface edge**, past their own labels: they read as
  misaligned, not structured. In the popover only a fill that holds text (a card, a row's highlight) sits there.
- **A selected-fill box around each appearance choice, inside its card:** heavy boxes in a box. The chosen picture
  has a ring instead, as System Settings does.
- **A 14 pt step between a card and the text line in the window:** a deep indent. Then 10 pt, until the
  window's bar, whose edge under them made any step look wrong: cards are flush now. And 10 pt inside them too: the appearance tiles' rings touched the cards' edges; every card holds
  its content 16 pt in (`windowCardInset`).
- **A pale lavender gradient behind the appearance pictures, then a flat gray one, and a painted "glass" disc:**
  muddy, then lifeless, and a fake of the real material. The backdrop is a macOS-style blue wallpaper; the Surface
  disc is drawn by the real surface.
- **Appearance tiles with the Disk window drawn in each, stretched to fill their card:** large, busy pictures. Then
  compact tiles at their own size: they left most of the Color Scheme card empty. The tiles fill their card at one
  height, and the picture on each stays small, as System Settings draws its own.
- **Quick capture's steps as symbols on the appearance wallpaper:** the wallpaper meant nothing there. Then
  a gray tile beside two desktops, with a dimmed window of gray lines: muddy, and nothing tied one step to the next. Then
  quiet gray tiles with a booking code selected and pasted in a field: bland, and unlike every other picture in the
  window.
- **A darker fill while a control is held** (14 %, 70 % on a primary capsule): clicks read as a flash. Held looks
  like hovered.
- **Settings' title fixed above a scroll view:** the content was cut off at a hard line under it. Pages that scroll
  scroll their title and fade out under the title bar.
- **Network charts as buttons** (a click on a chart opening its direction's apps, with the cards' hover and selected
  fills on the chart and an `Apps ›` disclosure beside its title): the fills sat heavily on a plot, the disclosure
  read as clutter, and it was a second way to open a detail next to the Monitor's. The Network uses the Monitor's
  Trend | Apps switch (`DetailHeader`).
- **A half-tile hover band on the Awake wheels** (each half of a duration wheel lighting up as its button): a hard
  edge across the glass. The tile hovers as a whole; the half under the pointer only lights its chevron's capsule.
- **A separate Clean tab (`⌘4`) and Clean shortcut (`⌘K`) in the popover** (with a duplicated disk headline, bar, and
  low-disk warning): Clean belongs with Disk. Its summary lived on top of the Monitor's Disk
  drawer and inline on the window's Disk page, without repeating `DiskSection` or adding a fourth tab or page.

- **The Clean summary as a titled block of rows** (`Clean` … `Checked 9 min ago`, `Ready to clean` … `71.4 MB`, then the
  groups and `4 cache groups skipped because their apps are open.` as loose lines): four facts scattered over both edges, with nothing leading. It's
  one phrase and its caption now.
