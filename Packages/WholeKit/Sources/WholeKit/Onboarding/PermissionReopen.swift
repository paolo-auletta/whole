/// Whether Whole opens again by itself after a quit: macOS applies some grants (Screen Recording, Full Disk Access) only
/// to a new process, so System Settings asks to quit Whole, and doesn't bring a menu bar app back.
public enum PermissionReopen {
    /// System Settings' Privacy & Security page, a process of its own, which sends the quit of its "Quit & Reopen".
    static let settingsPage = "/System/Library/ExtensionKit/Extensions/SecurityPrivacyExtension.appex/"

    /// - Parameters:
    ///   - quitSender: the executable that sent the quit; nil when it can't be told.
    ///   - fromOutside: the quit came from another process, not Whole's own Quit.
    ///   - sessionEnding: a logout, restart or shutdown.
    ///   - askedInSettings: the user went to Settings for such a permission since this launch, and it's in front. Only
    ///     counts when the sender is unknown.
    public static func reopens(
        quitSender: String?, fromOutside: Bool, sessionEnding: Bool, askedInSettings: Bool
    ) -> Bool {
        guard fromOutside, !sessionEnding else { return false }
        // Where Whole is on screen doesn't matter: Full Disk Access applies at once, so by the time the user answers
        // Settings, Whole has already come back in front.
        guard let quitSender else { return askedInSettings }
        return quitSender.hasPrefix(settingsPage)
    }
}
