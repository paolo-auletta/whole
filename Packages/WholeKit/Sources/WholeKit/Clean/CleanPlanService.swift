import Dispatch
import Foundation
import Synchronization

/// `clean.plan`, `clean.plan.last` and `clean.show`, over the app's one `CleanPlans`. The Disk page also uses this
/// store for its inspected plan and Safe run.
///
/// The catalog, the chokepoint and the planner are built once, for the first request that needs them, on an owned
/// queue: launching Whole pays nothing for them. `clean.plan` runs in the request's task, so a client that goes away
/// stops it, and Whole answers `timeout` itself before the client gives up. One plan is made at a time. Only a live
/// plan's own reply has names: progress, summaries and errors never do.
public struct CleanPlanService: IPCHandler {
    public static let planMethod = "clean.plan"
    public static let lastMethod = "clean.plan.last"
    public static let showMethod = "clean.show"
    public static let methods = [planMethod, lastMethod, showMethod]

    /// Under the CLI's 120 s, with room to connect and to send the reply. Waiting for another plan counts.
    static let planTimeout = Duration.seconds(110)

    typealias Make = @Sendable () throws -> CleanPlans

    private let plans: Lazy
    /// The real home's, for `CleanSessionService`: reading them needs no catalog.
    let sessions: CleanSessions?
    private let summaries: CleanPlanSummaryStore
    private let planTimeout: Duration
    private let progressInterval: Duration
    private let turns = ScanTurns()
    #if DEBUG
        /// The made-up home of `CleanPlanFixture`, built by the first request for it. Its summaries are dropped.
        private let fixture: Lazy
    #endif

    /// `resources` is the app's `Contents/Resources`, `apps` lists the running apps, and `access` is the non-prompting
    /// Full Disk Access probe.
    public init(
        flavor: Flavor, resources: URL?, summaries: CleanPlanSummaryStore,
        apps: @escaping @Sendable () -> CleanProcessCheck.Enumeration<RunningApp>?,
        access: @escaping @Sendable () async -> FullDiskAccess
    ) {
        let sessions = CleanSessions(flavor: flavor)
        self.init(summaries: summaries, sessions: sessions) {
            guard let data = CleanRulesService.catalogData(in: resources), let catalog = try? CleanCatalog(data: data)
            else { throw CleanRulesService.unreadableCatalog }
            let planner = CleanPlanner(
                catalog: catalog, sources: .init(apps: apps), chokepoint: DeletionChokepoint(flavor: flavor),
                access: access)
            return CleanPlans(planner: planner, summaries: summaries, sessions: sessions)
        }
    }

    #if DEBUG
        /// Internal, so tests choose the homes and shorten the limits.
        init(
            summaries: CleanPlanSummaryStore, planTimeout: Duration = Self.planTimeout,
            progressInterval: Duration = .milliseconds(250), loadTimeout: Duration = .seconds(5),
            sessions: CleanSessions? = nil,
            fixture: @escaping Make = {
                try CleanPlanFixture.make(summaries: .init(load: { _ in nil }, save: { _ in }))
            },
            make: @escaping Make
        ) {
            self.summaries = summaries
            self.sessions = sessions
            self.planTimeout = planTimeout
            self.progressInterval = progressInterval
            plans = Lazy(timeout: loadTimeout, make)
            self.fixture = Lazy(timeout: loadTimeout, fixture)
        }
    #else
        private init(summaries: CleanPlanSummaryStore, sessions: CleanSessions?, make: @escaping Make) {
            self.summaries = summaries
            self.sessions = sessions
            planTimeout = Self.planTimeout
            progressInterval = .milliseconds(250)
            plans = Lazy(timeout: .seconds(5), make)
        }
    #endif

    public func respond(to method: String, params: JSONValue) async -> IPCReply {
        await respond(to: method, params: params, progress: .ignored)
    }

    public func respond(to method: String, params: JSONValue, progress: IPCProgress) async -> IPCReply {
        do {
            switch method {
            case Self.planMethod: return .data(try WholeJSON.value(of: await plan(params, progress)))
            case Self.lastMethod:
                let preset = try Self.preset(try Self.fields(params, ["preset"]))
                let summary = try summaries.load(preset).map { try WholeJSON.value(of: $0) }
                return .data(.object(["preset": .string(preset.rawValue), "summary": summary ?? .null]))
            case Self.showMethod: return .data(try WholeJSON.value(of: await show(params)))
            default: return .unsupported(method)
            }
        } catch let error as WholeError {
            return .failure(error)
        } catch {
            // Without its text, which could hold a path.
            return .failure(WholeError(.internal, "Couldn't answer the cleaning plan request."))
        }
    }

    /// The last saved summary for `preset`, without scanning or loading the planner.
    public func lastSummary(_ preset: CleanPreset) -> CleanPlanSummary? {
        summaries.load(preset)
    }

    /// Passively refreshes and persists the summary for `preset` through the shared planner and scan queue,
    /// without taking a live plan slot. Cancelling the calling task cancels the scan and keeps the previous summary.
    public func refreshSummary(
        _ preset: CleanPreset,
        progress: @escaping @Sendable (CleanPlanProgress) -> Void = { _ in }
    ) async throws -> CleanPlanSummary {
        try await runRefresh(preset, source: plans, progress: progress)
    }

    #if DEBUG
        /// Debug-only overload that can run against `CleanPlanFixture` instead of the real home.
        public func refreshSummary(
            _ preset: CleanPreset, fixture useFixture: Bool,
            progress: @escaping @Sendable (CleanPlanProgress) -> Void = { _ in }
        ) async throws -> CleanPlanSummary {
            try await runRefresh(preset, source: useFixture ? fixture : plans, progress: progress)
        }
    #endif

    /// Local Disk UI only. No path goes to IPC or to the saved summary.
    func quickCleanBytes(in folder: String, matching summary: CleanPlanSummary) -> UInt64? {
        plans.existing?.quickCleanBytes(in: folder, matching: summary)
    }

    public func watchesApplication(_ bundleID: String) -> Bool {
        guard let catalog = plans.existing?.planner.catalog else { return true }
        return catalog.rules.contains { rule in
            rule.tier == .safe && rule.guards.processes.contains { $0.bundleID == bundleID }
        }
    }

    func invalidatePrepared() {
        plans.existing?.invalidatePrepared()
        #if DEBUG
            fixture.existing?.invalidatePrepared()
        #endif
    }

    private func runRefresh(
        _ preset: CleanPreset, source: Lazy,
        progress: @escaping @Sendable (CleanPlanProgress) -> Void
    ) async throws -> CleanPlanSummary {
        try await withDeadline { [source, turns] in
            guard await turns.acquire() else { throw CancellationError() }
            do {
                let summary = try await source.value().refreshSummary(preset, progress: progress)
                await turns.release()
                return summary
            } catch {
                await turns.release()
                throw error
            }
        }
    }

    /// Opens a review for the app's own window: a live plan in a new session, or in `session`. Passive checks use
    /// `refreshSummary`, which starts none.
    public func review(
        _ preset: CleanPreset, in session: CleanPlanSession = .new,
        progress: @escaping @Sendable (CleanPlanProgress) -> Void = { _ in }
    ) async throws -> CleanPlan {
        try await preview(preset, in: session, progress: progress).plan
    }

    /// The same, with the store's own deadline for the plan, for `CleanReviewController`. Debug builds can use
    /// `CleanPlanFixture` instead of the real home.
    func preview(
        _ preset: CleanPreset, in session: CleanPlanSession, fixture useFixture: Bool = false,
        progress: @escaping @Sendable (CleanPlanProgress) -> Void = { _ in }
    ) async throws -> CleanPlans.Preview {
        #if DEBUG
            let source = useFixture ? fixture : plans
        #else
            let source = plans
        #endif
        return try await make(preset, .init(session: session, origin: .app), from: source, progress: progress)
    }

    func discardPreview(_ id: String, fixture useFixture: Bool = false) async {
        #if DEBUG
            let source = useFixture ? fixture : plans
        #else
            let source = plans
        #endif
        try? await source.value().discardPreview(id)
    }

    func runSafe(
        _ id: String, only: Set<String>, engine: CleanEngine,
        progress: @escaping @Sendable (CleanRunProgress) -> Void
    ) async throws -> CleanRunResult {
        guard !only.isEmpty else {
            throw WholeError(.cleanSelectionInvalid, "Select at least one Safe item.")
        }
        let owner = try await owner(of: id)
        var engine = engine
        #if DEBUG
            if owner.isFixture { engine = CleanPlanFixture.engine(for: owner.plans) }
        #endif
        return try await engine.run(
            .init(planID: id, command: .safe, only: only), of: owner.plans, origin: .app, progress: progress)
    }

    /// Removes Whole's own expired session files, once at launch. It touches nothing else and makes no folder.
    public func pruneSessions() async { _ = try? await sessions?.store.prune() }

    // MARK: - Planning

    private func plan(_ params: JSONValue, _ progress: IPCProgress) async throws -> CleanPlan {
        var source = plans
        #if DEBUG
            let fields = try Self.fields(params, ["preset", "session", "fixture"])
            if let value = fields["fixture"] {
                guard value == .bool(true) else { throw WholeError(.usage, "fixture can only be true.") }
                source = fixture
            }
        #else
            let fields = try Self.fields(params, ["preset", "session"])
        #endif
        let preset = try Self.preset(fields)
        let session = try Self.session(fields).map { CleanSessionRequest(session: $0, origin: .cli) }
        let throttle = Throttle(progressInterval, progress)
        let plan = try await make(preset, session, from: source) { throttle.report($0) }.plan
        if let store = source.existing {
            progress.delivery?.onFailure { [id = plan.id] in
                Task { await store.discardPreview(id) }
            }
        }
        return plan
    }

    private func make(
        _ preset: CleanPreset, _ session: CleanSessionRequest?, from source: Lazy,
        progress: @escaping @Sendable (CleanPlanProgress) -> Void
    ) async throws -> CleanPlans.Preview {
        // A cancelled or timed-out caller may leave while the session write is still committing.
        // Whichever side observes both publication and abandonment owns revocation.
        let handoff = Mutex<(published: (CleanPlans, String)?, abandoned: Bool)>((nil, false))
        do {
            return try await withDeadline { [source, turns] in
                guard await turns.acquire() else { throw CancellationError() }
                do {
                    let plans = try await source.value()
                    let preview = try await plans.preview(preset, in: session, progress: progress)
                    let abandoned = handoff.withLock { state in
                        state.published = (plans, preview.plan.id)
                        return state.abandoned
                    }
                    if abandoned { await plans.discardPreview(preview.plan.id) }
                    await turns.release()
                    return preview
                } catch {
                    await turns.release()
                    throw error
                }
            }
        } catch {
            let orphan = handoff.withLock { state in
                state.abandoned = true
                return state.published
            }
            if let (plans, id) = orphan { await plans.discardPreview(id) }
            throw error
        }
    }

    /// Answers at the deadline even if a system call is stuck. The work is cancelled then, or when this task is, and
    /// keeps its turn until it has really stopped.
    func withDeadline<T: Sendable>(
        _ work: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let deadline = ContinuousClock.now + planTimeout
        let (results, first) = AsyncStream.makeStream(
            of: Result<T, any Error>.self, bufferingPolicy: .bufferingOldest(1))
        let working = Task {
            do { first.yield(.success(try await work())) } catch { first.yield(.failure(error)) }
        }
        let timer = Task {
            try await Task.sleep(until: deadline, clock: .continuous)
            first.yield(
                .failure(
                    WholeError(
                        .timeout, "Making the cleaning plan took too long.", hint: "Try again.")))
            working.cancel()
        }
        defer {
            working.cancel()
            timer.cancel()
        }
        for await result in results { return try result.get() }
        throw CancellationError()  // The stream ends without a result only when this task is cancelled.
    }

    private func show(_ params: JSONValue) async throws -> CleanPlan {
        let id = try Self.planID(try Self.fields(params, ["planId"]))
        return try await owner(of: id).plans.show(id)
    }

    /// The one place that has, or had, the plan `id`, so what runs it (`CleanRunService`) uses the same store as
    /// `clean.show`. An id nobody knows belongs to the real plans, which say so.
    func owner(of id: String) async throws -> (plans: CleanPlans, isFixture: Bool) {
        #if DEBUG
            if let made = fixture.existing {
                do {
                    _ = try await made.show(id)
                    return (made, true)
                } catch let error as WholeError {
                    // Used and expired ones are still the fixture's.
                    if error.code != .cleanPlanNotFound { return (made, true) }
                }
            }
        #endif
        return (try await plans.value(), false)
    }

    /// The sessions that have `id`: the Debug fixture's are in its made-up home, and no real one is ever found there.
    func sessions(of id: String) async throws -> CleanSessions {
        #if DEBUG
            if let made = fixture.existing?.sessions {
                do {
                    _ = try await made.store.detail(id)
                    return made
                } catch {
                    if error.code != .cleanSessionNotFound { return made }
                }
            }
        #endif
        guard let sessions else { throw CleanSessions.unavailable }
        return sessions
    }

    // MARK: - Parameters

    static func fields(_ params: JSONValue, _ known: Set<String>) throws(WholeError) -> [String: JSONValue] {
        guard case .object(let fields) = params, known.isSuperset(of: fields.keys) else {
            throw WholeError(.usage, "Expected only these parameters: \(known.sorted().joined(separator: ", ")).")
        }
        return fields
    }

    static func planID(_ fields: [String: JSONValue]) throws(WholeError) -> String {
        guard case .string(let id)? = fields["planId"], CleanLogService.validPlanID(id) else {
            throw WholeError(.usage, "planId must be a nonempty id of at most 256 bytes without controls.")
        }
        return id
    }

    /// Nil without one: a plain plan is in no session.
    private static func session(_ fields: [String: JSONValue]) throws(WholeError) -> CleanPlanSession? {
        guard let value = fields["session"] else { return nil }
        guard case .string(let id) = value else {
            throw WholeError(.usage, "session must be new or a session's id.")
        }
        if id == "new" { return .new }
        try CleanSessionStorage.validateSessionID(id)
        return .existing(id)
    }

    private static func preset(_ fields: [String: JSONValue]) throws(WholeError) -> CleanPreset {
        guard case .string(let name)? = fields["preset"], let preset = CleanPreset(rawValue: name) else {
            throw WholeError(.usage, "The preset must be light, balanced or deep.")
        }
        return preset
    }

    // MARK: - Parts

    /// One `CleanPlans`, built on its own queue by the first request that needs it. A failure is tried again next time.
    private final class Lazy: Sendable {
        private let made: Made
        private let reader: BlockingReader<Result<CleanPlans, WholeError>>

        private final class Made: Sendable { let plans = Mutex<CleanPlans?>(nil) }

        init(timeout: Duration, _ make: @escaping Make) {
            let made = Made()
            self.made = made
            // The reader runs one read at a time, so two first requests can't build two.
            reader = BlockingReader(on: DispatchQueue(label: "dev.whole.clean.plans", qos: .utility), timeout: timeout)
            {
                if let plans = made.plans.withLock({ $0 }) { return .success(plans) }
                do {
                    let plans = try make()
                    made.plans.withLock { $0 = plans }
                    return .success(plans)
                } catch {
                    return .failure(
                        error as? WholeError ?? WholeError(.internal, "Couldn't prepare Whole's cleaning plans."))
                }
            }
        }

        var existing: CleanPlans? { made.plans.withLock { $0 } }

        func value() async throws -> CleanPlans {
            if let existing { return existing }
            guard let result = await reader.value() else {
                try Task.checkCancellation()
                throw WholeError(.timeout, "Preparing Whole's cleaning plans took too long.")
            }
            return try result.get()
        }
    }

    /// Sends the first report of each phase, then one per interval: `measuring` reports every item.
    private final class Throttle: Sendable {
        private let interval: Duration
        private let progress: IPCProgress
        private let last = Mutex<(phase: CleanPlanProgress.Phase, at: ContinuousClock.Instant)?>(nil)

        init(_ interval: Duration, _ progress: IPCProgress) {
            self.interval = interval
            self.progress = progress
        }

        func report(_ value: CleanPlanProgress) {
            let now = ContinuousClock.now
            let due = last.withLock { last in
                if let last, last.phase == value.phase, now - last.at < interval { return false }
                last = (value.phase, now)
                return true
            }
            guard due, let data = try? WholeJSON.value(of: value) else { return }
            progress.report(data)
        }
    }
}
