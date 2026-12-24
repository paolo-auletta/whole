import Foundation

/// The volume capacities `DiskUsage` is built from, in bytes, as Foundation reports them.
public struct VolumeCapacities: Sendable, Equatable {
    /// `volumeTotalCapacity`: the volume's size. On APFS, the size of the container the volume shares.
    public var total: Int64?
    /// `volumeAvailableCapacity`: free space right now (`statfs`'s `f_bavail`, what `df` calls "Avail").
    public var available: Int64?
    /// `volumeAvailableCapacityForImportantUsage`: free space plus what macOS says it would purge for an important
    /// write. Foundation's estimate; Finder's displayed "available" is close to it but can differ.
    public var availableForImportantUsage: Int64?

    public init(total: Int64?, available: Int64?, availableForImportantUsage: Int64?) {
        self.total = total
        self.available = available
        self.availableForImportantUsage = availableForImportantUsage
    }
}

/// Space on the boot volume, in bytes. Available and purgeable are reported separately (docs/research/CLEANING.md).
///
/// **How "purgeable" is derived:** Foundation's important-usage estimate (`volumeAvailableCapacityForImportantUsage`,
/// close to what Finder shows as "available") minus free space
/// (`volumeAvailableCapacity`). macOS doesn't expose a purgeable figure on its own; this is the difference between what
/// it would make room for and what is free now: caches, iCloud files it can evict, and local snapshots.
///
/// **Limits:** it's an estimate from the system's purge service, not a count, and it can move between two reads with
/// nothing written. Local Time Machine snapshots count as purgeable, but on macOS 26 and later they don't always purge
/// (docs/research/CLEANING.md), so the space may not come back when something needs it. Deleting files that a snapshot
/// still holds frees nothing until the snapshot goes. Treat `availableBytes` as the space that is certainly free.
public struct DiskUsage: Sendable, Equatable {
    public var totalBytes: UInt64
    /// Free right now, as `df` shows it. Excludes purgeable space.
    public var availableBytes: UInt64
    /// The important-usage estimate minus `availableBytes`; see the type's doc comment. Nil if Foundation didn't report
    /// a usable estimate.
    public var purgeableBytes: UInt64?

    public init(totalBytes: UInt64, availableBytes: UInt64, purgeableBytes: UInt64?) {
        self.totalBytes = totalBytes
        self.availableBytes = availableBytes
        self.purgeableBytes = purgeableBytes
    }

    /// Nil without a positive total and a non-negative available figure.
    ///
    /// Purgeable is nil when the estimate is unusable: missing, negative, or zero while there's free space (Foundation
    /// returns 0 for some volumes it can't estimate, which would read as "nothing purgeable"). Otherwise it's clamped
    /// at zero: the two figures come from separate reads, so the estimate can briefly be the smaller one.
    public init?(_ capacities: VolumeCapacities) {
        guard let total = capacities.total, total > 0, let available = capacities.available, available >= 0 else {
            return nil
        }
        let free = UInt64(min(available, total))
        let purgeable: UInt64? = capacities.availableForImportantUsage.flatMap { estimate in
            guard estimate > 0 || (estimate == 0 && free == 0) else { return nil }
            // Capped at the total like `free`, so available plus purgeable never exceeds the volume.
            let capped = UInt64(min(estimate, total))
            return capped > free ? capped - free : 0
        }
        self.init(totalBytes: UInt64(total), availableBytes: free, purgeableBytes: purgeable)
    }
}

/// Space on the boot volume from Foundation's volume resource values (`statfs` plus the system's purge estimate).
///
/// **Blocks** for tens of milliseconds (40–80 ms measured on an M4): reading `volumeAvailableCapacityForImportantUsage`
/// waits for the system's purge service. Never call `sample()` on the main thread, and sample at the popover's pace or
/// slower, not on every menu bar tick.
public struct DiskSensor: Sendable {
    /// The read, injectable for tests. Nil if the volume can't be read.
    public struct Calls: Sendable {
        public var capacities: @Sendable (_ path: String) -> VolumeCapacities?

        public init(capacities: @escaping @Sendable (String) -> VolumeCapacities?) {
            self.capacities = capacities
        }

        public static let live = Calls(capacities: readCapacities)
    }

    /// The boot volume. On APFS the sealed system volume and the data volume share one container, so either reports
    /// the same total and free space.
    public static let bootVolume = "/"

    private let path: String
    private let calls: Calls

    public init(path: String = DiskSensor.bootVolume, calls: Calls = .live) {
        self.path = path
        self.calls = calls
    }

    public func sample() -> DiskUsage? {
        calls.capacities(path).flatMap(DiskUsage.init)
    }

    /// Total and free space without the purge estimate (`statfs` alone), so it doesn't block on the purge service.
    /// `availableForImportantUsage` is always nil. Nil if the volume can't be read.
    public static func capacity(path: String = bootVolume) -> VolumeCapacities? {
        let url = URL(fileURLWithPath: path, isDirectory: true)
        guard let values = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey])
        else { return nil }
        return VolumeCapacities(
            total: values.volumeTotalCapacity.map(Int64.init),
            available: values.volumeAvailableCapacity.map(Int64.init), availableForImportantUsage: nil)
    }

    private static func readCapacities(path: String) -> VolumeCapacities? {
        // A fresh URL every time: URL caches resource values per instance.
        let url = URL(fileURLWithPath: path, isDirectory: true)
        let keys: Set<URLResourceKey> = [
            .volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey,
        ]
        guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
        return VolumeCapacities(
            total: values.volumeTotalCapacity.map(Int64.init),
            available: values.volumeAvailableCapacity.map(Int64.init),
            availableForImportantUsage: values.volumeAvailableCapacityForImportantUsage)
    }
}
