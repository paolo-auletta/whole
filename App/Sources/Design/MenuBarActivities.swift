import AppKit
import CoreText
import WholeKit

/// Metrics for native menu bar content, independent of the window's Rounded type scale.
enum MenuBarMetrics {
    static let ringGap: CGFloat = 6
    static let highlightInset: CGFloat = 6
    static let chipGap: CGFloat = 8
    static let symbolGap: CGFloat = 4
    static let compactFont = NSFont.monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
    static let font = NSFont.monospacedDigitSystemFont(
        ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .regular)
}

/// Draws the entire item as one template. AppKit applies the menu bar's tint to the alpha mask,
/// including when the item is pressed or replicated to an inactive display.
enum MenuBarActivityContent {
    struct Part {
        let chip: MenuBarActivity.Chip
        var width: CGFloat
        var opacity: CGFloat
        var compact = false
        var font: NSFont { compact ? MenuBarMetrics.compactFont : MenuBarMetrics.font }
    }

    private static func symbols(_ chip: MenuBarActivity.Chip, compact: Bool) -> [NSImage] {
        chip.symbols.compactMap { name in
            let scale: NSImage.SymbolScale = compact || name == "checkmark" ? .small : .medium
            return NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(
                    .init(
                        pointSize: compact ? MenuBarMetrics.compactFont.pointSize : MenuBarMetrics.font.pointSize,
                        weight: .regular, scale: scale))
        }
    }

    /// Until stopped, drawn as the Awake gauge draws it: the font's own `∞` is only as tall as a lowercase letter.
    /// One weight up, so its stroke matches the digits'.
    private static func infinity(_ chip: MenuBarActivity.Chip, compact: Bool) -> NSImage? {
        guard chip.text == "∞" else { return nil }
        let font = compact ? MenuBarMetrics.compactFont : MenuBarMetrics.font
        return NSImage(systemSymbolName: "infinity", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: font.pointSize, weight: .medium, scale: .medium))
    }

    private static func width(_ chip: MenuBarActivity.Chip, compact: Bool = false) -> CGFloat {
        let images = symbols(chip, compact: compact)
        let gaps = max(0, images.count + (chip.text.isEmpty ? 0 : 1) - 1)
        let text =
            infinity(chip, compact: compact)?.size.width
            ?? (chip.text as NSString).size(withAttributes: [
                .font: compact ? MenuBarMetrics.compactFont : MenuBarMetrics.font
            ]).width
        return ceil(
            images.reduce(0) { $0 + $1.size.width } + CGFloat(gaps) * MenuBarMetrics.symbolGap + text)
    }

    static func parts(_ chips: [MenuBarActivity.Chip]) -> [Part] {
        chips.map { Part(chip: $0, width: width($0), opacity: 1) }
    }

    /// Reserve ordinary speed and percentage digit changes without another system relayout.
    /// The sample only measures text. The template always draws the actual reading.
    static func statusParts(_ chips: [MenuBarActivity.Chip]) -> [Part] {
        // The three concurrent activities can push the entire item into macOS overflow.
        // Keep every reading and symbol, using the system small size for that wide layout.
        let compact =
            chips.count == MenuBarActivity.Kind.allCases.count
            && chips.allSatisfy { !$0.text.isEmpty }
        return parts(chips).map { part in
            var slot = part
            slot.compact = compact
            let chip = part.chip
            if compact {
                slot.width = width(chip, compact: true)
                return slot
            }
            let sample: String
            if chip.kind == .speed, chip.text.hasSuffix("Mbps") {
                sample = chip.text.contains("↑") ? "↓ 888 ↑ 888 Mbps" : "↓ 888 Mbps"
            } else if chip.kind == .disk, chip.text.hasSuffix("%") {
                sample = "88%"
            } else {
                return part
            }
            slot.width = max(part.width, width(.init(kind: chip.kind, text: sample, symbols: chip.symbols)))
            return slot
        }
    }

    private static func gap(nextToRing: Bool) -> CGFloat {
        nextToRing ? MenuBarMetrics.ringGap : MenuBarMetrics.chipGap
    }

    private static func occupiedWidth(_ parts: [Part], left: Bool) -> CGFloat {
        parts.enumerated().reduce(0) { width, entry in
            let (index, part) = entry
            return width + part.width + gap(nextToRing: index == (left ? parts.count - 1 : 0))
        }
    }

    static func ringOffset(_ parts: [Part], position: MenuBarActivitySettings.Position) -> CGFloat {
        position == .left ? ceil(occupiedWidth(parts, left: true)) : 0
    }

    static func image(
        _ parts: [Part], position: MenuBarActivitySettings.Position, includesRing: Bool = true, ringInset: CGFloat = 0,
        ringAlpha: CGFloat = 1, selection: CGFloat? = nil
    ) -> NSImage {
        guard selection != nil || !parts.isEmpty || ringAlpha < 1 else { return MenuBarIcon.image }
        let left = position == .left
        let contentWidth = occupiedWidth(parts, left: left)
        let chipWidth = ceil(contentWidth)
        let ringWidth = includesRing ? MenuBarIcon.size.width : 0
        let pad = selection != nil ? MenuBarMetrics.highlightInset : 0
        let size = NSSize(
            width: ringWidth + chipWidth + 2 * pad,
            height: selection != nil ? MenuBarPreview.barHeight : MenuBarIcon.size.height)
        let font = parts.first?.font ?? MenuBarMetrics.font
        let baseline = ((size.height - font.ascender - font.descender) / 2).rounded(.down)
        let image = NSImage(size: size, flipped: false) { _ in
            if includesRing {
                let origin = pad + (left ? max(0, chipWidth - ringInset) : 0)
                if let selection, selection > 0 {
                    // Grow only inside the space already allocated by the status bar. The
                    // ring stays covered in either direction, including mid-resize.
                    let amount = parts.first?.opacity ?? 0
                    let reveal = min(1, amount * 1.5)
                    let span = chipWidth * reveal * reveal * (3 - 2 * reveal)
                    let rect = NSRect(
                        x: origin - pad - (left ? span : 0), y: 0,
                        width: ringWidth + 2 * pad + span, height: size.height)
                    NSColor.black.withAlphaComponent(0.14 * ringAlpha * selection).setFill()
                    NSBezierPath(roundedRect: rect, xRadius: size.height / 2, yRadius: size.height / 2).fill()
                }
                MenuBarIcon.image.draw(
                    at: NSPoint(x: origin, y: (size.height - MenuBarIcon.size.height) / 2), from: .zero,
                    operation: .sourceOver,
                    fraction: ringAlpha)
            }
            var x = pad + (left ? chipWidth - contentWidth : ringWidth)
            for (index, part) in parts.enumerated() {
                let inset = gap(nextToRing: index == (left ? parts.count - 1 : 0))
                if !left { x += inset }
                let rect = NSRect(x: x, y: 0, width: part.width, height: size.height)
                NSGraphicsContext.saveGraphicsState()
                rect.clip()
                var label = part
                if let selection {
                    // Let the background lead on entry, and the text disappear first on exit.
                    let ink = max(0, part.opacity * 2 - 1)
                    label.opacity += (ink - part.opacity) * selection
                }
                draw(label, x: x, baseline: baseline)
                NSGraphicsContext.restoreGraphicsState()
                x += part.width
                if left { x += inset }
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func draw(_ part: Part, x: CGFloat, baseline: CGFloat) {
        var x = x
        for symbol in symbols(part.chip, compact: part.compact) {
            let origin = NSPoint(x: x, y: baseline - symbol.alignmentRect.minY)
            symbol.draw(at: origin, from: .zero, operation: .sourceOver, fraction: part.opacity)
            x += symbol.size.width + MenuBarMetrics.symbolGap
        }
        if let infinity = infinity(part.chip, compact: part.compact) {
            infinity.draw(
                at: NSPoint(x: x, y: baseline - infinity.alignmentRect.minY), from: .zero, operation: .sourceOver,
                fraction: part.opacity)
            return
        }
        let line = NSAttributedString(
            string: part.chip.text,
            attributes: [
                .font: part.font, .foregroundColor: NSColor.black.withAlphaComponent(part.opacity),
            ])
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.textPosition = CGPoint(x: x, y: baseline)
        CTLineDraw(CTLineCreateWithAttributedString(line), context)
    }
}

/// A finite main-run-loop transition for changes to the status item layout. The controller
/// phases the fades around the system resize, so it needs linear elapsed progress.
nonisolated final class MenuBarActivityAnimation: NSAnimation, @unchecked Sendable {
    private let onFrame: @MainActor (CGFloat) -> Void
    override var currentProgress: NSAnimation.Progress {
        didSet {
            let callback = onFrame
            let progress = CGFloat(currentProgress)
            MainActor.assumeIsolated { callback(progress) }
        }
    }

    init(duration: TimeInterval, onFrame: @escaping @MainActor (CGFloat) -> Void) {
        self.onFrame = onFrame
        super.init(duration: duration, animationCurve: .linear)
        animationBlockingMode = .nonblocking
        frameRate = 60
    }

    required init?(coder: NSCoder) { nil }
}

#if DEBUG
    /// Pinned presentations shared by screenshots and the Gallery. They never start a scan, test or assertion.
    enum MenuBarActivityDebug {
        static let states = [
            "idle", "disk", "starting", "download", "speed", "awake", "short", "forever", "mixed", "pair", "done",
            "all",
        ]
        static func chips(_ name: String) -> [MenuBarActivity.Chip] {
            switch name {
            case "disk": [.init(kind: .disk, text: "42%")]
            case "starting": [.init(kind: .speed, text: MenuBarActivity.rates(.starting))]
            case "download": [.init(kind: .speed, text: "↓ 233 Mbps")]
            case "speed": [.init(kind: .speed, text: "↓ 233 ↑ 41 Mbps")]
            case "awake": [.init(kind: .awake, text: "1h 24m")]
            case "short": [.init(kind: .awake, text: "<1m")]
            case "forever": [.init(kind: .awake, text: "∞")]
            case "mixed": chips("disk") + [.init(kind: .speed, text: "Done")]
            case "pair": [.init(kind: .disk, text: "Done"), .init(kind: .speed, text: "Done")]
            case "done": MenuBarActivity.Kind.allCases.map { .init(kind: $0, text: "Done") }
            case "all": chips("disk") + chips("speed") + chips("awake")
            default: []
            }
        }
    }
#endif
