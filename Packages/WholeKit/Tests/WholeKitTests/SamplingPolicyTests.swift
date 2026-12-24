import Foundation
import Testing
import WholeKit

@Suite struct SamplingPolicyTests {
    // MARK: Popovers and trends

    @Test func idleIntervalIsThreeSeconds() {
        let policy = SamplingPolicy()
        #expect(policy.schedule == .every(.seconds(3)))
        #expect(policy.leeway == .milliseconds(300))
        #expect(policy.pauseReasons.isEmpty)
        #expect(policy.slowReasons.isEmpty)
    }

    /// The popover's overview is a glance, like the menu bar: it doesn't speed the clock up.
    @Test func anOpenPopoverKeepsThreeSeconds() {
        var policy = SamplingPolicy()
        #expect(policy.handle(.popoverOpened) == .unchanged)
        #expect(policy.interval == .seconds(3))
        #expect(policy.openPopovers == 1)
        #expect(policy.handle(.popoverClosed) == .unchanged)
    }

    @Test func anOpenTrendSamplesEverySecondAndCloseRestoresThree() {
        var policy = SamplingPolicy()
        policy.handle(.popoverOpened)
        #expect(policy.handle(.trendOpened) == .rescheduled)
        #expect(policy.interval == .seconds(1))
        #expect(policy.leeway == .milliseconds(100))
        #expect(policy.handle(.trendClosed) == .rescheduled)
        #expect(policy.interval == .seconds(3))
        #expect(policy.openPopovers == 1 && policy.openTrends == 0)
    }

    /// The clock ticks at the cadence's `focused` interval. Without a trend it equals the base; with one, the open
    /// trend's metric gets 1 s and everything else keeps the 3 s base. Switching trends isn't an event: the cadence
    /// doesn't depend on which metric is open.
    @Test func cadenceSplitsTheFocusedMetricFromTheRest() {
        var policy = SamplingPolicy()
        #expect(policy.cadence == SamplingCadence(focused: .seconds(3), base: .seconds(3)))
        policy.handle(.popoverOpened)
        #expect(policy.cadence == SamplingCadence(focused: .seconds(3), base: .seconds(3)))
        policy.handle(.trendOpened)
        #expect(policy.cadence == SamplingCadence(focused: .seconds(1), base: .seconds(3)))
        #expect(policy.schedule == .every(.seconds(1)))
        policy.handle(.trendClosed)
        #expect(policy.cadence == SamplingCadence(focused: .seconds(3), base: .seconds(3)))
        policy.handle(.screenLocked)
        #expect(policy.cadence == nil && policy.schedule == .paused)
    }

    @Test func staysFastUntilTheLastTrendCloses() {
        var policy = SamplingPolicy()
        policy.handle(.popoverOpened)
        policy.handle(.popoverOpened)
        policy.handle(.trendOpened)
        #expect(policy.handle(.trendOpened) == .unchanged)
        #expect(policy.handle(.trendClosed) == .unchanged)
        #expect(policy.interval == .seconds(1))
        policy.handle(.trendClosed)
        #expect(policy.interval == .seconds(3))
    }

    @Test func unmatchedClosesAreIgnored() {
        var policy = SamplingPolicy()
        #expect(policy.handle(.popoverClosed) == .unchanged)
        #expect(policy.handle(.trendClosed) == .unchanged)
        #expect(policy.openPopovers == 0 && policy.openTrends == 0)
        policy.handle(.popoverOpened)
        policy.handle(.trendOpened)
        #expect(policy.interval == .seconds(1))
    }

    /// A trend lives in a popover: one can't open without a popover, and closing the last popover closes its trends,
    /// even if their close never came, so a lost event can't leave the clock fast.
    @Test func trendsNeedAnOpenPopover() {
        var policy = SamplingPolicy()
        #expect(policy.handle(.trendOpened) == .unchanged)
        #expect(policy.openTrends == 0 && policy.interval == .seconds(3))
        policy.handle(.popoverOpened)
        policy.handle(.trendOpened)
        #expect(policy.handle(.popoverClosed) == .rescheduled)
        #expect(policy.openTrends == 0 && policy.interval == .seconds(3))
        #expect(policy.handle(.trendClosed) == .unchanged)  // The late close is unmatched.
    }

    // MARK: Pauses

    @Test(arguments: [
        (SamplingEvent.systemWillSleep, SamplingEvent.systemDidWake, SamplingReason.systemSleep),
        (.displaysDidSleep, .displaysDidWake, .displaySleep),
        (.screenLocked, .screenUnlocked, .screenLocked),
        (.sessionResignedActive, .sessionBecameActive, .sessionInactive),
    ])
    func pausesAndResumes(pause: SamplingEvent, resume: SamplingEvent, reason: SamplingReason) {
        var policy = SamplingPolicy()
        #expect(policy.handle(pause) == .paused)
        #expect(policy.schedule == .paused)
        #expect(policy.interval == nil)
        #expect(policy.leeway == nil)
        #expect(policy.pauseReasons == [reason])
        #expect(policy.handle(pause) == .unchanged)  // A repeated event changes nothing.
        #expect(policy.handle(resume) == .resumed)
        #expect(policy.schedule == .every(.seconds(3)))
        #expect(policy.pauseReasons.isEmpty)
        #expect(policy.handle(resume) == .unchanged)
    }

    @Test func staysPausedUntilEveryReasonClears() {
        // Lock, then the displays sleep, then the Mac sleeps; wake and unlock in the usual order.
        var policy = SamplingPolicy()
        #expect(policy.handle(.screenLocked) == .paused)
        #expect(policy.handle(.displaysDidSleep) == .unchanged)
        #expect(policy.handle(.systemWillSleep) == .unchanged)
        #expect(policy.pauseReasons == [.systemSleep, .displaySleep, .screenLocked])
        #expect(policy.handle(.systemDidWake) == .unchanged)
        #expect(policy.handle(.displaysDidWake) == .unchanged)
        #expect(policy.schedule == .paused)
        #expect(policy.handle(.screenUnlocked) == .resumed)
        #expect(policy.interval == .seconds(3))
    }

    @Test func pauseWinsOverAnOpenTrend() {
        var policy = SamplingPolicy()
        policy.handle(.popoverOpened)
        policy.handle(.trendOpened)
        #expect(policy.handle(.screenLocked) == .paused)
        #expect(policy.handle(.screenUnlocked) == .resumed)
        #expect(policy.interval == .seconds(1))
    }

    @Test func wakeWithoutSleepIsHarmless() {
        var policy = SamplingPolicy()
        #expect(policy.handle(.systemDidWake) == .unchanged)
        #expect(policy.handle(.screenUnlocked) == .unchanged)
        #expect(policy.schedule == .every(.seconds(3)))
    }

    @Test func launchingWhileLockedStartsPaused() {
        let policy = SamplingPolicy(screenLocked: true)
        #expect(policy.schedule == .paused)
        #expect(policy.pauseReasons == [.screenLocked])
        #expect(SamplingPolicy(sessionInactive: true).pauseReasons == [.sessionInactive])
        var asleep = SamplingPolicy(displaysAsleep: true)
        #expect(asleep.pauseReasons == [.displaySleep])
        #expect(asleep.handle(.displaysDidWake) == .resumed)
    }

    // MARK: Back-off

    @Test func lowPowerModeSlowsToSixSecondsAndTwoWithATrend() {
        var policy = SamplingPolicy()
        #expect(policy.handle(.lowPowerMode(true)) == .rescheduled)
        #expect(policy.interval == .seconds(6))
        #expect(policy.leeway == .milliseconds(600))
        #expect(policy.slowReasons == [.lowPowerMode])
        policy.handle(.popoverOpened)
        #expect(policy.interval == .seconds(6))
        policy.handle(.trendOpened)
        #expect(policy.interval == .seconds(2))
        #expect(policy.cadence == SamplingCadence(focused: .seconds(2), base: .seconds(6)))
        policy.handle(.popoverClosed)
        #expect(policy.handle(.lowPowerMode(false)) == .rescheduled)
        #expect(policy.interval == .seconds(3))
        #expect(policy.slowReasons.isEmpty)
    }

    @Test(arguments: [
        (ProcessInfo.ThermalState.nominal, Duration.seconds(3), Duration.seconds(1), [SamplingReason]()),
        (.fair, .seconds(3), .seconds(1), []),
        (.serious, .seconds(6), .seconds(2), [.thermalSerious]),
        (.critical, .seconds(10), .seconds(5), [.thermalCritical]),
    ])
    func thermalStateBacksOff(
        state: ProcessInfo.ThermalState, idle: Duration, trend: Duration, reasons: [SamplingReason]
    ) {
        var policy = SamplingPolicy()
        policy.handle(.thermalState(state))
        #expect(policy.interval == idle)
        #expect(policy.cadence == SamplingCadence(focused: idle, base: idle))
        #expect(policy.slowReasons == reasons)
        policy.handle(.popoverOpened)
        #expect(policy.interval == idle)
        policy.handle(.trendOpened)
        #expect(policy.interval == trend)
        // Only the open trend's metric follows the faster clock; the rest keep the backed-off base.
        #expect(policy.cadence == SamplingCadence(focused: trend, base: idle))
    }

    @Test func criticalThermalOutranksLowPowerMode() {
        var policy = SamplingPolicy(lowPowerMode: true, thermalState: .critical)
        #expect(policy.interval == .seconds(10))
        #expect(policy.slowReasons == [.lowPowerMode, .thermalCritical])
        #expect(policy.handle(.thermalState(.nominal)) == .rescheduled)
        #expect(policy.interval == .seconds(6))  // Low Power Mode still applies.
    }

    @Test func backOffChangesWhilePausedApplyOnResume() {
        var policy = SamplingPolicy()
        policy.handle(.screenLocked)
        #expect(policy.handle(.lowPowerMode(true)) == .unchanged)
        #expect(policy.slowReasons == [.lowPowerMode])
        #expect(policy.handle(.screenUnlocked) == .resumed)
        #expect(policy.interval == .seconds(6))
    }
}

@Suite struct SamplingStatusTests {
    @Test func reportsRunningSlowedAndPaused() {
        let box = CPUSampleBox()
        #expect(box.sampling == .init(state: .running, intervalSeconds: 3, reasons: [], samples: 0))

        box.record(CPUSample(sampledAt: Date(), load: 0.1))
        box.record(CPUSample(sampledAt: Date(), load: 0.2))
        var policy = SamplingPolicy(lowPowerMode: true)
        box.update(from: policy)
        #expect(box.sampling == .init(state: .slowed, intervalSeconds: 6, reasons: ["lowPowerMode"], samples: 2))

        policy.handle(.screenLocked)
        box.update(from: policy)
        #expect(
            box.sampling
                == .init(state: .paused, intervalSeconds: nil, reasons: ["screenLocked", "lowPowerMode"], samples: 2))
    }

    @Test func currentReadsSampleAndStateTogether() {
        let box = CPUSampleBox()
        #expect(box.current.cpu.usagePercent == nil)
        #expect(box.current.sampling.samples == 0)
        box.record(CPUSample(sampledAt: Date(), load: 0.25))
        let current = box.current
        #expect(current.cpu.usagePercent == 25)
        #expect(current.sampling.samples == 1)
    }

    @Test func unknownStateDecodesAsUnknown() throws {
        let json = #"{"state":"throttled","intervalSeconds":3,"reasons":["solarFlare"],"samples":7}"#
        let sampling = try WholeJSON.makeDecoder().decode(StatusSnapshot.Sampling.self, from: Data(json.utf8))
        #expect(sampling == .init(state: .unknown, intervalSeconds: 3, reasons: ["solarFlare"], samples: 7))
    }

    @Test func nullIntervalIsEncodedNotOmitted() throws {
        let sampling = StatusSnapshot.Sampling(state: .paused, intervalSeconds: nil, reasons: [], samples: 0)
        let text = String(decoding: try WholeJSON.makeEncoder().encode(sampling), as: UTF8.self)
        #expect(text.contains(#""intervalSeconds":null"#))
    }
}
