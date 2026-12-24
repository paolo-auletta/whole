import Darwin
import Foundation
import Synchronization
import Testing
import WholeTestSupport

@testable import WholeKit

/// Everything is under a temporary fake home, with a fake Trash. Nothing here runs the chokepoint.
@Suite(.serialized) struct CleanReceiptTests {
    static let start = Date(timeIntervalSince1970: 1_800_000_000)
    static let secret = "Secret tax 2025"

    private final class Fixture: Sendable {
        let temp = TempDir()
        let home: String
        let clock = Mutex(CleanReceiptTests.start)

        init() throws {
            guard let resolved = realpath(temp.path, nil) else { throw POSIXError(.EIO) }
            defer { free(resolved) }
            home = String(cString: resolved)
            for folder in [".Trash", "Downloads", "Library/Caches"] {
                try FileManager.default.createDirectory(atPath: home + "/" + folder, withIntermediateDirectories: true)
            }
        }

        var folder: String { home + "/Library/Application Support/Whole/CleanReceipts" }
        func file(_ id: String) -> String { folder + "/receipt-\(id).json" }
        func text(_ id: String) throws -> String { try String(contentsOfFile: file(id), encoding: .utf8) }
        func advance(days: Double) { clock.withLock { $0 += days * 86_400 } }
        var ids: Set<String> {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
            return Set(names.map { String($0.dropFirst("receipt-".count).dropLast(".json".count)) })
        }

        func writer(
            policy: CleanReceiptRetentionPolicy = .init(),
            sync: @escaping @Sendable (Int32) throws -> Void = { try DeletionFS.sync($0) }
        ) -> CleanReceiptWriter {
            CleanReceiptWriter(
                home: home, policy: policy, lockTimeout: .milliseconds(50), now: { self.clock.withLock { $0 } },
                sync: sync)
        }

        func store(maxReplyBytes: Int = FrameCodec.maxPayloadBytes) -> CleanReceiptStore {
            CleanReceiptStore(testHome: home, maxReplyBytes: maxReplyBytes, now: { self.clock.withLock { $0 } })
        }

        /// A file already in the fake Trash, as if a run had just moved it there.
        func trashed(_ name: String = CleanReceiptTests.secret, trashName: String? = nil) throws -> CleanReceiptRestore
        {
            let trashName = trashName ?? name
            try Data("x".utf8).write(to: URL(fileURLWithPath: home + "/.Trash/" + trashName))
            return try .init(
                originalPath: home + "/Downloads/" + name, originalParent: identity("Downloads"),
                trashFolder: identity(".Trash"), trashName: trashName, object: identity(".Trash/" + trashName),
                contents: nil)
        }

        func identity(_ path: String) throws -> DeletionIdentity {
            var info = stat()
            guard lstat(home + "/" + path, &info) == 0 else { throw POSIXError(.ENOENT) }
            return .init(info)
        }

        func safe(_ id: String, bytes: UInt64? = 10) -> CleanReceiptStart.Item {
            .init(
                id: id, rule: "cache", path: home + "/Library/Caches/" + id, kind: .directory, disposal: .permanently,
                estimatedBytes: bytes)
        }

        func download(_ id: String, name: String = CleanReceiptTests.secret) -> CleanReceiptStart.Item {
            .init(
                id: id, rule: "old-downloads", path: home + "/Downloads/" + name, privateLabel: "Old Downloads item",
                kind: .file, disposal: .trash, estimatedBytes: 7)
        }
    }

    private static func run(
        _ items: [CleanReceiptStart.Item], dryRun: Bool = false, kind: CleanReceipt.Kind = .clean
    ) -> CleanReceiptStart {
        .init(kind: kind, runID: "run", planID: "plan", origin: .cli, command: .apply, dryRun: dryRun, items: items)
    }

    private static func trashed(_ id: String, _ restore: CleanReceiptRestore?) -> CleanReceiptOutcome {
        var outcome = CleanReceiptOutcome(itemID: id, operationID: "op-" + id, outcome: .trashed)
        outcome.restore = restore
        return outcome
    }

    private static func code(_ body: () throws -> Void) -> WholeError.Code? {
        do { try body() } catch let error as WholeError { return error.code } catch {}
        return nil
    }

    // MARK: - Contents

    @Test func mixedRunKeepsEveryFigureApart() async throws {
        let f = try Fixture()
        var items = ["deleted", "failed", "staged", "partial", "waiting"].map { f.safe($0) }
        items += [f.safe("unknown", bytes: nil), f.download("trash")]
        let run = try f.writer().begin(Self.run(items), pinned: [])
        func result(_ id: String, _ outcome: DeletionResult.Outcome, location: String? = nil) throws {
            var value = DeletionResult(path: "", outcome: outcome, deletedBytes: 0, trashedBytes: 0, location: location)
            value.itemID = id
            value.operationID = "op-" + id
            #expect(try run.record(#require(CleanReceiptOutcome(value, disposal: .permanently))))
        }
        try result("deleted", .deleted)
        try result("failed", .failed("rename"))
        try result("staged", .conflict("kept in staging: x"), location: f.home + "/Library/Caches/elsewhere")
        try result("partial", .conflict("disposal interrupted; remaining object restored"))
        try result("unknown", .skipped("appRunning"))
        #expect(try run.record(Self.trashed("trash", f.trashed())))
        f.advance(days: 1)
        try run.finish(freeSpaceChange: -5)

        let receipt = try await f.store().receipt(run.id)
        #expect(
            receipt.items.map(\.outcome) == [.deleted, .failed, .conflict, .conflict, .pending, .skipped, .trashed])
        #expect(
            receipt.items.map(\.reason) == [nil, .systemError, .keptInStaging, .partlyRemoved, nil, .appRunning, nil])
        #expect(receipt.items[2].location == f.home + "/Library/Caches/elsewhere")
        #expect(receipt.items[0].path == f.home + "/Library/Caches/deleted")
        #expect(receipt.items[0].restore?.status == .notRestorable)
        #expect(receipt.items[6].restore == .init(status: .available, checkedAt: Self.start))
        let totals = receipt.receipt.totals
        #expect(totals.deletedBytes == 10)
        #expect(totals.trashedBytes == 7)
        #expect(totals.potentialBytes == 30)
        #expect(totals.unknownSizeItems == 2)
        #expect(totals.freeSpaceChange == -5)
        #expect(receipt.receipt.restorableItems == 1)
        #expect(receipt.receipt.endedAt == Self.start + 86_400)
        #expect(try await f.store().recent().receipts == [receipt.receipt])
    }

    @Test func sumsSaturateAndUnreadableFreeSpaceIsNull() async throws {
        let f = try Fixture()
        let run = try f.writer().begin(Self.run([f.safe("a", bytes: .max), f.safe("b", bytes: .max)]), pinned: [])
        for id in ["a", "b"] { try run.record(.init(itemID: id, outcome: .deleted)) }
        try run.finish(freeSpaceChange: nil)
        let receipt = try await f.store().receipt(run.id)
        #expect(receipt.receipt.totals.deletedBytes == UInt64(Int64.max))
        let json = try String(decoding: WholeJSON.makeEncoder().encode(receipt), as: UTF8.self)
        #expect(json.contains(#""freeSpaceChange":null"#))
        #expect(json.contains(#""status":"not-restorable""#))
    }

    @Test func dryRunRemovesNothingAndHoldsNoPrivateName() async throws {
        let f = try Fixture()
        let run = try f.writer().begin(Self.run([f.safe("a"), f.download("b")], dryRun: true), pinned: nil)
        for (id, disposal) in [("a", DeletionItem.Disposal.permanently), ("b", .trash)] {
            var value = DeletionResult(
                path: "", outcome: .skipped(DeletionWorker.dryRun), deletedBytes: 0, trashedBytes: 0)
            value.itemID = id
            try run.record(#require(CleanReceiptOutcome(value, disposal: disposal)))
        }
        #expect(throws: WholeError.self) { try run.record(.init(itemID: "a", outcome: .deleted)) }
        #expect(throws: WholeError.self) { try run.record(Self.trashed("b", f.trashed())) }
        try run.finish(freeSpaceChange: 99)
        let receipt = try await f.store().receipt(run.id)
        #expect(receipt.receipt.dryRun)
        #expect(receipt.items.map(\.outcome) == [.wouldDelete, .wouldTrash])
        #expect(receipt.items.allSatisfy { $0.restore == nil })
        let totals = receipt.receipt.totals
        #expect([totals.deletedBytes, totals.trashedBytes, totals.potentialBytes] == [0, 0, 17])
        #expect(totals.freeSpaceChange == nil)
        #expect(try !f.text(run.id).contains(Self.secret))
    }

    @Test func undoRecordCountsWhatItPutBack() async throws {
        let f = try Fixture()
        var start = Self.run([f.download("a"), f.download("b")], kind: .undo)
        start.undoes = "0123456789ab"
        let run = try f.writer().begin(start, pinned: [])
        try run.record(.init(itemID: "a", outcome: .restored))
        try run.record(.init(itemID: "b", outcome: .skipped))
        let receipt = try await f.store().receipt(run.id)
        #expect(receipt.receipt.undoes == "0123456789ab")
        #expect(receipt.receipt.totals.restoredBytes == 7)
        #expect(receipt.receipt.totals.potentialBytes == 0)
    }

    @Test func outcomesMustFitTheirItem() throws {
        let f = try Fixture()
        let run = try f.writer().begin(Self.run([f.safe("a"), f.download("b")]), pinned: [])
        let restore = try f.trashed()
        let wrong: [CleanReceiptOutcome] = [
            .init(itemID: "other", outcome: .deleted), .init(itemID: "b", outcome: .deleted),
            .init(itemID: "a", outcome: .wouldDelete), .init(itemID: "a", outcome: .restored),
            .init(itemID: "a", outcome: .pending), .init(itemID: "a", outcome: .unknown), Self.trashed("a", restore),
        ]
        for outcome in wrong { #expect(throws: WholeError.self) { try run.record(outcome) } }
        #expect(try run.record(Self.trashed("b", restore)))
        #expect(throws: WholeError.self) { try f.writer().begin(Self.run([f.safe("a"), f.safe("a")]), pinned: []) }
    }

    @Test func restoreDetailsAreCheckedBeforeAnythingMoves() throws {
        let f = try Fixture()
        let folder = try f.identity("Downloads")
        func make(_ name: String, _ object: DeletionIdentity, _ contents: NestedContentsDigest?) throws {
            _ = try CleanReceiptRestore(
                originalPath: f.home + "/Downloads/x", originalParent: folder, trashFolder: folder, trashName: name,
                object: object, contents: contents)
        }
        let digest = try NestedContentsDigest(root: "/x", entries: [])
        try make("x", folder, digest)
        #expect(throws: DeletionFailure.self) { try make("x", folder, nil) }
        for name in ["", ".", "..", "a/b"] {
            #expect(throws: DeletionFailure.self) { try make(name, folder, digest) }
        }
    }

    // MARK: - Privacy

    @Test func privateNamesStayOnlyInTheRestoreDetailsWhileNeeded() async throws {
        let f = try Fixture()
        let writer = f.writer()
        // Unlabeled below Downloads: the path alone makes it private.
        var unlabeled = f.download("b", name: "Other secret")
        unlabeled.privateLabel = nil
        let run = try writer.begin(Self.run([f.download("a"), unlabeled]), pinned: [])
        #expect(try !f.text(run.id).contains("ecret"))

        var conflict = CleanReceiptOutcome(itemID: "b", outcome: .conflict)
        conflict.location = f.home + "/Downloads/Other secret (restored by Whole)"
        try run.record(conflict)
        #expect(try !f.text(run.id).contains("ecret"))

        let restore = try f.trashed(trashName: Self.secret + " (Whole 1)")
        try run.record(Self.trashed("a", restore))
        #expect(try f.text(run.id).contains(Self.secret))
        #expect(try writer.eligibility(of: "a", in: run.id) == .available(restore))
        let receipt = try await f.store().receipt(run.id)
        #expect(try !String(decoding: WholeJSON.makeEncoder().encode(receipt), as: UTF8.self).contains("ecret"))
        #expect(receipt.items.map(\.label) == ["Old Downloads item", "Protected item"])

        #expect(try writer.settleRestore(of: "a", in: run.id, .restored))
        #expect(try !writer.settleRestore(of: "a", in: run.id, .restored))
        #expect(try writer.eligibility(of: "a", in: run.id) == .restored)
        #expect(try !f.text(run.id).contains("ecret"))
        let after = try await f.store().receipt(run.id)
        #expect(after.receipt.totals == receipt.receipt.totals)
        #expect(after.items[0].outcome == .trashed)
    }

    @Test func eligibilityOfEveryState() throws {
        let f = try Fixture()
        let writer = f.writer()
        let run = try writer.begin(
            Self.run([f.safe("a"), f.download("b"), f.download("c"), f.download("d")]), pinned: [])
        try run.record(.init(itemID: "a", outcome: .deleted))
        try run.record(Self.trashed("b", nil))
        try run.record(.init(itemID: "c", outcome: .skipped))
        #expect(try writer.eligibility(of: "a", in: run.id) == .notRestorable)
        #expect(try writer.eligibility(of: "b", in: run.id) == .unavailable(.detailsMissing))
        for id in ["c", "d", "other"] { #expect(try writer.eligibility(of: id, in: run.id) == .notMoved) }
        #expect(throws: WholeError.self) { try writer.settleRestore(of: "a", in: run.id, .restored) }
        f.advance(days: 90)
        #expect(Self.code { _ = try writer.eligibility(of: "a", in: run.id) } == .cleanReceiptNotFound)
    }

    // MARK: - Durable, repeatable writes

    @Test func oneOutcomeHoweverOftenItIsRecorded() throws {
        let f = try Fixture()
        let run = try f.writer().begin(Self.run([f.safe("a"), f.safe("b")]), pinned: [])
        let deleted = CleanReceiptOutcome(itemID: "a", operationID: "op", outcome: .deleted)
        #expect(try run.record(deleted))
        let size = try f.text(run.id).count
        #expect(try !run.record(deleted))
        // Recovery after a restart, through its own reading of the file.
        let recovery = try f.writer().open(run.id)
        #expect(try !recovery.record(deleted))
        #expect(try !recovery.record(.init(itemID: "a", operationID: "op", outcome: .skipped)))
        #expect(throws: WholeError.self) {
            try recovery.record(.init(itemID: "a", operationID: "another", outcome: .deleted))
        }
        #expect(try f.text(run.id).count == size)

        // A conflict is the one outcome that can still be resolved, also behind the first handle's back.
        #expect(try run.record(.init(itemID: "b", operationID: "op2", outcome: .conflict)))
        #expect(try !run.record(.init(itemID: "b", operationID: "op2", outcome: .conflict)))
        #expect(try recovery.record(.init(itemID: "b", operationID: "op2", outcome: .deleted)))
        #expect(try !run.record(.init(itemID: "b", operationID: "op2", outcome: .conflict)))
        try run.finish(freeSpaceChange: 1)
        try recovery.finish(freeSpaceChange: 2)
        try run.link(sessionID: "s")
        try run.link(sessionID: "s")
        #expect(throws: WholeError.self) { try run.link(sessionID: "t") }
        let document = try f.writer().open(run.id)
        #expect(document.id == run.id)
        #expect(try f.text(run.id).split(separator: "\n").count == 6)
    }

    /// The folder as it was at every sync, before and after: each is a place a crash can stop.
    @Test func everyCrashPointResolvesToOneOutcome() async throws {
        let f = try Fixture()
        let copies = Mutex<[String]>([])
        let folder = f.folder
        let snapshot: @Sendable () -> Void = {
            copies.withLock { copies in
                let copy = f.temp.path + "/crash-\(copies.count)"
                if (try? FileManager.default.copyItem(atPath: folder, toPath: copy)) != nil { copies.append(copy) }
            }
        }
        let writer = f.writer(sync: {
            snapshot()
            try DeletionFS.sync($0)
            snapshot()
        })
        let run = try writer.begin(Self.run([f.download("a"), f.safe("b")]), pinned: [])
        let outcomes = [try Self.trashed("a", f.trashed()), .init(itemID: "b", operationID: "op", outcome: .deleted)]
        for outcome in outcomes { try run.record(outcome) }
        try run.finish(freeSpaceChange: 3)
        let expected = try await f.store().receipt(run.id)

        let points = copies.withLock { $0 }
        #expect(points.count >= 10)
        var withReceipt = 0
        for point in points {
            try FileManager.default.removeItem(atPath: folder)
            try FileManager.default.copyItem(atPath: point, toPath: folder)
            guard f.ids.contains(run.id) else {
                // Before the receipt was published nothing had run.
                #expect(try await f.store().recent().receipts.isEmpty)
                try f.writer().maintain(pinned: [])
                #expect(f.ids.isEmpty)
                continue
            }
            withReceipt += 1
            let recovery = try f.writer().open(run.id)
            for outcome in outcomes + outcomes { _ = try recovery.record(outcome) }
            try recovery.finish(freeSpaceChange: 3)
            #expect(try await f.store().receipt(run.id) == expected)
        }
        #expect(withReceipt >= 6)
    }

    @Test func failedSyncsThrowAndCanBeRepeated() async throws {
        let f = try Fixture()
        let failing = Mutex(false)
        let writer = f.writer(sync: {
            guard !failing.withLock({ $0 }) else { throw DeletionFailure.system("fsync", EIO) }
            try DeletionFS.sync($0)
        })
        failing.withLock { $0 = true }
        #expect(
            Self.code { _ = try writer.begin(Self.run([f.safe("a")]), pinned: []) }
                == .cleanReceiptStorageUnavailable)
        #expect(f.ids.isEmpty)
        failing.withLock { $0 = false }

        let run = try writer.begin(Self.run([f.safe("a")]), pinned: [])
        let before = try f.text(run.id)
        let outcome = CleanReceiptOutcome(itemID: "a", outcome: .deleted)
        failing.withLock { $0 = true }
        #expect(throws: WholeError.self) { try run.record(outcome) }
        #expect(try f.text(run.id) == before)
        failing.withLock { $0 = false }
        #expect(try run.record(outcome))
        // What is already there is synced again before it counts.
        failing.withLock { $0 = true }
        #expect(throws: WholeError.self) { try run.record(outcome) }
        failing.withLock { $0 = false }
        #expect(try !run.record(outcome))
    }

    @Test func aTornLineIsDroppedButADamagedOneIsNot() async throws {
        let f = try Fixture()
        let run = try f.writer().begin(Self.run([f.safe("a"), f.safe("b")]), pinned: [])
        try run.record(.init(itemID: "a", outcome: .deleted))
        func append(_ text: String) throws {
            let handle = try #require(FileHandle(forWritingAtPath: f.file(run.id)))
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(text.utf8))
            try handle.close()
        }
        try append(#"{"outcome":{"_0":{"#)
        #expect(try await f.store().receipt(run.id).items.map(\.outcome) == [.deleted, .pending])
        #expect(try run.record(.init(itemID: "b", outcome: .deleted)))
        #expect(try await f.store().receipt(run.id).items.map(\.outcome) == [.deleted, .deleted])

        try append("{}\n")
        await #expect { try await f.store().receipt(run.id) } throws: {
            ($0 as? WholeError)?.code == .cleanReceiptCorrupt
        }
        #expect(try await f.store().recent() == .init(receipts: [], omittedReceipts: 0, corruptIDs: [run.id]))
        #expect(throws: WholeError.self) { try run.record(.init(itemID: "b", outcome: .deleted)) }
    }

    @Test func unsafeFilesAndFoldersAreRefused() async throws {
        let f = try Fixture()
        let run = try f.writer().begin(Self.run([f.safe("a")]), pinned: [])
        let file = f.file(run.id)
        var info = stat()
        #expect(lstat(file, &info) == 0 && info.st_mode & 0o777 == 0o600)
        #expect(lstat(f.folder, &info) == 0 && info.st_mode & 0o777 == 0o700)

        chmod(file, 0o644)
        #expect(Self.code { _ = try f.writer().open(run.id) } == .cleanReceiptCorrupt)
        chmod(file, 0o600)
        link(file, f.home + "/second")
        #expect(throws: WholeError.self) { try run.record(.init(itemID: "a", outcome: .deleted)) }
        unlink(f.home + "/second")
        rename(file, f.home + "/real")
        symlink(f.home + "/real", file)
        #expect(Self.code { _ = try f.writer().open(run.id) } == .cleanReceiptCorrupt)
        f.advance(days: 1000)
        try f.writer().maintain(pinned: [])
        #expect(lstat(file, &info) == 0)

        chmod(f.folder, 0o755)
        #expect(throws: WholeError.self) { try f.writer().begin(Self.run([f.safe("a")]), pinned: []) }
        rename(f.folder, f.folder + "2")
        symlink(f.folder + "2", f.folder)
        #expect(throws: WholeError.self) { try f.writer().begin(Self.run([f.safe("a")]), pinned: []) }
        for id in ["../../x", "ABCDEF123456", ""] {
            await #expect { try await f.store().receipt(id) } throws: { $0 is WholeError }
        }
    }

    // MARK: - Swapped and excessive files

    /// The path a descriptor has now.
    private static func path(_ file: Int32) -> String {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(file, F_GETPATH, &buffer) == 0 else { return "" }
        return String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    }

    /// Moves a file aside and puts another private one under its name.
    private static func swap(_ path: String, aside: String) {
        rename(path, aside)
        let other = Darwin.open(path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        Darwin.write(other, "other", 5)
        close(other)
    }

    private static let other = Data("other".utf8)

    @Test(arguments: [false, true]) func aSwappedTemporaryFileIsNeitherPublishedNorRemoved(fails: Bool) throws {
        let f = try Fixture()
        let swapped = Mutex<String?>(nil)
        let writer = f.writer(sync: { file in
            let path = Self.path(file)
            if path.contains("/.tmp-") {
                Self.swap(path, aside: f.home + "/aside")
                swapped.withLock { $0 = path }
                if fails { throw DeletionFailure.system("fsync", EIO) }
            }
            try DeletionFS.sync(file)
        })
        #expect(
            Self.code { _ = try writer.begin(Self.run([f.safe("a")]), pinned: []) }
                == .cleanReceiptStorageUnavailable)
        let path = try #require(swapped.withLock { $0 })
        #expect(FileManager.default.contents(atPath: path) == Self.other)
        #expect(
            try FileManager.default.contentsOfDirectory(atPath: f.folder) == [(path as NSString).lastPathComponent])
    }

    @Test func aRewriteNeverPublishesASwappedOrLinkedTemporaryFile() throws {
        let f = try Fixture()
        let run = try f.writer().begin(Self.run([f.download("a")]), pinned: [])
        try run.record(Self.trashed("a", f.trashed()))
        let before = try f.text(run.id)
        let attacks: [@Sendable (String) -> Void] = [
            { Self.swap($0, aside: f.home + "/aside") }, { link($0, f.home + "/linked") }, { chmod($0, 0o644) },
        ]
        for attack in attacks {
            let writer = f.writer(sync: { file in
                let path = Self.path(file)
                if path.contains("/.tmp-") { attack(path) }
                try DeletionFS.sync(file)
            })
            #expect(throws: WholeError.self) { try writer.settleRestore(of: "a", in: run.id, .restored) }
            #expect(try f.text(run.id) == before)
        }
    }

    @Test(arguments: [false, true]) func aReceiptSwappedOncePublishedIsKept(fails: Bool) throws {
        let f = try Fixture()
        let folder = f.folder
        // So only the publishing sync is of this folder once it holds a receipt.
        let swapped = Mutex(false)
        let writer = f.writer(sync: { file in
            if Self.path(file) == folder, let id = f.ids.first {
                Self.swap(f.file(id), aside: f.home + "/aside")
                swapped.withLock { $0 = true }
                if fails { throw DeletionFailure.system("fsync", EIO) }
            }
            try DeletionFS.sync(file)
        })
        #expect(
            Self.code { _ = try writer.begin(Self.run([f.safe("a")]), pinned: []) }
                == .cleanReceiptStorageUnavailable)
        #expect(swapped.withLock { $0 })
        #expect(f.ids.count == 1)
        #expect(FileManager.default.contents(atPath: f.file(try #require(f.ids.first))) == Self.other)
    }

    /// Or the recovery intent would be cleared with nothing to show for it.
    @Test func anOutcomeInASwappedReceiptIsNotRecorded() throws {
        let f = try Fixture()
        let armed = Mutex(false)
        let writer = f.writer(sync: { file in
            if armed.withLock({ $0 }) { Self.swap(Self.path(file), aside: f.home + "/aside") }
            try DeletionFS.sync(file)
        })
        let run = try writer.begin(Self.run([f.safe("a")]), pinned: [])
        armed.withLock { $0 = true }
        #expect(throws: WholeError.self) { try run.record(.init(itemID: "a", outcome: .deleted)) }
        #expect(FileManager.default.contents(atPath: f.file(run.id)) == Self.other)
    }

    private func put(_ path: String, _ data: Data = Data()) {
        #expect(FileManager.default.createFile(atPath: path, contents: data, attributes: [.posixPermissions: 0o600]))
    }

    @Test func aFolderWithTooManyEntriesIsRefusedBeforeAnythingGoes() async throws {
        let f = try Fixture()
        let run = try f.writer().begin(Self.run([f.safe("a")]), pinned: [])
        let temporary = f.folder + "/.tmp-" + UUID().uuidString.lowercased()
        put(temporary)
        // With the receipt and the temporary file: exactly the limit.
        for index in 2..<CleanReceiptStorage.maxDirectoryEntries { put(f.folder + "/x\(index)") }
        #expect(try await f.store().recent().receipts.map(\.id) == [run.id])
        put(f.folder + "/one more")
        f.advance(days: 1000)
        await #expect { try await f.store().recent() } throws: {
            ($0 as? WholeError)?.code == .cleanReceiptStorageUnavailable
        }
        #expect(Self.code { try f.writer().maintain(pinned: []) } == .cleanReceiptStorageUnavailable)
        #expect(
            Self.code { _ = try f.writer().begin(Self.run([f.safe("a")]), pinned: []) }
                == .cleanReceiptStorageUnavailable)
        #expect(FileManager.default.fileExists(atPath: temporary))
        #expect(FileManager.default.fileExists(atPath: f.file(run.id)))

        unlink(f.folder + "/one more")
        try f.writer().maintain(pinned: [])
        #expect(!FileManager.default.fileExists(atPath: temporary))
        #expect(!FileManager.default.fileExists(atPath: f.file(run.id)))
    }

    @Test func receiptsTooLargeToReadTogetherAreRefusedBeforeAnythingGoes() async throws {
        let f = try Fixture()
        var policy = CleanReceiptRetentionPolicy()
        policy.maxReceiptBytes = 4096
        policy.maxTotalBytes = 8192
        policy.reservedBytes = 0
        let writer = f.writer(policy: policy)
        let store = CleanReceiptStore(testHome: f.home, policy: policy)
        let run = try writer.begin(Self.run([f.safe("a")]), pinned: [])
        let temporary = f.folder + "/.tmp-" + UUID().uuidString.lowercased()
        put(temporary)
        // 20480 bytes may be read. Files too large or unsafe to be opened don't count.
        let block = Data(repeating: 120, count: 4096)
        for index in 0..<4 { put(f.file("0000000\(index)"), block) }
        put(f.file("aaaaaaaa"), block + block)
        put(f.file("bbbbbbbb"), block)
        chmod(f.file("bbbbbbbb"), 0o644)
        #expect(try await store.recent().corruptIDs.count == 6)
        put(f.file("00000004"), block)
        let before = f.ids

        await #expect { try await store.recent() } throws: {
            ($0 as? WholeError)?.code == .cleanReceiptStorageUnavailable
        }
        f.advance(days: 1000)
        #expect(Self.code { try writer.maintain(pinned: []) } == .cleanReceiptStorageUnavailable)
        #expect(
            Self.code { _ = try writer.begin(Self.run([f.safe("a")]), pinned: []) } == .cleanReceiptStorageUnavailable)
        #expect(f.ids == before)
        #expect(FileManager.default.fileExists(atPath: temporary))
        #expect(try writer.open(run.id).id == run.id)
    }

    /// The largest files APFS allows: the sum of their sizes would overflow.
    @Test func sparseFilesOfAbsurdSizeAreOnlyDamaged() throws {
        let f = try Fixture()
        _ = try f.writer().begin(Self.run([f.safe("a")]), pinned: [])
        for index in 10_000_000..<10_000_600 {
            let id = String(index)
            put(f.file(id))
            #expect(truncate(f.file(id), 1 << 54) == 0)
        }
        #expect(Self.code { _ = try f.writer().begin(Self.run([f.safe("a")]), pinned: []) } == .cleanReceiptStorageFull)
    }

    /// A label is stored and shown, so it can't be what the caller or a damaged file says.
    @Test func onlyFixedLabelsAreWrittenOrShown() async throws {
        let f = try Fixture()
        var named = f.download("a")
        named.privateLabel = Self.secret
        var relative = f.safe("b")
        relative.path = f.home + "/Library/../Downloads/" + Self.secret
        let run = try f.writer().begin(Self.run([named, relative, f.download("c"), f.safe("d")]), pinned: [])
        #expect(try !f.text(run.id).contains("ecret"))

        func labels() async throws -> [String?] {
            let receipt = try await f.store().receipt(run.id)
            let json = try String(decoding: WholeJSON.makeEncoder().encode(receipt), as: UTF8.self)
            #expect(!json.contains("ecret"))
            #expect(receipt.items.map { $0.path == nil } == receipt.items.map { $0.label != nil })
            return receipt.items.map(\.label)
        }
        let expected = ["Protected item", "Protected item", "Old Downloads item", nil]
        #expect(try await labels() == expected)

        // The same from a file that says otherwise: another label, or none and no path.
        let text = try f.text(run.id)
        let forged = text.replacingOccurrences(of: "Old Downloads item", with: Self.secret)
        #expect(forged != text)
        try Data(forged.utf8).write(to: URL(fileURLWithPath: f.file(run.id)))
        #expect(try await labels() == ["Protected item", "Protected item", "Protected item", nil])
        let unlabeled = text.replacingOccurrences(of: #""label":"Protected item","#, with: "")
        #expect(unlabeled != text)
        try Data(unlabeled.utf8).write(to: URL(fileURLWithPath: f.file(run.id)))
        #expect(try await labels() == expected)

        // A rewrite drops the forged text from the disk too.
        try Data(forged.utf8).write(to: URL(fileURLWithPath: f.file(run.id)))
        let writer = f.writer()
        try writer.open(run.id).record(Self.trashed("a", f.trashed()))
        #expect(try writer.settleRestore(of: "a", in: run.id, .restored))
        #expect(try !f.text(run.id).contains("ecret"))
    }

    @Test func readingCreatesNothingAndABusyLockTimesOut() async throws {
        let f = try Fixture()
        #expect(try await f.store().recent().receipts.isEmpty)
        await #expect { try await f.store().receipt("0123456789ab") } throws: {
            ($0 as? WholeError)?.code == .cleanReceiptNotFound
        }
        await #expect { try await f.store().receipt("../x") } throws: {
            ($0 as? WholeError)?.code == .cleanReceiptInvalidID
        }
        #expect(!FileManager.default.fileExists(atPath: f.folder))
        let run = try f.writer().begin(Self.run([f.safe("a")]), pinned: [])
        let other = try DeletionFD(Darwin.open(f.folder, DeletionFS.directoryFlags))
        #expect(other.lockExclusive() == nil)
        #expect(Self.code { _ = try run.record(.init(itemID: "a", outcome: .deleted)) } == .timeout)
        #expect(
            Self.code { _ = try CleanReceiptWriter(home: nil).begin(Self.run([]), pinned: []) }
                == .cleanReceiptStorageUnavailable)
    }

    @Test func aLongReceiptIsCutToOneReply() async throws {
        let f = try Fixture()
        let items = (0..<200).map { f.safe("item-\($0)") }
        let id = try f.writer().begin(Self.run(items), pinned: []).id
        let receipt = try await f.store(maxReplyBytes: 10_000).receipt(id)
        #expect(receipt.items.count > 1)
        #expect(receipt.items.count + receipt.omittedItems == 200)
        #expect(receipt.receipt.totals.potentialBytes == 2000)
        #expect(try WholeJSON.makeEncoder().encode(receipt).count <= 10_000)
    }

    // MARK: - Retention

    /// Room for `count` receipts, one of them reserved for runs that move nothing to the Trash.
    private static func policy(_ count: Int) -> CleanReceiptRetentionPolicy {
        var policy = CleanReceiptRetentionPolicy()
        policy.maxReceipts = count
        policy.reservedReceipts = 1
        return policy
    }

    /// A finished run with one trashed item.
    private func trashRun(_ f: Fixture, _ writer: CleanReceiptWriter, _ name: String) throws -> String {
        let restore = try f.trashed(name)
        let run = try writer.begin(Self.run([f.download("a", name: name)]), pinned: [])
        try run.record(Self.trashed("a", restore))
        try run.finish(freeSpaceChange: nil)
        f.advance(days: 1)
        return run.id
    }

    @Test func atTheCapOnlyReceiptsWithNothingToRestoreMakeRoom() async throws {
        let f = try Fixture()
        let writer = f.writer(policy: Self.policy(4))
        let first = try trashRun(f, writer, "one")
        let second = try trashRun(f, writer, "two")
        let safe = try writer.begin(Self.run([f.safe("a")]), pinned: [])
        try safe.record(.init(itemID: "a", outcome: .deleted))
        try safe.finish(freeSpaceChange: nil)
        f.advance(days: 1)
        // The Safe receipt goes first, though it's the newest: the older ones can still be restored.
        let third = try trashRun(f, writer, "three")
        #expect(f.ids == [first, second, third])

        // All restorable: another Trash run is refused before it starts, a Safe run isn't.
        let item = f.download("a", name: "four")
        #expect(Self.code { _ = try writer.begin(Self.run([item]), pinned: []) } == .cleanReceiptStorageFull)
        #expect(f.ids == [first, second, third])
        let reserved = try writer.begin(Self.run([f.safe("a")]), pinned: []).id
        #expect(f.ids == [first, second, third, reserved])

        // An unreadable Trash proves nothing.
        rename(f.home + "/.Trash", f.home + "/Hidden")
        #expect(Self.code { _ = try writer.begin(Self.run([item]), pinned: []) } == .cleanReceiptStorageFull)
        rename(f.home + "/Hidden", f.home + "/.Trash")
        #expect(f.ids == [first, second, third, reserved])

        // Once something left the Trash, only its receipt goes, unless a recovery intent names it.
        unlink(f.home + "/.Trash/two")
        #expect(throws: WholeError.self) { try writer.begin(Self.run([item]), pinned: nil) }
        #expect(throws: WholeError.self) { try writer.begin(Self.run([item]), pinned: [second]) }
        let fourth = try writer.begin(Self.run([item]), pinned: []).id
        #expect(f.ids == [first, third, fourth])
    }

    @Test func theByteCapCountsWhatTheRunWillStillWrite() throws {
        let f = try Fixture()
        var policy = CleanReceiptRetentionPolicy()
        policy.maxReceiptBytes = 4096
        #expect(
            Self.code {
                _ = try f.writer(policy: policy).begin(Self.run((0..<20).map { f.safe("\($0)") }), pinned: [])
            } == .replyTooLarge)
        policy.maxReceiptBytes = 1 << 20
        policy.maxTotalBytes = 12_000
        policy.reservedBytes = 4000
        let writer = f.writer(policy: policy)
        _ = try trashRun(f, writer, "one")
        _ = try trashRun(f, writer, "two")
        let item = f.download("a", name: "three")
        #expect(throws: WholeError.self) { for _ in 0..<9 { _ = try trashRun(f, writer, UUID().uuidString) } }
        #expect(Self.code { _ = try writer.begin(Self.run([item]), pinned: []) } == .cleanReceiptStorageFull)
        _ = try writer.begin(Self.run([f.safe("a")]), pinned: [])
    }

    /// The reservation holds for the longest names, all of them escaped.
    @Test func outcomesNeverOutgrowTheirReservation() throws {
        let f = try Fixture()
        let name = String(repeating: "\"", count: 255)
        let restore = try f.trashed(name)
        var low = 1024
        var policy = CleanReceiptRetentionPolicy()
        // The smallest limit `begin` accepts.
        while true {
            policy.maxReceiptBytes = low
            guard let run = try? f.writer(policy: policy).begin(Self.run([f.download("a", name: name)]), pinned: [])
            else {
                low += 64
                continue
            }
            try run.record(.init(itemID: "a", operationID: UUID().uuidString, outcome: .conflict))
            var outcome = Self.trashed("a", restore)
            outcome.operationID = nil
            #expect(try run.record(outcome))
            try run.finish(freeSpaceChange: .min)
            try run.link(sessionID: "0123456789abcdef")
            return
        }
    }

    @Test func maintenanceExpiresAndForgetsNamesNoLongerInTheTrash() async throws {
        let f = try Fixture()
        let writer = f.writer()
        let kept = try trashRun(f, writer, "Kept secret")
        let emptied = try trashRun(f, writer, "Emptied secret")
        let replaced = try trashRun(f, writer, "Replaced secret")
        unlink(f.home + "/.Trash/Emptied secret")
        try Data("y".utf8).write(to: URL(fileURLWithPath: f.home + "/.Trash/new"))
        rename(f.home + "/.Trash/new", f.home + "/.Trash/Replaced secret")

        try writer.maintain(pinned: nil)
        #expect(try f.text(emptied).contains("secret"))
        try writer.maintain(pinned: [emptied])
        #expect(try f.text(emptied).contains("secret"))
        try writer.maintain(pinned: [])
        #expect(try f.text(kept).contains("secret"))
        #expect(try !f.text(emptied).contains("secret"))
        #expect(try !f.text(replaced).contains("secret"))
        let now = Self.start + 3 * 86_400
        func state(_ id: String) async throws -> CleanReceiptRestoreState? {
            let receipt = try await f.store().receipt(id)
            #expect(receipt.receipt.totals.trashedBytes == 7)
            return receipt.items[0].restore
        }
        #expect(try await state(kept) == .init(status: .available, checkedAt: now))
        #expect(try await state(emptied) == .init(status: .unavailable, reason: .notInTrash, checkedAt: now))
        #expect(try await state(replaced) == .init(status: .unavailable, reason: .replaced, checkedAt: now))

        f.advance(days: 87)
        #expect(try await f.store().recent().receipts.map(\.id) == [replaced, emptied])
        try writer.maintain(pinned: [kept])
        #expect(f.ids == [kept, emptied, replaced])
        try writer.maintain(pinned: [])
        #expect(f.ids == [emptied, replaced])
        // The Trash itself is only ever read.
        #expect(FileManager.default.fileExists(atPath: f.home + "/.Trash/Kept secret"))
    }

    @Test func unreadableIntentsKeepWhatTheyMightNeed() throws {
        let f = try Fixture()
        let writer = f.writer(policy: Self.policy(2))
        let interrupted = try writer.begin(Self.run([f.safe("a")]), pinned: nil)
        f.advance(days: 100)
        try writer.maintain(pinned: nil)
        let conflicted = try writer.begin(Self.run([f.safe("a")]), pinned: nil)
        try conflicted.record(.init(itemID: "a", operationID: "op", outcome: .conflict))
        try conflicted.finish(freeSpaceChange: nil)
        #expect(Self.code { _ = try writer.begin(Self.run([f.safe("a")]), pinned: nil) } == .cleanReceiptStorageFull)
        #expect(f.ids == [interrupted.id, conflicted.id])
        _ = try writer.begin(Self.run([f.safe("a")]), pinned: [conflicted.id])
        #expect(!f.ids.contains(interrupted.id))
        #expect(f.ids.contains(conflicted.id))
    }
}
