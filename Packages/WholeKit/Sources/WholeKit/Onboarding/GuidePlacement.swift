import CoreGraphics

/// Where the System Settings guide goes: a card over Settings' window, on the bottom of its content (the right-hand
/// pane, under the Full Disk Access list it points at), `inset` from its right and bottom edges.
/// When Settings is too small to hold it, it hangs under the window, its right edge on the window's, or above
/// the window if there's no room under it. Either way it stays on the screen's visible frame.
///
/// AppKit coordinates: the origin is the bottom-left corner of the primary screen and y grows upwards.
public enum GuidePlacement {
    /// Between the card and Settings' right and bottom edges, inside the window.
    public static let inset: CGFloat = 16
    /// Between the card and Settings' window, outside it.
    public static let gap: CGFloat = 8
    /// The closest the card comes to the visible frame's edges.
    public static let screenMargin: CGFloat = 8
    /// Inside, the card leaves at least this much of Settings' height above it, so the list stays usable.
    public static let minimumRoomAbove: CGFloat = 200

    /// The card's frame.
    /// - Parameters:
    ///   - size: The card's preferred size. Inside Settings it's narrowed to fit, down to `minimumWidth`.
    ///   - minimumWidth: The narrowest the card can be; a narrower fit puts it outside.
    ///   - settings: Settings' main window frame.
    ///   - visible: The visible frame of the screen Settings is on.
    public static func frame(
        size: CGSize, minimumWidth: CGFloat, settings: CGRect, visible: CGRect
    ) -> CGRect {
        let insideWidth = min(size.width, settings.width - 2 * inset)
        let fitsInside =
            insideWidth >= minimumWidth && settings.height >= size.height + inset + minimumRoomAbove
        var frame: CGRect
        if fitsInside {
            frame = CGRect(
                x: settings.maxX - inset - insideWidth, y: settings.minY + inset, width: insideWidth,
                height: size.height)
        } else {
            let under = settings.minY - gap - size.height
            let above = settings.maxY + gap
            let y =
                under >= visible.minY + screenMargin
                ? under : above + size.height <= visible.maxY - screenMargin ? above : under
            frame = CGRect(x: settings.maxX - size.width, y: y, width: size.width, height: size.height)
        }
        return keepOnScreen(frame, visible: visible)
    }

    /// `frame` moved (not resized, unless it's bigger than the screen) to lie within `visible`, `screenMargin` in.
    static func keepOnScreen(_ frame: CGRect, visible: CGRect) -> CGRect {
        var frame = frame
        frame.size.width = min(frame.width, visible.width - 2 * screenMargin)
        frame.size.height = min(frame.height, visible.height - 2 * screenMargin)
        frame.origin.x = min(max(frame.minX, visible.minX + screenMargin), visible.maxX - screenMargin - frame.width)
        frame.origin.y = min(max(frame.minY, visible.minY + screenMargin), visible.maxY - screenMargin - frame.height)
        return frame
    }

    /// A window server rect (origin at the primary screen's top-left, y down) in AppKit coordinates (origin at its
    /// bottom-left, y up).
    public static func appKitRect(fromWindowServer rect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryScreenHeight - rect.maxY, width: rect.width, height: rect.height)
    }
}

/// The tile's flight from the click on Allow to its place in the guide, so the eye follows it to System Settings
/// It rises out of the row as Settings opens, then arcs over to the guide. Pure: the app asks where
/// the tile is at each frame.
public enum GuideFlight {
    /// The lift out of the row, while Settings opens.
    public static let liftDuration: Double = 0.18
    /// How far it rises.
    public static let lift: CGFloat = 12
    /// The arc to the guide.
    public static let flightDuration: Double = 0.62
    /// A Settings window that hasn't shown by then gets no flight: the lifted tile fades out.
    public static let patience: Double = 4
    /// The highest the arc rises above its higher end, and its share of the distance below that.
    static let maximumArc: CGFloat = 160
    static let arcShare: CGFloat = 0.25

    /// One frame of the tile: its center, its scale, its blur radius and its opacity.
    public struct Frame: Sendable, Equatable {
        public var center: CGPoint
        public var scale: CGFloat
        public var blur: CGFloat
        public var opacity: CGFloat
        /// The guide's own opacity, which fades in over the second half of the arc.
        public var guideOpacity: CGFloat
    }

    /// The tile `elapsed` seconds into the lift, rising from `origin`.
    public static func lifting(from origin: CGPoint, elapsed: Double) -> Frame {
        let t = easeOut(progress(elapsed, over: liftDuration))
        return Frame(
            center: CGPoint(x: origin.x, y: origin.y + lift * t), scale: 0.7 + 0.1 * t, blur: 4 * (1 - t),
            opacity: t, guideOpacity: 0)
    }

    /// The tile `elapsed` seconds into the arc from the lifted `origin` to `target`, in AppKit coordinates.
    public static func flying(from origin: CGPoint, to target: CGPoint, elapsed: Double) -> Frame {
        let t = progress(elapsed, over: flightDuration)
        let e = easeInOut(t)
        let start = CGPoint(x: origin.x, y: origin.y + lift)
        let c = control(from: start, to: target)
        let u = 1 - e
        let center = CGPoint(
            x: u * u * start.x + 2 * u * e * c.x + e * e * target.x,
            y: u * u * start.y + 2 * u * e * c.y + e * e * target.y)
        return Frame(
            center: center, scale: 0.8 + 0.2 * e, blur: 6 * sin(.pi * e), opacity: 1,
            guideOpacity: easeOut(min(max((t - 0.45) / 0.55, 0), 1)))
    }

    public static func isFinished(flyingFor elapsed: Double) -> Bool { elapsed >= flightDuration }

    /// The arc's control point: midway across, above the higher end by a quarter of the distance, at most
    /// `maximumArc`.
    static func control(from start: CGPoint, to end: CGPoint) -> CGPoint {
        let distance = hypot(end.x - start.x, end.y - start.y)
        return CGPoint(x: (start.x + end.x) / 2, y: max(start.y, end.y) + min(maximumArc, distance * arcShare))
    }

    static func progress(_ elapsed: Double, over duration: Double) -> CGFloat {
        CGFloat(min(max(elapsed / duration, 0), 1))
    }

    static func easeOut(_ t: CGFloat) -> CGFloat { 1 - pow(1 - t, 3) }

    static func easeInOut(_ t: CGFloat) -> CGFloat {
        t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
    }
}
