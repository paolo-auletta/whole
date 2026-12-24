import Foundation

/// The two ways to run a plan. `safe` takes only its selected Safe items; `apply` takes all of them, and is refused
/// when one needs an approval.
public enum CleanRunCommand: String, Codable, Sendable { case safe, apply }

/// Who asked, set by the entry point and never by the caller.
public enum CleanRunOrigin: String, Codable, Sendable { case app, cli }

/// A switch that keeps runs dry while it's off: see `DeletionGates`.
public enum CleanGate: String, CleanPlanValue { case safeDeletion, reviewTrash, unknown }

/// Which plan to run, and how much of it. Ids only: there's no way to name a path.
public struct CleanRunRequest: Sendable, Equatable {
    public var planID: String
    public var command: CleanRunCommand
    /// Nil for the whole selection. Both can only shrink it.
    public var only: Set<String>?
    public var exclude: Set<String>

    public init(planID: String, command: CleanRunCommand, only: Set<String>? = nil, exclude: Set<String> = []) {
        self.planID = planID
        self.command = command
        self.only = only
        self.exclude = exclude
    }
}

/// What one run did, or with `dryRun` would have done. It names items by id, with no path and no private name.
public struct CleanRunResult: Codable, Sendable, Equatable {
    /// Restoring what an earlier run left in staging, done before a live run.
    public struct Recovery: Codable, Sendable, Equatable {
        /// Its own run in the log.
        public var runID: String
        public var restored: Int
        /// Left where they are, for the user to look at. The log says why.
        public var conflicts: Int
    }

    /// The one in the log.
    public var runID: String
    public var planID: String
    public var command: CleanRunCommand
    public var origin: CleanRunOrigin
    /// Nothing was touched, because a switch this run needs is off: `closedGates`.
    public var dryRun: Bool
    public var closedGates: [CleanGate]
    /// Why items were left without being looked at, such as `clientDisconnected`.
    public var stopped: CleanRunItem.Reason?
    public var items: [CleanRunItem]
    public var totals: CleanRunTotals
    /// The volume's free space after minus before, whatever changed it. Null for a dry run, or when it can't be read.
    @CleanNullable public var freeSpaceChange: Int64?
    /// The log couldn't be written, so it lacks part of this run.
    public var logFailed: Bool
    public var recovery: Recovery?
    /// The session this run was recorded in: its plan's, or a new one. Omitted when it couldn't be recorded.
    public var sessionID: String?
    /// The receipt that keeps all this. Omitted when there's none: then nothing was touched.
    public var receiptID: String?
    /// Why there's no receipt, or why it lacks part of this run. Also when an earlier run's couldn't be completed,
    /// which stops a live run before it starts.
    public var receiptError: WholeError.Code?

    /// Whether a command succeeds. Only a live run that had items and removed none doesn't.
    public var succeeded: Bool { dryRun || items.isEmpty || totals.deleted.items + totals.trashed.items > 0 }
}

public struct CleanRunItem: Codable, Sendable, Equatable {
    public enum Outcome: String, CleanPlanValue {
        case deleted, trashed
        /// Passed every check of a dry run.
        case wouldDelete, wouldTrash
        case skipped, failed, conflict
        case unknown
    }

    /// Why it wasn't removed.
    public enum Reason: String, CleanPlanValue {
        // A guard, asked again. These are also the log's words.
        case appRunning, processUnknown, guardUnknown, tooRecent, keptNewest, dismissed, containsKept
        case trashUnavailable
        // The item.
        case changed, refused, otherVolume, tooLarge, notRemovable, notDownloaded
        // The run.
        case clientDisconnected, appQuitting, recoveryBusy, recoveryFailed, anotherRun, stagingUnavailable
        case logUnavailable, receiptUnavailable
        /// The system refused. The log has the error.
        case systemError
        // After it was moved: conflicts.
        case keptInStaging, restoredBeside, partlyRemoved
        case unknown
    }

    /// The plan's id for it.
    public var id: String
    public var rule: String
    /// Fixed text from the rule, never the item's name.
    public var label: String
    public var tier: CleanPlanItem.Tier
    public var disposal: CleanPlanItem.Disposal
    public var outcome: Outcome
    public var reason: Reason?
    /// The app's display name, for `appRunning` and `processUnknown`.
    public var reasonApp: String?
    /// The plan's estimate. Null when unknown, never 0.
    @CleanNullable public var estimatedBytes: UInt64?
}

/// Estimates from the plan, apart by what happened. In a dry run `deleted` and `trashed` are 0.
public struct CleanRunTotals: Codable, Sendable, Equatable {
    public struct Amount: Codable, Sendable, Equatable {
        public var bytes: UInt64 = 0
        public var items = 0
        /// In `items`, but not in `bytes`.
        public var unknownSizeItems = 0
    }

    public var deleted = Amount()
    public var trashed = Amount()
    public var wouldDelete = Amount()
    public var wouldTrash = Amount()
    public var skipped = Amount()
    public var failed = Amount()
    public var conflict = Amount()

    mutating func add(_ item: CleanRunItem) {
        let amount: WritableKeyPath<Self, Amount>? =
            switch item.outcome {
            case .deleted: \.deleted
            case .trashed: \.trashed
            case .wouldDelete: \.wouldDelete
            case .wouldTrash: \.wouldTrash
            case .skipped: \.skipped
            case .failed: \.failed
            case .conflict: \.conflict
            case .unknown: nil
            }
        guard let amount else { return }
        self[keyPath: amount].items += 1
        if let bytes = item.estimatedBytes {
            // Stays exact as a JSON integer, like the log's sums.
            let sum = self[keyPath: amount].bytes.addingReportingOverflow(bytes)
            self[keyPath: amount].bytes = min(
                sum.overflow ? .max : sum.partialValue, OperationsLogEntry.maxBytes)
        } else {
            self[keyPath: amount].unknownSizeItems += 1
        }
    }
}

/// Sent when a run starts and after each item.
public struct CleanRunProgress: Codable, Sendable, Equatable {
    public var done: Int
    public var total: Int
    /// So far, and 0 in a dry run.
    public var estimatedDeletedBytes: UInt64
    public var estimatedTrashedBytes: UInt64
}

extension CleanRunItem {
    init(_ item: CleanFrozenPlan.Item, _ result: DeletionResult, app: String?) {
        id = item.id
        rule = item.object.rule.id
        label = item.deletion.privateLabel ?? item.object.rule.name
        tier = .init(item.object.tier)
        disposal = item.deletion.disposal == .trash ? .trash : .delete
        estimatedBytes = item.deletion.estimatedBytes.map { min($0, OperationsLogEntry.maxBytes) }
        switch result.outcome {
        case .deleted: outcome = .deleted
        case .trashed: outcome = .trashed
        case .skipped(DeletionWorker.dryRun): outcome = disposal == .trash ? .wouldTrash : .wouldDelete
        case .skipped(let text):
            outcome = .skipped
            reason = Reason(skipped: text)
        case .failed:
            outcome = .failed
            reason = .systemError
        case .conflict(let text):
            outcome = .conflict
            reason = Reason(conflict: text)
        }
        reasonApp = reason == .appRunning || reason == .processUnknown ? app : nil
    }
}

extension CleanRunItem.Reason {
    /// The chokepoint's words for a skip. Those it has no case for are refusals of its policy.
    init(skipped text: String) {
        if let reason = Self(rawValue: text), reason != .unknown {
            self = reason
            return
        }
        self =
            switch text {
            case DeletionRecorder.logUnavailable: .logUnavailable
            case DeletionRecorder.receiptUnavailable: .receiptUnavailable
            case "another clean is running": .anotherRun
            case "second volume", "mount point", "second volume or mount point": .otherVolume
            case "immutable entry", "directory not writable": .notRemovable
            case "not downloaded": .notDownloaded
            case "item missing", "item changed", "staged item changed", "directory changed", "parent moved",
                "directory contents changed or missing snapshot", "unplanned or changed descendant",
                "entry changed during disposal":
                .changed
            case "unsafe staging directory", "incomplete staging", "staging unavailable": .stagingUnavailable
            default: .refused
            }
    }

    init(conflict text: String) {
        self =
            if text.hasPrefix("disposal interrupted") {
                .partlyRemoved
            } else if text.hasPrefix("original name occupied") { .restoredBeside } else { .keptInStaging }
    }
}
