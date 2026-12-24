import AppKit
import WholeKit
import os

/// Shows the Dock icon only while a real window is open, and hides it after the last one closes (`DockIconPolicy` in
/// WholeKit decides; this describes the app's windows to it). Whole is a menu bar app (`LSUIElement`), so it starts as
/// `.accessory`; a real window switches it to `.regular`, which brings the Dock icon, the app menu, ⌘Tab and ⌘Q, and
/// closing the last one switches it back.
///
/// It re-checks whenever a window opens, closes, or is minimized or restored. A closing window still reports itself
/// visible while it closes, so it's left out by hand. Hiding the app (⌘H) makes every window report itself invisible,
/// so nothing is decided while it's hidden: the icon stays, ⌘Tab brings the app back, and the check runs again once
/// it's shown. It lives as long as the app, so its observers are never removed.
final class DockIconController {
    private var observers: [NSObjectProtocol] = []
    /// From just before the app hides until it's shown again. `NSApp.isHidden` turns true only once the windows are
    /// already gone, after the occlusion notifications they send while they go.
    private var hidden = false

    private static let log = Logger(subsystem: "dev.whole", category: "app")

    init() {
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            NSWindow.didBecomeKeyNotification, NSWindow.didMiniaturizeNotification,
            NSWindow.didDeminiaturizeNotification, NSWindow.didChangeOcclusionStateNotification,
        ]
        observers = names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.update() }
            }
        }
        observers.append(
            center.addObserver(forName: NSApplication.willHideNotification, object: nil, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated { self?.hidden = true }
            })
        observers.append(
            center.addObserver(forName: NSApplication.didUnhideNotification, object: nil, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated {
                    self?.hidden = false
                    self?.update()
                }
            })
        observers.append(
            center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] note in
                let closing = note.object as? NSWindow
                MainActor.assumeIsolated { self?.update(closing: closing) }
            })
    }

    /// Switches the activation policy if the open windows call for it.
    func update(closing: NSWindow? = nil) {
        guard !hidden, !NSApp.isHidden else { return }
        let windows = NSApp.windows.filter { $0 !== closing }.map(Self.describe)
        let policy: NSApplication.ActivationPolicy = DockIconPolicy.showsDockIcon(windows) ? .regular : .accessory
        guard NSApp.activationPolicy() != policy else { return }
        // A hidden run stays out of the Dock too.
        guard !StatusItemController.hidden else { return }
        NSApp.setActivationPolicy(policy)
        Self.log.notice("Dock icon \(policy == .regular ? "shown" : "hidden", privacy: .public)")
        // Becoming a regular app doesn't bring the app forward or its menu bar with it (macOS 26 and 27): activating
        // on the next pass does.
        if policy == .regular { DispatchQueue.main.async { NSApp.activate() } }
    }

    private static func describe(_ window: NSWindow) -> DockIconPolicy.Window {
        let kind: DockIconPolicy.Window.Kind =
            if window is NSPanel {
                .panel
            } else if NSStringFromClass(type(of: window)).contains("StatusBarWindow") {
                .statusBar
            } else if window.styleMask.contains(.titled) {
                .standard
            } else {
                .borderless
            }
        return DockIconPolicy.Window(
            kind: kind, isOpen: window.isVisible || window.isMiniaturized, isNormalLevel: window.level == .normal,
            size: window.frame.size)
    }
}
