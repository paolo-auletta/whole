import Foundation
import Synchronization

/// Live plans, in memory only: quitting Whole drops them all. Looking one up, checking it and using it up is one
/// synchronous step of this actor, so a plan works once. #111 adds its approvals here.
public actor CleanPlans {
    /// Enough for a review window, an agent or two and a pending approval. Each can hold a plan's snapshots.
    static let defaultCapacity = 4
    public static let lifetime = Duration.seconds(15 * 60)

    private struct Live {
        let plan: CleanFrozenPlan
        let expires: ContinuousClock.Instant
    }
    private enum End { case used, expired }

    nonisolated let planner: CleanPlanner
    /// Nil only in tests: then plans and runs keep no session.
    nonisolated let sessions: CleanSessions?
    private let summaries: CleanPlanSummaryStore
    private let capacity: Int
    private let maxPayloadBytes: Int
    /// Keeps counting during sleep, and the user can't set it.
    private let clock: @Sendable () -> ContinuousClock.Instant
    private let now: @Sendable () -> Date
    private var live: [String: Live] = [:]
    /// Plans being written to their session, each with a place already.
    private var reserved = 0
    // A summary already measured the items. Only the next app preview without keeps may reuse that work.
    private nonisolated let scanGeneration = Atomic<UInt64>(0)

    // Only the most recent measurement, separate from the path-free persisted summary.
    private nonisolated let folderIndex = Mutex<(CleanPlanSummary, [String: UInt64])?>(nil)

    nonisolated func quickCleanBytes(in folder: String, matching summary: CleanPlanSummary) -> UInt64? {
        folderIndex.withLock { index in
            guard let index, index.0 == summary else { return nil }
            return index.1[folder]
        }
    }

    nonisolated func invalidatePrepared() {
        folderIndex.withLock { $0 = nil }
        scanGeneration.wrappingAdd(1, ordering: .sequentiallyConsistent)
    }

    private var prepared: (generation: UInt64, draft: CleanPlanDraft, checked: Date, until: ContinuousClock.Instant)?
    private var eviction: Task<Void, Never>?

    private func evictPrepared(_ deadline: ContinuousClock.Instant) {
        if !Task.isCancelled, prepared?.until == deadline { forgetPrepared() }
    }

    private func forgetPrepared() {
        eviction?.cancel()
        eviction = nil
        prepared = nil
    }
    /// Why recent plans are gone, for a better error. Ids only.
    private var ended: [(id: String, end: End)] = []

    public init(planner: CleanPlanner, summaries: CleanPlanSummaryStore) {
        self.init(planner: planner, summaries: summaries, capacity: Self.defaultCapacity)
    }

    init(planner: CleanPlanner, summaries: CleanPlanSummaryStore, sessions: CleanSessions?) {
        self.init(planner: planner, summaries: summaries, capacity: Self.defaultCapacity, sessions: sessions)
    }

    init(
        planner: CleanPlanner, summaries: CleanPlanSummaryStore, capacity: Int,
        maxPayloadBytes: Int = FrameCodec.maxPayloadBytes, sessions: CleanSessions? = nil,
        clock: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.planner = planner
        self.summaries = summaries
        self.sessions = sessions
        self.capacity = capacity
        self.maxPayloadBytes = maxPayloadBytes
        self.clock = clock
        self.now = now
    }

    /// Makes a plan and keeps it. Failing or being cancelled keeps nothing and leaves the last summary as it was.
    public func plan(
        _ preset: CleanPreset = .balanced, progress: @escaping @Sendable (CleanPlanProgress) -> Void = { _ in }
    ) async throws -> CleanPlan {
        try await plan(preset, in: nil, progress: progress)
    }

    /// The same, in a session: what it keeps stays out of the plan, and the plan is kept only once it's recorded there.
    /// Without one, no session is read or written.
    func plan(
        _ preset: CleanPreset, in session: CleanSessionRequest?,
        progress: @escaping @Sendable (CleanPlanProgress) -> Void = { _ in }
    ) async throws -> CleanPlan {
        try await preview(preset, in: session, progress: progress).plan
    }

    /// A kept plan with the moment this store lets it go, for the app's own review: its `expiresAt` is wall-clock time,
    /// which the user can set back.
    struct Preview: Sendable {
        let plan: CleanPlan
        let expires: ContinuousClock.Instant
    }

    func preview(
        _ preset: CleanPreset, in session: CleanSessionRequest?,
        progress: @escaping @Sendable (CleanPlanProgress) -> Void = { _ in }
    ) async throws -> Preview {
        try checkCapacity()  // Before the work, and again after it.
        var kept: [CleanDismissal] = []
        var held: String?
        defer { if let held { sessions?.release(held) } }
        if let session {
            guard let sessions else { throw CleanSessions.unavailable }
            if case .existing(let id) = session.session {
                kept = try await sessions.kept(in: id)
                sessions.hold(id)
                held = id
            }
        }
        let cached = prepared
        forgetPrepared()
        if session?.origin == .app, kept.isEmpty,
            let cached, cached.generation == scanGeneration.load(ordering: .sequentiallyConsistent),
            cached.draft.preset == preset, clock() + .seconds(10) < cached.until
        {
            try Task.checkCancellation()
            return try await keep(cached.draft, in: session, measuredAt: cached.checked, deadline: cached.until)
        }
        let draft = try await planner.draft(preset, kept: kept, progress: progress)
        try Task.checkCancellation()
        return try await keep(draft, in: session)
    }

    /// Passively refreshes and saves a preset's summary without taking a live plan slot.
    /// Failing or being cancelled leaves the last summary as it was, and never affects live plans.
    public func refreshSummary(
        _ preset: CleanPreset = .balanced, progress: @escaping @Sendable (CleanPlanProgress) -> Void = { _ in }
    ) async throws -> CleanPlanSummary {
        let generation = scanGeneration.load(ordering: .sequentiallyConsistent)
        forgetPrepared()
        let draft = try await planner.draft(preset, progress: progress)
        guard generation == scanGeneration.load(ordering: .sequentiallyConsistent) else { throw CancellationError() }
        try Task.checkCancellation()
        let checkedAt = Date(timeIntervalSince1970: now().timeIntervalSince1970.rounded(.down))
        let summary = CleanPlanSummary(
            preset: draft.preset, checkedAt: checkedAt,
            complete: draft.coverage.allSatisfy { $0.status == .complete },
            coverage: draft.coverage, totals: draft.totals)
        if sessions != nil {
            forgetPrepared()
            let until = clock() + Self.lifetime
            prepared = (generation, draft, checkedAt, until)
            eviction = Task { [weak self] in
                try? await Task.sleep(for: Self.lifetime)
                await self?.evictPrepared(until)
            }
        }
        folderIndex.withLock { $0 = (summary, draft.folderBytes) }
        summaries.save(summary)
        return summary
    }

    /// Only the app controller that received this plan ID calls this when discarding its preview.
    func discardPreview(_ id: String) {
        if live[id] != nil { end(id, .expired) }
    }

    /// A live plan as it was made.
    public func show(_ id: String) throws -> CleanPlan { try lookUp(id).plan }

    /// The last summary for a preset, from the last plan made with it. Nil when there was none. Never plans.
    public nonisolated func lastSummary(_ preset: CleanPreset) -> CleanPlanSummary? { summaries.load(preset) }

    /// Checks a live plan and a narrowed selection, and uses the plan up. `only` and `exclude` hold ids of selected
    /// items, and only Safe ones for `safe`. A refusal, or a caller that already went away, leaves the plan as it was.
    /// An empty selection is fine: there's nothing to clean. Review items are always refused: approvals don't exist
    /// yet, and #111 checks and uses them up in this same step.
    func use(
        _ id: String, for command: CleanRunCommand = .apply, only: Set<String>? = nil, exclude: Set<String> = []
    ) throws -> CleanPlanUse {
        try Task.checkCancellation()
        let frozen = try lookUp(id)
        let executable = frozen.plan.items.filter(\.isExecutable)
        let selected = command == .safe ? executable.filter { $0.authorization == .automatic } : executable
        guard (only ?? []).union(exclude).isSubset(of: selected.map(\.id)) else {
            throw WholeError(
                .cleanSelectionInvalid,
                command == .safe
                    ? "The selection names something that isn't a selected Safe item of this plan."
                    : "The selection names an item this plan doesn't select.")
        }
        let chosen = selected.filter { only?.contains($0.id) ?? true && !exclude.contains($0.id) }
        guard chosen.allSatisfy({ $0.authorization == .automatic }) else {
            throw WholeError(.cleanApprovalRequired, "The selection has items that need approval.")
        }
        // The run releases it, once it's recorded.
        if let session = frozen.plan.sessionID { sessions?.hold(session, plan: id) }
        end(id, .used)
        return CleanPlanUse(frozen: frozen, items: chosen.compactMap { frozen.items[$0.id] })
    }

    // MARK: - Keeping

    private func keep(
        _ draft: CleanPlanDraft, in session: CleanSessionRequest?, measuredAt: Date? = nil,
        deadline: ContinuousClock.Instant? = nil
    ) async throws -> Preview {
        try checkCapacity()
        reserved += 1
        defer { reserved -= 1 }
        let expires = deadline ?? (clock() + Self.lifetime)
        // Whole seconds, as they're written, so `show` gives the same reply.
        let checkedAt = Date(timeIntervalSince1970: now().timeIntervalSince1970.rounded(.down))
        var frozen = CleanFrozenPlan(
            draft, id: UUID().uuidString.lowercased(), checkedAt: measuredAt ?? checkedAt,
            expiresAt: (measuredAt ?? checkedAt).addingTimeInterval(Double(Self.lifetime.components.seconds)))
        // The reply must fit whole, with the longest request id escaped in full. Nothing is cut to make it fit.
        let id = String(repeating: "\u{1}", count: IPCProtocol.maxRequestIDBytes)
        if session != nil { frozen.plan.sessionID = String(repeating: "0", count: 16) }  // The longest.
        do {
            _ = try FrameCodec.encode(
                .result(.init(id: id, data: try WholeJSON.value(of: frozen.plan))), maxPayloadBytes: maxPayloadBytes)
        } catch FrameCodec.Failure.frameTooLarge {
            throw WholeError(.replyTooLarge, "The plan is too large to show in full, so it wasn't kept.")
        }
        if let session, let sessions {
            // Last, so a plan that's refused starts no session.
            frozen.plan.sessionID = nil
            let id = try await sessions.record(frozen, session)
            defer { sessions.release(id, plan: frozen.plan.id) }
            frozen.plan.sessionID = id
            sessions.add(plan: frozen.plan.id, in: id, isLive: { [clock] in clock() < expires })
        }
        live[frozen.plan.id] = Live(plan: frozen, expires: expires)
        let summary = CleanPlanSummary(frozen.plan)
        folderIndex.withLock { $0 = (summary, draft.folderBytes) }
        summaries.save(summary)
        return Preview(plan: frozen.plan, expires: expires)
    }

    private func checkCapacity() throws {
        removeExpired()
        guard live.count + reserved < capacity else {
            throw WholeError(
                .cleanPlansBusy, "Whole is holding as many cleaning plans as it can.",
                hint: "Use one of them, or try again when one expires (15 minutes at most).")
        }
    }

    private func lookUp(_ id: String) throws -> CleanFrozenPlan {
        removeExpired()
        if let found = live[id] { return found.plan }
        let hint = "Make a new plan."
        switch ended.last(where: { $0.id == id })?.end {
        case .used: throw WholeError(.cleanPlanUsed, "This plan was already used.", hint: hint)
        case .expired: throw WholeError(.cleanPlanExpired, "This plan has expired.", hint: hint)
        case nil: throw WholeError(.cleanPlanNotFound, "There's no plan with this id.", hint: hint)
        }
    }

    private func removeExpired() {
        let now = clock()
        for (id, plan) in live where plan.expires <= now { end(id, .expired) }
    }

    private func end(_ id: String, _ end: End) {
        live[id] = nil
        sessions?.remove(plan: id)
        ended.append((id, end))
        if ended.count > 64 { ended.removeFirst() }
    }
}

/// A plan with what a run needs. Never crosses IPC.
struct CleanFrozenPlan: Sendable {
    /// An executable item. `nested` goes with it, and its guards are checked again too.
    struct Item: Sendable {
        let id: String
        let object: CleanObject
        let nested: [CleanObject]
        /// For the chokepoint, with a Review directory's complete contents.
        let deletion: DeletionItem
    }

    fileprivate(set) var plan: CleanPlan
    let items: [String: Item]
    /// Everything with a file behind it, nested too, for a session to remember.
    let candidates: [CleanSessionCandidateInput]

    init(_ draft: CleanPlanDraft, id: String, checkedAt: Date, expiresAt: Date) {
        // Ids start with the plan's, so one can't name another plan's item.
        let prefix = id.prefix(8) + "-"
        var count = 0
        func next() -> String {
            count += 1
            return prefix + String(count)
        }
        var items: [String: Item] = [:]
        var shown: [CleanPlanItem] = []
        var candidates: [CleanSessionCandidateInput] = []
        for entry in draft.entries {
            var item = entry.item
            item.id = next()
            item.nested = entry.nested.map {
                .init(id: next(), rule: $0.rule.id, reclaimableBytes: $0.bytes?.reclaimable)
            }
            if item.isExecutable, let object = entry.object {
                items[item.id] = Item(
                    id: item.id, object: object, nested: entry.nested.map(\.withoutContents),
                    deletion: object.deletionItem(planID: id, itemID: item.id))
            }
            if let object = entry.object {
                candidates.append(.init(object, item: item, id: item.id, measuredAt: checkedAt))
                for (nested, object) in zip(item.nested, entry.nested) {
                    candidates.append(.init(object, item: nil, id: nested.id, measuredAt: checkedAt))
                }
            }
            shown.append(item)
        }
        self.items = items
        self.candidates = candidates
        plan = CleanPlan(
            id: id, preset: draft.preset, checkedAt: checkedAt, expiresAt: expiresAt,
            complete: draft.coverage.allSatisfy { $0.status == .complete }, coverage: draft.coverage, items: shown,
            totals: draft.totals)
    }
}

/// What a used-up plan lets `CleanEngine` run.
struct CleanPlanUse: Sendable {
    let frozen: CleanFrozenPlan
    var planID: String { frozen.plan.id }
    let items: [CleanFrozenPlan.Item]
}

extension CleanObject {
    /// The outer item's snapshot already covers what's nested.
    fileprivate var withoutContents: CleanObject {
        var copy = self
        copy.size?.contents = nil
        return copy
    }
}

extension WholeError.Code {
    public static let cleanPlanNotFound: Self = "clean-plan-not-found"
    public static let cleanPlanExpired: Self = "clean-plan-expired"
    public static let cleanPlanUsed: Self = "clean-plan-used"
    public static let cleanPlansBusy: Self = "clean-plans-busy"
    public static let cleanSelectionInvalid: Self = "clean-selection-invalid"
    public static let cleanApprovalRequired: Self = "approval-required"
}

/// Each preset's last summary, in the app's defaults, so it survives a restart.
public struct CleanPlanSummaryStore: Sendable {
    public var load: @Sendable (CleanPreset) -> CleanPlanSummary?
    public var save: @Sendable (CleanPlanSummary) -> Void

    public static func defaults(_ defaults: UserDefaults) -> CleanPlanSummaryStore {
        nonisolated(unsafe) let defaults = defaults
        @Sendable func key(_ preset: CleanPreset) -> String { "WholeCleanSummary." + preset.rawValue }
        return .init(
            load: { preset in
                defaults.data(forKey: key(preset))
                    .flatMap { try? WholeJSON.makeDecoder().decode(CleanPlanSummary.self, from: $0) }
                    .flatMap { $0.preset == preset ? $0 : nil }
            },
            save: { summary in
                if let data = try? WholeJSON.makeEncoder().encode(summary) {
                    defaults.set(data, forKey: key(summary.preset))
                }
            })
    }
}

/// The preset last chosen in the review window, Balanced until then. Only that choice saves it (#44, #45): planning
/// never reads or writes it.
public struct CleanPresetSetting: Sendable, Equatable {
    public static let key = "WholeCleanPreset"
    public var preset: CleanPreset

    public init(preset: CleanPreset = .balanced) { self.preset = preset }

    public init(defaults: UserDefaults) {
        preset = defaults.string(forKey: Self.key).flatMap(CleanPreset.init) ?? .balanced
    }

    public func save(to defaults: UserDefaults) { defaults.set(preset.rawValue, forKey: Self.key) }
}
