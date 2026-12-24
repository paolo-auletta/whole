import Foundation

/// How many entries of each kind a session no longer stores.
struct CleanSessionOmitted: Codable, Sendable, Equatable {
    var plans = 0
    var runs = 0
    var approvalRequests = 0
    var candidates = 0
    var skips = 0

    var total: Int { plans + runs + approvalRequests + candidates + skips }
    /// Far over anything real, and far from overflowing.
    var isValid: Bool {
        [plans, runs, approvalRequests, candidates, skips].allSatisfy { (0...Int(Int32.max)).contains($0) }
    }
}

/// Makes a growing session fit its file, only once it no longer does.
///
/// The oldest history goes first, then the old ids of objects that a later plan listed again. Never dropped: a keep,
/// the last entry of an object, or any id of the last plan or of a live or running one. When that isn't enough, the
/// change is refused.
extension CleanSessionStorage {
    enum Change {
        /// Must leave room to keep every item, and to record the plan's run.
        case plan
        /// What already happened: it takes the room for keeps only when nothing else is left.
        case event
        case keeps
    }

    func compacted(
        _ document: CleanSessionDocument, for change: Change, livePlanIDs: Set<String>
    ) throws(WholeError) -> CleanSessionDocument {
        let limit = policy.maxSessionFileBytes
        let attempts: [(limit: Int, keepsFit: Bool)] =
            switch change {
            case .plan: [(limit - limit / 256, true)]
            case .event: [(limit, true), (limit, false)]
            case .keeps: [(limit, false)]
            }
        do {
            for attempt in attempts {
                if let fitted = try fitted(document, attempt.limit, keepsFit: attempt.keepsFit, livePlanIDs) {
                    return fitted
                }
            }
        } catch {
            throw WholeError(.internal, "Couldn't encode cleaning session \(document.id).")
        }
        throw WholeError(
            .replyTooLarge, "This doesn't fit in one cleaning session with room to keep every item.",
            hint: "Nothing was changed. Try a new session, or a smaller preset.")
    }

    private func fitted(
        _ document: CleanSessionDocument, _ limit: Int, keepsFit: Bool, _ livePlanIDs: Set<String>
    ) throws -> CleanSessionDocument? {
        var document = document
        while true {
            // Dropping a candidate can change its skips' labels, so this is measured again until it fits.
            document = redacted(document)
            var size = try Self.size(document)
            if keepsFit {
                let kept = Set(document.dismissals.map(\.itemID))
                for candidate in document.candidates where !kept.contains(candidate.itemID) {
                    size += try Self.size(Self.keep(candidate)) + 1
                }
            }
            guard size > limit else { return document }
            guard try dropOldest(&document, freeing: size - limit, keepsFit: keepsFit, livePlanIDs) else { return nil }
        }
    }

    /// Drops no more than it has to. False when there's nothing left to drop.
    private func dropOldest(
        _ document: inout CleanSessionDocument, freeing needed: Int, keepsFit: Bool, _ livePlanIDs: Set<String>
    ) throws -> Bool {
        var freed = 0
        var omitted = document.omitted ?? .init()
        func drop<Row: Encodable>(
            _ rows: inout [Row], _ count: inout Int, size: (Row) throws -> Int = { try Self.size($0) + 1 },
            where droppable: (Int, Row) -> Bool
        ) rethrows {
            var dropped = IndexSet()
            for (index, row) in rows.enumerated() where freed < needed && droppable(index, row) {
                freed += try size(row)
                dropped.insert(index)
            }
            guard !dropped.isEmpty else { return }
            count += dropped.count
            rows = rows.enumerated().filter { !dropped.contains($0.offset) }.map(\.element)
        }

        let active = livePlanIDs.union(document.plans.last.map { [$0.planID] } ?? [])
        let lastRun = document.runs.last?.runID
        let (lastRequest, lastRunIndex) = (document.approvalRequests.count - 1, document.runs.count - 1)
        try drop(&document.skips, &omitted.skips) { $1.runID != lastRun }
        try drop(&document.approvalRequests, &omitted.approvalRequests) {
            $0 != lastRequest && !active.contains($1.planID)
        }
        try drop(&document.runs, &omitted.runs) { index, _ in index != lastRunIndex }
        try drop(&document.plans, &omitted.plans) { !active.contains($1.planID) }

        // An item's id starts with its plan's (`CleanFrozenPlan`).
        let prefixes = active.map { $0.prefix(8) + "-" }
        let kept = Set(document.dismissals.map(\.itemID))
        let last = Dictionary(
            document.candidates.enumerated().map { (ObjectKey($1), $0) }, uniquingKeysWith: { _, last in last })
        try drop(
            &document.candidates, &omitted.candidates,
            size: {
                try Self.size($0) + 1
                    + (keepsFit && !kept.contains($0.itemID) ? try Self.size(Self.keep($0)) + 1 : 0)
            },
            where: { index, row in
                last[ObjectKey(row)] != index && !prefixes.contains(where: row.itemID.hasPrefix)
            })

        // The last run's own skips: its totals still count them.
        try drop(&document.skips, &omitted.skips) { _, _ in true }
        if omitted != .init() { document.omitted = omitted }
        return freed > 0
    }

    /// The same object under the same rule, as a keep would bind it. The device only counts without a creation time.
    private struct ObjectKey: Hashable {
        let rule: String
        let digest: String
        let inode: UInt64
        let kind: CleanSessionObjectKind
        let created: [Int64?]
        let device: Int32?

        init(_ candidate: CleanSessionStoredCandidate) {
            let identity = candidate.identity
            rule = candidate.rule
            digest = identity.pathDigest
            inode = identity.inode
            kind = identity.kind
            created = [identity.createdSeconds, identity.createdNanoseconds]
            device = identity.createdSeconds == nil ? identity.device : nil
        }
    }

    /// What keeping this candidate would add. Every date and both origins are written at the same length.
    private static func keep(_ candidate: CleanSessionStoredCandidate) -> CleanSessionStoredDismissal {
        CleanSessionStoredDismissal(
            candidate, at: candidate.measuredAt, provenance: CleanSessionProvenance(origin: .cli))
    }

    private static func size(_ value: some Encodable) throws -> Int {
        try WholeJSON.makeEncoder().encode(value).count
    }
}

extension CleanSessionStoredDismissal {
    init(_ candidate: CleanSessionStoredCandidate, at date: Date, provenance: CleanSessionProvenance) {
        self.init(
            itemID: candidate.itemID, rule: candidate.rule, label: candidate.label, identity: candidate.identity,
            dismissedAt: date, provenance: provenance)
    }
}
