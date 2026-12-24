import AppKit

/// Whole's mark in the menu bar: a ring seen from above at an angle, a hole. An outer ellipse with a smaller one cut
/// out lower down, so the far rim reads as a thick band and the near rim as a thin edge. Drawn in code as a template
/// image, so it's sharp at any scale and takes the menu bar's color (light, dark, highlighted) like the system's own
/// icons.
enum MenuBarIcon {
    /// The image's size: the menu bar's 18 pt icon height, as wide as the ring.
    static let size = NSSize(width: 22, height: 18)
    /// The outer ellipse, centred in the image: about twice as wide as tall, like the ring seen at an angle.
    static let outer = CGSize(width: 21, height: 10)
    /// The hole, as fractions of the outer ellipse: a little narrower and about half as tall, its centre moved down by
    /// `holeDrop` of the outer height, so the far rim is a band about 0.4 of the height and the near rim a thin edge of about 1 pt.
    static let hole = CGSize(width: 0.86, height: 0.48)
    static let holeDrop: CGFloat = 0.15

    static let image = draw()

    private static func draw() -> NSImage {
        let image = NSImage(size: size, flipped: false) { bounds in
            let outerRect = CGRect(
                x: bounds.midX - outer.width / 2, y: bounds.midY - outer.height / 2, width: outer.width,
                height: outer.height)
            let holeSize = CGSize(width: outer.width * hole.width, height: outer.height * hole.height)
            // y grows upwards: the near rim is the bottom one.
            let holeRect = CGRect(
                x: bounds.midX - holeSize.width / 2, y: bounds.midY - holeSize.height / 2 - outer.height * holeDrop,
                width: holeSize.width, height: holeSize.height)
            let path = NSBezierPath(ovalIn: outerRect)
            path.append(NSBezierPath(ovalIn: holeRect))
            path.windingRule = .evenOdd
            NSColor.black.setFill()
            path.fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Whole"
        return image
    }
}
