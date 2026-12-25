import Foundation
import IOKit

/// The XPC interface of the lid helper (`whole-awake-helper`, a launch daemon the app registers with
/// `SMAppService.daemon`): the one thing it does as root is turn the system's `SleepDisabled` setting on while the app
/// holds it, and back off. Only the app, signed the same way (`LidHelperTrust`), may connect. A hold lasts as long as the connection
/// that asked for it: when the app quits or crashes, the helper lets go on its own.
@objc public protocol LidHelperXPC {
    /// Holds the Mac awake with the lid closed for this connection. Replies whether it's held.
    func hold(withReply reply: @escaping @Sendable (Bool) -> Void)
    /// Lets go of this connection's hold. Replies once done.
    func release(withReply reply: @escaping @Sendable () -> Void)
}

/// The lid helper's names, derived from the app's bundle identifier so the Debug and Release apps each have their
/// own: the launchd label, which is also its XPC service, and the plist in `Contents/Library/LaunchDaemons`.
public enum LidHelperIdentity {
    public static func label(appBundleID: String) -> String { "\(appBundleID).awake-helper" }
    public static func plistName(appBundleID: String) -> String { "\(label(appBundleID: appBundleID)).plist" }
}

/// The lid helper's logic, behind its XPC listener: who holds the Mac awake with the lid closed, and the system setting
/// that does it (`pmset disablesleep`, which keeps the Mac from sleeping at all, the lid included).
///
/// - It turns the setting on with the first holder and off with the last, and only ever turns off what it turned on: a
///   `SleepDisabled` someone else set (by hand with `pmset`, or another app) is left as it was.
/// - What it turned on is written down (`marker`) before the setting changes, so if the helper dies holding, the next
///   start (at boot: the daemon runs at load) turns it off again: a crash never leaves the Mac unable to sleep.
/// - While held, leave display power to the app’s display assertion so agents can keep using the desktop.
/// - Letting go with the lid closed puts the Mac to sleep, as closing it would have, unless the lid doesn't cause sleep
///   (an external display in clamshell mode).
///
/// Not thread safe: the helper calls it on one serial queue.
public final class LidSleepGuard {
    public struct Calls {
        public var sleepDisabled: () -> Bool?
        public var setSleepDisabled: (Bool) -> Bool
        /// Whether the lid is closed, and whether that makes the Mac sleep (no external display); nil when unknown.
        public var clamshell: () -> (closed: Bool, causesSleep: Bool)?
        public var sleepNow: () -> Void
        public var markerExists: () -> Bool
        public var writeMarker: () -> Bool
        public var removeMarker: () -> Void

        public init(
            sleepDisabled: @escaping () -> Bool?, setSleepDisabled: @escaping (Bool) -> Bool,
            clamshell: @escaping () -> (closed: Bool, causesSleep: Bool)?, sleepNow: @escaping () -> Void,
            markerExists: @escaping () -> Bool,
            writeMarker: @escaping () -> Bool, removeMarker: @escaping () -> Void
        ) {
            self.sleepDisabled = sleepDisabled
            self.setSleepDisabled = setSleepDisabled
            self.clamshell = clamshell
            self.sleepNow = sleepNow
            self.markerExists = markerExists
            self.writeMarker = writeMarker
            self.removeMarker = removeMarker
        }

        /// The real system, with the marker at `marker`.
        public static func live(marker: URL) -> Calls {
            Calls(
                sleepDisabled: { RootDomain.bool("SleepDisabled") },
                setSleepDisabled: { Pmset.run(["-a", "disablesleep", $0 ? "1" : "0"]) },
                clamshell: {
                    guard let closed = RootDomain.bool("AppleClamshellState") else { return nil }
                    return (closed, RootDomain.bool("AppleClamshellCausesSleep") ?? true)
                },
                sleepNow: { _ = Pmset.run(["sleepnow"]) },
                markerExists: { FileManager.default.fileExists(atPath: marker.path) },
                writeMarker: {
                    try? FileManager.default.createDirectory(
                        at: marker.deletingLastPathComponent(), withIntermediateDirectories: true)
                    return FileManager.default.createFile(
                        atPath: marker.path, contents: Data("held\n".utf8), attributes: [.posixPermissions: 0o644])
                },
                removeMarker: { try? FileManager.default.removeItem(at: marker) }
            )
        }
    }

    private let calls: Calls
    private var holders: Set<Int> = []
    /// Whether the setting is on because this helper turned it on.
    private var owned = false

    public init(calls: Calls) {
        self.calls = calls
    }

    public var isHeld: Bool { !holders.isEmpty }
    public var cleanupPending: Bool { holders.isEmpty && owned }
    private var sleepAfterCleanup = false

    /// Retries a failed restoration without disturbing an active hold.
    public func retryCleanup() {
        guard cleanupPending else { return }
        releaseOwned(sleepIfClosed: sleepAfterCleanup)
    }

    /// At the helper's start: turns off a setting a helper before it turned on and didn't turn off (it crashed, or the
    /// Mac lost power while held).
    public func reconcile() {
        guard calls.markerExists() else { return }
        owned = true
        releaseOwned(sleepIfClosed: false)
    }

    /// Holds for `holder`. True when the Mac is kept awake with the lid closed (by this helper or by a setting already
    /// on).
    public func hold(_ holder: Int) -> Bool {
        if holders.isEmpty {
            if calls.sleepDisabled() == true && !calls.markerExists() {
                // Someone else's setting: rely on it, and never turn it off.
                owned = false
            } else {
                guard calls.writeMarker() else { return false }
                // A failed command may already have changed the setting before timing out.
                owned = true
                guard calls.setSleepDisabled(true) else {
                    releaseOwned(sleepIfClosed: false)
                    return false
                }
            }
        }
        sleepAfterCleanup = false
        holders.insert(holder)
        return true
    }

    /// Lets go for `holder` (its request, or its connection closing). The last one turns the setting off, if this
    /// helper turned it on, and puts the Mac to sleep when its lid is closed.
    public func release(_ holder: Int) {
        guard holders.remove(holder) != nil, holders.isEmpty else { return }
        releaseOwned(sleepIfClosed: true)
    }

    /// Lets go of every holder (daemon `SIGTERM` / unload): restores `SleepDisabled` and removes the marker when owned,
    /// without forcing `sleepnow` unless `sleepIfClosed` is set.
    public func releaseAll(sleepIfClosed: Bool = false) {
        holders.removeAll()
        releaseOwned(sleepIfClosed: sleepIfClosed)
    }

    /// Two bounded pmset attempts on termination; a persistent failure keeps the crash-recovery marker.
    public func shutdown() {
        releaseAll(sleepIfClosed: false)
        retryCleanup()
    }

    private func releaseOwned(sleepIfClosed: Bool) {
        guard owned else { return }
        sleepAfterCleanup = sleepAfterCleanup || sleepIfClosed
        guard calls.setSleepDisabled(false) else { return }
        owned = false
        calls.removeMarker()
        if sleepAfterCleanup, let lid = calls.clamshell(), lid.closed, lid.causesSleep { calls.sleepNow() }
        sleepAfterCleanup = false
    }
}

/// Reads IOPMrootDomain's properties (readable by anyone).
enum RootDomain {
    static func bool(_ key: String) -> Bool? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        let value = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue()
        if let number = value as? NSNumber { return number.boolValue }
        return nil
    }
}

/// `/usr/bin/pmset`, the documented way to change the power settings (the helper runs it as root).
/// Runs through `ChildProcess.output` with a bounded deadline so a wedged `pmset` never hangs the helper.
enum Pmset {
    static let timeout: Duration = .seconds(5)
    static let slot = ChildProcess.Slot()

    static func run(_ arguments: [String]) -> Bool {
        ChildProcess.output("/usr/bin/pmset", arguments, timeout: timeout, limit: 16_384, slot: slot) != nil
    }
}
