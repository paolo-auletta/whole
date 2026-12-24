// Rejected #94 prototype, retained only to reproduce its continuous AppKit replicant redraw cost.
import AppKit

/// Metrics for native menu bar content, deliberately independent of the window's Rounded type scale.
enum OverlayMenuBarMetrics {
    static let ringGap: CGFloat = 6
    static let chipGap: CGFloat = 8
    static let symbolGap: CGFloat = 4
    static let font = NSFont.monospacedDigitSystemFont(
        ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .regular)
    static let symbolSize: CGFloat = 16
}

/// A non-interactive AppKit overlay inside the real status button. It exists only during activities or their exit.
/// The button continues to own mouse-down and AppKit's selected pill. No hosting view, tracking area or clock.
final class MenuBarActivities: NSView {
    var onWidth: (CGFloat) -> Void = { _ in }
    private var views: [MenuBarActivity.Kind: NSView] = [:]
    private var revision = 0
    private(set) var isAnimating = false
    var ringLeading: CGFloat { ringRect.minX + (ringRect.width - MenuBarIcon.outer.width) / 2 }
    private let ring: NSImageView
    private let ringRect: NSRect
    private let restWidth: CGFloat
    private var shown: [MenuBarActivity.Chip] = []
    private var values: [MenuBarActivity.Kind: String] = [:]

    init(frame: NSRect, ringRect: NSRect) {
        self.ringRect = ringRect
        restWidth = frame.width
        ring = NSImageView(frame: ringRect)
        super.init(frame: frame)
        ring.image = MenuBarIcon.image
        ring.contentTintColor = .labelColor
        addSubview(ring)
        clipsToBounds = true
        setAccessibilityHidden(true)
    }

    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        onWidth(newSize.width)
    }

    /// Measures with the same AppKit labels used to draw. Value changes switch at once; membership fades and grows.
    func show(_ chips: [MenuBarActivity.Chip], completion: @escaping @MainActor () -> Void) {
        guard chips != shown else { return }
        let membershipChanged = chips.map(\.kind) != shown.map(\.kind)
        shown = chips
        revision += 1
        let current = revision
        var x = ringRect.maxX + OverlayMenuBarMetrics.ringGap
        var targets: [(NSView, NSRect)] = []
        for chip in chips {
            let view = views[chip.kind] ?? NSView()
            let fresh = views[chip.kind] == nil
            if values[chip.kind] != chip.text {
                if let text = view.subviews.last as? NSTextField {
                    text.stringValue = chip.text
                    text.sizeToFit()
                    text.frame.origin.y = (bounds.height - text.frame.height) / 2
                } else {
                    let symbol = NSImageView(
                        frame: NSRect(x: 0, y: 0, width: OverlayMenuBarMetrics.symbolSize, height: bounds.height))
                    symbol.image = NSImage(systemSymbolName: chip.symbol, accessibilityDescription: nil)?
                        .withSymbolConfiguration(.init(pointSize: OverlayMenuBarMetrics.font.pointSize, weight: .regular))
                    symbol.contentTintColor = .labelColor
                    let text = NSTextField(labelWithString: chip.text)
                    text.font = OverlayMenuBarMetrics.font
                    text.textColor = .labelColor
                    text.sizeToFit()
                    text.frame.origin = NSPoint(
                        x: OverlayMenuBarMetrics.symbolSize + OverlayMenuBarMetrics.symbolGap,
                        y: (bounds.height - text.frame.height) / 2)
                    view.addSubview(symbol)
                    view.addSubview(text)
                }
                values[chip.kind] = chip.text
            }
            let target = NSRect(x: x, y: 0, width: view.subviews.last?.frame.maxX ?? 0, height: bounds.height)
            if fresh {
                view.frame = target
                view.alphaValue = membershipChanged && !ReduceMotion.isOn ? 0 : 1
                addSubview(view)
                views[chip.kind] = view
            }
            targets.append((view, target))
            x = target.maxX + OverlayMenuBarMetrics.chipGap
        }
        let removed = views.filter { kind, _ in !chips.contains { $0.kind == kind } }
        let width = chips.isEmpty ? restWidth : x - OverlayMenuBarMetrics.chipGap + ringRect.minX
        let changes = {
            self.animator().frame = NSRect(
                origin: self.frame.origin, size: NSSize(width: width, height: self.bounds.height))
            for (view, frame) in targets {
                view.animator().frame = frame
                view.animator().alphaValue = 1
            }
            for view in removed.values { view.animator().alphaValue = 0 }
        }
        let finish: @MainActor () -> Void = { [weak self] in
            guard let self, self.revision == current else { return }
            self.isAnimating = false
            for (kind, view) in removed {
                view.removeFromSuperview()
                self.views[kind] = nil
                self.values[kind] = nil
            }
            completion()
        }
        if membershipChanged {
            isAnimating = !ReduceMotion.isOn
            ReduceMotion.run(WholeMotion.menuBarActivity, timing: .easeInEaseOut, changes: changes, completion: finish)
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                changes()
            }
            finish()
        }
    }

    static func fittingWidth(_ chips: [MenuBarActivity.Chip]) -> CGFloat {
        MenuBarIcon.size.width
            + chips.reduce(0) { result, chip in
                result + OverlayMenuBarMetrics.chipGap + OverlayMenuBarMetrics.symbolSize + OverlayMenuBarMetrics.symbolGap
                    + ceil((chip.text as NSString).size(withAttributes: [.font: OverlayMenuBarMetrics.font]).width)
            }
    }
}

#if DEBUG
    /// Pinned presentations shared by screenshots and the Gallery. They never start a scan, test or assertion.
    enum MenuBarActivityDebug {
        static let states = [
            "idle", "disk", "starting", "download", "speed", "awake", "short", "forever", "done", "all",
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
            case "done": MenuBarActivity.Kind.allCases.map { .init(kind: $0, text: "Done") }
            case "all": chips("disk") + chips("speed") + chips("awake")
            default: []
            }
        }
    }
#endif
