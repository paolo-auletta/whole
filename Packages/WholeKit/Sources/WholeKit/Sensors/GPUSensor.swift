import Foundation
import IOKit

/// GPU utilization from the `PerformanceStatistics` dictionary that every IOAccelerator publishes in the I/O Registry
/// (docs/STACK.md, "Metrics APIs"). The same number `ioreg -r -c IOAccelerator` shows. Public API, no entitlement.
public struct GPUSensor: Sendable {
    /// The key Apple Silicon's AGX driver uses for overall GPU busy time, in percent.
    public static let utilizationKey = "Device Utilization %"

    /// The I/O Registry read, injectable for tests.
    public struct Calls: Sendable {
        /// The numeric entries of each accelerator's `PerformanceStatistics`, one dictionary per accelerator. Nil if
        /// the registry can't be read; empty if there is no accelerator (a VM, for example).
        public var performanceStatistics: @Sendable () -> [[String: Int64]]?

        public init(performanceStatistics: @escaping @Sendable () -> [[String: Int64]]?) {
            self.performanceStatistics = performanceStatistics
        }

        public static let live = Calls(performanceStatistics: readPerformanceStatistics)
    }

    private let calls: Calls

    public init(calls: Calls = .live) {
        self.calls = calls
    }

    /// GPU utilization from 0 to 1, or nil when no accelerator reports it. The driver reports a current percentage,
    /// so unlike the CPU there is no baseline to prime.
    public func sample() -> Double? {
        calls.performanceStatistics().flatMap(Self.utilization(from:))
    }

    /// The busiest accelerator's `Device Utilization %` as a share from 0 to 1, clamped. Nil if none reports the key.
    /// Apple Silicon has one accelerator; taking the maximum keeps a second one (if a future Mac has it) from hiding a
    /// busy GPU behind an idle one.
    public static func utilization(from statistics: [[String: Int64]]) -> Double? {
        let percents = statistics.compactMap { $0[utilizationKey] }
        guard let busiest = percents.max() else { return nil }
        return Double(min(max(busiest, 0), 100)) / 100
    }

    private static func readPerformanceStatistics() -> [[String: Int64]]? {
        var iterator: io_iterator_t = 0
        // IOServiceGetMatchingServices consumes the matching dictionary.
        guard
            IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator)
                == KERN_SUCCESS
        else { return nil }
        defer { IOObjectRelease(iterator) }
        var devices: [[String: Int64]] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            let property = IORegistryEntryCreateCFProperty(
                service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)
            guard let statistics = property?.takeRetainedValue() as? [String: Any] else { continue }
            devices.append(statistics.compactMapValues { ($0 as? NSNumber)?.int64Value })
        }
        return devices
    }
}
