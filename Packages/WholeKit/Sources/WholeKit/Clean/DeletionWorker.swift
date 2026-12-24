import Darwin
import Foundation

/// Immutable configuration; work is serialized by DeletionChokepoint's queue, including across actor reentrancy.
final class DeletionWorker: Sendable {
    struct Hooks: Sendable {
        var afterValidation: @Sendable () throws -> Void = {}
        var afterStaging: @Sendable () throws -> Void = {}
        var afterDisposal: @Sendable () throws -> Void = {}
        var beforeRestore: @Sendable () throws -> Void = {}
        var afterRestoreBeside: @Sendable () throws -> Void = {}
        var afterRestoreInPlace: @Sendable () throws -> Void = {}
        var recordWrite: @Sendable () throws -> Void = {}
        var afterRecordPublish: @Sendable () throws -> Void = {}
        var beforeRemoval: @Sendable () throws -> Void = {}
        var beforeUnlink: @Sendable (String) throws -> Void = { _ in }
        /// With each name tried, once the intent that holds it is synced.
        var beforeTrashMove: @Sendable (String) throws -> Void = { _ in }
        var beforeForget: @Sendable () throws -> Void = {}
        var afterForgetUnlink: @Sendable () throws -> Void = {}
        var device: @Sendable (String, Int32) -> Int32 = { _, actual in actual }
    }
    private struct Record: Codable {
        let token: String
        let path: String
        var object: DeletionIdentity
        let parent: DeletionIdentity
        var conflict: Bool = false
        var restoredName: String?
        var planID: String?
        var rule: String?
        var estimatedBytes: UInt64?
        /// Set and synced before the first recursive unlink, so recovery never reports a partial deletion as intact.
        var disposalStarted: Bool?
        /// Synced before any irreversible removal or Trash move.
        var finalStepStarted: Bool?
        var itemID: String?
        var privateLabel: String?
        /// The run's receipt. Recovery completes it before it clears this record. Nil in records from before #109.
        var receiptID: String?
        /// Synced before every attempt to move it to the Trash, with the name of that attempt.
        var restore: CleanReceiptRestore?
    }
    /// Queue-confined progress distinguishes a validation skip from a partial permanent disposal.
    private final class RemovalProgress {
        var removedAny = false
    }
    private struct Storage {
        let directory: DeletionFD
        let objects: DeletionFD
        let records: DeletionFD
    }
    // Internal, not private, only for the `runOwningTool` extension; nothing else outside this file uses them.
    let log: OperationsLogWriter?
    private let receipts: DeletionReceipts?
    let configuredHome: String?
    private var home: String { configuredHome! }
    let gates: DeletionGates
    /// For a removing tool, which no rule runs: only with both gates on.
    var live: Bool { gates.safeDeletion && gates.reviewTrash }
    private let hooks: Hooks
    private let staging: [String]
    static let recordLimit = 65536
    static let recordReserve = 4096

    init(
        home: String?, flavor: Flavor, gates: DeletionGates, hooks: Hooks = .init(), log: OperationsLogWriter? = nil,
        receipts: DeletionReceipts? = nil
    ) {
        self.log = log
        self.receipts = receipts
        self.configuredHome = home
        staging = ["Library", "Application Support", flavor.supportDirectoryName, "DeletionStaging"]
        #if DEBUG
            self.gates = gates
        #else
            self.gates = .shipped
        #endif
        self.hooks = hooks
    }

    /// The one skip that means every check passed.
    static let dryRun = "dry run"
    private static let recoveryUnavailable = DeletionResult.Outcome.conflict("recovery unavailable")

    private func annotate(_ value: DeletionResult, item: DeletionItem) -> DeletionResult {
        var value = value
        value.planID = item.planID
        value.rule = item.rule
        value.estimatedBytes = item.estimatedBytes
        value.itemID = item.itemID
        value.privateLabel = item.privateLabel
        value.disposal = item.disposal
        return value
    }

    func run(_ request: DeletionRunRequest) -> DeletionRun {
        let (items, runID) = (request.items, request.runID)
        // Live or dry as a whole: one item whose gate is off makes every item dry.
        let live = gates.closed(for: items.map(\.disposal)).isEmpty && gates.anyOpen
        var storage: Storage?
        defer { withExtendedLifetime(storage) {} }
        let recorder = DeletionRecorder(log: log, runID: runID)
        func ended(_ results: [DeletionResult], freeSpaceChange: Int64? = nil) -> DeletionRun {
            DeletionRun(
                items: results, freeSpaceChange: freeSpaceChange, logError: recorder.logError, runID: runID,
                dryRun: !live, receiptID: recorder.receipt?.id, receiptError: recorder.receiptError)
        }
        func unavailable(_ item: DeletionItem, _ reason: String) -> DeletionResult {
            annotate(result(.skipped(reason), path: item.path), item: item)
        }
        guard configuredHome != nil else {
            var run = ended(items.map { unavailable($0, DeletionRecorder.logUnavailable) })
            run.logError = DeletionRecorder.logUnavailable
            return run
        }
        guard recorder.append(.start(request, dryRun: !live)) else {
            return ended(items.map { unavailable($0, DeletionRecorder.logUnavailable) })
        }
        var disposalBlocked = false
        if live, !items.isEmpty, let recovered = request.recovered {
            let recovery = loggedRecovery(holding: &storage)
            if recovery.recoveryFailed { disposalBlocked = true }
            recovered(recovery)
        }
        var requireEmpty = live && request.recovered != nil && storage == nil
        if let receipts {
            // Holds an existing staging folder's lock, so no other run's intents change until this receipt exists.
            let pinned = pinnedReceipts(holding: &storage)
            do throws(WholeError) {
                recorder.receipt = try receipts.begin(request, dryRun: !live, pinned: pinned)
            } catch { recorder.receiptError = error }
            if !live { storage = nil }
        }
        let root = try? DeletionFS.home(home)
        let before = live ? root.flatMap { DeletionFS.available($0.raw) } : nil
        var results: [DeletionResult] = []
        for (index, item) in items.enumerated() {
            if let failure = recorder.failure {
                let value = unavailable(item, failure)
                results.append(value)
                _ = recorder.logError == nil && recorder.add(value)
                continue
            }
            var recorded = false
            let report: (DeletionResult) -> Bool = { value in
                recorded = true
                return recorder.add(value)
            }
            let check: DeletionCheck =
                request.stop().map(DeletionCheck.skip)
                ?? (disposalBlocked
                    ? .skip(CleanRunItem.Reason.recoveryFailed.rawValue) : request.waitForCheck(index))
            let disposed: DeletionResult
            switch (check, root) {
            case (.skip(let reason), _): disposed = result(.skipped(reason), path: item.path)
            case (.proceed, nil): disposed = result(.failed("home unavailable"), path: item.path)
            case (.proceed(let kept), let root?):
                var reserved: String?
                defer { if let reserved { request.keepGate?.release(reserved) } }
                disposed = dispose(
                    item, live: live, kept: kept, root: root, receiptID: recorder.receipt?.id, storage: &storage,
                    requireEmpty: &requireEmpty,
                    checkActivity: { staged in
                        let generation = request.keepGate?.generation
                        switch request.waitForCheck(index, activityOnly: true, staged: staged) {
                        case .skip(let reason): throw DeletionFailure.skip(reason)
                        case .proceed(let latest):
                            // A new child keep may be anywhere in the tree we just walked.
                            if staged != nil, reserved == nil, let id = request.sessionID, let generation,
                                let gate = request.keepGate
                            {
                                guard gate.reserve(id, since: generation) else {
                                    throw DeletionFailure.skip(CleanRunItem.Reason.guardUnknown.rawValue)
                                }
                                reserved = id
                            }
                            guard latest == kept else {
                                throw DeletionFailure.skip(CleanRunItem.Reason.guardUnknown.rawValue)
                            }
                        }
                    }, beforeForget: report)
            }
            let value = annotate(disposed, item: item)
            if value.blocksDisposal { disposalBlocked = true }
            // Preserve the actual outcome even when recording it fails after the irreversible filesystem step.
            results.append(value)
            if !recorded { _ = report(value) }
            request.progress(index, value)
        }
        let after = live ? root.flatMap { DeletionFS.available($0.raw) } : nil
        let change = before.flatMap { a in after.map { $0 - a } }
        let summary = OperationsLogEntry.summary(
            ended(results, freeSpaceChange: change), runID: runID, planID: request.planID, origin: request.origin,
            dryRun: !live)
        // A receipt that lacks an outcome never says that its run ended.
        if recorder.append(summary), recorder.receiptError == nil, let receipt = recorder.receipt {
            do throws(WholeError) { try receipt.finish(freeSpaceChange: change) } catch {
                recorder.receiptError = error
            }
        }
        return ended(results, freeSpaceChange: change)
    }

    /// The receipts that recovery intents still name. Nil when that isn't certain, as when another run holds the
    /// staging folder. Only opens it, and keeps its lock in `storage`.
    private func pinnedReceipts(holding storage: inout Storage?) -> Set<String>? {
        do {
            let root = try DeletionFS.home(home)
            if storage == nil {
                storage = try self.storage(root: root, device: DeletionFS.identity(root.raw).device, create: false)
            }
            guard let storage else { return [] }
            var ids = Set<String>()
            // An unpublished intent staged nothing, and behind an unpublished update is the record it updates.
            for token in try DeletionFS.names(storage.records.raw) where !Self.isUnpublished(token) {
                if let id = try readRecord(token, in: storage.records.raw).receiptID { ids.insert(id) }
            }
            return ids
        } catch { return nil }
    }

    /// Drops expired receipts and the names of items no longer in the Trash. It reads the staging folder but restores
    /// nothing, so it runs with the gates off too.
    func maintainReceipts() -> WholeError? {
        guard configuredHome != nil, let receipts else { return nil }
        var storage: Storage?
        defer { withExtendedLifetime(storage) {} }
        let pinned = pinnedReceipts(holding: &storage)
        do throws(WholeError) { try receipts.maintain(pinned: pinned) } catch { return error }
        return nil
    }

    func loggedRecovery() -> DeletionRun {
        var storage: Storage?
        return loggedRecovery(holding: &storage)
    }

    private func loggedRecovery(holding storage: inout Storage?) -> DeletionRun {
        guard configuredHome != nil else {
            return DeletionRun(items: [], freeSpaceChange: nil, logError: DeletionRecorder.logUnavailable)
        }
        let recorder = DeletionRecorder(log: log, runID: UUID().uuidString)
        let runID = recorder.runID
        let root = try? DeletionFS.home(home)
        let before = root.flatMap { DeletionFS.available($0.raw) }
        var started = false
        var skippedReason: String?
        var recoveryFailed = false
        let values = recover(
            recorder, holding: &storage, recoveryFailed: &recoveryFailed,
            start: { count in
                started = true
                return recorder.append(.init(recordedAt: Date(), runID: runID, itemCount: count, kind: "start"))
            },
            skipped: { skippedReason = $0 })
        let after = root.flatMap { DeletionFS.available($0.raw) }
        var run = DeletionRun(
            items: values, freeSpaceChange: before.flatMap { a in after.map { $0 - a } }, logError: recorder.logError,
            skippedReason: skippedReason, runID: runID,
            recoveryFailed: recoveryFailed
                || values.contains {
                    $0.blocksDisposal || $0.outcome == Self.recoveryUnavailable
                        || $0.outcome == .conflict("unreadable recovery record")
                        || $0.outcome == .conflict("unrecorded staged object")
                },
            receiptError: recorder.receiptError ?? recorder.unusableReceipt)
        if started, !recorder.append(.summary(run, runID: runID)) { run.logError = recorder.logError }
        return run
    }

    private func result(_ outcome: DeletionResult.Outcome, path: String, item: DeletionItem? = nil) -> DeletionResult {
        DeletionResult(
            path: path, outcome: outcome, deletedBytes: outcome == .deleted ? item?.estimatedBytes ?? 0 : 0,
            trashedBytes: outcome == .trashed ? item?.estimatedBytes ?? 0 : 0)
    }

    private func dispose(
        _ item: DeletionItem, live: Bool, kept: CleanKept, root: DeletionFD, receiptID: String?,
        storage runStorage: inout Storage?, requireEmpty: inout Bool, checkActivity: (String?) throws -> Void,
        beforeForget: (DeletionResult) -> Bool = { _ in true }
    ) -> DeletionResult {
        let timing = cleanTiming.beginInterval("Dispose item", id: cleanTiming.makeSignpostID())
        defer { cleanTiming.endInterval("Dispose item", timing) }
        func outcome(_ value: DeletionResult.Outcome) -> DeletionResult {
            result(value, path: item.path, item: item)
        }
        do {
            let (parts, parent, identity, device) = try locate(item, root: root)
            let name = parts.last!
            guard try kept.isEmpty || !kept.isItem(DeletionFS.info(parent.raw, name), item.path) else {
                throw DeletionFailure.skip(CleanRunItem.Reason.dismissed.rawValue)
            }
            // Preflight every descendant before any unlink. Symlinks are leaves and are never followed.
            if identity.isDirectory {
                try validateContents(item, parent: parent.raw, name: name, device: device, kept: kept)
            }
            // Dry runs say so too, and it's found before anything is staged.
            if item.disposal == .trash, (try? walk(root.raw, [".Trash"], device: device)) == nil {
                throw DeletionFailure.skip(CleanRunItem.Reason.trashUnavailable.rawValue)
            }
            guard live else { try checkActivity(nil); return outcome(.skipped(Self.dryRun)) }
            if runStorage == nil { runStorage = try storage(root: root, device: device) }
            guard let storage = runStorage else {
                throw DeletionFailure.skip("staging unavailable")
            }
            // If staging did not exist during recovery, another process could have created it since.
            // Verify it is still empty under our lock before publishing this run's first intent.
            if requireEmpty {
                guard try DeletionFS.names(storage.records.raw).isEmpty,
                    try DeletionFS.names(storage.objects.raw).isEmpty
                else { throw DeletionFailure.skip(CleanRunItem.Reason.recoveryFailed.rawValue) }
                requireEmpty = false
            }
            var record = Record(
                token: UUID().uuidString, path: item.path, object: identity,
                parent: try DeletionFS.identity(parent.raw), planID: item.planID, rule: item.rule,
                estimatedBytes: item.estimatedBytes, itemID: item.itemID, privateLabel: item.privateLabel,
                receiptID: receiptID)
            // The intent and its directory entry are durable before the staging rename.
            var published = false
            var tempLeftBehind = false
            do {
                try write(
                    record, to: storage.records.raw, create: true,
                    // For the path again, in the restore details.
                    reserve: item.disposal == .trash ? JSONEncoder().encode(item.path).count : 0,
                    published: &published, tempLeftBehind: &tempLeftBehind)
            } catch DeletionFailure.skip(let reason) {
                return outcome(.skipped(reason))
            } catch {
                var value = annotate(outcome(.failed(DeletionFailure.text(error))), item: item)
                if published {
                    value.operationID = record.token
                    if !beforeForget(value) || !clearIntent(record, storage: storage) {
                        value.blocksDisposal = true
                    }
                } else if tempLeftBehind {
                    value.blocksDisposal = true
                }
                return value
            }
            do {
                try hooks.afterValidation()
                try checkActivity(nil)
                try validatePlacement(parent.raw, root: root.raw, parts: Array(parts.dropLast()), device: device)
                try DeletionFS.rename(parent.raw, name, storage.objects.raw, record.token)
            } catch DeletionFailure.interrupted {
                // Crash seam before the rename: recovery must recognize that the object never moved.
                var value = outcome(.conflict("interrupted before staging"))
                value.location = item.path
                value.operationID = record.token
                return value
            } catch {
                var value: DeletionResult
                if case DeletionFailure.skip(let reason) = error {
                    value = annotate(outcome(.skipped(reason)), item: item)
                } else {
                    value = annotate(outcome(.failed(DeletionFailure.text(error))), item: item)
                }
                value.operationID = record.token
                if beforeForget(value), !clearIntent(record, storage: storage) {
                    value.blocksDisposal = true
                }
                return value
            }
            let removal = RemovalProgress()
            var disposed = false
            func afterDisposalFailure() -> DeletionResult {
                var value = outcome(.conflict("disposal sync incomplete"))
                value.operationID = record.token
                value.blocksDisposal = true
                return value
            }
            do {
                let moved = try DeletionFS.entry(storage.objects.raw, record.token)
                if !moved.sameObject(record.object) {
                    // The last name changed before staging. Bind rollback to the object we actually moved,
                    // durably, so recovery cannot confuse it with an unrelated object under the same token.
                    record.object = moved
                    try write(record, to: storage.records.raw, create: false)
                    throw DeletionFailure.skip("staged item changed")
                }
                try DeletionFS.sync(parent.raw)
                try DeletionFS.sync(storage.objects.raw)
                try hooks.afterStaging()
                let staged = try DeletionFS.entry(storage.objects.raw, record.token)
                guard staged.matches(item) else { throw DeletionFailure.skip("staged item changed") }
                var inside: [NestedContentsDigest.Entry] = []
                if staged.isDirectory {
                    try validateContents(
                        item, parent: storage.objects.raw, name: record.token, device: device, kept: kept
                    ) {
                        path, folder, name in
                        guard item.disposal == .trash, path != item.path else { return }
                        guard
                            let entry = try NestedContentsDigest.Entry(path: path, info: DeletionFS.info(folder, name))
                        else { throw DeletionFailure.skip("unsupported file kind") }
                        inside.append(entry)
                    }
                }
                // Recheck after the preflight too, so non-regenerating directory additions cause rollback.
                guard try DeletionFS.entry(storage.objects.raw, record.token).matches(item) else {
                    throw DeletionFailure.skip("staged item changed")
                }
                func finalCheck() throws {
                    try checkActivity(stagingLocation(record.token))
                    // Activity and keep checks can suspend for seconds. Validate again against the plan.
                    if staged.isDirectory {
                        try validateContents(
                            item, parent: storage.objects.raw, name: record.token, device: device, kept: kept)
                    }
                    guard try DeletionFS.entry(storage.objects.raw, record.token).matches(item) else {
                        throw DeletionFailure.skip("staged item changed")
                    }
                }
                switch item.disposal {
                case .permanently:
                    try hooks.beforeRemoval()
                    record.finalStepStarted = true
                    if item.kind == .directory { record.disposalStarted = true }
                    try write(record, to: storage.records.raw, create: false)
                    let rootEntry = DeletionItem.ContentsEntry(
                        path: item.path, device: item.device, inode: item.inode,
                        modifiedSeconds: item.modifiedSeconds, modifiedNanoseconds: item.modifiedNanoseconds)
                    let allowed =
                        !item.isFrozen && item.kind == .directory ? nil : Set((item.contents ?? []) + [rootEntry])
                    try finalCheck()
                    _ = try inspect(
                        storage.objects.raw, record.token, path: item.path, device: device, remove: true,
                        budget: WalkBudget(.max),
                        allowed: allowed, progress: removal, expectedRoot: item)
                    disposed = true
                    try hooks.afterDisposal()
                case .trash:
                    let trash = try walk(root.raw, [".Trash"], device: device)
                    let folder = try DeletionFS.identity(trash.raw)
                    let contents = staged.isDirectory ? try Self.digest(inside, of: item.path) : nil
                    record.finalStepStarted = true
                    func intend(_ trashName: String) throws {
                        record.restore = try CleanReceiptRestore(
                            originalPath: item.path, originalParent: record.parent, trashFolder: folder,
                            trashName: trashName, object: staged, contents: contents)
                        try write(record, to: storage.records.raw, create: false)
                        try hooks.beforeTrashMove(trashName)
                        try finalCheck()
                        try validatePlacement(trash.raw, root: root.raw, parts: [".Trash"], device: device)
                    }
                    try intend(name)
                    do {
                        try DeletionFS.rename(storage.objects.raw, record.token, trash.raw, name)
                    } catch DeletionFailure.system(_, let code) where code == EEXIST {
                        _ = try moveBeside(
                            storage.objects.raw, record.token, to: trash.raw, original: name, marker: "Whole",
                            beforeRename: intend)
                    }
                    disposed = true
                    try hooks.afterDisposal()
                    try DeletionFS.sync(trash.raw)
                }
                try DeletionFS.sync(storage.objects.raw)
                var final = annotate(outcome(item.disposal == .permanently ? .deleted : .trashed), item: item)
                final.operationID = record.token
                final.restore = record.restore
                if beforeForget(final), !clearIntent(record, storage: storage) {
                    final.blocksDisposal = true
                }
                return final
            } catch DeletionFailure.interrupted {
                if disposed { return afterDisposalFailure() }
                // Test crash seam: deliberately leave a durable intent and the staged object for a new worker.
                var value = outcome(.conflict("interrupted; staged for recovery"))
                value.location = verifiedStagingLocation(record, storage: storage)
                value.operationID = record.token
                return value
            } catch {
                if disposed { return afterDisposalFailure() }
                // In a live run the progress is known exactly; the durable marker is for crash recovery.
                var isCleared = true
                if !removal.removedAny, record.disposalStarted != nil || record.finalStepStarted != nil {
                    record.disposalStarted = nil
                    record.finalStepStarted = nil
                    record.restore = nil
                    // Durable too: if this outcome can't be logged, recovery must not report an intact object as partial.
                    isCleared = (try? write(record, to: storage.records.raw, create: false)) != nil
                }
                func mapRestored(_ restored: DeletionResult) -> DeletionResult {
                    if removal.removedAny, case .conflict(let reason) = restored.outcome {
                        var conflict = recoveryResult(
                            .conflict(reason + ": " + DeletionFailure.text(error)), record: record,
                            location: restored.location)
                        conflict.blocksDisposal = restored.blocksDisposal
                        return conflict
                    }
                    if case .skipped = restored.outcome {
                        var value: DeletionResult
                        if case DeletionFailure.skip(let reason) = error {
                            value = annotate(outcome(.skipped(reason)), item: item)
                        } else {
                            value = annotate(outcome(.failed(DeletionFailure.text(error))), item: item)
                        }
                        value.operationID = record.token
                        value.blocksDisposal = restored.blocksDisposal
                        return value
                    }
                    return restored
                }
                let restored = restore(
                    record, storage: storage, root: root, device: device, finalStepStored: !isCleared
                ) { restored in
                    beforeForget(mapRestored(restored))
                }
                return mapRestored(restored)
            }
        } catch DeletionFailure.skip(let reason) {
            return outcome(.skipped(reason))
        } catch {
            return outcome(.failed(DeletionFailure.text(error)))
        }
    }

    /// The item through a no-follow walk from home, if the policy allows it and it's still the planned object.
    private func locate(_ item: DeletionItem, root: DeletionFD) throws -> (
        parts: [String], parent: DeletionFD, identity: DeletionIdentity, device: Int32
    ) {
        let parts = try DeletionPolicy.relative(item.path, home: home)
        let device = try DeletionFS.identity(root.raw).device
        guard item.device == device else { throw DeletionFailure.skip("second volume") }
        let parent: DeletionFD
        let identity: DeletionIdentity
        do {
            parent = try walk(root.raw, Array(parts.dropLast()), device: device)
            let info = try DeletionFS.info(parent.raw, parts.last!)
            try Self.checkFlags(info.st_flags)
            identity = DeletionIdentity(info)
        } catch DeletionFailure.system(_, ENOENT) { throw DeletionFailure.skip("item missing") }
        guard hooks.device(item.path, identity.device) == device else { throw DeletionFailure.skip("second volume") }
        guard identity.matches(item) else { throw DeletionFailure.skip("item changed") }
        return (parts, parent, identity, device)
    }

    /// Read-only: `locate` and `inspect`, the checks disposal makes before it stages anything.
    func examine(_ request: DeletionExamination.Request, stop: ReadStop)
        -> Result<DeletionExamination, DeletionExamination.Failure>
    {
        guard configuredHome != nil else { return .failure(.incomplete) }
        let item = request.item
        var result = DeletionExamination(contents: request.snapshotLimit == nil ? nil : [])
        result.entryLimit = request.entryLimit
        var entries = 0
        do {
            let root = try DeletionFS.home(home)
            let (parts, parent, _, device) = try locate(item, root: root)
            _ = try inspect(
                parent.raw, parts.last!, path: item.path, device: device, remove: false,
                budget: WalkBudget(request.entryLimit, removing: item.disposal == .permanently), collectContents: false
            ) { path, folder, name, info in
                guard !stop.isSet else { throw DeletionExamination.Failure.incomplete }
                entries += 1
                guard entries <= request.entryLimit else { throw DeletionExamination.Failure.tooLarge }
                result.count(name, in: folder, info: info)
                if !item.isFrozen { result.cacheStamp.add(path, info) }
                // The item itself is the planner's to compare: what moved there is shown again.
                if path != item.path, request.kept.isInside(info, path) { result.containsKept = true }
                // The root's identity is the item's own. A partial snapshot is never returned, only the size.
                guard let limit = request.snapshotLimit, path != item.path else { return }
                if entries - 1 > limit { result.contents = nil }
                result.contents?.append(
                    .init(
                        path: path, device: info.st_dev, inode: info.st_ino,
                        modifiedSeconds: Int64(info.st_mtimespec.tv_sec),
                        modifiedNanoseconds: Int64(info.st_mtimespec.tv_nsec)))
            }
            _ = try locate(item, root: root)
            return .success(result)
        } catch let failure as DeletionExamination.Failure {
            return .failure(failure)
        } catch DeletionFailure.skip(let reason) {
            return .failure(.init(reason))
        } catch { return .failure(.incomplete) }
    }

    func trashIsAvailable() -> Bool {
        guard configuredHome != nil, let root = try? DeletionFS.home(home),
            let device = try? DeletionFS.identity(root.raw).device
        else { return false }
        return (try? walk(root.raw, [".Trash"], device: device)) != nil
    }

    private static func digest(_ entries: [NestedContentsDigest.Entry], of path: String) throws -> NestedContentsDigest
    {
        do { return try NestedContentsDigest(root: path, entries: entries) } catch {
            throw DeletionFailure.skip("contents can't be recorded")
        }
    }

    private func validateContents(
        _ item: DeletionItem, parent: Int32, name: String, device: Int32, kept: CleanKept,
        visit: ((_ path: String, _ parent: Int32, _ name: String) throws -> Void)? = nil
    )
        throws
    {
        var stamp = DeletionExamination.CacheStamp()
        let actual = try inspect(
            parent, name, path: item.path, device: device, remove: false,
            budget: WalkBudget(item.entryLimit, removing: item.disposal == .permanently), collectContents: item.isFrozen
        ) { path, folder, name, info in
            if path != item.path, !kept.isEmpty, kept.isInside(info, path) {
                throw DeletionFailure.skip(CleanRunItem.Reason.containsKept.rawValue)
            }
            if item.cacheStamp != nil { stamp.add(path, info) }
            try visit?(path, folder, name)
        }
        if let expected = item.cacheStamp, stamp != expected { throw DeletionFailure.skip("directory changed") }
        if item.isFrozen {
            guard let expected = item.contents,
                actual.sorted(by: DeletionItem.ContentsEntry.pathPrecedes)
                    == expected.sorted(by: DeletionItem.ContentsEntry.pathPrecedes)
            else { throw DeletionFailure.skip("directory contents changed or missing snapshot") }
        }
    }

    func contentsSnapshot(of path: String) -> [DeletionItem.ContentsEntry]? {
        guard configuredHome != nil else { return nil }
        do {
            let parts = try DeletionPolicy.relative(path, home: home)
            let root = try DeletionFS.home(home)
            let device = try DeletionFS.identity(root.raw).device
            let parent = try walk(root.raw, Array(parts.dropLast()), device: device)
            let name = parts.last!
            guard try DeletionFS.entry(parent.raw, name).isDirectory else { return nil }
            return try inspect(parent.raw, name, path: path, device: device, remove: false)
        } catch { return nil }
    }

    static func checkFlags(_ flags: UInt32, removing: Bool = true) throws {
        if flags & UInt32(SF_DATALESS) != 0 { throw DeletionFailure.skip("not downloaded") }
        if removing
            && flags & UInt32(UF_IMMUTABLE | SF_IMMUTABLE | UF_APPEND | SF_APPEND | SF_NOUNLINK | SF_RESTRICTED) != 0
        {
            throw DeletionFailure.skip("immutable entry")
        }
    }

    /// Check through held directory handles. No mount or Never subtree is entered.
    /// Bundle ancestors of the planned item were checked at entry; bundles within it are permitted.
    private final class WalkBudget {
        var remaining: Int
        let removing: Bool
        init(_ limit: Int = CleanPlanLimits().itemEntries, removing: Bool = true) {
            remaining = limit
            self.removing = removing
        }
    }

    private func inspect(
        _ parent: Int32, _ name: String, path: String, device: Int32, remove: Bool, budget: WalkBudget = WalkBudget(),
        depth: Int = 0,
        collectContents: Bool = true, allowed: Set<DeletionItem.ContentsEntry>? = nil, progress: RemovalProgress? = nil,
        expectedRoot: DeletionItem? = nil,
        visit: ((_ path: String, _ parent: Int32, _ name: String, _ info: stat) throws -> Void)? = nil
    ) throws -> [DeletionItem.ContentsEntry] {
        guard depth <= 256, budget.remaining > 0 else { throw DeletionFailure.skip("tooLarge") }
        budget.remaining -= 1
        _ = try DeletionPolicy.relative(path, home: home, checkingBundleAncestors: false)
        let info = try DeletionFS.info(parent, name)
        try Self.checkFlags(info.st_flags, removing: depth == 0 || budget.removing)
        let before = DeletionIdentity(info)
        if let expectedRoot, !before.matches(expectedRoot) { throw DeletionFailure.skip("staged item changed") }
        guard hooks.device(path, before.device) == device else {
            throw DeletionFailure.skip("mount point")
        }
        if let allowed {
            let current = DeletionItem.ContentsEntry(
                path: path, device: before.device, inode: before.inode,
                modifiedSeconds: before.seconds, modifiedNanoseconds: before.nanoseconds)
            guard allowed.contains(current) else { throw DeletionFailure.skip("unplanned or changed descendant") }
        }
        try visit?(path, parent, name, info)
        var finalExpected = before
        var contents: [DeletionItem.ContentsEntry] = []
        if before.isDirectory {
            let directory = try DeletionFD(openat(parent, name, DeletionFS.directoryFlags))
            guard try DeletionFS.identity(directory.raw).sameObject(before) else {
                throw DeletionFailure.skip("directory changed")
            }
            let children = try DeletionFS.names(directory.raw, limit: budget.remaining)
            if budget.removing && !children.isEmpty && faccessat(directory.raw, ".", W_OK | X_OK, 0) != 0 {
                throw DeletionFailure.skip("directory not writable")
            }
            for child in children {
                let childPath = path + "/" + child
                if !remove && collectContents {
                    let identity = try DeletionFS.entry(directory.raw, child)
                    contents.append(
                        .init(
                            path: childPath, device: identity.device, inode: identity.inode,
                            modifiedSeconds: identity.seconds, modifiedNanoseconds: identity.nanoseconds))
                }
                let descendants = try inspect(
                    directory.raw, child, path: childPath, device: device, remove: remove, budget: budget,
                    depth: depth + 1,
                    collectContents: collectContents, allowed: allowed,
                    progress: progress, visit: visit)
                if !remove && collectContents { contents += descendants }
                // Our own child unlink changes this directory's mtime.
                if remove { finalExpected = try DeletionFS.identity(directory.raw) }
            }
        } else if !before.isFile && before.mode & S_IFMT != S_IFLNK {
            throw DeletionFailure.skip("unsupported file kind")
        }
        if remove {
            try hooks.beforeUnlink(path)
            let final = try DeletionFS.entry(parent, name)
            guard final.sameObject(before),
                allowed == nil
                    || final.seconds == finalExpected.seconds && final.nanoseconds == finalExpected.nanoseconds
            else {
                throw DeletionFailure.skip("entry changed during disposal")
            }
            guard unlinkat(parent, name, before.isDirectory ? AT_REMOVEDIR : 0) == 0 else {
                throw DeletionFailure.system("unlinkat", errno)
            }
            progress?.removedAny = true
        }
        return contents
    }

    private func walk(_ root: Int32, _ parts: [String], device: Int32) throws -> DeletionFD {
        try DeletionFS.walk(root, parts, device: device, basePath: home, deviceForPath: hooks.device)
    }

    private func validatePlacement(_ parent: Int32, root: Int32, parts: [String], device: Int32) throws {
        guard let reopened = try? walk(root, parts, device: device),
            let expected = try? DeletionFS.identity(reopened.raw),
            let held = try? DeletionFS.identity(parent), expected.sameObject(held)
        else { throw DeletionFailure.skip("parent moved") }
        // A move after this check remains possible; the user-account threat model accepts that residual race.
    }

    /// Reuse disposal's no-follow staging setup and its exact flavor lock.
    func owningToolLock() throws -> DeletionFD? {
        guard let configuredHome else { throw DeletionFailure.skip("home unavailable") }
        let root = try DeletionFS.home(configuredHome)
        return try storage(root: root, device: DeletionFS.identity(root.raw).device)?.directory
    }

    private func storage(root: DeletionFD, device: Int32, create: Bool = true) throws -> Storage? {
        // Recovery only opens existing staging; applying an item may create the private subtree.
        func privateDirectory(_ parent: Int32, _ name: String, path: String, privateMode: Bool = true) throws
            -> DeletionFD
        {
            if create, mkdirat(parent, name, 0o700) != 0 && errno != EEXIST {
                throw DeletionFailure.system("mkdirat", errno)
            }
            let named = try DeletionFS.entry(parent, name)
            let fd = try DeletionFD(openat(parent, name, DeletionFS.directoryFlags))
            let opened = try DeletionFS.identity(fd.raw)
            var info = stat()
            guard fstat(fd.raw, &info) == 0, info.st_uid == getuid(), opened.sameObject(named),
                opened.device == device, hooks.device(path, opened.device) == device,
                (!privateMode || opened.mode & 0o777 == 0o700)
            else { throw DeletionFailure.skip("unsafe staging directory") }
            if create { try DeletionFS.sync(parent) }
            return fd
        }
        let stagingPath = home + "/" + staging.joined(separator: "/")
        let directory: DeletionFD
        do {
            let applicationSupport = try walk(root.raw, Array(staging.prefix(2)), device: device)
            let support = try privateDirectory(
                applicationSupport.raw, staging[2], path: home + "/" + staging.prefix(3).joined(separator: "/"),
                privateMode: false)
            directory = try privateDirectory(support.raw, staging.last!, path: stagingPath)
        } catch DeletionFailure.system(_, let code) where !create && code == ENOENT {
            return nil
        }
        if let code = directory.lockExclusive() {
            if code == EWOULDBLOCK { throw DeletionFailure.skip("another clean is running") }
            throw DeletionFailure.system("lock staging", code)
        }
        func child(_ name: String) throws -> DeletionFD? {
            do {
                return try privateDirectory(directory.raw, name, path: stagingPath + "/" + name)
            } catch DeletionFailure
                .system(_, let code) where !create && code == ENOENT
            { return nil }
        }
        let objects = try child("Objects")
        let records = try child("Records")
        if let objects, let records { return Storage(directory: directory, objects: objects, records: records) }
        // A crash during first-time setup: no intent exists without Records, and an empty Objects holds nothing.
        if records == nil, try objects.map({ try DeletionFS.names($0.raw).isEmpty }) ?? true { return nil }
        throw DeletionFailure.skip("incomplete staging")
    }

    private func worstLogEntryBytes(for record: Record) throws -> Int {
        let encoder = WholeJSON.makeEncoder()
        let parent = (record.path as NSString).deletingLastPathComponent
        let locations = [stagingLocation(record.token), parent + "/" + String(repeating: "\"", count: 255)]
        let reason = String(repeating: "\"", count: 256)
        return try locations.map { location in
            try encoder.encode(
                OperationsLogEntry(
                    recordedAt: Date(), runID: UUID().uuidString, kind: "item", planID: record.planID,
                    rule: record.rule, itemID: record.itemID, label: record.privateLabel,
                    operationID: record.token, path: record.path,
                    estimatedBytes: min(record.estimatedBytes ?? 0, OperationsLogEntry.maxBytes),
                    outcome: "conflict", reason: reason, location: location)
            ).count + 1
        }.max() ?? 0
    }

    private func write(_ record: Record, to directory: Int32, create: Bool, reserve: Int = 0) throws {
        var published = false
        var tempLeftBehind = false
        try write(
            record, to: directory, create: create, reserve: reserve,
            published: &published, tempLeftBehind: &tempLeftBehind)
    }

    private func write(
        _ record: Record, to directory: Int32, create: Bool, reserve: Int = 0,
        published: inout Bool, tempLeftBehind: inout Bool
    ) throws {
        let data = try JSONEncoder().encode(record)
        // Recovery reads at most `recordLimit`; a new intent keeps room for what later steps add.
        guard data.count + (create ? Self.recordReserve + reserve : 0) <= Self.recordLimit else {
            throw DeletionFailure.skip("path too long for a recovery record")
        }
        if create, try worstLogEntryBytes(for: record) > OperationsLogWriter.entryLimit {
            throw DeletionFailure.skip("path too long for operations log")
        }
        // Always written under a temporary name and published by rename, so a crash never leaves a partial record.
        let name = record.token + ".update-" + UUID().uuidString
        let fd = try DeletionFD(openat(directory, name, O_WRONLY | O_CLOEXEC | O_NOFOLLOW | O_CREAT | O_EXCL, 0o600))
        do {
            try data.withUnsafeBytes { bytes in
                var offset = 0
                while offset < bytes.count {
                    let count = Darwin.write(fd.raw, bytes.baseAddress! + offset, bytes.count - offset)
                    if count < 0 && errno == EINTR { continue }
                    guard count > 0 else { throw DeletionFailure.system("write record", errno) }
                    offset += count
                }
            }
            try hooks.recordWrite()
            try DeletionFS.sync(fd.raw)
            if create {
                // A new intent never replaces an existing record.
                try DeletionFS.rename(directory, name, directory, record.token)
            } else {
                // Atomic replacement of metadata only, never of a user object or destination.
                guard renameat(directory, name, directory, record.token) == 0 else {
                    throw DeletionFailure.system("update recovery record", errno)
                }
            }
            published = true
            try hooks.afterRecordPublish()
            try DeletionFS.sync(directory)
        } catch {
            // Never leave an incomplete record or an unpublished update behind for recovery to misread.
            if !published, unlinkat(directory, name, 0) != 0, errno != ENOENT {
                tempLeftBehind = true
            }
            throw error
        }
    }

    private func forget(_ record: Record, storage: Storage) throws {
        guard unlinkat(storage.records.raw, record.token, 0) == 0 else {
            throw DeletionFailure.system("remove recovery record", errno)
        }
        try hooks.afterForgetUnlink()
        try DeletionFS.sync(storage.records.raw)
    }

    /// Removes and syncs a completed intent record. False means staging cleanup failed and no further disposal may start.
    private func clearIntent(_ record: Record, storage: Storage) -> Bool {
        do {
            try hooks.beforeForget()
            try forget(record, storage: storage)
            return true
        } catch {
            return false
        }
    }

    /// Each attempt is exclusive. Truncate only the stem and only at Unicode scalar boundaries.
    private func moveBeside(
        _ source: Int32, _ token: String, to destination: Int32, original: String, marker: String,
        beforeRename: (String) throws -> Void = { _ in }
    )
        throws -> String
    {
        let limit = fpathconf(destination, _PC_NAME_MAX)
        let extensionPart = (original as NSString).pathExtension
        var tail = extensionPart.isEmpty ? "" : "." + extensionPart
        var stem = tail.isEmpty ? original : String(original.dropLast(tail.count))
        for _ in 0..<32 {
            let markerSuffix =
                marker == "restored by Whole"
                ? " (restored by Whole) " + UUID().uuidString
                : " (" + marker + " " + UUID().uuidString + ")"
            if markerSuffix.utf8.count + tail.utf8.count > limit {
                tail = ""
                stem = original
            }
            let suffix = markerSuffix + tail
            guard limit >= suffix.utf8.count else { throw DeletionFailure.skip("collision name limit unavailable") }
            var prefix = ""
            for scalar in stem.unicodeScalars {
                let next = String(scalar)
                if prefix.utf8.count + next.utf8.count + suffix.utf8.count > limit { break }
                prefix += next
            }
            let candidate = prefix + suffix
            try beforeRename(candidate)
            do {
                try DeletionFS.rename(source, token, destination, candidate)
                return candidate
            } catch DeletionFailure.system(_, let code) where code == EEXIST { continue }
        }
        throw DeletionFailure.skip("collision retry limit")
    }

    private func verifiedStagingLocation(_ record: Record, storage: Storage) -> String? {
        guard let root = try? DeletionFS.home(home),
            let objects = try? walk(root.raw, staging + ["Objects"], device: record.object.device),
            let held = try? DeletionFS.identity(storage.objects.raw),
            (try? DeletionFS.identity(objects.raw))?.sameObject(held) == true,
            (try? DeletionFS.entry(objects.raw, record.token))?.sameObject(record.object) == true
        else { return nil }
        return stagingLocation(record.token)
    }

    private func stagingLocation(_ token: String) -> String {
        home + "/" + staging.joined(separator: "/") + "/Objects/" + token
    }

    private func recoveryResult(_ outcome: DeletionResult.Outcome, record: Record, location: String? = nil)
        -> DeletionResult
    {
        let bytes = record.estimatedBytes ?? 0
        var value = DeletionResult(
            path: record.path, outcome: outcome, deletedBytes: outcome == .deleted ? bytes : 0,
            trashedBytes: outcome == .trashed ? bytes : 0)
        value.planID = record.planID
        value.rule = record.rule
        value.operationID = record.token
        value.estimatedBytes = record.estimatedBytes
        value.itemID = record.itemID
        value.privateLabel = record.privateLabel
        value.location = location
        return value
    }

    /// `finalStepStored` says that the stored record still has a final step which `record` no longer does.
    private func restore(
        _ record: Record, storage: Storage, root: DeletionFD, device: Int32, finalStepStored: Bool = false,
        beforeForget: (DeletionResult) -> Bool = { _ in true }
    ) -> DeletionResult {
        let stagedIdentity = try? DeletionFS.entry(storage.objects.raw, record.token)
        var location: String? = stagedIdentity?.sameObject(record.object) == true ? stagingLocation(record.token) : nil
        func outcome(_ value: DeletionResult.Outcome) -> DeletionResult {
            recoveryResult(value, record: record, location: location)
        }
        func failedRestore(_ reason: String) -> DeletionResult {
            // The entry can change while an intent is synced or a rename is attempted.
            if location == stagingLocation(record.token) {
                location = verifiedStagingLocation(record, storage: storage)
            }
            var value = outcome(.conflict(location == nil ? "original location unknown" : reason))
            value.blocksDisposal = true
            return value
        }
        let besideMessage =
            record.disposalStarted == true
            ? "disposal interrupted; remaining object restored beside occupied name"
            : "original name occupied; restored beside it"
        func restoredOutcome() -> DeletionResult {
            record.disposalStarted == true
                ? outcome(.conflict("disposal interrupted; remaining object restored"))
                : outcome(.skipped("restored"))
        }
        var restoredBeside = false
        // After a successful rename back, a later sync failure must not misreport the object's location.
        var restoredInPlace = false
        var conflict = record
        conflict.conflict = true
        do {
            let parts = try DeletionPolicy.relative(record.path, home: home)
            let reopenedRoot = try DeletionFS.home(home)
            guard try DeletionFS.identity(reopenedRoot.raw).sameObject(DeletionFS.identity(root.raw)) else {
                throw DeletionFailure.skip("home replaced")
            }
            let parent = try walk(reopenedRoot.raw, Array(parts.dropLast()), device: device)
            guard try DeletionFS.identity(parent.raw).sameObject(record.parent) else {
                throw DeletionFailure.skip("original parent replaced")
            }
            let staged = try DeletionFS.entry(storage.objects.raw, record.token)
            guard staged.sameObject(record.object), staged.device == device,
                hooks.device(home + "/" + staging.joined(separator: "/") + "/Objects/" + record.token, staged.device)
                    == device
            else { throw DeletionFailure.skip("staged identity mismatch") }
            let name = parts.last!
            if record.receiptID != nil, finalStepStored || record.finalStepStarted == true {
                // Stored first: an object that's neither staged nor here then always means its final step was done.
                conflict.finalStepStarted = nil
                conflict.restore = nil
                var intact = conflict
                intact.conflict = record.conflict
                try write(intact, to: storage.records.raw, create: false)
            }
            func validateRestore() throws {
                try hooks.beforeRestore()
                try validatePlacement(
                    parent.raw, root: reopenedRoot.raw, parts: Array(parts.dropLast()), device: device)
                let current = try DeletionFS.entry(storage.objects.raw, record.token)
                guard current.sameObject(record.object), current.device == device else {
                    throw DeletionFailure.skip("staged identity mismatch")
                }
            }
            do {
                try validateRestore()
                try DeletionFS.rename(storage.objects.raw, record.token, parent.raw, name)
                restoredInPlace = true
                location = record.path
                try hooks.afterRestoreInPlace()
            } catch DeletionFailure.system(_, let code) where code == EEXIST {
                let alternate = try moveBeside(
                    storage.objects.raw, record.token, to: parent.raw, original: name, marker: "restored by Whole",
                    beforeRename: { candidate in
                        conflict.restoredName = candidate
                        try write(conflict, to: storage.records.raw, create: false)
                        try validateRestore()
                    })
                restoredBeside = true
                location = (record.path as NSString).deletingLastPathComponent + "/" + alternate
                try hooks.afterRestoreBeside()
                try DeletionFS.sync(parent.raw)
                try DeletionFS.sync(storage.objects.raw)
                return outcome(.conflict(besideMessage))
            }
            try DeletionFS.sync(parent.raw)
            try DeletionFS.sync(storage.objects.raw)
            var final = restoredOutcome()
            if beforeForget(final), !clearIntent(record, storage: storage) {
                final.blocksDisposal = true
            }
            return final
        } catch DeletionFailure.interrupted {
            if restoredBeside { return failedRestore(besideMessage) }
            if restoredInPlace { return failedRestore("restore sync incomplete") }
            return failedRestore("interrupted during restore")
        } catch {
            if restoredBeside { return failedRestore(besideMessage) }
            if restoredInPlace { return failedRestore("restore sync incomplete") }
            try? write(conflict, to: storage.records.raw, create: false)
            return failedRestore("kept in staging: " + DeletionFailure.text(error))
        }
    }

    static func isUnpublished(_ name: String) -> Bool {
        let pieces = name.components(separatedBy: ".update-")
        return pieces.count == 2 && UUID(uuidString: pieces[0]) != nil && UUID(uuidString: pieces[1]) != nil
    }

    private func readRecord(_ token: String, in directory: Int32) throws -> Record {
        guard UUID(uuidString: token) != nil else { throw DeletionFailure.skip("invalid record name") }
        let fd = try DeletionFD(openat(directory, token, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK))
        guard try DeletionFS.identity(fd.raw).isFile else { throw DeletionFailure.skip("invalid record kind") }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = read(fd.raw, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            guard count >= 0, data.count + count <= Self.recordLimit else {
                throw DeletionFailure.skip("unreadable record")
            }
            if count == 0 { break }
            data.append(contentsOf: buffer.prefix(count))
        }
        let record = try JSONDecoder().decode(Record.self, from: data)
        guard record.token == token else { throw DeletionFailure.skip("record name mismatch") }
        return record
    }

    /// What the log says happened to an intent's item, for a receipt that a crash left without it.
    private func loggedResult(_ entry: OperationsLogEntry?, _ record: Record) -> DeletionResult? {
        let reason = entry?.reason ?? ""
        let outcome: DeletionResult.Outcome
        switch entry?.outcome {
        case "deleted": outcome = .deleted
        case "trashed": outcome = .trashed
        case "skipped": outcome = .skipped(reason)
        case "failed": outcome = .failed(reason)
        default: return nil  // A conflict may have been resolved since.
        }
        var value = recoveryResult(outcome, record: record)
        if outcome == .trashed { value.restore = record.restore }
        return value
    }

    /// Verify and sync the same Trash directory, including when replaying a logged outcome.
    private func syncTrash(_ restore: CleanReceiptRestore, root: DeletionFD, device: Int32) throws
        -> CleanReceiptRestore.Check
    {
        guard let trash = try? walk(root.raw, [".Trash"], device: device) else { return .unverifiable }
        let check = restore.check(in: trash)
        if case .unverifiable = check { return check }
        try DeletionFS.sync(trash.raw)
        try validatePlacement(trash.raw, root: root.raw, parts: [".Trash"], device: device)
        return check
    }

    /// The outcome and any known loss of restore availability are one receipt change.
    private func completeFinalStep(
        _ record: Record, storage: Storage, root: DeletionFD,
        device: Int32, recoveryFailed: inout Bool, recordOutcome: (DeletionResult) -> Bool
    ) throws -> Bool {
        try hooks.afterDisposal()
        var value = recoveryResult(record.restore == nil ? .deleted : .trashed, record: record)
        if let restore = record.restore {
            switch try syncTrash(restore, root: root, device: device) {
            case .present: value.restore = restore
            case .gone(let reason): value.unavailableReason = reason
            case .unverifiable:
                value = recoveryResult(.conflict("the Trash can't be checked"), record: record)
                value.blocksDisposal = true
                return recordOutcome(value)
            }
        }
        try DeletionFS.sync(storage.objects.raw)
        guard recordOutcome(value) else { return false }
        if !clearIntent(record, storage: storage) { recoveryFailed = true }
        return true
    }

    private func recover(
        _ recorder: DeletionRecorder, holding held: inout Storage?, recoveryFailed: inout Bool,
        start: (Int) -> Bool, skipped: (String) -> Void
    )
        -> [DeletionResult]
    {
        var began = false
        func begin(_ count: Int) -> Bool { began = true; return start(count) }
        // Production dry runs do not even create staging or write a recovery record.
        guard gates.anyOpen, configuredHome != nil else { return [] }
        do {
            let root = try DeletionFS.home(home)
            let device = try DeletionFS.identity(root.raw).device
            guard let storage = try storage(root: root, device: device, create: false) else { return [] }
            held = storage
            defer { withExtendedLifetime(storage) {} }
            let objects = Set(try DeletionFS.names(storage.objects.raw))
            var accounted = Set<String>()
            var outcomes: [DeletionResult] = []
            // Each intent's last outcome. Read before this recovery appends anything, so its own entries can't rotate
            // one away.
            var logged: [String: OperationsLogEntry] = [:]
            func recordOutcome(_ value: DeletionResult) -> Bool {
                outcomes.append(value)
                let entry = OperationsLogEntry.item(value, runID: recorder.runID)
                // Only with a receipt: a conflict that's still there isn't another outcome.
                let isLogged =
                    recorder.receipt != nil
                    && value.operationID.flatMap { logged[$0] }.map {
                        $0.outcome == entry.outcome && $0.reason == entry.reason
                    } ?? false
                return recorder.add(value, isLogged: isLogged)
            }
            let names = try DeletionFS.names(storage.records.raw)
            let updates = names.filter(Self.isUnpublished)
            let tokens = names.filter { !Self.isUnpublished($0) }
            let count = tokens.count + objects.subtracting(Set(tokens)).count
            guard count > 0 || !updates.isEmpty else { return [] }
            let snapshot = log.map { log in Result { try log.readSnapshot() } }
            for entry in (try? snapshot?.get())?.entries ?? [] where entry.kind == "item" {
                guard let id = entry.operationID else { continue }
                // Only a conflict can be followed by another outcome.
                if entry.outcome != "conflict" || logged[id]?.outcome ?? "conflict" == "conflict" { logged[id] = entry }
            }
            guard begin(count) else { return [] }
            // Only a private regular file can be an abandoned atomic write. Keep unknown entries
            // and finish recovering independent intents, but prevent this run from disposing anything.
            for name in updates {
                do {
                    let info = try DeletionFS.info(storage.records.raw, name)
                    guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(), info.st_nlink == 1,
                        unlinkat(storage.records.raw, name, 0) == 0
                    else { throw DeletionFailure.skip("unsafe update") }
                    try DeletionFS.sync(storage.records.raw)
                } catch {
                    var value = result(Self.recoveryUnavailable, path: "")
                    value.ruleProduced = false
                    guard recordOutcome(value) else { return outcomes }
                }
            }
            for token in tokens {
                var recoveryPath = token
                do {
                    recorder.receipt = nil
                    let record = try readRecord(token, in: storage.records.raw)
                    recoveryPath = record.path
                    accounted.insert(token)
                    if let receiptID = record.receiptID {
                        // Without knowing what was logged, completing it could repeat it.
                        if case .failure = snapshot { recorder.failLog(); return outcomes }
                        let pending: DeletionReceipts.Pending
                        do throws(WholeError) {
                            guard let receipts else { throw CleanReceiptStorage.unavailable }
                            pending = try receipts.pending(receiptID, itemID: record.itemID, operationID: token)
                        } catch {
                            // Nothing is moved that can't be recorded: the object and its intent stay as they are.
                            let isOne = DeletionReceipts.isOneReceipt(error)
                            let location = verifiedStagingLocation(record, storage: storage)
                            let isLogged =
                                logged[token].map {
                                    $0.outcome != "conflict" || $0.reason == DeletionRecorder.receiptUnavailable
                                } ?? false
                            let value = recoveryResult(
                                .conflict(DeletionRecorder.receiptUnavailable), record: record, location: location)
                            outcomes.append(value)
                            _ = recorder.add(value, isLogged: isLogged)
                            guard isOne, recorder.logError == nil else {
                                recorder.receiptError = error
                                return outcomes
                            }
                            // Other receipts can still be completed.
                            recorder.unusableReceipt = error
                            continue
                        }
                        recorder.receipt = pending.run
                        // The log is written first, so a settled receipt means both have it, even if the log has
                        // rotated since. One that's only logged is copied. Neither is written twice.
                        if !objects.contains(token),
                            var outcome = pending.settled
                                ?? loggedResult(logged[token], record).flatMap({
                                    CleanReceiptOutcome($0, disposal: .permanently, restore: $0.restore)
                                })
                        {
                            if let restore = outcome.restore {
                                switch try syncTrash(restore, root: root, device: device) {
                                case .present: break
                                case .unverifiable:
                                    var blocked = recoveryResult(
                                        .conflict("the Trash can't be checked"), record: record)
                                    blocked.blocksDisposal = true
                                    outcomes.append(blocked)
                                    continue
                                case .gone(let reason):
                                    outcome.restore = nil
                                    outcome.unavailableReason = reason
                                    if pending.settled != nil {
                                        do throws(WholeError) {
                                            try receipts?.settle(outcome.itemID, in: receiptID, reason)
                                        } catch {
                                            recorder.receiptError = error
                                            return outcomes
                                        }
                                    }
                                }
                            }
                            guard recorder.add(outcome, to: pending.run) else { return outcomes }
                            if !clearIntent(record, storage: storage) { recoveryFailed = true }
                            continue
                        }
                    }
                    guard objects.contains(token) else {
                        let parts = try DeletionPolicy.relative(record.path, home: home)
                        let parent = try? walk(root.raw, Array(parts.dropLast()), device: device)
                        let original = parent.flatMap { try? DeletionFS.entry($0.raw, parts.last!) }
                        func syncRestore(_ parent: DeletionFD, at location: String, hook: () throws -> Void) -> Bool {
                            do {
                                try hook()
                                try DeletionFS.sync(parent.raw)
                                try DeletionFS.sync(storage.objects.raw)
                                return true
                            } catch {
                                var failure = recoveryResult(
                                    .conflict("restore sync incomplete"), record: record, location: location)
                                failure.blocksDisposal = true
                                _ = recordOutcome(failure)
                                return false
                            }
                        }
                        // Checked before any saved alternate name: a later in-place retry may have succeeded.
                        if let parent, try DeletionFS.identity(parent.raw).sameObject(record.parent),
                            original?.sameObject(record.object) == true, original?.device == device
                        {
                            guard syncRestore(parent, at: record.path, hook: hooks.afterRestoreInPlace) else {
                                if recorder.failure != nil { return outcomes }
                                continue
                            }
                            // Never moved, or already restored: either way it is verified at its original path.
                            let value = recoveryResult(
                                record.disposalStarted == true
                                    ? .conflict("disposal interrupted; remaining object restored")
                                    : .skipped("at original path"), record: record, location: record.path)
                            guard recordOutcome(value) else { return outcomes }
                            if !clearIntent(record, storage: storage) {
                                recoveryFailed = true
                                if let last = outcomes.indices.last { outcomes[last].blocksDisposal = true }
                            }
                        } else if let restoredName = record.restoredName,
                            (try? DeletionPolicy.components("/" + restoredName)) == [restoredName],
                            let parent, try DeletionFS.identity(parent.raw).sameObject(record.parent),
                            let restored = try? DeletionFS.entry(parent.raw, restoredName),
                            restored.sameObject(record.object), restored.device == device
                        {
                            guard
                                syncRestore(
                                    parent,
                                    at: (record.path as NSString).deletingLastPathComponent + "/" + restoredName,
                                    hook: hooks.afterRestoreBeside)
                            else {
                                if recorder.failure != nil { return outcomes }
                                continue
                            }
                            guard
                                recordOutcome(
                                    recoveryResult(
                                        .conflict(
                                            record.disposalStarted == true
                                                ? "disposal interrupted; remaining object restored beside occupied name"
                                                : "original name occupied; restored beside it"), record: record,
                                        location: (record.path as NSString).deletingLastPathComponent + "/"
                                            + restoredName))
                            else { return outcomes }
                        } else if record.finalStepStarted == true, record.restoredName == nil {
                            // A saved alternate name that can't be verified now stays a retained conflict below.
                            if record.receiptID != nil {
                                guard
                                    try completeFinalStep(
                                        record, storage: storage, root: root,
                                        device: device, recoveryFailed: &recoveryFailed, recordOutcome: recordOutcome)
                                else { return outcomes }
                            } else if ["deleted", "trashed"].contains(logged[token]?.outcome) {
                                // The completed disposal is durably logged; only the record cleanup was missed.
                                if !clearIntent(record, storage: storage) { recoveryFailed = true }
                            } else {
                                // Completion is unconfirmed: retained and reported, like any other recovery conflict.
                                guard
                                    recordOutcome(
                                        recoveryResult(
                                            .conflict("disposed before its record was cleared"), record: record))
                                else { return outcomes }
                            }
                        } else {
                            var missing = recoveryResult(
                                .conflict("recovery record without staged object"), record: record)
                            missing.blocksDisposal = true
                            guard recordOutcome(missing) else { return outcomes }
                        }
                        continue
                    }
                    var reportedIndex: Int?
                    var keepGoing = true
                    let restored = restore(record, storage: storage, root: root, device: device) { value in
                        reportedIndex = outcomes.count
                        keepGoing = recordOutcome(value)
                        return keepGoing
                    }
                    if restored.blocksDisposal {
                        recoveryFailed = true
                        if let reportedIndex { outcomes[reportedIndex].blocksDisposal = true }
                    }
                    if reportedIndex != nil {
                        guard keepGoing else { return outcomes }
                    } else {
                        guard recordOutcome(restored) else { return outcomes }
                    }
                } catch {
                    recorder.receipt = nil
                    var value = result(.conflict("unreadable recovery record"), path: recoveryPath)
                    value.ruleProduced = false
                    guard recordOutcome(value) else { return outcomes }
                }
            }
            recorder.receipt = nil
            for token in objects.subtracting(accounted) {
                var value = result(.conflict("unrecorded staged object"), path: token)
                value.ruleProduced = false
                guard recordOutcome(value) else { return outcomes }
            }
            return outcomes
        } catch DeletionFailure.skip("another clean is running") {
            skipped("another clean is running")
            return []
        } catch {
            if !began, !begin(1) { return [] }
            recorder.receipt = nil
            var value = result(Self.recoveryUnavailable, path: "")
            value.ruleProduced = false
            _ = recorder.add(value)
            return [value]
        }
    }
}
