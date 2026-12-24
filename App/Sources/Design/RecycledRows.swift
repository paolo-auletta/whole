import AppKit
import SwiftUI

/// A long list's rows inside a `ScrollView`, all as tall as the first. Only the rows on screen and a few around them
/// exist, and one that scrolls out of sight is given the next row's content instead of being made again: making a row,
/// with its gestures, menu and icon, is what a lazy stack spends every frame of a fast scroll on.
struct RecycledRows<Row: View>: View {
    let count: Int
    let scroller: RowScroller
    let row: (Int) -> Row
    /// New each time the parent makes this, so its changes reach every row, while a scroll only touches the rows it
    /// moves.
    private let version = UUID()

    @State private var window = Window(first: 0, size: 24)

    init(_ count: Int, scroller: RowScroller, @ViewBuilder row: @escaping (Int) -> Row) {
        self.count = count
        self.scroller = scroller
        self.row = row
    }

    /// The rows that exist.
    private nonisolated struct Window: Equatable {
        var first: Int
        var size: Int
        /// Ready above and below what's on screen.
        static var margin: Int { 8 }
    }

    private struct Slot: View, Equatable {
        let index: Int
        let version: UUID
        let row: (Int) -> Row
        nonisolated static func == (a: Self, b: Self) -> Bool { a.index == b.index && a.version == b.version }
        var body: some View { row(index) }
    }

    var body: some View {
        let first = max(min(window.first, count - window.size), 0)
        // In the order of their slots, so a row that's given another place keeps its own.
        let slots = min(window.size, count)
        RowStack(count: count, gap: WholeMetrics.rowGap) {
            ForEach(0..<slots, id: \.self) { slot in
                let index = first + (slot - first % slots + slots) % slots
                Slot(index: index, version: version, row: row).equatable()
                    .layoutValue(key: RowIndex.self, value: index)
                    .accessibilitySortPriority(Double(count - index))
                    // Slots are drawn in their own order, not the rows': an open tip goes over the rows around it.
                    .raisesOpenTip()
            }
        }
        .background(RowProbe(scroller: scroller, count: count))
        .onGeometryChange(for: Window.self) { [count, gap = WholeMetrics.rowGap, size = window.size] proxy in
            guard count > 0, let seen = proxy.bounds(of: .scrollView), proxy.size.height > 0 else {
                return Window(first: 0, size: size)
            }
            let pitch = (proxy.size.height + gap) / CGFloat(count)
            // Never fewer than there were, in steps, so a window being resized doesn't renumber the slots.
            let needed = Int(seen.height / pitch) + 2 + 2 * Window.margin
            return Window(
                first: max(Int(seen.minY / pitch) - Window.margin, 0), size: max(size, (needed + 7) / 8 * 8))
        } action: {
            window = $0
        }
    }
}

private nonisolated struct RowIndex: LayoutValueKey {
    static let defaultValue = 0
}

/// Every row at its own place, whichever of them there are.
private nonisolated struct RowStack: Layout {
    let count: Int
    let gap: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let first = subviews.first else { return CGSize(width: proposal.width ?? 0, height: 0) }
        let row = first.sizeThatFits(.init(width: proposal.width, height: nil))
        return CGSize(
            width: proposal.width ?? row.width,
            height: max(CGFloat(count) * (row.height + gap) - gap, 0))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard count > 0 else { return }
        let pitch = (bounds.height + gap) / CGFloat(count)
        for row in subviews {
            row.place(
                at: CGPoint(x: bounds.minX, y: bounds.minY + CGFloat(row[RowIndex.self]) * pitch),
                proposal: .init(width: bounds.width, height: pitch - gap))
        }
    }
}

/// Brings a row of `RecycledRows` into view, whether it exists yet or not, by no more than it takes.
final class RowScroller {
    fileprivate weak var view: NSView?
    fileprivate var count = 0

    func show(_ index: Int) {
        // Once the rows it's about are laid out.
        DispatchQueue.main.async { [self] in
            guard let view, index >= 0, index < count else { return }
            let pitch = (view.bounds.height + WholeMetrics.rowGap) / CGFloat(count)
            // With part of the next row, clear of where the list fades out.
            view.scrollToVisible(
                CGRect(x: 0, y: CGFloat(index) * pitch, width: 1, height: pitch - WholeMetrics.rowGap)
                    .insetBy(dx: 0, dy: WholeMetrics.barClearance - WholeMetrics.barFade))
        }
    }
}

private struct RowProbe: NSViewRepresentable {
    let scroller: RowScroller
    let count: Int

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {
        scroller.view = view
        scroller.count = count
    }

    final class Probe: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
