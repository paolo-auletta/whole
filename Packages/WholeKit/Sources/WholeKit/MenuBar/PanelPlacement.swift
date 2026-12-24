import CoreGraphics

/// Where a status item's panel goes: dropped down the way the system's menu bar extras are (Control Center's Focus,
/// Battery, Wi-Fi), its top 1 pt under the menu bar. Sideways, the panel's content lines up with the item's icon, as
/// Wi-Fi's menu does: the panel reaches past the item's left edge by `overhang` (the content's inset minus the icon's
/// distance from the item's edge), so the content's left edge is on the icon's. When that would run off the screen's
/// right edge, it slides left only as far as it must to stay on screen, as a status item's menu does: it never flips to
/// the item's other side, so an item a few points further right (more or fewer items beside it in the bar) moves it a
/// few points, not across the icon. With no overhang, the panel's edge is on the item's.
///
/// An open panel doesn't slide sideways: it's placed as it opens and then keeps its left edge, so the item changing
/// width (a live activity appearing or ending) or the items beside it moving never move the panel's controls from
/// under the pointer. Only staying on screen can move it. The next opening lines it up with the icon again.
///
/// AppKit coordinates: the origin is the bottom-left corner and y grows upwards.
public enum PanelPlacement {
    /// Between the menu bar's bottom edge and the panel's top edge.
    public static let gap: CGFloat = 1
    /// The closest the panel comes to the screen's left or right edge.
    public static let screenMargin: CGFloat = 8

    /// The panel's origin. Its top depends only on the item and the screen, so a panel that grows or shrinks keeps its
    /// top edge.
    /// - Parameters:
    ///   - size: The panel's size.
    ///   - item: The status item's window frame.
    ///   - screen: The frame of the item's screen.
    ///   - visible: That screen's visible frame, which the panel stays inside sideways.
    ///   - overhang: How far the panel reaches past the item's left edge, to line its content up with the icon.
    ///   - current: The open panel's left edge, kept (on screen) instead of lining the panel up with the item.
    public static func origin(
        for size: CGSize, item: CGRect, screen: CGRect, visible: CGRect, overhang: CGFloat = 0,
        keeping current: CGFloat? = nil
    ) -> CGPoint {
        let x = max(
            min(current ?? item.minX - overhang, visible.maxX - screenMargin - size.width), visible.minX + screenMargin)
        return CGPoint(x: x, y: menuBarBottom(item: item, screen: screen, visible: visible) - gap - size.height)
    }

    /// The menu bar's bottom edge: the top of the visible frame, which leaves the bar out. With the bar hidden
    /// (automatically, or in a full-screen space) the visible frame reaches the screen's top, so it's found from the
    /// item instead: the item's window is centered on the bar and taller than it (4 pt over each edge on macOS 26 and
    /// 27, so its own bottom edge is too low), and the bar hangs from the screen's top, so its bottom is as far below
    /// the item's middle as the screen's top is above it.
    static func menuBarBottom(item: CGRect, screen: CGRect, visible: CGRect) -> CGFloat {
        if visible.maxY < screen.maxY { return visible.maxY }
        return item.midY - (screen.maxY - item.midY)
    }
}
