import Foundation

/// What a run may touch, frozen when it was made: the reply of `clean plan` and `clean show`. It permits nothing by
/// itself, and is the only reply that may hold a private name.
///
/// Values a newer app adds decode as `unknown`, which is never executable.
public struct CleanPlan: Codable, Sendable, Equatable {
    public var id: String
    public var preset: CleanPreset
    /// Both in whole seconds and for display only: expiry itself uses a clock the user can't change.
    public var checkedAt: Date
    public var expiresAt: Date
    /// The session it was made in. Omitted for a plan made without one, which never starts one by itself.
    public var sessionID: String?
    /// Every rule was checked in full.
    public var complete: Bool
    public var coverage: [CleanCoverage]
    public var items: [CleanPlanItem]
    public var totals: CleanTotals
}

/// What a preset ticks. Light and Balanced tick the same Safe items; Deep adds Review. None authorizes anything.
public enum CleanPreset: String, Codable, Sendable, CaseIterable {
    case light, balanced, deep

    func ticks(_ tier: CleanRule.Tier) -> Bool { tier == .safe || self == .deep }
}

/// A string enum that reads a value it doesn't know as `unknown`.
public protocol CleanPlanValue: RawRepresentable, Codable, Sendable, Equatable where RawValue == String {
    static var unknown: Self { get }
}

extension CleanPlanValue {
    public init(from decoder: any Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

/// An optional written as `null` instead of left out: the value applies but isn't known.
@propertyWrapper public struct CleanNullable<Value: Codable & Sendable & Equatable>: Codable, Sendable, Equatable {
    public var wrappedValue: Value?
    public init(wrappedValue: Value?) { self.wrappedValue = wrappedValue }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        wrappedValue = container.decodeNil() ? nil : try container.decode(Value.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(wrappedValue)
    }
}

extension KeyedDecodingContainer {
    public func decode<Value>(_ type: CleanNullable<Value>.Type, forKey key: Key) throws -> CleanNullable<Value> {
        try decodeIfPresent(type, forKey: key) ?? .init(wrappedValue: nil)
    }
}

public struct CleanPlanItem: Codable, Sendable, Equatable {
    public enum Source: String, CleanPlanValue { case rule, unknown }
    public enum Tier: String, CleanPlanValue { case safe, review, unknown }
    public enum Disposal: String, CleanPlanValue { case delete, trash, reportOnly, unknown }
    /// `automatic`: Safe. `approval`: Review, whether or not it's ticked. `none`: can't be executed.
    public enum Authorization: String, CleanPlanValue { case automatic, approval, none, unknown }

    /// Why an item isn't selected. All but `notTicked` block it.
    public enum Reason: String, CleanPlanValue {
        case notTicked, reportOnly
        case appRunning, processUnknown, ownerUnknown, tooRecent, keptNewest, guardUnknown, otherVolume, dismissed
        case containsKept, refused, incomplete, tooLarge, trashUnavailable
        case unknown

        /// Whether this reason blocks an item from being selected (everything except `notTicked` and `reportOnly`).
        public var isBlocked: Bool {
            switch self {
            case .notTicked, .reportOnly:
                false
            case .appRunning, .processUnknown, .ownerUnknown, .tooRecent, .keptNewest, .guardUnknown,
                .otherVolume, .dismissed, .containsKept, .refused, .incomplete, .tooLarge, .trashUnavailable,
                .unknown:
                true
            }
        }

        /// Whether this block reason means Whole could not verify the rule's guard or scan state.
        public var isUnknownBlock: Bool {
            switch self {
            case .processUnknown, .ownerUnknown, .guardUnknown, .incomplete, .unknown:
                true
            case .notTicked, .reportOnly, .appRunning, .tooRecent, .keptNewest,
                .otherVolume, .dismissed, .containsKept, .refused, .tooLarge, .trashUnavailable:
                false
            }
        }
    }

    /// Why an informational row has no size.
    public enum SizeReason: String, CleanPlanValue {
        /// There is nothing of this kind where Whole looks.
        case notFound
        /// Whole doesn't measure this (Docker).
        case notMeasured
        /// The tool listed it without a usable size.
        case notReported
        case toolMissing, needsPermission, readFailed
        case unknown
    }

    public struct Group: Codable, Sendable, Equatable {
        public var id: String
        public var name: String
        /// An SF Symbol name.
        public var symbol: String
    }

    /// The rule's reviewed text.
    public struct Explanation: Codable, Sendable, Equatable {
        public var why: String
        public var afterRemoval: String
        public var unknown: String
        public var whyNotActing: String?
        /// How the user can free the space without Whole, and commands that help. For `reportOnly` only; Whole never
        /// runs them.
        public var guidance: String?
        public var commands: [String]?
    }

    /// Something inside this item that goes with it. It can't be run or excluded alone.
    public struct Nested: Codable, Sendable, Equatable {
        public var id: String
        public var rule: String
        @CleanNullable public var reclaimableBytes: UInt64?
    }

    public var id: String
    public var target: CleanTarget
    public var description: String
    public var group: Group
    public var rule: String
    public var source: Source
    public var tier: Tier
    public var regenerates: Bool
    public var disposal: Disposal
    public var explanation: Explanation
    /// What removal would free, and the logical size. Null when unknown, never 0.
    @CleanNullable public var reclaimableBytes: UInt64?
    @CleanNullable public var apparentBytes: UInt64?
    /// Only on an informational row without a size.
    public var sizeReason: SizeReason?
    /// The newest change to the item or anything in it.
    @CleanNullable public var modifiedAt: Date?
    /// How many things an informational row stands for, such as simulators.
    public var count: Int?
    public var selected: Bool
    public var authorization: Authorization
    public var reason: Reason?
    /// The app's display name, for `appRunning` and `processUnknown`.
    public var reasonApp: String?
    /// The open apps' bundle IDs, when they are all that blocks this Safe item: with them closed, a new plan may select
    /// it. Omitted otherwise.
    public var unblockedByQuitting: [String]?
    public var nested: [Nested]

    /// A Safe item only its open app keeps from being selected. No run takes it: that needs a new plan.
    var waitsForQuit: Bool {
        guard case .file = target, unblockedByQuitting?.isEmpty == false, source == .rule else { return false }
        return tier == .safe && disposal == .delete && regenerates && reason == .appRunning
    }

    /// Whether a run could take this item, given its authorization. False for anything this version doesn't know.
    public var isExecutable: Bool {
        guard case .file = target, selected, reason == nil, source == .rule else { return false }
        return (tier, disposal, authorization) == (.safe, .delete, .automatic)
            || (tier, disposal, authorization) == (.review, .trash, .approval)
    }
}

/// What an item stands for. Only a `file` can be executed.
public enum CleanTarget: Codable, Sendable, Equatable {
    public struct File: Codable, Sendable, Equatable {
        /// The item's path, or with `pathRedacted` the closest folder Whole may name.
        public var path: String
        public var pathRedacted: Bool
        public var device: Int32
        public var inode: UInt64
        /// `file` or `directory`.
        public var kind: String
        public var modifiedSeconds: Int64
        public var modifiedNanoseconds: Int64
    }

    case file(File)
    /// One total for the rule, with no path or identity.
    case informational
    case unknown

    private enum CodingKeys: CodingKey { case type }

    public init(from decoder: any Decoder) throws {
        switch try decoder.container(keyedBy: CodingKeys.self).decode(String.self, forKey: .type) {
        case "file": self = .file(try File(from: decoder))
        case "informational": self = .informational
        default: self = .unknown
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .file(let file):
            try container.encode("file", forKey: .type)
            try file.encode(to: encoder)
        case .informational: try container.encode("informational", forKey: .type)
        case .unknown: try container.encode("unknown", forKey: .type)
        }
    }
}

/// How much of one rule was checked. A folder that doesn't exist is `complete` with no items.
public struct CleanCoverage: Codable, Sendable, Equatable {
    public enum Status: String, CleanPlanValue { case complete, unreadable, needsPermission, incomplete, unknown }
    public enum Reason: String, CleanPlanValue {
        /// A place the rule looks in couldn't be read or was refused.
        case readFailed
        /// The search stopped at its limit.
        case searchLimit
        /// Everything was found, but not all of it fits. The largest items are listed.
        case overBudget
        /// An item was found but couldn't be read in full. It's listed, blocked.
        case itemUnreadable
        case unknown
    }

    /// Compact, path-free count of items in one rule blocked for a single reason.
    public struct BlockedReason: Codable, Sendable, Equatable {
        public var reason: CleanPlanItem.Reason
        public var count: Int

        public init(reason: CleanPlanItem.Reason, count: Int) {
            self.reason = reason
            self.count = count
        }
    }

    public var rule: String
    public var name: String
    public var status: Status
    public var reason: Reason?
    /// Items found but left out. Null when Whole can't know.
    @CleanNullable public var omittedCount: Int?
    /// Additive rule metadata so summaries can derive per-tier availability without hardcoding catalog counts.
    /// Absent in legacy cached summaries.
    public var tier: CleanPlanItem.Tier?
    public var disposal: CleanPlanItem.Disposal?
    /// Additive, path-free per-rule blocked item counts by reason. Omitted when no items in the rule were blocked
    /// (and absent in legacy cached summaries).
    public var blockedReasons: [BlockedReason]?
    /// Additive, path-free per-rule eligible Safe bytes, without double counting nested or hard-linked items.
    /// Omitted when the rule has no eligible Safe bytes (and absent in legacy cached summaries).
    public var eligibleSafeBytes: UInt64?
    /// Additive, path-free per-rule Safe bytes blocked only by an open app (`unblockedByQuitting`), never in
    /// `eligibleSafeBytes`. Omitted when there are none.
    public var openAppSafeBytes: UInt64?

    /// What Quick Clean offers: the open apps' caches too, since it asks them to quit first.
    var offeredSafeBytes: UInt64 { (eligibleSafeBytes ?? 0) &+ (openAppSafeBytes ?? 0) }

    public init(
        rule: String,
        name: String,
        status: Status,
        reason: Reason? = nil,
        omittedCount: Int?,
        tier: CleanPlanItem.Tier? = nil,
        disposal: CleanPlanItem.Disposal? = nil,
        blockedReasons: [BlockedReason]? = nil,
        eligibleSafeBytes: UInt64? = nil,
        openAppSafeBytes: UInt64? = nil
    ) {
        self.rule = rule
        self.name = name
        self.status = status
        self.reason = reason
        self.omittedCount = omittedCount
        self.tier = tier
        self.disposal = disposal
        self.blockedReasons = blockedReasons
        self.eligibleSafeBytes = eligibleSafeBytes
        self.openAppSafeBytes = openAppSafeBytes
    }

    /// Derives compact, path-free per-rule blocked reason counts from `items` and attaches them to `coverage`.
    static func attachingBlockedReasons(from items: [CleanPlanItem], to coverage: [CleanCoverage]) -> [CleanCoverage] {
        var countsByRule: [String: [CleanPlanItem.Reason: Int]] = [:]
        for item in items {
            guard let reason = item.reason, reason.isBlocked else { continue }
            countsByRule[item.rule, default: [:]][reason, default: 0] += 1
        }
        return coverage.map { entry in
            var copy = entry
            guard let counts = countsByRule[entry.rule], !counts.isEmpty else {
                copy.blockedReasons = nil
                return copy
            }
            var ordered: [BlockedReason] = []
            for reason in CleanObject.Block.order {
                if let count = counts[reason], count > 0 {
                    ordered.append(.init(reason: reason, count: count))
                }
            }
            if let unknownCount = counts[.unknown], unknownCount > 0 {
                ordered.append(.init(reason: .unknown, count: unknownCount))
            }
            copy.blockedReasons = ordered.isEmpty ? nil : ordered
            return copy
        }
    }

    static func attachingOpenAppSafeBytes(
        _ bytesByRule: [String: UInt64], to coverage: [CleanCoverage]
    ) -> [CleanCoverage] {
        coverage.map { entry in
            var copy = entry
            copy.openAppSafeBytes = bytesByRule[entry.rule].flatMap { $0 > 0 ? $0 : nil }
            return copy
        }
    }

    /// Attaches path-free per-rule eligible Safe bytes computed by `CleanPlanResolver` to `coverage`.
    static func attachingEligibleSafeBytes(
        _ bytesByRule: [String: UInt64], to coverage: [CleanCoverage]
    ) -> [CleanCoverage] {
        coverage.map { entry in
            var copy = entry
            if let bytes = bytesByRule[entry.rule], bytes > 0 {
                copy.eligibleSafeBytes = bytes
            } else {
                copy.eligibleSafeBytes = nil
            }
            return copy
        }
    }

    /// Derives path-free per-rule eligible Safe bytes from `items` when not already present on `coverage`.
    static func attachingEligibleSafeBytes(
        from items: [CleanPlanItem], to coverage: [CleanCoverage]
    ) -> [CleanCoverage] {
        var bytesByRule: [String: UInt64] = [:]
        for item in items {
            guard item.tier == .safe, item.disposal == .delete, item.reason == nil || item.reason == .notTicked,
                let bytes = item.reclaimableBytes, bytes > 0
            else { continue }
            bytesByRule[item.rule, default: 0] &+= bytes
        }
        guard !bytesByRule.isEmpty else { return coverage }
        return attachingEligibleSafeBytes(bytesByRule, to: coverage)
    }
}

/// Potential savings, never "freed". Each byte counts once, unknown sizes are counted and never added, and Safe and
/// Review bytes are never one number.
public struct CleanTotals: Codable, Sendable, Equatable {
    public struct Eligible: Codable, Sendable, Equatable {
        public var safeBytes: UInt64
        /// Without the Safe bytes inside Review items.
        public var reviewBytes: UInt64
        public var safeItems: Int
        public var reviewItems: Int
        public var unknownSizeItems: Int
    }

    public struct Selected: Codable, Sendable, Equatable {
        public var safeBytes: UInt64
        public var reviewBytes: UInt64
        public var estimatedDeletedBytes: UInt64
        public var estimatedTrashedBytes: UInt64
        public var items: Int
        public var unknownSizeItems: Int
        /// Biggest first. A group with both tiers has a row for each.
        public var groups: [Group]
    }

    public struct Group: Codable, Sendable, Equatable {
        public var id: String
        public var name: String
        public var symbol: String
        public var tier: CleanPlanItem.Tier
        public var bytes: UInt64
        public var items: Int
        public var unknownSizeItems: Int
    }

    public struct Other: Codable, Sendable, Equatable {
        public var bytes: UInt64
        public var items: Int
        public var unknownSizeItems: Int
    }

    /// Everything that isn't blocked, ticked or not: "ready to clean" and "worth reviewing", the same for any preset.
    public var eligible: Eligible
    /// What this plan ticks.
    public var selected: Selected
    /// In neither of the above.
    public var blocked: Other
    public var reportOnly: Other
}

/// What's kept of a plan after it's gone. No item, path or name, and no permission.
public struct CleanPlanSummary: Codable, Sendable, Equatable {
    public var preset: CleanPreset
    public var checkedAt: Date
    public var complete: Bool
    public var coverage: [CleanCoverage]
    public var totals: CleanTotals

    public init(
        preset: CleanPreset, checkedAt: Date, complete: Bool, coverage: [CleanCoverage], totals: CleanTotals
    ) {
        self.preset = preset
        self.checkedAt = checkedAt
        self.complete = complete
        self.coverage = coverage
        self.totals = totals
    }

    public init(_ plan: CleanPlan) {
        preset = plan.preset
        checkedAt = plan.checkedAt
        complete = plan.complete
        var coverage = plan.coverage
        if coverage.allSatisfy({ $0.blockedReasons == nil }),
            plan.items.contains(where: { $0.reason?.isBlocked == true })
        {
            coverage = CleanCoverage.attachingBlockedReasons(from: plan.items, to: coverage)
        }
        if coverage.allSatisfy({ $0.eligibleSafeBytes == nil }) {
            coverage = CleanCoverage.attachingEligibleSafeBytes(from: plan.items, to: coverage)
        }
        self.coverage = coverage
        totals = plan.totals
    }
}

/// Progress of making a plan. Never a path or an item's name.
public struct CleanPlanProgress: Codable, Sendable, Equatable {
    public enum Phase: String, CleanPlanValue { case finding, measuring, unknown }
    public var phase: Phase
    /// Rules while finding, items while measuring.
    public var done: Int
    public var total: Int
}

/// A choice to keep something (#108). It covers the object and everything in it, and protects what contains it.
public struct CleanDismissal: Sendable, Equatable {
    /// Nil when only a digest of it was kept. The identity still protects it.
    public var path: String?
    public var device: Int32
    public var inode: UInt64
    /// Nil when they weren't recorded: then they can't tell a replacement apart, and it stays kept.
    var kind: DeletionItem.Kind?
    var created: CleanCreation?
    /// Confirms the path when only its digest was kept.
    var digest: Digest?

    public init(path: String?, device: Int32, inode: UInt64) {
        self.path = path
        self.device = device
        self.inode = inode
    }
}

public struct CleanPlanLimits: Sendable {
    /// Per rule: the largest items that fit are kept (#46).
    public var ruleItems = 500
    public var ruleBytes = 256 << 10
    /// Entries in one item's contents snapshot, and in all of a plan's.
    public var itemSnapshot = 100_000
    public var planSnapshot = 200_000
    /// Entries looked at to measure one item.
    public var itemEntries = 5_000_000

    public init() {}
}
