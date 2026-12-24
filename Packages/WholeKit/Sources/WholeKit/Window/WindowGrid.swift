import CoreGraphics

/// The window's grid (docs/design/README.md, "Window grid"): from a page's width, the column its title, its content and
/// the window's bar share. Every page has the same one, so its title and bar stay aligned from page to page.
public struct WindowGrid: Sendable, Equatable {
    /// Keep the top-left corner when possible, including on displays with negative origins.
    public static func fittedFrame(_ frame: CGRect, preferred: CGSize, visible: CGRect) -> CGRect {
        guard visible.width.isFinite, visible.height.isFinite, visible.width > 0, visible.height > 0,
            preferred.width.isFinite, preferred.height.isFinite
        else { return frame }
        let width = max(min(preferred.width, visible.width), 0)
        let height = max(min(preferred.height, visible.height), 0)
        let x = min(max(frame.minX, visible.minX), visible.maxX - width)
        let y = min(max(frame.maxY - height, visible.minY), visible.maxY - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    public static let maxColumn: CGFloat = 720
    public static let margin: CGFloat = 28
    /// The detail column beside a list: wide enough for `Reclaimable` and a size.
    public static let detailWidth: CGFloat = 260
    /// Between a list and the detail beside it.
    public static let gutter: CGFloat = 20

    /// From the page's leading and trailing edges to its column.
    public let side: CGFloat
    /// The column's width.
    public let column: CGFloat

    /// The grid for a page `width` points wide.
    public init(width: CGFloat) {
        let width = max(width.isFinite ? width : 0, 0)
        let available = max(width - 2 * Self.margin, 0)
        column = min(available, Self.maxColumn)
        side = (width - column) / 2
    }
}
