import Foundation

/// How often the app's one shared sampling clock ticks, and when it stops (docs/STACK.md, "Sampling").
///
/// The app owns the timer and feeds this type the events it observes: popovers and the trends inside them, sleep,
/// display sleep, screen lock, session switches, Low Power Mode and thermal state. This type only decides the schedule.
///
/// - Every 3 s while only the menu bar's values or a popover's overview are visible, and every second while a trend is
///   open: a trend's chart and per-core detail are the one view that wants more than a glance. Only the open trend's
///   metric is read that often; everything else keeps the 3 s base (`cadence`, and `MonitorState.beginTick`), so
///   there is still one clock.
/// - Paused while the system or the displays sleep, the screen is locked, or another user has the console: nobody can
///   see the values, and each title change costs energy (docs/research/IDLE-COST.md).
/// - Slower under Low Power Mode or a `serious` thermal state, and slower again under `critical`.
public struct SamplingPolicy: Sendable, Equatable {
    /// Interval while no trend is open: the menu bar's values, and a popover's overview.
    public static let idleInterval: Duration = .seconds(3)
    /// Interval while a trend is open in a popover. Only that trend's metric is read this often.
    public static let trendInterval: Duration = .seconds(1)

    public private(set) var openPopovers = 0
    /// Trends open in the open popovers. Only counted while a popover is open, and back to zero when the last one
    /// closes: a trend lives in a popover.
    public private(set) var openTrends = 0
    public private(set) var systemAsleep = false
    public private(set) var displaysAsleep = false
    public private(set) var screenLocked = false
    public private(set) var sessionInactive = false
    public private(set) var lowPowerMode: Bool
    public private(set) var thermalState: ProcessInfo.ThermalState

    /// The states at launch. System sleep starts false because a sleeping Mac doesn't launch apps.
    public init(
        lowPowerMode: Bool = false, thermalState: ProcessInfo.ThermalState = .nominal, screenLocked: Bool = false,
        sessionInactive: Bool = false, displaysAsleep: Bool = false
    ) {
        self.lowPowerMode = lowPowerMode
        self.thermalState = thermalState
        self.screenLocked = screenLocked
        self.sessionInactive = sessionInactive
        self.displaysAsleep = displaysAsleep
    }

    // MARK: Schedule

    /// The clock's interval: the cadence's `focused` interval. Paused while any pause reason holds.
    public var schedule: SamplingSchedule {
        cadence.map { .every($0.focused) } ?? .paused
    }

    /// How often the open trend's metric and everything else are read, backed off together. Without an open trend
    /// both are the base (3 s; 6 s reduced, 10 s minimal); with one, the focused interval is 1 s (2 s, 5 s). Nil while
    /// paused.
    public var cadence: SamplingCadence? {
        guard pauseReasons.isEmpty else { return nil }
        let (base, trend): (Duration, Duration) =
            switch backoff {
            case .none: (Self.idleInterval, Self.trendInterval)
            case .reduced: (.seconds(6), .seconds(2))
            case .minimal: (.seconds(10), .seconds(5))
            }
        return SamplingCadence(focused: openTrends > 0 ? trend : base, base: base)
    }

    /// Nil while paused.
    public var interval: Duration? {
        if case .every(let interval) = schedule { interval } else { nil }
    }

    /// About 10% of the interval, so the system can coalesce the timer with other wakeups. Nil while paused.
    public var leeway: Duration? { interval.map { $0 / 10 } }

    /// Why the clock is paused, in a stable order. Empty while it runs.
    public var pauseReasons: [SamplingReason] {
        var reasons: [SamplingReason] = []
        if systemAsleep { reasons.append(.systemSleep) }
        if displaysAsleep { reasons.append(.displaySleep) }
        if screenLocked { reasons.append(.screenLocked) }
        if sessionInactive { reasons.append(.sessionInactive) }
        return reasons
    }

    /// Why the clock runs slower than normal, in a stable order. Reported even while paused, since it still applies
    /// on resume.
    public var slowReasons: [SamplingReason] {
        var reasons: [SamplingReason] = []
        if lowPowerMode { reasons.append(.lowPowerMode) }
        switch thermalState {
        case .serious: reasons.append(.thermalSerious)
        case .critical: reasons.append(.thermalCritical)
        default: break
        }
        return reasons
    }

    private enum Backoff { case none, reduced, minimal }

    private var backoff: Backoff {
        if thermalState == .critical { return .minimal }
        if lowPowerMode || thermalState == .serious { return .reduced }
        return .none
    }

    // MARK: Events

    /// Applies one event and says how the schedule changed, so the app reschedules only when it must and re-primes
    /// its sensors on `resumed`. Events are idempotent, except popovers and trends, which are counted.
    @discardableResult
    public mutating func handle(_ event: SamplingEvent) -> SamplingTransition {
        let before = schedule
        switch event {
        case .popoverOpened: openPopovers += 1
        // An unmatched close is ignored, so a duplicate event can't leave the clock fast or the count negative.
        case .popoverClosed:
            openPopovers = max(0, openPopovers - 1)
            if openPopovers == 0 { openTrends = 0 }  // Even if its trend's close never came.
        // Outside a popover there's nothing to show a trend in, so it can't leave the clock fast.
        case .trendOpened: if openPopovers > 0 { openTrends += 1 }
        case .trendClosed: openTrends = max(0, openTrends - 1)
        case .systemWillSleep: systemAsleep = true
        case .systemDidWake: systemAsleep = false
        case .displaysDidSleep: displaysAsleep = true
        case .displaysDidWake: displaysAsleep = false
        case .screenLocked: screenLocked = true
        case .screenUnlocked: screenLocked = false
        case .sessionResignedActive: sessionInactive = true
        case .sessionBecameActive: sessionInactive = false
        case .lowPowerMode(let enabled): lowPowerMode = enabled
        case .thermalState(let state): thermalState = state
        }
        return SamplingTransition(from: before, to: schedule)
    }
}

public enum SamplingSchedule: Sendable, Equatable {
    case paused
    case every(Duration)
}

/// The two rates the one clock serves. The clock ticks every `focused`; the open trend's metric is read on every tick,
/// and every other value once `base` has passed since its last read (`MonitorState.beginTick`). With no trend open
/// the two are equal.
public struct SamplingCadence: Sendable, Equatable {
    /// The clock's interval, and the open trend's metric's.
    public var focused: Duration
    /// Everything else's interval: the menu bar title (unless the CPU trend is open), the other gauges and their trends.
    public var base: Duration

    public init(focused: Duration, base: Duration) {
        self.focused = focused
        self.base = base
    }
}

/// What the app observed. Each pair maps to one system notification (see `SystemEvents` in the app target).
public enum SamplingEvent: Sendable, Equatable {
    case popoverOpened, popoverClosed
    /// A popover's trend (its chart and detail) opened or closed. Switching from one trend to another is neither: the
    /// clock's interval doesn't depend on which metric is open, only `MonitorState`'s choice of what each tick reads.
    case trendOpened, trendClosed
    /// `NSWorkspace.willSleepNotification` / `didWakeNotification`.
    case systemWillSleep, systemDidWake
    /// `NSWorkspace.screensDidSleepNotification` / `screensDidWakeNotification`.
    case displaysDidSleep, displaysDidWake
    /// The `com.apple.screenIsLocked` / `com.apple.screenIsUnlocked` distributed notifications.
    case screenLocked, screenUnlocked
    /// `NSWorkspace.sessionDidResignActiveNotification` / `sessionDidBecomeActiveNotification` (fast user switching).
    case sessionResignedActive, sessionBecameActive
    case lowPowerMode(Bool)
    case thermalState(ProcessInfo.ThermalState)
}

public enum SamplingTransition: Sendable, Equatable {
    /// Same schedule: leave the timer alone.
    case unchanged
    /// Running at a new interval.
    case rescheduled
    /// Stop the timer.
    case paused
    /// Running again after a pause. Re-prime delta-based sensors first, or the first value averages the whole pause.
    case resumed

    init(from before: SamplingSchedule, to after: SamplingSchedule) {
        switch (before, after) {
        case _ where before == after: self = .unchanged
        case (.paused, _): self = .resumed
        case (_, .paused): self = .paused
        default: self = .rescheduled
        }
    }
}

/// Why sampling is paused or slowed, as reported by `whole status` (docs/CLI.md). Extensible: readers treat an
/// unknown value as opaque.
public enum SamplingReason: String, Sendable, Equatable, Codable, CaseIterable {
    case systemSleep
    case displaySleep
    case screenLocked
    case sessionInactive
    case lowPowerMode
    case thermalSerious
    case thermalCritical
}
