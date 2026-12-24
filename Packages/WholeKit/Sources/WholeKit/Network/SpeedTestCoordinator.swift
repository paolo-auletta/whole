import Foundation

/// The app's one speed test, shared by the popover's Network section and `whole net speedtest` (docs/CLI.md): one
/// test runs at a time, and whoever asks while it runs joins it (its progress and its result) instead of starting
/// another. It runs only when asked, never on a timer or the sampling clock.
///
/// A test ends with its result, a failure, its deadline (`NetworkQualityTool.deadline`), or `stop()` (the popover's
/// Stop, and `shutdown()` when the app quits). A test the CLI started also stops when that client goes away (its
/// request task is cancelled); one the popover started runs on when the popover closes, as a disk scan does. The test
/// holds its slot until its process has exited and been reaped and its report's folder removed
/// (`NetworkQualityTool.Run.exit`), even after its callers have their reply (`outcome`: one SIGKILL hasn't ended yet
/// is answered for, not waited on), so a test never overlaps the next: a Start meanwhile begins once it's gone, and a
/// request meanwhile joins that Start or, with none, is `busy`. Requests are bounded: at most `maxWaiters` wait on a
/// test, and a request can't start one within `cooldown` of the end of the last one a request started. The last
/// result is kept for `whole net` and the popover, in `store` across launches.
public actor SpeedTestCoordinator {
    /// What the popover shows.
    public struct Snapshot: Sendable, Equatable {
        /// The running test's figures so far, or `starting` for one about to start; nil when none runs.
        public var progress: SpeedTestProgress?
        public var last: SpeedTestResult?
        /// Why the last test that ended gave no result; cleared when the next one starts.
        public var failure: SpeedTestFailure?
        /// A stopped test's process hasn't exited yet: a new test waits for it.
        public var stopping: Bool
        /// The last test has its reply (always a failure: its deadline passed) but its process outlived SIGKILL and
        /// hasn't been reaped yet (`NetworkQualityTool.Run.exit`): it still holds the slot, and a new test waits for it.
        /// `last` is still the test before, which finished.
        public var finishing: Bool

        public init(
            progress: SpeedTestProgress? = nil, last: SpeedTestResult? = nil, failure: SpeedTestFailure? = nil,
            stopping: Bool = false, finishing: Bool = false
        ) {
            self.progress = progress
            self.last = last
            self.failure = failure
            self.stopping = stopping
            self.finishing = finishing
        }

        public var isRunning: Bool { progress != nil }

        /// Whether the last test's process still holds the slot: `stopping` or `finishing`. A Start waits for it, and
        /// a request that finds no Start to join is `busy`.
        public var isSlotHeld: Bool { stopping || finishing }
    }

    /// Where the last result is kept between launches.
    public struct Store: Sendable {
        public var load: @Sendable () -> SpeedTestResult?
        public var save: @Sendable (SpeedTestResult) -> Void

        public init(
            load: @escaping @Sendable () -> SpeedTestResult?, save: @escaping @Sendable (SpeedTestResult) -> Void
        ) {
            self.load = load
            self.save = save
        }

        /// In the app's defaults, under `key`, as `whole/v1` JSON.
        public static func defaults(_ defaults: UserDefaults, key: String = "WholeLastSpeedTest") -> Store {
            nonisolated(unsafe) let defaults = defaults
            return Store(
                load: {
                    defaults.data(forKey: key).flatMap {
                        try? WholeJSON.makeDecoder().decode(SpeedTestResult.self, from: $0)
                    }
                },
                save: { result in
                    if let data = try? WholeJSON.makeEncoder().encode(result) { defaults.set(data, forKey: key) }
                })
        }
    }

    /// The most requests that wait on a test at once (each holds an IPC connection); more are `busy`.
    public static let maxWaiters = 8
    /// How long after a test a request started ends before a request may start another: a test moves hundreds of
    /// megabytes, so back-to-back tests from a script would keep the link saturated. Joining a running test, and the
    /// popover's Start, aren't limited.
    public static let cooldown: Duration = .seconds(60)

    /// The test whose process runs: the slot, until that process is gone.
    private struct Current {
        let run: Int
        let handle: NetworkQualityTool.Run
        let task: Task<Void, Never>
        let byRequest: Bool
        /// Its callers have their reply (it was stopped, or it ended and its process is still going): nobody joins
        /// it any more, and a Start waits for its process.
        var stopping = false
    }

    private struct Waiter {
        let run: Int
        let continuation: CheckedContinuation<Result<SpeedTestResult, SpeedTestFailure>, Never>
    }

    private let tool: NetworkQualityTool
    private let store: Store?
    private let cooldown: Duration
    private let maxWaiters: Int
    private let now: @Sendable () -> ContinuousClock.Instant
    private var snapshot: Snapshot
    private var slot: Current?
    /// The popover asked for a test while the last one's process was still going: it starts once that process is gone,
    /// as test `runs + 1`.
    private var restartPending = false
    /// The app is quitting: no test starts again.
    private var closed = false
    /// The callers waiting for a test (its number), each resumed with its outcome, or alone when it goes away.
    private var waiters: [Int: Waiter] = [:]
    /// The test numbers so far, so a late event from an old one is dropped.
    private var runs = 0
    /// When the last test a request started ended, for `cooldown`.
    private var lastRequestEnd: ContinuousClock.Instant?
    private var observers: [Int: @Sendable (Snapshot) -> Void] = [:]
    private var progressObservers: [Int: (run: Int, observer: @Sendable (SpeedTestProgress) -> Void)] = [:]
    private var nextID = 0

    public init(
        tool: NetworkQualityTool = .live, store: Store? = nil, cooldown: Duration = SpeedTestCoordinator.cooldown,
        maxWaiters: Int = SpeedTestCoordinator.maxWaiters,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }
    ) {
        self.tool = tool
        self.store = store
        self.cooldown = cooldown
        self.maxWaiters = maxWaiters
        self.now = now
        snapshot = Snapshot(last: store?.load())
    }

    public var current: Snapshot { snapshot }

    /// Calls `observer` with the current snapshot now and with every change, on this actor, until the returned stream
    /// of changes is dropped. For the popover's model, which hops to the main actor itself.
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

    /// Starts a test, unless one runs: for the popover, which doesn't wait for it. Closing the popover doesn't stop it.
    /// While the last one stops, the new one starts once that one's process is gone.
    public func start() {
        guard !closed else { return }
        guard let current = slot else { return begin(byRequest: false) }
        guard current.stopping, !restartPending else { return }
        restartPending = true
        var next = snapshot
        next.progress = .starting
        next.failure = nil
        update(next)
    }

    /// Stops the running test, if any, and a test waiting to start. Everyone waiting gets `SpeedTestFailure.stopped`
    /// now; the slot stays taken until the test's process is gone.
    public func stop() {
        guard let current = slot else { return }
        if restartPending {
            restartPending = false
            resumeWaiters(for: current.run + 1, with: .failure(.stopped))
            var next = snapshot
            next.progress = nil
            next.failure = .stopped
            update(next)
        }
        guard !current.stopping else { return }
        slot?.stopping = true
        current.handle.stop()
        resumeWaiters(for: current.run, with: .failure(.stopped))
        update(Snapshot(progress: nil, last: snapshot.last, failure: .stopped, stopping: true))
    }

    /// How long the app's quit waits for a running or lingering speed test before letting macOS exit anyway: enough
    /// for SIGTERM (`stopGrace`), SIGKILL (`killGrace`), and folder cleanup, without letting an unkillable process
    /// hang ⌘Q or logout forever.
    public static let defaultShutdownTimeout: Duration =
        NetworkQualityTool.stopGrace + ChildProcess.killGrace + .seconds(2)

    /// Continuations waiting for `shutdown(timeout:)` to return when either the test exits or its timeout fires.
    private var shutdownWaiters: [Int: CheckedContinuation<Void, Never>] = [:]
    private var nextShutdownWaiter = 0

    private func resumeShutdownWaiter(_ id: Int) {
        shutdownWaiters.removeValue(forKey: id)?.resume()
    }

    /// Stops the test, if any, and returns once its process is gone and its folder removed (`Run.exit`), or once
    /// `timeout` passes if a process is stuck past SIGKILL so quitting never hangs forever. For the app's quit; no
    /// test starts after it.
    public func shutdown(timeout: Duration? = nil) async {
        closed = true
        stop()
        guard let task = slot?.task else { return }
        guard let timeout else {
            await task.value
            return
        }
        let id = nextShutdownWaiter
        nextShutdownWaiter += 1
        await withCheckedContinuation { continuation in
            shutdownWaiters[id] = continuation
            let timer = Task {
                try? await Task.sleep(for: timeout)
                self.resumeShutdownWaiter(id)
            }
            Task {
                await task.value
                timer.cancel()
                self.resumeShutdownWaiter(id)
            }
        }
    }

    /// Runs a test, or joins the one running, and returns its result. `onProgress` gets its live figures. If this
    /// call started the test and its task is cancelled (the client went away), the test stops; a call that joined
    /// one only stops waiting. Throws `busy` when `maxWaiters` already wait or the last test's process still holds the
    /// slot (`Snapshot.isSlotHeld`: stopping, or finishing) with no Start to join, and
    /// `coolingDown` when starting one would come within `cooldown` of the last one a request started.
    public func run(onProgress: @escaping @Sendable (SpeedTestProgress) -> Void = { _ in })
        async throws(SpeedTestFailure) -> SpeedTestResult
    {
        guard !Task.isCancelled, !closed else { throw .stopped }
        let target: Int
        let started: Bool
        if let current = slot {
            if current.stopping {
                guard restartPending else { throw .busy }
                target = current.run + 1  // Joins the test the popover asked for.
            } else {
                target = current.run
            }
            started = false
        } else {
            if let last = lastRequestEnd {
                let left = cooldown - last.duration(to: now())
                if left > .zero { throw .coolingDown(seconds: Int((left / .seconds(1)).rounded(.up))) }
            }
            target = runs + 1
            started = true
        }
        guard waiters.count < maxWaiters else { throw .busy }
        if started { begin(byRequest: true) }
        let id = nextID
        nextID += 1
        progressObservers[id] = (target, onProgress)
        if target == runs, let progress = snapshot.progress { onProgress(progress) }
        let outcome: Result<SpeedTestResult, SpeedTestFailure> = await withTaskCancellationHandler {
            await withCheckedContinuation {
                (waiter: CheckedContinuation<Result<SpeedTestResult, SpeedTestFailure>, Never>) in
                if Task.isCancelled || !isWaitable(target) {
                    waiter.resume(returning: .failure(.stopped))
                } else {
                    waiters[id] = Waiter(run: target, continuation: waiter)
                }
            }
        } onCancel: {
            Task { await self.callerLeft(id, started: started, run: target) }
        }
        progressObservers[id] = nil
        return try outcome.get()
    }

    /// Whether test `run` is still to give an outcome: the running one, not stopping, or the one waiting to start.
    private func isWaitable(_ run: Int) -> Bool {
        guard let current = slot else { return false }
        return run == current.run ? !current.stopping : run == current.run + 1 && restartPending
    }

    /// A caller's task was cancelled: it stops waiting, and the test stops if that caller started it.
    private func callerLeft(_ id: Int, started: Bool, run: Int) {
        progressObservers[id] = nil
        waiters.removeValue(forKey: id)?.continuation.resume(returning: .failure(.stopped))
        if started, let current = slot, current.run == run, !current.stopping { stop() }
    }

    private func begin(byRequest: Bool) {
        runs += 1
        let run = runs
        restartPending = false
        let started = Date()
        let clock = ContinuousClock()
        let start = clock.now
        let handle = tool.start()
        update(Snapshot(progress: .starting, last: snapshot.last, failure: nil))
        let task = Task {
            for await progress in handle.progress { self.progressed(progress, run: run) }
            let outcome = await handle.outcome()
            self.replied(outcome, run: run, started: started, duration: start.duration(to: clock.now))
            // Usually gone already: the release comes in the same step as the reply, so a caller that asks again
            // right after its reply never finds the slot taken.
            if !handle.hasExited() { await handle.exit() }
            self.exited(run: run)
        }
        slot = Current(run: run, handle: handle, task: task, byRequest: byRequest)
    }

    private func progressed(_ progress: SpeedTestProgress, run: Int) {
        guard let current = slot, current.run == run, !current.stopping, snapshot.progress != nil else { return }
        // Never back a phase, and keeps what it had for a figure the line doesn't have.
        let merged = progress.following(snapshot.progress)
        guard merged != snapshot.progress else { return }
        var next = snapshot
        next.progress = merged
        update(next)
        for entry in progressObservers.values where entry.run == run { entry.observer(merged) }
    }

    /// The test's reply: its callers get it, and the popover its result. The slot stays taken until `exited(run:)`.
    private func replied(
        _ report: Result<Data, SpeedTestFailure>, run: Int, started: Date, duration: Duration
    ) {
        guard let current = slot, current.run == run, !current.stopping else { return }  // Stopped: they heard.
        // Answered: nobody joins it now, and a Start waits for its process.
        slot?.stopping = true
        let outcome: Result<SpeedTestResult, SpeedTestFailure>
        switch report {
        case .success(let data):
            if let result = SpeedTestResult(report: data, testedAt: started, duration: duration) {
                outcome = .success(result)
            } else {
                outcome = .failure(.failed(.noResult))
            }
        case .failure(let failure):
            outcome = .failure(failure)
        }
        resumeWaiters(for: run, with: outcome)
        var next = snapshot
        next.progress = nil
        next.stopping = false
        // Usually gone by now, and the slot goes in this same step (`exited(run:)`); otherwise, say what holds it.
        next.finishing = !current.handle.hasExited()
        switch outcome {
        case .success(let result):
            next.last = result
            next.failure = nil
            store?.save(result)
        case .failure(let failure):
            next.failure = failure
        }
        update(next)
    }

    /// The test's process is gone and its folder removed: the slot is free, and a Start that waited begins.
    private func exited(run: Int) {
        guard let current = slot, current.run == run else { return }
        slot = nil
        if current.byRequest { lastRequestEnd = now() }
        if snapshot.isSlotHeld {
            var next = snapshot
            next.stopping = false
            next.finishing = false
            update(next)
        }
        if restartPending, !closed { begin(byRequest: false) }
    }

    private func resumeWaiters(for run: Int, with outcome: Result<SpeedTestResult, SpeedTestFailure>) {
        for (id, waiter) in waiters where waiter.run == run {
            waiters[id] = nil
            progressObservers[id] = nil
            waiter.continuation.resume(returning: outcome)
        }
    }

    private func update(_ next: Snapshot) {
        snapshot = next
        for observer in observers.values { observer(next) }
    }
}
