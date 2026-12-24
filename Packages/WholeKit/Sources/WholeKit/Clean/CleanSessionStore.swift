import Dispatch
import Foundation

/// Durable store for cleanup sessions (#108).
///
/// Sessions remember context (plan summaries, runs, remaining candidates, skips, and dismissals) across restarts,
/// hours, or days. They never store executable plans, snapshots, or authorization to remove anything.
///
/// All blocking filesystem I/O runs on an owned serial queue with advisory file locking, no-follow opens, private
/// `0700`/`0600` permissions, and atomic synced writes.
public actor CleanSessionStore {
    private let storage: CleanSessionStorage
    private let queue: DispatchQueue
    private let maxReplyBytes: Int
    private let now: @Sendable () -> Date
    /// Both are asked with the storage locked, so what was pinned while waiting for it counts.
    private let liveSessionIDs: @Sendable () -> Set<String>
    private let livePlanIDs: @Sendable () -> Set<String>

    public init(
        flavor: Flavor,
        policy: CleanSessionRetentionPolicy = .init(),
        maxReplyBytes: Int = FrameCodec.maxPayloadBytes,
        liveSessionIDs: @escaping @Sendable () -> Set<String> = { [] },
        livePlanIDs: @escaping @Sendable () -> Set<String> = { [] }
    ) {
        storage = CleanSessionStorage(home: userHomeDirectory(), flavor: flavor, policy: policy)
        queue = DispatchQueue(label: "dev.whole.clean.sessions", qos: .utility)
        self.maxReplyBytes = maxReplyBytes
        now = { Date() }
        self.liveSessionIDs = liveSessionIDs
        self.livePlanIDs = livePlanIDs
    }

    #if DEBUG
        /// Internal test initializer using a fake home. Absent from Release.
        init(
            testHome: String?,
            flavor: Flavor = .release,
            policy: CleanSessionRetentionPolicy = .init(),
            maxReplyBytes: Int = FrameCodec.maxPayloadBytes,
            now: @escaping @Sendable () -> Date = { Date() },
            liveSessionIDs: @escaping @Sendable () -> Set<String> = { [] },
            livePlanIDs: @escaping @Sendable () -> Set<String> = { [] },
            lockTimeout: Duration = .seconds(2),
            sync: @escaping @Sendable (Int32) throws -> Void = { try DeletionFS.sync($0) }
        ) {
            storage = CleanSessionStorage(
                home: testHome, flavor: flavor, policy: policy, lockTimeout: lockTimeout, sync: sync)
            queue = DispatchQueue(label: "dev.whole.clean.sessions.test", qos: .utility)
            self.maxReplyBytes = maxReplyBytes
            self.now = now
            self.liveSessionIDs = liveSessionIDs
            self.livePlanIDs = livePlanIDs
        }
    #endif

    // MARK: - Public integration API

    /// Creates a new durable session and persists it atomically.
    public func create(
        origin: CleanRunOrigin,
        unverifiedClientName: String? = nil
    ) async throws(WholeError) -> CleanSessionDetail {
        let live = liveSessionIDs
        let timestamp = Self.wholeSecond(now())
        let provenance = CleanSessionProvenance(origin: origin, unverifiedClientName: unverifiedClientName)
        let detail = try await onQueue { storage in
            try Self.store(storage, provenance, timestamp, live) { _, _ in }.detail(privacy: storage.privacy)
        }
        return try fitDetail(detail)
    }

    /// Creates a session that already has its first plan, in one write: a failure leaves none. `stored` gets its id
    /// with the storage still locked, so it can be pinned before anything prunes.
    func create(
        with plan: CleanPlan, candidates: [CleanSessionCandidateInput], origin: CleanRunOrigin,
        stored: @escaping @Sendable (String) -> Void
    ) async throws(WholeError) -> String {
        let live = liveSessionIDs
        let timestamp = Self.wholeSecond(now())
        let provenance = CleanSessionProvenance(origin: origin)
        let record = Self.planRecord(plan, provenance, timestamp)
        return try await onQueue { storage in
            try Self.store(storage, provenance, timestamp, live, stored: stored) { document, key in
                document.plans = [record]
                Self.add(candidates, to: &document, key: key)
                document = try storage.compacted(document, for: .plan, livePlanIDs: [])
            }.id
        }
    }

    private static func store(
        _ storage: CleanSessionStorage, _ provenance: CleanSessionProvenance, _ timestamp: Date,
        _ live: @escaping @Sendable () -> Set<String>, stored: (String) -> Void = { _ in },
        _ fill: (inout CleanSessionDocument, Data) throws -> Void
    ) throws -> CleanSessionDocument {
        let document = try storage.locked(exclusive: true, create: true) { dirFD in
            let key = try storage.loadOrCreateIdentityKey(in: dirFD.raw)
            let id = try storage.unusedSessionID(in: dirFD.raw)
            var document = CleanSessionDocument(
                schemaVersion: CleanSessionDocument.currentSchemaVersion,
                id: id,
                createdAt: timestamp,
                updatedAt: timestamp,
                lastOrigin: provenance.origin,
                lastUnverifiedClientName: provenance.unverifiedClientName,
                plans: [],
                runs: [],
                approvalRequests: [],
                candidates: [],
                skips: [],
                dismissals: [])
            try fill(&document, key)
            try storage.writeSession(document, in: dirFD.raw, replacing: nil)
            stored(id)
            // The session is stored. A failed cleanup is retried by the next one, not reported as a failure.
            _ = try? storage.prune(in: dirFD.raw, now: timestamp, liveSessionIDs: { live().union([id]) })
            return document
        }
        guard let document else {
            throw WholeError(.cleanSessionStorageUnavailable, "Session storage is unavailable.")
        }
        return document
    }

    /// Records a reviewed plan summary and its candidates into an existing session.
    /// Private candidate paths (such as `~/Downloads`) are never written to disk; only a keyed digest is persisted.
    public func recordPlan(
        sessionID: String,
        plan: CleanPlan,
        candidates: [CleanSessionCandidateInput],
        origin: CleanRunOrigin,
        unverifiedClientName: String? = nil
    ) async throws(WholeError) -> CleanSessionDetail {
        try CleanSessionStorage.validateSessionID(sessionID)
        let (live, plans) = (liveSessionIDs, livePlanIDs)
        let timestamp = Self.wholeSecond(now())
        let provenance = CleanSessionProvenance(origin: origin, unverifiedClientName: unverifiedClientName)
        let planRecord = Self.planRecord(plan, provenance, timestamp)
        let detail: CleanSessionDetail = try await onQueue { storage in
            guard
                let result = try storage.locked(
                    exclusive: true, create: false,
                    { dirFD -> CleanSessionDetail in
                        let loaded = try storage.readActiveSession(
                            id: sessionID, in: dirFD.raw, now: timestamp, liveSessionIDs: live())
                        var doc = loaded.document
                        // Keeps made with a lost key can't be checked any more, so nothing may be planned around them.
                        let key =
                            doc.dismissals.isEmpty
                            ? try storage.loadOrCreateIdentityKey(in: dirFD.raw)
                            : try Self.identityKey(storage, dirFD, for: doc.dismissals.map(\.identity), in: sessionID)
                        doc.plans.append(planRecord)
                        Self.add(candidates, to: &doc, key: key)
                        return try Self.commit(
                            doc, replacing: loaded, storage, dirFD, provenance, timestamp, .plan, plans,
                            pruningExcept: live)
                    })
            else {
                throw WholeError(.cleanSessionNotFound, "There's no cleaning session with id \(sessionID).")
            }
            return result
        }
        return try fitDetail(detail)
    }

    /// Records a run result (dry or live) and any skipped items into an existing session.
    /// Provenance `origin` is taken from `result.origin`, which is fixed by the entry point.
    public func recordRun(
        sessionID: String,
        result: CleanRunResult,
        measuredAt: Date,
        unverifiedClientName: String? = nil
    ) async throws(WholeError) -> CleanSessionDetail {
        try CleanSessionStorage.validateSessionID(sessionID)
        let (live, plans) = (liveSessionIDs, livePlanIDs)
        let timestamp = Self.wholeSecond(now())
        let measured = Self.wholeSecond(measuredAt)
        let provenance = CleanSessionProvenance(origin: result.origin, unverifiedClientName: unverifiedClientName)
        let runRecord = CleanSessionRunRecord(
            runID: result.runID,
            planID: result.planID,
            command: result.command,
            dryRun: result.dryRun,
            closedGates: result.closedGates,
            stopped: result.stopped,
            totals: result.totals,
            freeSpaceChange: result.freeSpaceChange,
            logFailed: result.logFailed,
            measuredAt: measured,
            provenance: provenance,
            recordedAt: timestamp)
        let skipRecords: [CleanSessionSkipRecord] = result.items.compactMap { item in
            guard item.outcome == .skipped else { return nil }
            return CleanSessionSkipRecord(
                runID: result.runID,
                itemID: item.id,
                rule: item.rule,
                label: item.label,
                tier: item.tier,
                disposal: item.disposal,
                reason: item.reason,
                reasonApp: item.reasonApp,
                estimatedBytes: item.estimatedBytes,
                measuredAt: measured,
                recordedAt: timestamp)
        }
        let detail: CleanSessionDetail = try await onQueue { storage in
            guard
                let updated = try storage.locked(
                    exclusive: true, create: false,
                    { dirFD -> CleanSessionDetail in
                        let loaded = try storage.readActiveSession(
                            id: sessionID, in: dirFD.raw, now: timestamp, liveSessionIDs: live())
                        var doc = loaded.document
                        doc.runs.append(runRecord)
                        doc.skips.append(contentsOf: skipRecords)
                        return try Self.commit(
                            doc, replacing: loaded, storage, dirFD, provenance, timestamp, .event, plans,
                            pruningExcept: live)
                    })
            else {
                throw WholeError(.cleanSessionNotFound, "There's no cleaning session with id \(sessionID).")
            }
            return updated
        }
        return try fitDetail(detail)
    }

    /// Records an approval request event for context only. Never stores an approval grant, token, or credential.
    public func recordApprovalRequest(
        sessionID: String,
        requestID: String,
        planID: String,
        itemCount: Int,
        estimatedBytes: UInt64?,
        measuredAt: Date,
        origin: CleanRunOrigin,
        unverifiedClientName: String? = nil
    ) async throws(WholeError) -> CleanSessionDetail {
        try CleanSessionStorage.validateSessionID(sessionID)
        let (live, plans) = (liveSessionIDs, livePlanIDs)
        let timestamp = Self.wholeSecond(now())
        let provenance = CleanSessionProvenance(origin: origin, unverifiedClientName: unverifiedClientName)
        let record = CleanSessionApprovalRequestRecord(
            requestID: requestID,
            planID: planID,
            itemCount: max(0, itemCount),
            estimatedBytes: estimatedBytes,
            measuredAt: Self.wholeSecond(measuredAt),
            provenance: provenance,
            recordedAt: timestamp)
        let detail: CleanSessionDetail = try await onQueue { storage in
            guard
                let updated = try storage.locked(
                    exclusive: true, create: false,
                    { dirFD -> CleanSessionDetail in
                        let loaded = try storage.readActiveSession(
                            id: sessionID, in: dirFD.raw, now: timestamp, liveSessionIDs: live())
                        var doc = loaded.document
                        doc.approvalRequests.append(record)
                        return try Self.commit(
                            doc, replacing: loaded, storage, dirFD, provenance, timestamp, .event, plans,
                            pruningExcept: live)
                    })
            else {
                throw WholeError(.cleanSessionNotFound, "There's no cleaning session with id \(sessionID).")
            }
            return updated
        }
        return try fitDetail(detail)
    }

    /// Transactionally dismisses (`"keep this"`) one or more stored candidate items in `sessionID`.
    /// Works after the plan has expired or after a restart. Any unknown item id fails without modifying the session.
    public func dismiss(
        sessionID: String,
        itemIDs: [String],
        origin: CleanRunOrigin,
        unverifiedClientName: String? = nil
    ) async throws(WholeError) -> CleanSessionDetail {
        try CleanSessionStorage.validateSessionID(sessionID)
        let requested = Self.orderedUnique(itemIDs)
        guard !requested.isEmpty else {
            throw WholeError(.usage, "At least one item id is required.")
        }
        let (live, plans) = (liveSessionIDs, livePlanIDs)
        let timestamp = Self.wholeSecond(now())
        let provenance = CleanSessionProvenance(origin: origin, unverifiedClientName: unverifiedClientName)
        let detail: CleanSessionDetail = try await onQueue { storage in
            guard
                let updated = try storage.locked(
                    exclusive: true, create: false,
                    { dirFD -> CleanSessionDetail in
                        let loaded = try storage.readActiveSession(
                            id: sessionID, in: dirFD.raw, now: timestamp, liveSessionIDs: live())
                        var doc = loaded.document
                        let candidateByID = Dictionary(uniqueKeysWithValues: doc.candidates.map { ($0.itemID, $0) })
                        let existingDismissalIDs = Set(doc.dismissals.map(\.itemID))
                        for itemID in requested {
                            guard candidateByID[itemID] != nil || existingDismissalIDs.contains(itemID) else {
                                throw WholeError(
                                    .cleanSessionItemNotFound,
                                    "Item \(itemID) wasn't found in cleaning session \(sessionID).")
                            }
                        }
                        let adding = requested.filter { !existingDismissalIDs.contains($0) }
                        if !adding.isEmpty {
                            _ = try Self.identityKey(
                                storage, dirFD, for: adding.compactMap { candidateByID[$0]?.identity }, in: sessionID)
                        }
                        for itemID in adding {
                            guard let candidate = candidateByID[itemID] else { continue }
                            doc.dismissals.append(
                                CleanSessionStoredDismissal(candidate, at: timestamp, provenance: provenance))
                        }
                        return try Self.commit(
                            doc, replacing: loaded, storage, dirFD, provenance, timestamp, .keeps, plans,
                            pruningExcept: nil)
                    })
            else {
                throw WholeError(.cleanSessionNotFound, "There's no cleaning session with id \(sessionID).")
            }
            return updated
        }
        return try fitDetail(detail)
    }

    /// Transactionally removes one or more dismissals from `sessionID`. Never ticks or approves any item.
    /// Any item id not currently dismissed fails without modifying the session.
    public func restoreDismissed(
        sessionID: String,
        itemIDs: [String],
        origin: CleanRunOrigin,
        unverifiedClientName: String? = nil
    ) async throws(WholeError) -> CleanSessionDetail {
        try CleanSessionStorage.validateSessionID(sessionID)
        let requested = Self.orderedUnique(itemIDs)
        guard !requested.isEmpty else {
            throw WholeError(.usage, "At least one item id is required.")
        }
        let (live, plans) = (liveSessionIDs, livePlanIDs)
        let timestamp = Self.wholeSecond(now())
        let provenance = CleanSessionProvenance(origin: origin, unverifiedClientName: unverifiedClientName)
        let detail: CleanSessionDetail = try await onQueue { storage in
            guard
                let updated = try storage.locked(
                    exclusive: true, create: false,
                    { dirFD -> CleanSessionDetail in
                        let loaded = try storage.readActiveSession(
                            id: sessionID, in: dirFD.raw, now: timestamp, liveSessionIDs: live())
                        var doc = loaded.document
                        let activeIDs = Set(doc.dismissals.map(\.itemID))
                        for itemID in requested where !activeIDs.contains(itemID) {
                            throw WholeError(
                                .cleanSessionItemNotFound,
                                "Dismissed item \(itemID) wasn't found in cleaning session \(sessionID).")
                        }
                        let removeSet = Set(requested)
                        doc.dismissals.removeAll { removeSet.contains($0.itemID) }
                        return try Self.commit(
                            doc, replacing: loaded, storage, dirFD, provenance, timestamp, .keeps, plans,
                            pruningExcept: nil)
                    })
            else {
                throw WholeError(.cleanSessionNotFound, "There's no cleaning session with id \(sessionID).")
            }
            return updated
        }
        return try fitDetail(detail)
    }

    /// Lists recent active sessions, sorted most recently active first, bounded under the IPC frame limit.
    /// Never creates files or folders on disk.
    public func list() async throws(WholeError) -> CleanSessionList {
        let live = liveSessionIDs
        let current = now()
        let rawList: CleanSessionList = try await onQueue { storage in
            let scanned = try storage.locked(exclusive: false, create: false) { dirFD in
                try storage.scanSessions(in: dirFD.raw)
            }
            guard let scanned else {
                return CleanSessionList(sessions: [], omittedCount: 0, corruptSessionIDs: [])
            }
            let liveIDs = live()
            let active = scanned.valid.filter { session in
                liveIDs.contains(session.id) || !storage.isExpired(session, now: current)
            }
            let sorted = active.sorted {
                if $0.document.updatedAt != $1.document.updatedAt {
                    return $0.document.updatedAt > $1.document.updatedAt
                }
                if $0.document.createdAt != $1.document.createdAt {
                    return $0.document.createdAt > $1.document.createdAt
                }
                return $0.id < $1.id
            }
            return CleanSessionList(
                sessions: sorted.map { $0.document.summary() },
                omittedCount: 0,
                corruptSessionIDs: scanned.corruptIDs)
        }
        return try fitList(rawList)
    }

    /// Reads one session in full, bounded under the IPC frame limit.
    /// Throws `.cleanSessionCorrupt` naming `id` if the file is unreadable or corrupt; never returns an empty session.
    public func detail(_ id: String) async throws(WholeError) -> CleanSessionDetail {
        try CleanSessionStorage.validateSessionID(id)
        let live = liveSessionIDs
        let current = now()
        let detail: CleanSessionDetail = try await onQueue { storage in
            guard
                let loaded = try storage.locked(
                    exclusive: false, create: false,
                    { dirFD in
                        try storage.readActiveSession(
                            id: id, in: dirFD.raw, now: current, liveSessionIDs: live())
                    })
            else {
                throw WholeError(.cleanSessionNotFound, "There's no cleaning session with id \(id).")
            }
            return loaded.document.detail(privacy: storage.privacy)
        }
        return try fitDetail(detail)
    }

    /// Loads a read-only matcher for all active dismissals in `sessionID`, including keyed digest verification.
    public func dismissalMatcher(for sessionID: String) async throws(WholeError) -> CleanSessionDismissalMatcher {
        try CleanSessionStorage.validateSessionID(sessionID)
        let live = liveSessionIDs
        let current = now()
        return try await onQueue { storage in
            guard
                let matcher = try storage.locked(
                    exclusive: false, create: false,
                    { dirFD -> CleanSessionDismissalMatcher in
                        let loaded = try storage.readActiveSession(
                            id: sessionID, in: dirFD.raw, now: current, liveSessionIDs: live())
                        let dismissals = loaded.document.dismissals
                        guard !dismissals.isEmpty else {
                            return CleanSessionDismissalMatcher(entries: [], keyBytes: Data())
                        }
                        let key = try Self.identityKey(
                            storage, dirFD, for: dismissals.map(\.identity), in: sessionID)
                        let entries = try dismissals.map { dismissal in
                            var identity = dismissal.identity
                            guard let digest = CleanSessionStorage.digest(fromStored: identity.pathDigest, key: key)
                            else { throw CleanSessionStorage.corruptError(id: sessionID) }
                            identity.pathDigest = digest
                            return CleanSessionDismissalMatcher.Entry(rule: dismissal.rule, identity: identity)
                        }
                        return CleanSessionDismissalMatcher(entries: entries, keyBytes: key)
                    })
            else {
                throw WholeError(.cleanSessionNotFound, "There's no cleaning session with id \(sessionID).")
            }
            return matcher
        }
    }

    /// Prunes expired and over-cap session files, never removing any session with a live plan.
    @discardableResult
    public func prune(liveSessionIDs overrideLive: Set<String>? = nil) async throws(WholeError)
        -> CleanSessionPruneReport
    {
        let live = overrideLive.map { ids in { @Sendable in ids } } ?? liveSessionIDs
        let current = now()
        return try await onQueue { storage in
            let report = try storage.locked(exclusive: true, create: false) { dirFD in
                try storage.prune(in: dirFD.raw, now: current, liveSessionIDs: live)
            }
            return report ?? CleanSessionPruneReport(removedIDs: [], pinnedLiveIDs: [])
        }
    }

    // MARK: - Helpers

    /// Stores a changed session in place of the file it was read from, compacted if it has to be, then prunes if asked.
    private static func commit(
        _ changed: CleanSessionDocument, replacing loaded: CleanSessionStorage.LoadedSession,
        _ storage: CleanSessionStorage, _ directory: DeletionFD, _ provenance: CleanSessionProvenance,
        _ timestamp: Date, _ change: CleanSessionStorage.Change, _ livePlanIDs: () -> Set<String>,
        pruningExcept live: (() -> Set<String>)?
    ) throws(WholeError) -> CleanSessionDetail {
        var document = storage.redacted(changed)
        document.updatedAt = max(document.updatedAt, timestamp)
        document.lastOrigin = provenance.origin
        document.lastUnverifiedClientName = provenance.unverifiedClientName
        document = try storage.compacted(document, for: change, livePlanIDs: livePlanIDs())
        try storage.writeSession(document, in: directory.raw, replacing: loaded)
        if let live {
            // The action is stored. A failed cleanup is retried by the next one, not reported as a lost action.
            _ = try? storage.prune(
                in: directory.raw, now: timestamp, liveSessionIDs: { live().union([document.id]) })
        }
        return document.detail(privacy: storage.privacy)
    }

    /// The flavor's key, only if it made every one of these digests. Never creates one.
    private static func identityKey(
        _ storage: CleanSessionStorage, _ directory: DeletionFD, for identities: [CleanSessionStoredIdentity],
        in sessionID: String
    ) throws(WholeError) -> Data {
        guard let key = try storage.loadIdentityKeyIfPresent(in: directory.raw),
            identities.allSatisfy({ CleanSessionStorage.digest(fromStored: $0.pathDigest, key: key) != nil })
        else { throw CleanSessionStorage.corruptError(id: sessionID) }
        return key
    }

    private func onQueue<T: Sendable>(
        _ body: @escaping @Sendable (CleanSessionStorage) throws -> T
    ) async throws(WholeError) -> T {
        let storage = self.storage
        let result: Result<T, WholeError> = await withCheckedContinuation { continuation in
            queue.async {
                do {
                    continuation.resume(returning: .success(try body(storage)))
                } catch let error as WholeError {
                    continuation.resume(returning: .failure(error))
                } catch {
                    continuation.resume(
                        returning: .failure(
                            WholeError(.cleanSessionStorageUnavailable, "Session storage operation failed.")))
                }
            }
        }
        return try result.get()
    }

    private static func wholeSecond(_ date: Date) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    }

    private static func orderedUnique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { seen.insert($0).inserted }
    }

    private static func planRecord(
        _ plan: CleanPlan, _ provenance: CleanSessionProvenance, _ timestamp: Date
    ) -> CleanSessionPlanRecord {
        CleanSessionPlanRecord(
            planID: plan.id,
            preset: plan.preset,
            checkedAt: wholeSecond(plan.checkedAt),
            measuredAt: wholeSecond(plan.checkedAt),
            complete: plan.complete,
            coverage: plan.coverage,
            totals: plan.totals,
            provenance: provenance,
            recordedAt: timestamp)
    }

    /// An id the session already has is replaced in place.
    private static func add(
        _ candidates: [CleanSessionCandidateInput], to document: inout CleanSessionDocument, key: Data
    ) {
        var places = Dictionary(
            document.candidates.enumerated().map { ($1.itemID, $0) }, uniquingKeysWith: { first, _ in first })
        for input in candidates {
            let stored = storedCandidate(from: input, key: key)
            if let place = places[stored.itemID] {
                document.candidates[place] = stored
            } else {
                places[stored.itemID] = document.candidates.count
                document.candidates.append(stored)
            }
        }
    }

    private static func storedCandidate(
        from input: CleanSessionCandidateInput,
        key: Data
    ) -> CleanSessionStoredCandidate {
        // The path and label here are only the caller's word: `CleanSessionStorage.redacted` settles both.
        let identity = CleanSessionStoredIdentity(
            device: input.device,
            inode: input.inode,
            kind: input.kind,
            createdSeconds: input.createdSeconds,
            createdNanoseconds: input.createdNanoseconds,
            path: input.path,
            pathRedacted: input.privateNames,
            pathDigest: CleanSessionStorage.storedDigest(path: input.path, key: key))
        return CleanSessionStoredCandidate(
            itemID: input.itemID,
            rule: input.rule,
            label: input.label,
            tier: input.tier,
            disposal: input.disposal,
            identity: identity,
            modifiedAt: input.modifiedAt.map(wholeSecond),
            reclaimableBytes: input.reclaimableBytes.map { min($0, OperationsLogEntry.maxBytes) },
            apparentBytes: input.apparentBytes.map { min($0, OperationsLogEntry.maxBytes) },
            measuredAt: wholeSecond(input.measuredAt),
            reason: input.reason,
            reasonApp: input.reasonApp)
    }

    // MARK: - IPC frame budgeting

    private func fitsFrame(_ value: some Encodable) -> Bool {
        let worstID = String(repeating: "\u{1}", count: IPCProtocol.maxRequestIDBytes)
        do {
            _ = try FrameCodec.encode(
                .result(.init(id: worstID, data: try WholeJSON.value(of: value))),
                maxPayloadBytes: maxReplyBytes)
            return true
        } catch {
            return false
        }
    }

    private func fitList(_ list: CleanSessionList) throws(WholeError) -> CleanSessionList {
        if fitsFrame(list) { return list }
        var low = 0
        var high = list.sessions.count
        while low < high {
            let mid = (low + high + 1) / 2
            let candidate = CleanSessionList(
                sessions: Array(list.sessions.prefix(mid)),
                omittedCount: list.omittedCount + (list.sessions.count - mid),
                corruptSessionIDs: list.corruptSessionIDs)
            if fitsFrame(candidate) {
                low = mid
            } else {
                high = mid - 1
            }
        }
        let fitted = CleanSessionList(
            sessions: Array(list.sessions.prefix(low)),
            omittedCount: list.omittedCount + (list.sessions.count - low),
            corruptSessionIDs: list.corruptSessionIDs)
        guard fitsFrame(fitted) else {
            throw WholeError(.replyTooLarge, "The session list is too large to fit in one reply.")
        }
        return fitted
    }

    private func fitDetail(_ detail: CleanSessionDetail) throws(WholeError) -> CleanSessionDetail {
        if fitsFrame(detail) { return detail }
        var fitted = detail

        func trimOldest<T>(_ keyPath: WritableKeyPath<CleanSessionDetail, [T]>) -> Bool {
            let snapshot = fitted[keyPath: keyPath]
            guard !snapshot.isEmpty else { return false }
            let total = snapshot.count
            let baseOmitted = fitted.omittedCount
            var low = 0
            var high = total
            while low < high {
                let mid = (low + high + 1) / 2
                fitted[keyPath: keyPath] = Array(snapshot.suffix(mid))
                fitted.omittedCount = baseOmitted + (total - mid)
                if fitsFrame(fitted) {
                    low = mid
                } else {
                    high = mid - 1
                }
            }
            fitted[keyPath: keyPath] = Array(snapshot.suffix(low))
            fitted.omittedCount = baseOmitted + (total - low)
            return fitsFrame(fitted)
        }

        if trimOldest(\.skips) { return fitted }
        if trimOldest(\.approvalRequests) { return fitted }
        if trimOldest(\.runs) { return fitted }
        if trimOldest(\.plans) { return fitted }
        if trimOldest(\.candidates) { return fitted }
        if trimOldest(\.dismissals) { return fitted }

        guard fitsFrame(fitted) else {
            throw WholeError(.replyTooLarge, "The cleaning session is too large to fit in one reply.")
        }
        return fitted
    }
}
