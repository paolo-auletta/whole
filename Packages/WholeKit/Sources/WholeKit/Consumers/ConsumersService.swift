import Foundation
import os

/// `whole sys consumers` data (docs/CLI.md): the top consumers of one resource, read now. Never a path: names, bundle
/// ids and pids only, what the process table already tells any process of the user's (AGENTS.md threat model).
public struct ConsumersReport: Sendable, Equatable, Codable {
    public var resource: ConsumerResource
    public var sampledAt: Date
    /// Milliseconds the CPU or GPU values cover. Omitted for memory.
    public var windowMs: Int?
    /// True for GPU: the driver's per-client counters are undocumented, so the values are approximate.
    public var approximate: Bool
    public var consumers: [Entry]

    public struct Entry: Sendable, Equatable, Codable {
        public var name: String
        public var kind: Consumer.Kind
        /// For an app with one. Omitted for a process.
        public var bundleId: String?
        public var pid: Int32
        public var processes: Int
        /// One of the three, the resource's.
        public var memoryBytes: UInt64?
        public var cpuPercent: Double?
        public var gpuPercent: Double?
        /// Whether Whole offers to quit it (`whole sys quit plan`).
        public var quittable: Bool

        public init(_ consumer: Consumer, resource: ConsumerResource) {
            name = consumer.name
            kind = consumer.kind
            bundleId = consumer.bundleID.flatMap(Consumers.cleanText)
            pid = consumer.pid
            processes = consumer.processes
            switch resource {
            case .memory: memoryBytes = UInt64(max(consumer.value, 0).rounded())
            case .cpu: cpuPercent = Self.tenth(consumer.value)
            case .gpu: gpuPercent = Self.tenth(consumer.value)
            }
            quittable = consumer.quittable
        }

        static func tenth(_ value: Double) -> Double { (max(value, 0) * 10).rounded() / 10 }
    }

    public init(resource: ConsumerResource, measured: ConsumerSampler.Measured, sampledAt: Date) {
        self.resource = resource
        self.sampledAt = sampledAt
        windowMs = measured.windowNanoseconds.map { Int($0 / 1_000_000) }
        approximate = resource == .gpu
        consumers = measured.rows.map { Entry($0, resource: resource) }
    }
}

/// Answers `sys.consumers` over IPC (`whole sys consumers`). Read-only.
public struct ConsumersService: IPCHandler {
    public static let method = "sys.consumers"

    private let sampler: ConsumerSampler

    public init(sampler: ConsumerSampler) {
        self.sampler = sampler
    }

    /// Reads `{resource}`, or a `usage` error.
    public static func resource(_ params: JSONValue) throws(WholeError) -> ConsumerResource {
        guard case .string(let name)? = params["resource"], let resource = ConsumerResource(rawValue: name) else {
            throw WholeError(.usage, "The resource must be memory, cpu or gpu.")
        }
        return resource
    }

    public func respond(to method: String, params: JSONValue) async -> IPCReply {
        guard method == Self.method else { return .unsupported(method) }
        let resource: ConsumerResource
        do { resource = try Self.resource(params) } catch { return .failure(error) }
        guard let measured = await sampler.consumers(resource) else {
            return .failure(
                WholeError(
                    .internal,
                    resource == .gpu
                        ? "Couldn't read the GPU's clients." : "Couldn't read the process table.",
                    hint: resource == .gpu ? "Some Macs (and virtual machines) don't report GPU time per app." : nil))
        }
        do {
            return .data(
                try WholeJSON.value(of: ConsumersReport(resource: resource, measured: measured, sampledAt: Date())))
        } catch {
            return .failure(WholeError(.internal, "Couldn't encode the consumers: \(error)"))
        }
    }
}

/// A quit plan as `whole sys quit plan` returns it.
public struct QuitPlanReport: Sendable, Equatable, Codable {
    public var planId: String
    public var app: App
    public var observed: QuitPlans.Observed
    public var expiresAt: Date

    public struct App: Sendable, Equatable, Codable {
        public var name: String
        public var bundleId: String
        public var pid: Int32
        public var startedAt: Date
    }

    public init(_ plan: QuitPlans.Plan) {
        planId = plan.id
        app = App(
            name: plan.target.name, bundleId: plan.target.bundleID, pid: plan.target.pid,
            startedAt: plan.target.start.date)
        observed = plan.observed
        expiresAt = plan.expiresAt
    }
}

/// What `whole sys quit apply` returns.
public struct QuitApplyReport: Sendable, Equatable, Codable {
    public var planId: String
    public var outcome: QuitOutcome
    public var app: QuitPlanReport.App

    public init(plan: QuitPlans.Plan, outcome: QuitOutcome) {
        planId = plan.id
        self.outcome = outcome
        app = QuitPlanReport(plan).app
    }
}

/// Answers `sys.quit.plan` and `sys.quit.apply` over IPC (`whole sys quit`): an agent quits an app only plan → apply
/// (AGENTS.md, "Threat model and safety rules").
///
/// - **plan** takes a bundle id, never a pid, a process name or "the top consumer". It first finds the one running app
///   with that id, from the running apps alone: no app, or more than one app with that id or that bundle (whatever
///   their kind, before asking which Whole would quit: `QuitRules.copies`), and it answers having read no process.
///   Then it reads who that one app's process is (`ProcessTable.identity`, nothing measured): one Whole doesn't offer
///   to quit is refused there. Then it reads what the app uses (its memory now, its CPU and GPU over half a
///   second), checks it's still the same one, and keeps a plan naming exactly that app (`QuitTarget`, with its own
///   instance) for five minutes, among at most `QuitPlans.limit`. Nothing is sent.
/// - **apply** takes only a plan id. At most `QuitAdmission.defaultLimit` applies are at work at once, counted until
///   the quitter is done with them (whether or not their caller is still there): one more is `quit-busy`, and its
///   plan stays to be applied later. The plan is used once. It checks the app is still the same (`AppQuitter`) and
///   asks it to quit the normal way, unless the caller went away or the plan expired while it waited its turn, then
///   reports what came of it. There is no force option, signal or priority.
public struct QuitService: IPCHandler {
    public static let planMethod = "sys.quit.plan"
    public static let applyMethod = "sys.quit.apply"

    private let sampler: ConsumerSampler
    private let quitter: AppQuitter
    private let plans: QuitPlans
    private let applies: QuitAdmission
    private let now: @Sendable () -> Date

    /// `applies` bounds the applies at work at once (`QuitAdmission.defaultLimit`); tests pass their own to watch it.
    public init(
        sampler: ConsumerSampler, quitter: AppQuitter, plans: QuitPlans, applies: QuitAdmission = QuitAdmission(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.sampler = sampler
        self.quitter = quitter
        self.plans = plans
        self.applies = applies
        self.now = now
    }

    public func respond(to method: String, params: JSONValue) async -> IPCReply {
        do {
            switch method {
            case Self.planMethod: return try await plan(params)
            case Self.applyMethod: return try await apply(params)
            default: return .unsupported(method)
            }
        } catch {
            return .failure(error)
        }
    }

    /// A bundle id: 1 to 255 bytes of letters, digits, `.`, `-` and `_`.
    public static func bundleID(_ params: JSONValue) throws(WholeError) -> String {
        guard case .string(let id)? = params["bundleId"], QuitRules.isValidBundleID(id) else {
            throw WholeError(.usage, "The app must be a bundle id, such as com.apple.TextEdit.")
        }
        return id
    }

    /// A plan id as `QuitPlans` makes them.
    public static func planID(_ params: JSONValue) throws(WholeError) -> String {
        guard case .string(let id)? = params["planId"], (1...64).contains(id.utf8.count),
            id.utf8.allSatisfy({ $0.isBundleIDByte })
        else { throw WholeError(.usage, "The plan id must be one that whole sys quit plan returned.") }
        return id
    }

    /// The one running app a plan for `bundleID` may name, from the running apps alone; or why there's none. No app
    /// is `app-not-running`; more than one with that id, or another with its bundle (`QuitRules.copies`, whatever
    /// their kind, before anything is asked of the rules) is `app-not-quittable`.
    static func candidate(_ bundleID: String, apps: [RunningApp]) throws(WholeError) -> RunningApp {
        let matching = apps.filter { $0.bundleID?.lowercased() == bundleID.lowercased() }
        guard let app = matching.first else {
            throw WholeError(
                .appNotRunning, "No running app has the bundle id \(bundleID).",
                hint: "Run whole sys consumers --json to see the running apps and their bundle ids.")
        }
        guard matching.count == 1, QuitRules.copies(of: app, among: apps) == 1 else {
            throw WholeError(
                .appNotQuittable, "More than one copy of \(bundleID) is running, so a plan can't name just one.",
                hint: "Quit the one you mean yourself.")
        }
        return app
    }

    /// `app` as a quit target, from its own process (who it is, nothing measured); or `app-not-quittable`.
    static func target(_ app: RunningApp, process: ProcessReading?, table: ProcessTable) throws(WholeError)
        -> QuitTarget
    {
        guard
            let target = QuitRules.target(
                app: app, process: process, uid: table.uid, ownPID: table.ownPID, ownBundleID: table.ownBundleID)
        else {
            throw WholeError(
                .appNotQuittable,
                "Whole doesn't quit \(app.bundleID ?? "that app"): it's part of macOS, Whole itself, or not an app with a window or menu bar item."
            )
        }
        return target
    }

    private func plan(_ params: JSONValue) async throws(WholeError) -> IPCReply {
        let bundleID = try Self.bundleID(params)
        // Which app, before anything is measured: the running apps alone, then who that one app's process is.
        guard let apps = await sampler.apps() else { throw Self.unreadable }
        let app = try Self.candidate(bundleID, apps: apps)
        guard !Task.isCancelled else { throw Self.unreadable }
        // Distinguish a process that exited or couldn't be read from one refused by QuitRules.
        let identity: ProcessReading
        switch await sampler.identity(of: app.pid) {
        case .found(let reading):
            identity = reading
        case .gone:
            throw WholeError(
                .appNotRunning, "No running app has the bundle id \(bundleID).",
                hint: "Run whole sys consumers --json to see the running apps and their bundle ids.")
        case .unreadable:
            guard !Task.isCancelled else { throw Self.unreadable }
            if app.handle?.isTerminated == true {
                throw WholeError(
                    .appNotRunning, "No running app has the bundle id \(bundleID).",
                    hint: "Run whole sys consumers --json to see the running apps and their bundle ids.")
            }
            throw Self.unreadable
        }
        let target = try Self.target(app, process: identity, table: sampler.table)

        // CPU and GPU over one window; memory from its second snapshot.
        guard !Task.isCancelled, let before = await sampler.snapshot(gpu: true) else { throw Self.unreadable }
        await sampler.waitOutWindow()
        guard !Task.isCancelled, let after = await sampler.snapshot(gpu: true) else { throw Self.unreadable }
        // Still that one app, and still the only one.
        let again = try Self.candidate(bundleID, apps: after.apps)
        let still = try Self.target(again, process: after.processes[again.pid], table: sampler.table)
        guard still.pid == target.pid, still.start == target.start else {
            throw WholeError(
                .appNotRunning, "\(bundleID) quit or restarted while Whole measured it.",
                hint: "Make a new plan with whole sys quit plan --app \(bundleID).")
        }

        func value(_ resource: ConsumerResource) -> Double? {
            sampler.rank(resource, previous: before, current: after, limit: .max)?
                .first { $0.kind == .app && $0.pid == target.pid }?.value
        }
        let observed = QuitPlans.Observed(
            memoryBytes: value(.memory).map { UInt64(max($0, 0).rounded()) },
            cpuPercent: value(.cpu).map(ConsumersReport.Entry.tenth),
            gpuPercent: value(.gpu).map(ConsumersReport.Entry.tenth), observedAt: now())
        return try Self.encode(QuitPlanReport(plans.add(target, observed: observed)))
    }

    private func apply(_ params: JSONValue) async throws(WholeError) -> IPCReply {
        let id = try Self.planID(params)
        // Admitted before the plan is taken: a refused apply leaves its plan to be applied later.
        guard applies.admit() else {
            throw WholeError(
                .quitBusy,
                "Whole is still working on \(applies.limit) quit requests. The plan wasn't used.",
                hint: "Wait a few seconds, then run whole sys quit apply \(id) again.")
        }
        // Held until the quitter returns, which is once its last item on the quit queue has run, even for a caller
        // that went away: a stalled quitter holds its slots.
        defer { applies.release() }
        switch plans.take(id) {
        case .unknown:
            throw WholeError(
                .planNotFound, "There's no quit plan \(id), or it was already applied.",
                hint: "Make a new one with whole sys quit plan --app <bundle-id>.")
        case .expired(let plan):
            return try Self.encode(QuitApplyReport(plan: plan, outcome: .expired))
        case .found(let plan):
            let outcome = await quitter.quit(plan.target, source: "a plan", deadline: plan.deadline)
            return try Self.encode(QuitApplyReport(plan: plan, outcome: outcome))
        }
    }

    private static let unreadable = WholeError(.internal, "Couldn't read the process table.")

    private static func encode(_ value: some Encodable) throws(WholeError) -> IPCReply {
        do { return .data(try WholeJSON.value(of: value)) } catch {
            throw WholeError(.internal, "Couldn't encode the reply: \(error)")
        }
    }
}

extension UInt8 {
    fileprivate var isBundleIDByte: Bool {
        (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(self) || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(self)
            || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(self) || self == UInt8(ascii: ".")
            || self == UInt8(ascii: "-") || self == UInt8(ascii: "_")
    }
}

extension WholeError.Code {
    public static let appNotRunning: Self = "app-not-running"
    public static let appNotQuittable: Self = "app-not-quittable"
    public static let planNotFound: Self = "plan-not-found"
    public static let quitBusy: Self = "quit-busy"
}

/// How many `whole sys quit apply` requests are at work at once, whatever became of the stored plans and the IPC
/// connections: one is counted from its admission until the quitter has returned, which is after its last item on the
/// quit queue has run, so a stalled quitter can't collect more work than `limit` as callers come and go.
public final class QuitAdmission: Sendable {
    public static let defaultLimit = 4

    public let limit: Int
    private let count = OSAllocatedUnfairLock(initialState: 0)

    public init(limit: Int = defaultLimit) {
        self.limit = limit
    }

    /// Counts one more, or false (and counts nothing) when `limit` are at work.
    func admit() -> Bool {
        count.withLock { count in
            guard count < limit else { return false }
            count += 1
            return true
        }
    }

    func release() {
        count.withLock { $0 = max($0 - 1, 0) }
    }

    /// Applies at work now.
    public var outstanding: Int { count.withLock { $0 } }
}
