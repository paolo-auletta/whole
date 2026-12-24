import Dispatch
import Foundation
import ServiceManagement

/// Whether the app opens at login. Extensible: readers treat an unknown value as `unknown`.
public enum LaunchAtLoginState: String, Sendable, Equatable, Codable {
    case enabled
    case disabled
    /// Registered, but not allowed to run: the user hasn't approved it yet, or turned it off, in System Settings ›
    /// General › Login Items & Extensions.
    case requiresApproval
    case unknown

    public init(from decoder: any Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

/// The app's own login item. `SMAppService.mainApp` in the app, a fake in tests.
public protocol LoginItemService: Sendable {
    var state: LaunchAtLoginState { get }
    func register() throws
}

/// `SMAppService.mainApp`: registers the running app bundle itself, with no helper. Both calls are synchronous XPC to
/// the background task manager, so callers keep them off the main actor's hot paths and off the cooperative pool.
public struct MainAppLoginItem: LoginItemService {
    public init() {}

    public var state: LaunchAtLoginState {
        switch SMAppService.mainApp.status {
        case .enabled: .enabled
        case .notRegistered: .disabled
        case .requiresApproval: .requiresApproval
        // Apple documents `notFound` as an error finding the service: not proof that it's off. A Debug build in
        // DerivedData gets it.
        case .notFound: .unknown
        @unknown default: .unknown
        }
    }

    public func register() throws { try SMAppService.mainApp.register() }
}

/// Turns launch at login on once, the first time the installed Release app runs (ROADMAP M1: on by default for the
/// pilot; the settings toggle comes in M7).
///
/// "Once" is what keeps the user in charge: after the first registration Whole never registers again, so turning it
/// off in System Settings › General › Login Items & Extensions sticks. `runOnce` keeps that flag in `UserDefaults`.
public enum LaunchAtLogin {
    /// The one serial queue for `SMAppService` calls (blocking XPC): the app's registration and `StatusService`'s
    /// reads. Registration is queued before the socket opens, so a status read made meanwhile waits for it, up to
    /// its timeout.
    public static let queue = DispatchQueue(label: "dev.whole.login-item")

    public enum Outcome: Sendable, Equatable {
        /// Debug builds never register: they'd compete with the installed app for the menu bar at login.
        case skippedDebug
        /// Handled on an earlier launch. Whatever the state is now, it's the user's choice.
        case skippedAlreadyHandled
        /// Not in an Applications folder, e.g. a Release build run from DerivedData. Left for the installed copy.
        case skippedNotInstalled
        case alreadyEnabled
        /// Registered earlier, and either not approved yet or turned off by the user in System Settings. Leave it
        /// alone: registering again wouldn't change it, and it may be the user's choice.
        case awaitingApproval
        /// Registered now: the state afterwards is `enabled` or `requiresApproval`, even if `register()` threw (it
        /// throws when the item is registered but not yet approved).
        case registered(LaunchAtLoginState)
        /// Still not registered afterwards.
        case failed(String)

        /// Whether to store `handled = true`. A failure or a skip isn't stored, so a later launch tries again.
        public var marksHandled: Bool {
            switch self {
            case .alreadyEnabled, .awaitingApproval, .registered: true
            case .skippedDebug, .skippedAlreadyHandled, .skippedNotInstalled, .failed: false
            }
        }
    }

    /// The `UserDefaults` key `runOnce` stores `handled` under.
    public static let handledDefaultsKey = "launchAtLogin.handled"

    /// Reads `handled` from `defaults`, decides, and stores `handled = true` when the outcome says so.
    @discardableResult
    public static func runOnce(
        flavor: Flavor, bundlePath: String, home: String?, defaults: UserDefaults, service: any LoginItemService
    ) -> Outcome {
        let outcome = registerOnFirstLaunch(
            flavor: flavor, bundlePath: bundlePath, home: home, handled: defaults.bool(forKey: handledDefaultsKey),
            service: service)
        if outcome.marksHandled { defaults.set(true, forKey: handledDefaultsKey) }
        return outcome
    }

    public static func registerOnFirstLaunch(
        flavor: Flavor, bundlePath: String, home: String?, handled: Bool, service: any LoginItemService
    ) -> Outcome {
        guard flavor == .release else { return .skippedDebug }
        guard !handled else { return .skippedAlreadyHandled }
        guard isInApplicationsFolder(bundlePath, home: home) else { return .skippedNotInstalled }
        switch service.state {
        case .enabled:
            return .alreadyEnabled
        case .requiresApproval:
            return .awaitingApproval
        case .disabled, .unknown:
            var failure: String?
            do { try service.register() } catch { failure = String(describing: error) }
            // Judge by the state afterwards, not by whether `register()` threw. If the state ever lagged behind a
            // successful `register()`, this reports a failure and a later launch sees `enabled` and marks it handled.
            switch service.state {
            case .enabled: return .registered(.enabled)
            case .requiresApproval: return .registered(.requiresApproval)
            case let after:
                return .failed(failure ?? "register() returned, but the login item is \(after.rawValue)")
            }
        }
    }

    /// `/Applications` or `~/Applications`, where `make install` puts the app. A bundle directly inside, not nested.
    /// Both paths must be absolute.
    static func isInApplicationsFolder(_ bundlePath: String, home: String?) -> Bool {
        guard bundlePath.hasPrefix("/") else { return false }
        let parent = URL(fileURLWithPath: bundlePath).standardizedFileURL.deletingLastPathComponent().path
        var folders = ["/Applications"]
        if let home, home.hasPrefix("/") {
            folders.append(URL(fileURLWithPath: home).standardizedFileURL.appendingPathComponent("Applications").path)
        }
        return folders.contains(parent)
    }
}
