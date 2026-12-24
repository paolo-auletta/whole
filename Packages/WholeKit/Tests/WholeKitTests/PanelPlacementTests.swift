import CoreGraphics
import Testing

@testable import WholeKit

/// A 2048 × 1152 screen with a 30 pt menu bar, and a status item window like macOS 27's: 38 pt tall, 4 pt over the
/// bar's top and bottom edges.
@Suite struct PanelPlacementTests {
    let screen = CGRect(x: 0, y: 0, width: 2048, height: 1152)
    let visible = CGRect(x: 0, y: 0, width: 2048, height: 1122)
    let size = CGSize(width: 340, height: 300)

    func item(x: CGFloat, width: CGFloat = 98) -> CGRect {
        CGRect(x: x, y: 1118, width: width, height: 38)
    }

    @Test func dropsDownFromTheItemsLeftEdgeJustUnderTheMenuBar() {
        let origin = PanelPlacement.origin(for: size, item: item(x: 1402), screen: screen, visible: visible)
        #expect(origin.x == 1402)
        // Top edge 1 pt under the bar (1122), not under the item's window, which reaches 4 pt lower.
        #expect(origin.y + size.height == 1121)
    }

    @Test func nearTheRightEdgeItSlidesOnlyAsFarAsItMust() {
        // Left-aligned it would end at 2050, past the screen: it slides back to 8 pt from the edge, not to the item's
        // other side.
        let origin = PanelPlacement.origin(for: size, item: item(x: 1710, width: 40), screen: screen, visible: visible)
        #expect(origin.x == CGFloat(2048 - 8 - 340))
    }

    @Test func aFewPointsOfItemMovementMoveItAFewPointsAtMost() {
        // More or fewer items beside it in the bar move the item a little. The panel never jumps across the icon.
        var previous: CGFloat?
        for x in stride(from: CGFloat(1600), through: 1760, by: 4) {
            let origin = PanelPlacement.origin(for: size, item: item(x: x, width: 40), screen: screen, visible: visible)
            if let previous { #expect(abs(origin.x - previous) <= 4) }
            previous = origin.x
        }
    }

    @Test func anOpenPanelKeepsItsLeftEdge() {
        // A live activity widens the item to the left, the ring moving with it, and later it narrows again: the
        // panel's controls stay under the pointer.
        let open = PanelPlacement.origin(
            for: size, item: item(x: 1402, width: 40), screen: screen, visible: visible, overhang: 14)
        let wider = PanelPlacement.origin(
            for: size, item: item(x: 1340, width: 40), screen: screen, visible: visible, overhang: 14,
            keeping: open.x)
        #expect(wider.x == open.x)
        #expect(wider.y == open.y)
        // A kept edge is still kept on screen.
        let narrow = CGRect(x: 0, y: 0, width: 1500, height: 1122)
        let clamped = PanelPlacement.origin(
            for: size, item: item(x: 1402, width: 40), screen: screen, visible: narrow, keeping: 1300)
        #expect(clamped.x == CGFloat(1500 - 8 - 340))
    }

    @Test func anOverhangLinesTheContentUpWithTheIcon() {
        // The content is inset 16 pt and the icon starts 7 pt into the item: the panel reaches 9 pt past the item.
        let left = PanelPlacement.origin(
            for: size, item: item(x: 1402), screen: screen, visible: visible, overhang: 9)
        #expect(left.x == 1393)
        // Near the right edge it slides back on screen, overhang or not.
        let right = PanelPlacement.origin(
            for: size, item: item(x: 1710, width: 40), screen: screen, visible: visible, overhang: 9)
        #expect(right.x == CGFloat(2048 - 8 - 340))
    }

    @Test func staysOnScreen() {
        // An item at the right edge: pushed back on.
        let right = PanelPlacement.origin(for: size, item: item(x: 2020, width: 40), screen: screen, visible: visible)
        #expect(right.x == CGFloat(2048 - 8 - 340))
        // On a narrow screen it slides only as far as it must.
        let narrow = CGRect(x: 0, y: 0, width: 400, height: 1122)
        let slid = PanelPlacement.origin(
            for: size, item: item(x: 100, width: 40), screen: CGRect(x: 0, y: 0, width: 400, height: 1152),
            visible: narrow)
        #expect(slid.x == CGFloat(400 - 8 - 340))
        // Wider than the room: the left edge wins.
        let tiny = CGRect(x: 0, y: 0, width: 300, height: 1122)
        let left = PanelPlacement.origin(
            for: size, item: item(x: 100, width: 40), screen: CGRect(x: 0, y: 0, width: 300, height: 1152),
            visible: tiny)
        #expect(left.x == 8)
    }

    @Test func keepsItsTopEdgeAsItGrows() {
        let short = PanelPlacement.origin(for: size, item: item(x: 1402), screen: screen, visible: visible)
        let tall = PanelPlacement.origin(
            for: CGSize(width: 340, height: 480), item: item(x: 1402), screen: screen, visible: visible)
        #expect(short.y + 300 == tall.y + 480)
        #expect(short.x == tall.x)
    }

    @Test func withTheMenuBarHiddenItFindsTheBarFromTheItem() {
        // An automatically hidden bar leaves the whole screen visible. The bar's bottom is still at 1122.
        let origin = PanelPlacement.origin(for: size, item: item(x: 1402), screen: screen, visible: screen)
        #expect(origin.y + size.height == 1121)
    }

    @Test func onASecondScreen() {
        // A screen to the left of the main one, lower down, with a 24 pt bar.
        let screen = CGRect(x: -1710, y: 100, width: 1710, height: 1000)
        let visible = CGRect(x: -1710, y: 100, width: 1710, height: 976)
        let item = CGRect(x: -400, y: 1072, width: 60, height: 32)
        let origin = PanelPlacement.origin(for: size, item: item, screen: screen, visible: visible)
        #expect(origin.x == -400)
        #expect(origin.y + size.height == 1075)
    }
}
