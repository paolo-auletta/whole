import Synchronization

/// Quick capture's state for `whole status`: written by the app when its settings or the hotkey's registration change,
/// read by IPC requests. The Screen Recording grant is read during the request (`screenRecording`), never stored.
public final class QuickCaptureStatusBox: Sendable {
    private struct State {
        var settings: QuickCaptureSettings
        var shortcut: String
        var active: Bool
    }

    private let state: Mutex<State>
    private let screenRecording: @Sendable () -> ScreenRecordingAccess

    /// `screenRecording` checks the grant without ever asking for it (the app's `CGPreflightScreenCaptureAccess`).
    public init(
        settings: QuickCaptureSettings = QuickCaptureSettings(),
        screenRecording: @escaping @Sendable () -> ScreenRecordingAccess
    ) {
        state = Mutex(State(settings: settings, shortcut: settings.shortcut.display(), active: false))
        self.screenRecording = screenRecording
    }

    /// The settings, the shortcut as the app shows it (in the current keyboard layout) and whether the hotkey is
    /// registered.
    public func update(settings: QuickCaptureSettings, shortcut: String, active: Bool) {
        state.withLock { $0 = State(settings: settings, shortcut: shortcut, active: active) }
    }

    public var current: StatusSnapshot.QuickCapture {
        let state = state.withLock { $0 }
        return StatusSnapshot.QuickCapture(
            enabled: state.settings.enabled, shortcut: state.shortcut, active: state.active)
    }

    public var screenRecordingAccess: ScreenRecordingAccess { screenRecording() }
}

/// Whether Whole may read the screen's pixels (System Settings › Privacy & Security › Screen & System Audio
/// Recording), as `CGPreflightScreenCaptureAccess` answers without asking. Extensible: readers treat an unknown value
/// as `unknown`.
public enum ScreenRecordingAccess: String, Sendable, Equatable, Codable {
    case granted
    case denied
    case unknown

    public init(from decoder: any Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}
