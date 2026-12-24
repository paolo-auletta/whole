/// How much of the Monitor popover's tick gauges and segmented disk bar a value fills. The drawing is the app's; the
/// arithmetic is here, so it's tested.
public enum MonitorGauge {
    /// Ticks around each CPU, RAM and GPU gauge.
    public static let ticks = 28
    /// Segments across the disk bar.
    public static let diskSegments = 56

    /// A core at or above this load is saturated: drawn in the warm color, like a high temperature.
    public static let saturatedShare = 0.9

    /// Whether a load from 0 to 1 is saturated. A value that isn't a number isn't.
    public static func isSaturated(_ share: Double) -> Bool {
        share.isFinite && share >= saturatedShare
    }

    /// Ticks lit for a share from 0 to 1, rounded and clamped. None for a missing value: an empty gauge, never a fake
    /// reading.
    public static func litTicks(_ share: Double?, of ticks: Int = MonitorGauge.ticks) -> Int {
        guard let share, share.isFinite, ticks > 0 else { return 0 }
        return Int((min(max(share, 0), 1) * Double(ticks)).rounded())
    }

    /// The ticks or segments lit partway through the fill on open: `progress` from 0 (none) to 1 (all of `lit`),
    /// rounded, so they light one by one and every gauge finishes at the same moment. Out-of-range progress is clamped,
    /// and progress that isn't a number shows the value as it is.
    public static func filling(_ lit: Int, progress: Double) -> Int {
        guard progress.isFinite else { return lit }
        return Int((Double(max(lit, 0)) * min(max(progress, 0), 1)).rounded())
    }

    /// How lit a tick is, 0 to 1, as a ring sweeps on (`progress` from 0 to 1) or back off: each of the `lit` ticks
    /// fades over a soft edge a few ticks wide that travels along them, so all of them are out at 0 and whole at 1.
    public static func sweep(tick: Int, lit: Int, progress: Double) -> Double {
        guard tick >= 0, tick < lit else { return 0 }
        guard progress.isFinite else { return 1 }
        let front = min(max(progress, 0), 1) * (Double(lit) + sweepEdge)
        return min(max((front - Double(tick)) / sweepEdge, 0), 1)
    }

    private static let sweepEdge = 7.0

    /// Where the disk bar's fill on open starts, as a share of its lit segments: filling the whole bar from empty takes
    /// too long, so it starts half full.
    public static let diskFillStart = 0.5

    /// The disk bar's fill for the open's `progress` from 0 to 1: from `diskFillStart` to all of it. Clamped, and a
    /// progress that isn't a number shows it full.
    public static func diskFillProgress(_ progress: Double) -> Double {
        guard progress.isFinite else { return 1 }
        return diskFillStart + (1 - diskFillStart) * min(max(progress, 0), 1)
    }

    /// How the disk bar's segments split between used, purgeable and free space.
    public struct DiskSplit: Sendable, Equatable {
        public var used: Int
        public var purgeable: Int
        public var free: Int

        public init(used: Int, purgeable: Int, free: Int) {
            self.used = used
            self.purgeable = purgeable
            self.free = free
        }

        /// The split partway through the fill on open: the used and purgeable segments light up from the left
        /// (`MonitorGauge.filling`), used first, and the segments not lit yet count as free.
        public func filling(progress: Double) -> DiskSplit {
            let lit = MonitorGauge.filling(used + purgeable, progress: progress)
            let used = min(self.used, lit)
            return DiskSplit(used: used, purgeable: lit - used, free: self.used + self.purgeable + free - lit)
        }
    }

    /// Bytes in use: neither free nor purgeable, as the disk bar's used segments show it. Without a purgeable estimate,
    /// all the space that isn't free.
    public static func usedBytes(_ disk: DiskUsage) -> UInt64 {
        let occupied = disk.totalBytes - min(disk.availableBytes, disk.totalBytes)
        return occupied - min(disk.purgeableBytes ?? 0, occupied)
    }

    /// Segments in proportion to the bytes (largest remainder, so they always add up to `segments`). Any part that
    /// isn't empty gets at least one segment, so a little free space never disappears from the bar. Nil without a
    /// disk reading.
    public static func diskSplit(_ disk: DiskUsage?, segments: Int = MonitorGauge.diskSegments) -> DiskSplit? {
        guard let disk, disk.totalBytes > 0, segments >= 3 else { return nil }
        let free = min(disk.availableBytes, disk.totalBytes)
        let used = usedBytes(disk)
        let purgeable = disk.totalBytes - free - used
        let counts = parts([used, purgeable, free], segments: segments, atLeastOne: true)
        return DiskSplit(used: counts[0], purgeable: counts[1], free: counts[2])
    }

    /// The segments the space to clean takes at the end of the `used` ones: at least one while there's any, so it's
    /// always there to see.
    public static func cleanable(_ bytes: UInt64, of total: UInt64, used: Int, segments: Int) -> Int {
        guard bytes > 0, total > 0, used > 0 else { return 0 }
        return min(max(Int((Double(bytes) / Double(total) * Double(segments)).rounded()), 1), used)
    }

    /// `segments` shared among `bytes` in proportion, by largest remainder, so they always add up to `segments` (none
    /// when every part is empty). With `atLeastOne`, a part with bytes but no segment borrows one from the largest
    /// part while that has more than one, so a small part never disappears.
    public static func parts(_ bytes: [UInt64], segments: Int, atLeastOne: Bool) -> [Int] {
        let total = bytes.reduce(0.0) { $0 + Double($1) }
        guard total > 0, segments > 0 else { return bytes.map { _ in 0 } }
        let shares = bytes.map { Double($0) / total * Double(segments) }
        var counts = shares.map { Int($0) }
        // Hand the segments left over by rounding down to the largest remainders (the first part on a tie).
        let order = shares.indices.sorted {
            let (a, b) = (shares[$0] - Double(counts[$0]), shares[$1] - Double(counts[$1]))
            return a != b ? a > b : $0 < $1
        }
        for index in order.prefix(segments - counts.reduce(0, +)) { counts[index] += 1 }
        guard atLeastOne else { return counts }
        for index in counts.indices where counts[index] == 0 && bytes[index] > 0 {
            guard let largest = counts.indices.max(by: { counts[$0] < counts[$1] }), counts[largest] > 1 else { break }
            counts[largest] -= 1
            counts[index] = 1
        }
        return counts
    }

    /// The segment under `x` in a bar `width` wide of `count` segments `gap` apart, as `SegmentBar` draws it: a point
    /// in a gap belongs to the segment on its left, and one past either end to the end segment. Nil for an empty bar
    /// or one not laid out yet.
    public static func segment(at x: Double, width: Double, count: Int, gap: Double) -> Int? {
        guard count > 0, width > 0, x.isFinite else { return nil }
        let pitch = (width + gap) / Double(count)
        return min(max(Int((x / pitch).rounded(.down)), 0), count - 1)
    }

    /// Consecutive ranges of segments for parts taking `counts` segments each, from the left: what a hover over a bar
    /// finds by index. An empty part gets an empty range where it would start.
    public static func ranges(_ counts: [Int]) -> [Range<Int>] {
        var start = 0
        return counts.map { count in
            defer { start += max(count, 0) }
            return start..<(start + max(count, 0))
        }
    }
}
