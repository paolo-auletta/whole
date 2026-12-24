import AppKit
import CoreGraphics
import WholeKit

/// Feeds `SamplingPolicy` the system's sleep, display, lock, session, Low Power Mode and thermal notifications, on the
/// main thread. Lives as long as the app.
///
/// Subscribe first, then read `currentPolicy()`: a change between the two arrives as an event afterwards, and events
/// only set state, so applying one twice is harmless.
final class SystemEvents: NSObject {
    private let handler: @MainActor (SamplingEvent) -> Void
    private var observers: [(center: NotificationCenter, token: NSObjectProtocol)] = []

    /// The policy for the state the system is in right now. An app launched while the screen is locked (by
    /// `whole status` over SSH, say) or with every display asleep starts paused.
    static func currentPolicy() -> SamplingPolicy {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return SamplingPolicy(
            lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
            thermalState: ProcessInfo.processInfo.thermalState,
            screenLocked: session?["CGSSessionScreenIsLocked"] as? Bool ?? false,
            sessionInactive: session.map { ($0[kCGSessionOnConsoleKey] as? Bool) == false } ?? false,
            displaysAsleep: allDisplaysAsleep())
    }

    /// True when there are online displays and every one of them is asleep, which is what
    /// `screensDidSleepNotification` reports.
    private static func allDisplaysAsleep() -> Bool {
        var displays = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(UInt32(displays.count), &displays, &count) == .success, count > 0 else {
            return false
        }
        return displays.prefix(Int(count)).allSatisfy { CGDisplayIsAsleep($0) != 0 }
    }

    init(handler: @escaping @MainActor (SamplingEvent) -> Void) {
        self.handler = handler
        super.init()
        // `thermalStateDidChangeNotification` is only posted to a process that has read `thermalState` before
        // registering (ProcessInfo docs). `currentPolicy()` reads it again afterwards for the launch state.
        _ = ProcessInfo.processInfo.thermalState
        let workspace = NSWorkspace.shared.notificationCenter
        let centers: [(NotificationCenter, [Notification.Name])] = [
            (
                workspace,
                [
                    NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification,
                    NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification,
                    NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification,
                ]
            ),
            (
                NotificationCenter.default,
                [.NSProcessInfoPowerStateDidChange, ProcessInfo.thermalStateDidChangeNotification]
            ),
        ]
        for (center, names) in centers {
            for name in names {
                let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in
                    MainActor.assumeIsolated {
                        if let event = Self.event(for: name) { handler(event) }
                    }
                }
                observers.append((center, token))
            }
        }
        // AppKit suspends distributed notifications while the app is inactive, and a menu bar app almost always is.
        // `.deliverImmediately` makes lock and unlock arrive anyway; the block-based API has no such option.
        for name in [Self.screenLocked, Self.screenUnlocked] {
            DistributedNotificationCenter.default().addObserver(
                self, selector: #selector(screenLockChanged(_:)), name: name, object: nil,
                suspensionBehavior: .deliverImmediately)
        }
    }

    @objc private func screenLockChanged(_ notification: Notification) {
        if let event = Self.event(for: notification.name) { handler(event) }
    }

    func stop() {
        observers.forEach { $0.center.removeObserver($0.token) }
        observers = []
        DistributedNotificationCenter.default().removeObserver(self)
    }

    private static let screenLocked = Notification.Name("com.apple.screenIsLocked")
    private static let screenUnlocked = Notification.Name("com.apple.screenIsUnlocked")

    private static func event(for name: Notification.Name) -> SamplingEvent? {
        switch name {
        case NSWorkspace.willSleepNotification: .systemWillSleep
        case NSWorkspace.didWakeNotification: .systemDidWake
        case NSWorkspace.screensDidSleepNotification: .displaysDidSleep
        case NSWorkspace.screensDidWakeNotification: .displaysDidWake
        case NSWorkspace.sessionDidResignActiveNotification: .sessionResignedActive
        case NSWorkspace.sessionDidBecomeActiveNotification: .sessionBecameActive
        case screenLocked: .screenLocked
        case screenUnlocked: .screenUnlocked
        // These two arrive on any thread and carry no value: read the current one, on main.
        case .NSProcessInfoPowerStateDidChange: .lowPowerMode(ProcessInfo.processInfo.isLowPowerModeEnabled)
        case ProcessInfo.thermalStateDidChangeNotification: .thermalState(ProcessInfo.processInfo.thermalState)
        default: nil
        }
    }
}
