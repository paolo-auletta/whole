import AppKit
import Darwin
import WholeKit

/// Starts the app. A protocol so tests can stand in a fake.
public protocol AppLauncher: Sendable {
    /// Asks the system to start the app and returns without waiting. Throws `app-not-found` when there's no app to
    /// start. `completion` gets an error description, or nil on success; it may run later on any thread, or never.
    func launch(_ flavor: Flavor, completion: @escaping @Sendable (String?) -> Void) throws(WholeError)
}

/// Launches through LaunchServices, so the app is its own responsible process and its Full Disk Access applies.
/// Never `posix_spawn`: a spawned app would inherit this process's TCC identity.
public struct WorkspaceLauncher: AppLauncher {
    public init() {}

    public func launch(_ flavor: Flavor, completion: @escaping @Sendable (String?) -> Void) throws(WholeError) {
        let url = try AppLocator.locate(flavor)
        // Opening an app that already runs reopens it, which shows its window: a command never does that. The caller
        // keeps waiting for its socket.
        guard NSRunningApplication.runningApplications(withBundleIdentifier: flavor.appBundleIdentifier).isEmpty else {
            return completion(nil)
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        // Started in the background: the app doesn't open its first-launch onboarding over the user's work.
        configuration.arguments = ["-" + OnboardingRecord.backgroundLaunchKey, "YES"]
        configuration.createsNewApplicationInstance = false
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
            completion(error.map { $0.localizedDescription })
        }
    }
}

/// Finds the app to launch. Runs only when a launch is needed, so a warm call never fails with `app-not-found`.
enum AppLocator {
    /// With `lookingElsewhere`, a CLI inside another app (a Debug CLI asked for the Release app, as doctor asks)
    /// looks the app up with LaunchServices instead of failing.
    static func locate(_ flavor: Flavor, lookingElsewhere: Bool = false) throws(WholeError) -> URL {
        if let executable = executablePath(), let app = enclosingApp(ofExecutable: executable) {
            let found = Bundle(path: app)?.bundleIdentifier
            if found == flavor.appBundleIdentifier { return URL(fileURLWithPath: app) }
            guard lookingElsewhere else {
                throw CLIErrors.appNotFound(flavor, "this whole is inside \(app) (\(found ?? "no bundle ID")).")
            }
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: flavor.appBundleIdentifier) else {
            throw CLIErrors.appNotFound(flavor, "no app with bundle ID \(flavor.appBundleIdentifier).")
        }
        return url
    }

    /// This executable's real path, with symlinks (a PATH symlink, say) resolved.
    static func executablePath() -> String? {
        var size: UInt32 = 0
        _NSGetExecutablePath(nil, &size)
        var buffer = [CChar](repeating: 0, count: Int(size))
        guard _NSGetExecutablePath(&buffer, &size) == 0, let real = realpath(buffer, nil) else { return nil }
        defer { free(real) }
        return String(cString: real)
    }

    /// The nearest enclosing `.app` directory, e.g. `/Applications/Whole.app` for its `Contents/Helpers/whole`.
    static func enclosingApp(ofExecutable path: String) -> String? {
        var components = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        components.removeLast()
        while let last = components.last {
            if last.hasSuffix(".app") { return components.joined(separator: "/") }
            components.removeLast()
        }
        return nil
    }
}
