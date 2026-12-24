import AppKit
import WholeKit

/// Capture mode: one overlay per screen, above everything (menu bar, Dock, full-screen apps), each a faint dim with a
/// crosshair. A drag on one screen selects a rectangle there (`CaptureGeometry.selection`): it's cut out of the dim,
/// clear, with a light edge and a dark hairline outside it, so it reads on any content. Releasing the mouse ends it
/// with the selection; esc, a right-click, the shortcut again or a selection smaller than
/// `CaptureGeometry.minimumSide` cancels.
///
/// The overlays are non-activating panels: the one under the pointer becomes key without activating Whole, so esc
/// reaches it. Only the active app owns the pointer's shape, though (an AppKit app in front put its arrow back
/// mid-drag), so while Whole has no real window open it activates for capture mode, which brings nothing of its own
/// forward to be captured, and hands activation back to the app that was in front when it ends. With Whole's window
/// open it stays inactive (activating would raise that window into the capture), and the crosshair is set on every
/// mouse event instead. Panels don't count for the Dock icon (`DockIconPolicy`). Built when capture mode starts and
/// released when it ends; nothing of it stays.
final class CaptureOverlay {
    /// The selection, in global AppKit coordinates, its screen, and the overlay window numbers to exclude from
    /// ScreenCaptureKit (captured before `panels` is cleared).
    struct Selection {
        let rect: CGRect
        let screen: NSScreen
        let excludedWindowNumbers: [Int]
    }

    private var panels: [CaptureOverlayPanel] = []
    private var finish: ((Selection?) -> Void)?
    /// The app that was in front when Whole activated for capture mode, to hand activation back to.
    private var previous: NSRunningApplication?
    private var observers: [NSObjectProtocol] = []
    private var workspaceObservers: [NSObjectProtocol] = []

    var isShowing: Bool { !panels.isEmpty }

    /// Covers every screen and calls `finish` once: with the selection, or nil when cancelled.
    func show(finish: @escaping (Selection?) -> Void) {
        guard panels.isEmpty else { return }
        let screens = NSScreen.screens
        guard !screens.isEmpty else {
            finish(nil)
            return
        }
        self.finish = finish
        let mouse = NSEvent.mouseLocation
        panels = screens.map { screen in
            let panel = CaptureOverlayPanel(screen: screen)
            panel.overlay.onSelect = { [weak self] rect in self?.end(with: rect, on: screen) }
            panel.overlay.onCancel = { [weak self] in self?.end(with: nil, on: nil) }
            panel.onCancel = { [weak self] in self?.end(with: nil, on: nil) }
            return panel
        }
        for panel in panels {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
        }
        if !Self.hasRealWindow, let front = NSWorkspace.shared.frontmostApplication, front != .current {
            previous = front
            NSApp.activate()
        }
        installObservers()
        // The screen under the pointer takes the keyboard (esc).
        let key = panels.first { $0.frame.contains(mouse) } ?? panels.first
        key?.makeKey()
        NSCursor.crosshair.set()
        NSAccessibility.post(
            element: NSApp as Any, notification: .announcementRequested,
            userInfo: [
                .announcement: "Capture mode. Drag over text to copy, or press Escape to cancel.",
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ])
        ReduceMotion.run(WholeMotion.captureOverlayIn, timing: .easeOut) { [panels] in
            for panel in panels { panel.animator().alphaValue = 1 }
        }
    }

    /// Ends capture mode without a selection (the shortcut pressed again, the app quitting).
    func cancel() { end(with: nil, on: nil) }

    private func installObservers() {
        let nc = NotificationCenter.default
        if previous != nil {
            observers.append(
                nc.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) {
                    [weak self] _ in MainActor.assumeIsolated { self?.cancel() }
                })
        }
        observers.append(
            nc.addObserver(forName: NSApplication.willHideNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.cancel() }
            })
        observers.append(
            nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) {
                [weak self] _ in MainActor.assumeIsolated { self?.cancel() }
            })
        workspaceObservers.append(
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
            ) { [weak self] notification in
                let activated =
                    notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard activated != .current else { return }
                MainActor.assumeIsolated { self?.cancel() }
            })
    }

    private func removeObservers() {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        workspaceObservers = []
    }

    private func end(with rect: CGRect?, on screen: NSScreen?) {
        guard let finish else { return }
        self.finish = nil
        removeObservers()
        let windowNumbers = panels.map(\.windowNumber)
        // Gone at once: the capture that follows must not wait on a fade, and ScreenCaptureKit leaves these windows out
        // anyway.
        for panel in panels { panel.orderOut(nil) }
        panels = []
        NSCursor.arrow.set()
        if let previous {
            self.previous = nil
            // Only hand focus back if Whole is still active (don't steal focus when cancelled by switching apps).
            if NSApp.isActive {
                NSApp.yieldActivation(to: previous)
                previous.activate(from: .current)
            }
        }
        let selection = rect.flatMap { r in
            screen.map { Selection(rect: r, screen: $0, excludedWindowNumbers: windowNumbers) }
        }
        finish(selection)
    }

    /// Whether one of Whole's own windows is open (or hidden while `NSApp.isHidden`): activating would bring it forward.
    private static var hasRealWindow: Bool {
        NSApp.windows.contains {
            !($0 is NSPanel) && $0.styleMask.contains(.titled) && ($0.isVisible || NSApp.isHidden)
        }
    }
}

/// One screen's overlay: a borderless, non-activating panel the size of the screen, at the screen saver level, on
/// every Space and over full-screen apps.
final class CaptureOverlayPanel: NSPanel {
    let overlay: CaptureOverlayView
    var onCancel: () -> Void = {}

    init(screen: NSScreen) {
        overlay = CaptureOverlayView(frame: NSRect(origin: .zero, size: screen.frame.size))
        super.init(
            contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        canHide = false
        isReleasedWhenClosed = false
        isMovable = false
        acceptsMouseMovedEvents = true
        animationBehavior = .none
        setFrame(screen.frame, display: false)
        contentView = overlay
        title = "Quick Capture"
        overlay.setAccessibilityElement(true)
        overlay.setAccessibilityLabel("Drag over the text to copy. Press Escape to cancel.")
    }

    override var canBecomeKey: Bool { true }

    override func cancelOperation(_ sender: Any?) { onCancel() }
}

/// The dim, the selection cut out of it, and the drag that makes it. Drawn with shape layers, with implicit
/// animations off, so a drag redraws two paths and nothing else.
final class CaptureOverlayView: NSView {
    var onSelect: (CGRect) -> Void = { _ in }
    var onCancel: () -> Void = {}

    private let dim = CAShapeLayer()
    private let edge = CAShapeLayer()
    private let outline = CAShapeLayer()
    /// Where the drag started, in screen coordinates.
    private var start: CGPoint?
    private var tracking: NSTrackingArea?
    private var selection: CGRect?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        dim.fillRule = .evenOdd
        edge.fillColor = nil
        edge.lineWidth = WholeMetrics.captureEdgeWidth
        outline.fillColor = nil
        outline.lineWidth = WholeMetrics.hairlineWidth
        for sublayer in [dim, outline, edge] { layer?.addSublayer(sublayer) }
        updateColors()
        show(selection: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { false }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            dim.fillColor = NSColor(WholeColors.captureDim).cgColor
            edge.strokeColor = NSColor(WholeColors.captureEdge).cgColor
            outline.strokeColor = NSColor(WholeColors.captureOutline).cgColor
        }
    }

    override func layout() {
        super.layout()
        for sublayer in [dim, outline, edge] { sublayer.frame = bounds }
        show(selection: selection)
    }

    /// The selection in this view's coordinates, or none.
    func show(selection: CGRect?) {
        self.selection = selection
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let path = CGMutablePath()
        path.addRect(bounds)
        if let selection {
            path.addRect(selection)
            edge.path = CGPath(rect: selection.insetBy(dx: edge.lineWidth / 2, dy: edge.lineWidth / 2), transform: nil)
            outline.path = CGPath(
                rect: selection.insetBy(dx: -outline.lineWidth / 2, dy: -outline.lineWidth / 2), transform: nil)
        } else {
            edge.path = nil
            outline.path = nil
        }
        dim.path = path
        CATransaction.commit()
    }

    // MARK: Cursor

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero, options: [.activeAlways, .inVisibleRect, .cursorUpdate, .mouseMoved, .mouseEnteredAndExited],
            owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }
    override func mouseMoved(with event: NSEvent) { NSCursor.crosshair.set() }
    override func mouseEntered(with event: NSEvent) {
        // The screen under the pointer takes the keyboard, so esc works wherever the pointer is.
        window?.makeKey()
        NSCursor.crosshair.set()
    }

    // MARK: Drag

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        start = NSEvent.mouseLocation
        NSCursor.crosshair.set()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start, let window else { return }
        let rect = CaptureGeometry.selection(from: start, to: NSEvent.mouseLocation, in: window.frame)
        show(selection: window.convertFromScreen(rect))
        NSCursor.crosshair.set()
    }

    override func mouseUp(with event: NSEvent) {
        guard let start, let window else { return }
        self.start = nil
        let rect = CaptureGeometry.selection(from: start, to: NSEvent.mouseLocation, in: window.frame)
        guard CaptureGeometry.isCapturable(rect) else {
            onCancel()
            return
        }
        onSelect(rect)
    }

    override func rightMouseDown(with event: NSEvent) { onCancel() }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == KeyCode.escape { onCancel() } else { super.keyDown(with: event) }
    }
}
