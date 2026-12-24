import Foundation

/// Quick capture's settings, kept in the defaults: whether it's on (its shortcut registered) and the shortcut.
/// On by default with `CaptureShortcut.default`: a registered hotkey costs nothing until it's pressed, and Screen
/// Recording is asked for only when the user starts a capture. A stored shortcut that no longer passes
/// `CaptureShortcut.problem()` (a newer rule) reads as the default.
public struct QuickCaptureSettings: Sendable, Equatable {
    public var enabled: Bool
    public var shortcut: CaptureShortcut
    public var offersFormatSwitch = true
    public var prefersMarkdown = false

    /// A one-off switch in the toast never changes the next capture.
    public func formatted(_ result: CaptureResult) -> CaptureResult {
        guard offersFormatSwitch || prefersMarkdown else { return CaptureResult(text: result.original) }
        var copy = result
        copy.offersFormatSwitch = true
        if copy.isMarkdown != prefersMarkdown { copy.toggle() }
        copy.offersFormatSwitch = offersFormatSwitch
        return copy
    }

    private static let switchKey = "WholeCaptureOffersFormatSwitch"
    private static let allowsKey = "WholeCaptureAllowsMarkdown"
    private static let prefersKey = "WholeCapturePrefersMarkdown"

    public init(enabled: Bool = true, shortcut: CaptureShortcut = .default) {
        self.enabled = enabled
        self.shortcut = shortcut
    }

    public static let enabledKey = "WholeQuickCaptureEnabled"
    public static let shortcutKey = "WholeQuickCaptureShortcut"

    /// The settings stored in `defaults`, each one's default when it isn't there or can't be read.
    public init(defaults: UserDefaults) {
        // The old Text Only choice could leave a previous Markdown First preference behind.
        let allowed = defaults.object(forKey: Self.allowsKey) as? Bool ?? true
        offersFormatSwitch = defaults.object(forKey: Self.switchKey) as? Bool ?? allowed
        prefersMarkdown = allowed && defaults.bool(forKey: Self.prefersKey)
        enabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        shortcut =
            defaults.data(forKey: Self.shortcutKey)
            .flatMap { try? JSONDecoder().decode(CaptureShortcut.self, from: $0) }
            .flatMap { $0.problem() == nil ? $0 : nil } ?? .default
    }

    /// Writes the settings to `defaults`.
    public func save(to defaults: UserDefaults) {
        defaults.set(offersFormatSwitch, forKey: Self.switchKey)
        defaults.set(offersFormatSwitch || prefersMarkdown, forKey: Self.allowsKey)
        defaults.set(prefersMarkdown, forKey: Self.prefersKey)
        defaults.set(enabled, forKey: Self.enabledKey)
        if let data = try? JSONEncoder().encode(shortcut) { defaults.set(data, forKey: Self.shortcutKey) }
    }
}
