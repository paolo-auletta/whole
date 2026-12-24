import Foundation
import Testing
import WholeKit

struct MenuBarActivityLayoutTests {
    private let symbol = MenuBarActivityLayout.Item(id: .symbol(.disk, 0), content: "internaldrive", width: 16)
    private let value = MenuBarActivityLayout.Item(id: .value(.disk), content: "42%", width: 28)

    private func layout(
        _ position: MenuBarActivitySettings.Position, chips: [[MenuBarActivityLayout.Item]]
    ) -> MenuBarActivityLayout {
        .init(ringWidth: 22, chips: chips, position: position, ringGap: 6, chipGap: 8, partGap: 4)
    }

    @Test func movingSidesKeepsWidthAndIdentity() {
        let start = layout(.right, chips: [[symbol, value]])
        let end = layout(.left, chips: [[symbol, value]])
        let midpoint = start.interpolated(to: end, progress: 0.5)
        #expect(start.elements.map(\.id) == end.elements.map(\.id))
        #expect(midpoint.elements.map(\.item) == start.elements.map(\.item))
        #expect(midpoint.elements.map(\.width) == start.elements.map(\.width))
        #expect(midpoint.ring.opacity == 1)
        #expect(midpoint.elements[1].opacity < 0.4)
        for part in midpoint.elements.dropFirst() {
            for span in part.visibleRanges where !span.isEmpty {
                #expect(
                    part.x + span.upperBound <= midpoint.ring.x
                        || part.x + span.lowerBound >= midpoint.ring.x + midpoint.ring.width)
            }
        }
        #expect(midpoint.width == start.width && midpoint.width == end.width)
        #expect(midpoint.ring.x == (start.ring.x + end.ring.x) / 2)

    }

    @Test func iconAndHiddenCollapseWithoutDuplicatingElements() {
        let start = layout(.right, chips: [[symbol, value]])
        let icon = layout(.right, chips: [[symbol, .init(id: value.id, content: "", width: 0)]])
        let hidden = layout(.hidden, chips: [[symbol, value]])
        #expect(icon.elements.last?.width == 0)
        #expect(hidden.elements.dropFirst().allSatisfy { $0.x == hidden.ring.x && $0.width == 0 })
        let frame = start.interpolated(to: icon, progress: 0.5)
        #expect(frame.elements.last?.item == value)
        #expect(frame.elements.last?.width == 14)
        #expect(Set(frame.elements.map(\.id)).count == frame.elements.count)
    }

    @Test func clippedGlyphsStayFaintAndClearTheRing() {
        let both = layout(.right, chips: [[symbol, value]])
        let icon = layout(.right, chips: [[symbol, .init(id: value.id, content: "", width: 0)]])
        let text = layout(.right, chips: [[.init(id: symbol.id, content: "", width: 0), value]])
        let hidden = layout(.hidden, chips: [[symbol, value]])
        let left = layout(.left, chips: [[symbol, value]])
        for (start, end) in [
            (both, icon), (both, text), (both, hidden), (hidden, both), (left, hidden), (hidden, left),
        ] {
            for step in 0...100 {
                let frame = start.interpolated(to: end, progress: CGFloat(step) / 100)
                for element in frame.elements where element.id != .ring && element.visibleWidth > 0 {
                    if element.visibleWidth + 0.001 < element.item.width * element.scale {
                        #expect(element.drawingOpacity <= 0.2)
                    }
                    if (start.position == .hidden || end.position == .hidden)
                        && (start.position == .left || end.position == .left)
                    {
                        // Sliding behind the ring from its left: nothing shows past the ring's left edge.
                        #expect(element.x + element.width - element.clipEnd <= frame.ring.x + 0.001)
                    } else if start.position == .hidden || end.position == .hidden {
                        #expect(element.x + element.clipStart >= frame.ring.x + frame.ring.width - 0.001)
                    }
                }
            }
        }
    }

    @Test func newChipRevealsSymbolAheadOfItsValue() {
        let start = layout(.right, chips: [])
        let end = layout(.right, chips: [[symbol, value]])
        let frame = start.interpolated(to: end, progress: 0.5)
        #expect(frame.elements[1].width / symbol.width > frame.elements[2].width / value.width)
        #expect(frame.elements[1].scale > 0.8 && frame.elements[1].scale < 1)
        #expect(start.interpolated(to: end, progress: 1) == end)
        let curve = (0...30).map { MenuBarActivityLayout.spring(CGFloat($0) / 30) }
        #expect(curve == curve.sorted())
        #expect(curve.first == 0 && curve.last == 1)
    }
}
