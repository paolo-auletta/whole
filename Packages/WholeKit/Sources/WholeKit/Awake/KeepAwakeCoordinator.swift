import Foundation

/// What keeping the Mac awake with the lid closed is doing. Extensible: readers treat an unknown value as `unavailable`.
public enum LidAwakeState: String, Sendable, Equatable, Codable {
    /// Not asked for, or Keep awake isn't running.
    case off
    /// The Mac stays awake with its lid closed.
    case holding
    /// Asked for, but the lid helper needs the user's approval in System Settings › General › Login Items &
    /// Extensions first.
    case needsApproval = "needs-approval"
    /// Asked for, but the helper couldn't be reached or refused.
    case unavailable
    /// Asked for, but released because the battery is low (`PowerSource.lowBatteryPercent`); held again on power.
    case lowBattery = "low-battery"
    /// Asked for, and being set up.
    case starting

    public init(from decoder: any Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unavailable
    }
}

/// The lid helper's answer to a hold.
public enum LidHoldOutcome: Sendable, Equatable {
    case held
    case needsApproval
    case unavailable
}

/// Keeps the Mac awake with its lid closed: the app's privileged lid helper over XPC, a fake in tests. Holding is
/// tied to the caller: if the app goes away, the helper lets the Mac sleep again on its own.
public protocol LidSleepHolding: Sendable {
    func hold() async -> LidHoldOutcome
    func release() async
}

/// The app's one Keep awake (docs/design/README.md, "Keep awake"), shared by the popover's Awake section and `whole
/// awake`: power assertions (`PowerAssertions`) from a start to its end (`AwakeDuration`) or a stop, and, when asked,
/// the lid helper (`LidSleepHolding`) for as long as they're held. Starting while it runs replaces the length (counted
/// from now) and the lid choice, keeping the assertions. Nothing reads on a timer: the end is one sleep until its time
/// (a continuous clock, so a sleep in between counts), and the battery is read only while the lid is held, when the
/// power source changes (`watchPower`).
public actor KeepAwakeCoordinator {
    /// One run of Keep awake.
    public struct Session: Sendable, Equatable {
        public var startedAt: Date
        /// When it ends; nil until it's stopped.
        public var endsAt: Date?
        public var duration: AwakeDuration
        /// Whether it was asked to keep the Mac awake with the lid closed (what the lid is doing is `lid`).
        public var lidClosed: Bool

        public init(startedAt: Date, endsAt: Date?, duration: AwakeDuration, lidClosed: Bool) {
            self.startedAt = startedAt
            self.endsAt = endsAt
            self.duration = duration
            self.lidClosed = lidClosed
        }
    }

    public struct Snapshot: Sendable, Equatable {
        public var session: Session?
        public var lid: LidAwakeState
        /// The power assertions were refused, so the last start didn't keep the Mac awake.
        public var failed: Bool
        /// True only when the timed session ended naturally; cleared on a start or explicit stop.
        public var expired: Bool

        public init(session: Session? = nil, lid: LidAwakeState = .off, failed: Bool = false, expired: Bool = false) {
            self.session = session
            self.lid = lid
            self.failed = failed
            self.expired = expired
        }

        public var isOn: Bool { session != nil }
    }

    public struct Calls: Sendable {
        public var assertions: PowerAssertions
        public var now: @Sendable () -> Date
        /// Monotonic clock for computing timed run deadlines across wall-clock adjustments.
        public var nowInstant: @Sendable () -> ContinuousClock.Instant
        /// Waits `duration`, counting time the Mac slept; throws when cancelled.
        public var sleep: @Sendable (Duration) async throws -> Void
        public var powerSource: @Sendable () -> PowerSource?
        /// Starts watching the power source, calling back on each change, until the returned value is dropped.
        public var watchPower: @Sendable (@escaping @Sendable () -> Void) -> AnyObject?

        public init(
            assertions: PowerAssertions, now: @escaping @Sendable () -> Date = { Date() },
            nowInstant: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
            sleep: @escaping @Sendable (Duration) async throws -> Void = {
                try await Task.sleep(for: $0, clock: .continuous)
            },
            powerSource: @escaping @Sendable () -> PowerSource? = { PowerSource.read() },
            watchPower: @escaping @Sendable (@escaping @Sendable () -> Void) -> AnyObject? = {
                PowerSourceWatcher(onChange: $0)
            }
        ) {
            self.assertions = assertions
            self.now = now
            self.nowInstant = nowInstant
            self.sleep = sleep
            self.powerSource = powerSource
            self.watchPower = watchPower
        }

        public static let live = Calls(assertions: .live)
    }

    /// The assertions' name, as `pmset -g assertions` lists it.
    public static let reason = "Whole: Keep awake"
    /// Bound on `shutdown(timeout:)` during app quit so a wedged XPC helper never hangs ⌘Q or logout.
    public static let defaultShutdownTimeout: Duration = .seconds(2)

    private let calls: Calls
    private let lidHolder: (any LidSleepHolding)?
    private var snapshot = Snapshot()
    private var assertionIDs: [UInt32]?
    private var ending: Task<Void, Never>?
    /// Monotonic deadline for the active timed run, immune to NTP/manual wall-clock steps.
    private var endInstant: ContinuousClock.Instant?
    /// Each start or stop, so an end or a lid answer from an older one is dropped.
    private var generation = 0
    /// Whether the lid helper holds the Mac (as far as this side knows: it lets go itself if the app goes away).
    private var lidHeld = false
    private var powerWatch: AnyObject?
    /// The helper's calls, one after another in the order they were made, so a release never overtakes its hold.
    private var lidCalls: Task<Void, Never>?
    /// Each hold asked for, so only the latest one's answer counts.
    private var lidRequest = 0
    private var observers: [Int: @Sendable (Snapshot) -> Void] = [:]
    private var shutdownWaiters: [Int: CheckedContinuation<Void, Never>] = [:]
    private var nextID = 0

    public init(calls: Calls = .live, lidHolder: (any LidSleepHolding)?) {
        self.calls = calls
        self.lidHolder = lidHolder
    }

    public var current: Snapshot { snapshot }

    /// The current snapshot now, then every change, until the stream is dropped.
    public func updates() -> AsyncStream<Snapshot> {
        let id = nextID
        nextID += 1
        let (stream, continuation) = AsyncStream.makeStream(of: Snapshot.self, bufferingPolicy: .bufferingNewest(1))
        continuation.yield(snapshot)
        observers[id] = { continuation.yield($0) }
        continuation.onTermination = { _ in Task { await self.removeObserver(id) } }
        return stream
    }

    private func removeObserver(_ id: Int) { observers[id] = nil }

    private func publish(_ next: Snapshot) {
        guard next != snapshot else { return }
        snapshot = next
        for observer in observers.values { observer(next) }
    }

    /// Keeps the Mac awake for `duration` from now, with the lid closed too when `lidClosed`. While it runs, this
    /// replaces its length and lid choice. Returns the snapshot once the assertions are held (the lid's answer may
    /// come after: `lid` is `starting` until then).
    @discardableResult
    public func start(_ duration: AwakeDuration, lidClosed: Bool) -> Snapshot {
        generation += 1
        if assertionIDs == nil {
            guard let ids = calls.assertions.take(Self.reason) else {
                publish(Snapshot(failed: true))
                return snapshot
            }
            assertionIDs = ids
        }
        let now = calls.now()
        let endsAt = duration.length.map { now.addingTimeInterval(TimeInterval($0.components.seconds)) }
        endInstant = duration.length.map { calls.nowInstant() + $0 }
        var next = snapshot
        next.failed = false
        next.expired = false
        next.session = Session(startedAt: now, endsAt: endsAt, duration: duration, lidClosed: lidClosed)
        publish(next)
        scheduleEnd(duration.length, generation: generation)
        updateLid()
        return snapshot
    }

    /// Adds `minutes` to a timed run, capped at `AwakeDuration.maximum` from now. The assertions, the original start
    /// and the lid hold stay untouched: only the end and its one pending sleep move. Indefinite runs and non-positive
    /// extensions change nothing.
    @discardableResult
    public func extend(by minutes: Int) -> Snapshot {
        guard minutes > 0, var session = snapshot.session, let endsAt = session.endsAt else { return snapshot }
        let addMinutes = min(minutes, AwakeDuration.maximum)
        let addDuration = Duration.seconds(addMinutes * 60)
        let maxDuration = Duration.seconds(AwakeDuration.maximum * 60)
        let nowInstant = calls.nowInstant()
        let currentEnd = endInstant ?? nowInstant
        let targetInstant = min(max(currentEnd, nowInstant) + addDuration, nowInstant + maxDuration)
        let remaining = nowInstant.duration(to: targetInstant)
        let now = calls.now()
        let parts = remaining.components
        let extended = now.addingTimeInterval(Double(parts.seconds) + Double(parts.attoseconds) / 1e18)
        guard targetInstant > currentEnd || extended > endsAt else { return snapshot }
        endInstant = targetInstant
        session.endsAt = extended
        // The end is capped from now, so an already elapsed minute never makes the stored duration exceed the cap.
        let totalMinutes = Int((extended.timeIntervalSince(session.startedAt) / 60).rounded())
        session.duration = .minutes(min(max(totalMinutes, 1), AwakeDuration.maximum))
        var next = snapshot
        next.session = session
        publish(next)
        generation += 1
        scheduleEnd(remaining > .zero ? remaining : .zero, generation: generation)
        return snapshot
    }

    /// Changes the lid choice of the running Keep awake, keeping its end. Does nothing while it's off: the choice is
    /// the caller's to keep for the next start.
    public func setLidClosed(_ lidClosed: Bool) {
        guard var session = snapshot.session, session.lidClosed != lidClosed else { return }
        session.lidClosed = lidClosed
        var next = snapshot
        next.session = session
        publish(next)
        updateLid()
    }

    /// Called when an active lid hold was lost after a helper restart and could not be re-established.
    public func lidHoldLost() {
        guard snapshot.session?.lidClosed == true, snapshot.lid == .holding || snapshot.lid == .starting else { return }
        lidRequest += 1
        lidHeld = false
        var next = snapshot
        next.lid = .unavailable
        publish(next)
    }

    /// Stops Keep awake: the assertions and the lid helper are let go at once.
    public func stop() { finish(expired: false) }

    private func finish(expired: Bool) {
        generation += 1
        ending?.cancel()
        ending = nil
        endInstant = nil
        if let ids = assertionIDs {
            calls.assertions.release(ids)
            assertionIDs = nil
        }
        publish(Snapshot(expired: expired))
        updateLid()
    }

    /// The app is quitting: let everything go (the system would release the assertions anyway, and the helper lets
    /// go when the app's connection drops, but this is quicker and leaves nothing for them to clean up). When `timeout`
    /// is set, returns after at most `timeout` so a wedged helper or BTM call never hangs ⌘Q or logout.
    public func shutdown(timeout: Duration? = nil) async {
        stop()
        guard let pending = lidCalls else { return }
        guard let timeout else {
            await pending.value
            return
        }
        let id = nextID
        nextID += 1
        await withCheckedContinuation { continuation in
            shutdownWaiters[id] = continuation
            let waiter = Task {
                await pending.value
                self.resumeShutdownWaiter(id)
            }
            let timer = Task {
                try? await Task.sleep(for: timeout, clock: .continuous)
                waiter.cancel()
                self.resumeShutdownWaiter(id)
            }
            Task {
                await waiter.value
                timer.cancel()
            }
        }
    }

    private func resumeShutdownWaiter(_ id: Int) {
        shutdownWaiters.removeValue(forKey: id)?.resume()
    }

    // MARK: The end

    private func scheduleEnd(_ length: Duration?, generation: Int) {
        ending?.cancel()
        ending = nil
        guard let length else { return }
        let sleep = calls.sleep
        ending = Task { [weak self] in
            do { try await sleep(length) } catch { return }
            await self?.reachedEnd(generation: generation)
        }
    }

    private func reachedEnd(generation: Int) {
        guard generation == self.generation else { return }
        finish(expired: true)
    }

    // MARK: The lid

    /// Brings the lid helper in line with the snapshot: held while Keep awake runs with the lid asked for and the
    /// battery isn't low, let go otherwise. Each change is one call to the helper, in order.
    private func updateLid() {
        let wanted = snapshot.session?.lidClosed == true
        guard wanted, let lidHolder else {
            powerWatch = nil
            if wanted {
                var next = snapshot
                next.lid = .unavailable
                publish(next)
            } else if snapshot.lid != .off {
                var next = snapshot
                next.lid = .off
                publish(next)
            }
            releaseLid()
            return
        }
        if powerWatch == nil {
            powerWatch = calls.watchPower { [weak self] in Task { await self?.powerChanged() } }
        }
        if calls.powerSource()?.isLow == true {
            var next = snapshot
            next.lid = .lowBattery
            publish(next)
            releaseLid()
            return
        }
        guard snapshot.lid != .holding, snapshot.lid != .starting else { return }
        var next = snapshot
        next.lid = .starting
        publish(next)
        lidRequest += 1
        let request = lidRequest
        lidHeld = true
        enqueueLid { [weak self] in
            let outcome = await lidHolder.hold()
            await self?.lidAnswered(outcome, request: request)
        }
    }

    private func releaseLid() {
        // Any hold still on its way is answered for nothing.
        lidRequest += 1
        guard lidHeld, let lidHolder else { return }
        lidHeld = false
        enqueueLid { await lidHolder.release() }
    }

    private func enqueueLid(_ call: @escaping @Sendable () async -> Void) {
        let previous = lidCalls
        lidCalls = Task {
            await previous?.value
            await call()
        }
    }

    /// Whether the lid can be held now, by holding it for a moment and letting it go: the first time, this registers
    /// the helper, which macOS then asks the user to allow. A hold that's running is left alone.
    public func tryLid() async -> LidHoldOutcome {
        guard let lidHolder else { return .unavailable }
        if snapshot.lid == .holding { return .held }
        let (stream, answer) = AsyncStream.makeStream(of: LidHoldOutcome.self)
        enqueueLid { [weak self] in
            let outcome = await lidHolder.hold()
            // Keep awake may hold it too by now: then the release is its own.
            if outcome == .held, await self?.lidHeld != true { await lidHolder.release() }
            answer.yield(outcome)
            answer.finish()
        }
        return await stream.first { _ in true } ?? .unavailable
    }

    private func lidAnswered(_ outcome: LidHoldOutcome, request: Int) {
        // A stop or a switch off meanwhile has already queued its release, after this hold.
        guard request == lidRequest, snapshot.lid == .starting else { return }
        var next = snapshot
        switch outcome {
        case .held: next.lid = .holding
        case .needsApproval:
            next.lid = .needsApproval
            lidHeld = false
        case .unavailable:
            next.lid = .unavailable
            lidHeld = false
        }
        publish(next)
    }

    /// The power source changed: a low battery lets the lid go, power or a charge above it takes it again.
    private func powerChanged() {
        guard snapshot.session?.lidClosed == true else { return }
        if snapshot.lid == .lowBattery, calls.powerSource()?.isLow != true {
            var next = snapshot
            next.lid = .off
            publish(next)
        }
        updateLid()
    }

    /// Asks the helper again, after the user approved it in System Settings (the popover reopening, or the toggle).
    public func retryLid() {
        guard snapshot.session?.lidClosed == true,
            snapshot.lid == .needsApproval || snapshot.lid == .unavailable
        else { return }
        var next = snapshot
        next.lid = .off
        publish(next)
        updateLid()
    }
}
