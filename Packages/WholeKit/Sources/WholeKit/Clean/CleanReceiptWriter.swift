import Foundation

/// Writes receipts. Synchronous, for the chokepoint's owned queue only, like `OperationsLogWriter`. Once a call
/// returns, what it wrote is synced.
///
/// Order around each item (#109): `begin` before anything runs, the recovery intent before each rename, the operations
/// log's outcome and then `CleanReceiptRun.record` after it, and only then is the intent cleared. A throw keeps the
/// intent.
///
/// `pinned` is the receipts that recovery intents still name. They are never dropped or rechecked. Nil means the
/// intents couldn't be read, and then nothing that might be needed is.
final class CleanReceiptWriter: Sendable {
    private let storage: CleanReceiptStorage
    private let now: @Sendable () -> Date
    private let check: @Sendable (CleanReceiptRestore) -> CleanReceiptRestore.Check

    init(
        home: String? = userHomeDirectory(), flavor: Flavor = .release, policy: CleanReceiptRetentionPolicy = .init(),
        lockTimeout: Duration = .seconds(2), now: @escaping @Sendable () -> Date = { Date() },
        sync: @escaping @Sendable (Int32) throws -> Void = { try DeletionFS.sync($0) },
        check: (@Sendable (CleanReceiptRestore) -> CleanReceiptRestore.Check)? = nil
    ) {
        storage = CleanReceiptStorage(home: home, flavor: flavor, policy: policy, lockTimeout: lockTimeout, sync: sync)
        self.now = now
        self.check = check ?? { $0.check(home: home) }
    }

    /// Stores the receipt with every item `pending`. A throw means nothing may run. It makes room first, and reserves
    /// what the outcomes will need, so `record` can't run out of it.
    func begin(_ start: CleanReceiptStart, pinned: Set<String>?) throws(WholeError) -> CleanReceiptRun {
        let date = now()
        let stored = try storage.locked(exclusive: true, create: true) { directory in
            var id = CleanSessionStorage.generateSessionID()
            while (try? DeletionFS.info(directory, CleanReceiptStorage.name(id))) != nil {
                id = CleanSessionStorage.generateSessionID()
            }
            let document = CleanReceiptDocument(start, id: id, startedAt: date, privacy: try storage.privacy())
            guard document.isValid else { throw CleanReceiptStorage.unavailable }
            let bytes = try Self.reservation(for: start, document)
            guard bytes <= storage.policy.maxReceiptBytes else {
                throw WholeError(.replyTooLarge, "The run has too many items for one receipt.")
            }
            let movesToTrash = !start.dryRun && start.kind == .clean && start.items.contains { $0.disposal == .trash }
            try makeRoom(for: bytes, movesToTrash: movesToTrash, pinned: pinned, at: date, in: directory)
            return try storage.create(document, in: directory)
        }
        guard let stored else { throw CleanReceiptStorage.unavailable }
        return CleanReceiptRun(stored, storage: storage, now: now)
    }

    /// An earlier run's receipt, for recovery to complete.
    func open(_ id: String) throws(WholeError) -> CleanReceiptRun {
        CleanReceiptRun(try load(id), storage: storage, now: now)
    }

    // MARK: - Restoring (#110)

    /// What undo may do with an item. `available` carries the raw details, and is only what was last recorded.
    func eligibility(of itemID: String, in id: String) throws(WholeError) -> CleanReceiptDocument.Eligibility {
        let document = try load(id).document
        guard !storage.isExpired(document.startedAt, now: now()) else { throw CleanReceiptStorage.notFound(id) }
        return document.eligibility(of: itemID)
    }

    /// Records that an item is back, or can't be put back, and drops its raw names. False when it was already so.
    func settleRestore(
        of itemID: String, in id: String, _ status: CleanReceiptDocument.RestoreSettlement
    ) throws(WholeError) -> Bool {
        let date = now()
        let settled = try storage.locked(exclusive: true) { directory in
            var loaded = try storage.read(id, in: directory)
            guard try loaded.document.settleRestore(itemID, status, at: date) else {
                // An earlier attempt may have failed at this sync.
                try storage.syncFolder(directory)
                return false
            }
            try storage.rewrite(&loaded, in: directory)
            return true
        }
        guard let settled else { throw CleanReceiptStorage.notFound(id) }
        return settled
    }

    private func load(_ id: String) throws(WholeError) -> CleanReceiptStorage.Loaded {
        let loaded = try storage.locked(exclusive: false) { directory in
            try CleanReceiptStorage.validate(id)
            return try storage.read(id, in: directory)
        }
        guard let loaded else { throw CleanReceiptStorage.notFound(id) }
        return loaded
    }

    // MARK: - Retention

    /// Drops what is past its lifetime and looks again for every `available` item, so a name isn't kept once its item
    /// has left the Trash.
    func maintain(pinned: Set<String>?) throws(WholeError) {
        let date = now()
        _ = try storage.locked(exclusive: true) { directory in
            for var receipt in try scanAndExpire(pinned: pinned, at: date, in: directory) {
                try recheck(&receipt, pinned: pinned, at: date, in: directory)
            }
        }
    }

    private static func isHeld(_ receipt: CleanReceiptStorage.Stored, _ pinned: Set<String>?) -> Bool {
        pinned?.contains(receipt.id) ?? receipt.mayHaveIntent
    }

    /// The receipts that stay. The scan's limits are checked before anything is removed.
    private func scanAndExpire(
        pinned: Set<String>?, at date: Date, in directory: Int32
    ) throws -> [CleanReceiptStorage.Stored] {
        let receipts = try storage.scan(in: directory)
        try storage.removeTemporaryFiles(in: directory)
        return try expire(receipts, pinned: pinned, at: date, in: directory)
    }

    private func expire(
        _ receipts: [CleanReceiptStorage.Stored], pinned: Set<String>?, at date: Date, in directory: Int32
    ) throws -> [CleanReceiptStorage.Stored] {
        let kept = receipts.filter { receipt in
            !storage.isExpired(receipt.startedAt, now: date) || Self.isHeld(receipt, pinned)
                || !storage.remove(receipt, in: directory)
        }
        if kept.count < receipts.count { try storage.syncFolder(directory) }
        return kept
    }

    private func recheck(
        _ receipt: inout CleanReceiptStorage.Stored, pinned: Set<String>?, at date: Date, in directory: Int32
    ) throws {
        guard pinned != nil, receipt.hasAvailable, !Self.isHeld(receipt, pinned) else { return }
        var loaded = try storage.read(receipt.id, in: directory)
        guard loaded.document.recheck(at: date, check) else { return }
        try storage.rewrite(&loaded, in: directory)
        receipt = .init(loaded)
    }

    /// Drops the oldest receipts with nothing left to restore until the new one fits. Only when those aren't enough
    /// are the `available` items looked up. Nothing is dropped unless it makes the run possible.
    private func makeRoom(
        for bytes: Int, movesToTrash: Bool, pinned: Set<String>?, at date: Date, in directory: Int32
    ) throws {
        let policy = storage.policy
        let maxCount = policy.maxReceipts - (movesToTrash ? policy.reservedReceipts : 0)
        let maxBytes = policy.maxTotalBytes - (movesToTrash ? policy.reservedBytes : 0)
        let receipts = try scanAndExpire(pinned: pinned, at: date, in: directory)
        var count = receipts.count + 1
        var total = receipts.reduce(bytes) { $0 + $1.bytes }
        var fits: Bool { count <= maxCount && total <= maxBytes }
        var dropped: [CleanReceiptStorage.Stored] = []
        func drop(_ receipt: CleanReceiptStorage.Stored) {
            dropped.append(receipt)
            count -= 1
            total -= receipt.bytes
        }
        for receipt in receipts where !fits && !receipt.hasAvailable {
            if !receipt.isCorrupt, !Self.isHeld(receipt, pinned) { drop(receipt) }
        }
        for var receipt in receipts where !fits && receipt.hasAvailable {
            let before = receipt.bytes
            try recheck(&receipt, pinned: pinned, at: date, in: directory)
            total += receipt.bytes - before
            if !receipt.hasAvailable { drop(receipt) }
        }
        guard fits else {
            throw WholeError(
                .cleanReceiptStorageFull, "There's no room for another receipt.",
                hint: "Every stored receipt has items that can still be put back. Emptying the Trash makes room.")
        }
        for receipt in dropped {
            guard storage.remove(receipt, in: directory) else { throw CleanReceiptStorage.unavailable }
        }
        if !dropped.isEmpty { try storage.syncFolder(directory) }
    }

    /// The most the receipt can take up once every item has its outcome.
    private static func reservation(for start: CleanReceiptStart, _ document: CleanReceiptDocument) throws -> Int {
        let encoder = WholeJSON.makeEncoder()
        // Longer than any name once it's escaped, plus the fixed fields.
        let name = 1024
        let fixed = 512
        // Identities and a digest.
        let details = 1024
        let outcomes = try start.items.reduce(0) { sum, item in
            let path = try encoder.encode(item.path).count
            let id = try encoder.encode(item.id).count
            return sum + fixed + id + path + name + (item.disposal == .trash ? path + name + details : 0)
        }
        // The last term is for `finished` and `session`.
        return try encoder.encode(document).count + outcomes + fixed
    }
}

/// One receipt being completed, by its run or by recovery. Confined to the queue that made it.
final class CleanReceiptRun {
    let id: String
    private let storage: CleanReceiptStorage
    private let now: @Sendable () -> Date
    private var known: CleanReceiptStorage.Loaded?

    fileprivate init(
        _ loaded: CleanReceiptStorage.Loaded, storage: CleanReceiptStorage, now: @escaping @Sendable () -> Date
    ) {
        id = loaded.document.id
        known = loaded
        self.storage = storage
        self.now = now
    }

    /// Records an item's one outcome. False when the receipt already had one, which is then kept and is synced, so
    /// repeating this is safe and the intent can be cleared. Only a conflict can be replaced, once it's resolved.
    @discardableResult func record(_ outcome: CleanReceiptOutcome) throws(WholeError) -> Bool {
        try append(.outcome(outcome, at: now()))
    }

    /// Ends the run. An interrupted one never gets this.
    func finish(freeSpaceChange: Int64?) throws(WholeError) {
        _ = try append(.finished(at: now(), freeSpaceChange: freeSpaceChange))
    }

    /// For a run whose session is made after it.
    func link(sessionID: String) throws(WholeError) {
        _ = try append(.session(sessionID))
    }

    private func append(_ change: CleanReceiptDocument.Change) throws(WholeError) -> Bool {
        let isNew = try storage.locked(exclusive: true) { directory in
            try storage.append(change, to: id, known: &known, in: directory)
        }
        guard let isNew else { throw CleanReceiptStorage.notFound(id) }
        return isNew
    }
}
