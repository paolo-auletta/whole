import AppKit
import SwiftUI
import WholeKit

// The design system's tokens: type, color, fills, inks, opacities and metrics (docs/design/README.md, "Design system").
// Every view in the popover and the window takes its fonts, colors and shared sizes from here, never a literal of its
// own (`scripts/lint-design.sh` checks the commonest slips).

/// The type scale, in SF Pro Rounded: the system font's rounded design, softer next to the round gauges. Fixed sizes in
/// a short ladder (24, 19, 17, 13, 12, 11, 10 pt), so a gauge, its number and its name read as one unit, and the disk
/// headline sits at the gauges' size instead of above it. Human UI copy uses one of these: names, headings, statuses,
/// timestamps, explanations, and error or warning messages. Structured data and technical readouts use `Mono` (below).
/// A weight is never set by hand: a style that needs another weight is a style of its own here (`emphasis`, `strong`,
/// `chevron`).
enum WholeType {
    /// An onboarding page's title ("Pick your tools"; 24 pt, semibold). The onboarding only: it's the one
    /// place a page leads with a sentence.
    static let display = font(24, .semibold)
    /// The numbers a view is about: a gauge's percentage and the free disk space (19 pt, semibold).
    static let value = Scale().value
    /// The title of an empty section in a window (`ContentUnavailableView`'s, "No Scan Yet"; 17 pt, semibold). Window
    /// only: the popover's biggest text is `value`. Also a quiet box's symbol (`Banner`, `PermissionRow`).
    static let headline = Scale().headline
    /// The header and section titles, a notice's heading, and a figure that leads its words
    /// ("2.8 GB purgeable") (13 pt, semibold).
    static let title = Scale().title
    /// The body size, medium: a capsule's label, and the current crumb (13 pt, medium).
    static let emphasis = Scale().emphasis
    /// Words beside a value ("available", "purgeable"), a list's rows and the window's bar (13 pt).
    static let body = Scale().body
    /// Gauge names, chart and row headers (secondary), a popover detail's title (primary), detail keys, human status
    /// and error lines, and a popover footer's action (12 pt, medium). Statuses with digits use `.monospacedDigit()`.
    static let label = Scale().label
    /// The label size, semibold: a confirmation ("✓ Allowed") and the symbol in an action (a capsule's arrow, a close
    /// ×) (12 pt, semibold).
    static let strong = Scale().strong
    /// The `%` after a gauge's percentage, a keycap's key, and a detail header's compact mode switch (11 pt, medium).
    static let unit = Scale().unit
    /// Every navigation chevron: a row's, a menu's, the breadcrumbs' Back and their separators (11 pt, semibold). One
    /// size and weight, so the glyphs that say "go" read as one family; their buttons keep their own hit areas.
    static let chevron = Scale().chevron
    /// Secondary words in Rounded: a row's note, a notice's or a permission's second line, the detail's note, the
    /// memory legend's names (11 pt).
    static let caption = Scale().caption

    private static func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }

    /// The styles at a scale (`EnvironmentValues.wholeTypeScale`): the same ladder, every size times it, so what's under
    /// it grows as one. The app reads 1, the styles above.
    struct Scale: Equatable {
        var factor: CGFloat = 1

        private func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
            .system(size: (size * factor * 2).rounded() / 2, weight: weight, design: .rounded)
        }

        /// A window page's title: the header's (`WindowSectionHeader`), under the title bar, 22 pt semibold at
        /// regular size.
        var pageTitle: Font { font(22, .semibold) }
        /// A group's title on a window page (Settings' Appearance, Permissions), 15 pt semibold at regular size.
        var groupTitle: Font { font(15, .semibold) }
        var value: Font { font(19, .semibold) }
        var headline: Font { font(17, .semibold) }
        var title: Font { font(13, .semibold) }
        var emphasis: Font { font(13, .medium) }
        var body: Font { font(13) }
        var label: Font { font(12, .medium) }
        var strong: Font { font(12, .semibold) }
        var unit: Font { font(11, .medium) }
        var chevron: Font { font(11, .semibold) }
        var caption: Font { font(11) }

        /// A Mono style at this scale.
        func mono(_ style: Mono.Style) -> Mono.Style { Mono.Style(size: (style.size * factor * 2).rounded() / 2) }

        /// A size (an icon's, a row's padding) at this scale, to the whole point.
        func scaled(_ value: CGFloat) -> CGFloat { (value * factor).rounded() }
    }

    /// Every style, largest first, with a sample of what it sets, for the Gallery's Type page.
    static let catalog: [(name: String, font: Font, sample: String)] = [
        ("display · 24 semibold", display, "Pick your tools"),
        ("value · 19 semibold", value, "35.8 GB"),
        ("headline · 17 semibold", headline, "No Scan Yet"),
        ("title · 13 semibold", title, "Alex’s MacBook Air · 2.8 GB"),
        ("emphasis · 13 medium", emphasis, "Scan Macintosh HD"),
        ("body · 13", body, "available · Library"),
        ("label · 12 medium", label, "Using the most CPU · Scanned 1 day ago · Couldn’t scan"),
        ("strong · 12 semibold", strong, "Allowed →"),
        ("unit · 11 medium", unit, "% ⌘ ↩"),
        ("chevron · 11 semibold", chevron, "›"),
        ("caption · 11", caption, "Mail, Messages and Safari data are left out"),
    ]

    /// Structured data and technical readouts in Geist Mono: measurements, stats, rates, sizes, counts, temperatures
    /// and units; file paths; chart time axes and hover ages; `FactsTip` detail lines; version stamps. Never human UI
    /// copy: drawer headings, statuses, timestamps outside a chart, and error or warning messages use Rounded. One
    /// face per text run: a run is all Mono or all Rounded, never both. A name-and-value row (`RowHeader`, `SizeRow`,
    /// the memory legend) pairs a Rounded name with a Mono value, each its own run. Set through `Text(mono:_:)`, which
    /// narrows the face's space (`space`). Half a point under the Rounded size each stands in for, which matches their
    /// x-heights. Geist Mono ships inside the app (`Contents/Resources/Fonts`, SIL OFL 1.1) and is registered for this
    /// process the first time a style is used, so nothing is installed on the Mac.
    enum Mono {
        /// For `body` lines: a value that leads a small panel (a `BarTip`'s size).
        static let body = Style(size: 12.5)
        /// For `label` lines: stats in a row header, sizes in a list, a version stamp.
        static let label = Style(size: 11.5)
        /// For `caption` lines: the disk's used and total, a gauge's temperature, legends' amounts, paths, a tip's
        /// structured facts, a scan's counts.
        static let caption = Style(size: 10.5)
        /// For `micro` lines: the time axis.
        static let micro = Style(size: 9.5)

        /// Every style, largest first, with a sample, for the Gallery's Type page.
        static let catalog: [(name: String, style: Style, sample: String)] = [
            ("Mono.body · 12.5", body, "85.9 GB"),
            ("Mono.label · 11.5", label, "peak 83% avg 22% · 38.1 GB · Whole 0.1.0"),
            ("Mono.caption · 10.5", caption, "205.1 GB used of 245.1 GB · ~/Library/Developer"),
            ("Mono.micro · 9.5", micro, "3 min ago · now"),
        ]

        /// A space's width, in ems. Geist Mono's is a whole cell (0.6 em, three times SF's 0.2), which opens a gap in
        /// `210 GB` and between words; 0.3 em keeps the rhythm of a mono line and closes it.
        static let space: CGFloat = 0.3

        struct Style {
            let size: CGFloat
            /// A narrowed space at this size, in points: the gap between two mono texts side by side (a stat's label
            /// and value).
            var spaceWidth: CGFloat { WholeType.Mono.space * size }
            var font: Font {
                GeistMono.register()
                return .custom(GeistMono.regular, fixedSize: size)
            }
        }
    }
}

extension Text {
    /// `text` in Geist Mono at `style`, its spaces narrowed to `WholeType.Mono.space`. Every mono text goes through
    /// here, so none keeps the face's full-cell space.
    init(mono text: some StringProtocol, _ style: WholeType.Mono.Style) {
        var styled = AttributedString()
        for (index, part) in text.split(separator: " ", omittingEmptySubsequences: false).enumerated() {
            if index > 0 {
                var space = AttributedString(" ")
                space.kern = -(GeistMono.spaceWidth - WholeType.Mono.space) * style.size
                styled += space
            }
            styled += AttributedString(String(part))
        }
        styled.font = style.font
        self.init(styled)
    }
}

extension Text {
    /// A measurement in Geist Mono with its unit quieter: `235.9` then `GB`, `12` then `%`, `1.2` then `MB/s`. What
    /// follows the last digit is the unit; with no digit (`—`) it's all the value.
    init(figure text: String, _ style: WholeType.Mono.Style, unit: Color = .secondary) {
        guard let last = text.lastIndex(where: \.isNumber), text.index(after: last) < text.endIndex else {
            self.init(mono: text, style)
            return
        }
        let value = String(text[...last])
        let rest = String(text[text.index(after: last)...])
        self.init("\(Text(mono: value, style))\(Text(mono: rest, style).foregroundStyle(unit))")
    }
}

/// The bundled Geist Mono face, by PostScript name. Only the regular weight: every metadata line uses it.
enum GeistMono {
    static let regular = "GeistMono-Regular"
    /// Its space's advance, in ems (600 units of 1000): every glyph is one cell.
    static let spaceWidth: CGFloat = 0.6

    /// Registers the bundled faces (every `.ttf` in `Resources/Fonts`) for this process, once. A face that can't be
    /// registered (missing from a bundle) leaves SwiftUI's fallback, the system font, rather than failing.
    static func register() { _ = registered }

    private static let registered: Void = {
        for url in Bundle.main.urls(forResourcesWithExtension: "ttf", subdirectory: "Fonts") ?? [] {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }()
}

/// The fills that mark state on a plain surface: the text color at a low opacity, so they work on glass and on a
/// window's background, light or dark. Every highlight (hover, selection) takes its fill from one of the two ladders
/// below (`clear`, `contrast`) and draws it through `HighlightFill`; on a capsule-family control the fill is
/// drawn over its Liquid Glass (`CapsuleButtonStyle`), and a disabled control is its glass alone (docs/design/README.md,
/// "Design system").
enum WholeFill {
    /// Under the pointer, on what's clear at rest (a card, a row, a quiet button) (4.5 %).
    static let hover = Color.primary.opacity(0.045)
    /// What's selected: a gauge card with its trend open, a row, the bar's page (8 %).
    static let selected = Color.primary.opacity(DesignPalette.controlFill)
    /// A quiet surface that's not a state: a quiet box (`quietBox()`), the app icon's tile, the onboarding preview's
    /// menu bar strip (4.5 %, the hover fill's value).
    static let surface = Color.primary.opacity(0.045)
    /// A primary capsule (the onboarding's Continue): filled in the text color, so white on dark and black on light, a
    /// touch under full strength at rest, full under the pointer and while held. Both are one concrete
    /// color (`textColor`, opaque) at an opacity, never the bare `Color.primary`: inside a `glassEffect`, SwiftUI draws the
    /// bare semantic style as vibrant glass content (a dark, see-through pill), and a switch between the two isn't a
    /// color change, so it can't fade.
    static let contrast = contrastInk.opacity(DesignPalette.contrastFill)
    static let contrastHover = contrastInk.opacity(1)
    /// A destructive capsule (Give Access), at rest and under the pointer.
    static let destructive = WholeColors.critical.opacity(0.16)
    static let destructiveHover = WholeColors.critical.opacity(0.26)
    private static let contrastInk = Color(nsColor: .textColor)

    /// A control's state, for the ladders.
    struct State {
        var hovered = false
        var pressed = false
        var selected = false
        var enabled = true
    }

    /// The ladder for what's clear at rest (a card, a row, an inline button, a shortcut button, and
    /// over its glass a secondary or quiet capsule and a pill): clear, hover under the pointer and while held, selected
    /// when selected (over hover). A click never darkens anything: holding a control keeps it as it is under the
    /// pointer. Disabled, it stays clear.
    static func clear(_ state: State) -> Color {
        guard state.enabled else { return .clear }
        return state.selected ? selected : state.hovered || state.pressed ? hover : .clear
    }

    /// The ladder for a primary capsule, over its glass: the contrast fill, full under the pointer and while held.
    /// Disabled, it's clear: the glass alone with `WholeInk.disabled`, as every disabled capsule, not a faded black
    /// pill.
    static func contrast(_ state: State) -> Color {
        guard state.enabled else { return .clear }
        return state.hovered || state.pressed ? contrastHover : contrast
    }

    /// The ladder for a destructive capsule: a red wash, deeper under the pointer and while held.
    static func destructive(_ state: State) -> Color {
        guard state.enabled else { return .clear }
        return state.hovered || state.pressed ? destructiveHover : destructive
    }

    /// A card's or a row's fill for its state (`clear`); `pressed` from the `.still` button around it
    /// (`EnvironmentValues.controlPressed`).
    static func highlight(selected: Bool, hovered: Bool, pressed: Bool = false) -> Color {
        clear(State(hovered: hovered, pressed: pressed, selected: selected))
    }

    /// Every fill, for the Gallery's Color page.
    static let catalog: [(String, Color)] = [
        ("hover · surface 4.5 %", hover), ("selected 8 %", selected),
        ("contrast 88 %", contrast), ("contrastHover 100 %", contrastHover),
        ("destructive 16 %", destructive), ("destructiveHover 26 %", destructiveHover),
    ]
}

/// The opaque fills used by the Classic surface style (`SurfaceStyle.classic`, `wholeSurface(_:in:active:)`): solid
/// system-adaptive surfaces framed by `WholeColors.hairline`, with no translucency.
enum WholeSurface {
    /// A floating panel, popover preview, tip or toast: the window's own background.
    static let panel = Color(nsColor: .windowBackgroundColor)
    /// The window's floating bar: the window's own background, a step toward the text's color.
    static let bar = Color(nsColor: .windowBackgroundColor).mix(with: .primary, by: 0.06)
    /// A card or wheel sitting on a panel or window: the quiet surface fill.
    static let card = WholeFill.surface
    /// A capsule, pill, segment or segmented-control track.
    static let control = Color.primary.opacity(0.06)
    /// A shortcut keycap.
    static let keycap = control
    /// A micro tile (CPU cores, memory blocks).
    static let micro = WholeFill.surface
}

/// The text inks (docs/design/README.md, "Typography"): primary for values and what's selected, secondary for names,
/// notes, a transient state and anything disabled. Tertiary reads at about 2:1, so it's for glyphs (a chevron, an
/// info symbol), never words (`DesignPalette.secondaryInk`).
enum WholeInk {
    /// A name or symbol that's secondary at rest and primary while its item is selected (a gauge card's name, a
    /// page in the window's bar): selection is the selected fill and this, never a weight change.
    static func quiet(selected: Bool) -> HierarchicalShapeStyle { selected ? .primary : .secondary }
    /// A disabled control's label: secondary, still readable (`DesignPalette.quietContrast`).
    static let disabled = HierarchicalShapeStyle.secondary
    /// A control's label: primary, or `disabled`.
    static func label(enabled: Bool) -> HierarchicalShapeStyle { enabled ? .primary : disabled }

}

/// Opacities that aren't a color's.
enum WholeOpacity {
    /// What waits on something else: the last scan's rows under a running scan (window and drawer), and the popover's
    /// other parts while a gauge's Free works. It fades with `WholeMotion.dim`.
    static let dimmed = 0.4
    /// The parts of a bar that aren't hovered, while one is.
    static let muted = 0.3
    /// A row the user left out of Quick Clean: its words, and its icon without its color.
    static let unpicked = 0.5
    /// A shortcut's keys after the name on a primary capsule.
    static let keysOnContrast = 0.55
    /// A chart’s wash, at the highest point of its line: it fades out toward the bottom.
    static let wash = 0.3
    /// How much quieter each ring of the disk's sunburst is than the one inside it (`Sunburst`): the first ring at
    /// full strength, the fifth at 52 %, so the eye starts in the middle and deeper folders read as detail.
    static let ringStep = 0.12

    /// A sunburst ring's opacity, 1 for the innermost (`ringStep` less per ring after it), and between two steps for a
    /// ring a zoom is moving.
    static func ring(_ depth: Double) -> Double {
        min(max(1 - ringStep * (depth - 1), 0), 1)
    }
}

/// Sizes shared across views.
enum WholeMetrics {
    /// A button's `shimmer`: its line, how far outside the button it runs, and its tail as a share of the way round.
    static let shimmerWidth: CGFloat = 1.25
    static let shimmerGap: CGFloat = 4
    static let shimmerTail = 0.2
    /// A section's side padding, in the popover and the window: its content lines up on one edge. Apple's menu bar
    /// panels set their text about 14 pt in. Also used for toast padding.
    static let inset: CGFloat = 14
    /// The soft shadow under a raised object (the app icon's tile, the popover's preview, the guide's flying tile):
    /// its blur and how far it falls. Its color is `WholeColors.shadow`, at `raisedShadowOpacity`.
    static let raisedShadowRadius: CGFloat = 12
    static let raisedShadowY: CGFloat = 6
    static let raisedShadowOpacity: CGFloat = 0.25
    /// The menu bar panel's corners, about those of the system's own panels (Control Center, Wi-Fi, Focus).
    static let panelRadius: CGFloat = 18
    /// Between the panel's edge (or a divider) and a card or a hover highlight on it, as Apple's menu rows sit.
    static let edgeInset: CGFloat = 6
    /// Between Disk's folders (or caches) and their detail, in the new window: the sunburst's outer ring clear of the
    /// detail's figures.
    static let detailGap: CGFloat = 40
    /// A gauge card's corners, a highlight's on the panel, a quiet box's and a tip's: concentric with the panel's, its
    /// radius less the edge inset, so the curves run parallel. In the window too, on purpose: a quiet box (a banner,
    /// a setting) and a tip keep the popover's 12 pt, one radius for every box-like surface Whole draws on a plain
    /// surface, rather than a second one for the window.
    static let cardRadius: CGFloat = panelRadius - edgeInset
    /// A list row's corners.
    static let rowRadius: CGFloat = 8
    /// A list row's side padding.
    static let rowPadding: CGFloat = 8
    /// Between a shortcut button's label and its highlight: 4 pt around the keycaps, so the last one sits evenly inside
    /// it, and 8 pt before the name. The highlight is drawn into this padding, so the button takes no more room than
    /// its text and keycaps.
    static let shortcutPadding = EdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 4)
    /// A keycap's corners: concentric with a shortcut button's highlight, its padding inside it.
    static let keyRadius: CGFloat = cardRadius - shortcutPadding.trailing
    /// A list row's chevron slot, kept when the row doesn't open so every row's size lines up.
    static let chevronSlot: CGFloat = 20
    /// Between the blocks of a window's section: the disk bar and the breadcrumbs under it, a list and the detail
    /// column beside it, two groups of settings. Also the memory legend's columns.
    static let blockGap: CGFloat = 20
    /// Between an SF Symbol and the name it leads: a header's symbol and title (the popover's and a window section's),
    /// a list row's icon and name.
    static let iconGap: CGFloat = 10
    /// Between the name-and-value rows of a column of stats (`RowHeader`s: the disk detail's Size, Reclaimable, Files).
    static let statGap: CGFloat = 8
    /// Between a list's rows, the bar's items and the breadcrumbs.
    static let rowGap: CGFloat = 2
    /// Between a line and the quieter line under it: a notice's sentence and its detail, a permission and its hint, a
    /// tip's two lines, a name and its path, a legend and the blocks above it.
    static let lineGap: CGFloat = 2
    /// Between a section's lines (the disk's headline, bar and line under it; the detail column's parts), and between
    /// a notice and the section under it.
    static let sectionGap: CGFloat = 10
    /// Between the groups of a drawer: a trend's charts, and its row of blocks.
    static let groupGap: CGFloat = 14
    /// Between a chart's header and its plot (the trends' charts, the cores, the memory), and between the charts and
    /// their time axis.
    static let chartGap: CGFloat = 6
    /// Inside a quiet box (`quietBox()`: a `Banner`, a `PermissionRow`): the section inset at its sides, as every
    /// section sets its text, and 12 pt above and below, so a capsule on its right sits as far from the box's right
    /// edge as from its top and bottom on a two-line notice.
    static let boxPadding = EdgeInsets(top: 12, leading: inset, bottom: 12, trailing: inset)
    /// Inside every window card, at its sides: where its text and tiles start, the same in every card on a page, with
    /// room for an appearance tile's ring, as System Settings' grouped boxes have it.
    static let windowCardInset: CGFloat = 16
    /// Inside a quiet box, between its symbol and its text, and the least between its text and its action.
    static let boxGap: CGFloat = 10
    /// The symbol over a dialog's title.
    static let dialogSymbol: CGFloat = 30
    /// A quiet box's symbol column (a `Banner`'s warning, a `PermissionRow`'s permission), so their text lines up. The
    /// symbol, in the headline size, is centered on the text.
    static let boxSymbol: CGFloat = 28
    /// The header's padding above and below, and a footer's (the popover's, the drawer's top line, the window's).
    static let headerPadding: CGFloat = 10
    /// Between a window page's title and what's under it, past the title's own room.
    static let windowBodyTop: CGFloat = 5
    /// A window page's title (`WindowSectionHeader`): down from the traffic lights' row, so it sits clear under the
    /// title bar's controls rather than among them.
    static let pageTitleTop: CGFloat = 8
    /// Under the last thing on a page that scrolls (`WindowScrollPage`).
    static let pageBottom: CGFloat = 32
    /// A scrolling page's soft edge under the title bar (`WindowScrollPage`): the share of the title bar's band that's
    /// fully clear (through the traffic lights' row) before the content fades in to the band's bottom.
    static let scrollEdgeClear: CGFloat = 0.45
    /// Room for a footer action's highlight: `edgeInset` from the panel's bottom edge, 4 pt around its label.
    static let footerPadding = edgeInset + shortcutPadding.top
    /// A swatch (`Swatch`): a color dot that names a part (a `BarTip`'s, the memory legend's), and the space between
    /// it and the name.
    static let dot: CGFloat = 6
    static let dotGap: CGFloat = 5
    /// Inside a `TipPanel`: 8 pt above and below, 12 pt at the sides, for one line and wrapped text alike.
    static let tipPadding = EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12)
    /// The widest a tip that wraps gets (a path, a sentence).
    static let tipMaxWidth: CGFloat = 320
    /// Inside a toast's capsule: a little less before its symbol than after its words, which reads as even.
    static let toastPadding = EdgeInsets(top: 7, leading: 11, bottom: 7, trailing: inset)
    /// Between a tip and what it explains.
    static let tipGap: CGFloat = 6
    /// A hairline: around a quiet box, a tile, the app icon's tile, under the preview's menu bar strip.
    static let hairlineWidth: CGFloat = 0.5
    /// The disk sunburst's (`Sunburst`): the gap between two arcs and between two rings, the window's surface showing
    /// through, and the outline that marks the selected arc.
    static let arcGap: CGFloat = 1.5
    static let arcSelection: CGFloat = 2
    /// The Finder icon above the Disk detail's name, at the standard type size.
    nonisolated static let diskDetailIcon: CGFloat = 56
    /// Hole radius above which the sunburst's center folder name uses `WholeType.label` instead of `caption`.
    static let sunburstRoomyHole: CGFloat = 70
    /// The keyboard focus ring (`WholeColors.focus`): on the focused row's edge, and `focusRingGap` outside a control
    /// or the disk bar.
    static let focusRingWidth: CGFloat = 1
    static let focusRingGap: CGFloat = 3
    /// The window's floating bar (`WindowBar`): its height, the items' inside it, and its distance from the window's
    /// bottom edge. A page ends `barClearance` above that edge, and what scrolls past fades out under the bar.
    static let barHeight: CGFloat = 44
    static let barItem: CGFloat = 34
    /// Disk ticks are about 5.6 times as tall as they are wide on both surfaces.
    static let diskMeter: CGFloat = 28
    static let compactDiskMeter: CGFloat = 20
    /// The amount picked to clean, as tall as its button.
    static let barMeter: CGFloat = 34
    nonisolated static let barMeterPitch: CGFloat = 7
    static let barMeterGap: CGFloat = 16
    /// Over how much its ticks fade out, and how far from the amount the last of them is.
    static let barMeterFade: CGFloat = 110
    static let barMeterClear: CGFloat = 6
    static let barBottom: CGFloat = 24
    /// After **Ask your agent**'s words, for its round end.
    static let agentEnd: CGFloat = 19
    static let barClearance: CGFloat = barBottom + barHeight + 12
    static let barFade: CGFloat = barClearance + 36
    /// Between the bar's two pieces when one fills the room the other leaves.
    static let barGap: CGFloat = 10
    /// The onboarding window: small for the welcome, then wide, with a page's words and controls beside its picture.
    static let onboardingWelcome = CGSize(width: 600, height: 460)
    static let onboardingWindow = CGSize(width: 940, height: 580)
    /// A page's column of words and controls, the welcome's sentence, and the picture, which sits `onboardingInset`
    /// in from the window's edges.
    static let onboardingColumn: CGFloat = 356
    static let onboardingText: CGFloat = 400
    static let onboardingPicture: CGFloat = 484
    static let onboardingInset: CGFloat = 12
    /// The traffic lights' center line, down from the window's top edge (measured on macOS 27: the lights are 14 pt
    /// buttons centered 26 pt down, with the title bar 66 pt tall over the empty unified toolbar, 32 pt without it).
    /// The line a window section's header is centered on, until the window measures it (`WindowState`). Not the title bar's height: that's the top safe area, read from the window.
    static let titleBarLine: CGFloat = 26
    /// Quick capture's selection edge (`WholeColors.captureEdge`), inside the cut-out; the dark outline outside it is
    /// a hairline.
    static let captureEdgeWidth: CGFloat = 1
    /// The widest the capture's toast gets: the preview truncates to it, about the first dozen words.
    static let captureToastWidth: CGFloat = 460
    /// Inside the capture's toast: the symbol's column, and around its content; a pill at its end takes the top's
    /// padding instead of the trailing one, so it sits evenly in the capsule's end.
    static let captureToastSymbol: CGFloat = 20
    static let captureToastPadding = EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 16)
}

/// The popover's grid (docs/design/README.md, "Popover grid"), the design system's text line and surface line on the
/// panel: everything starts and ends on one of two edges on each side, so a column reads as one line from the header
/// to the footer, without boxing anything in.
///
/// - The **surface edge**, `edgeInset` in: what draws a fill of its own concentric with the panel (a gauge card, a
///   row's highlight, the header's tabs). Its corners are the card radius.
/// - The **content edge**, `inset` in: text, icons, values, bars, plots, and a control at rest (a segmented control,
///   a shortcut's keycaps, the Awake lengths). A row's padding is the step between the two, so its icon and its value
///   sit on the content edge while its highlight sits on the surface edge.
/// - A compact list's columns are fixed from the content edge inward: the value column, then the share bar, so the
///   Monitor's apps, the Network's apps and the disk's folders have their bars and values in the same place.
enum PanelGrid {
    static let surface = WholeMetrics.edgeInset
    static let content = WholeMetrics.inset
    static let surfacePadding = content - surface

    static let width: CGFloat = 340
    /// The glass rim takes 1 pt of the outer inset. Use the same visible gap between cards.
    static let cardGap = surface - 1
    static let cardWidth = (width - 2 * surface - 2 * cardGap) / 3

    /// A compact row's value column, right aligned on the content edge: room for `999.9 Kbps` in the mono label.
    static let valueColumn: CGFloat = 68
    /// From the divider to a detail header (`DetailHeader`) and from that header to its first chart or list row:
    /// `headerTop` (14 pt) separates the drawer's title from the divider above, and `headerBottom` (10 pt) gives it
    /// breathing room over its content while staying smaller than the 14 pt gap between charts (`WholeMetrics.groupGap`)
    /// so the header still groups with what it heads.
    static let headerTop = WholeMetrics.groupGap
    static let headerBottom = WholeMetrics.sectionGap
    /// The inner segment height and horizontal padding of `ExpandingSegmentedControl` in `DetailHeader`: with
    /// `CornerMetrics.segmentInset` (2 pt on each side), the control sits 20 pt tall — calm on the 12 pt title's
    /// (`WholeType.label`) baseline without towering over it.
    static let detailControlHeight: CGFloat = 16
    static let detailControlPadding: CGFloat = 7
    /// Vertical padding for plain sections and after the last line of a trend.
    static let sectionPadding = WholeMetrics.sectionGap
    /// Between compact name-and-value rows in the Network hero.
    static let figureGap = WholeMetrics.chartGap
    /// Minimum gap before the action line in the Network and Awake heroes.
    static let actionGap = WholeMetrics.sectionGap
}

/// Settings' appearance tiles (`AppearanceTiles`), as System Settings': tiles sharing their card's width at
/// one height, each picture small and centered on a blue wallpaper (`AppearanceWallpaper`), the chosen one ringed.
enum AppearanceGrid {
    /// A tile's height, before the window grid's scale: the same in every card, so the two rows line up.
    static let tileHeight: CGFloat = 92
    /// Between two tiles.
    static let gap: CGFloat = 14
    /// Between a tile and its name, and between a card's title and its tiles.
    static let labelGap: CGFloat = 9
    static let titleGap: CGFloat = 10
    /// A tile's name under its picture (`AppearanceTile` when unselected, and `QuickCaptureSteps`): the label size,
    /// regular weight, scaled with the window.
    static func tileLabel(_ typeScale: WholeType.Scale) -> Font { typeScale.label.weight(.regular) }
    /// Inside a card, above its title and below the names (at its sides, `WholeMetrics.windowCardInset`): room for
    /// the rings, 3 pt and 2.5 pt out.
    static let cardTop: CGFloat = 12
    static let cardBottom: CGFloat = 14
    /// The chosen tile's ring (`WholeColors.choiceRing`), and the gap between it and the tile.
    static let ring: CGFloat = 3
    static let ringGap: CGFloat = 2.5

    // The wallpaper: macOS's royal blue, top to bottom, a step deeper in dark, with curved bands.
    static func wallpaper(_ scheme: ColorScheme) -> [Color] {
        scheme == .dark
            ? [Color(red: 0.07, green: 0.36, blue: 0.78), Color(red: 0.06, green: 0.24, blue: 0.62)]
            : [Color(red: 0.09, green: 0.45, blue: 0.88), Color(red: 0.08, green: 0.30, blue: 0.72)]
    }
    /// Its bands, largest first: discs centered off the corners (in shares of the tile), in the wallpaper's own blues:
    /// a sky band, a deep band, a pale highlight, and a soft sky glow from the top right.
    static let bands: [(center: CGPoint, diameter: CGFloat, color: Color, opacity: Double)] = [
        (CGPoint(x: -0.15, y: 1.45), 2.1, Color(red: 0.35, green: 0.70, blue: 1.0), 0.45),
        (CGPoint(x: -0.2, y: 1.5), 1.55, Color(red: 0.05, green: 0.25, blue: 0.66), 0.55),
        (CGPoint(x: -0.25, y: 1.55), 1.05, Color(red: 0.75, green: 0.91, blue: 1.0), 0.30),
        (CGPoint(x: 1.25, y: -0.6), 1.2, Color(red: 0.35, green: 0.70, blue: 1.0), 0.30),
    ]

    // The small window (Color Scheme) and card (Corners), the same size, centered on the wallpaper.
    static let window = CGSize(width: 56, height: 46)
    static let windowRadius: CGFloat = 7
    static let windowPadding: CGFloat = 5
    static let windowGap: CGFloat = 3.5
    static let panelRadius: CGFloat = 3
    static let light: CGFloat = 4
    static let lightGap: CGFloat = 2.5
    /// The traffic lights.
    static let lights: [Color] = [
        Color(nsColor: .systemRed), Color(nsColor: .systemYellow), Color(nsColor: .systemGreen),
    ]
    static func windowFill(dark: Bool) -> Color { Color(white: dark ? 0.12 : 0.99) }
    static func panelFill(dark: Bool) -> Color { Color(white: dark ? 0.17 : 0.95) }
    static func panelStroke(dark: Bool) -> Color { dark ? .white.opacity(0.12) : .black.opacity(0.08) }
    static let shadow = 0.18
    static let shadowRadius: CGFloat = 3
    /// How far System's diagonal leans from upright, as a share of the tile's width at each end.
    static let diagonalLean: CGFloat = 0.12
    /// The card's corners: a share of the theme's real radii, more for Squircle so the two read apart.
    static func cornerScale(_ style: CornerStyle) -> CGFloat {
        switch style {
        case .squircle: 0.7
        case .geometric: 0.45
        }
    }
    static let cardPadding: CGFloat = 6
    static let cardLine: CGFloat = 3
    static let cardLineGap: CGFloat = 4
    static let cardTitle: CGFloat = 22
    static let cardText: CGFloat = 32
    static let cardButton = CGSize(width: 18, height: 8)
    static let titleInk = 0.45
    static let lineInk = 0.18
    static let buttonInk = 0.12
    /// Surface's disc.
    static let disc: CGFloat = 42
}

/// Quick capture's step tiles (`QuickCaptureSteps`): the keys, the window with its lines and the rectangle dragged over
/// two of them, and the toast over the window they're pasted in. Windows are drawn as Settings' small one
/// (`AppearanceGrid`), a step larger.
enum CaptureStepGrid {
    static let key: CGFloat = 28
    static let keyGap: CGFloat = 5
    static let keyPadding: CGFloat = 7
    static let window = CGSize(width: 128, height: 68)
    static let windowPadding: CGFloat = 10
    /// From the traffic lights to the first line.
    static let lightsGap: CGFloat = 7
    static let lines: [CGFloat] = [70, 100, 84, 56]
    /// The lines the rectangle is dragged over, and pasted.
    static let taken = 1...2
    static let line: CGFloat = 4
    static let lineGap: CGFloat = 6
    /// From the dragged rectangle's lines to the ones it leaves out.
    static let takenGap: CGFloat = 9
    static let lineInk = 0.16
    /// The dragged rectangle, past its lines: equal on every side.
    static let selectionInset: CGFloat = 4
    static let selectionWash = 0.12
    static let crosshair: CGFloat = 11
    static let caret = CGSize(width: 1.5, height: 10)
    static let toastTop: CGFloat = 10
    static let toastGap: CGFloat = 5
    static let toastPadding = CGSize(width: 10, height: 5)
    /// From the tile's top to the window under the toast, which runs off the tile's bottom.
    static let pastedTop: CGFloat = 46
    /// The three steps on one desktop: how much larger, and between two of them.
    static let sceneScale: CGFloat = 1.65
    static let sceneGap: CGFloat = 26
}

/// Settings' page (`SettingsSection`): one column of groups, each a title over a card whose
/// rows are split by hairlines (`SettingsCard`).
enum SettingsGrid {
    /// Between groups.
    static let groupGap: CGFloat = 32
    /// Between a group's title and its card, and between an appearance picker's label and its tiles.
    static let titleGap: CGFloat = 12
    /// Between the appearance pickers.
    static let pickerGap: CGFloat = 20
    /// Inside a row, above and below its text.
    static let rowVertical: CGFloat = 12
    /// The same in a row without a box (`PlainRows`).
    static let plainRowVertical: CGFloat = 16
}

/// Whole's colors: one set of hues, the system's a step softer (docs/design/README.md, "Color"). The gauges, the
/// charts, Keep awake and every warning paint with the same blue, green, yellow, orange and red. Only what shows disk
/// space keeps the system's full strength (`category`, `Disk`). Load, used space and memory take the blue and
/// reclaimable space the green, so orange and red stay for what's warm or wrong. Text wears a color only for a warning
/// or for the purgeable amount, and then a text step of it.
enum WholeColors {
    // The hues. A view uses a color below, by what it means, never one of these.
    // The system's colors a step softer (`DesignPalette`); with Increase Contrast, the system's own.
    private static let red = Color(DesignPalette.red, highContrast: .systemRed)
    private static let orange = Color(DesignPalette.orange, highContrast: .systemOrange)
    private static let yellow = Color(DesignPalette.yellow, highContrast: .systemYellow)
    private static let green = Color(DesignPalette.green, highContrast: .systemGreen)
    private static let blue = Color(DesignPalette.blue, highContrast: .systemBlue)
    /// Between the system's indigo and its purple: the indigo alone reads as a second blue in dark mode.
    private static let violet = Color(DesignPalette.violet, highContrast: .systemIndigo)

    /// Unlit ticks, free disk segments, idle cores, free memory.
    static let track = Color(light: 0x000000, dark: 0xffffff, lightAlpha: 0.1, darkAlpha: 0.12)
    /// The arc's start: load, used disk, memory.
    static let load = blue
    static let used = load
    /// The network's directions (`NetworkDirection`): a Network chart's line and wash, and its drawer's shares.
    /// Download is the load blue; upload the violet beside it, so the two charts read apart and neither reads as a
    /// warning.
    static let download = load
    static let upload = violet
    /// Disk browser selection: a full Finder-like blue row with white labels.
    static let diskSelection = Color(light: 0x0063e1, dark: 0x005ac8)
    static let onDiskSelection = Color.white
    static let onDiskSelectionSecondary = Color.white.opacity(0.85)
    /// Unlit share ticks against a selected blue row.
    static let selectionTrack = Color.white.opacity(0.3)
    /// What Quick Clean picks, on the disk bar and in its own bar and rows: the load blue, since the disk's full-strength
    /// blue is a category's.
    static let toClean = load
    /// Space the system can take back.
    static let purgeable = green
    /// Orange: a warning (a saturated core, a low disk's used segments), and heat (the temperature line). One hue for
    /// the arc's warm end, so heat and a warning don't sit in two nearly equal oranges.
    static let warning = orange
    static let temperature = warning
    static let critical = red
    /// An error symbol: the critical hue, paired with `errorText` for its words.
    static let error = critical

    // Text steps: a hue that paints words uses its text step, deeper in light mode, so it reads at 4.5:1 on the
    // window, a quiet box and the glass (`DesignPalette`, tested in WholeKit).

    /// The purgeable amount as text: in light mode a deeper green than the bar's.
    static let purgeableText = Color(DesignPalette.purgeableText)
    /// A warning as text: memory pressure, a permission's hint, a low disk's headline.
    static let warningText = Color(DesignPalette.warningText)
    /// Something critical as text: critical memory pressure.
    static let criticalText = Color(DesignPalette.criticalText)
    /// An error message: the critical text step, readable on the window, a quiet box and the glass. Paired with
    /// `error` for its symbol. A selected disk row keeps `onDiskSelectionSecondary` instead.
    static let errorText = criticalText
    /// The label on a `WholeFill.contrast` pill: the window's own color, so it reads as cut out of the pill.
    static let onContrast = Color(nsColor: .windowBackgroundColor)
    /// A hairline around a quiet box, a tile or the app icon's tile: the system separator.
    static let hairline = Color(nsColor: .separatorColor)
    /// The soft shadow under a raised object (the app icon's tile, the popover's preview).
    static let shadow = Color.black.opacity(WholeMetrics.raisedShadowOpacity)
    /// A permission that's on: a granted `PermissionRow`'s "✓ Allowed". The purgeable green's text step, the one
    /// "good" hue.
    static let granted = purgeableText
    /// The keyboard focus ring (`WholeMetrics.focusRingWidth`): the text color at 30 %, neutral and quiet next to the
    /// monochrome UI instead of the accent blue, about 2:1 against a selected row, light and dark
    /// (`DesignPalette.focusRing`, `focusRingContrast`, tested): the selected fill marks the row, the ring only says
    /// the list has focus.
    static let focus = Color.primary.opacity(DesignPalette.focusRing)
    /// A trend's crosshair: the text color at 20 %, muted next to the charts' lines.
    static let crosshair = Color.primary.opacity(0.2)
    /// The parts of one whole (the memory: app, wired, compressed, cached): the load blue from full to faint.
    static let shades = [1, 0.7, 0.48, 0.3].map { load.opacity($0) }
    /// The face of something the user picks up and drags (`AppTile`): opaque, so it reads as an object on glass and
    /// in flight. White on a light surface, a raised gray on a dark one.
    static let tile = Color(light: 0xffffff, dark: 0x3a3a3c)
    /// Quick capture's overlay (`CaptureOverlay`): a faint dim over every screen that says capture mode is on, a
    /// touch deeper in dark mode, where the same black reads lighter. The selection is cut out of it, clear.
    static let captureDim = Color(light: 0x000000, dark: 0x000000, lightAlpha: 0.16, darkAlpha: 0.28)
    /// The selection's edge: a light line inside the cut-out, and a dark hairline outside it, so the edge reads on
    /// any content, white page or dark window.
    static let captureEdge = Color.white.opacity(0.92)
    static let captureOutline = Color.black.opacity(0.4)

    /// A disk category (docs/design/README.md, "Color"): the disk bar's used segments, a row's share, a sunburst arc, a
    /// filter's and a `BarTip`'s dot, once a scan says what the space is. Colored by size, as Storage settings colors
    /// its bar: the largest category takes `Disk.categorySequence`'s first step (`DiskCategoryRanking`, from the scan
    /// root's mix, so the bar, the rows and the tips agree), so the bar, largest first, reads as one gradient. System is
    /// always the gray, as macOS's own space is in Storage settings.
    static func category(_ category: DiskCategory, _ ranking: DiskCategoryRanking) -> Color {
        guard let step = ranking.step(category) else { return Color(nsColor: .systemGray) }
        return Disk.categorySequence[min(step, Disk.categorySequence.count - 1)]
    }

    /// Disk space, wherever it shows (the bar, the rows, the sunburst, the filters' dots, the tips), in the popover and on the
    /// Disk page: the one place the hues stay at the system's full strength. What Quick Clean picks is `toClean`.
    enum Disk {
        static let used = Color(nsColor: .systemBlue)
        static let purgeable = Color(nsColor: .systemGreen)
        static let warning = Color(nsColor: .systemOrange)
        /// The categories' steps, largest first: red, orange, yellow, green, blue.
        static let categorySequence = [
            Color(nsColor: .systemRed), warning, Color(nsColor: .systemYellow), purgeable, used,
        ]
    }

    /// A sunburst arc's opaque tint stepped toward ink, so its edge reads against the fill and the gap around it.
    /// The light and dark blends use the same category hue as the arc at every depth.
    static func arcSelection(_ tint: Color, dark: Bool) -> Color {
        tint.mix(with: dark ? .white : .black, by: dark ? 0.35 : 0.22)
    }

    /// The ring around a chosen appearance picture in Settings (`AppearanceTile`): the system's accent color, as System
    /// Settings rings its own appearance choices. The one place Whole uses it: a choice among pictures, where a fill
    /// behind the picture would hide it.
    static let choiceRing = Color.accentColor

    /// Used space the last scan didn't cover (`DiskUsedBreakdown.uncovered`: not scanned, or hidden): the System gray
    /// faded, quieter than any category and still clearly above the track.
    static let uncovered = Color(nsColor: .systemGray).opacity(0.55)

    /// A level as text (memory pressure): no color except warnings (docs/VISION.md, "What the menu bar items show").
    static func levelText(_ level: MonitorLevel) -> Color? {
        switch level {
        case .normal: nil
        case .warning: warningText
        case .critical: criticalText
        }
    }

    /// Every color, for the Gallery's Color page (the categories and the arc have their own rows there).
    static let catalog: [(String, Color)] = [
        ("load · used · download · toClean", load), ("upload", upload), ("purgeable", purgeable),
        ("warning · temperature", warning), ("critical · error", error),
        ("purgeableText · granted", purgeableText), ("warningText", warningText),
        ("criticalText · errorText", errorText), ("track", track), ("uncovered", uncovered),
        ("lamplight", lamplight), ("onContrast", onContrast), ("hairline", hairline), ("shadow", shadow),
        ("tile", tile), ("focus", focus),
        ("crosshair", crosshair), ("captureDim", captureDim), ("captureEdge", captureEdge),
        ("captureOutline", captureOutline),
    ]

    /// The hues along a gauge's arc, coolest first. Position based, so the warm end lights only for high values.
    static let arc = [blue, green, yellow, orange, red]

    /// The arc's color at a tick: each hue holds around its own stop and eases into the next in between, so the ticks
    /// flow and each hue still shows. Mixed perceptually: in plain RGB, green to orange passes through
    /// brown.
    static func gauge(at fraction: Double) -> Color {
        let position = clamped(fraction) * Double(arc.count - 1)
        let lower = min(Int(position), arc.count - 2)
        let t = clamped((position - Double(lower) - 0.2) / 0.6)
        return arc[lower].mix(with: arc[lower + 1], by: t * t * (3 - 2 * t), in: .perceptual)
    }

    /// The speed test's gauge (`SpeedGauge`) while it measures the download: the download chart's blue, brightening
    /// along the arc from a deeper step at its start to a lighter one at its end, so a faster line reads brighter. Never
    /// the load and heat arc (`gauge(at:)`): there the warm end means trouble, and a fast connection isn't.
    static func downloadSpeed(at fraction: Double) -> Color { brightening(download, at: fraction) }

    /// The same gauge while it measures the upload: the upload chart's violet, brightening the same way.
    static func uploadSpeed(at fraction: Double) -> Color { brightening(upload, at: fraction) }

    /// A hue from 20 % toward black, through itself halfway, to 35 % toward white.
    private static func brightening(_ hue: Color, at fraction: Double) -> Color {
        let step = clamped(fraction) * 2 - 1
        return step < 0 ? hue.mix(with: .black, by: -0.2 * step) : hue.mix(with: .white, by: 0.35 * step)
    }

    /// Keep awake's gauge (`AwakeGauge`): the orange brightening into the yellow along the arc, so a long time left
    /// reads bright. Sunlight, and only on this ring and Awake's drawings; as words, orange stays the warning's.
    static func awake(at fraction: Double) -> Color {
        orange.mix(with: yellow, by: clamped(fraction), in: .perceptual)
    }

    /// Awake's light in a drawing (`ToolGuide`: the glow over the hills, the lid's light): the ring's gold, paler, as a
    /// lamp's.
    static let lamplight = awake(at: 0.8).mix(with: .white, by: 0.35, in: .perceptual)

    private static func clamped(_ fraction: Double) -> Double { min(max(fraction, 0), 1) }

    /// A tick gauge's colors along its arc (`GaugeTicks`).
    nonisolated enum Ramp: Equatable {
        /// Cool to warm (`gauge(at:)`): load, memory, the GPU.
        case heat
        /// One blue, brightening (`downloadSpeed(at:)`): the speed test's download.
        case download
        /// One violet, brightening (`uploadSpeed(at:)`): the speed test's upload.
        case upload
        /// Orange into yellow (`awake(at:)`): Keep awake's time left.
        case awake

        @MainActor func color(at fraction: Double) -> Color {
            switch self {
            case .heat: WholeColors.gauge(at: fraction)
            case .download: WholeColors.downloadSpeed(at: fraction)
            case .upload: WholeColors.uploadSpeed(at: fraction)
            case .awake: WholeColors.awake(at: fraction)
            }
        }
    }

    fileprivate static func rgb(_ hex: UInt32) -> (Double, Double, Double) {
        (Double((hex >> 16) & 0xff) / 255, Double((hex >> 8) & 0xff) / 255, Double(hex & 0xff) / 255)
    }
}

extension Color {
    /// A palette step from WholeKit (`DesignPalette`), light and dark.
    fileprivate init(_ step: DesignPalette.Step) {
        self.init(light: step.light, dark: step.dark)
    }

    /// The same, giving way to one of the system's colors with Increase Contrast.
    fileprivate init(_ step: DesignPalette.Step, highContrast: NSColor) {
        let soft = NSColor(Color(step))
        self.init(
            nsColor: NSColor(name: nil) { appearance in
                let high: [NSAppearance.Name] = [.accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]
                let match = appearance.bestMatch(from: [.aqua, .darkAqua] + high)
                return match.map(high.contains) == true ? highContrast : soft
            })
    }

    /// A color with its own step for light and dark appearance.
    fileprivate init(light: UInt32, dark: UInt32, lightAlpha: Double = 1, darkAlpha: Double = 1) {
        func color(_ hex: UInt32, _ alpha: Double) -> NSColor {
            let (red, green, blue) = WholeColors.rgb(hex)
            return NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
        }
        self.init(
            nsColor: NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? color(dark, darkAlpha) : color(light, lightAlpha)
            })
    }
}
