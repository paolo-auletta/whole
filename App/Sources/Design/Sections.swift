import SwiftUI
import WholeKit

/// A name-and-value row: the name on the left, secondary, in the label style, and its stats on the right: a chart's
/// `Load … peak 83% avg 22%`, the cores' `busiest 46%`, a detail's key and value. The name is one Rounded run, the
/// stats one Mono run each (`WholeType.Mono`), labels secondary and values primary.
struct RowHeader: View {
    @Environment(\.wholeTypeScale) private var typeScale
    /// A value with an optional quieter label before it (`peak 40%`), `loading` (`PendingDots`) while a value is
    /// being read on demand (a short read), or `measuring` (a still `—`, secondary) while a long measurement hasn't
    /// reached it. Stats are set apart by space, not a separator.
    struct Stat {
        enum Content {
            case text(String)
            case loading
        }

        let label: String?
        let content: Content
        /// A text color for the value (a warning's text step, `WholeColors.levelText`); nil for the usual ink.
        let color: Color?
        /// A transient state in the value's place: secondary, as every transient state.
        var pending = false

        /// A value being read on demand, drawn as `PendingDots`.
        static let loading = Stat(label: nil, content: .loading, color: nil, pending: true)
        /// A value a long measurement hasn't reached yet (a running speed test's upload): a still `—`, secondary, as a
        /// transient state. Never `PendingDots`, which redraw every frame: through a test that lasts tens of seconds
        /// that's real energy, and the measurement's own progress is what changes the row.
        static let measuring = Stat(MonitorFormat.missing, pending: true)

        init(_ label: String, _ value: String, color: Color? = nil) {
            self.label = label
            self.content = .text(value)
            self.color = color
        }

        /// A value alone in a text color (a warning's text step), or the usual ink (nil).
        init(_ value: String, color: Color?) {
            self.label = nil
            self.content = .text(value)
            self.color = color
        }

        init(_ value: String, pending: Bool = false) {
            self.label = nil
            self.content = .text(value)
            self.color = nil
            self.pending = pending
        }

        private init(label: String?, content: Content, color: Color?, pending: Bool) {
            self.label = label
            self.content = content
            self.color = color
            self.pending = pending
        }

        fileprivate var ink: AnyShapeStyle {
            if pending { return AnyShapeStyle(.secondary) }
            return color.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.primary)
        }
    }

    let title: String
    let stats: [Stat]
    @Environment(\.isLayout) private var isLayout

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).foregroundStyle(.secondary).font(isLayout ? typeScale.body : typeScale.label)
            Spacer()
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                ForEach(stats.indices, id: \.self) { index in
                    HStack(alignment: .firstTextBaseline, spacing: typeScale.mono(WholeType.Mono.label).spaceWidth) {
                        if let label = stats[index].label {
                            Text(mono: label, typeScale.mono(WholeType.Mono.label)).foregroundStyle(.secondary)
                        }
                        switch stats[index].content {
                        case .text(let value):
                            RowFigure(text: value).foregroundStyle(stats[index].ink)
                        case .loading:
                            PendingDots()
                                .accessibilityLabel("Calculating")
                        }
                    }
                }
            }
        }
        .font(typeScale.label)
    }
}

/// A size or a rate in a row (`SizeRow`, `RowHeader`): Geist Mono, its unit quieter (`Text(figure:_:)`). In the window's
/// layouts it stays at the popover's size while the words around it grow.
struct RowFigure: View {
    @Environment(\.isLayout) private var isLayout
    @Environment(\.wholeTypeScale) private var typeScale
    let text: String
    var selected = false

    var body: some View {
        Text(
            figure: text, isLayout ? WholeType.Mono.Style(size: 12) : typeScale.mono(WholeType.Mono.label),
            unit: selected ? WholeColors.onDiskSelectionSecondary : .secondary)
    }
}

/// Three small dots that lift in a quiet left-to-right wave while a value is being read on demand. Built on a hidden `WholeType.Mono.label` glyph so its baseline and line height match a real
/// value and nothing shifts when the number arrives. Runs a `TimelineView` only while mounted, and stays static under
/// Reduce Motion.
struct PendingDots: View {
    @Environment(\.wholeTypeScale) private var typeScale
    static let dotSize: CGFloat = 3.5
    static let dotGap: CGFloat = 3
    static let lift: CGFloat = 2.5
    private static let count = 3
    private static let width = CGFloat(count) * dotSize + CGFloat(count - 1) * dotGap

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Hidden mono digit preserves the exact `firstTextBaseline` and line height of a real stat value.
        Text(mono: "0", typeScale.mono(WholeType.Mono.label))
            .hidden()
            .frame(width: Self.width)
            .overlay {
                // Read once per update, not per dot: the system's setting comes from SwiftUI's environment.
                let still = reduceMotion || WholeMotion.isReduced
                TimelineView(.animation(paused: still)) { timeline in
                    let time = timeline.date.timeIntervalSinceReferenceDate
                    HStack(spacing: Self.dotGap) {
                        ForEach(0..<Self.count, id: \.self) { index in
                            let wave = still ? 0 : Self.wave(at: time, dot: index)
                            Circle()
                                .fill(Color.primary.opacity(still ? 0.45 : 0.28 + 0.52 * wave))
                                .frame(width: Self.dotSize, height: Self.dotSize)
                                .offset(y: 1 - Self.lift * wave)
                        }
                    }
                }
            }
    }

    /// Smooth 0…1 wave height for `dot` at `time`, using a squared sine arch with a calm rest between sweeps.
    static func wave(at time: TimeInterval, dot: Int) -> Double {
        let period = WholeMotion.pendingWave
        let raw = (time - Double(dot) * WholeMotion.pendingStagger).truncatingRemainder(dividingBy: period)
        let phase = raw < 0 ? raw + period : raw
        guard phase < WholeMotion.pendingPulse else { return 0 }
        let s = sin(.pi * (phase / WholeMotion.pendingPulse))
        return s * s
    }
}

/// A popover's header: an SF Symbol, secondary, and a title, in the title style, on one line (truncated at the end),
/// `WholeMetrics.headerPadding` above and below. A window's section has its own (`WindowSectionHeader`), on the
/// traffic lights' line.
struct PanelHeader: View {
    let symbol: String
    let title: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(title)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .font(WholeType.title)
        .padding(.horizontal, WholeMetrics.inset)
        .padding(.vertical, WholeMetrics.headerPadding)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// The popover's mode switch (`DetailHeader`): what a detail shows, its trend or the apps behind it. The Monitor's gauges
/// and the Network's charts both use it, so a detail behaves the same in every section.
enum DetailMode: Hashable {
    case trend, apps
}

/// The group title on top of a popover detail (docs/design/README.md, "Popover grid"): what it shows on the left, in
/// `WholeType.label` in primary ink (as a `SwitchRow`'s title, "Stay awake with the lid closed") so it reads above
/// the secondary `RowHeader` chart names under it, with its tip when it has one, and the compact Trend | Apps switch
/// (`ExpandingSegmentedControl`) on the right, aligned to the title's first text baseline on the content edge
/// (`PanelGrid`). The Monitor's gauge drawer and the Network's charts share it, so both switch the same way.
struct DetailHeader: View {
    let title: String
    var tip: String?
    @Binding var mode: DetailMode

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: WholeMetrics.boxGap) {
            Group {
                if let tip {
                    Text(title).wholeTip(tip)
                } else {
                    Text(title)
                }
            }
            .font(WholeType.label)
            .lineLimit(1)
            .accessibilityAddTraits(.isHeader)
            .contentTransition(.opacity)
            .wholeAnimation(WholeMotion.swap, value: title)
            Spacer(minLength: 0)
            // At rest only the mode shown; the pointer opens it toward the title to switch.
            ExpandingSegmentedControl(
                items: [.init(value: DetailMode.trend, title: "Trend"), .init(value: .apps, title: "Apps")],
                selection: $mode, label: "Show"
            )
            .fixedSize()
        }
        .padding(.horizontal, PanelGrid.content)
        .padding(.top, PanelGrid.headerTop)
        .padding(.bottom, PanelGrid.headerBottom)
        .accessibilityElement(children: .contain)
    }
}

/// A footer, and any line laid out like one (the disk drawer's top line): a quiet status line on the left, secondary
/// (Rounded `WholeType.label` for human status lines, or `Text(mono:_:)` at `WholeType.Mono.label` for a version
/// stamp), and the primary action on the right (a `ShortcutButton`), its keycaps on the content edge (`PanelGrid`).
/// `bottom` is the padding under it: `footerPadding`, or the edge inset when rows follow it (the drawer), so the rows'
/// highlights sit like the cards'.
struct PanelFooter<Status: View, Action: View>: View {
    var bottom = WholeMetrics.footerPadding
    @ViewBuilder let status: Status
    @ViewBuilder let action: Action

    var body: some View {
        HStack(spacing: WholeMetrics.boxGap) {
            status.foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 0)
            action.fixedSize()
        }
        // Both ends on the content edge (`PanelGrid`): the keycaps end where the bars, values and controls above do;
        // the highlight, drawn into the button's padding, reaches a little past it only under the pointer.
        .padding(.horizontal, PanelGrid.content)
        .padding(.top, WholeMetrics.footerPadding)
        .padding(.bottom, bottom)
    }
}

/// A bar of capsule segments, 2 pt apart, one color each: the disk bar's used, purgeable and free. Equatable, so an
/// animation that passes it whole segments redraws it only when one changes, not on every frame.
struct SegmentBar: View, Equatable {
    let colors: [Color]
    /// Each segment's, 1 without.
    var opacities: [Double]?
    /// The radius its left end follows, where it's inside a round one: the segments there are as tall as the curve
    /// leaves room for, each with its own round tips (a mask would cut them slanted).
    var leadingRadius: CGFloat = 0

    nonisolated static let gap: CGFloat = 2
    /// The popover's segment pitch: its 56 segments across its 312 pt bar (the 340 pt panel less two section insets),
    /// about 3.6 pt each and the gap.
    nonisolated static let pitch: CGFloat = 5

    /// How many segments a bar `width` wide takes at `pitch`: never fewer than the popover's
    /// (`MonitorGauge.diskSegments`), so a wide bar has more of them, not wider ones (which would round into dots).
    nonisolated static func count(fitting width: CGFloat, pitch: CGFloat = pitch) -> Int {
        guard width.isFinite, width > 0 else { return MonitorGauge.diskSegments }
        return max(Int((width + gap) / pitch), MonitorGauge.diskSegments)
    }

    /// Segments lit for a share of 0 to 1 (a scan's progress): at least one once anything is found, none for nil.
    nonisolated static func lit(_ share: Double?, of count: Int) -> Int {
        guard let share, share > 0, count > 0 else { return 0 }
        return min(max(Int((min(share, 1) * Double(count)).rounded()), 1), count)
    }

    var body: some View {
        Canvas { context, size in
            let count = colors.count
            guard count > 0 else { return }
            let width = (size.width - Self.gap * CGFloat(count - 1)) / CGFloat(count)
            guard width > 0, size.height > 0 else { return }  // Before layout.
            for (index, color) in colors.enumerated() {
                let x = CGFloat(index) * (width + Self.gap)
                let cut = PillInsets.cut(at: x + width / 2, radius: min(leadingRadius, size.height / 2))
                let rect = CGRect(x: x, y: cut, width: width, height: size.height - 2 * cut)
                if let opacities, opacities.indices.contains(index) { context.opacity = opacities[index] }
                context.fill(Path(roundedRect: rect, cornerRadius: width / 2), with: .color(color))
            }
        }
        .accessibilityHidden(true)
    }
}

/// A small panel that explains what's under the pointer (a part of the disk bar, the footer's status, a detail's key):
/// the popover's glass in the cards' corners, `WholeMetrics.tipPadding` inside, sized to its content. Whole's own, never
/// a system tooltip, so it reads as part of the app. Glass on glass is the one exception it makes (docs/design/README.md,
/// "The panel"): it's small, floating and gone when the pointer leaves. One line, or, with `wraps`, lines up to
/// `WholeMetrics.tipMaxWidth`. It draws nothing on its own: the view that shows it on hover places it.
struct TipPanel<Content: View>: View {
    @Environment(\.wholeTheme) private var theme
    var wraps = false
    /// Optional maximum outer width for a single-line tip so long labels truncate instead of overflowing their container.
    var maxWidth: CGFloat?
    @ViewBuilder let content: Content

    var body: some View {
        let inset = WholeMetrics.tipPadding.leading + WholeMetrics.tipPadding.trailing
        Group {
            if wraps {
                BoundedTipLayout(maxWidth: maxWidth.map { max($0 - inset, 0) } ?? WholeMetrics.tipMaxWidth) {
                    VStack(alignment: .leading, spacing: WholeMetrics.lineGap) { content }
                        .multilineTextAlignment(.leading)
                }
            } else if let maxWidth {
                BoundedTipLayout(maxWidth: max(maxWidth - inset, 0)) {
                    content.lineLimit(1)
                }
            } else {
                content.lineLimit(1).fixedSize()
            }
        }
        .padding(WholeMetrics.tipPadding)
        .wholeSurface(.panel, in: theme.shape(.card))
        .accessibilityElement(children: .combine)
    }
}

/// Measures a wrapped tip against `maxWidth` and unbounded height, ignoring the small anchor's proposal from `.overlay`,
/// so short tips shrink-wrap and multi-line tips grow to their full wrapped height inside the glass container.
private struct BoundedTipLayout: Layout {
    let maxWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        let fitted = subview.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
        return CGSize(width: min(fitted.width, maxWidth), height: fitted.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let subview = subviews.first else { return }
        subview.place(
            at: bounds.origin, anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

/// A color dot that names a part: a `BarTip`'s, the memory legend's. `WholeMetrics.dot` across, `dotGap` before its
/// name.
struct Swatch: View {
    let color: Color

    init(_ color: Color) { self.color = color }

    var body: some View {
        Circle().fill(color).frame(width: WholeMetrics.dot, height: WholeMetrics.dot).accessibilityHidden(true)
    }
}

/// What a hovered part of a bar is, in a one-line `TipPanel` (the disk bar's categories, purgeable and free): a swatch
/// in the part's color and its name in the label style, secondary, then its size in Geist Mono. Nothing else: what
/// it's a share of is the line under the bar.
struct BarTip: View, Equatable {
    let color: Color
    let name: String
    let value: String
    /// Optional maximum outer width so a long folder name truncates in the middle while keeping `value` intact.
    var maxWidth: CGFloat?

    /// Between the name and the value.
    static let gap: CGFloat = 8

    var body: some View {
        TipPanel(maxWidth: maxWidth) {
            HStack(alignment: .firstTextBaseline, spacing: Self.gap) {
                HStack(spacing: WholeMetrics.dotGap) {
                    Swatch(color)
                    Text(name).font(WholeType.label).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Text(figure: value, WholeType.Mono.body).fixedSize()
            }
        }
    }
}

/// Facts in a `TipPanel` (what the footer's short status stands for): one fact a line as metadata (Geist Mono
/// caption), primary, then a footnote, secondary. No title: the status it explains is right under it.
struct FactsTip: View {
    let lines: [String]
    var footnote: String?

    var body: some View {
        TipPanel {
            VStack(alignment: .leading, spacing: WholeMetrics.lineGap) {
                ForEach(lines, id: \.self) { Text(mono: $0, WholeType.Mono.caption).foregroundStyle(.primary) }
                if let footnote { Text(mono: footnote, WholeType.Mono.caption).foregroundStyle(.secondary) }
            }
        }
    }
}

/// Where a tip goes (`wholeTip`, the disk footer's facts): above the view it explains, `WholeMetrics.tipGap` from it
/// (below when there's no room above), with a corner on its `pin` (the view itself, or the info symbol in it): opening
/// to the right from the pin's leading edge, or to the left from its trailing edge when it wouldn't fit on the right,
/// then kept inside the window or panel (`tipBounds`). Never centered on the view, and never over it.
enum TipPlacement {
    /// The least room between a tip and the window's or panel's edge.
    static let margin: CGFloat = WholeMetrics.edgeInset

    /// The tip's offset from `anchor`'s top leading corner (the view it's an overlay of), all in global coordinates.
    static func offset(anchor: CGRect, pin: CGRect, size: CGSize, bounds: CGRect?) -> CGSize {
        let gap = WholeMetrics.tipGap
        var x = pin.minX
        var y = anchor.minY - gap - size.height
        if let bounds {
            if x + size.width > bounds.maxX - margin { x = pin.maxX - size.width }
            x = max(min(x, bounds.maxX - margin - size.width), bounds.minX + margin)
            if y < bounds.minY + margin { y = anchor.maxY + gap }
        }
        return CGSize(width: x - anchor.minX, height: y - anchor.minY)
    }
}

/// Header tips sit directly over the scan status. Keep the surface opaque in both themes.
private struct HeaderTip: View {
    @Environment(\.wholeTheme) private var theme
    let text: String
    let keys: [String]
    let maxWidth: CGFloat

    var body: some View {
        let shape = theme.shape(.card)
        BoundedTipLayout(maxWidth: maxWidth - 2 * WholeMetrics.boxGap) {
            HStack(spacing: WholeMetrics.boxGap) {
                Text(text).font(WholeType.label).foregroundStyle(.primary)
                if !keys.isEmpty { Keycap(keys).foregroundStyle(.secondary) }
            }
        }
        .padding(.horizontal, WholeMetrics.boxGap)
        .padding(.vertical, WholeMetrics.edgeInset)
        .background {
            shape.fill(WholeSurface.panel)
                .overlay(shape.strokeBorder(WholeColors.hairline, lineWidth: WholeMetrics.hairlineWidth))
                .shadow(color: WholeColors.shadow.opacity(0.55), radius: WholeMetrics.edgeInset, y: WholeMetrics.rowGap)
        }
    }
}

/// Whole's own tooltip (`wholeTip`): a `TipPanel` placed by `TipPlacement` (above the view, a corner on it, inside the
/// window or panel), after the pointer has rested on it for `WholeMotion.tipDelay`, gone as soon as it leaves (or the
/// view goes). It fades with
/// `WholeMotion.tip` (not under Reduce Motion), takes no clicks, and gives VoiceOver its text as the view's hint. Not
/// for a menu button: AppKit's menu tracking takes the pointer's hover, so the tip would stay.
private struct WholeTip: ViewModifier {
    let text: String
    let mono: Bool
    /// A shortcut after the text, as keycaps.
    var keys: [String] = []
    var header = false
    /// Off, hovering opens nothing (`truncationTip` while its text shows whole).
    var enabled = true

    @State private var hovered = false
    /// Debug: `-WholeDebugTips YES` starts with every tip shown, for screenshots.
    @State private var shown = Self.debugShown
    /// The view's frame and the tip's size, in the window's coordinates, for the placement.
    @State private var anchor = CGRect.zero
    @State private var size = CGSize.zero
    @Environment(\.tipBounds) private var bounds
    @Environment(\.isEnabled) private var isEnabled

    #if DEBUG
        private static var debugShown: Bool { UserDefaults.standard.bool(forKey: "WholeDebugTips") }
    #else
        private static let debugShown = false
    #endif

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { anchor = $0 }
            // Disabled (a rescan dims the details), it closes: the pointer leaving may not be reported then.
            .pointerOver { hovered = $0 && isEnabled }
            .onChange(of: isEnabled) { _, enabled in
                if !enabled { hovered = false }
            }
            .onChange(of: enabled) { _, enabled in
                if !enabled { shown = false }
            }
            .task(id: hovered && enabled) {
                guard hovered && enabled else {
                    if !Self.debugShown { shown = false }
                    return
                }
                guard (try? await Task.sleep(for: WholeMotion.tipDelay)) != nil else { return }
                shown = true
            }
            .onDisappear {
                hovered = false
                shown = false
            }
            .overlay(alignment: .topLeading) {
                if shown && enabled {
                    tip
                        .onGeometryChange(for: CGSize.self, of: { $0.size }) { size = $0 }
                        // Placed once its size is known, so it never shows in a wrong place first.
                        .opacity(size == .zero ? 0 : 1)
                        .offset(offset)
                        .transition(.opacity)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .wholeAnimation(WholeMotion.tip, value: shown && enabled)
            .preference(key: TipOpenKey.self, value: shown && enabled)
            .accessibilityHint(enabled ? text : "")
    }

    @ViewBuilder private var tip: some View {
        if header {
            HeaderTip(text: text, keys: keys, maxWidth: maxWidth)
        } else {
            TipPanel(wraps: true, maxWidth: maxWidth) {
                if mono {
                    Text(mono: text, WholeType.Mono.caption)
                } else if !keys.isEmpty {
                    HStack(spacing: WholeMetrics.boxGap) {
                        Text(text).font(WholeType.caption)
                        Keycap(keys)
                    }
                } else {
                    Text(text).font(WholeType.caption)
                }
            }
        }
    }

    private var offset: CGSize {
        var pin = anchor
        if header {
            pin.origin.x = anchor.midX - size.width / 2
            pin.size.width = size.width
        }
        return TipPlacement.offset(anchor: anchor, pin: pin, size: size, bounds: bounds)
    }

    /// The tip's outer width at most: its usual wrapping width, narrowed to fit its bounds with a margin on each side
    /// (a drawer in the 340 pt panel is narrower than a full-width tip).
    private var maxWidth: CGFloat {
        let full = WholeMetrics.tipMaxWidth + WholeMetrics.tipPadding.leading + WholeMetrics.tipPadding.trailing
        guard let bounds else { return full }
        return min(full, bounds.width - 2 * TipPlacement.margin)
    }
}

/// A one-line text's `wholeTip` with its full text, only while the text is shortened: it compares the width the text
/// is given with the width it would take (a hidden copy at its ideal size behind it), so a name that shows whole
/// never repeats itself in a tip over the next row.
private struct TruncationTip: ViewModifier {
    let text: String
    @State private var shownWidth: CGFloat = 0
    @State private var fullWidth: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { shownWidth = $0 }
            .background(alignment: .leading) {
                content.fixedSize().hidden().accessibilityHidden(true)
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { fullWidth = $0 }
            }
            .modifier(WholeTip(text: text, mono: false, enabled: fullWidth > shownWidth + 0.5))
    }
}

/// Publishes this view's frame as the room tips have (`EnvironmentValues.tipBounds`): the window's content, the
/// popover's panel.
private struct TipBoundsReader: ViewModifier {
    @State private var frame: CGRect?

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { frame = $0 }
            .environment(\.tipBounds, frame)
    }
}

/// Whether a `wholeTip` inside is showing, for `raisesOpenTip()`.
struct TipOpenKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

/// Draws this view above its siblings while a tip inside it shows, so a tip that opens downward (no room above, in a
/// bounded list or drawer) isn't painted over by the rows after it.
private struct RaisesOpenTip: ViewModifier {
    @State private var open = false

    func body(content: Content) -> some View {
        content
            .onPreferenceChange(TipOpenKey.self) { open = $0 }
            .zIndex(open ? 1 : 0)
    }
}

extension EnvironmentValues {
    /// The room a `wholeTip` must stay inside, in global coordinates: the window's or the panel's content
    /// (`tipBounds()`); nil leaves it unbounded.
    @Entry var tipBounds: CGRect?
    /// Which color each disk category takes (`WholeColors.category`): the last scan's ranking, set where the disk
    /// analyzer's model is (the popover, the window's Disk section), so the bar, the rows and the tips agree.
    @Entry var diskCategoryRanking = DiskCategoryRanking.standard
}

extension View {
    /// Explains this view in Whole's own tip on hover (`WholeTip`): a sentence in the caption style, or, `mono`, a
    /// fact or a path in Geist Mono. Never `.help()`, which only labels an icon-only button.
    func wholeTip(_ text: String, mono: Bool = false, enabled: Bool = true) -> some View {
        modifier(WholeTip(text: text, mono: mono, enabled: enabled))
    }

    /// What a control does and the shortcut that does it from anywhere, in Whole's own tip.
    func wholeTip(_ text: String, keys: [String]) -> some View {
        modifier(WholeTip(text: text, mono: false, keys: keys))
    }

    func headerTip(_ text: String, keys: [String] = [], enabled: Bool = true) -> some View {
        modifier(WholeTip(text: text, mono: false, keys: keys, header: true, enabled: enabled))
            .raisesOpenTip()
    }

    /// Shows a one-line text's full `text` in a tip while it's shortened (`TruncationTip`): a row's name or note.
    func truncationTip(_ text: String) -> some View {
        modifier(TruncationTip(text: text))
    }

    /// Makes this view the room its descendants' tips stay inside (`TipBoundsReader`): set on a window's or a
    /// panel's root.
    func tipBounds() -> some View {
        modifier(TipBoundsReader())
    }

    /// Lifts a row or header above the ones after it while its tip shows (`RaisesOpenTip`): set on each row of a list
    /// whose tips can open downward.
    func raisesOpenTip() -> some View {
        modifier(RaisesOpenTip())
    }
}

/// A setting inside a popover section: its symbol on the lists' `IconTile`, its name in the label style over a line that says what
/// it does or what it's doing (caption, secondary; it may hold an `.inline` action, kept uncombined so VoiceOver
/// reaches it), and the system's own switch, small, on the right, on the content edge as a
/// section's text. The Awake section's lid row.
struct SwitchRow<Detail: View>: View {
    @Environment(\.wholeTypeScale) private var typeScale
    let symbol: String
    let title: String
    @Binding var isOn: Bool
    @ViewBuilder var detail: Detail

    var body: some View {
        HStack(alignment: .center, spacing: typeScale.scaled(SizeRow.Density.compact.iconGap)) {
            IconTile(icon: .symbol(symbol), side: typeScale.scaled(IconTile.side))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: WholeMetrics.lineGap) {
                Text(title).font(typeScale.label)
                detail
                    .font(typeScale.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .focusRing(Capsule())
                .clickPointer()
        }
        .padding(.horizontal, PanelGrid.content)
        .padding(.vertical, PanelGrid.sectionPadding)
    }
}
