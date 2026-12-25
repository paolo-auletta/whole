/// Whether Whole opens again by itself after a quit: macOS applies some grants (Screen Recording, Full Disk Access) only
/// to a new process, so System Settings asks to quit Whole, and doesn't always bring it back.
public enum PermissionReopen {
    /// - Parameters:
    ///   - asked: the user went to Settings for such a permission since this launch.
    ///   - settingsInFront: System Settings is the frontmost app.
    ///   - quitSender: the bundle identifier of the app that sent the quit, if it's known.
    ///   - fromOutside: the quit came from another process, not Whole's own Quit.
    ///   - sessionEnding: a logout, restart or shutdown.
    public static func reopens(
        asked: Bool, settingsInFront: Bool, quitSender: String?, fromOutside: Bool, sessionEnding: Bool
    ) -> Bool {
        // The Dock's Quit is the user's own, even over Settings.
        asked && settingsInFront && fromOutside && !sessionEnding && quitSender != "com.apple.dock"
    }
}
