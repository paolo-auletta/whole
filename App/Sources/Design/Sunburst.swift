import SwiftUI
import WholeKit

/// The disk's sunburst (docs/design/README.md, "Disk analyzer"): a scan's folders as rings around the folder shown,
/// from a `DiskSunburst` layout (WholeKit), the second view of the window's Disk section beside the list.
///
/// - **Rings:** each arc its folder's share of the folder shown, one ring a level, largest first clockwise from the
///   top, in its folder's dominant category's color (`WholeColors.category`, by the scan's ranking), each ring a step
///   quieter (`WholeOpacity.ring`); a protected folder or one that couldn't be read in the uncovered gray, and a
///   folder's folded thin subfolders as one arc in the track color. `WholeMetrics.arcGap` between arcs and rings, the
///   surface showing through. The selected arc has a stepped outline of its own tint (`WholeColors.arcSelection`).
/// - **The hole:** the folder's name and its total (Geist Mono). A `.still` button that goes up, as Back, with the
///   rows' hover and press (`HighlightFill`), and a back chevron when there's somewhere to go.
/// - **Hover:** the arc under the pointer and what's inside it stay as they are, the rest mute to
///   `WholeOpacity.muted` (the disk bar's hover), and its `BarTip` (name and size) floats over its middle, inside the
///   chart. It changes only when the pointer crosses into another arc, so the rings redraw on that, never on a move.
/// - **Clicks:** a click on an arc selects its folder (`select`), a click on a gap clears the selection, a double
///   click opens it (`open`); a right click shows `menu` for the hovered folder. Dragging an arc takes a reference
///   to its folder.
/// - **Motion:** opening a folder zooms into it (`SunburstZoom`): its arc's wedge widens to the whole circle as its
///   rings move in a level each, so its arc goes into the hole and its subfolders take the first ring, while the
///   folders around it fade out; going up zooms back out the same way, the folder shrinking into its wedge as its
///   siblings fade in (`WholeMotion.sunburstZoom`). Every ring moves on the animation's one curve, most at its start
///   and least at its end, either way (`DiskSunburst.ZoomWindow`), and the detail that only one of the two layouts
///   draws (a thin folder one folds, a ring coming in from the edge) fades with it, so the zoom starts on the old
///   chart and ends on the new one exactly; it hands over to the still chart when its animation is done. The chart's
///   first appearance, or a new scan, reveals the finished rings clockwise from the top instead, every ring at once
///   behind one edge (`WholeMotion.sunburst`): the arcs never change shape, only the edge moves. Nothing moves under
///   Reduce Motion. Both redraw every frame while they run (half a second, on a click or a scan), one fill per color
///   and ring (`ArcFills`); the still rings redraw only when what they show changes.
/// - **VoiceOver:** every folder's arc is an element, its name and size, selectable and, when it opens, with Open.
///
/// Hit testing is a lookup (`DiskSunburst.Geometry.hit`: a distance and an angle, then a binary search of the ring).
struct Sunburst<Menu: View>: View {
    let layout: DiskSunburst
    /// The folder shown's name, over its total in the hole.
    let name: String
    /// The selected folder, by index in the tree.
    let selection: Int?
    /// Whether the hole goes up: false at the scan's root.
    let canGoUp: Bool
    var select: (Int?) -> Void = { _ in }
    var open: (Int) -> Void = { _ in }
    var up: () -> Void = {}
    /// A folder's path, for dragging its arc as a reference (`DiskReferenceDrag`); nil when it can't be dragged.
    var path: (Int) -> String? = { _ in nil }
    /// A folder's context menu (Open, Reveal in Finder, Copy Path), by index.
    @ViewBuilder var menu: (Int) -> Menu

    /// Non-`@Observable` box so recording pointer moves never invalidates `Sunburst.body` until the hovered arc changes.
    private final class PointerState {
        var location: CGPoint?
    }

    @Environment(\.diskCategoryRanking) private var ranking
    @Environment(\.isEnabled) private var isEnabled
    /// The hovered arc, kept whole so an arc of another layout with the same id never stands in for it. Debug:
    /// `-WholeDebugSunburstHover 3` starts with the arc of that id hovered, for screenshots.
    @State private var hovered: DiskSunburst.Arc?
    /// Last pointer location inside the chart, so hover and right-click resume at once when a zoom hands over.
    @State private var pointer = PointerState()
    @State private var tipSize = CGSize.zero
    /// A zoom in or out running, between the last layout and this one.
    @State private var zoom: SunburstZoom.Zoom?
    /// Counts the zooms, for their identity.
    @State private var zooms = 0
    /// Counts the sweeps: the rings sweep in again only when it changes (a new scan, or a layout the last one can't
    /// zoom to).
    @State private var sweeps = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    #if DEBUG
        private static var debugHover: Int? {
            UserDefaults.standard.object(forKey: "WholeDebugSunburstHover").map { _ in
                UserDefaults.standard.integer(forKey: "WholeDebugSunburstHover")
            }
        }
    #else
        // A computed property: a generic view can't have a static stored one.
        private static var debugHover: Int? { nil }
    #endif

    var body: some View {
        GeometryReader { proxy in
            let side = max(min(proxy.size.width, proxy.size.height), 0)
            let geometry = DiskSunburst.Geometry(radius: Double(side) / 2, rings: layout.rings)
            let hoveredArc = hovered.flatMap {
                layout.arcs.indices.contains($0.id) && layout.arcs[$0.id] == $0 ? $0 : nil
            }
            ZStack {
                ZStack {
                    // Kept while a zoom runs, so it doesn't sweep again when the zoom hands over to it.
                    SunburstSweep(
                        layout: layout, hovered: zoom == nil ? hoveredArc : nil, selection: selection,
                        ranking: ranking
                    )
                    .id(sweeps)
                    .opacity(zoom == nil ? 1 : 0)
                    if let zoom {
                        SunburstZoom(zoom: zoom, ranking: ranking) { id in
                            // The zoom hands over to the chart once its animation is done: its last frame is the new
                            // layout's, exactly, so nothing changes. A later zoom has its own id.
                            if self.zoom?.id == id { self.zoom = nil }
                        }
                        .id(zoom.id)
                    }
                }
                .contentShape(Circle())
                // The pointing hand over an arc, which a click selects.
                .pointerStyle(hovered != nil ? .link : nil)
                .pointerMoves { phase in
                    switch phase {
                    case .active(let point):
                        pointer.location = point
                        guard isEnabled, zoom == nil else {
                            if hovered != nil { hovered = nil }
                            return
                        }
                        let arc = hitArc(at: point, geometry: geometry, side: side)
                        if arc != hovered { hovered = arc }
                    case .ended:
                        pointer.location = nil
                        if hovered != nil { hovered = nil }
                    }
                }
                .gesture(
                    SpatialTapGesture().onEnded { tap in
                        guard isEnabled, zoom == nil else { return }
                        switch geometry.hit(
                            x: Double(tap.location.x - side / 2), y: Double(tap.location.y - side / 2), in: layout,
                            gap: Double(WholeMetrics.arcGap))
                        {
                        case .arc(let arc): if let folder = arc.folder { select(folder) }
                        case nil: select(nil)
                        case .center: break
                        }
                    }
                )
                .simultaneousGesture(
                    SpatialTapGesture(count: 2).onEnded { tap in
                        guard isEnabled, zoom == nil else { return }
                        if case .arc(let arc) = geometry.hit(
                            x: Double(tap.location.x - side / 2), y: Double(tap.location.y - side / 2), in: layout,
                            gap: Double(WholeMetrics.arcGap)),
                            let folder = arc.folder, arc.canOpen
                        {
                            open(folder)
                        }
                    }
                )
                .diskReference { point in
                    guard isEnabled, zoom == nil,
                        let folder = hitArc(at: point, geometry: geometry, side: side)?.folder
                    else { return nil }
                    return path(folder).map { ($0, true) }
                }
                .contextMenu {
                    if isEnabled, zoom == nil, let folder = hoveredArc?.folder { menu(folder) }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Folders of \(name) by size")
                .accessibilityChildren { accessibilityArcs }
                SunburstHole(
                    name: name, total: DiskFormat.bytes(layout.total), canGoUp: canGoUp,
                    roomy: geometry.hole >= Double(WholeMetrics.sunburstRoomyHole), up: up
                )
                .frame(width: geometry.hole * 2, height: geometry.hole * 2)
                .disabled(!canGoUp || zoom != nil)
                .contextMenu { if isEnabled, zoom == nil { menu(layout.center) } }
                // The name and total cross-fade with the zoom.
                .wholeAnimation(WholeMotion.sunburstZoom, value: layout.center)
                // Scoped to the tip: it fades in and out, and moves to a new arc at once.
                ZStack(alignment: .topLeading) {
                    if isEnabled, zoom == nil, let hoveredArc { tip(hoveredArc, geometry: geometry, side: side) }
                }
                .frame(width: side, height: side, alignment: .topLeading)
                .allowsHitTesting(false)
                .wholeAnimation(WholeMotion.tip, value: hoveredArc == nil)
            }
            .frame(width: side, height: side)
            .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
            // Re-evaluate hover using the current `geometry` and `side` when a zoom finishes (safe across resizes).
            .onChange(of: zoom == nil) { _, idle in
                guard idle, isEnabled, let point = pointer.location else { return }
                let arc = hitArc(at: point, geometry: geometry, side: side)
                if arc != hovered { hovered = arc }
            }
        }
        // A new layout zooms from the last one when one holds the other's folder, and sweeps in otherwise. Its arcs
        // are others: the hovered one goes until the pointer moves.
        .onChange(of: layout) { old, new in
            hovered = nil
            zooms += 1
            zoom = reduceMotion ? nil : SunburstZoom.Zoom(from: old, to: new, id: zooms)
            if zoom == nil, !reduceMotion { sweeps += 1 }
        }
        .onChange(of: isEnabled) { _, enabled in
            if !enabled { hovered = nil }
        }
        .onAppear {
            if let id = Self.debugHover, layout.arcs.indices.contains(id) { hovered = layout.arcs[id] }
        }
    }

    private func hitArc(at point: CGPoint, geometry: DiskSunburst.Geometry, side: CGFloat) -> DiskSunburst.Arc? {
        if case .arc(let hit) = geometry.hit(
            x: Double(point.x - side / 2), y: Double(point.y - side / 2), in: layout,
            gap: Double(WholeMetrics.arcGap))
        {
            return hit
        }
        return nil
    }

    /// The hovered arc's `BarTip`, over the middle of the arc, `WholeMetrics.tipGap` above it (below when there's no
    /// room), kept inside the chart.
    private func tip(_ arc: DiskSunburst.Arc, geometry: DiskSunburst.Geometry, side: CGFloat) -> some View {
        let radii = geometry.radii(arc.depth)
        let point = DiskSunburst.Geometry.point(fraction: arc.middle, distance: (radii.inner + radii.outer) / 2)
        let anchor = CGPoint(x: side / 2 + CGFloat(point.x), y: side / 2 + CGFloat(point.y))
        let x = min(max(anchor.x - tipSize.width / 2, 0), max(side - tipSize.width, 0))
        let above = anchor.y - WholeMetrics.tipGap - tipSize.height
        let y = above >= 0 ? above : anchor.y + WholeMetrics.tipGap
        return BarTip(
            color: SunburstRings.color(arc, ranking), name: arc.name, value: DiskFormat.bytes(arc.bytes),
            maxWidth: side
        )
        .onGeometryChange(for: CGSize.self, of: { $0.size }) { tipSize = $0 }
        // Placed once its size is known, so it never shows in a wrong place first.
        .opacity(tipSize == .zero ? 0 : 1)
        .offset(x: x, y: y)
        .transition(.opacity)
        .accessibilityHidden(true)
    }

    /// Every folder's arc, for VoiceOver: its name and size, selected or not, and Open when it opens.
    @ViewBuilder private var accessibilityArcs: some View {
        ForEach(layout.arcs.filter { $0.folder != nil }) { arc in
            let folder = arc.folder ?? 0
            let element = Rectangle()
                .accessibilityLabel(arc.name)
                .accessibilityValue(DiskFormat.bytes(arc.bytes))
                .accessibilityAddTraits(folder == selection ? [.isButton, .isSelected] : .isButton)
                .accessibilityAction { select(folder) }
            if arc.canOpen {
                element.accessibilityAction(named: "Open") { open(folder) }
            } else {
                element
            }
        }
    }
}

extension Sunburst where Menu == EmptyView {
    init(
        layout: DiskSunburst, name: String, selection: Int?, canGoUp: Bool, select: @escaping (Int?) -> Void = { _ in },
        open: @escaping (Int) -> Void = { _ in }, up: @escaping () -> Void = {}
    ) {
        self.init(
            layout: layout, name: name, selection: selection, canGoUp: canGoUp, select: select, open: open, up: up,
            menu: { _ in EmptyView() })
    }
}

/// The rings sweeping in: the finished chart, revealed clockwise from the top behind one edge whose angle runs from 0
/// to a whole turn once when it appears (it's made again for each sweep), on `WholeMotion.sunburst`, scoped to the
/// progress; at once under Reduce Motion. Every ring is revealed on the same curve, and an arc keeps its shape, cut by
/// the edge (the first version swept each ring's angles, the outer rings later and faster, so their hairline arcs were
/// squeezed and stretched, flickered, and arrived as a spike at the top).
private struct SunburstSweep: View {
    let layout: DiskSunburst
    let hovered: DiskSunburst.Arc?
    let selection: Int?
    let ranking: DiskCategoryRanking

    @State private var progress = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        SweepLayers(
            layout: layout, hovered: hovered, selection: selection, ranking: ranking,
            reveal: reduceMotion ? 1 : progress
        )
        .animation(reduceMotion ? nil : WholeMotion.sunburst, value: progress)
        .onAppear { progress = 1 }
    }
}

/// The chart's layers, revealed to the animated `reveal`, each frame's (a share of a turn from the top, clockwise; the
/// drawings are equatable, so they redraw only while it moves or when what they show changes). A hover mutes the other
/// arcs with one opacity (composited) and draws the hovered arc and what's inside it once over them, as they are; the
/// selection's outline is drawn over both. Each layer changes only when the hovered arc does.
private struct SweepLayers: View, Animatable {
    @Environment(\.colorScheme) private var colorScheme
    let layout: DiskSunburst
    let hovered: DiskSunburst.Arc?
    let selection: Int?
    let ranking: DiskCategoryRanking
    var reveal: Double

    var animatableData: Double {
        get { reveal }
        set { reveal = newValue }
    }

    var body: some View {
        ZStack {
            SunburstRings(
                layout: layout, part: hovered.map { .except($0) } ?? .all, ranking: ranking, reveal: reveal
            )
            .equatable()
            .opacity(hovered == nil ? 1 : WholeOpacity.muted)
            if let hovered {
                SunburstRings(layout: layout, part: .only(hovered), ranking: ranking, reveal: reveal).equatable()
            }
            if let selection, let arc = layout.arc(of: selection) {
                let tint = WholeColors.category(arc.category ?? .system, ranking)
                let outline = WholeColors.arcSelection(tint, dark: colorScheme == .dark)
                SunburstOutline(layout: layout, arc: arc, color: outline, reveal: reveal).equatable()
            }
        }
        .wholeAnimation(WholeMotion.tip, value: hovered == nil)
    }
}

/// Some of a sunburst's arcs, drawn in one `Canvas`: all of them, all but a hovered arc and what's inside it, or only
/// those. Equatable, so it redraws only when what it draws changes.
private struct SunburstRings: View, Equatable {
    enum Part: Equatable {
        case all
        case except(DiskSunburst.Arc)
        case only(DiskSunburst.Arc)

        func includes(_ arc: DiskSunburst.Arc) -> Bool {
            switch self {
            case .all: true
            case .except(let hovered): !hovered.contains(arc)
            case .only(let hovered): hovered.contains(arc)
            }
        }
    }

    let layout: DiskSunburst
    let part: Part
    let ranking: DiskCategoryRanking
    let reveal: Double

    var body: some View {
        Canvas { context, size in
            let geometry = DiskSunburst.Geometry(radius: Double(min(size.width, size.height)) / 2, rings: layout.rings)
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            if reveal < 1 { context.clip(to: SunburstPaths.wedge(reveal, in: CGRect(origin: .zero, size: size))) }
            var fills = ArcFills()
            for arc in layout.arcs where part.includes(arc) {
                guard
                    let path = SunburstPaths.sector(
                        start: arc.start, end: arc.end, depth: Double(arc.depth), geometry: geometry, center: center)
                else { continue }
                fills.add(path, tint: Tint(arc), opacity: WholeOpacity.ring(Double(arc.depth)))
            }
            fills.fill(in: context, ranking: ranking)
        }
        .accessibilityHidden(true)
    }

    /// An arc's color: its folder's dominant category's, the uncovered gray for a folder that's one aggregate or
    /// unknown size (protected, couldn't be read), and the track for folded thin folders.
    static func color(_ arc: DiskSunburst.Arc, _ ranking: DiskCategoryRanking) -> Color {
        Tint(arc).color(ranking)
    }
}

/// An arc's color, by what decides it (`SunburstRings.color`), so arcs of one color can be filled together.
private enum Tint: Hashable {
    case category(DiskCategory)
    case uncovered
    case track

    init(_ arc: DiskSunburst.Arc) {
        if let category = arc.category {
            self = .category(category)
        } else {
            self = arc.folder == nil ? .track : .uncovered
        }
    }

    func color(_ ranking: DiskCategoryRanking) -> Color {
        switch self {
        case .category(let category): WholeColors.category(category, ranking)
        case .uncovered: WholeColors.uncovered
        case .track: WholeColors.track
        }
    }
}

/// Arcs gathered by color and opacity, and filled one group at a time, in the order the groups first came: a ring's
/// arcs never overlap, so one fill of their paths draws what a fill each would, at a fraction of the cost (a
/// startup disk's chart is over a thousand arcs and a few dozen groups).
private struct ArcFills {
    private struct Key: Hashable {
        let tint: Tint
        let opacity: Double
    }

    private var index: [Key: Int] = [:]
    private var groups: [(key: Key, path: Path)] = []

    mutating func add(_ path: Path, tint: Tint, opacity: Double) {
        let key = Key(tint: tint, opacity: opacity)
        if let at = index[key] {
            groups[at].path.addPath(path)
        } else {
            index[key] = groups.count
            groups.append((key, path))
        }
    }

    func fill(in context: GraphicsContext, ranking: DiskCategoryRanking) {
        for group in groups {
            context.fill(group.path, with: .color(group.key.tint.color(ranking).opacity(group.key.opacity)))
        }
    }
}

/// The selected arc's outline over the rings. Use its category at full opacity, stepped away from the fill and
/// the surrounding gap. Gray arcs use System gray as their base, including folded arcs whose fill is the track.
private struct SunburstOutline: View, Equatable {
    let layout: DiskSunburst
    let arc: DiskSunburst.Arc
    let color: Color
    let reveal: Double

    var body: some View {
        Canvas { context, size in
            let geometry = DiskSunburst.Geometry(radius: Double(min(size.width, size.height)) / 2, rings: layout.rings)
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            if reveal < 1 { context.clip(to: SunburstPaths.wedge(reveal, in: CGRect(origin: .zero, size: size))) }
            guard
                let path = SunburstPaths.sector(
                    start: arc.start, end: arc.end, depth: Double(arc.depth), geometry: geometry, center: center)
            else { return }
            context.stroke(path, with: .color(color), lineWidth: WholeMetrics.arcSelection)
        }
        .accessibilityHidden(true)
    }
}

/// The sunburst's shapes.
private enum SunburstPaths {
    /// The sweep's edge: a wedge from the top, clockwise, `reveal` of a turn, past the corners of `rect`.
    static func wedge(_ reveal: Double, in rect: CGRect) -> Path {
        guard reveal > 0 else { return Path() }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        var path = Path()
        path.move(to: center)
        path.addArc(
            center: center, radius: hypot(rect.width, rect.height), startAngle: .radians(-.pi / 2),
            endAngle: .radians(-.pi / 2 + min(reveal, 1) * 2 * .pi), clockwise: false)
        path.closeSubpath()
        return path
    }

    /// An annular sector from `start` to `end` (fractions of a turn from the top, clockwise) in ring `depth`, which may
    /// fall between two rings while a zoom moves them (in the hole below 1), `WholeMetrics.arcGap` narrower on every
    /// side (so two arcs and two rings have the gap between them); nil when nothing of it is left to draw.
    static func sector(
        start: Double, end: Double, depth: Double, geometry: DiskSunburst.Geometry, center: CGPoint
    ) -> Path? {
        let half = Double(WholeMetrics.arcGap) / 2
        let ringInner = geometry.hole + (depth - 1) * geometry.ringWidth
        let inner = max(ringInner, 0) + half
        let outer = ringInner + geometry.ringWidth - half
        guard outer > inner, end > start else { return nil }
        let start = start * 2 * .pi - .pi / 2
        let end = end * 2 * .pi - .pi / 2
        // The gap as an angle at each edge, so it's as wide at the inner edge as at the outer; never more than a third
        // of a thin arc, which keeps its color.
        let span = end - start
        let innerInset = min(half / inner, span / 3)
        let outerInset = min(half / outer, span / 3)
        guard span - 2 * innerInset > 0 else { return nil }
        var path = Path()
        path.addArc(
            center: center, radius: outer, startAngle: .radians(start + outerInset),
            endAngle: .radians(end - outerInset), clockwise: false)
        path.addArc(
            center: center, radius: inner, startAngle: .radians(end - innerInset),
            endAngle: .radians(start + innerInset), clockwise: true)
        path.closeSubpath()
        return path
    }
}

/// The sunburst's hole: the folder shown's name over its total, in Geist Mono. A `.still` button that goes up, as Back:
/// the rows' hover and press in a circle (`HighlightFill`), and a back chevron before the name when there's somewhere
/// to go; at the scan's root it's only the label. A roomy hole gives the name the label style; both sizes use the
/// row's full width, with middle truncation only when the name still doesn't fit.
private struct SunburstHole: View {
    let name: String
    let total: String
    let canGoUp: Bool
    let roomy: Bool
    let up: () -> Void

    var body: some View {
        Button(action: up) {
            Label(name: name, total: total, canGoUp: canGoUp, roomy: roomy)
        }
        .buttonStyle(.still)
        .disabled(!canGoUp)
        .accessibilityLabel(canGoUp ? "Back" : name)
        .accessibilityValue(canGoUp ? "\(name), \(total)" : total)
    }

    private struct Label: View {
        @Environment(\.wholeTypeScale) private var typeScale
        let name: String
        let total: String
        let canGoUp: Bool
        let roomy: Bool

        @State private var hovered = false
        @Environment(\.controlPressed) private var pressed
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            VStack(spacing: WholeMetrics.lineGap) {
                HStack(spacing: WholeMetrics.dotGap) {
                    if canGoUp {
                        Image(systemName: "chevron.left").font(typeScale.chevron).foregroundStyle(.tertiary)
                    }
                    Text(name)
                        .font(roomy ? typeScale.label : typeScale.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .frame(maxWidth: .infinity)
                Text(figure: total, typeScale.mono(WholeType.Mono.body)).foregroundStyle(.primary).lineLimit(1)
            }
            .padding(WholeMetrics.edgeInset)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                HighlightFill(
                    Circle(),
                    fill: WholeFill.highlight(selected: false, hovered: hovered && isEnabled, pressed: pressed))
            )
            .contentShape(Circle())
            .pointerOver { hovered = $0 && canGoUp && isEnabled }
            .onChange(of: canGoUp) { _, can in if !can { hovered = false } }
            .onChange(of: isEnabled) { _, enabled in if !enabled { hovered = false } }
        }
    }
}

/// Opening a folder, or going up, as a zoom between the two layouts: the outer one (the folder further up) and the inner
/// one (the folder inside it), drawn in the outer one's coordinates. `progress` 0 is the outer chart, 1 the inner one;
/// a zoom in runs from 0 to 1 and a zoom out from 1 to 0, on `WholeMotion.sunburstZoom`, scoped to the progress, and
/// `ended` is called with the zoom's id once that animation is done (its last frame is exactly the new chart).
///
/// At each step the chart shows a window of the outer layout (`DiskSunburst.ZoomWindow`): from the whole turn to the
/// inner folder's wedge, and from the first ring to the inner folder's ring, so the wedge widens to the circle as its
/// rings move in. The magnification changes most at the zoom's start and least at its end, either way, so the motion
/// settles with the animation instead of speeding up as it ends. The
/// outer layout's arcs fade out with the progress (the folders around the inner one, and its own arc, which moves into
/// the hole), the inner layout's arcs stay, and the arcs only the inner layout draws (detail the outer one folds, and
/// the ring that comes in past the edge, clipped to the circle) fade in on the same progress.
///
/// It redraws every frame while it runs: the motion is continuous, never in steps (whole steps of a spring's progress
/// came further and further apart as it settled, so the end of the zoom stuttered).
struct SunburstZoom: View {
    struct Zoom: Equatable {
        /// Its identity: a zoom draws itself again only when this or its progress changes.
        let id: Int
        let outer: DiskSunburst
        let inner: DiskSunburst
        /// The inner folder's arc in the outer layout.
        let arc: DiskSunburst.Arc
        /// Into the inner folder (it's the new layout), or out of it.
        let inward: Bool
        /// The folders each layout draws, for the arcs the other one doesn't.
        let outerFolders: Set<Int>
        let innerFolders: Set<Int>

        /// The zoom from `old` to `new`, when both belong to the same scan and one draws the other's folder in the
        /// middle; nil otherwise (a new scan, or a folder too thin or too deep to have an arc there).
        init?(from old: DiskSunburst, to new: DiskSunburst, id: Int) {
            guard let pair = DiskSunburst.zoom(from: old, to: new) else { return nil }
            self.id = id
            outer = pair.outer
            inner = pair.inner
            arc = pair.arc
            inward = pair.inward
            outerFolders = Set(outer.arcs.compactMap(\.folder))
            innerFolders = Set(inner.arcs.compactMap(\.folder))
        }

        static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    }

    let zoom: Zoom
    let ranking: DiskCategoryRanking
    let ended: (Int) -> Void

    @State private var progress: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(zoom: Zoom, ranking: DiskCategoryRanking, ended: @escaping (Int) -> Void) {
        self.zoom = zoom
        self.ranking = ranking
        self.ended = ended
        _progress = State(initialValue: zoom.inward ? 0 : 1)
    }

    var body: some View {
        ZoomFrames(zoom: zoom, ranking: ranking, progress: progress)
            // Scoped to the progress, as `.animation(_:value:)`, with the hand-over once the animation is removed:
            // when the spring has settled on the end exactly, not at a guessed time, when a little of it is still left.
            .transaction(value: progress) { transaction in
                transaction.animation = reduceMotion ? nil : WholeMotion.sunburstZoom
                let (id, ended) = (zoom.id, ended)
                transaction.addAnimationCompletion(criteria: .removed) { ended(id) }
            }
            .onAppear { progress = zoom.inward ? 1 : 0 }
    }

    /// The animated progress, each frame's, passed to the drawing, which is equatable: the parent redrawing (a hover
    /// while the zoom runs) doesn't draw it again.
    private struct ZoomFrames: View, Animatable {
        let zoom: Zoom
        let ranking: DiskCategoryRanking
        var progress: Double

        var animatableData: Double {
            get { progress }
            set { progress = newValue }
        }

        var body: some View {
            ZoomRings(zoom: zoom, ranking: ranking, progress: progress).equatable()
        }
    }

    private struct ZoomRings: View, Equatable {
        let zoom: Zoom
        let ranking: DiskCategoryRanking
        let progress: Double

        var body: some View {
            Canvas { context, size in
                let radius = Double(min(size.width, size.height)) / 2
                let rings = zoom.outer.rings
                let geometry = DiskSunburst.Geometry(radius: radius, rings: rings)
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                context.clip(
                    to: Path(
                        ellipseIn: CGRect(
                            x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius)))
                let u = min(max(progress, 0), 1)
                let (a, b, d) = (zoom.arc.start, zoom.arc.end, Double(zoom.arc.depth))
                let window = DiskSunburst.ZoomWindow(start: a, end: b, progress: u, inward: zoom.inward)
                // The rings move in by `shift`, on the same progress as the window.
                let shift = d * u
                var fills = ArcFills()
                @MainActor func add(_ arc: DiskSunburst.Arc, start: Double, end: Double, depth: Double, opacity: Double)
                {
                    let ring = depth - shift
                    // Nothing to draw: faded out, or wholly past the circle's edge.
                    guard opacity > 0, ring - 1 < Double(rings) else { return }
                    let start = min(max(window.position(of: start), 0), 1)
                    let end = min(max(window.position(of: end), 0), 1)
                    guard
                        let path = SunburstPaths.sector(
                            start: start, end: end, depth: ring, geometry: geometry, center: center)
                    else { return }
                    fills.add(path, tint: Tint(arc), opacity: WholeOpacity.ring(ring) * opacity)
                }
                for arc in zoom.outer.arcs where !(arc.folder.map(zoom.innerFolders.contains) ?? false) {
                    add(arc, start: arc.start, end: arc.end, depth: Double(arc.depth), opacity: 1 - u)
                }
                // Over the outer layout's fading arcs, as before: a group is filled in the order it first came.
                fills.fill(in: context, ranking: ranking)
                fills = ArcFills()
                for arc in zoom.inner.arcs {
                    let shared = arc.folder.map(zoom.outerFolders.contains) ?? false
                    add(
                        arc, start: a + arc.start * (b - a), end: a + arc.end * (b - a), depth: Double(arc.depth) + d,
                        opacity: shared ? 1 : u)
                }
                fills.fill(in: context, ranking: ranking)
            }
            .accessibilityHidden(true)
        }
    }
}
