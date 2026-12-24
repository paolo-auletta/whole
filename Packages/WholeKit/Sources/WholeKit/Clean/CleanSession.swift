import CryptoKit
import Foundation

/// Who initiated a session action. `origin` is always set by the entry point (`app` or `cli`), never by a caller.
/// `unverifiedClientName` is an optional self-reported label and must always be treated as untrusted display metadata.
public struct CleanSessionProvenance: Codable, Sendable, Equatable {
    public var origin: CleanRunOrigin
    public var unverifiedClientName: String?

    public init(origin: CleanRunOrigin, unverifiedClientName: String? = nil) {
        self.origin = origin
        self.unverifiedClientName = Self.sanitizeClientName(unverifiedClientName)
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        origin = try c.decode(CleanRunOrigin.self, forKey: .origin)
        unverifiedClientName = Self.sanitizeClientName(
            try c.decodeIfPresent(String.self, forKey: .unverifiedClientName))
    }

    static func sanitizeClientName(_ value: String?) -> String? {
        guard let value else { return nil }
        let scalars = value.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        let trimmed = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let maxBytes = 128
        if trimmed.utf8.count <= maxBytes { return trimmed }
        var result = ""
        var bytes = 0
        for character in trimmed {
            let count = character.utf8.count
            if bytes + count > maxBytes { break }
            result.append(character)
            bytes += count
        }
        return result.isEmpty ? nil : result
    }
}

/// Filesystem object kind recorded in session candidates and dismissals.
public enum CleanSessionObjectKind: String, CleanPlanValue {
    case file, directory, unknown

    public init(_ kind: DeletionItem.Kind) {
        switch kind {
        case .file: self = .file
        case .directory: self = .directory
        }
    }
}

/// Public identity of a session candidate or dismissal. Never includes a private name or raw path below a protected
/// root (such as `~/Downloads`): `path` is `nil` and `pathRedacted` is `true` for private items.
public struct CleanSessionObjectIdentity: Codable, Sendable, Equatable {
    public var device: Int32
    public var inode: UInt64
    public var kind: CleanSessionObjectKind
    public var createdSeconds: Int64?
    public var createdNanoseconds: Int64?
    /// The rule-produced path when non-private; `nil` whenever the item has private names or is under a protected root.
    public var path: String?
    public var pathRedacted: Bool

    public init(
        device: Int32,
        inode: UInt64,
        kind: CleanSessionObjectKind,
        createdSeconds: Int64?,
        createdNanoseconds: Int64?,
        path: String?,
        pathRedacted: Bool
    ) {
        self.device = device
        self.inode = inode
        self.kind = kind
        self.createdSeconds = createdSeconds
        self.createdNanoseconds = createdNanoseconds
        self.path = path
        self.pathRedacted = pathRedacted
    }
}

/// In-memory probe supplied by the planner or engine when checking whether a live filesystem object is dismissed.
public struct CleanSessionIdentityProbe: Sendable, Equatable {
    public var rule: String
    public var path: String
    public var device: Int32
    public var inode: UInt64
    public var kind: CleanSessionObjectKind
    public var createdSeconds: Int64?
    public var createdNanoseconds: Int64?

    public init(
        rule: String,
        path: String,
        device: Int32,
        inode: UInt64,
        kind: CleanSessionObjectKind,
        createdSeconds: Int64?,
        createdNanoseconds: Int64?
    ) {
        self.rule = rule
        self.path = path
        self.device = device
        self.inode = inode
        self.kind = kind
        self.createdSeconds = createdSeconds
        self.createdNanoseconds = createdNanoseconds
    }
}

/// In-memory candidate passed by the planner when recording a plan into a session. The store strips private paths
/// before persisting and replaces them with a keyed digest.
public struct CleanSessionCandidateInput: Sendable, Equatable {
    public var itemID: String
    public var rule: String
    /// Fixed label from the reviewed rule (for example, `"Old Downloads item"`), never a user filename.
    public var label: String
    public var tier: CleanPlanItem.Tier
    public var disposal: CleanPlanItem.Disposal
    public var path: String
    /// True when the rule can match below a TCC-protected root. The store also checks `CleanPrivacy` independently.
    public var privateNames: Bool
    public var device: Int32
    public var inode: UInt64
    public var kind: CleanSessionObjectKind
    public var createdSeconds: Int64?
    public var createdNanoseconds: Int64?
    public var modifiedAt: Date?
    public var reclaimableBytes: UInt64?
    public var apparentBytes: UInt64?
    public var measuredAt: Date
    public var reason: CleanPlanItem.Reason?
    public var reasonApp: String?

    public init(
        itemID: String,
        rule: String,
        label: String,
        tier: CleanPlanItem.Tier,
        disposal: CleanPlanItem.Disposal,
        path: String,
        privateNames: Bool,
        device: Int32,
        inode: UInt64,
        kind: CleanSessionObjectKind,
        createdSeconds: Int64?,
        createdNanoseconds: Int64?,
        modifiedAt: Date?,
        reclaimableBytes: UInt64?,
        apparentBytes: UInt64?,
        measuredAt: Date,
        reason: CleanPlanItem.Reason?,
        reasonApp: String? = nil
    ) {
        self.itemID = itemID
        self.rule = rule
        self.label = label
        self.tier = tier
        self.disposal = disposal
        self.path = path
        self.privateNames = privateNames
        self.device = device
        self.inode = inode
        self.kind = kind
        self.createdSeconds = createdSeconds
        self.createdNanoseconds = createdNanoseconds
        self.modifiedAt = modifiedAt
        self.reclaimableBytes = reclaimableBytes
        self.apparentBytes = apparentBytes
        self.measuredAt = measuredAt
        self.reason = reason
        self.reasonApp = reasonApp
    }
}

/// Candidate remembered in a session. Carries no permission to delete or trash anything.
public struct CleanSessionCandidate: Codable, Sendable, Equatable {
    public var itemID: String
    public var rule: String
    public var label: String
    public var tier: CleanPlanItem.Tier
    public var disposal: CleanPlanItem.Disposal
    public var identity: CleanSessionObjectIdentity
    @CleanNullable public var modifiedAt: Date?
    @CleanNullable public var reclaimableBytes: UInt64?
    @CleanNullable public var apparentBytes: UInt64?
    public var measuredAt: Date
    public var reason: CleanPlanItem.Reason?
    public var reasonApp: String?
    public var dismissed: Bool

    public init(
        itemID: String,
        rule: String,
        label: String,
        tier: CleanPlanItem.Tier,
        disposal: CleanPlanItem.Disposal,
        identity: CleanSessionObjectIdentity,
        modifiedAt: Date?,
        reclaimableBytes: UInt64?,
        apparentBytes: UInt64?,
        measuredAt: Date,
        reason: CleanPlanItem.Reason?,
        reasonApp: String? = nil,
        dismissed: Bool = false
    ) {
        self.itemID = itemID
        self.rule = rule
        self.label = label
        self.tier = tier
        self.disposal = disposal
        self.identity = identity
        self.modifiedAt = modifiedAt
        self.reclaimableBytes = reclaimableBytes
        self.apparentBytes = apparentBytes
        self.measuredAt = measuredAt
        self.reason = reason
        self.reasonApp = reasonApp
        self.dismissed = dismissed
    }
}

/// Summary of one plan reviewed in a session. Holds no executable items, snapshots, or authority.
public struct CleanSessionPlanRecord: Codable, Sendable, Equatable {
    public var planID: String
    public var preset: CleanPreset
    public var checkedAt: Date
    public var measuredAt: Date
    public var complete: Bool
    public var coverage: [CleanCoverage]
    public var totals: CleanTotals
    public var provenance: CleanSessionProvenance
    public var recordedAt: Date

    public init(
        planID: String,
        preset: CleanPreset,
        checkedAt: Date,
        measuredAt: Date,
        complete: Bool,
        coverage: [CleanCoverage],
        totals: CleanTotals,
        provenance: CleanSessionProvenance,
        recordedAt: Date
    ) {
        self.planID = planID
        self.preset = preset
        self.checkedAt = checkedAt
        self.measuredAt = measuredAt
        self.complete = complete
        self.coverage = coverage
        self.totals = totals
        self.provenance = provenance
        self.recordedAt = recordedAt
    }
}

/// One skipped item observed during a run in a session. Never carries a private name or path.
public struct CleanSessionSkipRecord: Codable, Sendable, Equatable {
    public var runID: String
    public var itemID: String
    public var rule: String
    public var label: String
    public var tier: CleanPlanItem.Tier
    public var disposal: CleanPlanItem.Disposal
    public var reason: CleanRunItem.Reason?
    public var reasonApp: String?
    @CleanNullable public var estimatedBytes: UInt64?
    public var measuredAt: Date
    public var recordedAt: Date

    public init(
        runID: String,
        itemID: String,
        rule: String,
        label: String,
        tier: CleanPlanItem.Tier,
        disposal: CleanPlanItem.Disposal,
        reason: CleanRunItem.Reason?,
        reasonApp: String? = nil,
        estimatedBytes: UInt64?,
        measuredAt: Date,
        recordedAt: Date
    ) {
        self.runID = runID
        self.itemID = itemID
        self.rule = rule
        self.label = label
        self.tier = tier
        self.disposal = disposal
        self.reason = reason
        self.reasonApp = reasonApp
        self.estimatedBytes = estimatedBytes
        self.measuredAt = measuredAt
        self.recordedAt = recordedAt
    }
}

/// Summary of one run made in a session (dry or live). Holds no authority.
public struct CleanSessionRunRecord: Codable, Sendable, Equatable {
    public var runID: String
    public var planID: String
    public var command: CleanRunCommand
    public var dryRun: Bool
    public var closedGates: [CleanGate]
    public var stopped: CleanRunItem.Reason?
    public var totals: CleanRunTotals
    @CleanNullable public var freeSpaceChange: Int64?
    public var logFailed: Bool
    public var measuredAt: Date
    public var provenance: CleanSessionProvenance
    public var recordedAt: Date

    public init(
        runID: String,
        planID: String,
        command: CleanRunCommand,
        dryRun: Bool,
        closedGates: [CleanGate],
        stopped: CleanRunItem.Reason?,
        totals: CleanRunTotals,
        freeSpaceChange: Int64?,
        logFailed: Bool,
        measuredAt: Date,
        provenance: CleanSessionProvenance,
        recordedAt: Date
    ) {
        self.runID = runID
        self.planID = planID
        self.command = command
        self.dryRun = dryRun
        self.closedGates = closedGates
        self.stopped = stopped
        self.totals = totals
        self.freeSpaceChange = freeSpaceChange
        self.logFailed = logFailed
        self.measuredAt = measuredAt
        self.provenance = provenance
        self.recordedAt = recordedAt
    }
}

/// Context record of an approval request made in a session. Never stores an approval grant, token, or credential.
public struct CleanSessionApprovalRequestRecord: Codable, Sendable, Equatable {
    public var requestID: String
    public var planID: String
    public var itemCount: Int
    @CleanNullable public var estimatedBytes: UInt64?
    public var measuredAt: Date
    public var provenance: CleanSessionProvenance
    public var recordedAt: Date

    public init(
        requestID: String,
        planID: String,
        itemCount: Int,
        estimatedBytes: UInt64?,
        measuredAt: Date,
        provenance: CleanSessionProvenance,
        recordedAt: Date
    ) {
        self.requestID = requestID
        self.planID = planID
        self.itemCount = itemCount
        self.estimatedBytes = estimatedBytes
        self.measuredAt = measuredAt
        self.provenance = provenance
        self.recordedAt = recordedAt
    }
}

/// A user's "keep this" choice in a session. Binds rule + object identity without storing private names.
public struct CleanSessionDismissal: Codable, Sendable, Equatable {
    public var itemID: String
    public var rule: String
    public var label: String
    public var identity: CleanSessionObjectIdentity
    public var dismissedAt: Date
    public var provenance: CleanSessionProvenance

    public init(
        itemID: String,
        rule: String,
        label: String,
        identity: CleanSessionObjectIdentity,
        dismissedAt: Date,
        provenance: CleanSessionProvenance
    ) {
        self.itemID = itemID
        self.rule = rule
        self.label = label
        self.identity = identity
        self.dismissedAt = dismissedAt
        self.provenance = provenance
    }
}

/// One row of `whole clean session` (recent sessions list).
public struct CleanSessionSummary: Codable, Sendable, Equatable {
    public var id: String
    public var createdAt: Date
    public var updatedAt: Date
    public var lastOrigin: CleanRunOrigin
    public var lastUnverifiedClientName: String?
    public var planCount: Int
    public var runCount: Int
    public var candidateCount: Int
    public var skipCount: Int
    public var dismissalCount: Int
    public var latestPreset: CleanPreset?
    public var latestMeasuredAt: Date?
    public var latestTotals: CleanTotals?

    public init(
        id: String,
        createdAt: Date,
        updatedAt: Date,
        lastOrigin: CleanRunOrigin,
        lastUnverifiedClientName: String?,
        planCount: Int,
        runCount: Int,
        candidateCount: Int,
        skipCount: Int,
        dismissalCount: Int,
        latestPreset: CleanPreset?,
        latestMeasuredAt: Date?,
        latestTotals: CleanTotals?
    ) {
        self.id = id
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lastOrigin = lastOrigin
        self.lastUnverifiedClientName = lastUnverifiedClientName
        self.planCount = planCount
        self.runCount = runCount
        self.candidateCount = candidateCount
        self.skipCount = skipCount
        self.dismissalCount = dismissalCount
        self.latestPreset = latestPreset
        self.latestMeasuredAt = latestMeasuredAt
        self.latestTotals = latestTotals
    }
}

/// Reply of `whole clean session` (recent sessions), bounded under the 4 MiB IPC frame.
public struct CleanSessionList: Codable, Sendable, Equatable {
    public var sessions: [CleanSessionSummary]
    public var omittedCount: Int
    /// Session ids whose files on disk were unreadable or corrupt; never shown as empty sessions.
    public var corruptSessionIDs: [String]

    public init(sessions: [CleanSessionSummary], omittedCount: Int = 0, corruptSessionIDs: [String] = []) {
        self.sessions = sessions
        self.omittedCount = omittedCount
        self.corruptSessionIDs = corruptSessionIDs
    }
}

/// Reply of `whole clean session <id>`, bounded under the 4 MiB IPC frame.
public struct CleanSessionDetail: Codable, Sendable, Equatable {
    public var id: String
    public var createdAt: Date
    public var updatedAt: Date
    public var plans: [CleanSessionPlanRecord]
    public var runs: [CleanSessionRunRecord]
    public var approvalRequests: [CleanSessionApprovalRequestRecord]
    public var candidates: [CleanSessionCandidate]
    public var skips: [CleanSessionSkipRecord]
    public var dismissals: [CleanSessionDismissal]
    public var omittedCount: Int

    public init(
        id: String,
        createdAt: Date,
        updatedAt: Date,
        plans: [CleanSessionPlanRecord],
        runs: [CleanSessionRunRecord],
        approvalRequests: [CleanSessionApprovalRequestRecord],
        candidates: [CleanSessionCandidate],
        skips: [CleanSessionSkipRecord],
        dismissals: [CleanSessionDismissal],
        omittedCount: Int = 0
    ) {
        self.id = id
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.plans = plans
        self.runs = runs
        self.approvalRequests = approvalRequests
        self.candidates = candidates
        self.skips = skips
        self.dismissals = dismissals
        self.omittedCount = omittedCount
    }
}

/// Retention and size limits for session persistence.
public struct CleanSessionRetentionPolicy: Sendable, Equatable {
    public static let defaultInactivityLifetime: TimeInterval = 30 * 24 * 60 * 60
    public static let defaultMaxSessions = 64
    public static let defaultMaxTotalBytes = 16 << 20
    public static let defaultMaxSessionFileBytes = 2 << 20

    public var inactivityLifetime: TimeInterval
    public var maxSessions: Int
    public var maxTotalBytes: Int
    public var maxSessionFileBytes: Int

    public init(
        inactivityLifetime: TimeInterval = defaultInactivityLifetime,
        maxSessions: Int = defaultMaxSessions,
        maxTotalBytes: Int = defaultMaxTotalBytes,
        maxSessionFileBytes: Int = defaultMaxSessionFileBytes
    ) {
        self.inactivityLifetime = inactivityLifetime
        self.maxSessions = maxSessions
        self.maxTotalBytes = maxTotalBytes
        self.maxSessionFileBytes = maxSessionFileBytes
    }
}

/// Summary of what a retention prune removed or kept pinned.
public struct CleanSessionPruneReport: Sendable, Equatable {
    public var removedIDs: [String]
    public var pinnedLiveIDs: [String]

    public init(removedIDs: [String], pinnedLiveIDs: [String]) {
        self.removedIDs = removedIDs
        self.pinnedLiveIDs = pinnedLiveIDs
    }
}

/// Immutable matcher snapshot for one session's active dismissals, used by the planner and engine recheck.
public struct CleanSessionDismissalMatcher: Sendable {
    struct Entry: Sendable {
        let rule: String
        let identity: CleanSessionStoredIdentity
    }

    private let entries: [Entry]
    private let keyBytes: Data

    init(entries: [Entry], keyBytes: Data) {
        self.entries = entries
        self.keyBytes = keyBytes
    }

    public var isEmpty: Bool { entries.isEmpty }

    /// Projection compatible with `CleanPlanner` and `DeletionExamination` (`kept` inode set + non-private paths).
    public var cleanDismissals: [CleanDismissal] {
        entries.map { CleanDismissal(path: $0.identity.path, device: $0.identity.device, inode: $0.identity.inode) }
    }

    /// True iff `probe` matches an active dismissal on rule, device, inode, kind, creation time, and path/keyed digest.
    public func matches(_ probe: CleanSessionIdentityProbe) -> Bool {
        guard !entries.isEmpty else { return false }
        let folded = DeletionPolicy.key(probe.path)
        let probeDigest = CleanSessionIdentityKey.digest(foldedPath: folded, keyBytes: keyBytes)
        return entries.contains { entry in
            guard entry.rule == probe.rule,
                entry.identity.device == probe.device,
                entry.identity.inode == probe.inode,
                entry.identity.kind == probe.kind,
                entry.identity.createdSeconds == probe.createdSeconds,
                entry.identity.createdNanoseconds == probe.createdNanoseconds
            else { return false }
            if let storedPath = entry.identity.path, DeletionPolicy.key(storedPath) != folded {
                return false
            }
            return CleanSessionIdentityKey.constantTimeEqual(entry.identity.pathDigest, probeDigest)
        }
    }
}

// MARK: - Internal persistence records

struct CleanSessionStoredIdentity: Codable, Sendable, Equatable {
    var device: Int32
    var inode: UInt64
    var kind: CleanSessionObjectKind
    var createdSeconds: Int64?
    var createdNanoseconds: Int64?
    /// Nil whenever the item is private (e.g. `~/Downloads` or any protected root).
    var path: String?
    var pathRedacted: Bool
    /// Hex-encoded HMAC-SHA256 of the folded path using the flavor's private 0600 `identity.key`.
    var pathDigest: String

    func publicIdentity(redactingWith privacy: CleanPrivacy?) -> CleanSessionObjectIdentity {
        let safePath: String?
        let redacted: Bool
        if let path, !(privacy?.isPrivate(path) ?? true) {
            safePath = path
            redacted = pathRedacted
        } else {
            safePath = nil
            redacted = true
        }
        return CleanSessionObjectIdentity(
            device: device, inode: inode, kind: kind, createdSeconds: createdSeconds,
            createdNanoseconds: createdNanoseconds, path: safePath, pathRedacted: redacted)
    }
}

struct CleanSessionStoredCandidate: Codable, Sendable, Equatable {
    var itemID: String
    var rule: String
    var label: String
    var tier: CleanPlanItem.Tier
    var disposal: CleanPlanItem.Disposal
    var identity: CleanSessionStoredIdentity
    @CleanNullable var modifiedAt: Date?
    @CleanNullable var reclaimableBytes: UInt64?
    @CleanNullable var apparentBytes: UInt64?
    var measuredAt: Date
    var reason: CleanPlanItem.Reason?
    var reasonApp: String?

    func publicCandidate(dismissed: Bool, privacy: CleanPrivacy?) -> CleanSessionCandidate {
        CleanSessionCandidate(
            itemID: itemID, rule: rule, label: label, tier: tier, disposal: disposal,
            identity: identity.publicIdentity(redactingWith: privacy), modifiedAt: modifiedAt,
            reclaimableBytes: reclaimableBytes, apparentBytes: apparentBytes, measuredAt: measuredAt,
            reason: dismissed ? .dismissed : reason, reasonApp: dismissed ? nil : reasonApp, dismissed: dismissed)
    }
}

struct CleanSessionStoredDismissal: Codable, Sendable, Equatable {
    var itemID: String
    var rule: String
    var label: String
    var identity: CleanSessionStoredIdentity
    var dismissedAt: Date
    var provenance: CleanSessionProvenance

    func publicDismissal(privacy: CleanPrivacy?) -> CleanSessionDismissal {
        CleanSessionDismissal(
            itemID: itemID, rule: rule, label: label, identity: identity.publicIdentity(redactingWith: privacy),
            dismissedAt: dismissedAt, provenance: provenance)
    }
}

struct CleanSessionDocument: Codable, Sendable, Equatable {
    static let currentSchemaVersion = 1

    var schemaVersion: Int
    var id: String
    var createdAt: Date
    var updatedAt: Date
    var lastOrigin: CleanRunOrigin
    var lastUnverifiedClientName: String?
    var plans: [CleanSessionPlanRecord]
    var runs: [CleanSessionRunRecord]
    var approvalRequests: [CleanSessionApprovalRequestRecord]
    var candidates: [CleanSessionStoredCandidate]
    var skips: [CleanSessionSkipRecord]
    var dismissals: [CleanSessionStoredDismissal]
    /// What compaction dropped. Nil when everything is still here.
    var omitted: CleanSessionOmitted?

    /// Its counts include what compaction dropped.
    func summary() -> CleanSessionSummary {
        let omitted = omitted ?? .init()
        let latestPlan = plans.last
        let latestMeasured = [
            latestPlan?.measuredAt,
            runs.last?.measuredAt,
            approvalRequests.last?.measuredAt,
            candidates.map(\.measuredAt).max(),
        ]
        .compactMap { $0 }
        .max()
        return CleanSessionSummary(
            id: id,
            createdAt: createdAt,
            updatedAt: updatedAt,
            lastOrigin: lastOrigin,
            lastUnverifiedClientName: lastUnverifiedClientName,
            planCount: plans.count + omitted.plans,
            runCount: runs.count + omitted.runs,
            candidateCount: candidates.count + omitted.candidates,
            skipCount: skips.count + omitted.skips,
            dismissalCount: dismissals.count,
            latestPreset: latestPlan?.preset,
            latestMeasuredAt: latestMeasured,
            latestTotals: latestPlan?.totals)
    }

    func detail(privacy: CleanPrivacy?) -> CleanSessionDetail {
        let dismissedIDs = Set(dismissals.map(\.itemID))
        return CleanSessionDetail(
            id: id,
            createdAt: createdAt,
            updatedAt: updatedAt,
            plans: plans,
            runs: runs,
            approvalRequests: approvalRequests,
            candidates: candidates.map {
                $0.publicCandidate(dismissed: dismissedIDs.contains($0.itemID), privacy: privacy)
            },
            skips: skips,
            dismissals: dismissals.map { $0.publicDismissal(privacy: privacy) },
            omittedCount: omitted?.total ?? 0)
    }
}

enum CleanSessionIdentityKey {
    static let keyByteCount = 32

    static func generate() -> Data {
        let key = SymmetricKey(size: .bits256)
        return key.withUnsafeBytes { Data($0) }
    }

    static func digest(foldedPath: String, keyBytes: Data) -> String {
        let key = SymmetricKey(data: keyBytes)
        let mac = HMAC<SHA256>.authenticationCode(for: Data(foldedPath.utf8), using: key)
        return mac.map { String(format: "%02x", $0) }.joined()
    }

    static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let lhs = Array(a.utf8)
        let rhs = Array(b.utf8)
        guard lhs.count == rhs.count else { return false }
        var diff: UInt8 = 0
        for index in lhs.indices { diff |= lhs[index] ^ rhs[index] }
        return diff == 0
    }
}

extension WholeError.Code {
    public static let cleanSessionNotFound: Self = "clean-session-not-found"
    public static let cleanSessionCorrupt: Self = "clean-session-corrupt"
    public static let cleanSessionItemNotFound: Self = "clean-session-item-not-found"
    public static let cleanSessionInvalidID: Self = "clean-session-invalid-id"
    public static let cleanSessionStorageUnavailable: Self = "clean-session-storage-unavailable"
}
