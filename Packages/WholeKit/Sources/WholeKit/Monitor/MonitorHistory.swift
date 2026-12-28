/// The last few values of one reading, oldest first, each with when it was recorded, for the popover's trends.
///
/// A fixed-size ring buffer: appending never grows it past `capacity`, and its storage is allocated once. With a
/// `maxAge`, it also drops values recorded longer than that before the newest one, so a trend covers the same stretch of
/// time whatever the clock's interval. A missing reading (a failed read, or the gap left by a pause) is stored as nil
/// and drawn as a break in the line, never as a fake zero. The times let a chart place values on a real time axis: the
/// clock's interval changes (3 s, 1 s with a trend open, longer when slowed), so slots alone would stretch some
/// stretches of time and squeeze others.
public struct MonitorHistory: Sendable, Equatable {
    /// Equal when they hold the same values recorded at the same times, in the same order, wherever the ring buffer
    /// starts: the same values on another time axis draw another chart.
    public static func == (lhs: MonitorHistory, rhs: MonitorHistory) -> Bool {
        lhs.capacity == rhs.capacity && lhs.maxAge == rhs.maxAge && lhs.values == rhs.values
            && lhs.times == rhs.times
    }

    /// One minute at a trend's 1 s interval.
    public static let defaultCapacity = 60

    public let capacity: Int
    /// How much older than the newest value a value may be before it's dropped. Nil keeps `capacity` values, however
    /// old.
    public let maxAge: Duration?
    /// Allocated once, at `capacity`. Only the `count` slots from `head` on hold values; the rest are stale.
    private var storage: [Double?]
    /// When each value in `storage` was recorded, at the same index.
    private var stamps: [ContinuousClock.Instant]
    /// Where the oldest value is.
    private var head = 0
    public private(set) var count = 0

    public init(capacity: Int = MonitorHistory.defaultCapacity, maxAge: Duration? = nil) {
        precondition(capacity > 0, "A history needs room for at least one value")
        self.capacity = capacity
        self.maxAge = maxAge
        storage = Array(repeating: nil, count: capacity)
        stamps = Array(repeating: .now, count: capacity)  // Placeholders: never read before they're written.
    }

    public var isEmpty: Bool { count == 0 }

    /// Adds a value recorded at `time`, dropping the oldest one when full and any older than `maxAge` before `time`.
    /// A non-finite value is stored as a gap.
    public mutating func append(_ value: Double?, at time: ContinuousClock.Instant = .now) {
        if let maxAge {
            while count > 0, time - stamps[head] > maxAge { dropOldest() }
        }
        if count == capacity { dropOldest() }
        let index = slot(count)
        storage[index] = value.flatMap { $0.isFinite ? $0 : nil }
        stamps[index] = time
        count += 1
    }

    /// Adds a break, unless the history is empty or already ends with one.
    public mutating func appendGap(at time: ContinuousClock.Instant = .now) {
        guard count > 0, storage[slot(count - 1)] != nil else { return }
        append(nil, at: time)
    }

    private mutating func dropOldest() {
        head = (head + 1) % capacity
        count -= 1
    }

    /// When the oldest value present was recorded, without copying the history: gaps (failed reads, pauses) don't
    /// count, so a chart's time axis spans readings there are. Nil when there are none.
    public var firstTime: ContinuousClock.Instant? {
        (0..<count).first { storage[slot($0)] != nil }.map { stamps[slot($0)] }
    }

    /// When the newest value present was recorded. Gaps don't count, so the time caption ages from the last reading
    /// when a sensor stops answering. Nil when there are none.
    public var lastTime: ContinuousClock.Instant? {
        (0..<count).last { storage[slot($0)] != nil }.map { stamps[slot($0)] }
    }

    /// The time axis the charts of one trend share: from the oldest to the newest value present in any of
    /// `histories`. Nil when none has a value.
    public static func domain(of histories: [MonitorHistory]) -> ClosedRange<ContinuousClock.Instant>? {
        guard let first = histories.compactMap(\.firstTime).min(), let last = histories.compactMap(\.lastTime).max()
        else { return nil }
        return first...last
    }

    /// Where a chart's crosshair snaps for a pointer at `time`: when the reading nearest to it was recorded, among the
    /// values present in any of `histories` (the charts of one trend) and recorded within `window` (the part of the
    /// time axis shown). Gaps don't count, so the crosshair always sits on a reading. Nil when there's none.
    public static func nearestReading(
        to time: ContinuousClock.Instant, in histories: [MonitorHistory],
        within window: ClosedRange<ContinuousClock.Instant>
    ) -> ContinuousClock.Instant? {
        var nearest: ContinuousClock.Instant?
        for history in histories {
            for index in 0..<history.count where history.storage[history.slot(index)] != nil {
                let stamp = history.stamps[history.slot(index)]
                guard window.contains(stamp) else { continue }
                if let best = nearest, distance(best, time) <= distance(stamp, time) { continue }
                nearest = stamp
            }
        }
        return nearest
    }

    /// This history's reading at a moment the crosshair snapped to (`nearestReading`): the value recorded nearest to
    /// `time`, and when, if it was recorded within `tolerance` of it. The charts of one trend record a tick's values a
    /// few milliseconds apart, so the tolerance matches them up. Nil when that value is missing (a gap: shown as
    /// missing, never as a borrowed reading) or nothing was recorded that close.
    public func reading(near time: ContinuousClock.Instant, tolerance: Duration) -> (
        time: ContinuousClock.Instant, value: Double
    )? {
        var nearest: Int?
        for index in 0..<count {
            let stamp = stamps[slot(index)]
            if let best = nearest, Self.distance(stamps[slot(best)], time) <= Self.distance(stamp, time) { continue }
            nearest = index
        }
        guard let nearest, Self.distance(stamps[slot(nearest)], time) <= tolerance else { return nil }
        return storage[slot(nearest)].map { (stamps[slot(nearest)], $0) }
    }

    private static func distance(_ a: ContinuousClock.Instant, _ b: ContinuousClock.Instant) -> Duration {
        a > b ? a - b : b - a
    }

    /// The time under a pointer at `position` across a chart (0 at the left, 1 at the right) whose time axis is
    /// `domain`. On an axis with no width (a single moment, drawn at the right edge), the pointer has to be within
    /// `reach` (a share of the width) of that edge; anywhere else nothing is under it, so nil.
    public static func time(
        at position: Double, reach: Double, in domain: ClosedRange<ContinuousClock.Instant>
    ) -> ContinuousClock.Instant? {
        let span = domain.upperBound - domain.lowerBound
        guard span > .zero else { return 1 - position <= reach ? domain.upperBound : nil }
        return domain.lowerBound + span * min(max(position, 0), 1)
    }

    /// Where the `index`th value, oldest first, sits in the ring buffer.
    private func slot(_ index: Int) -> Int {
        (head + index) % capacity
    }

    public mutating func removeAll() {
        head = 0
        count = 0
    }

    /// When each value was recorded, oldest first, matching `values`.
    public var times: [ContinuousClock.Instant] {
        (0..<count).map { stamps[slot($0)] }
    }

    /// The values there are, gaps left out.
    private var present: [Double] {
        (0..<count).compactMap { storage[slot($0)] }
    }

    /// The average of the readings currently visible. The buffer may still hold an older sample for
    /// drawing the line at the left edge, or stale data if sampling has stopped.
    public func mean(in window: ClosedRange<ContinuousClock.Instant>) -> Double? {
        var sum = 0.0
        var readings = 0
        for offset in 0..<count {
            let index = slot(offset)
            guard window.contains(stamps[index]), let value = storage[index] else { continue }
            sum += value
            readings += 1
        }
        return readings > 0 ? sum / Double(readings) : nil
    }

    /// The lowest, highest and mean of the values present, for a trend's caption. Nil when there are none.
    public var summary: (low: Double, high: Double, mean: Double)? {
        let present = self.present
        guard let low = present.min(), let high = present.max() else { return nil }
        return (low, high, present.reduce(0, +) / Double(present.count))
    }

    /// Oldest first.
    public var values: [Double?] {
        (0..<count).map { storage[slot($0)] }
    }

    /// The smallest range that holds every value, widened symmetrically to at least `minimumSpan`, so a flat line
    /// doesn't fill the sparkline with noise. Nil when there are no values.
    public func range(minimumSpan: Double = 0) -> ClosedRange<Double>? {
        let present = self.present
        guard let low = present.min(), let high = present.max() else { return nil }
        let missing = max(0, minimumSpan - (high - low))
        return (low - missing / 2)...(high + missing / 2)
    }

    /// `range(minimumSpan:)` rounded out to multiples of `step`, for a chart's value scale: a temperature chart is
    /// at least 10 °C tall, in steps of 5 °C. Nil when there are no values.
    public func fittedRange(minimumSpan: Double, step: Double) -> ClosedRange<Double>? {
        guard let range = range(minimumSpan: minimumSpan), step > 0 else { return nil }
        return (range.lowerBound / step).rounded(.down) * step...(range.upperBound / step).rounded(.up) * step
    }
}
