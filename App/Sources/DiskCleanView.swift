import AppKit
import SwiftUI
import WholeKit

// Quick Clean on the Disk page (docs/design/README.md, "Quick Clean on the Disk page"): the apps take the folders'
// place, the column beside them says what the one pointed at holds, and the window's bar has what's picked. One
// `CleanFocus` ties the three together, so pointing at either lights both.

/// The app pointed at in the bar or the list. The list scrolls under the bar: while the pointer is on the bar, a row
/// under it isn't pointed at.
@Observable @MainActor final class CleanFocus {
    var isOnBar = false
    private var row: CleanContributor.ID?
    private var part: CleanContributor.ID?
    /// The one whose parts are beside the list: it stays when the pointer leaves, as a selected folder does.
    private(set) var shown: CleanContributor.ID?

    var pointed: CleanContributor.ID? { isOnBar ? part : row }

    func point(_ id: CleanContributor.ID) {
        if row != id { row = id }
        if !isOnBar, shown != id { shown = id }
    }

    func leave(_ id: CleanContributor.ID) {
        if row == id { row = nil }
    }

    func pointBar(_ id: CleanContributor.ID?) {
        if part != id { part = id }
        if let id, shown != id { shown = id }
    }

    func reset() { (row, part, shown) = (nil, nil, nil) }
}

/// What's picked, in the window's bar: its size, and a bar of it with one shade an app, in the list's order. What isn't
/// ticked goes to the track. As a rehearsed run clears them both empty, the bar from its right.
struct CacheMeter: View {
    /// The app under the pointer, for the tip its place draws over it: the piece it's in clips what it holds.
    struct Tip: Equatable {
        let tip: BarTip
        let range: Range<Int>
        let count: Int
        /// The bar's, in `space`.
        let frame: CGRect
    }

    let flow: QuickCleanFlow
    let rows: [CleanContributor]
    let focus: CleanFocus
    let space: String
    /// Of its left end, parallel to the piece's.
    let radius: CGFloat
    @Binding var tip: Tip?

    @State private var frame = CGRect.zero
    @State private var amountWidth: CGFloat = 0
    @State private var segments = MonitorGauge.diskSegments
    @State private var tipped: Int?
    /// Grown under a pointer that was pressing **Quick Clean**: it points at a part only once it moves after that.
    @State private var grown = false
    /// How much of a run is done, 0 to 1.
    @State private var cleared: Double = 0

    var body: some View {
        let ranges = MonitorGauge.ranges(
            MonitorGauge.parts(rows.map(\.bytes), segments: segments, atLeastOne: true))
        // One that isn't ticked has nothing in the bar to light.
        let pointed = flow.isRunning ? nil : rows.firstIndex { $0.id == focus.pointed && flow.isPicked($0) }
        // Pointed at in the list, the amount stays to be watched: an app beside it isn't veiled.
        let away = tipped.map { isUnderWords(ranges, $0) } ?? false
        let beside = pointed.map { !isUnderWords(ranges, $0) } ?? false
        ZStack(alignment: .trailing) {
            Emptying(cleared: cleared) { cleared in
                HighlightBar(
                    colors: colors(ranges, cleared), highlight: pointed.map { ranges[$0] },
                    tint: WholeColors.toClean,
                    leadingRadius: radius)
            }
            .mask { veil(lifted: away, close: beside) }
            .frame(height: WholeMetrics.barMeter)
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named(space)) }) {
                frame = $0
                segments = SegmentBar.count(fitting: $0.width, pitch: WholeMetrics.barMeterPitch)
            }
            .pointerMoves { phase in
                var part: Int?
                if case .active(let point) = phase, grown, !flow.isRunning,
                    let segment = MonitorGauge.segment(
                        at: point.x, width: frame.width, count: segments, gap: SegmentBar.gap)
                {
                    part = ranges.firstIndex { $0.contains(segment) }
                }
                guard part != tipped else { return }
                tipped = part
                focus.pointBar(part.map { rows[$0].id })
                tip = part.map { part in
                    Tip(
                        tip: BarTip(
                            color: flow.isPicked(rows[part]) ? WholeColors.toClean : WholeColors.track,
                            name: rows[part].name, value: rows[part].size),
                        range: ranges[part], count: segments, frame: frame)
                }
            }
            Emptying(cleared: cleared) { amount($0) }
                .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { amountWidth = $0 }
                .opacity(away ? 0 : 1)
                .wholeAnimation(WholeMotion.tip, value: away)
                .allowsHitTesting(false)
        }
        .onChange(of: flow.progress) { _, value in
            guard flow.isRunning, flow.isCleaning else { return }
            withAnimation(WholeMotion.cleanProgress) { cleared = value }
        }
        .onChange(of: flow.isRunning, initial: true) { _, running in if running { start() } }
        .task {
            try? await Task.sleep(for: WholeMotion.barGrowth)
            grown = true
        }
        .onDisappear { tip = nil }
    }

    private func start() {
        (tipped, tip) = (nil, nil)
        // An emptied bar stays empty as it goes.
        if !flow.isRehearsing { cleared = flow.progress }
        if flow.isRehearsing { withAnimation(WholeMotion.cleaning) { cleared = 1 } }
    }

    private var words: CGFloat { amountWidth + WholeMetrics.barMeterClear }

    /// Whether an app has ticks under the amount. Pointing at one there, the amount steps aside for it: the tip has its
    /// size, and a lit tick through the words is read as a part of them.
    private func isUnderWords(_ ranges: [Range<Int>], _ index: Int) -> Bool {
        guard ranges.indices.contains(index), segments > 0 else { return false }
        return CGFloat(ranges[index].upperBound) / CGFloat(segments) * frame.width > frame.width - words
    }

    /// The ticks are gone by the time they reach the amount, easing at both ends so there's no line where it starts.
    /// While an app right before it is pointed at, `close` fades only the last of them.
    private func veil(lifted: Bool, close: Bool) -> some View {
        let width = max(frame.width, 1)
        let end = width - words
        let length = close ? WholeMetrics.barMeterGap : WholeMetrics.barMeterFade
        let steps = 8
        return LinearGradient(
            stops: (0...steps).map { step in
                let share = Double(step) / Double(steps)
                let gone = share * share * (3 - 2 * share)
                return .init(
                    color: .black.opacity(lifted ? 1 : 1 - gone),
                    location: min(max((end - length * (1 - share)) / width, 0), 1))
            },
            startPoint: .leading, endPoint: .trailing
        )
        .wholeAnimation(WholeMotion.tip, value: lifted)
        .wholeAnimation(WholeMotion.tip, value: close)
    }

    /// Always in the whole's unit and in its width, so nothing beside it moves as it changes.
    private func amount(_ cleared: Double) -> some View {
        let picked = flow.picked
        let all = picked.reduce(0) { $0 &+ $1.bytes }
        let whole = rows.reduce(0) { $0 &+ $1.bytes }
        let text =
            cleared > 0
            ? DiskFormat.steady(UInt64(Double(all) * (1 - min(cleared, 1))), of: whole, passing: true)
            : Self.atLeast(picked) + DiskFormat.steady(all, of: whole)
        return HStack(alignment: .firstTextBaseline, spacing: DiskSection.wordGap) {
            ZStack(alignment: .trailing) {
                Text(Self.atLeast(rows) + DiskFormat.bytes(whole)).hidden()
                Text(text)
                    .contentTransition(cleared > 0 ? .identity : .numericText(value: Double(all)))
                    .liveAnimation(cleared > 0 ? nil : text)
            }
            .font(WholeType.title)
            .monospacedDigit()
            Text("selected").font(WholeType.body).foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(text) selected")
    }

    private static func atLeast(_ rows: [CleanContributor]) -> String {
        rows.contains(where: \.hasUnknownSizes) ? "At least " : ""
    }

    private func colors(_ ranges: [Range<Int>], _ cleared: Double) -> [Color] {
        var colors = zip(rows.indices, ranges).flatMap { index, range in
            let row = rows[index]
            var count = flow.isPicked(row) ? range.count : 0
            if flow.isPartial(row), !range.isEmpty {
                let bytes = flow.picked.filter { !$0.itemIDs.isDisjoint(with: row.itemIDs) }.reduce(0) {
                    $0 &+ $1.bytes
                }
                count = min(range.count, max(1, Int(Double(range.count) * Double(bytes) / Double(max(1, row.bytes)))))
            }
            return Array(repeating: Self.shade(index, of: rows.count), count: count)
                + Array(repeating: WholeColors.track, count: range.count - count)
        }
        if colors.count < segments { colors += Array(repeating: WholeColors.track, count: segments - colors.count) }
        guard cleared > 0 else { return colors }
        let lit = zip(rows.indices, ranges).flatMap { flow.isPicked(rows[$0]) ? Array($1) : [] }
        for index in lit.suffix(Int((Double(lit.count) * min(cleared, 1)).rounded())) {
            colors[index] = WholeColors.track
        }
        return colors
    }

    /// `toClean` from full to faint, as the memory's parts, over however many apps there are.
    private static func shade(_ index: Int, of count: Int) -> Color {
        guard count > 1 else { return WholeColors.toClean }
        return WholeColors.toClean.opacity(pow(0.26, Double(index) / Double(count - 1)))
    }

    private struct Emptying<Content: View>: View, Animatable {
        var cleared: Double
        @ViewBuilder let content: (Double) -> Content

        var animatableData: Double {
            get { cleared }
            set { cleared = newValue }
        }

        var body: some View { content(cleared) }
    }
}

/// Every app with something to clear, ticked to begin with, in the folders' place, beside what the one pointed at
/// holds. The window's bar clears them (`PageBar`). A press ticks a row and dragging over more ticks them too
/// (`PickSweep`); ↑ ↓ move through them, Space ticks.
struct DiskCleanList: View {
    @Environment(\.isLayout) private var isLayout
    @Environment(\.windowColumn) private var column
    @Environment(\.wholeTypeScale) private var typeScale
    let flow: QuickCleanFlow
    let rows: [CleanContributor]
    let focus: CleanFocus

    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if isLayout {
                // In the folders' line, so the rows are where theirs were.
                // Count the individual apps even when several share the last row.
                let total = flow.rows?.count ?? 0
                HStack(spacing: WholeMetrics.boxGap) {
                    Text("Apps with caches")
                        .font(typeScale.emphasis)
                    Text("\(flow.picked.count) of \(total) selected")
                        .font(typeScale.caption).monospacedDigit()
                }
                .foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)
                .frame(height: 22)
                .padding(.horizontal, column.side)
                .padding(.bottom, typeScale.scaled(WholeMetrics.chartGap) + 4)
            } else {
                Breadcrumbs(crumbs: [.init(id: 0, name: "Clean app caches")], back: flow.close) { _ in }
                    .padding(.horizontal, column.edge)
                    .padding(.bottom, typeScale.scaled(WholeMetrics.chartGap))
                    .disabled(flow.isRunning)
            }
            HStack(
                alignment: .top, spacing: isLayout ? WholeMetrics.detailGap : WindowGrid.gutter - WholeMetrics.edgeInset
            ) {
                list.frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                if let row = rows.first(where: { $0.id == focus.shown }) ?? rows.first {
                    ScrollView {
                        CleanDetail(row: row)
                            .frame(width: WindowGrid.detailWidth, alignment: .topLeading)
                            .padding(.trailing, column.side)
                            .background(OverlayScrollStyle())
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .safeAreaPadding(.bottom, WholeMetrics.barClearance)
                    .fadesUnderWindowBar()
                    .frame(width: WindowGrid.detailWidth + column.side)
                }
            }
            .opacity(flow.isRunning ? WholeOpacity.dimmed : 1)
            .wholeAnimation(WholeMotion.dim, value: flow.isRunning)
            .disabled(flow.isRunning)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("App caches")
    }

    /// The ticks stay as they were pressed while Whole asks about open apps.
    private var sweeps: Bool { !flow.isRunning && !flow.isAsking }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: WholeMetrics.rowGap) {
                    VStack(spacing: WholeMetrics.rowGap) {
                        ForEach(rows) { row in
                            Row(flow: flow, row: row, lit: focus.pointed == row.id && !flow.isRunning)
                                .pointerOver { $0 ? focus.point(row.id) : focus.leave(row.id) }
                                .id(row.id)
                        }
                    }
                    .modifier(
                        PickSweep(flow: flow, rows: rows, count: rows.count, enabled: sweeps) { row, way in
                            focus.point(row.id)
                            // The next one comes into view before the drag gets to it.
                            guard way != 0, let index = rows.firstIndex(where: { $0.id == row.id }),
                                rows.indices.contains(index + way)
                            else { return }
                            withAnimation(WholeMotion.hover) { proxy.scrollTo(rows[index + way].id) }
                        })
                    ForEach(flow.gaps) { gap in
                        HStack(alignment: .firstTextBaseline, spacing: WholeMetrics.boxGap) {
                            Text(gap.name).foregroundStyle(.secondary).lineLimit(1)
                            Spacer(minLength: 0)
                            Text(gap.reason).font(typeScale.caption).foregroundStyle(WholeColors.warningText)
                        }
                        .font(typeScale.body)
                        .padding(.horizontal, WholeMetrics.rowPadding)
                        .padding(.vertical, typeScale.scaled(SizeRow.Density.regular.verticalPadding))
                        .accessibilityElement(children: .combine)
                    }
                }
                .background(OverlayScrollStyle())
                .padding(.leading, column.edge)
                .padding(.trailing, WholeMetrics.edgeInset)
            }
            .safeAreaPadding(.bottom, WholeMetrics.barClearance)
            .tipBounds()
            .clipped()
            .fadesUnderWindowBar()
            .focusable()
            .focused($focused)
            .focusEffectDisabled()
            .onMoveCommand { direction in
                let step = direction == .up ? -1 : direction == .down ? 1 : 0
                guard step != 0, !rows.isEmpty else { return }
                let current = rows.firstIndex { $0.id == focus.pointed }
                let next = rows[min(max(current.map { $0 + step } ?? 0, 0), rows.count - 1)]
                focus.point(next.id)
                proxy.scrollTo(next.id)
            }
            .onKeyPress(.space) {
                // The ticks stay as they were pressed while Whole asks about open apps.
                if flow.isAsking { return .handled }
                guard let row = rows.first(where: { $0.id == focus.pointed }) else { return .ignored }
                flow.togglePick(row)
                return .handled
            }
            .onAppear { focused = true }
        }
    }

    private struct Row: View {
        @Environment(\.wholeTypeScale) private var typeScale
        let flow: QuickCleanFlow
        let row: CleanContributor
        let lit: Bool

        var body: some View {
            let picked = flow.isPicked(row)
            Button {
                flow.togglePick(row)
            } label: {
                SizeRow(
                    icon: .empty, name: row.name, note: row.isOpen ? "Open" : nil, share: 0, size: row.size,
                    showsShare: false, iconSide: IconTile.side,
                    slotAction: AnyView(QuickCleanTick(picked: picked, lit: lit, partial: flow.isPartial(row))),
                    hoverable: false
                )
                .opacity(picked || flow.isPartial(row) ? 1 : WholeOpacity.unpicked)
                .wholeAnimation(WholeMotion.hover, value: picked)
                .overlay(alignment: .leading) {
                    IconTile(
                        icon: row.icon, side: typeScale.scaled(IconTile.side), lit: lit,
                        on: picked || flow.isPartial(row)
                    )
                    .padding(.leading, WholeMetrics.rowPadding)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .buttonStyle(.still)
            .allowsHitTesting(!flow.isAsking)
            .accessibilityRespondsToUserInteraction(!flow.isAsking)
            .accessibilityAddTraits(.isToggle)
            .accessibilityValue(flow.selectionLabel(row))
        }
    }
}

/// What an app's caches are, laid out as the folder's detail they stand in for (`DiskDetail`).
private struct CleanDetail: View {
    @Environment(\.wholeTypeScale) private var typeScale
    @Environment(\.isLayout) private var isLayout
    let row: CleanContributor

    var body: some View {
        VStack(alignment: .leading, spacing: typeScale.scaled(WholeMetrics.sectionGap)) {
            IconTile(icon: row.icon, side: typeScale.scaled(WholeMetrics.diskDetailIcon)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: WholeMetrics.lineGap) {
                Text(row.name).font(isLayout ? typeScale.groupTitle : typeScale.title).lineLimit(2)
                Text("\(row.size) in caches")
                    .font(isLayout ? typeScale.body : typeScale.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                if row.isOpen {
                    Text("Open. Cleaning asks it to quit first.")
                        .font(isLayout ? typeScale.body : typeScale.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if row.parts.count > 1 || row.changedAt != nil {
                Divider()
                VStack(spacing: typeScale.scaled(WholeMetrics.statGap)) {
                    if row.parts.count > 1 {
                        ForEach(row.parts) { part in
                            RowHeader(title: part.name, stats: [.init(part.size)])
                        }
                    } else if let date = row.changedAt {
                        RowHeader(
                            title: "Last changed",
                            stats: [.init(date.formatted(.dateTime.day().month(.abbreviated)))])
                    }
                }
            }
        }
        .padding(.top, typeScale.scaled(WholeMetrics.statGap))
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .combine)
    }
}
