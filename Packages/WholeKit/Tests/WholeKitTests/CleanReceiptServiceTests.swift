import Darwin
import Foundation
import Testing
import WholeTestSupport

@testable import WholeKit

/// Everything is under a temporary fake home, with a fake Trash. Nothing here runs the chokepoint.
@Suite(.serialized) struct CleanReceiptServiceTests {
    static let start = Date(timeIntervalSince1970: 1_800_000_000)
    static let secret = "Secret tax 2025"

    private struct Fixture {
        let temp = TempDir()
        let home: String

        init() throws {
            guard let resolved = realpath(temp.path, nil) else { throw POSIXError(.EIO) }
            defer { free(resolved) }
            home = String(cString: resolved)
            for folder in [".Trash", "Downloads", "Library/Caches"] {
                try FileManager.default.createDirectory(atPath: home + "/" + folder, withIntermediateDirectories: true)
            }
        }

        func folder(_ flavor: Flavor = .release) -> String {
            home + "/Library/Application Support/\(flavor.supportDirectoryName)/CleanReceipts"
        }

        func router(_ flavor: Flavor = .release, at date: Date = CleanReceiptServiceTests.start) -> IPCRouter {
            let service = CleanReceiptService(
                store: CleanReceiptStore(
                    testHome: home, flavor: flavor, lockTimeout: .milliseconds(50), now: { date }))
            return IPCRouter(CleanReceiptService.methods.map { ($0, service) })
        }

        /// A live run that deleted a cache and moved a private download to the Trash. Both names are on disk.
        func mixedRun(_ flavor: Flavor = .release) throws -> String {
            let secret = CleanReceiptServiceTests.secret
            try Data("x".utf8).write(to: URL(fileURLWithPath: home + "/.Trash/" + secret))
            let writer = CleanReceiptWriter(home: home, flavor: flavor, now: { CleanReceiptServiceTests.start })
            let run = try writer.begin(
                .init(
                    runID: "run", planID: "plan", origin: .app, command: .apply, dryRun: false,
                    items: [
                        .init(
                            id: "p-1", rule: "cache", path: home + "/Library/Caches/one", kind: .directory,
                            disposal: .permanently, estimatedBytes: 10),
                        .init(
                            id: "p-2", rule: "old-downloads", path: home + "/Downloads/" + secret,
                            privateLabel: "Old Downloads item", kind: .file, disposal: .trash, estimatedBytes: 7),
                        .init(
                            id: "p-3", rule: "cache", path: home + "/Library/Caches/two", kind: .directory,
                            disposal: .permanently, estimatedBytes: nil),
                    ]), pinned: [])
            try run.record(.init(itemID: "p-1", outcome: .deleted))
            var trashed = CleanReceiptOutcome(itemID: "p-2", operationID: "op", outcome: .trashed)
            trashed.restore = try .init(
                originalPath: home + "/Downloads/" + secret, originalParent: identity("Downloads"),
                trashFolder: identity(".Trash"), trashName: secret, object: identity(".Trash/" + secret),
                contents: nil)
            try run.record(trashed)
            try run.record(.init(itemID: "p-3", outcome: .skipped))
            try run.finish(freeSpaceChange: -5)
            return run.id
        }

        private func identity(_ path: String) throws -> DeletionIdentity {
            var info = stat()
            guard lstat(home + "/" + path, &info) == 0 else { throw POSIXError(.ENOENT) }
            return .init(info)
        }
    }

    private static func show(_ id: String) -> JSONValue { .object(["receiptId": .string(id)]) }

    private static func data(_ reply: IPCReply) throws -> JSONValue {
        switch reply {
        case .data(let value): return value
        case .failure(let error): throw error
        }
    }

    private static func error(_ reply: IPCReply) -> WholeError? {
        guard case .failure(let error) = reply else { return nil }
        return error
    }

    // MARK: - Replies

    @Test func listsAndShowsWithSeparateFiguresAndNoPrivateName() async throws {
        let f = try Fixture()
        let id = try f.mixedRun()
        #expect(try String(contentsOfFile: f.folder() + "/receipt-\(id).json", encoding: .utf8).contains(Self.secret))
        let list = try Self.data(await f.router().respond(to: "clean.receipt.list", params: .object([:])))
        let shown = try Self.data(await f.router().respond(to: "clean.receipt.show", params: Self.show(id)))

        let receipt = try WholeJSON.decode(CleanReceipt.self, from: shown)
        #expect(receipt.receipt.id == id && receipt.receipt.origin == .app)
        #expect(try WholeJSON.decode(CleanReceiptList.self, from: list).receipts == [receipt.receipt])
        let totals = receipt.receipt.totals
        #expect([totals.deletedBytes, totals.trashedBytes, totals.potentialBytes] == [10, 7, 0])
        #expect(totals.unknownSizeItems == 1 && totals.freeSpaceChange == -5)
        #expect(receipt.items[1].label == "Old Downloads item" && receipt.items[1].path == nil)
        #expect(receipt.items[1].restore?.status == .available)

        for reply in [list, shown] {
            let text = try String(decoding: WholeJSON.makeEncoder().encode(reply), as: UTF8.self)
            for name in [Self.secret, "Downloads/", ".Trash", "trashName", "originalPath"] {
                #expect(!text.contains(name), "\(name) in \(text)")
            }
        }
        let text = try String(decoding: WholeJSON.makeEncoder().encode(shown), as: UTF8.self)
        #expect(text.contains(#""estimatedBytes":null"#))
    }

    @Test func readsOnlyItsOwnFlavor() async throws {
        let f = try Fixture()
        let id = try f.mixedRun(.debug)
        let params = Self.show(id)
        #expect(
            Self.error(await f.router().respond(to: "clean.receipt.show", params: params))?.code
                == .cleanReceiptNotFound)
        _ = try Self.data(await f.router(.debug).respond(to: "clean.receipt.show", params: params))
    }

    @Test func withoutReceiptsItListsNoneAndCreatesNothing() async throws {
        let f = try Fixture()
        let list = try Self.data(await f.router().respond(to: "clean.receipt.list", params: .object([:])))
        #expect(
            try WholeJSON.decode(CleanReceiptList.self, from: list)
                == .init(receipts: [], omittedReceipts: 0, corruptIDs: []))
        let reply = await f.router().respond(to: "clean.receipt.show", params: Self.show("0123456789ab"))
        #expect(Self.error(reply)?.code == .cleanReceiptNotFound)
        #expect(!FileManager.default.fileExists(atPath: f.home + "/Library/Application Support"))
    }

    // MARK: - Refusals

    @Test(arguments: [
        JSONValue.null, .array([]), .object([:]), .string("0123456789ab"),
        .object(["receiptId": .null]), .object(["receiptId": .int(12_345_678)]),
        .object(["receiptId": .array([.string("0123456789ab")])]),
        .object(["receiptID": .string("0123456789ab")]),
        .object(["receiptId": .string("0123456789ab"), "path": .string("/Users/me/Downloads/Secret tax 2025")]),
        .object(["receiptId": .string("0123456789ab"), "origin": .string("app")]),
        .object(["receiptId": .string("0123456789ab"), "flavor": .string("release")]),
    ])
    func malformedShowParametersAreUsage(_ params: JSONValue) async throws {
        let error = Self.error(await (try Fixture()).router().respond(to: "clean.receipt.show", params: params))
        #expect(error?.code == .usage)
        #expect(error?.message.contains(Self.secret) == false)
    }

    @Test(arguments: [
        "", "0123456", "0123456789abcdef0", "0123456789AB", "0123456789ag", "../0123456789", "01234567\n",
        "01234567\u{0}", "０１２３４５６７", "/Users/me/Downloads/Secret tax 2025",
    ])
    func invalidIDsAreRefusedWithoutRepeatingThem(_ id: String) async throws {
        let f = try Fixture()
        // Refused before the storage is opened, which would fail here.
        try FileManager.default.createDirectory(atPath: f.folder(), withIntermediateDirectories: true)
        #expect(chmod(f.folder(), 0o755) == 0)
        let error = Self.error(await f.router().respond(to: "clean.receipt.show", params: Self.show(id)))
        #expect(error == WholeError(.cleanReceiptInvalidID, "Invalid receipt id."))
    }

    @Test(arguments: [
        JSONValue.null, .array([]), .object(["limit": .int(1)]), .object(["origin": .string("app")]),
        .object(["path": .string("/tmp")]),
    ])
    func listTakesNoParameters(_ params: JSONValue) async throws {
        let error = Self.error(await (try Fixture()).router().respond(to: "clean.receipt.list", params: params))
        #expect(error?.code == .usage)
    }

    @Test func unknownMethodIsUnsupported() async throws {
        let service = CleanReceiptService(store: CleanReceiptStore(testHome: nil))
        let error = Self.error(await service.respond(to: "clean.receipt.delete", params: .object([:])))
        #expect(error?.code == .unsupportedMethod)
    }

    // MARK: - Damage

    @Test func aDamagedReceiptIsNamedWithoutItsContents() async throws {
        let f = try Fixture()
        let (good, bad) = (try f.mixedRun(), try f.mixedRun())
        let before = try Self.data(await f.router().respond(to: "clean.receipt.show", params: Self.show(good)))
        let file = f.folder() + "/receipt-\(bad).json"
        let text = try String(contentsOfFile: file, encoding: .utf8)
        let handle = try #require(FileHandle(forWritingAtPath: file))
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data((String(text.dropFirst(20))).utf8))
        try handle.close()

        let error = try #require(
            Self.error(await f.router().respond(to: "clean.receipt.show", params: Self.show(bad))))
        #expect(error.code == .cleanReceiptCorrupt && error.message.contains(bad))
        #expect(!error.message.contains(Self.secret) && error.hint?.contains(Self.secret) != true)
        let list = try WholeJSON.decode(
            CleanReceiptList.self,
            from: Self.data(await f.router().respond(to: "clean.receipt.list", params: .object([:]))))
        #expect(list.corruptIDs == [bad] && list.receipts.map(\.id) == [good])
        #expect(try Self.data(await f.router().respond(to: "clean.receipt.show", params: Self.show(good))) == before)
    }

    @Test func unsafeStorageAndExpiredReceiptsAreErrors() async throws {
        let f = try Fixture()
        let params = Self.show(try f.mixedRun())
        let later = Self.start + 91 * 86_400
        #expect(
            Self.error(await f.router(at: later).respond(to: "clean.receipt.show", params: params))?.code
                == .cleanReceiptNotFound)
        #expect(chmod(f.folder(), 0o755) == 0)
        for (method, params) in [("clean.receipt.show", params), ("clean.receipt.list", .object([:]))] {
            let error = Self.error(await f.router().respond(to: method, params: params))
            #expect(error?.code == .cleanReceiptStorageUnavailable)
            #expect(error?.message.contains(f.home) == false)
        }
    }
}
