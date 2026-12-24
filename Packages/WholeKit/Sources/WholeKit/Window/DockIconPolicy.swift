import CoreGraphics

/// Whether Whole shows a Dock icon: only while a real window is open (VISION "Menu bar first", STACK "Main window").
/// The status item's window, panels (the menu bar panel) and tiny windows
/// don't count, a minimized window does (its Dock tile has to bring it back), and the icon goes only once the last real
/// window has closed. The app describes its windows; this decides.
public enum DockIconPolicy {
    /// A window as the policy sees it.
    public struct Window: Sendable, Equatable {
        public enum Kind: Sendable, Equatable {
            /// A titled document or app window: the main window, Settings, About.
            case standard
            /// An `NSPanel`: the menu bar panel, alerts' sheets, color pickers.
            case panel
            /// A status item's own window in the menu bar.
            case statusBar
            /// An untitled window that isn't a panel: SwiftUI's and AppKit's helper windows, drag images.
            case borderless
        }

        public var kind: Kind
        /// On screen, or minimized to the Dock.
        public var isOpen: Bool
        /// At the normal window level. Floating, pop-up and menu bar levels don't count.
        public var isNormalLevel: Bool
        public var size: CGSize

        public init(kind: Kind, isOpen: Bool, isNormalLevel: Bool, size: CGSize) {
            self.kind = kind
            self.isOpen = isOpen
            self.isNormalLevel = isNormalLevel
            self.size = size
        }
    }

    /// Below this on either side a window is a helper (a drag image, an invisible host), not something to switch to.
    public static let minimumSide: CGFloat = 100

    /// Whether `window` is one the user works in, so it earns the Dock icon.
    public static func isReal(_ window: Window) -> Bool {
        window.kind == .standard && window.isOpen && window.isNormalLevel
            && min(window.size.width, window.size.height) >= minimumSide
    }

    /// Whether the app should show its Dock icon (`.regular`) with these windows, rather than stay a menu bar app
    /// (`.accessory`).
    public static func showsDockIcon(_ windows: [Window]) -> Bool {
        windows.contains(where: isReal)
    }
}
