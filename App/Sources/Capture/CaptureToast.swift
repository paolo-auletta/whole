import AppKit
import SwiftUI
import WholeKit

/// Shows the capture's toast (`CaptureToastView`) at the top of a screen, centered under the menu bar or the notch
/// (`CaptureToastPlacement`), on its own glass: a borderless, non-activating panel that never becomes key, so the app
/// the user is in keeps the keyboard, over full-screen apps and on every Space. It comes down a few points as it fades
/// in, and fades out (`WholeMotion`; it just shows and goes under Reduce Motion), and is announced to VoiceOver.
///
/// It goes after its content's `life`; while the pointer is over it, it stays, and leaving starts the time again. A new
/// toast replaces the one showing. Built when it shows and released when it goes.
final class CaptureToastController {
    private var panel: CaptureToastPanel?
    private var hoverView: HoverView?
    private var onClose: (() -> Void)?
    private var dismissal: Task<Void, Never>?
    private var hovered = false
    private var life: Duration = WholeMotion.captureToastLife

    /// The toast showing, if any (for the Debug hooks and the Gallery).
    private(set) var model: CaptureToastModel?

    /// Shows `content` on `screen`, replacing any toast showing.
    func show(
        _ content: CaptureToastContent, on screen: NSScreen, hint: [String]? = nil,
        toggleFormat: @escaping () -> Void = {},
        openSettings: @escaping () -> Void = {}, onClose: @escaping () -> Void = {}
    ) {
        close(animated: false)
        // Unhide if Whole was hidden with no real windows so the non-activating toast panel can appear.
        if NSApp.isHidden,
            !NSApp.windows.contains(where: { !($0 is NSPanel) && $0.styleMask.contains(.titled) })
        {
            NSApp.unhideWithoutActivation()
        }
        let model = CaptureToastModel(content, hint: hint)
        model.toggleFormat = toggleFormat
        model.openSettings = openSettings
        self.model = model
        self.onClose = onClose
        life = model.hintKeys == nil ? content.life : WholeMotion.captureActionLife
        hovered = false

        let hosting = FirstClickHostingView(
            rootView: CaptureToastView(model: model).focusEffectDisabled().observeWholeAppearance())
        let fitting = hosting.fittingSize
        let size = NSSize(width: ceil(fitting.width), height: ceil(fitting.height))
        hosting.frame = NSRect(origin: .zero, size: size)
        let radius =
            model.hasDetail || !WholeAppearance.shared.corners.isCapsuleControls
            ? WholeAppearance.shared.corners.panel : size.height / 2
        let glass = MenuBarPanel.clippedGlass(content: hosting, size: size, cornerRadius: radius)
        let hover = HoverView(frame: glass.frame)
        hover.addSubview(glass)

        let origin = CaptureToastPlacement.origin(
            for: size, screen: screen.frame, visible: screen.visibleFrame, safeTop: screen.safeAreaInsets.top)
        let panel = CaptureToastPanel(frame: NSRect(origin: origin, size: size), content: hover)
        hover.onHover = { [weak self, weak panel] inside in
            guard let self, self.panel === panel else { return }
            self.hover(inside)
        }
        self.hoverView = hover
        self.panel = panel
        let final = panel.frame
        panel.alphaValue = 0
        if !ReduceMotion.isOn {
            panel.setFrame(final.offsetBy(dx: 0, dy: WholeMotion.captureToastDrop), display: false)
        }
        panel.orderFrontRegardless()
        ReduceMotion.run(WholeMotion.captureToastIn, timing: .easeOut) {
            panel.animator().alphaValue = 1
            panel.animator().setFrame(final, display: true)
        }
        NSAccessibility.post(
            element: NSApp as Any, notification: .announcementRequested,
            userInfo: [
                .announcement: content.announcement,
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ])
        scheduleDismissal()
    }

    /// Updates what the toast showing says (the copy format toggled), keeping its place and its time.
    func update(_ content: CaptureToastContent) {
        model?.content = content
    }

    /// Fades the toast out, or takes it away at once.
    func close(animated: Bool = true) {
        dismissal?.cancel()
        dismissal = nil
        model = nil
        hoverView?.onHover = { _ in }
        hoverView = nil
        let closeHandler = onClose
        onClose = nil
        closeHandler?()
        guard let panel else { return }
        self.panel = nil
        panel.ignoresMouseEvents = true
        guard animated else { return panel.orderOut(nil) }
        ReduceMotion.run(WholeMotion.captureToastOut, timing: .easeOut) {
            panel.animator().alphaValue = 0
        } completion: {
            panel.orderOut(nil)
        }
    }

    private func hover(_ inside: Bool) {
        hovered = inside
        if inside {
            dismissal?.cancel()
            dismissal = nil
        } else {
            scheduleDismissal()
        }
    }

    private func scheduleDismissal() {
        dismissal?.cancel()
        guard !hovered else { return }
        let life = life
        dismissal = Task { [weak self] in
            try? await Task.sleep(for: life)
            guard !Task.isCancelled, let self, !self.hovered else { return }
            self.close()
        }
    }
}

/// The toast's window: borderless, non-activating, never key, above the menu bar's level so nothing covers it, on every
/// Space and over full-screen apps, with the window shadow of its glass.
private final class CaptureToastPanel: NSPanel {
    init(frame: NSRect, content: NSView) {
        super.init(
            contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        canHide = false
        isReleasedWhenClosed = false
        isMovable = false
        animationBehavior = .none
        contentView = content
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Reports the pointer coming over and leaving, whether or not Whole is the active app.
private final class HoverView: NSView {
    var onHover: (Bool) -> Void = { _ in }
    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { onHover(true) }
    override func mouseExited(with event: NSEvent) { onHover(false) }
}

/// A hosting view whose buttons take the first click: the toast's panel never becomes key, and Whole is rarely the
/// active app, so a click would otherwise only bring the window forward.
private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
