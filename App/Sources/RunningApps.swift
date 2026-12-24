import AppKit
import WholeKit

/// The AppKit side of the consumers list and Quit (`ProcessTable` in WholeKit, which stays free of AppKit so the CLI
/// doesn't load it): the running apps, each with its own `NSRunningApplication` (`AppHandle`), the only thing a quit
/// is sent to. No logic here: which apps Whole offers to quit, and the checks before a quit, are `QuitRules` and
/// `AppQuitter`.
///
/// One table, one sampler and one quitter for the app: the popover's drawer and the `whole sys consumers` / `whole sys
/// quit` requests share them, so their reads queue on one serial queue.
nonisolated enum RunningApps {
    static let table = ProcessTable.live(apps: list, ownBundleID: Bundle.main.bundleIdentifier)
    static let sampler = ConsumerSampler(table: table)
    static let quitter = AppQuitter(table: table)

    /// `NSWorkspace.runningApplications`, described. `NSRunningApplication`'s properties are thread-safe (AppKit
    /// returns them atomically), so this runs on the sampler's queue, never the main thread.
    @Sendable static func list() -> [RunningApp] {
        NSWorkspace.shared.runningApplications.compactMap { AppHandle(app: $0).describe() }
    }

    /// One app's own `NSRunningApplication`, kept by a row or a plan. A quit goes to this instance, which AppKit
    /// addresses by its launch, never by a pid looked up again, so a pid reused by another process can't receive it.
    final class AppHandle: RunningAppHandle, @unchecked Sendable {
        // `NSRunningApplication` is thread-safe and never changes which app it is.
        let app: NSRunningApplication

        init(app: NSRunningApplication) {
            self.app = app
        }

        func describe() -> RunningApp? {
            let pid = app.processIdentifier
            guard !app.isTerminated, pid > 0 else { return nil }
            return RunningApp(
                pid: pid, bundleID: app.bundleIdentifier,
                bundlePath: app.bundleURL?.standardizedFileURL.path, name: app.localizedName,
                policy: RunningApps.policy(app.activationPolicy), handle: self)
        }

        var isTerminated: Bool { app.isTerminated }

        /// `NSRunningApplication.terminate()`: the normal quit, as the app's Quit menu item. Never `forceTerminate()`.
        func terminate() -> Bool { app.terminate() }
    }

    private static func policy(_ policy: NSApplication.ActivationPolicy) -> RunningApp.Policy {
        switch policy {
        case .regular: .regular
        case .accessory: .accessory
        case .prohibited: .prohibited
        @unknown default: .prohibited
        }
    }
}
