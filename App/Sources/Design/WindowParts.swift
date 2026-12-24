import AppKit
import SwiftUI
import WholeKit

// The design system's window parts: a page's header, a list row for things that take space, the breadcrumbs, an inline banner and a toast. Built the way macOS builds them (Finder's icons, System
// Settings' notices); the window uses SwiftUI's `ContentUnavailableView` for an empty section, and
// `CapsuleButtonStyle` for its actions.

/// A page's header in the window (docs/design/README.md, "Window"): an empty title bar band (keeping the traffic
/// lights' row clear apart from the lights), and under it the page's title, status and actions
/// (`WindowPageTitle`). The actions sit on the title's row on the right, vertically centered on the title and status
/// block. Its edges are the page's column (`WindowColumn`), so the title starts on the content's leading edge and the
/// actions end on its trailing edge at every step of the window grid. For a page whose content stays put under it
/// (Disk); a page that scrolls as a whole scrolls its title with it (`WindowScrollPage`).
struct WindowSectionHeader<Status: View, Actions: View>: View {
    let title: String
    @ViewBuilder var status: Status
    @ViewBuilder var actions: Actions

    @Environment(\.titleBarLine) private var titleBarLine
    @Environment(\.windowColumn) private var column
    @Environment(\.wholeTypeScale) private var typeScale

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: 2 * titleBarLine)
            WindowPageTitle(title: title) {
                status
            } actions: {
                HStack(spacing: typeScale.scaled(WholeMetrics.boxGap)) {
                    actions
                }
            }
            .padding(.horizontal, column.side)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A page's title (docs/design/README.md, "Window"), under the title bar: the page-title style
/// (`WholeType.Scale.pageTitle`) with its status under it when it has one (Rounded caption, secondary: `Scanned at
/// 14:32`, `Scanning…`), and optional actions on the right vertically centered on the title and status block. No symbol:
/// the bar already names the page with it. Every page's title is the same height, status or not, and what follows
/// starts a section's gap under it.
struct WindowPageTitle<Status: View, Actions: View>: View {
    let title: String
    @ViewBuilder var status: Status
    @ViewBuilder var actions: Actions

    @Environment(\.wholeTypeScale) private var typeScale

    var body: some View {
        HStack(alignment: .center, spacing: typeScale.scaled(WholeMetrics.boxGap)) {
            VStack(alignment: .leading, spacing: WholeMetrics.lineGap) {
                Text(title)
                    .font(typeScale.pageTitle)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .accessibilityAddTraits(.isHeader)
                // A line's room even without a status, so every page's content starts at the same height.
                ZStack(alignment: .leading) {
                    Text(verbatim: " ").hidden()
                    status
                }
                .font(typeScale.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            actions
        }
        .padding(.top, typeScale.scaled(WholeMetrics.pageTitleTop))
        .padding(.bottom, typeScale.scaled(WholeMetrics.sectionGap))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension WindowPageTitle where Actions == EmptyView {
    init(title: String, @ViewBuilder status: () -> Status) {
        self.init(title: title, status: status, actions: { EmptyView() })
    }
}

/// A page that scrolls as a whole (Settings, Tools, Agents), as System Settings' and Music's pages do: its title
/// (`WindowPageTitle`) scrolls with its content in the page's column, and the scroll view
/// runs up under the title bar, where what scrolls past fades out (`WholeMetrics.scrollEdgeClear`, a soft edge as
/// macOS draws under a toolbar) instead of being cut off at a line. The traffic lights stay over it.
struct WindowScrollPage<Status: View, Content: View>: View {
    let title: String
    @ViewBuilder var status: Status
    @ViewBuilder var content: Content

    @Environment(\.windowColumn) private var column
    @Environment(\.titleBarLine) private var titleBarLine
    @Environment(\.wholeTypeScale) private var typeScale

    var body: some View {
        let band = 2 * titleBarLine
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                WindowPageTitle(title: title) { status }
                content.padding(.top, WholeMetrics.windowBodyTop)
            }
            // One unit, so inside the scroll view no text animates its own position and trails the rest.
            .frame(width: column.grid.column, alignment: .leading)
            .geometryGroup()
            .padding(.bottom, typeScale.scaled(WholeMetrics.pageBottom) + WholeMetrics.barClearance)
            .frame(maxWidth: .infinity)
        }
        .contentMargins(.top, band, for: .scrollContent)
        .mask {
            // Clear through the traffic lights' row, then a soft ramp to the band's bottom edge.
            VStack(spacing: 0) {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0), .init(color: .clear, location: WholeMetrics.scrollEdgeClear),
                        .init(color: .black, location: 1),
                    ], startPoint: .top, endPoint: .bottom
                )
                .frame(height: band)
                Color.black
            }
        }
        .fadesUnderWindowBar()
    }
}

extension WindowScrollPage where Status == EmptyView {
    init(title: String, @ViewBuilder content: () -> Content) {
        self.init(title: title, status: { EmptyView() }, content: content)
    }
}

extension WindowSectionHeader where Status == EmptyView {
    init(title: String, @ViewBuilder actions: () -> Actions) {
        self.init(title: title, status: { EmptyView() }, actions: actions)
    }
}

extension WindowSectionHeader where Status == EmptyView, Actions == EmptyView {
    init(title: String) {
        self.init(title: title, status: { EmptyView() }, actions: { EmptyView() })
    }
}

/// What a row shows on its left: the item's own Finder icon, or an SF Symbol for what has no file of its own (hidden
/// space, a group).
enum RowIcon: Equatable {
    case file(URL)
    case symbol(String)
    /// The icon's place, empty: the list draws its own over it (`QuickCleanList`).
    case empty
}

/// A share as ten small capsules, lit from the left: the disk bar's language at a row's size, drawn by a `SegmentBar`.
/// A non-empty share lights at least one, so nothing that takes space reads as zero. With a mix (`DiskCategoryTotals`),
/// the lit capsules are its categories' colors, largest first and System last (`barOrder`), in proportion (a category
/// too small for a capsule of its own has none); without one, `tint` (the used blue, or a Network direction's hue).
/// On selection the ticks are white against blue, encoding only the share until deselected. Equatable, so it redraws
/// only when its drawing changes.
struct ShareSegments: View, Equatable {
    /// One color per lit capsule, the only thing it compares on.
    let colors: [Color]
    let selected: Bool
    /// The window grid's type scale (`WholeType.Scale`), so the capsules grow with the row's text.
    var scale: CGFloat = 1

    static let count = 10
    static let size = CGSize(width: 4, height: 12)

    /// `share` is 0 to 1; anything above lights them all, and NaN none.
    init(
        share: Double, mix: DiskCategoryTotals? = nil, ranking: DiskCategoryRanking = .standard, selected: Bool = false,
        tint: Color = WholeColors.used, split: [(Color, Double)]? = nil, scale: CGFloat = 1
    ) {
        self.selected = selected
        self.scale = scale
        let lit = Self.lit(share)
        if let split, !split.isEmpty {
            // Weights in whole units for `MonitorGauge.parts`, which apportions the lit capsules by them.
            let counts = MonitorGauge.parts(
                split.map { $0.1.isFinite ? UInt64(max($0.1, 0).rounded()) : 0 }, segments: lit, atLeastOne: false)
            colors = zip(split, counts).flatMap { Array(repeating: $0.0, count: $1) }
            return
        }
        guard let parts = mix?.barOrder, !parts.isEmpty else {
            colors = Array(repeating: tint, count: lit)
            return
        }
        let counts = MonitorGauge.parts(parts.map(\.bytes), segments: lit, atLeastOne: false)
        colors = zip(parts, counts).flatMap { Array(repeating: WholeColors.category($0.category, ranking), count: $1) }
    }

    static func width(_ scale: CGFloat) -> CGFloat {
        (CGFloat(count) * size.width * scale).rounded() + CGFloat(count - 1) * SegmentBar.gap
    }

    static func lit(_ share: Double) -> Int { SegmentBar.lit(share, of: count) }

    var body: some View {
        SegmentBar(
            colors: (selected ? Array(repeating: WholeColors.onDiskSelection, count: colors.count) : colors)
                + Array(
                    repeating: selected ? WholeColors.selectionTrack : WholeColors.track,
                    count: max(Self.count - colors.count, 0))
        )
        .equatable()
        .frame(
            width: Self.width(scale),
            height: (Self.size.height * scale).rounded())
    }
}

/// A row in a list of things that take space: the item's icon, its name (and a note after it, secondary), its share of
/// the biggest sibling as `ShareSegments`, its size in mono, and a chevron when it opens (or a small icon-only action
/// in the chevron's slot, `slotAction`). Rows sit
/// `WholeMetrics.rowGap` apart; hover, press (from the `.still` button around it) and selection are the cards' ladder
/// (`WholeFill.highlight`); selection is a full blue row and also marks keyboard navigation, with no outline.
///
/// `.compact` is the popover's (the disk drawer's largest folders): a 16 pt icon and less padding, so five rows fit
/// under the disk, and the card corners, as it sits `WholeMetrics.edgeInset` from the panel's edges like the cards.
struct SizeRow: View {
    @Environment(\.wholeTypeScale) private var typeScale
    @Environment(\.wholeTheme) private var theme
    /// The row's geometry: the window's list (`regular`) or the popover's drawer (`compact`).
    enum Density {
        case regular, compact

        /// The icon's side, in points (`FileIcons` renders icons at both).
        nonisolated var icon: CGFloat {
            switch self {
            case .compact: 16
            case .regular: 22
            }
        }
        /// Between the icon and the name.
        var iconGap: CGFloat { self == .compact ? 8 : WholeMetrics.iconGap }
        /// Above and below the row's content.
        var verticalPadding: CGFloat { self == .compact ? 4 : 5 }
        /// The size's column, so every row's size and segments line up (`PanelGrid.valueColumn` on the panel).
        var sizeColumn: CGFloat { self == .compact ? PanelGrid.valueColumn : 64 }
        /// The highlight's corners: a row's in a window, the cards' on the panel (where it sits `edgeInset` from the
        /// panel's edges).
        var radius: CGFloat { self == .compact ? WholeMetrics.cardRadius : WholeMetrics.rowRadius }
    }

    /// The icon beside two lines, in the search's results.
    nonisolated static let resultIcon: CGFloat = 28
    /// Between the name and the note after it.
    static let noteGap: CGFloat = 6
    /// The room between the name column (or its note) and the segments: fixed, so all the spare width goes to the name.
    static let nameGap: CGFloat = 8
    /// How far the size moves for `edgeAction`, and that button's circle past the content edge, so its symbol ends on it.
    private static let edgeRoom: CGFloat = 22
    private static let edgeInset: CGFloat = 5
    /// On the panel, from a symbol centered in the chevron's slot to one that ends on the content edge.
    static let slotInset: CGFloat = 3

    let icon: RowIcon
    let name: String
    /// A second line, for a list whose rows come from different folders.
    var subtitle: String?
    var note: String?
    /// An error note uses `WholeColors.errorText` when unselected; a selected row keeps its white-on-blue ink.
    var noteIsError = false
    /// The note is what a click on the row does, and the pointer is over it.
    var noteLit = false
    /// The size against the list's biggest row, 0 to 1.
    let share: Double
    let size: String
    /// What its space is made of, for its share's colors; nil for `tint`.
    var mix: DiskCategoryTotals?
    /// The share's color without a mix: the used blue, or a Network direction's (`WholeColors.upload`).
    var tint = WholeColors.used
    /// The share split into colored parts by weight (a Network app's download and upload), instead of `tint`.
    var split: [(Color, Double)]?
    var opens = false
    var selected = false
    /// Whether the keyboard's focus is on this row (the list is focused and it's the selection).
    var focused = false
    var density = Density.regular
    /// Off where the row is being picked: the name takes the segments' room.
    var showsShare = true
    /// Between the name and the segments, more where names often run up to them.
    var shareGap = Self.nameGap
    /// The segments closed up in a row that got narrow. They give and take their room as the row's width moves, so a
    /// name is never cut shorter on the way than at either end.
    var foldsShare = false
    /// The selection comes and goes at once, where the row changes width with it.
    var snapsSelection = false
    /// The icon's side instead of the density's.
    var iconSide: CGFloat?
    /// Draws the icon on its tile (`IconTile`), as the panel's lists do.
    var tiled = false
    /// An icon-only button on the content edge while the pointer is over the row (a `ConsumerRow`'s Quit), where Quick
    /// Clean's ticks are: the size makes room for it, inside its own column, and nothing else moves.
    var edgeAction: AnyView?
    /// The size's column instead of the density's, with room for `edgeAction` beside the longest size.
    var sizeColumn: CGFloat?
    /// An icon-only button drawn in the chevron's slot instead of the chevron (a `ConsumerRow`'s Quit), fading in and
    /// out in `WholeMotion.swap`. The slot keeps its width either way, so every row's size lines up.
    var slotAction: AnyView?
    /// Whether the row keeps the chevron's slot at its end. A list whose rows never open (the panel's apps) drops it,
    /// so its values end on the content edge (`PanelGrid`), in line with the header's control and the disk bar.
    var reservesSlot = true
    /// Whether a shortened name or note shows its full text in a tip (`truncationTip`; none while it shows whole). Off where the row has a tip of its own (a Network
    /// app's rates, which name it), so one hover never opens two.
    var tipsName = true
    /// Whether the pointer fills it: off for a row that does nothing, and on the panel, where a row's fill would be wider
    /// than everything above and under it (what the row does answers the pointer there: its button, its tick).
    var hoverable = true

    @State private var hovered = false
    @Environment(\.controlPressed) private var pressed
    @Environment(\.diskCategoryRanking) private var ranking
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let shape = theme.shape(density == .compact ? .compactRow : .row)
        HStack(spacing: typeScale.scaled(density.iconGap)) {
            let side = typeScale.scaled(tiled ? IconTile.side : iconSide ?? density.icon)
            iconView(side)
                .frame(width: side, height: side)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: WholeMetrics.lineGap) {
                HStack(alignment: .firstTextBaseline, spacing: Self.noteGap) {
                    // A row that changes width cuts the name again; its letters don't travel to their new places.
                    let label = Text(name).lineLimit(1).truncationMode(.middle).contentTransition(.identity)
                    if tipsName { label.truncationTip(name) } else { label }
                    if subtitle == nil { noteView }
                }
                if let subtitle {
                    // The note is under the name here, which needs the width more than the folder does.
                    HStack(alignment: .firstTextBaseline, spacing: Self.noteGap) {
                        Text(subtitle).font(typeScale.caption).contentTransition(.identity)
                            .foregroundStyle(selected ? WholeColors.onDiskSelectionSecondary : Color.secondary)
                            .lineLimit(1).truncationMode(.middle)
                        noteView.layoutPriority(1)
                    }
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            // The gap the closed segments leave is the name's too.
            .modifier(NameReach(fold: foldsShare ? 1 : 0, gap: typeScale.scaled(density.iconGap)))
            // Fixed, not a `Spacer`: a second flexible view would take half the spare width while the name truncates.
            if !showsShare { Color.clear.frame(width: shareGap, height: 0) }
            if showsShare {
                ShareSegments(
                    share: share, mix: mix, ranking: ranking, selected: selected, tint: tint, split: split,
                    scale: typeScale.factor
                )
                .equatable()
                .modifier(
                    ShareFold(
                        fold: foldsShare ? 1 : 0, width: ShareSegments.width(typeScale.factor),
                        gap: typeScale.scaled(density.iconGap) + shareGap))
            }
            RowFigure(text: size, selected: selected)
                .fixedSize(horizontal: true, vertical: false)
                .offset(x: edgeAction == nil ? 0 : -Self.edgeRoom)
                .frame(minWidth: typeScale.scaled(sizeColumn ?? density.sizeColumn), alignment: .trailing)
                .overlay(alignment: .trailing) {
                    if let edgeAction { edgeAction.fixedSize().offset(x: Self.edgeInset).transition(.opacity) }
                }
                .wholeAnimation(WholeMotion.hover, value: edgeAction == nil)
            if reservesSlot {
                chevron
                    .opacity(slotAction == nil ? 1 : 0)
                    .overlay {
                        // At its own size: a button's circle a little wider than the slot overhangs into the gap and
                        // the padding, and the row keeps its size.
                        if let slotAction { slotAction.fixedSize().offset(x: density == .compact ? Self.slotInset : 0) }
                    }
                    .wholeAnimation(WholeMotion.swap, value: slotAction == nil)
            }
        }
        .font(typeScale.body)
        .foregroundStyle(selected ? WholeColors.onDiskSelection : Color.primary)
        .padding(.horizontal, density == .compact ? PanelGrid.surfacePadding : WholeMetrics.rowPadding)
        .padding(.vertical, typeScale.scaled(density.verticalPadding))
        .background(
            HighlightFill(
                shape,
                fill: selected
                    ? WholeColors.diskSelection
                    : WholeFill.highlight(selected: false, hovered: hovered && hoverable, pressed: pressed),
                selected: selected, snaps: snapsSelection)
        )
        .contentShape(shape)
        // Disabled (a rescan dims the list), it drops its hover: the pointer leaving may not be reported then. A
        // selected row keeps its fill. Tracking raw pointer hover and gating by `hoverable` in the fill drops the
        // highlight immediately when a row becomes non-hoverable under a stationary pointer (e.g. clicking Quit).
        .pointerOver { hovered = $0 && isEnabled }
        .onChange(of: isEnabled) { _, enabled in
            if !enabled { hovered = false }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
        // Its name's tip may open downward over the next rows (top of a bounded list): drawn above them meanwhile.
        .raisesOpenTip()
    }

    @ViewBuilder private var noteView: some View {
        if let note {
            let label = Text(note).font(typeScale.caption)
                .foregroundStyle(
                    selected
                        ? WholeColors.onDiskSelectionSecondary
                        : noteIsError ? WholeColors.errorText : noteLit ? Color.primary : Color.secondary
                )
                .lineLimit(1)
            if tipsName { label.truncationTip(note) } else { label }
        }
    }

    /// The chevron in its fixed slot: a hint that the row opens, never a button of its own (a click on it is a click
    /// on the row). The slot is always there, empty when the row doesn't open, so every row's segments and size line
    /// up.
    private var chevron: some View {
        Image(systemName: "chevron.right")
            .font(typeScale.chevron)
            .foregroundStyle(selected ? WholeColors.onDiskSelectionSecondary : Color.secondary)
            .opacity(opens ? 1 : 0)
            .frame(width: typeScale.scaled(WholeMetrics.chevronSlot))
            .accessibilityHidden(true)
    }

    @ViewBuilder private func iconView(_ side: CGFloat) -> some View {
        switch icon {
        case _ where tiled: IconTile(icon: icon, side: side)
        case .file(let url): FileIcon(path: url.path)
        case .symbol(let name): Image(systemName: name).foregroundStyle(.secondary)
        case .empty: Color.clear
        }
    }
}

/// Closes the segments up with the room before them. Laid out again at every step: a row in a scroll view follows its
/// width that way, and a plain `frame` would jump to its last size under it.
private struct ShareFold: ViewModifier, Animatable {
    var fold: CGFloat
    let width: CGFloat
    let gap: CGFloat
    var animatableData: CGFloat {
        get { fold }
        set { fold = newValue }
    }

    func body(content: Content) -> some View {
        content
            .frame(width: (width + gap) * (1 - fold), alignment: .trailing)
            .clipped()
            .opacity(1 - fold)
    }
}

/// Lets the name run into the gap before the segments as they close up, in step with them.
private struct NameReach: ViewModifier, Animatable {
    var fold: CGFloat
    let gap: CGFloat
    var animatableData: CGFloat {
        get { fold }
        set { fold = newValue }
    }

    func body(content: Content) -> some View { content.padding(.trailing, -gap * fold) }
}

/// A row of the popover's consumers drawer (docs/design/README.md, "Consumers drawer"): a compact `SizeRow` with the
/// app's icon, its name, a quit's outcome as its note (`quitting…`, `still running`), its share of the top row and its
/// value in mono, on the content edge. Under the pointer, an icon-only **Quit** (`xmark.circle`, `.inlineQuietCircle`,
/// labeled `Quit <app>`) appears there and the value makes room for it. It's its own
/// button; a click elsewhere on the row does nothing. VoiceOver reaches Quit as a named action on the row. Quit is
/// bound to the app's launch the pointer arrived on (`QuitHover`): if the row's app is relaunched while the pointer is
/// over it, Quit hides until the pointer leaves and comes back, and a click sends that launch, which the drawer's model
/// checks against the row as it is then. A row Whole doesn't offer to quit (`quit` nil: a system process, Whole
/// itself, a quit under way) has none. The row has no fill under the pointer: Quit is its answer.
struct ConsumerRow: View {
    let icon: RowIcon
    let name: String
    var note: String?
    /// Against the top row, 0 to 1.
    let share: Double
    let value: String
    /// The launch of the app the row names now (`Consumer.launch`): Quit is bound to it.
    var launch: QuitLaunch?
    /// Asks the app to quit, given the launch Quit was shown for; nil when there's nothing to do.
    var quit: ((QuitLaunch) -> Void)?
    /// Shows Quit as if the pointer were over the row (the Gallery).
    var pointedAt = false

    /// Room for `999.9 MB` and Quit.
    private static let valueColumn: CGFloat = 76

    /// Quit shows for the launch the pointer arrived on: when the row's app is relaunched under the pointer, it hides
    /// until the pointer leaves and comes back (`QuitHover`).
    @State private var hover = QuitHover()

    var body: some View {
        let shown = pointedAt || hover.shows(launch)
        let button: AnyView? =
            shown ? quit.map { quit in AnyView(QuitButton(name: name) { send(quit) }) } : nil
        SizeRow(
            icon: icon, name: name, note: note, share: share, size: value, density: .compact, tiled: true,
            edgeAction: button, sizeColumn: Self.valueColumn, reservesSlot: false, hoverable: false
        )
        .pointerOver { hover.pointer(inside: $0, launch: launch) }
        .accessibilityLabel([name, note, value].compactMap(\.self).joined(separator: ", "))
        .accessibilityActions {
            // Read with the row as it is now, so it always names the launch VoiceOver describes.
            if let quit, let launch { Button("Quit \(name)") { quit(launch) } }
        }
    }

    /// A click on Quit: sent for the launch the pointer arrived on, only while the row still names it.
    private func send(_ quit: (QuitLaunch) -> Void) {
        if let armed = hover.armed, hover.shows(launch) { quit(armed) }
    }
}

/// A consumer row's Quit: `xmark.circle` in a quiet circle (`.inlineQuietCircle`), secondary until the pointer is over it.
private struct QuitButton: View {
    let name: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark.circle").font(WholeType.body)
        }
        .buttonStyle(.inlineQuietCircle)
        .accessibilityLabel("Quit \(name)")
        .help("Quit \(name)")  // design-lint: allow (an icon-only button's label)
    }
}

/// An icon on a small glass tile with a hairline and a thin rim around its artwork: the panel's lists (Quick Clean's
/// apps and their stack, the apps using the most, the Network's), each at `side`.
struct IconTile: View {
    let icon: RowIcon
    let side: CGFloat
    /// Its row is under the pointer.
    var lit = false
    /// Off, its row is left out: the icon loses its color and fades, which no icon does on its own.
    var on = true

    /// In a row, and in front of the stack: the footer's circles'.
    static let side = InlineButtonStyle.circleSize
    /// Between an icon's artwork and its tile's edge, against the side.
    nonisolated private static let rim: CGFloat = 0.085
    /// How much of an app icon's image its artwork fills: the rest is its margin.
    nonisolated private static let artwork: CGFloat = 0.82
    private static let corner: CGFloat = 0.29
    private static let glyph: CGFloat = 0.45

    static func shape(_ side: CGFloat) -> RoundedRectangle {
        RoundedRectangle(cornerRadius: side * corner, style: .continuous)
    }

    /// The icon's image in a tile `side` wide, its margin cut by the rim.
    nonisolated static func image(_ side: CGFloat) -> CGFloat { side * (1 - 2 * rim) / artwork }

    var body: some View {
        let shape = Self.shape(side)
        ZStack {
            shape.fill(WholeFill.selected)
            HighlightFill(shape, fill: lit ? WholeFill.selected : .clear)
            shape.strokeBorder(WholeColors.hairline, lineWidth: WholeMetrics.hairlineWidth)
            HighlightFill(
                shape.inset(by: WholeMetrics.hairlineWidth / 2).stroke(lineWidth: WholeMetrics.hairlineWidth),
                fill: lit ? WholeColors.hairline : .clear)
            switch icon {
            case .file(let url): FileIcon(path: url.path).frame(width: Self.image(side), height: Self.image(side))
            case .symbol(let name):
                Image(systemName: name).font(.system(size: side * Self.glyph)).foregroundStyle(.secondary)
            case .empty: EmptyView()
            }
        }
        .frame(width: side, height: side)
        .selectionTone(on)
    }
}

extension View {
    /// The same treatment for unpicked Clean icons and inactive tool illustrations.
    func selectionTone(_ on: Bool) -> some View {
        saturation(on ? 1 : 0)
            .opacity(on ? 1 : WholeOpacity.unpicked)
            .wholeAnimation(WholeMotion.hover, value: on)
    }
}

/// A file's Finder icon in a row, from `FileIcons`: never read in `body`, so a row made while the list scrolls (a
/// `LazyVStack` makes them as they come into view) or redrawn on hover costs no file system call and no first render
/// on the main thread. The cached icon when there is one, otherwise the generic folder icon until the real one is
/// ready (most rows are folders, so it rarely changes; a special folder or an app bundle then shows its own). A row
/// kept for another path (a rescan reuses the rows' ids) never shows the last path's icon: an icon read is shown only
/// for the path it was read for.
struct FileIcon: View {
    let path: String
    /// The last icon read, with its path.
    @State private var loaded: (path: String, image: NSImage)?

    var body: some View {
        let image = loaded.flatMap { $0.path == path ? $0.image : nil } ?? FileIcons.shared.cached(path)
        Image(nsImage: image ?? FileIcons.placeholder)
            .resizable()
            .scaledToFit()
            .task(id: path) {
                // Even when it's cached by now (read ahead since `body` looked): the cache isn't observed, so only
                // this brings it on screen.
                guard let icon = await FileIcons.shared.icon(for: path), !Task.isCancelled else { return }
                if loaded?.path != path || loaded?.image !== icon { loaded = (path, icon) }
            }
    }
}

/// Finder's icons for the disk's rows, by path (docs/design/README.md, "Design system", `SizeRow`). `NSWorkspace`'s
/// icon is read on a thread of its own, never the main thread, and rendered there once at the rows' and the Disk
/// detail's sizes and every screen's scale, so its first draw finds IconServices' rendering ready. Like the scanner's
/// workers, that thread turns iCloud materialization off before reading anything (an app bundle in iCloud Drive may
/// have its `Info.plist` and icon evicted), and shows the generic icon if it can't: a thread of its own, since the
/// policy is the thread's and a queue's threads are shared. Cold, the read and the first draw cost up to tens of
/// milliseconds for a single icon, a dropped frame each while a list scrolled. Kept in an `NSCache` for the app's life (the window and the popover's
/// drawer share it).
///
/// One read at a time, one per path, picked on the main actor when the last one ends: first the rows on screen that
/// are waiting (`icon(for:)`, in the order they asked; a row that goes away before its read starts leaves the line),
/// then the paths read ahead (`preload`). A new `preload` replaces the paths still waiting from the last one, so a
/// folder left or a window closed (`cancelPreload`) leaves no queue for the next folder's rows to wait behind.
final class FileIcons {
    static let shared = FileIcons()

    /// What a row shows until its icon is ready: the generic folder icon, made once.
    static let placeholder: NSImage = NSWorkspace.shared.icon(for: .folder)

    /// The icon sizes, in points: the rows' in the window and the popover (`SizeRow.Density`), and the Disk detail's
    /// (`WholeMetrics.diskDetailIcon`, at the standard type size), so selecting a row never renders its icon on the
    /// main thread.
    nonisolated private static let sizes: [CGFloat] = [
        SizeRow.Density.regular.icon, SizeRow.Density.compact.icon, SizeRow.resultIcon, IconTile.image(24),
        WholeMetrics.diskDetailIcon,
    ]

    private let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 2_000
        return cache
    }()
    /// The rows waiting for their icon, by path, each with its id.
    private var waiting: [String: [Int: CheckedContinuation<NSImage?, Never>]] = [:]
    /// The paths rows asked for, oldest first: read before `ahead`.
    private var asked: [String] = []
    /// The paths the last `preload` gave that aren't read yet.
    private var ahead: [String] = []
    /// The path being read.
    private var reading: String?
    private var nextID = 0

    /// An icon handed from its thread to the main actor, nil when it wasn't read. `NSImage` isn't `Sendable`; this one
    /// is made on that thread and only read on the main actor after.
    private struct Icon: @unchecked Sendable { let image: NSImage? }

    /// The icon if it's been read, without reading anything.
    func cached(_ path: String) -> NSImage? {
        cache.object(forKey: path as NSString)
    }

    /// The icon, read off the main thread if it isn't cached yet, ahead of the paths read ahead. Nil when the task is
    /// cancelled first (the row went away).
    func icon(for path: String) async -> NSImage? {
        if let image = cached(path) { return image }
        let id = nextID
        nextID += 1
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { return continuation.resume(returning: nil) }
                waiting[path, default: [:]][id] = continuation
                if !asked.contains(path) { asked.append(path) }
                readNext()
            }
        } onCancel: {
            Task { @MainActor in self.leave(path, id) }
        }
    }

    /// Reads the icons of `paths` that aren't cached, in order, after any row that asks: in place of the paths still
    /// waiting from the last call.
    func preload(_ paths: [String]) {
        ahead = paths.filter { cached($0) == nil }
        readNext()
    }

    /// Drops the paths still waiting to be read ahead (the window closed).
    func cancelPreload() {
        ahead = []
    }

    /// A row went away before its icon came: it leaves the line, and its path too if no other row waits for it.
    private func leave(_ path: String, _ id: Int) {
        guard let continuation = waiting[path]?.removeValue(forKey: id) else { return }
        continuation.resume(returning: nil)
        if waiting[path]?.isEmpty == true {
            waiting[path] = nil
            asked.removeAll { $0 == path }
        }
    }

    /// Starts the next read, unless one runs: the rows' first, then the ones ahead.
    private func readNext() {
        guard reading == nil else { return }
        while let path = asked.first ?? ahead.first {
            if asked.first != nil { asked.removeFirst() } else { ahead.removeFirst() }
            if let image = cached(path) {
                done(path, image)
                continue
            }
            reading = path
            // Every connected screen's scale (usually one or two), so no first draw renders it on the main thread.
            let scales = Set(NSScreen.screens.map(\.backingScaleFactor)).sorted()
            let thread = Thread {
                // Nothing this thread reads may download an iCloud file.
                let icon = Icon(
                    image: DiskScanner.Calls.live.disableMaterialization()
                        ? Self.read(path, scales: scales.isEmpty ? [2] : scales) : nil)
                Task { @MainActor in
                    let image = icon.image ?? Self.placeholder
                    self.reading = nil
                    self.cache.setObject(image, forKey: path as NSString)
                    self.done(path, image)
                    self.readNext()
                }
            }
            thread.qualityOfService = .userInitiated
            thread.start()
            return
        }
    }

    /// Hands `image` to the rows waiting for `path`.
    private func done(_ path: String, _ image: NSImage) {
        for continuation in (waiting.removeValue(forKey: path) ?? [:]).values { continuation.resume(returning: image) }
        asked.removeAll { $0 == path }
        ahead.removeAll { $0 == path }
    }

    /// `NSWorkspace`'s icon for `path`, rendered once at `sizes` (the rows' and the Disk detail's) and the screens'
    /// scales on this thread.
    nonisolated private static func read(_ path: String, scales: [CGFloat]) -> NSImage {
        let image = NSWorkspace.shared.icon(forFile: path)
        for scale in scales {
            // The size in points and the screen's scale as the transform, as a draw at that scale asks for it: a rect
            // in pixels with no context picks the main screen's scale on top (measured: 64 px for 16 pt at 2×, and
            // 32 px, not 16, at 1×).
            let transform = NSAffineTransform()
            transform.scale(by: scale)
            for points in sizes {
                var rect = CGRect(x: 0, y: 0, width: points, height: points)
                _ = image.cgImage(forProposedRect: &rect, context: nil, hints: [.ctm: transform])
            }
        }
        return image
    }
}

/// An inline notice: a quiet box (`quietBox()`), Whole's own symbol in the box's symbol column, centered on the text
/// (an outlined exclamation circle in the warning or error color, or the info circle, secondary: one family, told
/// apart by glyph and color, never the system's multicolor triangle), a heading in the title style with an optional
/// second line in caption, secondary, and a secondary capsule (`CapsuleButtonStyle`) only when there's something to
/// do. An error's heading and detail use `errorText`. The box itself is never tinted. A `PermissionRow` lays its
/// symbol and text out the same way.
struct Banner<Action: View>: View {
    @Environment(\.wholeTypeScale) private var typeScale
    enum Kind { case info, warning, error }

    let kind: Kind
    let message: String
    var detail: String?
    @ViewBuilder var action: Action

    var body: some View {
        HStack(spacing: 0) {
            // The symbol is centered on the text, one line or two.
            HStack(spacing: WholeMetrics.boxGap) {
                symbol.font(typeScale.headline).frame(width: WholeMetrics.boxSymbol).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: WholeMetrics.lineGap) {
                    Text(message)
                        .font(typeScale.title)
                        .foregroundStyle(kind == .error ? WholeColors.errorText : Color.primary)
                        .transaction { $0.animation = nil }
                    if let detail {
                        Text(detail)
                            .font(typeScale.caption)
                            .foregroundStyle(kind == .error ? WholeColors.errorText : Color.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            // Reflow immediately while the banner itself moves with the window.
                            .transaction { $0.animation = nil }
                    }
                }
                // Move the text block with the banner, while its glyphs lay out without animation inside it.
                .geometryGroup()
            }
            Spacer(minLength: WholeMetrics.boxGap)
            action
        }
        .quietBox()
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var symbol: some View {
        switch kind {
        case .warning: Image(systemName: "exclamationmark.circle").foregroundStyle(WholeColors.warning)
        case .error: Image(systemName: "exclamationmark.circle").foregroundStyle(WholeColors.error)
        case .info: Image(systemName: "info.circle").foregroundStyle(.secondary)
        }
    }
}

/// The quiet box an inline notice or a setting sits in (a `Banner`, a `SettingRow`, a `PermissionRow`), as System
/// Settings draws its own: the surface fill and a hairline, never tinted, in the cards' corners (`cardRadius`, the one
/// radius for every box Whole draws, in the popover and the window alike), with the section inset at its sides
/// (`WholeMetrics.boxPadding`).
private struct QuietBox: ViewModifier {
    @Environment(\.wholeTheme) private var theme
    func body(content: Content) -> some View {
        content
            .padding(WholeMetrics.boxPadding)
            .background {
                let shape = theme.shape(.card)
                shape.fill(WholeFill.surface)
                    .overlay(shape.strokeBorder(WholeColors.hairline, lineWidth: WholeMetrics.hairlineWidth))
            }
    }
}

extension View {
    /// Sets this in a quiet box (`QuietBox`).
    func quietBox() -> some View { modifier(QuietBox()) }
}

extension Banner where Action == EmptyView {
    init(kind: Kind, message: String, detail: String? = nil) {
        self.init(kind: kind, message: message, detail: detail) { EmptyView() }
    }
}

/// A moment's confirmation after an action ("Path copied"): a glass capsule at the bottom center with a symbol and a
/// few words, gone after `Toast.duration`, announced to VoiceOver. Only for confirmations: anything the user has to
/// act on is a `Banner`. macOS has no toast control, so it stays rare.
struct Toast: Equatable {
    let symbol: String
    let message: String
    /// Each toast is new, so the same message shown again restarts its time and is announced again.
    let id = UUID()

    static let duration = Duration.seconds(2)
}

private struct ToastModifier: ViewModifier {
    @Binding var toast: Toast?
    let above: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.wholeTheme) private var theme

    /// Between the symbol and the words: a little tighter than a row's icon gap, in a small capsule.
    static let symbolGap: CGFloat = 8

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let toast {
                    HStack(spacing: Self.symbolGap) {
                        Image(systemName: toast.symbol).foregroundStyle(.secondary)
                        Text(toast.message)
                    }
                    .font(WholeType.body)
                    .padding(WholeMetrics.toastPadding)
                    .wholeSurface(.panel, in: theme.shape(.control))
                    .padding(.bottom, above + WholeMetrics.inset)
                    .transition(WholeMotion.toastTransition(reduceMotion: reduceMotion))
                    .accessibilityHidden(true)  // Announced instead.
                }
            }
            .wholeAnimation(WholeMotion.toast, value: toast)
            .task(id: toast) {
                guard let toast else { return }
                AccessibilityNotification.Announcement(toast.message).post()
                guard (try? await Task.sleep(for: Toast.duration)) != nil else { return }
                self.toast = nil
            }
    }
}

extension View {
    /// Shows `toast` over the bottom of this view, `above` what's there, and clears it after `Toast.duration`.
    func toast(_ toast: Binding<Toast?>, above: CGFloat = 0) -> some View {
        modifier(ToastModifier(toast: toast, above: above))
    }
}

/// Where a list is in a tree: a back button, then the folders from the root to the one shown, chevrons between them.
/// Every crumb but the last is a quiet inline link (`.inlineQuiet`) back to its folder; the last, the folder shown, is
/// text, primary. Back (⌘[, and Go ▸ Enclosing Folder's ⌘↑) goes up one, an inline symbol, disabled at the root. The
/// middle crumbs truncate first. Back's chevron and the separators are the chevron style, as a row's: one family of
/// navigation glyphs, Back's hit area the inline button's padding around a `backSize` frame.
struct Breadcrumbs: View {
    @Environment(\.wholeTypeScale) private var typeScale
    struct Crumb: Identifiable, Equatable {
        let id: Int
        let name: String
    }

    let crumbs: [Crumb]
    /// What Back does with one crumb alone: a list in the folders' place goes back to them.
    var back: (() -> Void)?
    let go: (Int) -> Void

    /// Back's glyph frame: a crumb's line height tall and narrow enough that the chevron sits on the text line when its
    /// hover highlight aligns with the list's surface edge (`column.edge`), while keeping a comfortable hit area with
    /// `InlineButtonStyle.padding` (24 × 22 pt).
    static let backSize = CGSize(width: 12, height: 16)

    var body: some View {
        HStack(spacing: WholeMetrics.rowGap) {
            Button {
                if crumbs.count > 1 { go(crumbs[crumbs.count - 2].id) } else { back?() }
            } label: {
                Image(systemName: "chevron.left")
                    .font(typeScale.chevron)
                    .frame(width: Self.backSize.width, height: Self.backSize.height)
            }
            .buttonStyle(.inline)
            .keyboardShortcut("[", modifiers: .command)
            .disabled(crumbs.count < 2 && back == nil)
            .help("Back")  // design-lint: allow (an icon-only button's label)
            .accessibilityLabel("Back")
            ForEach(crumbs.indices, id: \.self) { index in
                if index > 0 {
                    Image(systemName: "chevron.right")
                        .font(typeScale.chevron)
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                Group {
                    if index == crumbs.count - 1 {
                        // Where the list is: text, not a link, set in the link's padding so nothing moves.
                        Text(crumbs[index].name)
                            .padding(.horizontal, InlineButtonStyle.padding.width)
                            .padding(.vertical, InlineButtonStyle.padding.height)
                            .accessibilityAddTraits(.isHeader)
                    } else {
                        Button(crumbs[index].name) { go(crumbs[index].id) }
                            .buttonStyle(.inlineQuiet)
                    }
                }
                .lineLimit(1)
                .truncationMode(.middle)
                .layoutPriority(index == crumbs.count - 1 || index == 0 ? 1 : 0)
            }
            Spacer(minLength: 0)
        }
        .font(typeScale.body)
    }
}

/// Uses the native overlay scrollbar for the browser, without a permanent gutter or a custom thumb.
/// The probe lives inside the scroll content so it only changes its own enclosing scroll view.
struct OverlayScrollStyle: NSViewRepresentable {
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) { view.configure() }

    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            configure()
        }

        func configure() {
            DispatchQueue.main.async { [weak self] in
                guard let scroll = self?.enclosingScrollView else { return }
                scroll.scrollerStyle = .overlay
                scroll.autohidesScrollers = true
                scroll.verticalScroller?.controlSize = .small
            }
        }
    }
}
