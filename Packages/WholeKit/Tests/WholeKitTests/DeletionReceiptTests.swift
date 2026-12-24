import Darwin
import Foundation
import Synchronization
import Testing

@testable import WholeKit

/// The chokepoint and its receipts (#109). Everything is under a temporary fake home, with a fake Trash.
@Suite(.serialized) struct DeletionReceiptTests {
    private static let secret = "Zebra divorce 2031.txt"

    private static let cache = "Library/Caches/test/item"
    private static let download = "Downloads/" + secret

    /// Stops a run for good at one moment. From then on every write fails, as if the process had died there.
    fileprivate final class Fuse: Sendable {
        fileprivate let state: Mutex<(left: Int, isDead: Bool)>
        init(_ left: Int = .max) { state = Mutex((left, false)) }
        var isDead: Bool { state.withLock { $0.isDead } }

        /// True once dead.
        private func tick() -> Bool {
            state.withLock { state in
                guard !state.isDead else { return true }
                state.isDead = state.left == 0
                state.left -= 1
                return state.isDead
            }
        }
        @Sendable func step() throws { if tick() { throw DeletionFailure.interrupted } }
        /// One moment before the sync, and one after it, when what it wrote stays.
        @Sendable func sync(_: Int32) throws {
            try step()
            _ = tick()
        }
        var hooks: DeletionWorker.Hooks {
            .init(
                afterValidation: step, afterStaging: step, afterDisposal: step, beforeRestore: step,
                afterRestoreBeside: step, afterRestoreInPlace: step, recordWrite: step, beforeRemoval: step,
                beforeUnlink: { _ in try self.step() }, beforeTrashMove: { _ in try self.step() }, beforeForget: step)
        }
    }

    private final class Fixture: Sendable {
        let disk: DeletionFixture
        let clock = Mutex(Date())
        init() throws { disk = try DeletionFixture() }

        var home: String { disk.home }
        var receipts: String { home + "/Library/Application Support/Whole/CleanReceipts" }
        var ids: [String] {
            ((try? disk.children(receipts)) ?? []).filter { $0.hasPrefix("receipt-") }
                .map { String($0.dropFirst("receipt-".count).dropLast(".json".count)) }
        }
        var records: [String] { (try? disk.children(disk.staging + "/Records")) ?? [] }
        var staged: [String] { (try? disk.children(disk.staging + "/Objects")) ?? [] }
        func advance(days: Double) { clock.withLock { $0 += days * 86_400 } }

        func chokepoint(
            _ fuse: Fuse? = nil, hooks: DeletionWorker.Hooks = .init(), gates: DeletionGates = EngineFixture.open,
            policy: CleanReceiptRetentionPolicy = .init(),
            logSync: @escaping @Sendable (Int32) throws -> Void = { _ in },
            receiptSync: @escaping @Sendable (Int32) throws -> Void = { _ in }
        ) -> DeletionChokepoint {
            DeletionChokepoint(
                testHome: home, gates: gates, hooks: fuse?.hooks ?? hooks, logging: true,
                logSync: fuse.map { $0.sync } ?? logSync,
                receipts: DeletionReceipts(
                    home: home, policy: policy, now: { self.clock.withLock { $0 } },
                    sync: fuse.map { $0.sync } ?? receiptSync))
        }

        func item(_ id: String, _ path: String, trash: Bool) async throws -> DeletionItem {
            let plan = try await disk.plan(home + "/" + path, trash: trash)
            return DeletionItem(
                path: plan.path, device: plan.device, inode: plan.inode, modifiedSeconds: plan.modifiedSeconds,
                modifiedNanoseconds: plan.modifiedNanoseconds, kind: plan.kind, regenerates: plan.regenerates,
                estimatedBytes: 123, disposal: plan.disposal, contents: plan.contents, planID: "plan", rule: "rule",
                itemID: id, privateLabel: path.hasPrefix("Downloads/") ? "Old Downloads item" : nil)
        }

        func request(_ items: DeletionItem...) -> DeletionRunRequest {
            DeletionRunRequest(items: items, planID: "plan", origin: "cli", command: .apply, sessionID: "session")
        }

        func receipt(_ id: String? = nil) async throws -> CleanReceipt {
            try await CleanReceiptStore(testHome: home, now: { self.clock.withLock { $0 } })
                .receipt(id ?? #require(ids.first))
        }
        func text(_ id: String) throws -> String { try disk.text(receipts + "/receipt-\(id).json") }
        func restore(_ item: String, _ id: String? = nil) throws -> CleanReceiptRestore? {
            let writer = CleanReceiptWriter(home: home)
            guard case .available(let value) = try writer.eligibility(of: item, in: id ?? #require(ids.first)) else {
                return nil
            }
            return value
        }
        func log() throws -> [OperationsLogEntry] {
            try OperationsLogWriter(home: home).read().filter { $0.kind == "item" }
        }
        func inode(_ path: String) -> UInt64? {
            var info = stat()
            return lstat(home + "/" + path, &info) == 0 ? info.st_ino : nil
        }
        func digest(of path: String, as root: String) throws -> NestedContentsDigest {
            let names = try #require(FileManager.default.enumerator(atPath: path)).compactMap { $0 as? String }
            return try NestedContentsDigest(
                root: root,
                entries: names.map { name in
                    var info = stat()
                    try #require(lstat(path + "/" + name, &info) == 0)
                    return try #require(.init(path: root + "/" + name, info: info))
                })
        }
    }

    // MARK: - Crashes

    enum Case: CaseIterable {
        case file, folder, trashedFile, trashedFolder, collision, download
        var isTrash: Bool { self != .file && self != .folder }
        var isFolder: Bool { self == .folder || self == .trashedFolder }
        var path: String { self == .download ? DeletionReceiptTests.download : DeletionReceiptTests.cache }
    }

    private func make(_ kind: Case) async throws -> (Fixture, DeletionItem) {
        let f = try Fixture()
        if kind.isFolder {
            try f.disk.file(f.disk.itemPath + "/a/b", "1")
            try f.disk.file(f.disk.itemPath + "/c", "22")
        } else {
            try f.disk.file(f.home + "/" + kind.path)
        }
        if kind == .collision { try f.disk.file(f.home + "/.Trash/item", "occupant") }
        return (f, try await f.item("one", kind.path, trash: kind.isTrash))
    }

    /// The receipt and the log agree, once each, on where the object really is.
    private func expectResolved(_ f: Fixture, _ item: DeletionItem, _ kind: Case, _ note: String) async throws {
        let comment = Comment(rawValue: "\(kind) \(note)")
        #expect(f.records.isEmpty && f.staged.isEmpty, comment)
        let isBack = f.inode(kind.path) == item.inode
        let log = try f.log()
        guard let id = f.ids.first else { return #expect(isBack && log.isEmpty, comment) }
        #expect(f.ids.count == 1, comment)
        let receipt = try await f.receipt(id)
        let outcome = receipt.items[0].outcome
        if outcome == .pending {
            // The run never got to it.
            #expect(isBack && log.isEmpty && receipt.receipt.endedAt == nil, comment)
            return
        }
        #expect(log.map(\.outcome) == [outcome.rawValue], comment)
        #expect(isBack == [.skipped, .conflict].contains(outcome), comment)
        if outcome == .conflict {
            // Some of a folder was already gone.
            #expect(kind == .folder && receipt.items[0].reason == .partlyRemoved, comment)
        }
        let restore = try f.restore("one")
        #expect((restore != nil) == (outcome == .trashed), comment)
        if let restore {
            let place = ".Trash/" + restore.trashName
            #expect(f.inode(place) == item.inode && restore.object.inode == item.inode, comment)
            #expect(restore.trashFolder.inode == f.inode(".Trash"), comment)
            #expect(restore.originalPath == item.path, comment)
            #expect(
                restore.originalParent.inode == f.inode((kind.path as NSString).deletingLastPathComponent), comment)
            #expect((restore.trashName == "item") == (kind != .collision && kind != .download), comment)
            if kind.isFolder {
                #expect(try restore.contents == f.digest(of: f.home + "/" + place, as: item.path), comment)
            }
        }
        if kind == .collision { #expect(try f.disk.text(f.home + "/.Trash/item") == "occupant", comment) }
        let totals = receipt.receipt.totals
        #expect(totals.deletedBytes == (outcome == .deleted ? 123 : 0), comment)
        #expect(totals.trashedBytes == (outcome == .trashed ? 123 : 0), comment)
        #expect(!(try WholeJSON.makeEncoder().encode(receipt)).contains(Self.secret), comment)
        #expect(log.allSatisfy { $0.path?.contains("Zebra") != true && $0.location?.contains("Zebra") != true })
    }

    @Test(arguments: Case.allCases) func everyCrashLeavesOneTrueOutcome(_ kind: Case) async throws {
        var outcomes: Set<CleanReceipt.Item.Outcome> = []
        for moment in 0..<200 {
            let (f, item) = try await make(kind)
            let fuse = Fuse(moment)
            _ = await f.chokepoint(fuse).run(f.request(item))
            let recovered = await f.chokepoint().recover()
            #expect(recovered.logError == nil && recovered.receiptError == nil)
            try await expectResolved(f, item, kind, "at \(moment)")
            if let id = f.ids.first {
                outcomes.insert(try await f.receipt(id).items[0].outcome)
                // Doing it again changes nothing.
                let (text, count) = (try f.text(id), try f.log().count)
                #expect(await f.chokepoint().recover().items.isEmpty)
                #expect(try f.text(id) == text && f.log().count == count)
            }
            if !fuse.isDead {
                #expect(moment > 12)
                #expect(try await f.receipt().receipt.endedAt != nil)
                #expect(outcomes.isSuperset(of: [.pending, .skipped, kind.isTrash ? .trashed : .deleted]))
                return
            }
        }
        Issue.record("The run never finished.")
    }

    @Test(arguments: [Case.folder, .collision]) func everyCrashOfRecoveryToo(_ kind: Case) async throws {
        for first in 0..<200 {
            for second in 0..<200 {
                let (f, item) = try await make(kind)
                let run = Fuse(first)
                _ = await f.chokepoint(run).run(f.request(item))
                let recovery = Fuse(second)
                _ = await f.chokepoint(recovery).recover()
                _ = await f.chokepoint().recover()
                try await expectResolved(f, item, kind, "at \(first), then \(second)")
                if !run.isDead { return }
                if !recovery.isDead { break }
            }
        }
    }

    @Test func anOccupiedNameIsOneConflictHoweverOftenRecoveryRuns() async throws {
        let (f, item) = try await make(.trashedFile)
        _ = await f.chokepoint(hooks: .init(beforeTrashMove: { _ in throw DeletionFailure.interrupted })).run(
            f.request(item))
        try f.disk.file(f.disk.itemPath, "occupant")
        let before = try f.log().count
        for _ in 0..<3 {
            let run = await f.chokepoint().recover()
            #expect(run.items.count == 1 && run.receiptError == nil)
        }
        let added = try f.log().dropFirst(before)
        #expect(added.map(\.reason) == ["original name occupied; restored beside it"])
        let value = try await f.receipt().items[0]
        #expect(value.outcome == .conflict && value.reason == .restoredBeside && value.restore == nil)
        #expect(f.disk.exists(try #require(value.location)) && f.records.count == 1)
    }

    // MARK: - Failed writes

    @Test(arguments: [true, false], [true, false])
    func oneFailedWriteKeepsTheIntentAndSkipsTheRest(_ failsLog: Bool, _ trash: Bool) async throws {
        let f = try Fixture()
        try f.disk.file(f.disk.itemPath)
        try f.disk.file(f.disk.itemPath + "2")
        let fails = Mutex(false)
        let hooks = DeletionWorker.Hooks(afterDisposal: { fails.withLock { $0 = true } })
        let fine: @Sendable (Int32) throws -> Void = { _ in }
        let failing: @Sendable (Int32) throws -> Void = { _ in
            if fails.withLock({ $0 }) { throw POSIXError(.EIO) }
        }
        let run = await f.chokepoint(
            hooks: hooks, logSync: failsLog ? failing : fine, receiptSync: failsLog ? fine : failing
        ).run(
            f.request(
                try await f.item("one", Self.cache, trash: trash),
                try await f.item("two", Self.cache + "2", trash: trash)))
        let done: DeletionResult.Outcome = trash ? .trashed : .deleted
        let reason = failsLog ? DeletionRecorder.logUnavailable : DeletionRecorder.receiptUnavailable
        #expect(run.items.map(\.outcome) == [done, .skipped(reason)])
        #expect((run.logError != nil) == failsLog && (run.receiptError != nil) == !failsLog)
        #expect(f.disk.exists(f.disk.itemPath + "2") && f.records.count == 1 && run.receiptID == f.ids[0])
        #expect(try f.log().map(\.outcome) == (failsLog ? [] : [trash ? "trashed" : "deleted", "skipped"]))
        #expect(try await f.receipt().items.map(\.outcome) == [.pending, .pending])

        _ = await f.chokepoint().recover()
        #expect(f.records.isEmpty)
        #expect(try f.log().count { $0.itemID == "one" } == 1)
        #expect(try await f.receipt().items.map(\.outcome) == [trash ? .trashed : .deleted, .pending])
        #expect(try (f.restore("one") != nil) == trash)
    }

    @Test func nothingRunsWithoutAReceipt() async throws {
        let (f, item) = try await make(.trashedFile)
        let run = await f.chokepoint(receiptSync: { _ in throw POSIXError(.EIO) }).run(f.request(item))
        #expect(run.items.map(\.outcome) == [.skipped(DeletionRecorder.receiptUnavailable)])
        #expect(run.receiptID == nil && run.receiptError?.code == .cleanReceiptStorageUnavailable)
        #expect(f.inode(Self.cache) == item.inode && f.ids.isEmpty && !f.disk.exists(f.disk.staging))
        #expect(try f.log().map(\.reason) == [DeletionRecorder.receiptUnavailable])
        // Nor does anything a receipt couldn't name.
        let unnamed = await f.chokepoint().run(f.request(try await f.disk.plan(trash: true)))
        #expect(unnamed.receiptError != nil && f.inode(Self.cache) == item.inode)
    }

    // MARK: - Recovery

    /// Both are written, and only the intent is left.
    private func recorded(_ kind: Case) async throws -> Fixture {
        let (f, item) = try await make(kind)
        _ = await f.chokepoint(hooks: .init(beforeForget: { throw DeletionFailure.interrupted })).run(f.request(item))
        #expect(f.records.count == 1)
        return f
    }

    @Test(arguments: [Case.file, .download]) func aRotatedLogIsNotWrittenAgain(_ kind: Case) async throws {
        let f = try await recorded(kind)
        let before = try f.text(f.ids[0])
        try FileManager.default.removeItem(atPath: f.home + "/Library/Application Support/Whole/OperationsLog")
        let run = await f.chokepoint().recover()
        #expect(run.items.isEmpty && run.receiptError == nil && f.records.isEmpty)
        #expect(try f.log().isEmpty && f.text(f.ids[0]) == before)
    }

    @Test func aReceiptThatMissedTheLoggedOutcomeGetsIt() async throws {
        let (f, item) = try await make(.trashedFile)
        let fails = Mutex(false)
        _ = await f.chokepoint(
            hooks: .init(afterStaging: {
                fails.withLock { $0 = true }
                throw DeletionFailure.skip("staged item changed")
            }), receiptSync: { _ in if fails.withLock({ $0 }) { throw POSIXError(.EIO) } }
        ).run(f.request(item))
        #expect(f.inode(Self.cache) == item.inode && f.records.count == 1)
        #expect(await f.chokepoint().recover().items.isEmpty)
        let value = try await f.receipt().items[0]
        #expect(value.outcome == .skipped && value.reason == .changed)
        #expect(try f.log().count == 1 && f.records.isEmpty)
    }

    @Test(arguments: [true, false]) func aLostReceiptLeavesItsItemAlone(_ damaged: Bool) async throws {
        let f = try Fixture()
        let crash = DeletionWorker.Hooks(afterStaging: { throw DeletionFailure.interrupted })
        for (id, path) in [("one", Self.cache), ("two", Self.cache + "2")] {
            try f.disk.file(f.home + "/" + path)
            _ = await f.chokepoint(hooks: crash).run(f.request(try await f.item(id, path, trash: true)))
        }
        #expect(f.records.count == 2 && f.ids.count == 2)
        var lost = ""
        for id in f.ids where try await f.receipt(id).items[0].id == "one" { lost = id }
        let file = f.receipts + "/receipt-\(lost).json"
        if damaged {
            let handle = try FileHandle(forWritingTo: URL(filePath: file))
            try handle.truncate(atOffset: 0)
            try handle.write(contentsOf: Data("{}\n".utf8))
            try handle.close()
        } else {
            try FileManager.default.removeItem(atPath: file)
        }
        for attempt in 0..<2 {
            let run = await f.chokepoint().recover()
            #expect(run.receiptError?.code == (damaged ? .cleanReceiptCorrupt : .cleanReceiptNotFound))
            #expect(run.items.contains { $0.outcome == .conflict(DeletionRecorder.receiptUnavailable) })
            // The other one doesn't wait for it.
            #expect(run.items.count == (attempt == 0 ? 2 : 1) && f.disk.exists(f.disk.itemPath + "2"))
            #expect(f.staged.count == 1 && f.records.count == 1 && !f.disk.exists(f.disk.itemPath))
        }
        #expect(try f.log().count { $0.reason == DeletionRecorder.receiptUnavailable } == 1)
    }

    @Test(arguments: [Case.file, .download])
    func disposalSyncFailureBlocksUntilRetry(_ kind: Case) async throws {
        let (f, item) = try await make(kind)
        let path = Self.cache + "2"
        try f.disk.file(f.home + "/" + path)
        let next = try await f.item("two", path, trash: false)
        let worker = f.chokepoint(hooks: .init(afterDisposal: { throw POSIXError(.EIO) }))
        let run = await worker.run(f.request(item, next))
        #expect(run.items.first?.blocksDisposal == true && f.inode(path) == next.inode)
        #expect(try await f.receipt().items[0].outcome == .conflict)
        #expect(await worker.recover().recoveryFailed && f.records.count == 1)
        _ = await f.chokepoint().recover()
        #expect(try await f.receipt().items[0].outcome == (kind.isTrash ? .trashed : .deleted))
        #expect(f.records.isEmpty && f.inode(path) == next.inode)
    }

    @Test(arguments: [Case.download, .collision])
    func replacedTrashRollsBack(_ kind: Case) async throws {
        let (f, item) = try await make(kind)
        let trash = f.home + "/.Trash"
        let hooks = DeletionWorker.Hooks(beforeTrashMove: { name in
            if kind == .collision && name == "item" { return }
            try FileManager.default.moveItem(atPath: trash, toPath: trash + "-old")
            try f.disk.directory(trash)
        })
        _ = await f.chokepoint(hooks: hooks).run(f.request(item))
        #expect(f.disk.exists(trash + "-old") && f.inode(kind.path) == item.inode)
        #expect(f.staged.isEmpty && f.records.isEmpty)
    }

    @Test func replayRetriesPrivateNameRemoval() async throws {
        let f = try await recorded(.download)
        try FileManager.default.removeItem(atPath: f.home + "/.Trash/" + Self.secret)
        let failed = await f.chokepoint(receiptSync: { fd in
            if try DeletionFS.identity(fd).mode & S_IFMT == S_IFREG { throw POSIXError(.EIO) }
        }).recover()
        #expect(failed.receiptError != nil && f.records.count == 1)
        #expect(try f.text(f.ids[0]).contains("Zebra"))
        _ = await f.chokepoint().recover()
        #expect(try f.records.isEmpty && !f.text(f.ids[0]).contains("Zebra"))
        #expect(try await f.receipt().items[0].restore?.reason == .notInTrash)
    }

    @Test func missingReceiptDoesNotIdentifyAReplacement() async throws {
        let (f, item) = try await make(.file)
        _ = await f.chokepoint(hooks: .init(afterStaging: { throw DeletionFailure.interrupted })).run(f.request(item))
        let path = f.disk.staging + "/Objects/" + (try #require(f.staged.first))
        try FileManager.default.moveItem(atPath: path, toPath: f.home + "/saved")
        try f.disk.file(path)
        try FileManager.default.removeItem(atPath: f.receipts + "/receipt-" + (try #require(f.ids.first)) + ".json")
        let run = await f.chokepoint().recover()
        let conflict = try #require(run.items.first)
        #expect(conflict.outcome == .conflict(DeletionRecorder.receiptUnavailable) && conflict.location == nil)
        #expect(try f.log().last?.location == nil)
    }

    @Test func anUnreadableTrashProvesNothing() async throws {
        let (f, item) = try await make(.download)
        let dead = Fuse()
        _ = await f.chokepoint(
            hooks: .init(afterDisposal: {
                dead.kill()
                throw DeletionFailure.interrupted
            }), logSync: dead.sync, receiptSync: dead.sync
        ).run(f.request(item))
        let trash = f.home + "/.Trash"
        #expect(chmod(trash, 0) == 0)
        let hidden = await f.chokepoint().recover()
        #expect(hidden.recoveryFailed)
        let prior = try #require(f.ids.first)
        try f.disk.file(f.home + "/" + Self.cache)
        let next = try await f.item("two", Self.cache, trash: false)
        var request = f.request(next)
        let blocked = Mutex(false)
        request.recovered = { run in blocked.withLock { $0 = run.recoveryFailed } }
        request.stop = { blocked.withLock { $0 } ? CleanRunItem.Reason.recoveryFailed.rawValue : nil }
        _ = await f.chokepoint().run(request)
        #expect(f.inode(Self.cache) == next.inode)
        #expect(chmod(trash, 0o700) == 0)
        #expect(hidden.items.map(\.outcome) == [.conflict("the Trash can't be checked")] && f.records.count == 1)
        #expect(try await f.receipt(prior).items[0].outcome == .conflict)
        #expect(await f.chokepoint().recover().items.map(\.outcome) == [.trashed])
        #expect(try await f.receipt(prior).items[0].outcome == .trashed)
        #expect(try f.restore("one", prior)?.trashName == Self.secret && f.records.isEmpty)
    }

    @Test func anItemGoneFromTheTrashSinceTheCrashLeavesNoName() async throws {
        let (f, item) = try await make(.download)
        let dead = Fuse()
        _ = await f.chokepoint(
            hooks: .init(afterDisposal: {
                dead.kill()
                throw DeletionFailure.interrupted
            }), logSync: dead.sync, receiptSync: dead.sync
        ).run(f.request(item))
        try FileManager.default.removeItem(atPath: f.home + "/.Trash/" + Self.secret)
        _ = await f.chokepoint().recover()
        #expect(f.records.isEmpty)
        let receipt = try await f.receipt()
        #expect(receipt.items[0].outcome == .trashed && receipt.receipt.totals.trashedBytes == 123)
        #expect(receipt.items[0].restore?.status == .unavailable && receipt.items[0].restore?.reason == .notInTrash)
        #expect(try !f.text(f.ids[0]).contains("Zebra"))
    }

    // MARK: - Maintenance

    @Test func launchMaintenanceRestoresNothingWithTheGatesOff() async throws {
        let f = try Fixture()
        for name in ["gone", "kept"] {
            try f.disk.file(f.home + "/Downloads/Zebra " + name)
            let item = try await f.item(name, "Downloads/Zebra " + name, trash: true)
            _ = await f.chokepoint().run(f.request(item))
        }
        try f.disk.file(f.disk.itemPath)
        _ = await f.chokepoint(hooks: .init(afterStaging: { throw DeletionFailure.interrupted })).run(
            f.request(try await f.item("staged", Self.cache, trash: false)))
        var ids: [String: String] = [:]
        for id in f.ids { ids[try await f.receipt(id).items[0].id] = id }
        let (gone, kept, staged) = (try #require(ids["gone"]), try #require(ids["kept"]), try #require(ids["staged"]))
        try FileManager.default.removeItem(atPath: f.home + "/.Trash/Zebra gone")
        let log = try f.log().count
        func launch() async {
            let engine = CleanEngine(chokepoint: f.chokepoint(gates: .dryRun))
            await engine.startLaunchRecovery()
            await engine.quit()  // Waits for it.
        }

        // Without access the Trash says nothing.
        #expect(chmod(f.home + "/.Trash", 0) == 0)
        await launch()
        #expect(chmod(f.home + "/.Trash", 0o700) == 0)
        #expect(try f.text(gone).contains("Zebra gone"))

        await launch()
        #expect(try !f.text(gone).contains("Zebra") && f.text(kept).contains("Zebra kept"))
        #expect(try await f.receipt(gone).items[0].restore?.status == .unavailable)
        #expect(try await f.receipt(gone).receipt.totals.trashedBytes == 123)
        #expect(try f.staged.count == 1 && f.records.count == 1 && f.log().count == log)

        // Past its lifetime, only the receipt that the intent needs stays.
        f.advance(days: 91)
        await launch()
        #expect(f.ids == [staged] && f.staged.count == 1)
        f.advance(days: -91)
        _ = await f.chokepoint().recover()
        #expect(try await f.receipt(staged).items[0].recovered == true && f.disk.exists(f.disk.itemPath))
    }

    @Test func busyStagingProtectsFinishedReceipt() async throws {
        let f = try await recorded(.file)
        let lock = try DeletionFD(open(f.disk.staging, DeletionFS.directoryFlags))
        #expect(lock.lockExclusive() == nil)
        f.advance(days: 91)
        #expect(await f.chokepoint(gates: .dryRun).maintainReceipts() == nil)
        withExtendedLifetime(lock) {}
        #expect(f.ids.count == 1)
    }

    @Test(arguments: ["damaged", "busy"]) func uncertainIntentsKeepUnfinishedReceipts(_ why: String) async throws {
        let (f, item) = try await make(.file)
        _ = await f.chokepoint(hooks: .init(afterStaging: { throw DeletionFailure.interrupted })).run(f.request(item))
        var lock: DeletionFD?
        if why == "damaged" {
            try f.disk.file(f.disk.staging + "/Records/" + f.records[0], "{}")
        } else {
            lock = try DeletionFD(open(f.disk.staging, DeletionFS.directoryFlags))
            #expect(lock?.lockExclusive() == nil)
        }
        f.advance(days: 91)
        #expect(await f.chokepoint(gates: .dryRun).maintainReceipts() == nil)
        withExtendedLifetime(lock) {}
        #expect(f.ids.count == 1)
    }

    @Test func maintenanceOfAFreshHomeCreatesNothing() async throws {
        let f = try Fixture()
        #expect(await f.chokepoint(gates: .dryRun).maintainReceipts() == nil)
        #expect(try f.disk.children(f.home + "/Library/Application Support/Whole").isEmpty)
    }

    @Test func atTheCapAnEmptiedTrashMakesRoom() async throws {
        let f = try Fixture()
        var policy = CleanReceiptRetentionPolicy()
        policy.maxReceipts = 2
        policy.reservedReceipts = 1
        func run(_ name: String, trash: Bool) async throws -> DeletionRun {
            try f.disk.file(f.home + "/Library/Caches/test/" + name)
            let item = try await f.item(name, "Library/Caches/test/" + name, trash: trash)
            return await f.chokepoint(policy: policy).run(f.request(item))
        }
        #expect(try await run("a", trash: true).items[0].outcome == .trashed)
        let full = try await run("b", trash: true)
        #expect(full.receiptError?.code == .cleanReceiptStorageFull && full.receiptID == nil)
        #expect(f.disk.exists(f.home + "/Library/Caches/test/b") && f.ids.count == 1)
        #expect(try await run("safe", trash: false).items[0].outcome == .deleted)
        #expect(chmod(f.home + "/.Trash", 0) == 0)
        let hidden = try await run("safe2", trash: false)
        #expect(chmod(f.home + "/.Trash", 0o700) == 0)
        #expect(hidden.items[0].outcome == .deleted)
        try FileManager.default.removeItem(atPath: f.home + "/.Trash/a")
        #expect(try await run("b", trash: true).items[0].outcome == .trashed)
    }

    @Test(arguments: [true, false])
    func intentClearFailureAfterTrashDisposalPreservesTrashedOutcomeAndStopsNextItem(_ unlinkFails: Bool) async throws {
        let f = try Fixture()
        let firstPath = "Library/Caches/one"
        let secondPath = "Library/Caches/two"
        try f.disk.file(f.home + "/" + firstPath, "one")
        try f.disk.file(f.home + "/" + secondPath, "two")
        let first = try await f.item("one", firstPath, trash: true)
        let second = try await f.item("two", secondPath, trash: true)
        let records = f.disk.staging + "/Records"
        defer { _ = chmod(records, 0o700) }
        let hooks =
            unlinkFails
            ? DeletionWorker.Hooks(beforeForget: { _ = chmod(records, 0o500) })
            : DeletionWorker.Hooks(afterForgetUnlink: { throw POSIXError(.EIO) })
        let run = await f.chokepoint(hooks: hooks).run(f.request(first, second))
        #expect(run.items.map(\.outcome) == [.trashed, .skipped(CleanRunItem.Reason.recoveryFailed.rawValue)])
        #expect(run.items[0].blocksDisposal)
        #expect(!f.disk.exists(f.home + "/" + firstPath) && f.disk.exists(f.home + "/" + secondPath))
        let receipt = try await f.receipt(run.receiptID)
        #expect(receipt.items.map(\.outcome) == [.trashed, .skipped])
        #expect(try f.restore("one", run.receiptID) != nil)
        #expect(try f.log().map(\.outcome) == ["trashed", "skipped"])
    }
}

extension DeletionReceiptTests.Fuse {
    fileprivate func kill() { state.withLock { $0.isDead = true } }
}

extension Data {
    fileprivate func contains(_ text: String) -> Bool { String(decoding: self, as: UTF8.self).contains(text) }
}

/// The engine's results and receipts.
@Suite struct CleanEngineReceiptTests {
    private static func rules() -> [CleanRule] {
        ["a", "b"].map { CleanPlanFixture.rule($0, $0, ["~/Library/Caches/" + $0]) }
    }
    private func fixture() throws -> EngineFixture {
        try EngineFixture(Self.rules(), "Library/Caches/a/x", "Library/Caches/b/x")
    }
    private func receipt(_ home: String, _ id: String?) async throws -> CleanReceipt {
        try await CleanReceiptStore(testHome: home).receipt(#require(id))
    }

    @Test(arguments: [true, false]) func everyRunReturnsItsReceipt(_ live: Bool) async throws {
        let f = try fixture()
        let result = try await f.runSafe(live ? EngineFixture.open : .dryRun)
        #expect(result.receiptError == nil && result.dryRun == !live)
        let receipt = try await receipt(f.disk.home, result.receiptID)
        let summary = receipt.receipt
        #expect(summary.runID == result.runID && summary.planID == result.planID && summary.dryRun == !live)
        #expect(summary.origin == .cli && summary.command == .safe && summary.endedAt != nil)
        #expect(receipt.items.map(\.id) == result.items.map(\.id))
        #expect(receipt.items.allSatisfy { $0.outcome == (live ? .deleted : .wouldDelete) })
        #expect(summary.totals.deletedBytes == result.totals.deleted.bytes && summary.totals.trashedBytes == 0)
        #expect(summary.totals.freeSpaceChange == result.freeSpaceChange && summary.restorableItems == 0)
        let coded = try WholeJSON.makeDecoder().decode(
            CleanRunResult.self, from: WholeJSON.makeEncoder().encode(result))
        #expect(coded == result)
    }

    @Test func theReceiptNamesTheSession() async throws {
        let f = try fixture()
        let sessions = CleanSessions(testHome: f.disk.home)
        let plans = CleanPlans(
            planner: f.plans.planner, summaries: .init(load: { _ in nil }, save: { _ in }), sessions: sessions)
        let plan = try await plans.plan()
        let result = try await f.engine(.dryRun).run(.init(planID: plan.id, command: .safe), of: plans, origin: .app)
        let summary = try await receipt(f.disk.home, result.receiptID).receipt
        #expect(result.sessionID != nil && summary.sessionID == result.sessionID && summary.origin == .app)
    }

    @Test func aFailedReceiptRunsNothingAndSaysSo() async throws {
        let f = try fixture()
        let plan = try await f.plans.plan()
        let engine = CleanEngine(chokepoint: f.chokepoint(receiptSync: { _ in throw POSIXError(.EIO) }))
        let result = try await engine.run(.init(planID: plan.id, command: .safe), of: f.plans, origin: .cli)
        #expect(result.receiptID == nil && result.receiptError == .cleanReceiptStorageUnavailable)
        #expect(!result.logFailed && result.items.map(\.reason) == [.receiptUnavailable, .receiptUnavailable])
        #expect(f.exists("Library/Caches/a/x") && f.exists("Library/Caches/b/x"))
    }

    @Test func anEarlierLostReceiptStopsALiveRun() async throws {
        let f = try fixture()
        let crashed = try await f.runSafe(
            EngineFixture.open, .init(afterStaging: { throw DeletionFailure.interrupted }))
        let folder = f.path("Library/Application Support/Whole/CleanReceipts")
        try FileManager.default.removeItem(atPath: folder + "/receipt-\(try #require(crashed.receiptID)).json")
        try f.write("Library/Caches/a/new")
        let result = try await f.runSafe()
        #expect(result.receiptError == .cleanReceiptNotFound && result.stopped == .receiptUnavailable)
        #expect(result.items.allSatisfy { $0.reason == .receiptUnavailable } && !result.logFailed && !result.succeeded)
        #expect(!result.items.isEmpty && result.totals.deleted.items == 0 && f.exists("Library/Caches/a/new"))
        #expect(try f.disk.children(f.disk.staging + "/Records").count == 2)
    }

    @Test func theDebugFixtureKeepsItsReceiptsInItsOwnHome() async throws {
        let plans = try CleanPlanFixture.make(summaries: .init(load: { _ in nil }, save: { _ in }))
        let home = try #require(plans.planner.home)
        defer { withExtendedLifetime(plans) {} }
        let plan = try await plans.plan(.deep)
        let result = try await CleanPlanFixture.engine(for: plans).run(
            .init(planID: plan.id, command: .safe), of: plans, origin: .cli)
        let receipt = try await receipt(home, result.receiptID)
        #expect(receipt.receipt.dryRun && receipt.receipt.restorableItems == 0 && !receipt.items.isEmpty)
    }
}
