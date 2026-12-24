import Foundation

/// What one run did, kept after the operations log has rotated (#109). This is the reply: it never holds a private
/// name, the name something has in the Trash, or the details undo needs.
public struct CleanReceipt: Codable, Sendable, Equatable {
    public enum Kind: String, CleanPlanValue { case clean, undo, unknown }

    public struct Summary: Codable, Sendable, Equatable {
        public var id: String
        public var kind: Kind
        /// The one in the log.
        public var runID: String
        public var planID: String?
        public var sessionID: String?
        public var approvalID: String?
        /// On an undo: the receipt whose items it puts back.
        public var undoes: String?
        public var origin: CleanRunOrigin
        public var command: CleanRunCommand?
        public var dryRun: Bool
        public var startedAt: Date
        /// Null while it runs, and for good when it was interrupted.
        @CleanNullable public var endedAt: Date?
        public var totals: CleanReceiptTotals
        /// Items whose `restore` was `available` when last checked.
        public var restorableItems: Int
    }

    public struct Item: Codable, Sendable, Equatable {
        public enum Outcome: String, CleanPlanValue {
            /// Nothing is recorded for it: not reached yet, or the run was interrupted.
            case pending
            case deleted, trashed, restored
            case wouldDelete, wouldTrash
            case skipped, failed, conflict
            case unknown
        }

        public var id: String
        public var rule: String
        /// Fixed text in place of a private name. `path` and `location` are then omitted.
        public var label: String?
        public var path: String?
        public var kind: CleanSessionObjectKind
        public var disposal: CleanPlanItem.Disposal
        public var outcome: Outcome
        public var reason: CleanRunItem.Reason?
        /// Recovery found it in place, or put it back, after an interruption.
        public var recovered: Bool?
        /// Where a conflict left it.
        public var location: String?
        /// The plan's estimate. Null when unknown, never 0.
        @CleanNullable public var estimatedBytes: UInt64?
        /// Only for what was removed or moved.
        public var restore: CleanReceiptRestoreState?
    }

    public var receipt: Summary
    public var items: [Item]
    /// Items left out because the reply would be too large.
    public var omittedItems: Int
}

public struct CleanReceiptList: Codable, Sendable, Equatable {
    /// Newest first.
    public var receipts: [CleanReceipt.Summary]
    /// Receipts beyond the requested limit.
    public var omittedReceipts: Int
    public var corruptIDs: [String]
}

/// Whether an item can be put back, as of `checkedAt`. `available` is a snapshot: undo checks again.
public struct CleanReceiptRestoreState: Codable, Sendable, Equatable {
    public enum Status: String, CleanPlanValue {
        case available, restored, unavailable, unknown
        /// Permanently deleted.
        case notRestorable = "not-restorable"
    }

    public enum Reason: String, CleanPlanValue {
        case notInTrash
        /// Something else has its name in the Trash.
        case replaced
        /// It went to the Trash, but not enough is known to find it again.
        case detailsMissing
        case unknown
    }

    public var status: Status
    public var reason: Reason?
    public var checkedAt: Date
}

/// Separate estimates that are never added together. Computed from the items, so none can drift. In a dry run the
/// first three are 0.
public struct CleanReceiptTotals: Codable, Sendable, Equatable {
    /// By outcome.
    public var counts: [String: Int] = [:]
    /// Removed permanently by this run.
    public var deletedBytes: UInt64 = 0
    /// Moved to the Trash by this run. It never changes later, and isn't free space.
    public var trashedBytes: UInt64 = 0
    /// Put back by this undo.
    public var restoredBytes: UInt64 = 0
    /// What was left where it was. Never freed.
    public var potentialBytes: UInt64 = 0
    /// Items in `counts` whose bytes aren't in any sum.
    public var unknownSizeItems = 0
    /// The volume's free space after minus before, whatever changed it. Null for a dry run, or when it can't be read.
    @CleanNullable public var freeSpaceChange: Int64?

    init(_ items: [CleanReceipt.Item], kind: CleanReceipt.Kind, freeSpaceChange: Int64?) {
        self.freeSpaceChange = freeSpaceChange
        for item in items {
            counts[item.outcome.rawValue, default: 0] += 1
            let sum: WritableKeyPath<Self, UInt64>? =
                switch item.outcome {
                case .deleted: \.deletedBytes
                case .trashed: \.trashedBytes
                case .restored: \.restoredBytes
                // Part of it is gone, so the estimate no longer holds.
                case .conflict where item.reason == .partlyRemoved, .unknown: nil
                // What an undo didn't move is in the Trash, where the first receipt counts it.
                default: kind == .undo ? nil : \.potentialBytes
                }
            if let sum, let bytes = item.estimatedBytes {
                // Stays exact as a JSON integer, like the log's sums.
                let (value, overflow) = self[keyPath: sum].addingReportingOverflow(bytes)
                self[keyPath: sum] = min(overflow ? .max : value, OperationsLogEntry.maxBytes)
            } else if sum != nil || kind != .undo {
                unknownSizeItems += 1
            }
        }
    }
}

public struct CleanReceiptRetentionPolicy: Sendable, Equatable {
    public var lifetime: TimeInterval = 90 * 24 * 60 * 60
    public var maxReceipts = 512
    public var maxTotalBytes = 64 << 20
    public var maxReceiptBytes = 16 << 20
    /// Room that runs moving something to the Trash can't use. Receipts of other runs can always be dropped, so Trash
    /// receipts never stop a Safe run.
    public var reservedReceipts = 64
    public var reservedBytes = 16 << 20

    public init() {}
}

extension WholeError.Code {
    public static let cleanReceiptNotFound: Self = "clean-receipt-not-found"
    public static let cleanReceiptCorrupt: Self = "clean-receipt-corrupt"
    public static let cleanReceiptInvalidID: Self = "clean-receipt-invalid-id"
    public static let cleanReceiptStorageUnavailable: Self = "clean-receipt-storage-unavailable"
    /// Everything stored can still be restored, so there's no room for another run.
    public static let cleanReceiptStorageFull: Self = "clean-receipt-storage-full"
}
