import Dispatch
import Foundation
import os

/// What came of asking an app to quit (docs/CLI.md, `whole sys quit apply`). Extensible.
public enum QuitOutcome: String, Sendable, Codable, Equatable {
    /// The request went out, and Whole couldn't tell what came of it (the wait was cut short, or the app couldn't be
    /// read while it was still there).
    case requestSent
    /// The app quit.
    case terminated
    /// The request went out and the app is still running after the wait: it may be asking to save, or it declined.
    case stillRunning
    /// The app isn't the one the row or the plan named any more (it quit, or its pid is another process now), or it's
    /// no longer one Whole offers to quit. Nothing was sent.
    case targetChanged
    /// The plan was too old, when it was taken or when its turn came. Nothing was sent.
    case expired
    /// The caller went away before the request's turn came. Nothing was sent.
    case cancelled
    /// AppKit refused to send the request. Nothing was sent.
    case refused
    case unknown

    public init(from decoder: any Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

/// Asks one app to quit, the normal way, after checking it's still the same app (AGENTS.md, "Threat model and safety
/// rules"): the instance the row or the plan was made from (`QuitTarget.handle`), not terminated, with the same pid and
/// the same start time, the same bundle id and bundle path, and still an app Whole offers to quit (`QuitRules`). The
/// request is `NSRunningApplication.terminate()` on that same instance (`RunningAppHandle.terminate`), never a pid
/// looked up again: the app may save, ask the user, or decline. Never a force quit, a signal, a priority change or a
/// suspension, and never a second try.
///
/// It goes to that one instance and nothing else, so other copies of the app aren't looked for here: one that runs
/// now, or launches after the row or the plan was made, never receives it. Whether a Quit names one app clearly is a
/// property of the row, settled when the row or the plan is made from the running apps (`QuitRules.copies`), never
/// again at the request (docs/research/FREE-RESOURCES.md, "One instance, never its copies").
///
/// The check and the request run back to back on one serial queue, off the main actor and the cooperative pool. Its
/// reads only say who the target's own process is (`ProcessTable.identity`), never measure it, and read no file. After
/// the last read, and right before the request, it checks that the caller is still there and that the plan (if any)
/// hasn't passed its deadline, during the reads or while the request waited its turn. The deadline is on the monotonic
/// clock (`ContinuousClock`): setting the Mac's clock back doesn't extend a plan. Then it watches for `wait` (every
/// `poll`) and reports whether the app went, or `requestSent` when it couldn't tell.
public struct AppQuitter: Sendable {
    public static let defaultWait: Duration = .seconds(3)
    public static let defaultPoll: Duration = .milliseconds(100)

    private let table: ProcessTable
    private let wait: Duration
    private let poll: Duration
    private let clock: @Sendable () -> ContinuousClock.Instant
    private let sleep: @Sendable (Duration) async -> Void
    private let queue: DispatchQueue
    private static let log = Logger(subsystem: "dev.whole", category: "quit")

    /// `clock` and `queue` are for tests (a clock they move, a queue they can hold); by default the quitter has its own.
    public init(
        table: ProcessTable, wait: Duration = defaultWait, poll: Duration = defaultPoll,
        clock: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
        sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
        queue: DispatchQueue = DispatchQueue(label: "dev.whole.quit", qos: .userInitiated)
    ) {
        self.table = table
        self.wait = wait
        self.poll = poll
        self.clock = clock
        self.sleep = sleep
        self.queue = queue
    }

    /// The checks before the request, in this order, on the quit queue: the instance and its process are still the
    /// app the target named and one `QuitRules` allows; then the instance hasn't terminated and the pid still has its
    /// start, the last read. Every read comes before the last two checks, so a caller that went away or a plan whose
    /// deadline passed during any of them sends nothing. Nil: send it.
    private func validate(
        _ target: QuitTarget, withdrawn: () -> Bool, deadline: ContinuousClock.Instant?
    ) -> QuitOutcome? {
        // Short-circuit queued requests that were already cancelled or expired before running syscalls.
        if withdrawn() { return .cancelled }
        if let deadline, clock() >= deadline { return .expired }
        guard let app = target.handle.describe(), app.pid == target.pid, app.handle === target.handle,
            let process = table.identity(target.pid), process.start == target.start,
            let now = QuitRules.target(
                app: app, process: process, uid: table.uid, ownPID: table.ownPID, ownBundleID: table.ownBundleID),
            now.bundleID == target.bundleID, Paths.key(now.bundlePath) == Paths.key(target.bundlePath),
            !target.handle.isTerminated, table.identity(target.pid)?.start == target.start
        else { return .targetChanged }
        // The last checks, after every read, with nothing between them and the request.
        if withdrawn() { return .cancelled }
        if let deadline, clock() >= deadline { return .expired }
        return nil
    }

    /// Checks `target`, asks it to quit, and waits up to `wait` (or the quitter's own) for it to go. `source` says who
    /// asked, for the log;
    /// `deadline` is a plan's (`QuitPlans.Plan.deadline`, monotonic), checked again right before the request.
    public func quit(
        _ target: QuitTarget, source: String, deadline: ContinuousClock.Instant? = nil, wait: Duration? = nil
    ) async -> QuitOutcome {
        let withdrawn = OSAllocatedUnfairLock(initialState: false)
        let sent: QuitOutcome? = await withTaskCancellationHandler {
            await onQueue {
                if let refused = validate(target, withdrawn: { withdrawn.withLock { $0 } }, deadline: deadline) {
                    return refused
                }
                return target.handle.terminate() ? nil : .refused
            }
        } onCancel: {
            withdrawn.withLock { $0 = true }
        }
        let outcome: QuitOutcome
        if let sent { outcome = sent } else { outcome = await watch(target, for: wait ?? self.wait) }
        Self.log.notice(
            "Quit \(target.bundleID, privacy: .public) (pid \(target.pid, privacy: .public)) from \(source, privacy: .public): \(outcome.rawValue, privacy: .public)"
        )
        return outcome
    }

    /// What one look at the app after the request says.
    enum Seen: Equatable {
        case running, gone
        /// It couldn't be read, and the kernel didn't say it's gone.
        case unsure
    }

    /// The instance says it terminated, the pid is another process now, or the kernel has no such process: gone. The
    /// same process read with its start: running. Anything else (a read that failed, no start time): unsure, never
    /// taken for gone.
    func look(_ target: QuitTarget) -> Seen {
        if target.handle.isTerminated { return .gone }
        if let process = table.identity(target.pid), let start = process.start {
            return start == target.start ? .running : .gone
        }
        return table.exists(target.pid) == false ? .gone : .unsure
    }

    /// Whether one look on the quit queue says the app is gone (`look`): unsure is never gone.
    func isGone(_ target: QuitTarget) async -> Bool {
        await onQueue { look(target) == .gone }
    }

    /// Whether the app went within `wait`: `terminated` once it's seen gone, `stillRunning` when the last look saw it
    /// running, `requestSent` when the last look couldn't tell or the wait was cut short.
    private func watch(_ target: QuitTarget, for wait: Duration) async -> QuitOutcome {
        let deadline = clock() + wait
        while true {
            let seen = await onQueue { look(target) }
            if seen == .gone { return .terminated }
            guard clock() < deadline else { return seen == .running ? .stillRunning : .requestSent }
            await sleep(poll)
            if Task.isCancelled { return .requestSent }
        }
    }

    private func onQueue<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }
}

/// The quit plans agents make (`whole sys quit plan`), in memory in the app: each names exactly one app
/// (`QuitTarget`), with what was observed of it, and is used at most once, within `lifetime`. Nothing is kept
/// across launches, and nothing lists them: a caller needs the id a plan returned. At most `limit` are held: a new
/// plan drops the oldest, which with one lifetime is also the first to expire.
///
/// A plan's time runs on the monotonic clock (`ContinuousClock`, its `deadline`): the store and the quitter's last
/// check both go by it, so setting the Mac's clock back never extends a plan. `expiresAt` is the same moment in wall
/// time, for display and JSON only.
public final class QuitPlans: Sendable {
    public static let defaultLifetime: Duration = .seconds(5 * 60)

    public struct Plan: Sendable, Equatable {
        public var id: String
        public var target: QuitTarget
        public var observed: Observed
        public var createdAt: Date
        /// When it expires, in wall time: shown and sent, never what decides it (`deadline` does).
        public var expiresAt: Date
        /// When it expires, on the monotonic clock: what the store and the quitter check.
        public var deadline: ContinuousClock.Instant

        public init(
            id: String, target: QuitTarget, observed: Observed, createdAt: Date, expiresAt: Date,
            deadline: ContinuousClock.Instant
        ) {
            self.id = id
            self.target = target
            self.observed = observed
            self.createdAt = createdAt
            self.expiresAt = expiresAt
            self.deadline = deadline
        }
    }

    /// What the plan saw of the app: its memory, CPU and GPU, each nil when it couldn't be read.
    public struct Observed: Sendable, Equatable, Codable {
        public var memoryBytes: UInt64?
        public var cpuPercent: Double?
        public var gpuPercent: Double?
        public var observedAt: Date

        public init(memoryBytes: UInt64?, cpuPercent: Double?, gpuPercent: Double?, observedAt: Date) {
            self.memoryBytes = memoryBytes
            self.cpuPercent = cpuPercent
            self.gpuPercent = gpuPercent
            self.observedAt = observedAt
        }

        enum CodingKeys: String, CodingKey { case memoryBytes, cpuPercent, gpuPercent, observedAt }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(memoryBytes, forKey: .memoryBytes)
            try container.encode(cpuPercent, forKey: .cpuPercent)
            try container.encode(gpuPercent, forKey: .gpuPercent)
            try container.encode(observedAt, forKey: .observedAt)
        }
    }

    public enum Lookup: Sendable, Equatable {
        case found(Plan)
        case expired(Plan)
        case unknown
    }

    /// The most plans held at once, expired ones included.
    public static let limit = 16

    private struct Entry {
        var plan: Plan
        /// When it was added, among the others: the oldest goes first.
        var order: Int
    }

    private struct State {
        var entries: [String: Entry] = [:]
        var added = 0
    }

    private let lifetime: Duration
    private let now: @Sendable () -> Date
    private let clock: @Sendable () -> ContinuousClock.Instant
    private let makeID: @Sendable () -> String
    private let state = OSAllocatedUnfairLock(initialState: State())

    /// `now` (wall time, for `createdAt` and `expiresAt`) and `clock` (monotonic, what decides) are for tests.
    public init(
        lifetime: Duration = defaultLifetime, now: @escaping @Sendable () -> Date = { Date() },
        clock: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
        makeID: @escaping @Sendable () -> String = QuitPlans.randomID
    ) {
        self.lifetime = lifetime
        self.now = now
        self.clock = clock
        self.makeID = makeID
    }

    /// How long an expired plan is kept, so applying it says `expired` rather than that there's no such plan.
    static let expiredKept: Duration = .seconds(60 * 60)

    /// A new plan for `target`. Plans past their deadline for over an hour are dropped as new ones come, and with
    /// `limit` held, the oldest goes (applying it then says `plan-not-found`). One lifetime on a monotonic clock: the
    /// oldest is always the first to expire.
    public func add(_ target: QuitTarget, observed: Observed) -> Plan {
        let created = now()
        let instant = clock()
        let seconds = Double(lifetime.components.seconds) + Double(lifetime.components.attoseconds) / 1e18
        let plan = Plan(
            id: makeID(), target: target, observed: observed, createdAt: created,
            expiresAt: created.addingTimeInterval(seconds), deadline: instant + lifetime)
        state.withLock { state in
            state.entries = state.entries.filter { $0.value.plan.deadline + Self.expiredKept > instant }
            while state.entries.count >= Self.limit {
                guard let oldest = state.entries.values.min(by: { $0.order < $1.order }) else { break }
                state.entries[oldest.plan.id] = nil
            }
            state.entries[plan.id] = Entry(plan: plan, order: state.added)
            state.added += 1
        }
        return plan
    }

    /// Takes the plan out: a plan is used once, whatever comes of it. `expired` when its deadline has passed on the
    /// monotonic clock, whatever the wall clock says.
    public func take(_ id: String) -> Lookup {
        let instant = clock()
        guard let plan = state.withLock({ $0.entries.removeValue(forKey: id)?.plan }) else { return .unknown }
        return instant < plan.deadline ? .found(plan) : .expired(plan)
    }

    /// Plans held, expired or not. For tests.
    public var count: Int { state.withLock { $0.entries.count } }

    /// `quit-` and 16 random hex digits: not guessable, and nothing lists them.
    public static func randomID() -> String {
        var generator = SystemRandomNumberGenerator()
        return "quit-" + String(format: "%016llx", generator.next() as UInt64)
    }
}
