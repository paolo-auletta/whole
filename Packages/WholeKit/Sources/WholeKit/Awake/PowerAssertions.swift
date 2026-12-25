import Foundation
import IOKit.ps
import IOKit.pwr_mgt
import notify

/// The power assertions Keep awake holds while it runs: one that keeps the Mac from sleeping when idle and one that
/// keeps the display on, named so `pmset -g assertions` says who holds them. They're released when Keep awake stops,
/// and by the system when the app exits for any reason, so a crash can't leave the Mac awake. A user's own sleep (the
/// Apple menu, the power button) and closing the lid still put it to sleep: only the lid helper keeps it awake with
/// the lid closed (`LidSleepHolding`).
public struct PowerAssertions: Sendable {
    /// Takes the assertions, or nil when the system refused one (none is kept then).
    public var take: @Sendable (_ reason: String) -> [UInt32]?
    public var release: @Sendable ([UInt32]) -> Void

    public init(
        take: @escaping @Sendable (_ reason: String) -> [UInt32]?, release: @escaping @Sendable ([UInt32]) -> Void
    ) {
        self.take = take
        self.release = release
    }

    public static let live = PowerAssertions(
        take: { reason in
            var ids: [UInt32] = []
            for type in [kIOPMAssertPreventUserIdleSystemSleep, kIOPMAssertPreventUserIdleDisplaySleep] {
                var id = IOPMAssertionID(0)
                let result = IOPMAssertionCreateWithName(
                    type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), reason as CFString, &id)
                guard result == kIOReturnSuccess else {
                    ids.forEach { IOPMAssertionRelease($0) }
                    return nil
                }
                ids.append(id)
            }
            return ids
        },
        release: { ids in ids.forEach { IOPMAssertionRelease($0) } }
    )
}

/// The power source now: whether the Mac runs on its battery, and the battery's charge in percent (nil without one).
public struct PowerSource: Sendable, Equatable {
    public var onBattery: Bool
    public var batteryPercent: Int?

    public init(onBattery: Bool, batteryPercent: Int?) {
        self.onBattery = onBattery
        self.batteryPercent = batteryPercent
    }

    /// Below this charge on battery, the lid helper lets the Mac sleep again (`KeepAwakeCoordinator`): a Mac kept
    /// awake in a closed bag shouldn't run itself flat.
    public static let lowBatteryPercent = 10

    public var isLow: Bool { onBattery && (batteryPercent ?? 100) <= Self.lowBatteryPercent }

    /// Whether this Mac has a lid to close: macOS reports its state only on a laptop.
    public static func hasLid() -> Bool {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return false }
        defer { IOObjectRelease(root) }
        return IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, nil, 0) != nil
    }

    /// Reads it from IOKit's power sources (a cheap call, no I/O): nil when it can't be read.
    public static func read() -> PowerSource? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return nil }
        let type = IOPSGetProvidingPowerSourceType(blob)?.takeUnretainedValue() as String?
        let onBattery = type == kIOPMBatteryPowerKey
        var percent: Int?
        if let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] {
            for source in list {
                guard
                    let description = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue()
                        as? [String: Any],
                    description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                    let current = description[kIOPSCurrentCapacityKey] as? Int,
                    let max = description[kIOPSMaxCapacityKey] as? Int, max > 0
                else { continue }
                percent = Int((Double(current) / Double(max) * 100).rounded())
            }
        }
        return PowerSource(onBattery: onBattery, batteryPercent: percent)
    }
}

/// Calls `onChange` on the main queue whenever the power source changes (plugged in, unplugged, a percent of charge),
/// through Darwin's notify dispatch API (`kIOPSNotifyPowerSource`): no timer, no polling, works during menu tracking,
/// and `notify_cancel` is thread-safe from any thread in `deinit`.
public final class PowerSourceWatcher: @unchecked Sendable {
    private var token: Int32 = NOTIFY_TOKEN_INVALID

    public init(onChange: @escaping @Sendable () -> Void) {
        var registered: Int32 = NOTIFY_TOKEN_INVALID
        let status = notify_register_dispatch(kIOPSNotifyPowerSource, &registered, DispatchQueue.main) { _ in
            onChange()
        }
        if status == NOTIFY_STATUS_OK { token = registered }
    }

    deinit {
        if token != NOTIFY_TOKEN_INVALID { notify_cancel(token) }
    }
}
