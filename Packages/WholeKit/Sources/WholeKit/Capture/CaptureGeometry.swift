import CoreGraphics

/// The geometry of a quick capture: the rectangle the user drags, the part of the display ScreenCaptureKit reads, and
/// where the toast goes. AppKit coordinates (origin at the bottom left of the main screen, y up) unless a function
/// says otherwise.
public enum CaptureGeometry {
    /// A drag smaller than this on either side is a click, and cancels: nothing that small holds readable text.
    public static let minimumSide: CGFloat = 4

    /// The rectangle between where the drag started and where the pointer is, kept on `screen` (the drag's screen: a
    /// drag past its edge stops there) and snapped out to whole points, so the capture's pixels line up.
    public static func selection(from start: CGPoint, to current: CGPoint, in screen: CGRect) -> CGRect {
        func clamp(_ point: CGPoint) -> CGPoint {
            CGPoint(x: min(max(point.x, screen.minX), screen.maxX), y: min(max(point.y, screen.minY), screen.maxY))
        }
        let (a, b) = (clamp(start), clamp(current))
        let minX = min(a.x, b.x).rounded(.down)
        let minY = min(a.y, b.y).rounded(.down)
        let maxX = max(a.x, b.x).rounded(.up)
        let maxY = max(a.y, b.y).rounded(.up)
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// Whether a selection is big enough to capture (`minimumSide` on both sides).
    public static func isCapturable(_ selection: CGRect) -> Bool {
        selection.width >= minimumSide && selection.height >= minimumSide
    }

    /// `selection` (global AppKit coordinates) in its display's own coordinates, as `SCStreamConfiguration.sourceRect`
    /// takes it: points from the display's top-left corner, y down.
    public static func sourceRect(of selection: CGRect, on screen: CGRect) -> CGRect {
        CGRect(
            x: selection.minX - screen.minX, y: screen.maxY - selection.maxY, width: selection.width,
            height: selection.height)
    }

    /// The capture's size in pixels for a display with `scale` pixels per point (2 on a Retina display).
    public static func pixelSize(of selection: CGRect, scale: CGFloat) -> (width: Int, height: Int) {
        (Int((selection.width * scale).rounded()), Int((selection.height * scale).rounded()))
    }
}

/// Where the capture's toast goes: centered on the capture's screen, `gap` under the menu bar, or under the notch
/// when the menu bar is hidden (a full-screen space, or the bar set to hide), so it never covers the camera housing.
public enum CaptureToastPlacement {
    /// Between the menu bar's (or the notch's) bottom edge and the toast's top.
    public static let gap: CGFloat = 8

    /// The toast's origin, for its `size`. `screen` and `visible` are the screen's frame and visible frame, and
    /// `safeTop` its top safe-area inset (the notch's height; 0 without one).
    public static func origin(for size: CGSize, screen: CGRect, visible: CGRect, safeTop: CGFloat) -> CGPoint {
        let top = min(visible.maxY, screen.maxY - safeTop)
        let x = (screen.midX - size.width / 2).rounded()
        return CGPoint(x: x, y: (top - gap - size.height).rounded())
    }
}
