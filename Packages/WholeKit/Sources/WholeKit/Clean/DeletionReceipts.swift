import Foundation

/// The chokepoint's cleanup receipts (#109): it starts one per run, and recovery completes those that staged items'
/// recovery intents still name. Blocking, for the chokepoint's queue only.
final class DeletionReceipts: Sendable {
    private let writer: CleanReceiptWriter
    /// For reading what an earlier run recorded. Only `writer` writes.
    private let storage: CleanReceiptStorage

    init(
        home: String?, flavor: Flavor = .release, policy: CleanReceiptRetentionPolicy = .init(),
        now: @escaping @Sendable () -> Date = { Date() },
        sync: @escaping @Sendable (Int32) throws -> Void = { try DeletionFS.sync($0) }
    ) {
        writer = CleanReceiptWriter(home: home, flavor: flavor, policy: policy, now: now, sync: sync)
        storage = CleanReceiptStorage(home: home, flavor: flavor, policy: policy, sync: sync)
    }

    /// A throw means nothing may run.
    func begin(_ request: DeletionRunRequest, dryRun: Bool, pinned: Set<String>?) throws(WholeError) -> CleanReceiptRun
    {
        let items = request.items.compactMap(CleanReceiptStart.Item.init)
        // An item or a caller it can't name would be missing from it.
        guard items.count == request.items.count, let origin = request.origin.flatMap(CleanRunOrigin.init) else {
            throw CleanReceiptStorage.unavailable
        }
        return try writer.begin(
            .init(
                runID: request.runID, planID: request.planID, sessionID: request.sessionID, origin: origin,
                command: request.command, dryRun: dryRun, items: items),
            pinned: pinned)
    }

    /// See `CleanReceiptWriter.maintain`. It looks in `~/.Trash`, which only Full Disk Access opens: without it macOS
    /// refuses silently, never asking, and the receipts stay as they are.
    func maintain(pinned: Set<String>?) throws(WholeError) { try writer.maintain(pinned: pinned) }

    /// A receipt that an intent names, with what it already says about the intent's item.
    struct Pending {
        let run: CleanReceiptRun
        let recorded: CleanReceiptOutcome?
        /// Its one outcome. A conflict can still be resolved.
        var settled: CleanReceiptOutcome? { recorded.flatMap { $0.outcome == .conflict ? nil : $0 } }
    }

    /// Throws when the receipt is gone, damaged or not this item's: then nothing may be done with the item.
    func pending(_ id: String, itemID: String?, operationID: String) throws(WholeError) -> Pending {
        let loaded = try storage.locked(exclusive: false) { directory in
            try CleanReceiptStorage.validate(id)
            return try storage.read(id, in: directory).document
        }
        guard let loaded else { throw CleanReceiptStorage.notFound(id) }
        guard !loaded.dryRun, let item = loaded.items.first(where: { $0.id == itemID }),
            item.result?.operationID ?? operationID == operationID
        else { throw CleanReceiptStorage.corrupt(id) }
        return Pending(run: try writer.open(id), recorded: item.result)
    }

    /// Whether only this one receipt is the problem, rather than all of their storage.
    static func isOneReceipt(_ error: WholeError) -> Bool {
        [.cleanReceiptNotFound, .cleanReceiptCorrupt, .cleanReceiptInvalidID].contains(error.code)
    }

    /// Recovery found that the item has left the Trash since, so its name isn't kept.
    func settle(_ itemID: String, in id: String, _ reason: CleanReceiptRestoreState.Reason) throws(WholeError) {
        _ = try writer.settleRestore(of: itemID, in: id, .unavailable(reason))
    }
}

/// One run's operations log and receipt, in their write order: each outcome is synced in the log, then in the receipt,
/// and only then may the item's recovery intent be cleared. Confined to the chokepoint's queue.
final class DeletionRecorder {
    static let logUnavailable = "operations log unavailable"
    static let receiptUnavailable = "cleanup receipt unavailable"

    private let log: OperationsLogWriter?
    let runID: String
    /// Of the run, or in recovery of the item at hand.
    var receipt: CleanReceiptRun?
    private(set) var logError: String?
    var receiptError: WholeError?
    /// In recovery: an intent's receipt is gone or damaged, which doesn't stop the others.
    var unusableReceipt: WholeError?

    init(log: OperationsLogWriter?, runID: String) {
        self.log = log
        self.runID = runID
    }

    /// Why no other item may be touched.
    var failure: String? { logError ?? (receiptError == nil ? nil : Self.receiptUnavailable) }

    func append(_ entry: OperationsLogEntry) -> Bool {
        guard logError == nil else { return false }
        do { try log?.append(entry) } catch { logError = Self.logUnavailable }
        return logError == nil
    }

    func failLog() { logError = Self.logUnavailable }

    /// True once both hold it. The log still gets it after the receipt has failed.
    func add(_ value: DeletionResult, isLogged: Bool = false) -> Bool {
        guard isLogged || append(.item(value, runID: runID)), receiptError == nil else { return false }
        guard let receipt else { return true }
        // A dry run moves nothing, so its disposal only chooses between two words.
        guard let outcome = CleanReceiptOutcome(value, disposal: value.disposal, restore: value.restore) else {
            receiptError = CleanReceiptStorage.unavailable
            return false
        }
        return add(outcome, to: receipt)
    }

    /// Also syncs an outcome that's already there, which a crash may have cut short.
    func add(_ outcome: CleanReceiptOutcome, to receipt: CleanReceiptRun) -> Bool {
        do throws(WholeError) { try receipt.record(outcome) } catch { receiptError = error }
        return receiptError == nil
    }
}
