import CoreGraphics

/// The insets that make a button with round ends look even, whatever it holds (docs/design/README.md, "Pill insets").
///
/// - **Text at an end** gets the padding and half of what the curve cuts off it: a round corner of radius `r` takes
///   `r² (1 − π/4)` from its square, which over the corner's height is the width to give back.
/// - **An icon at an end** is a hair closer than text would be: taller, it has less air over and under it, so at the same
///   distance it looks pushed in. Much closer, and the button looks off center.
/// - **Between an icon and text** there's what's over and under the icon, and never so much that they come apart.
///
/// After Diego Haz's "You have been styling pill buttons wrong" (2026).
public struct PillInsets: Sendable, Equatable {
    /// What's at an end of the button.
    public enum End: Sendable, Equatable {
        case text
        /// An icon this wide and tall, which it fills.
        case icon(CGFloat)
        /// Something with an inset of its own.
        case flush
    }

    public let height: CGFloat
    public let radius: CGFloat
    /// From text to a straight side.
    public let padding: CGFloat

    /// The space a line of text already has before its first letter.
    private static let bearing: CGFloat = 1
    /// How much closer to the end an icon is than text.
    private static let closer: CGFloat = 2
    private static let widestGap: CGFloat = 9

    /// A `radius` past half the height is a capsule's.
    public init(height: CGFloat, radius: CGFloat, padding: CGFloat) {
        self.height = height
        self.radius = min(max(radius, 0), height / 2)
        self.padding = padding
    }

    public func inset(_ end: End) -> CGFloat {
        switch end {
        case .text: padding + curve / 2
        case .icon(let side): max(inset(.text) - Self.closer, (height - side) / 2, 0)
        case .flush: 0
        }
    }

    /// Between an icon this wide and tall, and text.
    public func gap(beside side: CGFloat) -> CGFloat {
        min(max((height - side) / 2 - Self.bearing, 0), Self.widestGap)
    }

    /// How much a round corner takes off the top, and off the bottom, this far in from its side.
    public static func cut(at distance: CGFloat, radius: CGFloat) -> CGFloat {
        guard radius > 0, distance < radius else { return 0 }
        let across = radius - max(distance, 0)
        return radius - (radius * radius - across * across).squareRoot()
    }

    /// The width the round corners take from an end, spread over its height.
    private var curve: CGFloat { height > 0 ? radius * (1 - .pi / 4) * radius / (height / 2) : 0 }
}
