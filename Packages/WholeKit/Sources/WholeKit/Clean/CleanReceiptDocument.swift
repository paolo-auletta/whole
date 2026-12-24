import Darwin
import Foundation

/// What undo needs to find one trashed item again and put it back. It holds the raw names, so it exists only in the
/// private recovery intent and the private receipt, and never in a log, a reply or an error.
struct CleanReceiptRestore: Codable, Sendable, Equatable {
    let originalPath: String
    let originalParent: DeletionIdentity
    let trashFolder: DeletionIdentity
    /// The actual name in `~/.Trash`.
    let trashName: String
    let object: DeletionIdentity
    /// Of everything inside a folder, right before the move. Nil for a file.
    let contents: NestedContentsDigest?

    /// Throws before anything moves if undo couldn't use it.
    init(
        originalPath: String, originalParent: DeletionIdentity, trashFolder: DeletionIdentity, trashName: String,
        object: DeletionIdentity, contents: NestedContentsDigest?
    ) throws {
        guard try !DeletionPolicy.components(originalPath).isEmpty,
            try DeletionPolicy.components("/" + trashName) == [trashName],
            originalParent.isDirectory, trashFolder.isDirectory,
            object.isDirectory ? contents != nil : object.isFile && contents == nil
        else { throw DeletionFailure.skip("invalid restore details") }
        self.originalPath = originalPath
        self.originalParent = originalParent
        self.trashFolder = trashFolder
        self.trashName = trashName
        self.object = object
        self.contents = contents
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            originalPath: c.decode(String.self, forKey: .originalPath),
            originalParent: c.decode(DeletionIdentity.self, forKey: .originalParent),
            trashFolder: c.decode(DeletionIdentity.self, forKey: .trashFolder),
            trashName: c.decode(String.self, forKey: .trashName),
            object: c.decode(DeletionIdentity.self, forKey: .object),
            contents: c.decodeIfPresent(NestedContentsDigest.self, forKey: .contents))
    }

    enum Check: Sendable, Equatable {
        case present
        case gone(CleanReceiptRestoreState.Reason)
        /// The Trash can't be read, or isn't the recorded folder. That proves nothing about the item.
        case unverifiable
    }

    /// Looks for the item in the Trash by name and identity. Read-only, without following links.
    func check(home: String?) -> Check {
        do {
            guard let home else { return .unverifiable }
            let root = try DeletionFS.home(home)
            let trash = try DeletionFS.walk(root.raw, [".Trash"], device: DeletionFS.identity(root.raw).device)
            return check(in: trash)
        } catch { return .unverifiable }
    }

    func check(in trash: DeletionFD) -> Check {
        do {
            guard try DeletionFS.identity(trash.raw).sameObject(trashFolder) else { return .unverifiable }
            do {
                let found = try DeletionFS.entry(trash.raw, trashName)
                let same = found.sameObject(object) && found.mode & S_IFMT == object.mode & S_IFMT
                return same ? .present : .gone(.replaced)
            } catch DeletionFailure.system(_, ENOENT) { return .gone(.notInTrash) }
        } catch { return .unverifiable }
    }
}

/// One item's result, written after the operations log's and before its recovery intent is cleared.
struct CleanReceiptOutcome: Codable, Sendable, Equatable {
    var itemID: String
    /// The recovery intent's token. Nil when nothing was staged.
    var operationID: String?
    var outcome: CleanReceipt.Item.Outcome
    var reason: CleanRunItem.Reason?
    var recovered: Bool?
    var location: String?
    /// Only with `trashed`.
    var restore: CleanReceiptRestore?
    var unavailableReason: CleanReceiptRestoreState.Reason?

    /// Nil when the result names no item, as for an unreadable recovery record.
    init?(_ result: DeletionResult, disposal: DeletionItem.Disposal, restore: CleanReceiptRestore? = nil) {
        guard let itemID = result.itemID else { return nil }
        self.itemID = itemID
        operationID = result.operationID
        switch result.outcome {
        case .deleted: outcome = .deleted
        case .trashed:
            outcome = .trashed
            self.restore = restore
            unavailableReason = result.unavailableReason
        case .skipped(DeletionWorker.dryRun): outcome = disposal == .trash ? .wouldTrash : .wouldDelete
        case .skipped("restored"), .skipped("at original path"):
            outcome = .skipped
            recovered = true
        case .skipped(let text):
            outcome = .skipped
            reason = .init(skipped: text)
        case .failed:
            outcome = .failed
            reason = .systemError
        case .conflict(let text):
            outcome = .conflict
            // Where it is isn't known, so "kept in staging" would be a guess.
            let isLost = result.location == nil && !text.hasPrefix("disposal interrupted")
            reason = isLost ? .unknown : .init(conflict: text)
            location = result.privateLabel == nil ? result.location : nil
        }
    }

    init(itemID: String, operationID: String? = nil, outcome: CleanReceipt.Item.Outcome) {
        self.itemID = itemID
        self.operationID = operationID
        self.outcome = outcome
    }
}

/// What a run starts with. Every item is listed before any is touched.
struct CleanReceiptStart: Sendable {
    struct Item: Sendable {
        var id: String
        var rule: String
        var path: String
        var privateLabel: String?
        var kind: DeletionItem.Kind
        var disposal: DeletionItem.Disposal
        var estimatedBytes: UInt64?
    }

    var kind = CleanReceipt.Kind.clean
    var runID: String
    var planID: String?
    var sessionID: String?
    var approvalID: String?
    var undoes: String?
    var origin: CleanRunOrigin
    var command: CleanRunCommand?
    var dryRun: Bool
    var items: [Item]
}

extension CleanReceiptStart.Item {
    /// Nil without a plan's item id or a rule: a receipt couldn't name it.
    init?(_ item: DeletionItem) {
        guard let id = item.itemID, let rule = item.rule else { return nil }
        self.init(
            id: id, rule: rule, path: item.path, privateLabel: item.privateLabel, kind: item.kind,
            disposal: item.disposal, estimatedBytes: item.estimatedBytes)
    }
}

extension CleanPrivacy {
    /// Anything but a plain absolute path is private: `..` could lead below a protected root.
    fileprivate func hides(_ path: String) -> Bool {
        (try? DeletionPolicy.components(path)) == nil || isPrivate(path)
    }
}

/// The stored form. A receipt's file is this on one line, then one `Change` per line; a rewrite folds them in.
struct CleanReceiptDocument: Codable, Sendable, Equatable {
    static let currentVersion = 1

    enum Change: Codable, Sendable {
        case outcome(CleanReceiptOutcome, at: Date)
        case finished(at: Date, freeSpaceChange: Int64?)
        case session(String)
    }

    struct Item: Codable, Sendable, Equatable {
        let id: String
        let rule: String
        private(set) var label: String?
        private(set) var path: String?
        let kind: DeletionItem.Kind
        let disposal: CleanPlanItem.Disposal
        let estimatedBytes: UInt64?
        fileprivate(set) var result: CleanReceiptOutcome?
        fileprivate(set) var restore: CleanReceiptRestoreState?

        init(_ item: CleanReceiptStart.Item) {
            id = item.id
            rule = item.rule
            label = item.privateLabel
            path = item.path
            kind = item.kind
            disposal = item.disposal == .trash ? .trash : .delete
            estimatedBytes = item.estimatedBytes.map { min($0, OperationsLogEntry.maxBytes) }
        }

        /// Whatever the caller or the file said: a private item keeps no path but the one in `restore`, and its label
        /// is one of two fixed texts. One with neither path nor label is private too.
        mutating func redact(by privacy: CleanPrivacy) {
            let paths = [path, result?.location, result?.restore?.originalPath].compactMap(\.self)
            guard label != nil || path == nil || paths.contains(where: privacy.hides) else { return }
            label =
                label == CleanSessionStorage.downloadsLabel
                ? CleanSessionStorage.downloadsLabel : CleanSessionStorage.protectedLabel
            path = nil
            result?.location = nil
        }

        var reply: CleanReceipt.Item {
            .init(
                id: id, rule: rule, label: label, path: path, kind: .init(kind), disposal: disposal,
                outcome: result?.outcome ?? .pending, reason: result?.reason, recovered: result?.recovered,
                location: result?.location, estimatedBytes: estimatedBytes, restore: restore)
        }
    }

    let version: Int
    let id: String
    let kind: CleanReceipt.Kind
    let runID: String
    let planID: String?
    private(set) var sessionID: String?
    let approvalID: String?
    let undoes: String?
    let origin: CleanRunOrigin
    let command: CleanRunCommand?
    let dryRun: Bool
    let startedAt: Date
    private(set) var endedAt: Date?
    private(set) var freeSpaceChange: Int64?
    private(set) var items: [Item]

    init(_ start: CleanReceiptStart, id: String, startedAt: Date, privacy: CleanPrivacy) {
        version = Self.currentVersion
        self.id = id
        kind = start.kind
        runID = start.runID
        planID = start.planID
        sessionID = start.sessionID
        approvalID = start.approvalID
        undoes = start.undoes
        origin = start.origin
        command = start.command
        dryRun = start.dryRun
        self.startedAt = startedAt
        items = start.items.map(Item.init)
        redact(by: privacy)
    }

    var isValid: Bool {
        version == Self.currentVersion && kind != .unknown && Set(items.map(\.id)).count == items.count
            && items.allSatisfy { $0.disposal == .trash || $0.disposal == .delete }
    }

    mutating func redact(by privacy: CleanPrivacy) {
        for index in items.indices { items[index].redact(by: privacy) }
    }

    var hasAvailable: Bool { items.contains { $0.restore?.status == .available } }
    /// A recovery intent may still need it.
    var mayHaveIntent: Bool { !dryRun }

    /// Before it's applied or stored: a private item's location goes the way of its path.
    func redacted(_ change: Change, by privacy: CleanPrivacy) -> Change {
        guard case .outcome(var outcome, let date) = change, let location = outcome.location,
            privacy.hides(location) || items.contains(where: { $0.id == outcome.itemID && $0.label != nil })
        else { return change }
        outcome.location = nil
        return .outcome(outcome, at: date)
    }

    /// False when it was already so. An item has one outcome: the first, except that a conflict can still be resolved.
    mutating func apply(_ change: Change) throws -> Bool {
        switch change {
        case .outcome(let new, let date): return try apply(new, at: date)
        case .finished(let date, let change):
            guard endedAt == nil else { return false }
            endedAt = date
            freeSpaceChange = dryRun ? nil : change
        case .session(let id):
            guard sessionID != id else { return false }
            guard sessionID == nil else { throw DeletionFailure.skip("receipt has another session") }
            sessionID = id
        }
        return true
    }

    private mutating func apply(_ new: CleanReceiptOutcome, at date: Date) throws -> Bool {
        guard let index = items.firstIndex(where: { $0.id == new.itemID }), allows(new, for: items[index]) else {
            throw DeletionFailure.skip("outcome doesn't fit the receipt")
        }
        if let old = items[index].result {
            if let before = old.operationID, let now = new.operationID, before != now {
                throw DeletionFailure.skip("outcome of another operation")
            }
            guard old.outcome == .conflict, old != new else { return false }
        }
        switch new.outcome {
        case .deleted: items[index].restore = .init(status: .notRestorable, checkedAt: date)
        case .trashed:
            items[index].restore =
                new.restore == nil
                ? .init(status: .unavailable, reason: new.unavailableReason ?? .detailsMissing, checkedAt: date)
                : .init(status: .available, checkedAt: date)
        default: break
        }
        items[index].result = new
        return true
    }

    private func allows(_ new: CleanReceiptOutcome, for item: Item) -> Bool {
        guard new.restore.map({ new.outcome == .trashed && $0.object.isDirectory == (item.kind == .directory) }) ?? true
        else { return false }
        return switch new.outcome {
        case .deleted: !dryRun && kind == .clean && item.disposal == .delete
        case .trashed: !dryRun && kind == .clean && item.disposal == .trash
        case .restored: !dryRun && kind == .undo
        case .wouldDelete: dryRun && item.disposal == .delete
        case .wouldTrash: dryRun && item.disposal == .trash
        case .skipped, .failed, .conflict: true
        case .pending, .unknown: false
        }
    }

    /// The item is back or can't be put back, so its raw names go too. The run's outcome and bytes stay. False when
    /// it was already so.
    mutating func settleRestore(_ itemID: String, _ status: RestoreSettlement, at date: Date) throws -> Bool {
        guard let index = items.firstIndex(where: { $0.id == itemID }), let old = items[index].restore,
            old.status != .notRestorable
        else { throw DeletionFailure.skip("item was not moved to the Trash") }
        let new: CleanReceiptRestoreState =
            switch status {
            case .restored: .init(status: .restored, checkedAt: date)
            case .unavailable(let reason): .init(status: .unavailable, reason: reason, checkedAt: date)
            }
        guard old.status == .available || old.status == .unavailable && status == .restored else { return false }
        items[index].restore = new
        items[index].result?.restore = nil
        return true
    }

    enum RestoreSettlement: Sendable, Equatable {
        case restored
        case unavailable(CleanReceiptRestoreState.Reason)
    }

    /// Looks for every `available` item. True when a state or its `checkedAt` changed.
    mutating func recheck(at date: Date, _ check: (CleanReceiptRestore) -> CleanReceiptRestore.Check) -> Bool {
        var changed = false
        for index in items.indices where items[index].restore?.status == .available {
            guard let details = items[index].result?.restore else { continue }
            switch check(details) {
            case .present: items[index].restore?.checkedAt = date
            case .gone(let reason):
                items[index].restore = .init(status: .unavailable, reason: reason, checkedAt: date)
                items[index].result?.restore = nil
            case .unverifiable: continue
            }
            changed = true
        }
        return changed
    }

    /// What undo may do with an item.
    enum Eligibility: Sendable, Equatable {
        case available(CleanReceiptRestore)
        case restored
        case notRestorable
        case unavailable(CleanReceiptRestoreState.Reason)
        /// It was never removed or moved, or isn't in this receipt.
        case notMoved
    }

    func eligibility(of itemID: String) -> Eligibility {
        guard let item = items.first(where: { $0.id == itemID }), let state = item.restore else { return .notMoved }
        return switch state.status {
        case .available: item.result?.restore.map(Eligibility.available) ?? .unavailable(.detailsMissing)
        case .restored: .restored
        case .notRestorable: .notRestorable
        case .unavailable, .unknown: .unavailable(state.reason ?? .unknown)
        }
    }

    var summary: CleanReceipt.Summary {
        .init(
            id: id, kind: kind, runID: runID, planID: planID, sessionID: sessionID, approvalID: approvalID,
            undoes: undoes, origin: origin, command: command, dryRun: dryRun, startedAt: startedAt, endedAt: endedAt,
            totals: .init(items.map(\.reply), kind: kind, freeSpaceChange: freeSpaceChange),
            restorableItems: items.count { $0.restore?.status == .available })
    }

    var reply: CleanReceipt { .init(receipt: summary, items: items.map(\.reply), omittedItems: 0) }
}
