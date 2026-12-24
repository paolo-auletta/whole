import SwiftUI
import WholeKit

// The Monitor popover's parts: tick gauges, the segmented disk bar and the trend chart. Drawing only; how many ticks
// or segments a value fills comes from `MonitorGauge` in WholeKit.

/// A tick gauge: a 270° arc of ticks lit up to the value, the percentage in the middle and, for CPU and GPU, the
/// temperature in the arc's open bottom.
struct GaugeView: View {
    @Environment(\.wholeTheme) private var theme
    let title: String
    let share: Double?
    /// Shown in the gap at the bottom of the arc, when `showsTemperature`.
    let temperature: Double?
    let showsTemperature: Bool
    let selected: Bool
    /// Tracked by the row for the card highlight.
    let hovered: Bool

    /// From the `.still` button the card is the label of.
    @Environment(\.controlPressed) private var pressed

    /// The arc's diameter: about three and a half times the percentage's size, so the number fills the ring without
    /// crowding it.
    static let size: CGFloat = 72
    /// The widest a gauge's center value may grow before scaling down, safely inside the 52 pt inner tick diameter.
    static let innerWidth: CGFloat = 46
    /// Under the title, so the row can draw over it, and above the ring.
    static let bottomPadding = WholeMetrics.groupGap
    static let topPadding = PanelGrid.sectionPadding
    /// Between the ring and the name.
    static let titleGap = WholeMetrics.chartGap
    private var card: WholeShape { theme.shape(.card) }

    var body: some View {
        VStack(spacing: Self.titleGap) {
            ZStack {
                GaugeTicks(share: share)
                let percent = share.flatMap(MonitorFormat.wholePercent)
                HStack(alignment: .firstTextBaseline, spacing: 1) {
                    // Rolls its digits to a new reading, like the disk's figures, only when the shown number changes.
                    Text(percent.map(String.init) ?? MonitorFormat.missing)
                        .font(WholeType.value)
                        .contentTransition(.numericText(value: Double(percent ?? 0)))
                        .liveAnimation(percent)
                    if percent != nil {
                        Text("%")
                            .font(WholeType.unit)
                            .foregroundStyle(.secondary)
                    }
                }
                .monospacedDigit()
                .gaugeCenterFit()
                if showsTemperature {
                    let shown = MonitorFormat.temperature(temperature)
                    Text(mono: shown, WholeType.Mono.caption)
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText(value: temperature ?? 0))
                        .liveAnimation(temperature == nil ? nil : shown)
                        .offset(y: Self.size * 0.37)
                }
            }
            .frame(width: Self.size, height: Self.size)
            // Primary while its trend is open: selection is the selected fill and primary ink (`WholeInk.quiet`).
            Text(title)
                .font(WholeType.label)
                .foregroundStyle(WholeInk.quiet(selected: selected))
        }
        // The card fills its third of the row, so all three are the same size whatever they show.
        .frame(maxWidth: .infinity)
        .padding(.top, Self.topPadding)
        .padding(.bottom, Self.bottomPadding)
        .background(
            HighlightFill(card, fill: WholeFill.highlight(selected: selected, hovered: hovered, pressed: pressed))
        )
        .contentShape(card)
    }
}

extension View {
    /// Scales a gauge's center value down only when a wider value (such as `100%` or `1024`) would crowd the inner ticks.
    func gaugeCenterFit() -> some View {
        lineLimit(1)
            .minimumScaleFactor(0.55)
            .frame(maxWidth: GaugeView.innerWidth)
    }
}

/// The gauge's ticks, filled up to the share on open (`OpenFill`), then easing from one reading to the next
/// (`liveAnimation`). The speed test's gauge (`SpeedGauge`) draws the same ring in its own ramp (`WholeColors.Ramp`).
struct GaugeTicks: View {
    let share: Double?
    var ramp = WholeColors.Ramp.heat

    var body: some View {
        let lit = MonitorGauge.litTicks(share)
        OpenFill(ready: share != nil) { progress in
            TickRing(level: Double(lit), count: MonitorGauge.ticks, progress: progress, ramp: ramp)
        }
        .liveAnimation(share.map { _ in lit })
    }
}

/// The gauge's ticks for something that is on or off (Awake): they sweep on behind a soft edge when it starts and wind
/// back when it stops (`WholeMotion.sweep(on:)`), from the share it had. While it's on, the count eases as a gauge's.
struct SweepTicks: View {
    /// Nil while it's off.
    let share: Double?
    let ramp: WholeColors.Ramp

    /// The share it last had, so the ticks have somewhere to wind back from.
    @State private var last = 0.0

    var body: some View {
        let isOn = share != nil
        let lit = MonitorGauge.litTicks(share ?? last)
        OpenFill(ready: true) { progress in
            SweepRing(level: Double(lit), sweep: isOn ? progress : 0, count: MonitorGauge.ticks, ramp: ramp)
                // Inside the count's own, so a start with another length is one motion.
                .wholeAnimation(WholeMotion.sweep(on: isOn), value: isOn)
        }
        .liveAnimation(lit)
        .onChange(of: share, initial: true) { _, share in if let share { last = share } }
    }
}

private struct SweepRing: View, Animatable {
    var level: Double
    var sweep: Double
    let count: Int
    let ramp: WholeColors.Ramp

    var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(sweep, level) }
        set { (sweep, level) = (newValue.first, newValue.second) }
    }

    var body: some View {
        TickCanvas(lit: Int(level.rounded()), count: count, ramp: ramp, sweep: sweep).equatable()
    }
}

/// The ticks, from the bottom left round to the bottom right, with `progress` of `level` lit (whole ticks, so they
/// light and go out one by one as either animates). Lit ticks take their color from where they sit on the arc, in the
/// ring's ramp: cool at the start and warm at the end (`heat`), so a high value reads warm at a glance, or one hue
/// brightening (the speed test's). Thin and short: 2 pt wide and
/// 10 pt long with their round caps, so the ring stays light next to the number.
///
/// Only the whole count goes to the drawing (`TickCanvas`, equatable), so an animation redraws the ticks when one
/// lights or goes out, not on every frame.
private struct TickRing: View, Animatable {
    /// Ticks lit, fractional while it eases from one count to another.
    var level: Double
    let count: Int
    var progress: Double
    let ramp: WholeColors.Ramp

    var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(progress, level) }
        set { (progress, level) = (newValue.first, newValue.second) }
    }

    var body: some View {
        TickCanvas(lit: MonitorGauge.filling(Int(level.rounded()), progress: progress), count: count, ramp: ramp)
            .equatable()
    }
}

private struct TickCanvas: View, Equatable {
    let lit: Int
    let count: Int
    let ramp: WholeColors.Ramp
    /// How far the lit ticks have swept on (`MonitorGauge.sweep`): all of them unless it's starting or stopping.
    var sweep = 1.0

    private static let width: CGFloat = 2

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.lit == b.lit && a.count == b.count && a.ramp == b.ramp && a.sweep == b.sweep
    }

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let outer = min(size.width, size.height) / 2 - Self.width / 2
            let inner = outer - 8
            for index in 0..<count {
                let fraction = count > 1 ? Double(index) / Double(count - 1) : 0
                // 135° is the bottom left (y points down), 405° the bottom right.
                let angle = Angle.degrees(135 + 270 * fraction).radians
                let direction = CGPoint(x: cos(angle), y: sin(angle))
                var tick = Path()
                tick.move(to: CGPoint(x: center.x + direction.x * inner, y: center.y + direction.y * inner))
                tick.addLine(to: CGPoint(x: center.x + direction.x * outer, y: center.y + direction.y * outer))
                let style = StrokeStyle(lineWidth: Self.width, lineCap: .round)
                let light = MonitorGauge.sweep(tick: index, lit: lit, progress: sweep)
                if light < 1 { context.stroke(tick, with: .color(WholeColors.track.opacity(1 - light)), style: style) }
                if light > 0 {
                    let color = ramp.color(at: fraction).opacity(light)
                    context.stroke(tick, with: .color(color), style: style)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// Free disk space as a headline, purgeable space beside it, and a segmented bar of used, purgeable and free space.
/// The popover's bar has `MonitorGauge.diskSegments`; a wider one (the window's) passes more
/// (`SegmentBar.count(fitting:)`), so its capsules stay as narrow.
///
/// While the disk analyzer scans (`scan`), the section is its progress, in the popover and the window alike: the
/// headline says what's been found so far (`38.4 GB analyzed`, rolling its digits as it grows) with nothing on the
/// right, the bar lights that share of the volume's used space in blue, the rest track, and the line under it says
/// the rest (`of 200.1 GB used · 1,398,667 items`). Every line keeps its height, so nothing moves as a scan starts or
/// ends; the free and purgeable space come back with the end.
///
/// After a scan (`breakdown`), the used segments are split by category, largest first, with the used space the scan
/// didn't cover in a quiet gray after them (`DiskUsedBreakdown`). A low disk then turns only the headline orange: the
/// categories keep their colors, which say what to look at.
///
/// Hovering the bar (not while scanning) picks the part under the pointer by segment ranges: its segments stay as they
/// are, the rest fade in place, and a one-line `BarTip` (the part's name and size) floats over it,
/// centered on the part and kept inside the bar's width. It's glass over whatever it overlaps (the headline): nothing
/// else fades or moves, so every figure stays where it is. The hovered part
/// changes only when the pointer crosses into another, so the bar redraws on that, never on a move within it. With
/// `keyboardParts` (the window), the bar takes keyboard focus and ← → step through the parts, each with its tip.
/// VoiceOver reads every part, its size and what it's a share of, as the section's value.
struct DiskSection: View {
    @Environment(\.wholeTypeScale) private var typeScale
    /// A scan in progress, shown in the headline, the bar and the line under it.
    struct Scan: Equatable {
        /// What it has found so far; nil before its first counts.
        var found: UInt64?
        /// The share found so far, 0 to 1; nil leaves the bar a track.
        var share: Double?
        /// The line under the bar: `of 200.1 GB used · 1,398,667 items`.
        var detail: String?
        /// `of 200.1 GB used`, on the compact section's headline.
        var used: String?
    }

    let disk: DiskUsage?
    var segments = MonitorGauge.diskSegments
    var scan: Scan?
    /// The used space by the last scan's categories, nil to show it in one blue.
    var breakdown: DiskUsedBreakdown?
    @Environment(\.diskCategoryRanking) private var ranking
    /// Whether the bar takes keyboard focus, to step through its parts' tips with ← → (the window; the popover's
    /// section is a button).
    var keyboardParts = false
    /// The popover's: the headline, with the total on its right, and the bar. No line under the bar, so the cleaning
    /// line sits right there, and no purgeable space, which only macOS can free.
    var compact = false
    /// The popover's panel is changing height: the pointer is reported a few points off meanwhile, so the bar keeps
    /// what it shows until the panel is still.
    var holdsHover = false
    /// While the user picks what to clean: how much of the used space that is, lit at its end with everything else
    /// muted. As it's cleared it goes from there, and the free space grows over it.
    var cleanable: UInt64?

    /// The hovered part, an index in `parts`. Debug: `-WholeDebugBarHover 2` starts with that part hovered, for
    /// screenshots.
    @State private var hovered: Int? = PartTip.debugHover
    /// The part under the pointer as last reported, for when `holdsHover` ends.
    @State private var pointed: Int?
    @State private var barWidth: CGFloat = 0
    @FocusState private var barFocused: Bool

    static let barHeight: CGFloat = 18
    private var height: CGFloat { keyboardParts ? WholeMetrics.diskMeter : WholeMetrics.compactDiskMeter }
    /// Off where the page's header has the figures.
    var showsHeadline = true
    /// Hears the part under the pointer, and says it in place of the tip.
    var onPart: ((Part?) -> Void)?
    var selectedCategory: DiskCategory?
    var choose: ((DiskCategory) -> Void)?
    var pointedCategory: ((DiskCategory?) -> Void)?
    /// Between the headline and the words after it.
    static let wordGap: CGFloat = 6
    var body: some View {
        let low = scan == nil && MonitorLevel(disk) == .warning
        let split = split
        let parts = parts(split)
        let selected = selectedCategory.flatMap { category in parts.first { $0.category == category } }
        let tipPart = hovered.flatMap { parts.indices.contains($0) ? parts[$0] : nil }
        VStack(alignment: .leading, spacing: WholeMetrics.sectionGap) {
            Group {
                if !showsHeadline {
                } else if let scan {
                    scanHeadline(scan)
                } else {
                    headline(low: low)
                }
            }
            DiskBar(
                split: split, reading: DiskBar.Reading(disk: disk, scanShare: scan?.share, cleanable: cleanable),
                count: segments, low: low, usedColors: usedColors(split), cleanable: cleanableSegments(split),
                highlight: (tipPart ?? selected)?.range
            )
            .frame(height: height)
            // Over the bar, floating over the headline when they overlap (a later sibling draws on top).
            .overlay(alignment: .bottomLeading) {
                // Scoped to the tip coming and going: between parts it glides (`PartTip`).
                ZStack(alignment: .bottomLeading) {
                    if let tipPart, onPart == nil { tip(tipPart) }
                }
                .wholeAnimation(WholeMotion.tip, value: tipPart == nil)
            }
            .onChange(of: tipPart?.category) { pointedCategory?(tipPart?.category) }
            .onChange(of: tipPart ?? selected, initial: true) { onPart?(tipPart ?? selected) }
            .contentShape(Rectangle())
            .overlay {
                if let choose, segments > 0 {
                    let pitch = (barWidth + SegmentBar.gap) / CGFloat(segments)
                    ZStack(alignment: .leading) {
                        Color.clear.allowsHitTesting(false)
                        ForEach(parts, id: \.range) { part in
                            if let category = part.category {
                                Button {
                                    choose(category)
                                } label: {
                                    Color.clear.contentShape(Rectangle())
                                }
                                .buttonStyle(.still)
                                .focusable(false)
                                .frame(width: max(0, CGFloat(part.range.count) * pitch))
                                .offset(x: CGFloat(part.range.lowerBound) * pitch - SegmentBar.gap / 2)
                                .accessibilityLabel("Filter by \(category.name)")
                            }
                        }
                    }
                }
            }
            .onKeyPress(.return) {
                guard let choose, let category = tipPart?.category else { return .ignored }
                choose(category)
                return .handled
            }
            .accessibilityActions {
                if let choose {
                    ForEach(parts.compactMap(\.category), id: \.self) { category in
                        Button("Filter by \(category.name)") { choose(category) }
                    }
                }
            }
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { barWidth = $0 }
            .pointerMoves { phase in
                var part: Int?
                if case .active(let point) = phase, scan == nil,
                    let segment = MonitorGauge.segment(
                        at: point.x, width: barWidth, count: segments, gap: SegmentBar.gap)
                {
                    part = parts.firstIndex { $0.range.contains(segment) }
                }
                pointed = part
                if part != hovered, !holdsHover { hovered = part }
            }
            .onChange(of: holdsHover) { if !holdsHover, !barFocused { hovered = pointed } }
            .focusable(keyboardParts && scan == nil && !parts.isEmpty)
            .focused($barFocused)
            // The focused part and its tip are the keyboard cue; clicking never outlines the whole bar.
            .focusEffectDisabled()
            .onChange(of: barFocused) { _, focused in
                // AppKit may assign initial focus when the window opens. Only intentional
                // keyboard navigation should preview a category without a pointer.
                hovered = focused && NSApp.currentEvent?.type == .keyDown ? pointed ?? 0 : pointed
            }
            .onMoveCommand { direction in
                guard barFocused, !parts.isEmpty else { return }
                let step = direction == .left ? -1 : direction == .right ? 1 : 0
                hovered = min(max((hovered ?? -step) + step, 0), parts.count - 1)
            }
            .onChange(of: scan == nil) { hovered = nil }
            if compact {
                EmptyView()
            } else if let scan {
                // Changes a few times a second: no rolling digits on the small line.
                Text(mono: scan.detail ?? " ", typeScale.mono(WholeType.Mono.caption))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                let used = disk.map {
                    (DiskFormat.bytes(MonitorGauge.usedBytes($0)), DiskFormat.bytes($0.totalBytes))
                }
                // A line of metadata: all mono, words too.
                Text(mono: used.map { "\($0.0) used of \($0.1)" } ?? " ", typeScale.mono(WholeType.Mono.caption))
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText(value: Double(disk.map(MonitorGauge.usedBytes) ?? 0)))
                    .liveAnimation(used.map { "\($0.0) \($0.1)" })
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(
            // The orange headline in words.
            ((low ? ["Low disk space"] : [])
                + parts.map { [$0.name, DiskFormat.bytes($0.bytes), $0.of].compactMap(\.self).joined(separator: " ") })
                .joined(separator: ", "))
    }

    private func headline(low: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Self.wordGap) {
            let available = disk.map { DiskFormat.bytes($0.availableBytes) }
            value(available, low: low, number: Double(disk?.availableBytes ?? 0))
            word("available", low: low)
            Spacer()
            // Without an estimate, say so: hiding the label would read as nothing purgeable.
            if compact {
                if let disk { total("of \(DiskFormat.bytes(disk.totalBytes))") }
            } else if let disk, disk.purgeableBytes ?? 1 > 0 {
                let amount = disk.purgeableBytes.map(DiskFormat.bytes) ?? MonitorFormat.missing
                // The figure leads its words, in the title style (the body size, semibold).
                Text("\(Text(amount).font(typeScale.title).monospacedDigit()) purgeable")
                    .font(typeScale.body)
                    .foregroundStyle(disk.purgeableBytes == nil ? Color.secondary : WholeColors.purgeableText)
                    .contentTransition(.numericText(value: Double(disk.purgeableBytes ?? 0)))
                    .liveAnimation(disk.purgeableBytes.map(DiskFormat.bytes))
            }
        }
    }

    /// `38.4 GB analyzed`, alone on the line. The value rolls as it grows, at the scan's progress pace (a few times a
    /// second at most), and just switches under Reduce Motion.
    private func scanHeadline(_ scan: Scan) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Self.wordGap) {
            value(scan.found.map(DiskFormat.bytes), low: false, number: Double(scan.found ?? 0))
            word("analyzed")
            Spacer()
            if compact, let used = scan.used { total(used) }
        }
    }

    private func total(_ text: String) -> some View {
        word(text).monospacedDigit().lineLimit(1)
    }

    private func value(_ text: String?, low: Bool, number: Double) -> some View {
        Text(text ?? MonitorFormat.missing)
            .font(typeScale.value)
            .monospacedDigit()
            .foregroundStyle(low ? WholeColors.warningText : .primary)
            .contentTransition(.numericText(value: number))
            .liveAnimation(text)
    }

    private func word(_ text: String, low: Bool = false) -> some View {
        Text(text)
            .font(typeScale.body)
            .foregroundStyle(low ? WholeColors.warningText : .secondary)
    }

    /// A part of the bar a hover can pick: its segments, color, name and size, and what it's a share of.
    struct Part: Equatable {
        var range: Range<Int>
        var color: Color
        var name: String
        var bytes: UInt64
        /// What it's a share of (`of 401.2 GB used`), nil when it's all of it.
        var of: String?
        var category: DiskCategory?
    }

    /// The bar's parts in its order: the used space (by category after a scan, then what the scan didn't cover; one
    /// Used part without one), purgeable, free. Empty while scanning or without a reading; parts with no segment are
    /// left out.
    private func parts(_ split: MonitorGauge.DiskSplit?) -> [Part] {
        guard scan == nil, let disk, let split else { return [] }
        let usedBytes = MonitorGauge.usedBytes(disk)
        let ofUsed = { DiskFormat.share(of: usedBytes, part: $0, suffix: "used") }
        let ofTotal = { DiskFormat.share(of: disk.totalBytes, part: $0) }
        var used: [(Color, String, UInt64, Int)]
        if let breakdown {
            let counts = breakdown.segments(split.used)
            used =
                zip(breakdown.parts, counts).map {
                    (WholeColors.category($0.category, ranking), $0.category.name, $0.bytes, $1)
                } + [(WholeColors.uncovered, breakdown.uncovered.name, breakdown.uncoveredBytes, counts.last ?? 0)]
        } else {
            used = [(low ? WholeColors.Disk.warning : WholeColors.Disk.used, "Used", usedBytes, split.used)]
        }
        let purgeable = disk.purgeableBytes ?? 0
        let all =
            used.map { ($0.0, $0.1, $0.2, $0.3, ofUsed($0.2)) } + [
                (WholeColors.Disk.purgeable, "Purgeable", purgeable, split.purgeable, ofTotal(purgeable)),
                (WholeColors.track, "Free", disk.availableBytes, split.free, ofTotal(disk.availableBytes)),
            ]
        let ranges = MonitorGauge.ranges(all.map(\.3))
        let parts: [Part] = all.indices.compactMap { index in
            let part = all[index]
            let category = breakdown.flatMap { $0.parts.indices.contains(index) ? $0.parts[index].category : nil }
            return ranges[index].isEmpty
                ? nil
                : Part(
                    range: ranges[index], color: part.0, name: part.1,
                    bytes: part.2, of: part.4, category: category)
        }
        guard let cleanable, let count = cleanableSegments(split), count > 0 else { return parts }
        let caches = (split.used - count)..<split.used
        let before = parts.filter { $0.range.lowerBound < caches.lowerBound }.map { part in
            var part = part
            part.range = part.range.clamped(to: 0..<caches.lowerBound)
            return part
        }
        return before
            + [
                Part(
                    range: caches, color: WholeColors.toClean, name: "To clean", bytes: cleanable,
                    of: ofUsed(cleanable))
            ]
            + parts.filter { $0.range.lowerBound >= caches.upperBound }
    }

    private func cleanableSegments(_ split: MonitorGauge.DiskSplit?) -> Int? {
        guard let cleanable, let split, let disk, scan == nil else { return nil }
        return MonitorGauge.cleanable(cleanable, of: disk.totalBytes, used: split.used, segments: segments)
    }

    private var low: Bool { scan == nil && MonitorLevel(disk) == .warning }

    /// The hovered part's `BarTip`, `WholeMetrics.tipGap` over the bar, over the part's middle, kept inside the bar's
    /// width.
    private func tip(_ part: Part) -> some View {
        PartTip(
            tip: BarTip(color: part.color, name: part.name, value: DiskFormat.bytes(part.bytes)), range: part.range,
            count: segments, barWidth: barWidth, barHeight: height
        )
        .transition(.opacity)
    }

    /// One color per used segment, by category, from the final split (so the fill on open lights them in place); nil
    /// without a breakdown, and while scanning (the bar is the progress then).
    private func usedColors(_ split: MonitorGauge.DiskSplit?) -> [Color]? {
        guard scan == nil, let breakdown, let split else { return nil }
        let colors =
            breakdown.parts.map { WholeColors.category($0.category, ranking) } + [WholeColors.uncovered]
        return zip(breakdown.segments(split.used), colors).flatMap { Array(repeating: $1, count: $0) }
    }

    /// The volume's used, purgeable and free; while scanning, the share found as used and the rest free.
    private var split: MonitorGauge.DiskSplit? {
        guard let scan else { return MonitorGauge.diskSplit(disk, segments: segments) }
        let lit = SegmentBar.lit(scan.share, of: segments)
        return MonitorGauge.DiskSplit(used: lit, purgeable: 0, free: segments - lit)
    }
}

extension DiskUsage {
    /// With `bytes` more available. Purgeable space counts as used: macOS frees it on its own, and nothing here can.
    func freeing(_ bytes: UInt64) -> DiskUsage {
        let (sum, overflow) = availableBytes.addingReportingOverflow(bytes)
        return DiskUsage(
            totalBytes: totalBytes, availableBytes: overflow ? totalBytes : min(sum, totalBytes), purgeableBytes: 0)
    }
}

/// The tip over a hovered part of a bar (the disk's, the memory's), centered on the part and kept inside the bar. Moving
/// to another part, its words change at once and it glides there; it never slides in from anywhere as it appears.
struct PartTip: View {
    let tip: BarTip
    /// The part's segments, of the bar's `count`.
    let range: Range<Int>
    let count: Int
    let barWidth: CGFloat
    let barHeight: CGFloat
    @State private var width: CGFloat = 0
    @State private var placed = false

    #if DEBUG
        static var debugHover: Int? {
            UserDefaults.standard.object(forKey: "WholeDebugBarHover").map { _ in
                UserDefaults.standard.integer(forKey: "WholeDebugBarHover")
            }
        }
    #else
        static let debugHover: Int? = nil
    #endif

    var body: some View {
        let pitch = count > 0 ? (barWidth + SegmentBar.gap) / CGFloat(count) : 0
        let middle = (CGFloat(range.lowerBound) + CGFloat(range.count) / 2) * pitch - SegmentBar.gap / 2
        let x = min(max(middle - width / 2, 0), max(barWidth - width, 0))
        tip
            .transaction { $0.animation = nil }
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
            .offset(x: x, y: -(barHeight + WholeMetrics.tipGap))
            .wholeAnimation(placed ? WholeMotion.tipGlide : nil, value: x)
            // Placed once its width is known, so it never shows in a wrong place first.
            .opacity(width == 0 ? 0 : 1)
            .onChange(of: width) { Task { placed = true } }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// One capsule per segment: used, then purgeable, then free. About 3.5 pt wide with 2 pt between. Filled
/// on open (`OpenFill`), then easing from one reading to the next (`liveAnimation`).
private struct DiskBar: View {
    /// What the bar shows, apart from its width: a new one eases in, a new width (the same reading in more or fewer
    /// segments) redraws at once.
    struct Reading: Equatable {
        var disk: DiskUsage?
        var scanShare: Double?
        var cleanable: UInt64?
    }

    let split: MonitorGauge.DiskSplit?
    let reading: Reading
    let count: Int
    let low: Bool
    let usedColors: [Color]?
    /// The last used segments, lit while the user picks what to clean; nil otherwise.
    let cleanable: Int?
    /// The hovered part's segments: full color over the rest, muted.
    let highlight: Range<Int>?

    var body: some View {
        // Shares of the bar, not counts of segments, so an animation started at one count lands right at another.
        let shares = split.map { split in
            Shares(
                used: Double(split.used) / Double(max(count, 1)),
                purgeable: Double(split.purgeable) / Double(max(count, 1)),
                cleanable: Double(cleanable ?? 0) / Double(max(count, 1)))
        }
        OpenFill(ready: split != nil) { progress in
            DiskSegments(
                used: shares?.used ?? 0, purgeable: shares?.purgeable ?? 0, cleanable: shares?.cleanable ?? 0,
                known: split != nil, count: count, low: low, usedColors: usedColors, picking: cleanable != nil,
                highlight: highlight, progress: progress)
        }
        // Whatever animation comes with a new count (a reading landing as the window resizes, a hover's), the
        // segments jump to the new count's split: the last shares eased at a new count can round a part away.
        .transaction(value: count) { $0.animation = nil }
        // A new reading eases in; a new count alone (the bar resized, the window resizing) doesn't animate,
        // or it would ease from the old count's split to the new one's while the category colors are already the new
        // count's.
        .liveAnimation(split == nil ? nil : reading)
    }

    private struct Shares: Equatable {
        var used: Double
        var purgeable: Double
        var cleanable: Double
    }
}

/// The disk bar's segments: `progress` of the used and purgeable ones lit, from half of them (`diskFillProgress`) (whole
/// segments, fractional shares while they ease from one reading to the next), the rest free. `used` and `purgeable`
/// are shares of the bar (0 to 1), so the segments follow `count` as it changes. All free without a reading (`known`).
private struct DiskSegments: View, Animatable {
    var used: Double
    var purgeable: Double
    var cleanable: Double
    let known: Bool
    let count: Int
    let low: Bool
    let usedColors: [Color]?
    /// The user is picking what to clean: that's what's lit, unless another part is pointed at.
    let picking: Bool
    let highlight: Range<Int>?
    var progress: Double

    var animatableData: AnimatablePair<AnimatablePair<Double, Double>, AnimatablePair<Double, Double>> {
        get { AnimatablePair(AnimatablePair(progress, cleanable), AnimatablePair(used, purgeable)) }
        set {
            (progress, cleanable) = (newValue.first.first, newValue.first.second)
            (used, purgeable) = (newValue.second.first, newValue.second.second)
        }
    }

    var body: some View {
        // Each boundary rounded on its own (used, then used and purgeable): a part that has a segment at both ends of
        // an animation keeps one throughout, as the split's at-least-one rule wants.
        let used = min(max(Int((used * Double(count)).rounded()), 0), count)
        let purgeable = min(max(Int(((self.used + self.purgeable) * Double(count)).rounded()), used), count) - used
        let split =
            known
            ? MonitorGauge.DiskSplit(used: used, purgeable: purgeable, free: count - used - purgeable)
                .filling(progress: MonitorGauge.diskFillProgress(progress)) : nil
        // Only whole segments go to the drawing, so an animation redraws when one changes, not on every frame.
        let cleaned = max(used - Int((cleanable * Double(count)).rounded()), 0)..<used
        let colors = DiskColors.segments(split, count: count, low: low, usedColors: usedColors, cleanable: cleaned)
        let lit = highlight ?? (picking ? cleaned : nil)
        // Let each category regain its color in place. The ticks never change size.
        HStack(spacing: SegmentBar.gap) {
            ForEach(colors.indices, id: \.self) { i in
                let quiet = lit.map { !$0.contains(i) } ?? false
                Capsule().fill(colors[i])
                    .opacity(quiet ? WholeOpacity.unpicked : 1)
                    .wholeAnimation(WholeMotion.isReduced ? nil : WholeMotion.diskFocus, value: quiet)
            }
        }
        // The parent already interpolates the fill. Never interpolate colors or recycle a
        // partial row across different segment counts. Hover owns its own scoped animation.
        .id(count)
        .transaction { $0.animation = nil }
        .accessibilityHidden(true)
    }
}

/// A bar's segments (the memory's, Quick Clean's) with the hovered part at full strength and the rest muted. It's one bar with an opacity per
/// segment, so a translucent part (Free, Not scanned) is never drawn twice, and nothing is missing between two parts.
/// The first part under the pointer lights where it is; from there the light slides to the next one, with the tip.
struct HighlightBar: View {
    let colors: [Color]
    let highlight: Range<Int>?
    /// The lit part's color instead of its own: a faint one at full strength looks like a strong one muted.
    var tint: Color?
    var leadingRadius: CGFloat = 0

    /// The last part lit, which the mute fades out around.
    @State private var range = 0..<0
    @State private var lit = false
    @State private var glides = false

    var body: some View {
        Mute(
            colors: colors, range: range, tint: tint, leadingRadius: leadingRadius, glides: glides, amount: lit ? 1 : 0
        )
        .wholeAnimation(WholeMotion.tip, value: lit)
        .onChange(of: highlight, initial: true) { _, highlight in
            if let highlight {
                (glides, range) = (lit, highlight)
                lit = true
            } else {
                lit = false
            }
        }
    }

    /// How much the rest is muted, 0 to 1: it eases on its own, apart from where the light is.
    private struct Mute: View, Animatable {
        let colors: [Color]
        let range: Range<Int>
        let tint: Color?
        let leadingRadius: CGFloat
        let glides: Bool
        var amount: Double

        var animatableData: Double {
            get { amount }
            set { amount = newValue }
        }

        var body: some View {
            Light(
                colors: colors, tint: tint, leadingRadius: leadingRadius, lower: Double(range.lowerBound),
                upper: Double(range.upperBound),
                amount: amount
            )

            .wholeAnimation(glides ? WholeMotion.tipGlide : nil, value: range)
        }
    }

    private struct Light: View, Animatable {
        let colors: [Color]
        let tint: Color?
        let leadingRadius: CGFloat
        var lower: Double
        var upper: Double
        let amount: Double

        var animatableData: AnimatablePair<Double, Double> {
            get { AnimatablePair(lower, upper) }
            set { (lower, upper) = (newValue.first, newValue.second) }
        }

        var body: some View {
            let covered = colors.indices.map { index in
                min(max(min(upper, Double(index + 1)) - max(lower, Double(index)), 0), 1)
            }
            SegmentBar(
                colors: tint.map { tint in
                    zip(colors, covered).map { $1 * amount > 0 ? $0.mix(with: tint, by: $1 * amount) : $0 }
                } ?? colors,
                opacities: amount == 0 ? nil : covered.map { 1 - (1 - WholeOpacity.muted) * amount * (1 - $0) },
                leadingRadius: leadingRadius
            )
            .equatable()
        }
    }
}

/// The disk bar's colors, one per segment: used (by category after a scan, otherwise blue, or orange when the disk is
/// low), then purgeable, then free. All free without a reading.
private enum DiskColors {
    static func segments(
        _ split: MonitorGauge.DiskSplit?, count: Int, low: Bool, usedColors: [Color]?, cleanable: Range<Int>
    ) -> [Color] {
        (0..<count).map { index in
            switch split {
            case _? where cleanable.contains(index): WholeColors.toClean
            case let split? where index < split.used:
                if let usedColors, !usedColors.isEmpty {
                    usedColors[min(index, usedColors.count - 1)]
                } else {
                    low ? WholeColors.Disk.warning : WholeColors.Disk.used
                }
            case let split? where index < split.used + split.purgeable: WholeColors.Disk.purgeable
            default: WholeColors.track
            }
        }
    }
}

/// A gauge's trend, opened by clicking it. Kept quiet: no axes or gridlines, one color per measure (load the arc's
/// blue, temperature its orange), and only numbers the gauge above doesn't already show: each chart's peak and average over
/// the span (or the reading under the crosshair), and the span once. Load and temperature are separate charts, each on
/// its own scale, on one fixed time axis: the last `TrendStyle.span`, ending now. A crosshair snaps to the reading
/// nearest the pointer, across both, and their values switch to that tick. Below the charts, the cores (CPU) or what
/// fills the memory (RAM), drawn the same way: a full-width row of blocks.
///
/// In Full motion the drawer carries the finished charts and breakdown rows together: its frame and content fade own
/// the entrance, so switching metrics never restarts a second reveal inside it. Reduced reveals the charts and
/// breakdown of each fresh drawer body together over 200 ms (`DrawerReveal`, §8). Either way, new readings and late
/// per-core data appear without an entrance of their own.
struct TrendSection: View {
    let metric: MonitorMetric
    let state: MonitorState

    /// The pointer over the charts, as a position across the plot from 0 at the left to 1 at the right: kept as a
    /// position, not a time, so a still pointer picks the reading under it as the lines move.
    @State private var hover: Double?

    var body: some View {
        let series = self.series
        // A fixed span ending now, redrawn on every tick: a short history starts partway across, so the axis's labels
        // stay true, and values that stopped coming drift left instead of looking fresh.
        let now = ContinuousClock.now
        let domain = (now - TrendStyle.span)...now
        // The crosshair snaps to the reading nearest the pointer, in either chart, so it never marks a moment between
        // readings or before the first one.
        let snapped = hover.flatMap { hover in
            MonitorHistory.time(at: hover, reach: 0, in: domain).flatMap {
                MonitorHistory.nearestReading(to: $0, in: series.map(\.history), within: domain)
            }
        }
        VStack(alignment: .leading, spacing: WholeMetrics.groupGap) {
            // The charts, a group apart, and their shared time axis a chart's gap under them.
            VStack(alignment: .leading, spacing: WholeMetrics.chartGap) {
                VStack(alignment: .leading, spacing: WholeMetrics.groupGap) {
                    ForEach(series.indices, id: \.self) { index in
                        DrawerReveal { reveal in
                            SeriesChart(
                                series: series[index], domain: domain, snapped: snapped, hovering: hover != nil,
                                hover: $hover, reveal: reveal
                            )
                        }
                    }
                }
                TimeAxis(hover: snapped.map { now - $0 })
            }
            Group {
                switch metric {
                case .cpu: DrawerReveal(ready: state.cores != nil) { CoresRow(loads: state.cores, reveal: $0) }
                case .memory: DrawerReveal(ready: state.memory != nil) { MemoryRow(memory: state.memory, reveal: $0) }
                case .gpu, .network: EmptyView()
                }
            }
        }
    }

    private var series: [TrendSeries] {
        switch metric {
        case .cpu:
            [
                TrendSeries(title: "Load", unit: .percent, history: state.cpuHistory),
                TrendSeries(title: "Temperature", unit: .celsius, history: state.cpuTemperatureHistory),
            ]
        case .gpu:
            [
                TrendSeries(title: "Load", unit: .percent, history: state.gpuHistory),
                TrendSeries(title: "Temperature", unit: .celsius, history: state.gpuTemperatureHistory),
            ]
        case .memory:
            [TrendSeries(title: "Used", unit: .percent, history: state.memoryHistory)]
        case .network:
            NetworkDirection.allCases.map { TrendSeries.network($0, state: state) }
        }
    }
}

/// The Network section's charts (docs/design/README.md, "Network popover"): download, then upload (`SeriesChart`: the
/// peak and the rate now, the three-minute line with its wash, the crosshair snapping to a reading in either), over one
/// time axis, each in the direction's hue (`WholeColors.download`, `upload`). A display like the Monitor's trend: no
/// button, no hover fill; the Trend | Apps switch above it (`DetailHeader`) is what shows the apps. They appear whole
/// with their section: no build-in.
struct NetworkCharts: View {
    let state: MonitorState

    /// The pointer over a plot, as `TrendSection`'s.
    @State private var hover: Double?

    var body: some View {
        let series = NetworkDirection.allCases.map { TrendSeries.network($0, state: state) }
        let now = ContinuousClock.now
        let domain = (now - TrendStyle.span)...now
        let snapped = hover.flatMap { hover in
            MonitorHistory.time(at: hover, reach: 0, in: domain).flatMap {
                MonitorHistory.nearestReading(to: $0, in: series.map(\.history), within: domain)
            }
        }
        VStack(alignment: .leading, spacing: WholeMetrics.chartGap) {
            VStack(alignment: .leading, spacing: WholeMetrics.groupGap) {
                ForEach(series.indices, id: \.self) { index in
                    SeriesChart(
                        series: series[index], domain: domain, snapped: snapped, hovering: hover != nil, hover: $hover)
                }
            }
            TimeAxis(hover: snapped.map { now - $0 })
        }
    }
}

/// A fixed throughput trace for the guide, rendered by the panel's chart with no live sampler.
struct NetworkChartExample: View {
    let direction: NetworkDirection
    let animated: Bool
    let running: Bool
    private let rates: [Double]
    @State private var sample = -1
    @State private var revealed = false
    private static let seconds = 1.2
    static let runTime: Duration = .seconds(seconds)
    private let history: MonitorHistory
    private let now = ContinuousClock.now

    init(direction: NetworkDirection, animated: Bool, running: Bool) {
        self.animated = animated
        self.running = running
        self.direction = direction
        let points: [Double] =
            direction == .download
            ? [8, 24, 21, 148, 236, 212, 284, 380, 354, 398, 426]
            : [3, 10, 9, 30, 65, 53, 61, 58, 84, 76, 82]
        rates = points.map { $0 * 1_000_000 }
        var trace = MonitorHistory(capacity: points.count)
        for (index, point) in points.enumerated() {
            let time = now - TrendStyle.span * Double(points.count - 1 - index) / Double(points.count - 1)
            trace.append(point * 1_000_000, at: time)
        }
        history = trace
    }

    var body: some View {
        let series = TrendSeries.network(direction, history: history)
        HStack(spacing: 0) {
            SpeedGauge.illustration(
                rate: !animated ? series.latest : (sample < 0 ? nil : rates[sample]), direction: direction
            )
            .frame(width: PanelGrid.cardWidth)
            SeriesChart(
                series: series, domain: (now - TrendStyle.span)...now,
                snapped: nil, hovering: false, hover: .constant(nil)
            ).plot(nil)
                .frame(height: GaugeView.size)
                .mask {
                    Rectangle().scaleEffect(x: revealed || !animated ? 1 : 0, anchor: .leading)
                        .wholeAnimation(.linear(duration: Self.seconds), value: revealed)
                }
                .padding(.trailing, WholeMetrics.inset)
        }
        .task(id: [animated, running]) {
            sample = -1
            revealed = animated && running
            guard animated && running else { return }
            for i in rates.indices {
                if i > 0 {
                    do { try await Task.sleep(for: Self.runTime / (rates.count - 1)) } catch { return }
                }
                sample = i
            }
        }
    }
}

/// One measure's history and how to show it.
private struct TrendSeries {
    /// Load and memory in percent, temperatures in °C, the network's throughput in bits per second.
    enum Unit { case percent, celsius, rate }

    let title: String
    let unit: Unit
    let history: MonitorHistory
    /// The line's color when the measure has its own (a Network direction's).
    var tint: Color?

    /// Load is blue, temperature orange, throughput its direction's hue.
    var color: Color { tint ?? (unit == .celsius ? WholeColors.temperature : WholeColors.load) }

    /// A Network direction's chart.
    static func network(_ direction: NetworkDirection, state: MonitorState) -> TrendSeries {
        network(direction, history: direction == .download ? state.downloadHistory : state.uploadHistory)
    }

    static func network(_ direction: NetworkDirection, history: MonitorHistory) -> TrendSeries {
        switch direction {
        case .download: TrendSeries(title: "Download", unit: .rate, history: history, tint: WholeColors.download)
        case .upload: TrendSeries(title: "Upload", unit: .rate, history: history, tint: WholeColors.upload)
        }
    }

    func format(_ value: Double?) -> String {
        switch unit {
        case .percent: MonitorFormat.percent(value)
        case .celsius: MonitorFormat.temperature(value)
        case .rate: NetworkFormat.rate(value)
        }
    }

    /// The newest reading, or nil when the history ends with a gap.
    var latest: Double? { history.values.last ?? nil }

    /// The value scale: 0–100 % for load; for temperature, the values' range (at least 10 °C) rounded out to 5 °C.
    var scale: ClosedRange<Double> {
        switch unit {
        case .percent: return 0...1
        case .celsius: return history.fittedRange(minimumSpan: 10, step: 5) ?? 30...60
        // From zero to a round step over the peak, at least a megabit, so a quiet line stays low.
        case .rate: return 0...NetworkFormat.chartCeiling(history.summary?.high)
        }
    }

}

/// One measure: its name and value, then its line over time with a faint wash beneath.
private struct SeriesChart: View, Animatable {
    let series: TrendSeries
    let domain: ClosedRange<ContinuousClock.Instant>
    /// The reading the crosshair snapped to, in this chart or the other (`MonitorHistory.nearestReading`).
    let snapped: ContinuousClock.Instant?
    /// Whether the pointer is over the charts: the header then shows the reading under the crosshair, or `—`.
    let hovering: Bool
    @Binding var hover: Double?
    /// How much of the line has drawn in, from the left, as the trend builds in: 0 to 1. Its wash fades in with it.
    /// The crosshair isn't part of it.
    var reveal: Double = 1

    var animatableData: Double {
        get { reveal }
        set { reveal = newValue }
    }

    /// The plot is inset by the hover dot's radius, so the dot isn't clipped at an edge. The canvas reaches that far past
    /// the content edges, so the line itself starts and ends on them.
    private static let inset = TrendStyle.crosshairDot
    /// How far apart one tick's values may be recorded in the two charts and still be the same tick: half the fastest
    /// interval. They're read one after the other, a few milliseconds apart.
    private static let sameTick = SamplingPolicy.trendInterval / 2

    var body: some View {
        // This chart's value from the tick the crosshair snapped to: missing where it has a gap there.
        let reading = snapped.flatMap { series.history.reading(near: $0, tolerance: Self.sameTick) }
        VStack(alignment: .leading, spacing: WholeMetrics.chartGap) {
            RowHeader(title: series.title, stats: stats(reading))
            GeometryReader { proxy in
                plot(reading)
                    .contentShape(Rectangle())
                    .pointerMoves { phase in
                        switch phase {
                        case .active(let point):
                            let width = max(proxy.size.width - 2 * Self.inset, 1)
                            hover = min(max((point.x - Self.inset) / width, 0), 1)
                        case .ended: hover = nil
                        }
                    }
            }
            .frame(height: TrendStyle.chartHeight)
            .padding(.horizontal, -Self.inset)
        }
        .accessibilityElement(children: .combine)
    }

    /// The reading under the crosshair (missing where this chart has a gap); otherwise the span's peak and average (the
    /// gauge already shows the value now). Throughput has no gauge (the Network section's is the speed test), so its
    /// charts show the peak and the value now. The peak comes first in both.
    private func stats(_ reading: (time: ContinuousClock.Instant, value: Double)?) -> [RowHeader.Stat] {
        if hovering { return [.init(series.format(reading?.value))] }
        guard let summary = series.history.summary else { return [.init(MonitorFormat.missing)] }
        if series.unit == .rate {
            return [.init("peak", series.format(summary.high)), .init("now", series.format(series.latest))]
        }
        return [
            .init("peak", series.format(summary.high)),
            .init("avg", series.format(summary.mean)),
        ]
    }

    fileprivate func plot(_ reading: (time: ContinuousClock.Instant, value: Double)?) -> some View {
        Canvas { context, size in
            let plot = CGRect(origin: .zero, size: size).insetBy(dx: Self.inset, dy: Self.inset)
            guard !plot.isNull, plot.width > 0, plot.height > 0 else { return }  // Before layout.
            let scale = series.scale
            let points = zip(series.history.times, series.history.values).map { time, value in
                value.map { point(time: time, value: $0, scale: scale, domain: domain, in: plot) }
            }
            let reveal = min(max(reveal, 0), 1)
            context.drawLayer { context in
                // From the axis's start (older values, kept a little longer than the span, are cut off) to the
                // reveal's edge as it builds in (a line's cap past it), so it draws in from the left. The edge sweeps
                // from where the line starts, so a short history draws in over the whole build-in too.
                let start = max(points.lazy.compactMap { $0 }.first?.x ?? plot.minX, plot.minX)
                let end = reveal < 1 ? start + (plot.maxX - start) * reveal + 1 : size.width
                context.clip(to: Path(CGRect(x: plot.minX, y: 0, width: max(end - plot.minX, 0), height: size.height)))
                for run in Self.runs(points) {
                    // A reading with gaps on both sides still shows, as a dot.
                    guard run.count > 1 else {
                        context.fill(
                            Path(ellipseIn: CGRect(origin: run[0], size: .zero).insetBy(dx: -2, dy: -2)),
                            with: .color(series.color))
                        continue
                    }
                    let line = Self.curve(run)
                    var area = line
                    area.addLine(to: CGPoint(x: run[run.count - 1].x, y: plot.maxY))
                    area.addLine(to: CGPoint(x: run[0].x, y: plot.maxY))
                    area.closeSubpath()
                    // Strongest under the line's highest point and gone at the bottom, so the chart has no edge there.
                    let top = run.lazy.map(\.y).min() ?? plot.minY
                    context.fill(
                        area,
                        with: .linearGradient(
                            Gradient(colors: [
                                series.color.opacity(WholeOpacity.wash * reveal), series.color.opacity(0),
                            ]),
                            startPoint: CGPoint(x: 0, y: min(top, plot.maxY - TrendStyle.washHeight)),
                            endPoint: CGPoint(x: 0, y: plot.maxY)))
                    context.stroke(
                        line, with: .color(series.color),
                        style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))
                }
            }
            // The crosshair sits on the reading it snapped to, so its line and dot share an x.
            guard let snapped else { return }
            let x = x(snapped, domain: domain, in: plot)
            // On the crosshair: the other chart's value of the same tick may be recorded a few ms off.
            let y = reading.map { point(time: $0.time, value: $0.value, scale: scale, domain: domain, in: plot).y }
            // A hairline across the chart, muted, with a gap around the dot so it never touches it.
            var line = Path()
            if let y {
                line.move(to: CGPoint(x: x, y: 0))
                line.addLine(to: CGPoint(x: x, y: max(y - TrendStyle.crosshairGap, 0)))
                line.move(to: CGPoint(x: x, y: min(y + TrendStyle.crosshairGap, size.height)))
                line.addLine(to: CGPoint(x: x, y: size.height))
            } else {
                line.move(to: CGPoint(x: x, y: 0))
                line.addLine(to: CGPoint(x: x, y: size.height))
            }
            context.stroke(line, with: .color(TrendStyle.crosshair), lineWidth: 1)
            if let y {
                // The reading: a dot in the line's color.
                let dot = TrendStyle.crosshairDot
                context.fill(
                    Path(ellipseIn: CGRect(x: x - dot, y: y - dot, width: 2 * dot, height: 2 * dot)),
                    with: .color(series.color))
            }
        }
        .overlay {
            // For the first two reads, failed ones included: a sensor that can't be read then leaves the chart blank,
            // and its header says `—`.
            // A transient state, secondary, in Rounded caption: it stands in for the chart.
            if series.history.count < 2 {
                Text("Collecting…").font(WholeType.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func x(_ time: ContinuousClock.Instant, domain: ClosedRange<ContinuousClock.Instant>, in plot: CGRect)
        -> CGFloat
    {
        plot.minX + plot.width * CGFloat((time - domain.lowerBound) / (domain.upperBound - domain.lowerBound))
    }

    private func point(
        time: ContinuousClock.Instant, value: Double, scale: ClosedRange<Double>,
        domain: ClosedRange<ContinuousClock.Instant>, in plot: CGRect
    ) -> CGPoint {
        let share = (value - scale.lowerBound) / max(scale.upperBound - scale.lowerBound, .ulpOfOne)
        return CGPoint(
            x: x(time, domain: domain, in: plot), y: plot.maxY - plot.height * CGFloat(min(max(share, 0), 1)))
    }

    /// A smooth line through every reading, never above or below the two it's between (`ChartCurve`).
    private static func curve(_ points: [CGPoint]) -> Path {
        let slopes = ChartCurve.slopes(points)
        return Path { path in
            path.move(to: points[0])
            for index in points.indices.dropFirst() {
                let (a, b) = (points[index - 1], points[index])
                let third = (b.x - a.x) / 3
                path.addCurve(
                    to: b, control1: CGPoint(x: a.x + third, y: a.y + third * slopes[index - 1]),
                    control2: CGPoint(x: b.x - third, y: b.y - third * slopes[index]))
            }
        }
    }

    /// The unbroken stretches between gaps. Never an empty one, whatever the gaps: none for an empty or all-missing
    /// history, and none after a trailing gap.
    private static func runs(_ points: [CGPoint?]) -> [[CGPoint]] {
        var runs: [[CGPoint]] = []
        var run: [CGPoint] = []
        for point in points {
            if let point {
                run.append(point)
            } else if !run.isEmpty {
                runs.append(run)
                run = []
            }
        }
        if !run.isEmpty { runs.append(run) }
        return runs
    }
}

/// The charts' shared time axis, fixed: the span on the left (`3 min ago`) and `now` on the right, whatever history
/// there is. While hovering, the age of the reading under the crosshair shows between them, unless it's `now` too.
private struct TimeAxis: View {
    /// How long ago the reading under the crosshair was recorded, counted from the moment it's drawn.
    let hover: Duration?

    var body: some View {
        HStack {
            Self.label(TrendStyle.span)
            Spacer()
            Self.label(.zero)
        }
        .overlay {
            if let hover, hover >= .seconds(1) { Self.label(hover).foregroundStyle(.primary) }
        }
        .foregroundStyle(.secondary)
    }

    /// `3 min ago`, `now`: one line of metadata, all mono.
    private static func label(_ duration: Duration) -> Text {
        Text(mono: MonitorFormat.ago(duration), WholeType.Mono.micro)
    }
}

/// The CPU's cores, one block each in the kernel's order, filled from the bottom to its load: blue, or the warning
/// orange when a core is saturated (`MonitorGauge.isSaturated`). The header names the busiest core's load, which the CPU total
/// (an average) hides: one pegged thread.
private struct CoresRow: View, Animatable {
    let loads: [Double]?
    /// How far the cores have risen to their loads as the trend builds in: 0 to 1.
    var reveal: Double = 1

    var animatableData: Double {
        get { reveal }
        set { reveal = newValue }
    }

    private static let count = ProcessInfo.processInfo.processorCount

    var body: some View {
        VStack(alignment: .leading, spacing: WholeMetrics.chartGap) {
            RowHeader(title: "Cores", stats: [.init("busiest", MonitorFormat.percent(loads?.max()))])
            HStack(spacing: TrendStyle.coreGap) {
                ForEach(0..<max(loads?.count ?? Self.count, 1), id: \.self) { index in
                    core(loads.flatMap { index < $0.count ? $0[index] : nil })
                }
            }
            .frame(height: TrendStyle.coreHeight)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Cores")
        .accessibilityValue(loads.map { $0.map { MonitorFormat.percent($0) }.joined(separator: ", ") } ?? "Unknown")
    }

    /// An icon's tile (`IconTile`), with the load standing in it inside the same rim. An idle core keeps a flat sliver; one
    /// not read yet, an empty tile.
    private func core(_ reading: Double?) -> some View {
        let load = reading ?? 0
        let shape = RoundedRectangle(cornerRadius: TrendStyle.coreRadius, style: .continuous)
        let room = TrendStyle.coreHeight - 2 * TrendStyle.coreRim
        let level = max(room * min(max(load, 0), 1) * min(max(reveal, 0), 1), TrendStyle.coreIdle)
        return shape.fill(WholeFill.selected)
            .overlay(alignment: .bottom) {
                UnevenRoundedRectangle(
                    topLeadingRadius: TrendStyle.coreLevel,
                    bottomLeadingRadius: TrendStyle.coreRadius - TrendStyle.coreRim,
                    bottomTrailingRadius: TrendStyle.coreRadius - TrendStyle.coreRim,
                    topTrailingRadius: TrendStyle.coreLevel, style: .continuous
                )
                .fill(MonitorGauge.isSaturated(load) ? WholeColors.warning : WholeColors.load)
                .frame(height: level)
                .padding(TrendStyle.coreRim)
                .opacity(reading == nil ? 0 : 1)
            }
            .overlay { shape.strokeBorder(WholeColors.hairline, lineWidth: WholeMetrics.hairlineWidth) }
    }
}

/// What fills the memory, as a bar of capsules like the disk's, in shades of the load blue from full to faint: app
/// memory, wired, compressed, cached files, then the free rest as track. Which is which, and how much, is the part's tip
/// under the pointer, as on the disk's bar: no legend.
private struct MemoryRow: View, Animatable {
    let memory: MemoryUsage?
    /// How far the parts have filled in from the left as the trend builds in: 0 to 1.
    var reveal: Double = 1

    @State private var hovered: Int? = PartTip.debugHover
    @State private var barWidth: CGFloat = 0

    var animatableData: Double {
        get { reveal }
        set { reveal = newValue }
    }

    private static let segments = MonitorGauge.diskSegments

    private struct Part {
        let name: String
        let bytes: UInt64
        let color: Color
        /// Under the pointer: the faint shades would look like a stronger one muted.
        let lit: Color
        let range: Range<Int>
    }

    var body: some View {
        let parts = parts
        let part = hovered.flatMap { parts.indices.contains($0) ? parts[$0] : nil }
        VStack(alignment: .leading, spacing: WholeMetrics.chartGap) {
            RowHeader(
                title: "Memory",
                stats: [
                    .init(
                        "pressure", memory?.pressure?.rawValue ?? MonitorFormat.missing,
                        color: WholeColors.levelText(MonitorLevel(memory?.pressure)))
                ])
            HighlightBar(colors: colors(parts), highlight: part?.range, tint: part?.lit ?? WholeColors.load)
                .frame(height: DiskSection.barHeight)
                .overlay(alignment: .bottomLeading) {
                    ZStack(alignment: .bottomLeading) {
                        if let part {
                            PartTip(
                                tip: BarTip(
                                    color: part.lit, name: part.name, value: MonitorFormat.memory(part.bytes)),
                                range: part.range, count: Self.segments, barWidth: barWidth,
                                barHeight: DiskSection.barHeight
                            )
                            .transition(.opacity)
                        }
                    }
                    .wholeAnimation(WholeMotion.tip, value: part == nil)
                }
                .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { barWidth = $0 }
                .pointerMoves { phase in
                    var index: Int?
                    if case .active(let point) = phase,
                        let segment = MonitorGauge.segment(
                            at: point.x, width: barWidth, count: Self.segments, gap: SegmentBar.gap)
                    {
                        index = parts.firstIndex { $0.range.contains(segment) }
                    }
                    if index != hovered { hovered = index }
                }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(parts.map { "\($0.name) \(MonitorFormat.memory($0.bytes))" }.joined(separator: ", "))
    }

    private var parts: [Part] {
        guard let memory else { return [] }
        let filled = [memory.appBytes, memory.wiredBytes, memory.compressedBytes, memory.cachedBytes]
        let bytes = filled + [memory.totalBytes - min(filled.reduce(0, +), memory.totalBytes)]
        let ranges = MonitorGauge.ranges(MonitorGauge.parts(bytes, segments: Self.segments, atLeastOne: true))
        let names = ["App", "Wired", "Compressed", "Cached", "Free"]
        let colors = TrendStyle.shades + [WholeColors.track]
        return names.indices.map {
            Part(
                name: names[$0], bytes: bytes[$0], color: colors[$0],
                lit: $0 < filled.count ? WholeColors.load : WholeColors.track, range: ranges[$0])
        }
    }

    private func colors(_ parts: [Part]) -> [Color] {
        let shown = Int((Double(Self.segments) * min(max(reveal, 0), 1)).rounded())
        let colors = parts.flatMap { Array(repeating: $0.color, count: $0.range.count) }
        return (0..<Self.segments).map { $0 < min(shown, colors.count) ? colors[$0] : WholeColors.track }
    }
}

/// The trend's shapes and shades, so the charts, the cores and the memory read as one family.
private enum TrendStyle {
    /// The crosshair's line (`WholeColors.crosshair`).
    static let crosshair = WholeColors.crosshair
    /// The reading's dot (radius), and the line's gap around it, so the line stops short of the dot.
    static let crosshairDot: CGFloat = 3
    static let crosshairGap: CGFloat = 8
    /// The load blue from full to faint, for the parts of one whole (the memory, in the order `MemoryRow` lists them).
    static let shades = WholeColors.shades

    /// The time axis's span, ending now: the whole history a trend keeps (three minutes).
    static let span = MonitorState.trendWindow

    static let chartHeight: CGFloat = 40
    /// The least a wash fades over, for a line near the bottom.
    static let washHeight: CGFloat = 10

    /// A core's tile, the same shape as an icon's (`IconTile`): its height, its rim around the load, its corners and the
    /// load's top ones, and the sliver an idle core keeps.
    static let coreHeight: CGFloat = 28
    static let coreGap: CGFloat = 4
    static let coreRim: CGFloat = 2
    static let coreRadius: CGFloat = 7
    static let coreLevel: CGFloat = 1.5
    static let coreIdle: CGFloat = 1.5
}
