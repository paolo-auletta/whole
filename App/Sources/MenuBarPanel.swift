import AppKit
import WholeKit

/// A borderless panel that drops down from a status item, like the system's menu bar extras: a rounded rectangle with
/// no arrow. Uses Liquid Glass in `.glass` and an opaque `windowBackgroundColor` surface with a 1 px `separatorColor`
/// hairline in `.classic`, swapping live when `WholeAppearance.shared.surfaceStyle` changes (`surfaceStyleDidChange`).
///
/// It is non-activating, so it becomes key without activating the app: Escape and its buttons work, and the frontmost
/// app keeps its menu bar.
final class MenuBarPanel: NSPanel {
    private static var cornerRadius: CGFloat { WholeAppearance.shared.corners.panel }

    /// Called on Escape.
    var onCancel: () -> Void = {}

    init(content: NSView) {
        // A layout pass: measured once, rounded up like every later resize, so the first one isn't a sub-point jump.
        let fitting = content.fittingSize
        let size = NSSize(width: ceil(fitting.width), height: ceil(fitting.height))
        super.init(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false

        contentView = Self.clippedGlass(content: content, size: size, cornerRadius: Self.cornerRadius)
    }

    /// `content` on the active surface (`NSGlassEffectView` in Liquid Glass, opaque `windowBackgroundColor` with a
    /// 1 px `separatorColor` border in Classic), in a container clipped to `cornerRadius`, for a borderless window's
    /// content view. With the glass as the content view, the window server took the whole rectangle as opaque and drew
    /// the shadow around it: a dark rectangular outline with square corners behind the rounded glass. Clipped, the
    /// window's pixels are rounded and so is the shadow. The System Settings guide's card and capture toast use it too.
    static func clippedGlass(content: NSView, size: NSSize, cornerRadius: CGFloat) -> NSView {
        PanelSurfaceView(content: content, size: size, cornerRadius: cornerRadius)
    }

    override func orderFrontRegardless() {
        (contentView as? PanelSurfaceView)?.cornerRadius = Self.cornerRadius
        super.orderFrontRegardless()
    }

    // A borderless window can't become key unless it says so.
    override var canBecomeKey: Bool { true }

    override func cancelOperation(_ sender: Any?) { onCancel() }
}

/// Hosts a borderless panel's content on Liquid Glass or Classic's opaque surface, swapping live as
/// `WholeAppearance.shared.surfaceStyle` changes and re-resolving Classic's CGColors on appearance changes.
private final class PanelSurfaceView: NSView {
    private let hostedContent: NSView
    private var glassView: NSGlassEffectView?
    private var surfaceStyle: SurfaceStyle

    var cornerRadius: CGFloat {
        didSet {
            layer?.cornerCurve = WholeAppearance.shared.cornerStyle == .geometric ? .circular : .continuous
            layer?.cornerRadius = cornerRadius
            glassView?.cornerRadius = cornerRadius
        }
    }

    init(content: NSView, size: NSSize, cornerRadius: CGFloat) {
        self.hostedContent = content
        self.cornerRadius = cornerRadius
        self.surfaceStyle = WholeAppearance.shared.surfaceStyle
        super.init(frame: NSRect(origin: .zero, size: size))
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = WholeAppearance.shared.cornerStyle == .geometric ? .circular : .continuous
        layer?.masksToBounds = true
        applySurface(surfaceStyle)
        observeSurfaceStyle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func applySurface(_ style: SurfaceStyle) {
        surfaceStyle = style
        switch style {
        case .glass:
            layer?.backgroundColor = nil
            layer?.borderWidth = 0
            layer?.borderColor = nil
            hostedContent.removeFromSuperview()
            let glass = NSGlassEffectView(frame: bounds)
            glass.cornerRadius = cornerRadius
            glass.autoresizingMask = [.width, .height]
            glass.contentView = hostedContent
            addSubview(glass)
            glassView = glass
        case .classic:
            glassView?.contentView = nil
            glassView?.removeFromSuperview()
            glassView = nil
            hostedContent.removeFromSuperview()
            // The glass view turned its content's autoresizing into constraints off, and doesn't turn it back on:
            // without this, the content stops following the panel's size after a switch to Classic.
            hostedContent.translatesAutoresizingMaskIntoConstraints = true
            hostedContent.frame = bounds
            hostedContent.autoresizingMask = [.width, .height]
            addSubview(hostedContent)
            updateClassicColors()
        }
        window?.invalidateShadow()
    }

    private func updateClassicColors() {
        guard surfaceStyle == .classic else { return }
        let pixel = 1 / max(window?.backingScaleFactor ?? 2, 1)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            layer?.borderWidth = pixel
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateClassicColors()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateClassicColors()
    }

    /// The hairline is one pixel: worked out again when the panel moves to a screen of another scale.
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateClassicColors()
    }

    /// Follows the surface style through a notification (`WholeAppearance.surfaceStyleDidChange`, from the shared
    /// appearance only), removed as the view goes (`deinit`), so a closed panel leaves nothing behind.
    private func observeSurfaceStyle() {
        NotificationCenter.default.addObserver(
            self, selector: #selector(surfaceStyleChanged), name: WholeAppearance.surfaceStyleDidChange,
            object: WholeAppearance.shared)
    }

    deinit {
        NotificationCenter.default.removeObserver(self, name: WholeAppearance.surfaceStyleDidChange, object: nil)
    }

    @objc private func surfaceStyleChanged() {
        let current = WholeAppearance.shared.surfaceStyle
        if current != surfaceStyle { applySurface(current) }
    }
}
