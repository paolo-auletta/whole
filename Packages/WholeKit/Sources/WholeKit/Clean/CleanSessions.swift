import Foundation
import Synchronization

/// Which session a plan goes in.
public enum CleanPlanSession: Sendable, Equatable {
    case new
    case existing(String)
}

/// A session asked for by an entry point, which sets the origin itself.
struct CleanSessionRequest: Sendable {
    let session: CleanPlanSession
    let origin: CleanRunOrigin
}

/// One home's sessions as plans and runs use them: what they record, what they must keep, and which sessions pruning
/// can't remove. It holds no permission, and only a review, a run or a keep reaches it: never a plain plan.
final class CleanSessions: Sendable {
    let store: CleanSessionStore
    private let live: Live
    let keepGate = CleanKeepGate()

    init(flavor: Flavor) {
        let live = Live()
        self.live = live
        store = CleanSessionStore(flavor: flavor, liveSessionIDs: { live.ids }, livePlanIDs: { live.planIDs })
    }

    #if DEBUG
        /// Internal and absent from Release. The home must be the plans' one.
        init(
            testHome: String?, policy: CleanSessionRetentionPolicy = .init(),
            now: @escaping @Sendable () -> Date = { Date() },
            sync: @escaping @Sendable (Int32) throws -> Void = { try DeletionFS.sync($0) }
        ) {
            let live = Live()
            self.live = live
            store = CleanSessionStore(
                testHome: testHome, policy: policy, now: now, liveSessionIDs: { live.ids },
                livePlanIDs: { live.planIDs }, sync: sync)
        }
    #endif

    static let unavailable = WholeError(.cleanSessionStorageUnavailable, "Session storage is unavailable.")

    // MARK: - Pinning

    /// The sessions with a live plan, or with a plan or run being made in them now.
    private final class Live: Sendable {
        struct State {
            var plans: [String: (session: String, isLive: @Sendable () -> Bool)] = [:]
            var held: [String: Int] = [:]
            /// Plans being recorded or run now, whose ids are still in use.
            var heldPlans: Set<String> = []
        }
        let state = Mutex(State())
        var ids: Set<String> {
            state.withLock { Set($0.held.keys).union($0.plans.values.filter { $0.isLive() }.map(\.session)) }
        }
        var planIDs: Set<String> {
            state.withLock { $0.heldPlans.union($0.plans.filter { $0.value.isLive() }.keys) }
        }
    }

    func add(plan: String, in session: String, isLive: @escaping @Sendable () -> Bool) {
        live.state.withLock { $0.plans[plan] = (session, isLive) }
    }
    func remove(plan: String) { live.state.withLock { $0.plans[plan] = nil } }

    /// Every hold needs a release. Hold only a session that was just read or made: an expired one would come back.
    func hold(_ session: String, plan: String? = nil) {
        live.state.withLock { state in
            state.held[session, default: 0] += 1
            if let plan { state.heldPlans.insert(plan) }
        }
    }
    func release(_ session: String, plan: String? = nil) {
        live.state.withLock { state in
            if let plan { state.heldPlans.remove(plan) }
            let count = (state.held[session] ?? 0) - 1
            state.held[session] = count > 0 ? count : nil
        }
    }

    // MARK: - Plans and runs

    /// What the session keeps, read again at every call. Throws when it can't be read: that's never "nothing".
    func kept(in session: String) async throws(WholeError) -> [CleanDismissal] {
        // In this order, one that's restored in between no longer matches its path, and one that's added counts next.
        let dismissals = try await store.detail(session).dismissals
        guard !dismissals.isEmpty else { return [] }
        let matcher = try await store.dismissalMatcher(for: session)
        return dismissals.map { CleanDismissal($0, matcher) }
    }

    /// Records a plan in its session, making a new one with it if asked. Both are returned held.
    func record(_ plan: CleanFrozenPlan, _ request: CleanSessionRequest) async throws(WholeError) -> String {
        let planID = plan.plan.id
        guard case .existing(let id) = request.session else {
            return try await store.create(with: plan.plan, candidates: plan.candidates, origin: request.origin) {
                self.hold($0, plan: planID)
            }
        }
        hold(id, plan: planID)
        do {
            _ = try await store.recordPlan(
                sessionID: id, plan: plan.plan, candidates: plan.candidates, origin: request.origin)
        } catch {
            release(id, plan: planID)
            throw error
        }
        return id
    }

    /// The session of a run whose plan was just used up, held: the plan's own, which `CleanPlans.use` already holds, or
    /// a new one. Nil when a new one can't be written, which never stops the run: nothing can be kept in it.
    func begin(_ use: CleanPlanUse, origin: CleanRunOrigin) async -> String? {
        if let session = use.frozen.plan.sessionID { return session }
        return try? await record(use.frozen, .init(session: .new, origin: origin))
    }

    /// Records a finished run and lets go of its session. False when it couldn't be written.
    func finish(_ session: String, _ result: CleanRunResult, measuredAt: Date) async -> Bool {
        defer { release(session, plan: result.planID) }
        return (try? await store.recordRun(sessionID: session, result: result, measuredAt: measuredAt)) != nil
    }

    // MARK: - Keeping

    func detail(_ id: String) async throws(WholeError) -> CleanSessionDetail {
        Self.marked(try await store.detail(id))
    }

    func dismiss(_ items: [String], in id: String, origin: CleanRunOrigin) async throws(WholeError)
        -> CleanSessionDetail
    {
        guard keepGate.beginWrite(id) else { throw Self.unavailable }
        defer { keepGate.endWrite(id) }
        _ = try await store.detail(id)  // An expired session is gone, and a keep can't bring it back.
        return Self.marked(try await store.dismiss(sessionID: id, itemIDs: items, origin: origin))
    }

    /// Each plan gives an object a new id, so any of its ids in the session lifts every keep of that object.
    func restoreDismissed(_ items: [String], in id: String, origin: CleanRunOrigin) async throws(WholeError)
        -> CleanSessionDetail
    {
        guard keepGate.beginWrite(id) else { throw Self.unavailable }
        defer { keepGate.endWrite(id) }
        let detail = try await store.detail(id)
        var known = Dictionary(
            detail.candidates.map { ($0.itemID, $0.identity) }, uniquingKeysWith: { _, last in last })
        for dismissal in detail.dismissals { known[dismissal.itemID] = dismissal.identity }
        let ids = items.flatMap { item -> [String] in
            guard let identity = known[item] else { return [item] }
            let same = detail.dismissals.filter { $0.identity.isSameObject(identity) }.map(\.itemID)
            return same.isEmpty ? [item] : same  // The store refuses what isn't kept.
        }
        return Self.marked(try await store.restoreDismissed(sessionID: id, itemIDs: ids, origin: origin))
    }

    /// Marks a kept object under every id it has in the session, not only the one it was kept by.
    private static func marked(_ detail: CleanSessionDetail) -> CleanSessionDetail {
        let kept = Dictionary(grouping: detail.dismissals.map(\.identity), by: \.inode)
        var detail = detail
        for index in detail.candidates.indices where !detail.candidates[index].dismissed {
            let identity = detail.candidates[index].identity
            guard kept[identity.inode]?.contains(where: identity.isSameObject) == true else { continue }
            detail.candidates[index].dismissed = true
            detail.candidates[index].reason = .dismissed
            detail.candidates[index].reasonApp = nil
        }
        return detail
    }
}

extension CleanSessionObjectIdentity {
    /// Like `CleanDismissal`, without the device when there's a creation time.
    fileprivate func isSameObject(_ other: Self) -> Bool {
        (inode, kind, createdSeconds, createdNanoseconds) == (
            other.inode, other.kind, other.createdSeconds, other.createdNanoseconds
        ) && path == other.path && (createdSeconds != nil || device == other.device)
    }
}

extension CleanDismissal {
    init(_ dismissal: CleanSessionDismissal, _ matcher: CleanSessionDismissalMatcher) {
        let identity = dismissal.identity
        self.init(path: identity.path, device: identity.device, inode: identity.inode)
        kind = DeletionItem.Kind(rawValue: identity.kind.rawValue)
        if let seconds = identity.createdSeconds, let nanoseconds = identity.createdNanoseconds {
            created = .init(seconds: seconds, nanoseconds: nanoseconds)
        }
        if identity.path == nil { digest = .init(rule: dismissal.rule, identity: identity, matcher: matcher) }
    }
}

extension CleanSessionCandidateInput {
    /// The real path goes only as far as the store, which keeps a digest of a private one.
    init(_ object: CleanObject, item: CleanPlanItem?, id: String, measuredAt: Date) {
        let privateNames = object.privateRecord
        self.init(
            itemID: id, rule: object.rule.id, label: privateNames ? object.rule.name + " item" : object.rule.name,
            tier: .init(object.tier), disposal: object.tier == .safe ? .delete : .trash, path: object.candidate.path,
            privateNames: privateNames, device: object.candidate.device, inode: object.candidate.inode,
            kind: .init(object.candidate.kind), createdSeconds: object.candidate.created?.seconds,
            createdNanoseconds: object.candidate.created?.nanoseconds, modifiedAt: object.size?.newest,
            reclaimableBytes: object.bytes?.reclaimable, apparentBytes: object.bytes?.apparent, measuredAt: measuredAt,
            reason: item?.reason, reasonApp: item?.reasonApp)
    }
}

/// Never hold a mutex across a probe or filesystem call. A concurrent write invalidates a check.
/// After the final decision, refuse changes to that session until the current item finishes.
final class CleanKeepGate: Sendable {
    private struct State: Sendable {
        var generation: UInt64 = 0
        var writers: [String: Int] = [:]
        var disposing: Set<String> = []
    }
    private let state = Mutex(State())
    var generation: UInt64 { state.withLock { $0.generation } }

    func beginWrite(_ id: String) -> Bool {
        state.withLock {
            guard !$0.disposing.contains(id) else { return false }
            $0.writers[id, default: 0] += 1
            return true
        }
    }
    func endWrite(_ id: String) {
        state.withLock {
            $0.generation &+= 1
            $0.writers[id, default: 0] -= 1
            if $0.writers[id] == 0 { $0.writers[id] = nil }
        }
    }
    func reserve(_ id: String, since generation: UInt64) -> Bool {
        state.withLock {
            guard $0.generation == generation, $0.writers[id] == nil else { return false }
            return $0.disposing.insert(id).inserted
        }
    }
    func release(_ id: String) {
        _ = state.withLock { $0.disposing.remove(id) }
    }
}
