import Foundation
import Synchronization
import Testing

@testable import WholeKit

// MARK: Durations and their text

@Suite struct AwakeDurationTests {
    @Test(arguments: [
        ("indefinitely", AwakeDuration.indefinitely), ("forever", .indefinitely), ("45", .minutes(45)),
        ("45m", .minutes(45)), ("45min", .minutes(45)), ("2h", .minutes(120)), ("1.5h", .minutes(90)),
        ("1h30m", .minutes(90)), (" 2H ", .minutes(120)), ("168h", .minutes(10_080)),
    ])
    func parses(_ token: String, _ expected: AwakeDuration) {
        #expect(AwakeDuration(token: token) == expected)
    }

    @Test(arguments: ["", "0", "0m", "-5m", "1.25m", "abc", "2x", "h", "169h", "5m30", "1e9h", "99999999999999999999"])
    func refuses(_ token: String) {
        #expect(AwakeDuration(token: token) == nil)
    }

    @Test func tokensRoundTrip() {
        for duration in AwakeDuration.presets + [.minutes(90), .minutes(1)] {
            #expect(AwakeDuration(token: duration.token) == duration)
        }
        #expect(AwakeDuration.minutes(90).token == "90m")
        #expect(AwakeDuration.minutes(120).token == "2h")
    }

    @Test func titles() {
        #expect(AwakeDuration.presets.map(\.title) == ["15 min", "30 min", "1 h", "2 h", "Until stopped"])
        #expect(AwakeDuration.minutes(90).title == "1 h 30 min")
        #expect(AwakeFormat.span(minutes: 24 * 60 + 180) == "1 d 3 h")
        #expect(AwakeFormat.span(minutes: 48 * 60) == "2 d")
        // The popover's custom button: two units without their spaces, so it fits.
        #expect(AwakeFormat.compactSpan(minutes: 45) == "45 min")
        #expect(AwakeFormat.compactSpan(minutes: 120) == "2 h")
        #expect(AwakeFormat.compactSpan(minutes: 135) == "2h 15m")
        #expect(AwakeFormat.compactSpan(minutes: 24 * 60 + 180 + 5) == "1d 3h")
        #expect(AwakeFormat.compactSpan(minutes: 48 * 60) == "2 d")
    }

    @Test func remainingRoundsUpAndNeverReadsZero() {
        #expect(AwakeFormat.remaining(5040).value == "1:24")
        #expect(AwakeFormat.remaining(5040).unit == "h")
        #expect(AwakeFormat.remaining(3601).value == "1:01")
        #expect(AwakeFormat.remaining(3600).value == "1:00")
        #expect(AwakeFormat.remaining(3540).value == "59")
        #expect(AwakeFormat.remaining(3540).unit == "min")
        #expect(AwakeFormat.remaining(61).value == "2")
        #expect(AwakeFormat.remaining(59.2).value == "1")
        #expect(AwakeFormat.remaining(59.2).unit == "min")
        #expect(AwakeFormat.remaining(59).value == "59")
        #expect(AwakeFormat.remaining(59).unit == "s")
        #expect(AwakeFormat.remaining(0.2).value == "1")
        #expect(AwakeFormat.remaining(-3).value == "1")
        #expect(AwakeFormat.remainingWords(5040) == "1 h 24 min left")
        #expect(AwakeFormat.remainingWords(40) == "40 s left")
    }

    @Test func nextChangeWakesWhenTheTextChanges() {
        let now = Date(timeIntervalSince1970: 1_000)
        // 125 s left reads 3 min until 120 s are left.
        #expect(AwakeFormat.nextChange(after: now, endsAt: now + 125) == now + 5)
        // A whole minute left: the next change is a minute on.
        #expect(AwakeFormat.nextChange(after: now, endsAt: now + 180) == now + 60)
        // The last minute counts seconds.
        let soon = AwakeFormat.nextChange(after: now, endsAt: now + 40.3)
        #expect(abs(soon.timeIntervalSince(now) - 0.3) < 0.001)
        #expect(AwakeFormat.nextChange(after: now, endsAt: now + 40) > now)
    }
}

// MARK: The coordinator

/// Records what the coordinator does with assertions and the lid, and lets a test end a sleep.
private final class AwakeFakes: Sendable {
    struct State {
        var taken = 0
        var released: [[UInt32]] = []
        var refuse = false
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        var sleepLengths: [Duration] = []
        var nextSleepID = 0
        var sleeps: [Int: CheckedContinuation<Void, any Error>] = [:]
        var power: PowerSource? = PowerSource(onBattery: false, batteryPercent: 80)
        var powerChanged: (@Sendable () -> Void)?
        var watching = false
    }

    let state = Mutex(State())
    private let baseInstant = ContinuousClock.now
    private let baseDate = Date(timeIntervalSince1970: 1_800_000_000)

    var calls: KeepAwakeCoordinator.Calls {
        KeepAwakeCoordinator.Calls(
            assertions: PowerAssertions(
                take: { _ in
                    self.state.withLock {
                        if $0.refuse { return nil }
                        $0.taken += 1
                        return [UInt32($0.taken * 10), UInt32($0.taken * 10 + 1)]
                    }
                },
                release: { ids in self.state.withLock { $0.released.append(ids) } }),
            now: { self.state.withLock { $0.now } },
            nowInstant: {
                self.baseInstant + .seconds(self.state.withLock { $0.now.timeIntervalSince(self.baseDate) })
            },
            sleep: { length in
                // Each cancellation drops only its own sleep: an older task's cancellation may run after the
                // coordinator has already scheduled its replacement.
                let id = self.state.withLock {
                    $0.nextSleepID += 1
                    $0.sleepLengths.append(length)
                    return $0.nextSleepID
                }
                try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { continuation in
                        let resume = self.state.withLock { state in
                            if Task.isCancelled {
                                return true
                            } else {
                                state.sleeps[id] = continuation
                                return false
                            }
                        }
                        if resume { continuation.resume(throwing: CancellationError()) }
                    }
                } onCancel: {
                    // Cancelled sleeps throw, as `Task.sleep` does.
                    self.state.withLock { $0.sleeps.removeValue(forKey: id) }?.resume(throwing: CancellationError())
                }
            },
            powerSource: { self.state.withLock { $0.power } },
            watchPower: { callback in
                self.state.withLock {
                    $0.powerChanged = callback
                    $0.watching = true
                }
                return Watch { self.state.withLock { $0.watching = false } }
            })
    }

    /// Ends the pending sleep, as if its time had come.
    func wake() {
        let pending = state.withLock { state in
            defer { state.sleeps.removeAll() }
            return Array(state.sleeps.values)
        }
        pending.forEach { $0.resume() }
    }

    var pendingSleeps: Int { state.withLock { $0.sleeps.count } }

    final class Watch: Sendable {
        let onDrop: @Sendable () -> Void
        init(_ onDrop: @escaping @Sendable () -> Void) { self.onDrop = onDrop }
        deinit { onDrop() }
    }
}

/// A lid helper that answers what it's told and records its calls in order.
private actor FakeLid: LidSleepHolding {
    var answer: LidHoldOutcome = .held
    var calls: [String] = []
    var holdDelay: Duration = .zero

    func set(_ answer: LidHoldOutcome, delay: Duration = .zero) {
        self.answer = answer
        holdDelay = delay
    }

    func hold() async -> LidHoldOutcome {
        calls.append("hold")
        if holdDelay > .zero { try? await Task.sleep(for: holdDelay) }
        return answer
    }

    func release() async { calls.append("release") }
}

/// Waits until `condition` holds, up to a second.
private func eventually(_ condition: () async -> Bool) async -> Bool {
    for _ in 0..<200 {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return await condition()
}

@Suite struct KeepAwakeCoordinatorTests {
    @Test func startHoldsUntilItsEnd() async {
        let fakes = AwakeFakes()
        let coordinator = KeepAwakeCoordinator(calls: fakes.calls, lidHolder: nil)
        let snapshot = await coordinator.start(.minutes(30), lidClosed: false)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(snapshot.session?.startedAt == start)
        #expect(snapshot.session?.endsAt == start + 1800)
        #expect(snapshot.lid == .off)
        #expect(fakes.state.withLock { $0.taken } == 1)
        #expect(await eventually { fakes.pendingSleeps == 1 })
        fakes.wake()
        #expect(await eventually { await coordinator.current.session == nil })
        #expect(fakes.state.withLock { $0.released } == [[10, 11]])
        #expect(await coordinator.current.expired)
        await coordinator.start(.indefinitely, lidClosed: false)
        #expect(await coordinator.current.expired == false)
        await coordinator.stop()
        #expect(await coordinator.current.expired == false)
    }

    @Test func indefinitelyHasNoEnd() async {
        let fakes = AwakeFakes()
        let coordinator = KeepAwakeCoordinator(calls: fakes.calls, lidHolder: nil)
        let snapshot = await coordinator.start(.indefinitely, lidClosed: false)
        #expect(snapshot.session?.endsAt == nil)
        try? await Task.sleep(for: .milliseconds(20))
        #expect(fakes.pendingSleeps == 0)
        await coordinator.stop()
        #expect(await coordinator.current == .init())
        #expect(fakes.state.withLock { $0.released.count } == 1)
    }

    @Test func startingAgainKeepsTheAssertionsAndDropsTheOldEnd() async {
        let fakes = AwakeFakes()
        let coordinator = KeepAwakeCoordinator(calls: fakes.calls, lidHolder: nil)
        await coordinator.start(.minutes(15), lidClosed: false)
        #expect(await eventually { fakes.pendingSleeps == 1 })
        fakes.state.withLock { $0.now += 60 }
        let next = await coordinator.start(.minutes(120), lidClosed: false)
        #expect(next.session?.duration == .minutes(120))
        #expect(next.session?.endsAt == Date(timeIntervalSince1970: 1_800_000_060 + 7200))
        // The old end was cancelled: only the new one is pending, and the assertions were taken once.
        #expect(await eventually { fakes.pendingSleeps == 1 })
        #expect(fakes.state.withLock { $0.taken } == 1)
        #expect(fakes.state.withLock { $0.released.isEmpty })
        await coordinator.stop()
    }

    @Test func extendingAddsTimeWithoutRestartingTheRun() async {
        let fakes = AwakeFakes()
        let lid = FakeLid()
        let coordinator = KeepAwakeCoordinator(calls: fakes.calls, lidHolder: lid)
        await coordinator.start(.minutes(30), lidClosed: true)
        #expect(await eventually { await coordinator.current.lid == .holding })
        #expect(await eventually { fakes.pendingSleeps == 1 })
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        fakes.state.withLock { $0.now += 5 * 60 }

        let snapshot = await coordinator.extend(by: 15)

        #expect(snapshot.session?.startedAt == start)
        #expect(snapshot.session?.endsAt == start + 45 * 60)
        #expect(snapshot.session?.duration == .minutes(45))
        #expect(snapshot.session?.lidClosed == true)
        #expect(snapshot.lid == .holding)
        #expect(await eventually { fakes.pendingSleeps == 1 })
        #expect(fakes.state.withLock { $0.taken } == 1)
        #expect(fakes.state.withLock { $0.released.isEmpty })
        #expect(await lid.calls == ["hold"])
        await coordinator.stop()
    }

    @Test func extensionSleepsForTheTimeRemainingFromNow() async {
        let fakes = AwakeFakes()
        let coordinator = KeepAwakeCoordinator(calls: fakes.calls, lidHolder: nil)
        await coordinator.start(.minutes(30), lidClosed: false)
        #expect(await eventually { fakes.pendingSleeps == 1 })
        fakes.state.withLock { $0.now += 5 * 60 }

        await coordinator.extend(by: 15)

        #expect(await eventually { fakes.state.withLock { $0.sleepLengths.count } == 2 })
        let lengths = fakes.state.withLock { $0.sleepLengths }
        #expect(lengths.first == .seconds(30 * 60))
        #expect(lengths.last == .seconds(40 * 60))
        await coordinator.stop()
    }

    @Test(arguments: [15, 30, 60])
    func eachExtensionPillAddsItsOwnMinutes(_ minutes: Int) async {
        let fakes = AwakeFakes()
        let coordinator = KeepAwakeCoordinator(calls: fakes.calls, lidHolder: nil)
        await coordinator.start(.minutes(10), lidClosed: false)
        let before = await coordinator.current.session?.endsAt
        let after = await coordinator.extend(by: minutes)
        #expect(after.session?.endsAt == before?.addingTimeInterval(TimeInterval(minutes * 60)))
        await coordinator.stop()
    }

    @Test func extensionIsCappedAtOneWeekFromNow() async {
        let fakes = AwakeFakes()
        let coordinator = KeepAwakeCoordinator(calls: fakes.calls, lidHolder: nil)
        await coordinator.start(.minutes(AwakeDuration.maximum - 30), lidClosed: false)
        fakes.state.withLock { $0.now += 60 }
        let snapshot = await coordinator.extend(by: 60)
        #expect(snapshot.session?.endsAt == fakes.state.withLock { $0.now + TimeInterval(AwakeDuration.maximum * 60) })
        #expect(snapshot.session?.duration == .minutes(AwakeDuration.maximum))
        #expect(await coordinator.extend(by: 15) == snapshot)
        #expect(await eventually { fakes.pendingSleeps == 1 })
        await coordinator.stop()
    }

    @Test func anOldEndCannotStopAnExtendedRun() async {
        let fakes = AwakeFakes()
        let coordinator = KeepAwakeCoordinator(calls: fakes.calls, lidHolder: nil)
        await coordinator.start(.minutes(15), lidClosed: false)
        #expect(await eventually { fakes.pendingSleeps == 1 })
        await coordinator.extend(by: 30)
        #expect(await eventually { fakes.pendingSleeps == 1 })
        // Cancelling the first sleep answers it as a late old wake would; its end must not stop the extended run.
        try? await Task.sleep(for: .milliseconds(20))
        #expect(await coordinator.current.isOn)
        fakes.wake()
        #expect(await eventually { await coordinator.current.session == nil })
    }

    @Test func indefiniteOffAndInvalidExtensionsDoNothing() async {
        let fakes = AwakeFakes()
        let coordinator = KeepAwakeCoordinator(calls: fakes.calls, lidHolder: nil)
        let off = await coordinator.extend(by: 15)
        #expect(off == .init())
        await coordinator.start(.indefinitely, lidClosed: false)
        let running = await coordinator.current
        #expect(await coordinator.extend(by: 30) == running)
        #expect(await coordinator.extend(by: 0) == running)
        #expect(await coordinator.extend(by: -15) == running)
        try? await Task.sleep(for: .milliseconds(20))
        #expect(fakes.pendingSleeps == 0)
        await coordinator.stop()
    }

    @Test func refusedAssertionsFail() async {
        let fakes = AwakeFakes()
        fakes.state.withLock { $0.refuse = true }
        let coordinator = KeepAwakeCoordinator(calls: fakes.calls, lidHolder: nil)
        let snapshot = await coordinator.start(.minutes(15), lidClosed: false)
        #expect(snapshot.failed)
        #expect(!snapshot.isOn)
    }

    @Test func updatesFollowEveryChange() async {
        let fakes = AwakeFakes()
        let coordinator = KeepAwakeCoordinator(calls: fakes.calls, lidHolder: nil)
        var iterator = await coordinator.updates().makeAsyncIterator()
        #expect(await iterator.next()?.isOn == false)
        await coordinator.start(.indefinitely, lidClosed: false)
        #expect(await iterator.next()?.isOn == true)
        await coordinator.stop()
        #expect(await iterator.next()?.isOn == false)
    }

    @Test func lidIsHeldAndReleasedInOrder() async {
        let fakes = AwakeFakes()
        let lid = FakeLid()
        let coordinator = KeepAwakeCoordinator(calls: fakes.calls, lidHolder: lid)
        let started = await coordinator.start(.indefinitely, lidClosed: true)
        #expect(started.lid == .starting)
        #expect(await eventually { await coordinator.current.lid == .holding })
        #expect(fakes.state.withLock { $0.watching })
        await coordinator.stop()
        #expect(await coordinator.current.lid == .off)
        #expect(await eventually { await lid.calls == ["hold", "release"] })
        #expect(await eventually { !fakes.state.withLock { $0.watching } })
    }

    @Test func aStopDuringASlowHoldStillReleasesAfterIt() async {
        let fakes = AwakeFakes()
        let lid = FakeLid()
        await lid.set(.held, delay: .milliseconds(50))
        let coordinator = KeepAwakeCoordinator(calls: fakes.calls, lidHolder: lid)
        await coordinator.start(.indefinitely, lidClosed: true)
        await coordinator.stop()
        #expect(await eventually { await lid.calls == ["hold", "release"] })
        // The late answer doesn't bring the lid back.
        try? await Task.sleep(for: .milliseconds(80))
        #expect(await coordinator.current.lid == .off)
    }

    @Test func tryingTheLidHoldsItOnlyForAMoment() async {
        let lid = FakeLid()
        let coordinator = KeepAwakeCoordinator(calls: AwakeFakes().calls, lidHolder: lid)
        #expect(await coordinator.tryLid() == .held)
        #expect(await lid.calls == ["hold", "release"])
        await lid.set(.needsApproval)
        #expect(await coordinator.tryLid() == .needsApproval)
        #expect(await lid.calls == ["hold", "release", "hold"])
        #expect(await coordinator.current == .init())
        #expect(await KeepAwakeCoordinator(calls: AwakeFakes().calls, lidHolder: nil).tryLid() == .unavailable)
    }

    @Test func tryingTheLidLeavesARunningHoldAlone() async {
        let lid = FakeLid()
        let coordinator = KeepAwakeCoordinator(calls: AwakeFakes().calls, lidHolder: lid)
        await coordinator.start(.indefinitely, lidClosed: true)
        #expect(await eventually { await coordinator.current.lid == .holding })
        #expect(await coordinator.tryLid() == .held)
        #expect(await lid.calls == ["hold"])

        // Started while the lid is being tried: the try's release must not drop the hold.
        let slow = FakeLid()
        await slow.set(.held, delay: .milliseconds(50))
        let started = KeepAwakeCoordinator(calls: AwakeFakes().calls, lidHolder: slow)
        async let tried = started.tryLid()
        #expect(await eventually { await slow.calls == ["hold"] })
        await started.start(.indefinitely, lidClosed: true)
        #expect(await tried == .held)
        #expect(await eventually { await started.current.lid == .holding })
        #expect(await slow.calls.last == "hold")
    }

    @Test func switchingTheLidWhileRunning() async {
        let fakes = AwakeFakes()
        let lid = FakeLid()
        let coordinator = KeepAwakeCoordinator(calls: fakes.calls, lidHolder: lid)
        await coordinator.start(.minutes(60), lidClosed: false)
        #expect(await lid.calls.isEmpty)
        await coordinator.setLidClosed(true)
        #expect(await eventually { await coordinator.current.lid == .holding })
        await coordinator.setLidClosed(false)
        #expect(await coordinator.current.lid == .off)
        #expect(await coordinator.current.isOn)
        #expect(await eventually { await lid.calls == ["hold", "release"] })
        await coordinator.stop()
    }

    @Test func needsApprovalThenRetry() async {
        let fakes = AwakeFakes()
        let lid = FakeLid()
        await lid.set(.needsApproval)
        let coordinator = KeepAwakeCoordinator(calls: fakes.calls, lidHolder: lid)
        await coordinator.start(.indefinitely, lidClosed: true)
        #expect(await eventually { await coordinator.current.lid == .needsApproval })
        await lid.set(.held)
        await coordinator.retryLid()
        #expect(await eventually { await coordinator.current.lid == .holding })
        await coordinator.stop()
        // Not held after the refusal, so only the second hold is released.
        #expect(await eventually { await lid.calls == ["hold", "hold", "release"] })
    }

    @Test func lossBeforeTheHoldReplyCannotBeOverwritten() async {
        let fakes = AwakeFakes()
        let lid = FakeLid()
        await lid.set(.held, delay: .milliseconds(50))
        let coordinator = KeepAwakeCoordinator(calls: fakes.calls, lidHolder: lid)
        await coordinator.start(.indefinitely, lidClosed: true)
        #expect(await eventually { await lid.calls == ["hold"] })
        await coordinator.lidHoldLost()
        try? await Task.sleep(for: .milliseconds(100))
        #expect(await coordinator.current.lid == .unavailable)
        await coordinator.stop()
    }

    @Test func withoutAHelperTheLidIsUnavailable() async {
        let fakes = AwakeFakes()
        let coordinator = KeepAwakeCoordinator(calls: fakes.calls, lidHolder: nil)
        let snapshot = await coordinator.start(.indefinitely, lidClosed: true)
        #expect(snapshot.lid == .unavailable)
        #expect(snapshot.isOn)
    }

    @Test func aLowBatteryLetsTheLidGoAndPowerTakesItBack() async {
        let fakes = AwakeFakes()
        let lid = FakeLid()
        let coordinator = KeepAwakeCoordinator(calls: fakes.calls, lidHolder: lid)
        await coordinator.start(.indefinitely, lidClosed: true)
        #expect(await eventually { await coordinator.current.lid == .holding })
        let changed = fakes.state.withLock { state in
            state.power = PowerSource(onBattery: true, batteryPercent: 9)
            return state.powerChanged
        }
        changed?()
        #expect(await eventually { await coordinator.current.lid == .lowBattery })
        #expect(await eventually { await lid.calls == ["hold", "release"] })
        #expect(await coordinator.current.isOn)
        fakes.state.withLock { $0.power = PowerSource(onBattery: false, batteryPercent: 9) }
        changed?()
        #expect(await eventually { await coordinator.current.lid == .holding })
        #expect(await lid.calls == ["hold", "release", "hold"])
        await coordinator.stop()
    }

    @Test func startingOnALowBatteryDoesNotHoldTheLid() async {
        let fakes = AwakeFakes()
        fakes.state.withLock { $0.power = PowerSource(onBattery: true, batteryPercent: 10) }
        let lid = FakeLid()
        let coordinator = KeepAwakeCoordinator(calls: fakes.calls, lidHolder: lid)
        let snapshot = await coordinator.start(.indefinitely, lidClosed: true)
        #expect(snapshot.lid == .lowBattery)
        try? await Task.sleep(for: .milliseconds(20))
        #expect(await lid.calls.isEmpty)
        await coordinator.stop()
    }

    @Test func lowBatteryIsOnBatteryOnly() {
        #expect(PowerSource(onBattery: true, batteryPercent: 10).isLow)
        #expect(!PowerSource(onBattery: true, batteryPercent: 11).isLow)
        #expect(!PowerSource(onBattery: false, batteryPercent: 2).isLow)
        #expect(!PowerSource(onBattery: true, batteryPercent: nil).isLow)
    }

    @Test func shutdownWithTimeoutReturnsWhenReleaseHangs() async {
        final class HangingLid: LidSleepHolding {
            func hold() async -> LidHoldOutcome { .held }
            func release() async { try? await Task.sleep(for: .seconds(60)) }
        }
        let fakes = AwakeFakes()
        let coordinator = KeepAwakeCoordinator(calls: fakes.calls, lidHolder: HangingLid())
        await coordinator.start(.indefinitely, lidClosed: true)
        #expect(await eventually { await coordinator.current.lid == .holding })
        let started = ContinuousClock.now
        await coordinator.shutdown(timeout: .milliseconds(50))
        #expect(ContinuousClock.now - started < .seconds(2))
        #expect(await coordinator.current.isOn == false)
    }

    @Test func lidHoldLostTransitionsHoldingToUnavailable() async {
        let fakes = AwakeFakes()
        let coordinator = KeepAwakeCoordinator(calls: fakes.calls, lidHolder: FakeLid())
        await coordinator.start(.indefinitely, lidClosed: true)
        #expect(await eventually { await coordinator.current.lid == .holding })
        await coordinator.lidHoldLost()
        #expect(await coordinator.current.lid == .unavailable)
        await coordinator.stop()
    }

    @Test func extendUsesMonotonicClockAndClampsOverflow() async {
        let wall = Mutex(Date(timeIntervalSince1970: 1_800_000_000))
        let sleeps = Mutex<[Duration]>([])
        let calls = KeepAwakeCoordinator.Calls(
            assertions: PowerAssertions(take: { _ in [1] }, release: { _ in }),
            now: { wall.withLock { $0 } },
            nowInstant: { ContinuousClock.now },
            sleep: { duration in
                sleeps.withLock { $0.append(duration) }
                try await Task.sleep(for: .seconds(60))
            },
            powerSource: { nil },
            watchPower: { _ in nil })
        let coordinator = KeepAwakeCoordinator(calls: calls, lidHolder: nil)
        await coordinator.start(.minutes(30), lidClosed: false)
        #expect(await eventually { sleeps.withLock { $0.count } == 1 })
        // Wall clock steps forward 2 hours (past endsAt); monotonic extend(+15) still schedules ~45 min, not 0 s.
        wall.withLock { $0 = $0.addingTimeInterval(7200) }
        let extended = await coordinator.extend(by: 15)
        let reportedRemaining = extended.session!.endsAt!.timeIntervalSince(wall.withLock { $0 })
        #expect(reportedRemaining > 44 * 60 && reportedRemaining <= 45 * 60)
        #expect(await eventually { sleeps.withLock { $0.count } >= 2 })
        let extendedSleep = sleeps.withLock { $0.last! }
        #expect(extendedSleep > .seconds(40 * 60))
        // Huge minutes clamp to AwakeDuration.maximum without overflow.
        let capped = await coordinator.extend(by: Int.max)
        #expect(capped.session?.duration == .minutes(AwakeDuration.maximum))
        await coordinator.stop()
    }
}

// MARK: The lid helper's guard

private final class GuardFakes {
    var sleepDisabled = false
    var marker = false
    var clamshell: (closed: Bool, causesSleep: Bool)? = (false, true)
    var log: [String] = []
    var setFails = false
    var calls: LidSleepGuard.Calls {
        LidSleepGuard.Calls(
            sleepDisabled: { self.sleepDisabled },
            setSleepDisabled: { value in
                self.log.append("set \(value)")
                guard !self.setFails else { return false }
                self.sleepDisabled = value
                return true
            },
            clamshell: { self.clamshell },
            sleepNow: { self.log.append("sleep") },
            markerExists: { self.marker },
            writeMarker: {
                self.marker = true
                return true
            },
            removeMarker: { self.marker = false })
    }
}

@Suite struct LidSleepGuardTests {
    @Test func firstHolderTurnsItOnAndLastTurnsItOff() {
        let fakes = GuardFakes()
        let guarded = LidSleepGuard(calls: fakes.calls)
        #expect(guarded.hold(1))
        #expect(guarded.hold(2))
        #expect(fakes.sleepDisabled && fakes.marker)
        guarded.release(1)
        #expect(fakes.sleepDisabled)
        guarded.release(2)
        #expect(!fakes.sleepDisabled && !fakes.marker)
        #expect(fakes.log == ["set true", "set false"])
    }

    @Test func neverTurnsOffSomeoneElsesSetting() {
        let fakes = GuardFakes()
        fakes.sleepDisabled = true
        let guarded = LidSleepGuard(calls: fakes.calls)
        #expect(guarded.hold(1))
        guarded.release(1)
        #expect(fakes.sleepDisabled)
        #expect(fakes.log.isEmpty)
    }

    @Test func releasingWithTheLidClosedSleeps() {
        let fakes = GuardFakes()
        let guarded = LidSleepGuard(calls: fakes.calls)
        _ = guarded.hold(1)
        fakes.clamshell = (true, true)
        #expect(guarded.hold(2))
        guarded.release(2)
        #expect(fakes.log == ["set true"])
        guarded.release(1)
        #expect(fakes.log == ["set true", "set false", "sleep"])
    }

    @Test func clamshellModeWithADisplayDoesNotSleep() {
        let fakes = GuardFakes()
        let guarded = LidSleepGuard(calls: fakes.calls)
        _ = guarded.hold(1)
        fakes.clamshell = (true, false)
        guarded.release(1)
        #expect(fakes.log == ["set true", "set false"])
    }

    @Test func reconcileUndoesACrashedHold() {
        let fakes = GuardFakes()
        fakes.sleepDisabled = true
        fakes.marker = true
        LidSleepGuard(calls: fakes.calls).reconcile()
        #expect(!fakes.sleepDisabled && !fakes.marker)
    }

    @Test func failedCleanupRetriesUntilRestored() {
        let fakes = GuardFakes()
        let guarded = LidSleepGuard(calls: fakes.calls)
        #expect(guarded.hold(1))
        fakes.setFails = true
        guarded.release(1)
        #expect(guarded.cleanupPending && fakes.marker && fakes.sleepDisabled)
        guarded.retryCleanup()
        #expect(guarded.cleanupPending)
        fakes.setFails = false
        guarded.retryCleanup()
        #expect(!guarded.cleanupPending && !fakes.marker && !fakes.sleepDisabled)
    }

    @Test func failedAcquisitionMayHaveChangedTheSetting() {
        let fakes = GuardFakes()
        var calls = fakes.calls
        calls.setSleepDisabled = { value in
            fakes.sleepDisabled = value
            return !value
        }
        let guarded = LidSleepGuard(calls: calls)
        #expect(!guarded.hold(1))
        #expect(!guarded.isHeld && !guarded.cleanupPending)
        #expect(!fakes.sleepDisabled && !fakes.marker)
    }

    @Test func shutdownRetriesAFailedRestoration() {
        let fakes = GuardFakes()
        var attempts = 0
        var calls = fakes.calls
        calls.setSleepDisabled = { value in
            if !value {
                attempts += 1
                if attempts == 1 { return false }
            }
            fakes.sleepDisabled = value
            return true
        }
        let guarded = LidSleepGuard(calls: calls)
        #expect(guarded.hold(1))
        guarded.shutdown()
        #expect(attempts == 2)
        #expect(!guarded.cleanupPending && !fakes.sleepDisabled && !fakes.marker)
    }

    @Test func failedReconcileRetainsCleanup() {
        let fakes = GuardFakes()
        fakes.marker = true
        fakes.sleepDisabled = true
        fakes.setFails = true
        let guarded = LidSleepGuard(calls: fakes.calls)
        guarded.reconcile()
        #expect(guarded.cleanupPending)
        fakes.setFails = false
        guarded.retryCleanup()
        #expect(!guarded.cleanupPending && !fakes.sleepDisabled && !fakes.marker)
    }

    @Test func reconcileLeavesOthersAlone() {
        let fakes = GuardFakes()
        fakes.sleepDisabled = true
        LidSleepGuard(calls: fakes.calls).reconcile()
        #expect(fakes.sleepDisabled)
        #expect(fakes.log.isEmpty)
    }

    @Test func aFailedSetHoldsNothing() {
        let fakes = GuardFakes()
        fakes.setFails = true
        let guarded = LidSleepGuard(calls: fakes.calls)
        #expect(!guarded.hold(1))
        #expect(!guarded.isHeld)
        #expect(fakes.marker && guarded.cleanupPending)
    }

    @Test func releasingAnUnknownHolderDoesNothing() {
        let fakes = GuardFakes()
        let guarded = LidSleepGuard(calls: fakes.calls)
        _ = guarded.hold(1)
        guarded.release(7)
        #expect(fakes.sleepDisabled)
        guarded.release(1)
        guarded.release(1)
        #expect(fakes.log == ["set true", "set false"])
    }

    @Test func identity() {
        #expect(LidHelperIdentity.label(appBundleID: "dev.whole.app") == "dev.whole.app.awake-helper")
        #expect(
            LidHelperIdentity.plistName(appBundleID: "dev.whole.app.debug") == "dev.whole.app.debug.awake-helper.plist")
    }

    @Test func releaseAllRestoresWithoutForcingSleepOnUnload() {
        let fakes = GuardFakes()
        fakes.clamshell = (true, true)
        let guarded = LidSleepGuard(calls: fakes.calls)
        #expect(guarded.hold(1))
        #expect(guarded.hold(2))
        guarded.releaseAll(sleepIfClosed: false)
        #expect(!guarded.isHeld)
        #expect(!fakes.sleepDisabled && !fakes.marker)
        #expect(fakes.log == ["set true", "set false"])
    }

    @Test func formatSpanDaysWithMinutesAndNextChangeBoundaries() {
        #expect(AwakeFormat.span(minutes: 1470) == "1 d 30 min")
        #expect(AwakeFormat.span(minutes: 1530) == "1 d 1 h 30 min")
        #expect(AwakeFormat.span(minutes: 1440) == "1 d")
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        // Exact integer second in the last minute wakes 1 s later, not 50 ms later.
        let nextSec = AwakeFormat.nextChange(after: base, endsAt: base.addingTimeInterval(40))
        #expect(abs(nextSec.timeIntervalSince(base) - 1.0) < 0.001)
        // Exact integer minute above 60 s wakes 60 s later.
        let nextMin = AwakeFormat.nextChange(after: base, endsAt: base.addingTimeInterval(120))
        #expect(abs(nextMin.timeIntervalSince(base) - 60.0) < 0.001)
    }
}

// MARK: Presentation

@Suite struct AwakePresentationTests {
    @Test func aStoppedSessionNeverClaimsTheLidIsHeld() {
        let off = KeepAwakeCoordinator.Snapshot()
        #expect(
            AwakePresentation.lidLine(lidClosed: true, snapshot: off) == "Closing the lid sleeps the Mac until started."
        )
        #expect(AwakePresentation.lidLine(lidClosed: false, snapshot: off) == "Closing the lid sleeps the Mac.")
    }

    @Test func anActiveHoldAndItsFailureStatesKeepTheirMeaning() {
        let session = KeepAwakeCoordinator.Session(
            startedAt: .now, endsAt: nil, duration: .indefinitely, lidClosed: true)
        for (state, expected) in [
            (LidAwakeState.holding, "Lid hold on. Display idle sleep blocked."),
            (.lowBattery, "Battery at or below 10%: lid sleeps Mac."),
            (.unavailable, "Whole’s helper couldn’t be reached."),
            (.needsApproval, "Allow Whole in Login Items."),
            (.starting, "Starting…"),
        ] {
            let snapshot = KeepAwakeCoordinator.Snapshot(session: session, lid: state)
            #expect(AwakePresentation.lidLine(lidClosed: true, snapshot: snapshot) == expected)
        }
    }
}

// MARK: IPC

@Suite struct AwakeServiceTests {
    private func status(_ reply: IPCReply) throws -> AwakeStatus {
        guard case .data(let data) = reply else {
            Issue.record("Expected data, got \(reply)")
            throw CancellationError()
        }
        return try WholeJSON.decode(AwakeStatus.self, from: data)
    }

    @Test func startStatusStop() async throws {
        let fakes = AwakeFakes()
        let coordinator = KeepAwakeCoordinator(calls: fakes.calls, lidHolder: FakeLid())
        let now = Date(timeIntervalSince1970: 1_800_000_600)
        let service = AwakeService(coordinator: coordinator, now: { now })
        let params = try WholeJSON.value(of: AwakeStartRequest(duration: "1h", lidClosed: true))
        let started = try status(await service.respond(to: AwakeService.startMethod, params: params))
        #expect(started.state == "on")
        #expect(started.duration == "1h")
        #expect(started.remainingSeconds == 3000)
        // The reply waits for the helper's answer.
        #expect(started.lidClosed == .init(requested: true, state: .holding))
        let read = try status(await service.respond(to: AwakeService.statusMethod, params: .object([:])))
        #expect(read.endsAt == Date(timeIntervalSince1970: 1_800_003_600))
        let stopped = try status(await service.respond(to: AwakeService.stopMethod, params: .object([:])))
        #expect(stopped.state == "off")
        #expect(stopped.endsAt == nil)
        #expect(stopped.lidClosed == .init(requested: false, state: .off))
    }

    @Test func aSlowHelperRepliesStarting() async throws {
        let fakes = AwakeFakes()
        let lid = FakeLid()
        await lid.set(.held, delay: .seconds(5))
        let coordinator = KeepAwakeCoordinator(calls: fakes.calls, lidHolder: lid)
        let service = AwakeService(coordinator: coordinator, lidWait: .milliseconds(30))
        let params = try WholeJSON.value(of: AwakeStartRequest(duration: "indefinitely", lidClosed: true))
        let started = try status(await service.respond(to: AwakeService.startMethod, params: params))
        #expect(started.lidClosed.state == .starting)
        #expect(started.endsAt == nil)
        await coordinator.stop()
    }

    @Test func badLengthIsUsage() async throws {
        let service = AwakeService(coordinator: KeepAwakeCoordinator(calls: AwakeFakes().calls, lidHolder: nil))
        let params = try WholeJSON.value(of: AwakeStartRequest(duration: "0m", lidClosed: false))
        guard case .failure(let error) = await service.respond(to: AwakeService.startMethod, params: params) else {
            Issue.record("Expected a failure")
            return
        }
        #expect(error.code == .usage)
        guard case .failure(let missing) = await service.respond(to: AwakeService.startMethod, params: .object([:]))
        else {
            Issue.record("Expected a failure")
            return
        }
        #expect(missing.code == .usage)
    }

    @Test func refusedAssertionsAreAwakeFailed() async throws {
        let fakes = AwakeFakes()
        fakes.state.withLock { $0.refuse = true }
        let service = AwakeService(coordinator: KeepAwakeCoordinator(calls: fakes.calls, lidHolder: nil))
        let params = try WholeJSON.value(of: AwakeStartRequest(duration: "1h", lidClosed: false))
        guard case .failure(let error) = await service.respond(to: AwakeService.startMethod, params: params) else {
            Issue.record("Expected a failure")
            return
        }
        #expect(error.code == .awakeFailed)
    }

    @Test func offEncodesItsNulls() throws {
        let status = AwakeStatus(KeepAwakeCoordinator.Snapshot(), now: Date())
        guard case .object(let object) = try WholeJSON.value(of: status) else {
            Issue.record("Expected an object")
            return
        }
        #expect(Set(object.keys) == ["state", "startedAt", "endsAt", "remainingSeconds", "duration", "lidClosed"])
        #expect(object["endsAt"] == .null)
    }

    @Test func unknownLidStateReadsAsUnavailable() throws {
        let data = Data(#""sideways""#.utf8)
        #expect(try JSONDecoder().decode(LidAwakeState.self, from: data) == .unavailable)
    }
}

// MARK: How the app and the lid helper trust each other

@Suite struct LidHelperTrustTests {
    @Test func aTeamBuildChecksItsTeam() {
        let requirement = LidHelperTrust.requirement(
            identifier: "dev.whole.app", teamID: "ABCDE12345", leafCertificate: Data([1, 2, 3]))
        #expect(
            requirement
                == "identifier \"dev.whole.app\" and anchor apple generic and certificate leaf[subject.OU] = \"ABCDE12345\""
        )
    }

    @Test func theReleaseChecksItsExactCertificate() {
        // SHA-1 of "abc", as `certificate leaf = H"…"` takes it.
        let requirement = LidHelperTrust.requirement(
            identifier: "dev.whole.app.awake-helper", teamID: "", leafCertificate: Data("abc".utf8))
        #expect(
            requirement
                == "identifier \"dev.whole.app.awake-helper\" and certificate leaf = H\"A9993E364706816ABA3E25717850C26C9CD0D89D\""
        )
    }

    @Test func anUnsignedOrAdHocBuildTrustsNothing() {
        #expect(LidHelperTrust.requirement(identifier: "dev.whole.app", teamID: nil, leafCertificate: nil) == nil)
        #expect(LidHelperTrust.requirement(identifier: "dev.whole.app", teamID: nil, leafCertificate: Data()) == nil)
    }

    @Test func anotherBuildsHelperIsRegisteredAfresh() {
        #expect(LidHelperTrust.needsFreshRegistration(registered: "aa", current: "bb"))
        #expect(LidHelperTrust.needsFreshRegistration(registered: nil, current: "bb"))
        #expect(!LidHelperTrust.needsFreshRegistration(registered: "bb", current: "bb"))
        // Signed by a team: its approval holds for every build.
        #expect(!LidHelperTrust.needsFreshRegistration(registered: nil, current: nil))
        #expect(!LidHelperTrust.needsFreshRegistration(registered: "aa", current: nil))
    }

    @Test func aFileThatIsntSignedHasNoPinnedBuild() {
        #expect(LidHelperTrust.pinnedBuild(at: URL(filePath: "/etc/hosts")) == nil)
        #expect(LidHelperTrust.pinnedBuild(at: URL(filePath: "/nonexistent/helper")) == nil)
    }
}
