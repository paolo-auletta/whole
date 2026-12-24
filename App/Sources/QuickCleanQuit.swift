import AppKit
import WholeKit

/// What to do with the picked caches whose apps are open (docs/design/README.md, "Open apps").
enum OpenAppsAnswer {
    case quit, skip, cancel
}

/// macOS's own alert, on the window Quick Clean was pressed in: it names every app before any is asked to quit.
@MainActor enum OpenAppsAlert {
    /// The window of the press being handled, for `ask`: read as **Clean** is pressed, before anything waits.
    static func pressedWindow() -> NSWindow? {
        #if DEBUG
            // A hidden copy never takes the keyboard, and never puts an alert in front of the user's work.
            if StatusItemController.hidden { return NSApp.windows.first { $0.isVisible && $0.frame.height > 150 } }
        #endif
        return NSApp.currentEvent?.window ?? NSApp.keyWindow
    }

    /// `canSkip`: something else was picked too. Cancel, with nothing shown, once `window` has gone. `shown` gets the
    /// alert's sheet as it goes up, so leaving its place can end it.
    static func ask(
        _ apps: [String], canSkip: Bool, in window: NSWindow?, shown: (NSWindow) -> Void = { _ in }
    ) async -> OpenAppsAnswer {
        let apps = CleanContributor.once(apps)
        let one = apps.count == 1
        let alert = NSAlert()
        alert.messageText =
            one ? "Quit \(apps[0]) to clean its caches?" : "Quit \(apps.count) apps to clean their caches?"
        alert.informativeText =
            "Whole will ask \(CleanContributor.names(apps)) to quit. "
            + (one ? "If it stays open, its caches are kept." : "The caches of any that stay open are kept.")
        alert.addButton(withTitle: "Quit & Clean")
        if canSkip { alert.addButton(withTitle: one ? "Skip \(apps[0])" : "Skip Open Apps") }
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        switch await show(alert, in: window, shown: shown) {
        case .alertFirstButtonReturn: return .quit
        case .alertSecondButtonReturn where canSkip: return .skip
        default: return .cancel
        }
    }

    #if DEBUG
        /// The demo's stand-in for an app with something to save, so staying open can be tried too.
        static func pretendUnsaved(_ app: String, in window: NSWindow?) async -> Bool {
            let alert = NSAlert()
            alert.messageText = "Demo: \(app) has unsaved changes. Quit anyway?"
            alert.informativeText = "Made up by Whole. The real app isn’t asked anything."
            alert.addButton(withTitle: "Quit")
            alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
            return await show(alert, in: window) == .alertFirstButtonReturn
        }
    #endif

    /// Only ever on the window of the press: never another one, nor app-modal.
    private static func show(
        _ alert: NSAlert, in window: NSWindow?, shown: (NSWindow) -> Void = { _ in }
    ) async -> NSApplication.ModalResponse {
        guard let window, window.isVisible else { return .cancel }
        shown(alert.window)
        return await alert.beginSheetModal(for: window)
    }
}
