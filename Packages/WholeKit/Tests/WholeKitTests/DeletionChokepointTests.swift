import Darwin
import Foundation
import Synchronization
import Testing

@testable import WholeKit

/// Every mutation, including cleanup and race hooks, is below this test's own mkdtemp root.
final class DeletionFixture: @unchecked Sendable {
    let root: String
    let home: String
    let outside: String
    let sentinel: String
    let fm = FileManager.default

    init() throws {
        var template = Array((fm.temporaryDirectory.path + "/whole-delete-XXXXXX").utf8CString)
        let made = try template.withUnsafeMutableBufferPointer { buffer -> String in
            guard let path = mkdtemp(buffer.baseAddress!) else { throw POSIXError(.EIO) }
            return String(cString: path)
        }
        guard let resolved = realpath(made, nil) else { throw POSIXError(.EIO) }
        root = String(cString: resolved)
        free(resolved)
        home = root + "/home"
        outside = root + "/outside"
        sentinel = outside + "/sentinel"
        try directory(home + "/Library/Application Support/Whole")
        try directory(home + "/.Trash")
        try directory(home + "/Library/Caches/test")
        try directory(outside)
        try Data("keep me".utf8).write(to: URL(fileURLWithPath: sentinel))
    }

    deinit { try? fm.removeItem(atPath: root) }
    var itemPath: String { home + "/Library/Caches/test/item" }
    var staging: String { home + "/Library/Application Support/Whole/DeletionStaging" }
    func directory(_ path: String) throws { try fm.createDirectory(atPath: path, withIntermediateDirectories: true) }
    func file(_ path: String, _ text: String = "original") throws {
        try directory((path as NSString).deletingLastPathComponent)
        try Data(text.utf8).write(to: URL(fileURLWithPath: path))
    }
    func text(_ path: String) throws -> String { try String(contentsOfFile: path, encoding: .utf8) }
    func exists(_ path: String) -> Bool { fm.fileExists(atPath: path) }
    func sentinelSurvives() throws { #expect(try text(sentinel) == "keep me") }
    func children(_ path: String) throws -> [String] { try fm.contentsOfDirectory(atPath: path) }

    func plan(_ path: String? = nil, regenerates: Bool = false, trash: Bool = false) async throws -> DeletionItem {
        let path = path ?? itemPath
        var info = stat()
        guard lstat(path, &info) == 0 else { throw POSIXError(.ENOENT) }
        let directory = info.st_mode & S_IFMT == S_IFDIR
        let contents =
            directory && (trash || !regenerates)
            ? await DeletionChokepoint(testHome: home, live: false).contentsSnapshot(of: path) : nil
        return DeletionItem(
            path: path, device: info.st_dev, inode: info.st_ino,
            modifiedSeconds: Int64(info.st_mtimespec.tv_sec), modifiedNanoseconds: Int64(info.st_mtimespec.tv_nsec),
            kind: directory ? .directory : .file, regenerates: regenerates, estimatedBytes: 123,
            disposal: trash ? .trash : .permanently,
            contents: contents)
    }
    func withPath(_ item: DeletionItem, _ path: String, device: Int32? = nil) -> DeletionItem {
        DeletionItem(
            path: path, device: device ?? item.device, inode: item.inode, modifiedSeconds: item.modifiedSeconds,
            modifiedNanoseconds: item.modifiedNanoseconds, kind: item.kind, regenerates: item.regenerates,
            estimatedBytes: item.estimatedBytes, disposal: item.disposal, contents: item.contents)
    }
    func withContents(_ item: DeletionItem, _ contents: [DeletionItem.ContentsEntry]) -> DeletionItem {
        DeletionItem(
            path: item.path, device: item.device, inode: item.inode, modifiedSeconds: item.modifiedSeconds,
            modifiedNanoseconds: item.modifiedNanoseconds, kind: item.kind, regenerates: item.regenerates,
            estimatedBytes: item.estimatedBytes, disposal: item.disposal, contents: contents)
    }
}

@Suite struct DeletionChokepointTests {
    private func skipped(_ result: DeletionResult) -> Bool {
        if case .skipped = result.outcome { return true }
        return false
    }
    private func conflict(_ result: DeletionResult) -> Bool {
        if case .conflict = result.outcome { return true }
        return false
    }

    private static let requiredNever = [
        "Documents", "Desktop", "Pictures", "Photos", "Library/Mail", "Library/Keychains",
        "Library/Mobile Documents", "Library/Application Support/MobileSync/Backup",
        "Library/Preferences", "Library/HTTPStorages", ".claude", ".codex",
        "Library/Containers/com.docker.docker", "Parallels", "Virtual Machines.localized",
    ]

    @Test(
        arguments: (requiredNever + DeletionPolicy.never).flatMap {
            [$0, $0.uppercased(), $0.decomposedStringWithCanonicalMapping]
        })
    func neverPaths(_ path: String) async throws {
        let fixture = try DeletionFixture()
        try fixture.file(fixture.itemPath)
        let target = fixture.home + "/" + path + "/valuable"
        try fixture.file(target)
        let hostile = try await fixture.plan(target)
        let run = await DeletionChokepoint(testHome: fixture.home).run([hostile])
        #expect(skipped(run.items[0]))
        #expect(fixture.exists(fixture.itemPath))
        #expect(fixture.exists(target))
        try fixture.sentinelSurvives()
    }

    @Test(arguments: [
        "", "/", "/Library", "/Applications", "/System", "/usr", "/private", "/Volumes", "~", "relative",
        "HOME", "HOME/Library", "HOME/Downloads", "HOME/Applications", "HOME/Library/Caches", "HOME/Library/Logs",
        "HOME/.cache", "HOME/Library/Developer",
        "HOME/.CACHE", "HOME/LIBRARY/DEVELOPER",
        "HOME/Library/Caches/test/../item", "HOME/Library/Caches/test/\u{0}item", "HOME/Library/Caches/test/\nitem",
        "HOME/Library/Caches/Café.APP/file", "HOME/Library/Caches/Cafe\u{301}.app/file",
        "HOME/Library/Caches/test/disk.VMWAREVM/file", "HOME/Library/Caches/test/disk.utm/file",
    ])
    func hostilePaths(_ path: String) async throws {
        let fixture = try DeletionFixture()
        try fixture.file(fixture.itemPath)
        let hostile = fixture.withPath(
            try await fixture.plan(), path.replacingOccurrences(of: "HOME", with: fixture.home))
        let run = await DeletionChokepoint(testHome: fixture.home).run([hostile])
        #expect(skipped(run.items[0]))
        #expect(fixture.exists(fixture.itemPath))
        try fixture.sentinelSurvives()
    }

    @Test func symlinkedAncestorAndFinalEntry() async throws {
        let fixture = try DeletionFixture()
        try fixture.fm.createSymbolicLink(atPath: fixture.itemPath, withDestinationPath: fixture.outside)
        let plan = try await fixture.plan()
        let worker = DeletionChokepoint(testHome: fixture.home)
        let run = await worker.run([plan, fixture.withPath(plan, fixture.itemPath + "/sentinel")])
        #expect(run.items.allSatisfy { skipped($0) })
        try fixture.sentinelSurvives()
    }

    @Test(arguments: [false, true]) func successfulDisposals(_ trash: Bool) async throws {
        let fixture = try DeletionFixture()
        try fixture.file(fixture.itemPath)
        let run = await DeletionChokepoint(testHome: fixture.home).run([try await fixture.plan(trash: trash)])
        #expect(run.items[0].path == fixture.itemPath)
        #expect(run.items[0].outcome == (trash ? .trashed : .deleted))
        #expect(run.items[0].deletedBytes == (trash ? 0 : 123))
        #expect(run.items[0].trashedBytes == (trash ? 123 : 0))
        #expect(run.freeSpaceChange != nil)
        #expect(!fixture.exists(fixture.itemPath))
        if trash {
            let name = try #require(fixture.children(fixture.home + "/.Trash").first)
            #expect(name == "item")
            #expect(try fixture.text(fixture.home + "/.Trash/" + name) == "original")
        }
        #expect(try fixture.children(fixture.staging + "/Records").isEmpty)
        try fixture.sentinelSurvives()
    }

    @Test func dryRunAndSecondVolume() async throws {
        let fixture = try DeletionFixture()
        try fixture.file(fixture.itemPath)
        let plan = try await fixture.plan()
        let dry = await DeletionChokepoint(testHome: fixture.home, live: false).run([plan])
        #expect(dry.items[0].outcome == .skipped("dry run"))
        let other = await DeletionChokepoint(testHome: fixture.home).run([
            fixture.withPath(plan, plan.path, device: plan.device &+ 1)
        ])
        #expect(other.items[0].outcome == .skipped("second volume"))
        #expect(!fixture.exists(fixture.staging))
        #expect(fixture.exists(fixture.itemPath))
        try fixture.sentinelSurvives()
    }

    @Test(arguments: [false, true], ["file", "directory", "symlink"])
    func finalEntrySwap(_ trash: Bool, _ replacement: String) async throws {
        let fixture = try DeletionFixture()
        try fixture.file(fixture.itemPath)
        let plan = try await fixture.plan(trash: trash)
        let hooks = DeletionWorker.Hooks(afterValidation: {
            try fixture.fm.moveItem(atPath: fixture.itemPath, toPath: fixture.itemPath + "-original")
            switch replacement {
            case "file": try fixture.file(fixture.itemPath, "replacement")
            case "directory": try fixture.file(fixture.itemPath + "/child", "replacement")
            default: try fixture.fm.createSymbolicLink(atPath: fixture.itemPath, withDestinationPath: fixture.sentinel)
            }
        })
        let run = await DeletionChokepoint(testHome: fixture.home, hooks: hooks).run([plan])
        #expect(skipped(run.items[0]))
        #expect(try fixture.text(fixture.itemPath + "-original") == "original")
        switch replacement {
        case "file": #expect(try fixture.text(fixture.itemPath) == "replacement")
        case "directory": #expect(try fixture.text(fixture.itemPath + "/child") == "replacement")
        default: #expect(try fixture.fm.destinationOfSymbolicLink(atPath: fixture.itemPath) == fixture.sentinel)
        }
        #expect(try fixture.children(fixture.home + "/.Trash").isEmpty)
        try fixture.sentinelSurvives()
    }

    @Test func ancestorSwapDoesNotRedirect() async throws {
        let fixture = try DeletionFixture()
        try fixture.file(fixture.itemPath)
        try fixture.file(fixture.outside + "/item", "outside")
        let plan = try await fixture.plan()
        let parent = (fixture.itemPath as NSString).deletingLastPathComponent
        let hooks = DeletionWorker.Hooks(afterValidation: {
            try fixture.fm.moveItem(atPath: parent, toPath: parent + "-held")
            try fixture.fm.createSymbolicLink(atPath: parent, withDestinationPath: fixture.outside)
        })
        let run = await DeletionChokepoint(testHome: fixture.home, hooks: hooks).run([plan])
        #expect(run.items[0].outcome == .skipped("parent moved"))
        #expect(try fixture.text(fixture.outside + "/item") == "outside")
        #expect(try fixture.text(parent + "-held/item") == "original")
        try fixture.sentinelSurvives()
    }

    @Test(arguments: [false, true], [false, true])
    func childAddedAfterPlanning(_ regenerates: Bool, _ trash: Bool) async throws {
        let fixture = try DeletionFixture()
        try fixture.file(fixture.itemPath + "/nested/old")
        let plan = try await fixture.plan(regenerates: regenerates, trash: trash)
        // Nested additions leave the top-level directory mtime unchanged.
        let hooks = DeletionWorker.Hooks(afterValidation: { try fixture.file(fixture.itemPath + "/nested/new") })
        let run = await DeletionChokepoint(testHome: fixture.home, hooks: hooks).run([plan])
        if regenerates && !trash {
            #expect(run.items[0].outcome == .deleted)
        } else {
            #expect(skipped(run.items[0]))
            #expect(fixture.exists(fixture.itemPath + "/nested/new"))
            #expect(fixture.exists(fixture.itemPath + "/nested/old"))
        }
        try fixture.sentinelSurvives()
    }

    @Test func mountPointNeverEntered() async throws {
        let fixture = try DeletionFixture()
        try fixture.file(fixture.itemPath + "/mount/valuable")
        let plan = try await fixture.plan(regenerates: true)
        let hooks = DeletionWorker.Hooks(device: { path, device in path.hasSuffix("/mount") ? device &+ 1 : device })
        let run = await DeletionChokepoint(testHome: fixture.home, hooks: hooks).run([plan])
        #expect(run.items[0].outcome == .skipped("mount point"))
        #expect(fixture.exists(fixture.itemPath + "/mount/valuable"))
        #expect(!fixture.exists(fixture.staging))
        try fixture.sentinelSurvives()
    }

    @Test(arguments: [false, true], ["normal", "occupied", "gone", "replaced", "symlink"])
    func rollbackAndCrashRecovery(_ crash: Bool, _ change: String) async throws {
        let fixture = try DeletionFixture()
        try fixture.file(fixture.itemPath)
        let plan = try await fixture.plan()
        let parent = (fixture.itemPath as NSString).deletingLastPathComponent
        let hooks = DeletionWorker.Hooks(afterStaging: {
            switch change {
            case "occupied": try fixture.file(fixture.itemPath, "occupant")
            case "gone": try fixture.fm.moveItem(atPath: parent, toPath: parent + "-gone")
            case "replaced":
                try fixture.fm.moveItem(atPath: parent, toPath: parent + "-gone")
                try fixture.directory(parent)
            case "symlink":
                try fixture.fm.moveItem(atPath: parent, toPath: parent + "-gone")
                try fixture.fm.createSymbolicLink(atPath: parent, withDestinationPath: fixture.outside)
            default: break
            }
            if crash { throw DeletionFailure.interrupted }
            throw DeletionFailure.skip("rollback test")
        })
        let initial = await DeletionChokepoint(testHome: fixture.home, hooks: hooks).run([plan])
        let outcomes: [DeletionResult]
        if crash {
            #expect(conflict(initial.items[0]))
            outcomes = await DeletionChokepoint(testHome: fixture.home).recover().items
        } else {
            outcomes = initial.items
        }
        #expect(outcomes.count == 1)
        #expect(outcomes[0].path == plan.path)
        if change == "normal" {
            #expect(skipped(outcomes[0]))
            #expect(try fixture.text(fixture.itemPath) == "original")
        } else if change == "occupied" {
            #expect(conflict(outcomes[0]))
            #expect(try fixture.text(fixture.itemPath) == "occupant")
            let restored = try #require(fixture.children(parent).first { $0.contains("(restored by Whole)") })
            #expect(try fixture.text(parent + "/" + restored) == "original")
            let records = try fixture.children(fixture.staging + "/Records")
            #expect(records.count == 1)
            let token = try #require(records.first)
            let data = try Data(contentsOf: URL(fileURLWithPath: fixture.staging + "/Records/" + token))
            let record = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(record["restoredName"] as? String == restored)
        } else {
            #expect(conflict(outcomes[0]))
            let staged = try #require(fixture.children(fixture.staging + "/Objects").first)
            #expect(try fixture.text(fixture.staging + "/Objects/" + staged) == "original")
            #expect(try fixture.children(fixture.staging + "/Records").count == 1)
        }
        try fixture.sentinelSurvives()
    }
}

extension DeletionChokepointTests {
    @Test func directoryDisposalDoesNotFollowDescendantSymlinks() async throws {
        let fixture = try DeletionFixture()
        try fixture.file(fixture.itemPath + "/nested/file")
        try fixture.fm.createSymbolicLink(atPath: fixture.itemPath + "/link", withDestinationPath: fixture.outside)
        let plan = try await fixture.plan(regenerates: true)
        let run = await DeletionChokepoint(testHome: fixture.home).run([plan])
        #expect(run.items[0].outcome == .deleted)
        #expect(!fixture.exists(fixture.itemPath))
        try fixture.sentinelSurvives()
    }

    @Test(arguments: ["Preferences", "HTTPStorages", "disk.pvm", "Old.photoslibrary"])
    func forbiddenDescendantBlocksWholeDirectory(_ child: String) async throws {
        let fixture = try DeletionFixture()
        try fixture.file(fixture.itemPath + "/" + child + "/valuable")
        let plan = try await fixture.plan(regenerates: true)
        let run = await DeletionChokepoint(testHome: fixture.home).run([plan])
        #expect(skipped(run.items[0]))
        #expect(fixture.exists(fixture.itemPath + "/" + child + "/valuable"))
        #expect(!fixture.exists(fixture.staging))
        try fixture.sentinelSurvives()
    }

    @Test func staleIdentityAndMissingSnapshot() async throws {
        let fixture = try DeletionFixture()
        try fixture.file(fixture.itemPath + "/nested/file")
        let plan = try await fixture.plan()
        let missing = fixture.withPath(plan, plan.path)  // Rebuild explicitly without the contents snapshot.
        let noSnapshot = DeletionItem(
            path: missing.path, device: missing.device, inode: missing.inode,
            modifiedSeconds: missing.modifiedSeconds, modifiedNanoseconds: missing.modifiedNanoseconds,
            kind: missing.kind, regenerates: false, estimatedBytes: 123, disposal: .permanently)
        let worker = DeletionChokepoint(testHome: fixture.home)
        let dry = await worker.run([noSnapshot])
        #expect(skipped(dry.items[0]))
        let childPlan = try await fixture.plan(fixture.itemPath + "/nested/file")
        var times = [
            timeval(tv_sec: Int(childPlan.modifiedSeconds + 10), tv_usec: 0),
            timeval(tv_sec: Int(childPlan.modifiedSeconds + 10), tv_usec: 0),
        ]
        #expect(utimes(childPlan.path, &times) == 0)
        let stale = await worker.run([childPlan, plan])
        #expect(stale.items.allSatisfy { skipped($0) })
        #expect(fixture.exists(childPlan.path))
        try fixture.sentinelSurvives()
    }

    private static let composed = "caf\u{E9}"
    private static let decomposed = "cafe\u{301}"

    private func entry(
        _ path: String, device: Int32 = 1, inode: UInt64 = 2, seconds: Int64 = 3, nanoseconds: Int64 = 4
    ) -> DeletionItem.ContentsEntry {
        .init(path: path, device: device, inode: inode, modifiedSeconds: seconds, modifiedNanoseconds: nanoseconds)
    }

    @Test func contentsEntriesCompareExactPathBytes() {
        #expect(Self.composed == Self.decomposed)  // What `String` says.
        let composed = entry("/x/" + Self.composed)
        let decomposed = entry("/x/" + Self.decomposed)
        #expect(composed != decomposed)
        #expect(Set([composed, decomposed]).count == 2)
        #expect(!Set([composed]).contains(decomposed))  // The set of entries that disposal may unlink.

        let same = entry("/x/" + Self.composed)
        #expect(composed == same)
        #expect(composed.hashValue == same.hashValue)
        #expect(Set([composed]).contains(same))
        for other in [
            entry(composed.path, device: 9), entry(composed.path, inode: 9), entry(composed.path, seconds: 9),
            entry(composed.path, nanoseconds: 9),
        ] {
            #expect(composed != other)
            #expect(!Set([composed]).contains(other))
        }
    }

    @Test func contentsEntriesSortByPathBytes() {
        // "e" + U+0301 is below "f", U+00E9 is above it, though `String` sees one name in both.
        let sorted = ["/x/cafe", "/x/" + Self.decomposed, "/x/caff", "/x/" + Self.composed].map { entry($0) }
        for shift in sorted.indices {
            let rotated = Array(sorted[shift...] + sorted[..<shift])
            #expect(rotated.sorted(by: DeletionItem.ContentsEntry.pathPrecedes) == sorted)
            #expect(rotated.reversed().sorted(by: DeletionItem.ContentsEntry.pathPrecedes) == sorted)
        }
    }

    @Test(arguments: [false, true]) func otherUnicodeSpellingInSnapshotBlocksDisposal(_ trash: Bool) async throws {
        let fixture = try DeletionFixture()
        let file = fixture.itemPath + "/nested/" + Self.composed
        try fixture.file(file)
        try fixture.file(fixture.itemPath + "/nested/other")
        let plan = try await fixture.plan(trash: trash)
        let contents = try #require(plan.contents)
        // Respell the name in the expected snapshot only, to the spelling that the disk didn't keep.
        let respelled = contents.map { old in
            let composed = old.path.precomposedStringWithCanonicalMapping
            let isComposed = old.path.utf8.elementsEqual(composed.utf8)
            return entry(
                isComposed ? old.path.decomposedStringWithCanonicalMapping : composed, device: old.device,
                inode: old.inode, seconds: old.modifiedSeconds,
                nanoseconds: old.modifiedNanoseconds)
        }
        #expect(respelled.map(\.path) == contents.map(\.path))
        #expect(respelled != contents)

        let worker = DeletionChokepoint(testHome: fixture.home)
        let run = await worker.run([fixture.withContents(plan, respelled)])
        #expect(run.items[0].outcome == .skipped("directory contents changed or missing snapshot"))
        #expect(try fixture.text(file) == "original")
        #expect(try fixture.children(fixture.home + "/.Trash").isEmpty)
        #expect(!fixture.exists(fixture.staging))

        // The exact snapshot passes in any order.
        let exact = await worker.run([fixture.withContents(plan, contents.reversed())])
        #expect(exact.items[0].outcome == (trash ? .trashed : .deleted))
        try fixture.sentinelSurvives()
    }

    @Test func stagingPermissionsAndDurableIntent() async throws {
        let fixture = try DeletionFixture()
        try fixture.file(fixture.itemPath)
        let plan = try await fixture.plan()
        let hooks = DeletionWorker.Hooks(afterValidation: {
            let records = try fixture.children(fixture.staging + "/Records")
            #expect(records.count == 1)
            let token = try #require(records.first)
            let data = try Data(contentsOf: URL(fileURLWithPath: fixture.staging + "/Records/" + token))
            let record = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(record["path"] as? String == plan.path)
            #expect(record["object"] is [String: Any])
            #expect(record["parent"] is [String: Any])
            #expect(try fixture.children(fixture.staging + "/Objects").isEmpty)
            for path in [fixture.staging, fixture.staging + "/Objects", fixture.staging + "/Records"] {
                var info = stat()
                #expect(lstat(path, &info) == 0)
                #expect(info.st_mode & 0o777 == 0o700)
            }
        })
        let run = await DeletionChokepoint(testHome: fixture.home, hooks: hooks).run([plan])
        #expect(run.items[0].outcome == .deleted)
        try fixture.sentinelSurvives()
    }

    @Test(arguments: [false, true]) func mountAddedAfterValidationRollsBack(_ trash: Bool) async throws {
        let fixture = try DeletionFixture()
        try fixture.file(fixture.itemPath + "/old")
        let plan = try await fixture.plan(regenerates: true, trash: trash)
        let hooks = DeletionWorker.Hooks(
            afterValidation: { try fixture.file(fixture.itemPath + "/mount/valuable") },
            device: { path, device in path.hasSuffix("/mount") ? device &+ 1 : device })
        let run = await DeletionChokepoint(testHome: fixture.home, hooks: hooks).run([plan])
        #expect(skipped(run.items[0]))
        #expect(fixture.exists(fixture.itemPath + "/mount/valuable"))
        #expect(fixture.exists(fixture.itemPath + "/old"))
        try fixture.sentinelSurvives()
    }

    @Test func concurrentRequestsAreSerialized() async throws {
        let fixture = try DeletionFixture()
        try fixture.file(fixture.itemPath)
        let plan = try await fixture.plan()
        let worker = DeletionChokepoint(testHome: fixture.home)
        async let first = worker.run([plan])
        async let second = worker.run([plan])
        let runs = await [first, second]
        #expect(runs.flatMap(\.items).filter { $0.outcome == .deleted }.count == 1)
        #expect(runs.flatMap(\.items).filter { $0.deletedBytes == 123 }.count == 1)
        try fixture.sentinelSurvives()
    }
}

extension DeletionChokepointTests {
    @Test(arguments: [false, true]) func lastMomentNewChildSurvivesUnlessRegenerating(_ regenerates: Bool) async throws
    {
        let fixture = try DeletionFixture()
        try fixture.file(fixture.itemPath + "/nested/old")
        let plan = try await fixture.plan(regenerates: regenerates)
        let hooks = DeletionWorker.Hooks(beforeRemoval: {
            let token = try #require(fixture.children(fixture.staging + "/Objects").first)
            try fixture.file(fixture.staging + "/Objects/" + token + "/nested/new")
        })
        let run = await DeletionChokepoint(testHome: fixture.home, hooks: hooks).run([plan])
        if regenerates {
            #expect(run.items[0].outcome == .deleted)
        } else {
            #expect(skipped(run.items[0]))
            #expect(fixture.exists(fixture.itemPath + "/nested/new"))
        }
        try fixture.sentinelSurvives()
    }

    @Test(arguments: [false, true]) func maximumLengthNames(_ trash: Bool) async throws {
        let fixture = try DeletionFixture()
        let path = (fixture.itemPath as NSString).deletingLastPathComponent + "/" + String(repeating: "a", count: 255)
        try fixture.file(path)
        let plan = try await fixture.plan(path, trash: trash)
        if trash {
            let run = await DeletionChokepoint(testHome: fixture.home).run([plan])
            #expect(run.items[0].outcome == .trashed)
        } else {
            let hooks = DeletionWorker.Hooks(afterStaging: {
                try fixture.file(path, "occupant")
                throw DeletionFailure.skip("rollback")
            })
            let run = await DeletionChokepoint(testHome: fixture.home, hooks: hooks).run([plan])
            #expect(conflict(run.items[0]))
            #expect(try fixture.text(path) == "occupant")
            let parent = (path as NSString).deletingLastPathComponent
            let restored = try #require(fixture.children(parent).first { $0.contains("(restored by Whole)") })
            #expect(try fixture.text(parent + "/" + restored) == "original")
        }
        try fixture.sentinelSurvives()
    }
}

extension DeletionChokepointTests {
    @Test(arguments: [
        "report.txt", String(repeating: "a", count: 251) + ".txt", String(repeating: "é", count: 120) + ".txt",
    ])
    func trashCollisionPreservesNameExtensionAndOccupant(_ name: String) async throws {
        let fixture = try DeletionFixture()
        let path = (fixture.itemPath as NSString).deletingLastPathComponent + "/" + name
        let trash = fixture.home + "/.Trash"
        try fixture.file(path)
        try fixture.file(trash + "/" + name, "occupant")
        let plan = try await fixture.plan(path, trash: true)
        let run = await DeletionChokepoint(testHome: fixture.home).run([plan])
        #expect(run.items[0].outcome == .trashed)
        #expect(run.items[0].path == path)
        #expect(try fixture.text(trash + "/" + name) == "occupant")
        let names = try fixture.children(trash)
        #expect(names.count == 2)
        let alternate = try #require(names.first { $0 != name })
        #expect(alternate.hasSuffix(").txt"))
        #expect(alternate.contains(" (Whole "))
        #expect(alternate.utf8.count <= 255)
        #expect(try fixture.text(trash + "/" + alternate) == "original")
        try fixture.sentinelSurvives()
    }

    @Test func failedStagingRenameForgetsIntent() async throws {
        let fixture = try DeletionFixture()
        try fixture.file(fixture.itemPath)
        let plan = try await fixture.plan()
        let hooks = DeletionWorker.Hooks(afterValidation: { try fixture.fm.removeItem(atPath: fixture.itemPath) })
        let worker = DeletionChokepoint(testHome: fixture.home, hooks: hooks)
        let run = await worker.run([plan])
        if case .failed = run.items[0].outcome {} else { Issue.record("expected rename failure") }
        #expect(run.items[0].path == plan.path)
        #expect(try fixture.children(fixture.staging + "/Records").isEmpty)
        #expect(try fixture.children(fixture.staging + "/Objects").isEmpty)
        #expect(await worker.recover().items.isEmpty)
        try fixture.sentinelSurvives()
    }

    @Test(arguments: ["same", "changed", "symlink"])
    func crashBeforeStagingRecognizesUnmovedObject(_ change: String) async throws {
        let fixture = try DeletionFixture()
        try fixture.file(fixture.itemPath)
        let plan = try await fixture.plan()
        let hooks = DeletionWorker.Hooks(afterValidation: { throw DeletionFailure.interrupted })
        let run = await DeletionChokepoint(testHome: fixture.home, hooks: hooks).run([plan])
        #expect(conflict(run.items[0]))
        #expect(try fixture.children(fixture.staging + "/Records").count == 1)
        #expect(try fixture.children(fixture.staging + "/Objects").isEmpty)
        if change == "changed" {
            try fixture.fm.moveItem(atPath: fixture.itemPath, toPath: fixture.itemPath + "-original")
            try fixture.file(fixture.itemPath, "replacement")
        } else if change == "symlink" {
            let parent = (fixture.itemPath as NSString).deletingLastPathComponent
            try fixture.fm.moveItem(atPath: parent, toPath: parent + "-original")
            try fixture.fm.createSymbolicLink(atPath: parent, withDestinationPath: fixture.outside)
        }
        let recovered = await DeletionChokepoint(testHome: fixture.home).recover().items
        #expect(recovered.count == 1)
        #expect(recovered[0].path == plan.path)
        if change == "same" {
            #expect(recovered[0].outcome == .skipped("at original path"))
            #expect(try fixture.children(fixture.staging + "/Records").isEmpty)
            #expect(try fixture.text(fixture.itemPath) == "original")
        } else {
            #expect(conflict(recovered[0]))
            #expect(try fixture.children(fixture.staging + "/Records").count == 1)
            if change == "changed" { #expect(try fixture.text(fixture.itemPath) == "replacement") }
        }
        try fixture.sentinelSurvives()
    }

    @Test func unreadableRecoveryRecordReportsToken() async throws {
        let fixture = try DeletionFixture()
        try fixture.file(fixture.itemPath)
        let plan = try await fixture.plan()
        let hooks = DeletionWorker.Hooks(afterValidation: { throw DeletionFailure.interrupted })
        _ = await DeletionChokepoint(testHome: fixture.home, hooks: hooks).run([plan])
        let token = try #require(fixture.children(fixture.staging + "/Records").first)
        try fixture.file(fixture.staging + "/Records/" + token, "invalid JSON")
        let recovered = await DeletionChokepoint(testHome: fixture.home).recover().items
        #expect(recovered.count == 1)
        #expect(recovered[0].path == token)
        #expect(conflict(recovered[0]))
        #expect(fixture.exists(fixture.itemPath))
        try fixture.sentinelSurvives()
    }
}

extension DeletionChokepointTests {
    @Test(arguments: ["Documentſ/x", "Library/Keychains/x", "Library/Keychainſ/x"])
    func unicodeCaseFoldingRejectsNeverPaths(_ relative: String) async throws {
        let fixture = try DeletionFixture()
        #expect(DeletionPolicy.key("ſ") == "s")
        #expect(DeletionPolicy.key("K") == "k")
        let path = fixture.home + "/" + relative
        try fixture.file(path)
        let run = await DeletionChokepoint(testHome: fixture.home).run([try await fixture.plan(path)])
        #expect(run.items[0].outcome == .skipped("Never path"))
        #expect(try fixture.text(path) == "original")
        try fixture.sentinelSurvives()
    }

    @Test(arguments: ["Old.photoslibrary", "Old.PHOTOSLIBRARY", "Old.photoſlibrary"])
    func relocatedPhotosLibraryIsRefused(_ name: String) async throws {
        let fixture = try DeletionFixture()
        let path = fixture.home + "/Library/Caches/x/" + name + "/y"
        try fixture.file(path)
        let run = await DeletionChokepoint(testHome: fixture.home).run([try await fixture.plan(path)])
        #expect(run.items[0].outcome == .skipped("bundle or virtual machine"))
        #expect(try fixture.text(path) == "original")
        try fixture.sentinelSurvives()
    }

    @Test(arguments: [false, true], [false, true])
    func parentMovedBeforeStagingIsSkipped(_ outside: Bool, _ trash: Bool) async throws {
        let fixture = try DeletionFixture()
        try fixture.file(fixture.itemPath)
        let plan = try await fixture.plan(trash: trash)
        let parent = (fixture.itemPath as NSString).deletingLastPathComponent
        let destination = outside ? fixture.outside + "/moved" : fixture.home + "/Documents/moved"
        try fixture.directory((destination as NSString).deletingLastPathComponent)
        let hooks = DeletionWorker.Hooks(afterValidation: {
            try fixture.fm.moveItem(atPath: parent, toPath: destination)
        })
        let run = await DeletionChokepoint(testHome: fixture.home, hooks: hooks).run([plan])
        #expect(run.items[0].outcome == .skipped("parent moved"))
        #expect(try fixture.text(destination + "/item") == "original")
        #expect(try fixture.children(fixture.staging + "/Objects").isEmpty)
        #expect(try fixture.children(fixture.staging + "/Records").isEmpty)
        #expect(try fixture.children(fixture.home + "/.Trash").isEmpty)
        try fixture.sentinelSurvives()
    }

    @Test(arguments: [false, true], [false, true])
    func postDisposalSyncFailureKeepsIntent(_ trash: Bool, _ interrupted: Bool) async throws {
        let fixture = try DeletionFixture()
        try fixture.file(fixture.itemPath)
        let hooks = DeletionWorker.Hooks(afterDisposal: {
            if interrupted { throw DeletionFailure.interrupted }
            throw DeletionFailure.system("injected post-disposal sync", EIO)
        })
        let run = await DeletionChokepoint(testHome: fixture.home, hooks: hooks).run([
            try await fixture.plan(trash: trash)
        ])
        #expect(run.items[0].outcome == .conflict("disposal sync incomplete"))
        #expect(run.items[0].blocksDisposal)
        #expect(run.items[0].deletedBytes == 0 && run.items[0].trashedBytes == 0)
        #expect(!fixture.exists(fixture.itemPath))
        #expect(try fixture.children(fixture.staging + "/Objects").isEmpty)
        #expect(try fixture.children(fixture.staging + "/Records").count == 1)
        if trash { #expect(try fixture.text(fixture.home + "/.Trash/item") == "original") }
        let recovered = await DeletionChokepoint(testHome: fixture.home).recover().items
        #expect(recovered.count == 1)
        #expect(recovered[0].outcome == .conflict("disposed before its record was cleared"))
        try fixture.sentinelSurvives()
    }

    @Test func restoreBesideCrashKeepsIntendedName() async throws {
        let fixture = try DeletionFixture()
        try fixture.file(fixture.itemPath)
        let hooks = DeletionWorker.Hooks(
            afterStaging: {
                try fixture.file(fixture.itemPath, "occupant")
                throw DeletionFailure.skip("rollback")
            },
            afterRestoreBeside: { throw DeletionFailure.interrupted })
        let run = await DeletionChokepoint(testHome: fixture.home, hooks: hooks).run([try await fixture.plan()])
        #expect(conflict(run.items[0]))
        let token = try #require(fixture.children(fixture.staging + "/Records").first)
        let data = try Data(contentsOf: URL(fileURLWithPath: fixture.staging + "/Records/" + token))
        let record = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let restored = try #require(record["restoredName"] as? String)
        let parent = (fixture.itemPath as NSString).deletingLastPathComponent
        #expect(try fixture.text(parent + "/" + restored) == "original")
        #expect(try fixture.text(fixture.itemPath) == "occupant")
        #expect(try fixture.children(fixture.staging + "/Objects").isEmpty)
        let recovered = await DeletionChokepoint(testHome: fixture.home).recover().items
        #expect(recovered.count == 1)
        #expect(conflict(recovered[0]))
        try fixture.sentinelSurvives()
    }

    @Test func stagingLockExcludesOtherWorkersButAllowsDryRuns() async throws {
        let fixture = try DeletionFixture()
        try fixture.file(fixture.itemPath)
        let plan = try await fixture.plan()
        let crash = DeletionWorker.Hooks(afterValidation: { throw DeletionFailure.interrupted })
        _ = await DeletionChokepoint(testHome: fixture.home, hooks: crash).run([plan])
        let lock = try DeletionFD(open(fixture.staging, DeletionFS.directoryFlags))
        #expect(flock(lock.raw, LOCK_EX | LOCK_NB) == 0)
        defer { flock(lock.raw, LOCK_UN) }
        let run = await DeletionChokepoint(testHome: fixture.home).run([plan])
        #expect(run.items[0].outcome == .skipped("another clean is running"))
        #expect(await DeletionChokepoint(testHome: fixture.home).recover().items.isEmpty)
        let dry = await DeletionChokepoint(testHome: fixture.home, live: false).run([plan])
        #expect(dry.items[0].outcome == .skipped("dry run"))
        #expect(try fixture.text(fixture.itemPath) == "original")
        #expect(try fixture.children(fixture.staging + "/Objects").isEmpty)
        #expect(try fixture.children(fixture.staging + "/Records").count == 1)
        try fixture.sentinelSurvives()
    }
}

extension DeletionChokepointTests {
    @Test(arguments: ["Downloads/report.pdf", "Library/Caches/index"], [false, true])
    func directChildrenOfBareRootsDispose(_ relative: String, _ trash: Bool) async throws {
        let fixture = try DeletionFixture()
        let path = fixture.home + "/" + relative
        try fixture.file(path)
        let plan = try await fixture.plan(path, trash: trash)
        let dry = await DeletionChokepoint(testHome: fixture.home, live: false).run([plan])
        #expect(dry.items[0].outcome == .skipped("dry run"))
        let run = await DeletionChokepoint(testHome: fixture.home).run([plan])
        #expect(run.items[0].outcome == (trash ? .trashed : .deleted))
        #expect(!fixture.exists(path))
        if trash {
            #expect(try fixture.text(fixture.home + "/.Trash/" + (path as NSString).lastPathComponent) == "original")
        }
        try fixture.sentinelSurvives()
    }

    @Test func recoveryRestoresDownloadsItem() async throws {
        let fixture = try DeletionFixture()
        let path = fixture.home + "/Downloads/report.pdf"
        try fixture.file(path)
        let hooks = DeletionWorker.Hooks(afterStaging: { throw DeletionFailure.interrupted })
        _ = await DeletionChokepoint(testHome: fixture.home, hooks: hooks).run([try await fixture.plan(path)])
        #expect(!fixture.exists(path))
        let recovered = await DeletionChokepoint(testHome: fixture.home).recover().items
        #expect(recovered.count == 1)
        #expect(recovered[0].outcome == .skipped("restored"))
        #expect(try fixture.text(path) == "original")
        #expect(try fixture.children(fixture.staging + "/Objects").isEmpty)
        try fixture.sentinelSurvives()
    }

    @Test(arguments: ["beforeRemoval", "beforeUnlink"], ["file", "boundDirectory", "cache"])
    func modifiedFileSurvivesRemovalUnlessRegenerating(_ phase: String, _ kind: String) async throws {
        let fixture = try DeletionFixture()
        let directory = kind != "file"
        let path = fixture.itemPath + (directory ? "/child" : "")
        try fixture.file(path)
        // A regenerating file is still mtime-bound; only cache directory descendants are exempt.
        let plan = try await fixture.plan(regenerates: kind != "boundDirectory")
        let fd = open(path, O_WRONLY | O_CLOEXEC | O_NOFOLLOW)
        #expect(fd >= 0)
        defer { close(fd) }
        let modify: @Sendable () throws -> Void = {
            let data = Data("modified".utf8)
            try data.withUnsafeBytes { bytes in
                guard pwrite(fd, bytes.baseAddress!, bytes.count, 0) == bytes.count else { throw POSIXError(.EIO) }
            }
            let times = [
                timespec(tv_sec: Int(plan.modifiedSeconds + 10), tv_nsec: 123),
                timespec(tv_sec: Int(plan.modifiedSeconds + 10), tv_nsec: 123),
            ]
            #expect(futimens(fd, times) == 0)
        }
        var hooks = DeletionWorker.Hooks()
        if phase == "beforeRemoval" {
            hooks.beforeRemoval = modify
        } else {
            hooks.beforeUnlink = { current in if current == path { try modify() } }
        }
        let run = await DeletionChokepoint(testHome: fixture.home, hooks: hooks).run([plan])
        if kind == "cache" {
            #expect(run.items[0].outcome == .deleted)
            #expect(!fixture.exists(fixture.itemPath))
        } else {
            #expect(run.items[0].outcome != .deleted)
            #expect(try fixture.text(path) == "modified")
            if phase == "beforeUnlink" {
                #expect(run.items[0].outcome == .skipped("entry changed during disposal"))
            }
        }
        try fixture.sentinelSurvives()
    }

    @Test(arguments: [false, true])
    func restoreBesideSyncFailureReportsActualLocation(_ replaceRestored: Bool) async throws {
        let fixture = try DeletionFixture()
        try fixture.file(fixture.itemPath)
        let hooks = DeletionWorker.Hooks(
            afterStaging: {
                try fixture.file(fixture.itemPath, "occupant")
                throw DeletionFailure.skip("rollback")
            },
            afterRestoreBeside: { throw DeletionFailure.system("injected restore sync", EIO) })
        let run = await DeletionChokepoint(testHome: fixture.home, hooks: hooks).run([try await fixture.plan()])
        #expect(run.items[0].outcome == .conflict("original name occupied; restored beside it"))
        let token = try #require(fixture.children(fixture.staging + "/Records").first)
        let data = try Data(contentsOf: URL(fileURLWithPath: fixture.staging + "/Records/" + token))
        let record = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let name = try #require(record["restoredName"] as? String)
        let restored = (fixture.itemPath as NSString).deletingLastPathComponent + "/" + name
        #expect(try fixture.text(restored) == "original")
        #expect(try fixture.text(fixture.itemPath) == "occupant")
        #expect(try fixture.children(fixture.staging + "/Objects").isEmpty)
        if replaceRestored {
            try fixture.fm.moveItem(atPath: restored, toPath: restored + "-moved")
            try fixture.file(restored, "replacement")
        }
        let recovered = await DeletionChokepoint(testHome: fixture.home).recover().items
        #expect(recovered.count == 1)
        #expect(
            recovered[0].outcome
                == .conflict(
                    replaceRestored
                        ? "recovery record without staged object" : "original name occupied; restored beside it"))
        try fixture.sentinelSurvives()
    }
    @Test func restoreInPlaceSyncFailureReportsRestored() async throws {
        let fixture = try DeletionFixture()
        try fixture.file(fixture.itemPath)
        let hooks = DeletionWorker.Hooks(
            afterStaging: { throw DeletionFailure.skip("rollback") },
            afterRestoreInPlace: { throw DeletionFailure.system("injected restore sync", EIO) })
        let run = await DeletionChokepoint(testHome: fixture.home, hooks: hooks).run([try await fixture.plan()])
        #expect(run.items[0].blocksDisposal && run.items[0].location == fixture.itemPath)
        let retry = await DeletionChokepoint(testHome: fixture.home, hooks: hooks).recover()
        #expect(retry.recoveryFailed && retry.items.first?.location == fixture.itemPath)
        #expect(try fixture.text(fixture.itemPath) == "original")
        #expect(try fixture.children(fixture.staging + "/Objects").isEmpty)
        // The record survives (forget never ran); recovery verifies the object at its original path.
        let recovered = await DeletionChokepoint(testHome: fixture.home).recover().items
        #expect(recovered.map(\.outcome) == [.skipped("at original path")])
        #expect(try fixture.children(fixture.staging + "/Records").isEmpty)
        try fixture.sentinelSurvives()
    }
    @Test func staleRestoredNameDoesNotHideObjectAtOriginalPath() async throws {
        let fixture = try DeletionFixture()
        try fixture.file(fixture.itemPath)
        // Crash with the object staged, then simulate a crash after a restore-beside candidate was persisted
        // but before its rename: the record names an alternate that never received the object.
        let crash = DeletionWorker.Hooks(afterStaging: { throw DeletionFailure.interrupted })
        _ = await DeletionChokepoint(testHome: fixture.home, hooks: crash).run([try await fixture.plan()])
        let token = try #require(fixture.children(fixture.staging + "/Records").first)
        let recordPath = fixture.staging + "/Records/" + token
        var record = try #require(
            JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: recordPath))) as? [String: Any])
        record["restoredName"] = "item (restored by Whole) never-used"
        record["conflict"] = true
        try JSONSerialization.data(withJSONObject: record).write(to: URL(fileURLWithPath: recordPath))
        // The original name is free, so recovery restores in place, then is interrupted before forgetting.
        let interrupted = DeletionWorker.Hooks(afterRestoreInPlace: { throw DeletionFailure.interrupted })
        _ = await DeletionChokepoint(testHome: fixture.home, hooks: interrupted).recover().items
        #expect(try fixture.text(fixture.itemPath) == "original")
        #expect(try fixture.children(fixture.staging + "/Objects").isEmpty)
        let recovered = await DeletionChokepoint(testHome: fixture.home).recover().items
        #expect(recovered.map(\.outcome) == [.skipped("at original path")])
        #expect(try fixture.children(fixture.staging + "/Records").isEmpty)
        try fixture.sentinelSurvives()
    }
    @Test(arguments: [false, true]) func crashMidDirectoryDeletionIsReportedAsPartial(_ regenerates: Bool) async throws
    {
        let fixture = try DeletionFixture()
        try fixture.file(fixture.itemPath + "/a")
        try fixture.file(fixture.itemPath + "/b")
        let item = fixture.itemPath
        // Crash after both children are unlinked, before the directory itself is removed.
        let crash = DeletionWorker.Hooks(beforeUnlink: { path in if path == item { throw DeletionFailure.interrupted } }
        )
        let run = await DeletionChokepoint(testHome: fixture.home, hooks: crash)
            .run([try await fixture.plan(regenerates: regenerates)])
        #expect(run.items[0].outcome == .conflict("interrupted; staged for recovery"))
        let recovered = await DeletionChokepoint(testHome: fixture.home).recover().items
        #expect(recovered.map(\.outcome) == [.conflict("disposal interrupted; remaining object restored")])
        #expect(try fixture.children(item).isEmpty)
        #expect(try fixture.children(fixture.staging + "/Records").isEmpty)
        try fixture.sentinelSurvives()
    }
    @Test func failedMarkerWriteLeavesNoUnreadableRecord() async throws {
        let fixture = try DeletionFixture()
        try fixture.file(fixture.itemPath + "/a")
        let calls = Mutex(0)
        // The first record write is the intent; the second is the disposal-started marker.
        let hooks = DeletionWorker.Hooks(recordWrite: {
            let call = calls.withLock { value in
                value += 1
                return value
            }
            if call == 2 { throw DeletionFailure.system("write record", EFBIG) }
        })
        let run = await DeletionChokepoint(testHome: fixture.home, hooks: hooks).run([try await fixture.plan()])
        #expect(run.items[0].outcome == .failed(String(describing: DeletionFailure.system("write record", EFBIG))))
        #expect(try fixture.text(fixture.itemPath + "/a") == "original")
        #expect(try fixture.children(fixture.staging + "/Records").isEmpty)
        #expect(await DeletionChokepoint(testHome: fixture.home).recover().items.isEmpty)
        try fixture.sentinelSurvives()
    }

    @Test func abandonedRecordUpdateIsIgnoredAndRemoved() async throws {
        let fixture = try DeletionFixture()
        try fixture.file(fixture.itemPath)
        _ = await DeletionChokepoint(testHome: fixture.home).run([try await fixture.plan()])
        let abandoned = fixture.staging + "/Records/" + UUID().uuidString + ".update-" + UUID().uuidString
        try fixture.file(abandoned, "{")
        #expect(await DeletionChokepoint(testHome: fixture.home).recover().items.isEmpty)
        #expect(!fixture.exists(abandoned))
        try fixture.sentinelSurvives()
    }

    @Test func partialDirectoryRestoredBesideOccupantSaysSo() async throws {
        let fixture = try DeletionFixture()
        try fixture.file(fixture.itemPath + "/a")
        let item = fixture.itemPath
        let crash = DeletionWorker.Hooks(beforeUnlink: { path in if path == item { throw DeletionFailure.interrupted } }
        )
        _ = await DeletionChokepoint(testHome: fixture.home, hooks: crash).run([try await fixture.plan()])
        try fixture.file(item, "occupant")
        let message = "disposal interrupted; remaining object restored beside occupied name"
        #expect(await DeletionChokepoint(testHome: fixture.home).recover().items.map(\.outcome) == [.conflict(message)])
        #expect(await DeletionChokepoint(testHome: fixture.home).recover().items.map(\.outcome) == [.conflict(message)])
        #expect(try fixture.text(item) == "occupant")
        try fixture.sentinelSurvives()
    }
    @Test func crashDuringFirstIntentWriteLeavesNoRecord() async throws {
        let fixture = try DeletionFixture()
        try fixture.file(fixture.itemPath)
        // Crash after the intent bytes are written but before publication.
        let crash = DeletionWorker.Hooks(recordWrite: { throw DeletionFailure.interrupted })
        _ = await DeletionChokepoint(testHome: fixture.home, hooks: crash).run([try await fixture.plan()])
        #expect(try fixture.text(fixture.itemPath) == "original")
        #expect(try fixture.children(fixture.staging + "/Records").isEmpty)
        // Simulate the crash leaving the unpublished file behind.
        let token = UUID().uuidString
        try fixture.file(fixture.staging + "/Records/" + token + ".update-" + UUID().uuidString, "{\"tok")
        #expect(await DeletionChokepoint(testHome: fixture.home).recover().items.isEmpty)
        #expect(try fixture.children(fixture.staging + "/Records").isEmpty)
        try fixture.sentinelSurvives()
    }
    @Test func pathTooLongForRecoveryRecordIsSkippedBeforeStaging() async throws {
        let fixture = try DeletionFixture()
        // Build a path longer than a recovery record can hold, one descriptor-relative level at a time.
        let base = fixture.home + "/Library/Caches/test"
        var current = open(base, DeletionFS.directoryFlags)
        var target = base
        var names: [String] = []
        for index in 0..<250 {
            let name = String(repeating: "d", count: 250) + "\(index)"
            names.append(name)
            #expect(mkdirat(current, name, 0o700) == 0)
            let next = openat(current, name, DeletionFS.directoryFlags)
            close(current)
            current = next
            target += "/" + name
        }
        // The tree is deeper than PATH_MAX, so FileManager can't remove it: unwind it descriptor-relative.
        defer {
            _ = unlinkat(current, "leaf", 0)
            close(current)
            for depth in stride(from: names.count - 1, through: 0, by: -1) {
                var fd = open(base, DeletionFS.directoryFlags)
                for name in names[..<depth] {
                    let next = openat(fd, name, DeletionFS.directoryFlags)
                    close(fd)
                    fd = next
                }
                _ = unlinkat(fd, names[depth], AT_REMOVEDIR)
                close(fd)
            }
        }
        let leaf = openat(current, "leaf", O_CREAT | O_WRONLY | O_EXCL, 0o600)
        var info = stat()
        #expect(fstat(leaf, &info) == 0)
        close(leaf)
        target += "/leaf"
        let plan = DeletionItem(
            path: target, device: info.st_dev, inode: info.st_ino, modifiedSeconds: Int64(info.st_mtimespec.tv_sec),
            modifiedNanoseconds: Int64(info.st_mtimespec.tv_nsec), kind: .file, regenerates: false,
            estimatedBytes: 1, disposal: .permanently)
        let run = await DeletionChokepoint(testHome: fixture.home).run([plan])
        #expect(run.items[0].outcome == .skipped("path too long for a recovery record"))
        var check = stat()
        #expect(fstatat(current, "leaf", &check, AT_SYMLINK_NOFOLLOW) == 0)
        #expect(try fixture.children(fixture.staging + "/Objects").isEmpty)
        #expect(try fixture.children(fixture.staging + "/Records").isEmpty)
        try fixture.sentinelSurvives()
    }

    @Test func pathTooLongForOperationsLogIsSkippedBeforeStaging() async throws {
        let fixture = try DeletionFixture()
        // Fits inside a recovery record (< 60 KiB), but its worst-case log entry (path + restored location + reason)
        // exceeds OperationsLogWriter.entryLimit (32 KiB).
        let base = fixture.home + "/Library/Caches/test"
        var current = open(base, DeletionFS.directoryFlags)
        var target = base
        var names: [String] = []
        for index in 0..<70 {
            let name = String(repeating: "d", count: 245) + "\(index)"
            names.append(name)
            #expect(mkdirat(current, name, 0o700) == 0)
            let next = openat(current, name, DeletionFS.directoryFlags)
            close(current)
            current = next
            target += "/" + name
        }
        defer {
            _ = unlinkat(current, "leaf", 0)
            close(current)
            for depth in stride(from: names.count - 1, through: 0, by: -1) {
                var fd = open(base, DeletionFS.directoryFlags)
                for name in names[..<depth] {
                    let next = openat(fd, name, DeletionFS.directoryFlags)
                    close(fd)
                    fd = next
                }
                _ = unlinkat(fd, names[depth], AT_REMOVEDIR)
                close(fd)
            }
        }
        let leaf = openat(current, "leaf", O_CREAT | O_WRONLY | O_EXCL, 0o600)
        var info = stat()
        #expect(fstat(leaf, &info) == 0)
        close(leaf)
        target += "/leaf"
        let plan = DeletionItem(
            path: target, device: info.st_dev, inode: info.st_ino, modifiedSeconds: Int64(info.st_mtimespec.tv_sec),
            modifiedNanoseconds: Int64(info.st_mtimespec.tv_nsec), kind: .file, regenerates: false,
            estimatedBytes: 1, disposal: .permanently, planID: "plan-long", rule: "test-cache")
        let run = await DeletionChokepoint(testHome: fixture.home, logging: true).run([plan])
        #expect(run.logError == nil)
        #expect(run.items[0].outcome == .skipped("path too long for operations log"))
        var check = stat()
        #expect(fstatat(current, "leaf", &check, AT_SYMLINK_NOFOLLOW) == 0)
        #expect(try fixture.children(fixture.staging + "/Objects").isEmpty)
        #expect(try fixture.children(fixture.staging + "/Records").isEmpty)
        let entry = try #require(OperationsLogWriter(home: fixture.home).read().first(where: { $0.kind == "item" }))
        #expect(entry.outcome == "skipped" && entry.reason == "path too long for operations log")
        try fixture.sentinelSurvives()
    }

    @Test(arguments: ["root", "objects"]) func halfCreatedStagingHasNoPendingWork(_ layout: String) async throws {
        let fixture = try DeletionFixture()
        try fixture.directory(fixture.staging)
        chmod(fixture.staging, 0o700)
        if layout == "objects" {
            try fixture.directory(fixture.staging + "/Objects")
            chmod(fixture.staging + "/Objects", 0o700)
        }
        #expect(await DeletionChokepoint(testHome: fixture.home).recover().items.isEmpty)
        try fixture.sentinelSurvives()
    }
}

extension DeletionChokepointTests {
    @Test func unavailableHomeFailsClosed() async throws {
        let fixture = try DeletionFixture()
        try fixture.file(fixture.itemPath)
        let plan = try await fixture.plan()
        let worker = DeletionChokepoint(testHome: nil)
        let run = await worker.run([plan, plan])
        #expect(
            run.items.map(\.outcome) == [
                .skipped("operations log unavailable"), .skipped("operations log unavailable"),
            ])
        #expect(run.freeSpaceChange == nil)
        #expect(await worker.recover().items.isEmpty)
        #expect(await worker.contentsSnapshot(of: fixture.itemPath) == nil)
        #expect(try fixture.text(fixture.itemPath) == "original")
        #expect(!fixture.exists(fixture.staging))
        try fixture.sentinelSurvives()
    }

    @Test(arguments: [false, true]) func debugFlavorCreatesPrivateSupportAndStaging(_ existing: Bool) async throws {
        let fixture = try DeletionFixture()
        let support = fixture.home + "/Library/Application Support/WholeDev"
        if existing {
            try fixture.directory(support)
            #expect(chmod(support, 0o755) == 0)
        }
        let worker = DeletionChokepoint(testHome: fixture.home, flavor: .debug)
        #expect(await worker.recover().items.isEmpty)
        #expect(fixture.exists(support) == existing)
        try fixture.file(fixture.itemPath)
        let run = await worker.run([try await fixture.plan()])
        #expect(run.items[0].outcome == .deleted)
        for path in [
            support, support + "/DeletionStaging", support + "/DeletionStaging/Objects",
            support + "/DeletionStaging/Records",
        ] {
            var info = stat()
            #expect(lstat(path, &info) == 0)
            #expect(info.st_uid == getuid())
            #expect(info.st_mode & 0o777 == (existing && path == support ? 0o755 : 0o700))
        }
        #expect(!fixture.exists(fixture.staging))
        try fixture.sentinelSurvives()
    }

    @Test(arguments: ["/.", "/./item"])
    func dotComponentsAreRejected(_ suffix: String) async throws {
        let fixture = try DeletionFixture()
        try fixture.file(fixture.itemPath)
        let path =
            suffix == "/."
            ? fixture.itemPath + suffix : (fixture.itemPath as NSString).deletingLastPathComponent + suffix
        let plan = fixture.withPath(try await fixture.plan(), path)
        let run = await DeletionChokepoint(testHome: fixture.home).run([plan])
        #expect(run.items[0].outcome == .skipped("relative path component"))
        #expect(try fixture.text(fixture.itemPath) == "original")
        #expect(!fixture.exists(fixture.staging))
        try fixture.sentinelSurvives()
    }

    @Test(arguments: ["Preferences", "HTTPStorages"])
    func nestedNeverNamesHaveClearReason(_ name: String) async throws {
        let fixture = try DeletionFixture()
        let path = fixture.itemPath + "/nested/" + name + "/valuable"
        try fixture.file(path)
        let run = await DeletionChokepoint(testHome: fixture.home).run([try await fixture.plan(path)])
        #expect(run.items[0].outcome == .skipped("Never path"))
        #expect(fixture.exists(path))
        let parentRun = await DeletionChokepoint(testHome: fixture.home).run([try await fixture.plan(regenerates: true)]
        )
        #expect(parentRun.items[0].outcome == .skipped("Never path"))
        try fixture.sentinelSurvives()
    }

    @Test(arguments: [false, true], ["derivedData", "node_modules", "app"])
    func plannedFoldersMayContainAppBundles(_ trash: Bool, _ kind: String) async throws {
        let fixture = try DeletionFixture()
        let path = fixture.itemPath + (kind == "app" ? ".app" : "/" + kind)
        let child =
            kind == "derivedData"
            ? "Build/Products/Debug/Foo.app/Contents/MacOS/Foo"
            : kind == "node_modules" ? "electron/dist/Electron.app/Contents/MacOS/Electron" : "Contents/MacOS/Foo"
        try fixture.file(path + "/" + child)
        let plan = try await fixture.plan(path, regenerates: true, trash: trash)
        let run = await DeletionChokepoint(testHome: fixture.home).run([plan])
        #expect(run.items[0].outcome == (trash ? .trashed : .deleted))
        #expect(!fixture.exists(path))
        if trash {
            #expect(
                try fixture.text(fixture.home + "/.Trash/" + (path as NSString).lastPathComponent + "/" + child)
                    == "original")
        }
        try fixture.sentinelSurvives()
    }

    @Test func bundleAncestorStillRefused() async throws {
        let fixture = try DeletionFixture()
        let path = fixture.itemPath + "/Foo.app/Contents/Resources/x"
        try fixture.file(path)
        let run = await DeletionChokepoint(testHome: fixture.home).run([try await fixture.plan(path)])
        #expect(run.items[0].outcome == .skipped("bundle or virtual machine"))
        #expect(try fixture.text(path) == "original")
        try fixture.sentinelSurvives()
    }

    @Test func sharedSnapshotPlansNonRegeneratingDirectoryReadOnly() async throws {
        let fixture = try DeletionFixture()
        try fixture.file(fixture.itemPath + "/nested/file")
        try fixture.fm.createSymbolicLink(atPath: fixture.itemPath + "/link", withDestinationPath: fixture.outside)
        let dry = DeletionChokepoint(testHome: fixture.home, live: false)
        let contents = try #require(await dry.contentsSnapshot(of: fixture.itemPath))
        #expect(
            Set(contents.map(\.path))
                == Set([fixture.itemPath + "/nested", fixture.itemPath + "/nested/file", fixture.itemPath + "/link"]))
        #expect(!fixture.exists(fixture.staging))
        let plan = try await fixture.plan()
        #expect(Set(try #require(plan.contents)) == Set(contents))
        let run = await DeletionChokepoint(testHome: fixture.home).run([plan])
        #expect(run.items[0].outcome == .deleted)
        try fixture.sentinelSurvives()
    }

    @Test(arguments: ["never", "bundleAncestor", "mount", "missing", "file"])
    func sharedSnapshotRefusesUnsafeOrUnreadablePaths(_ kind: String) async throws {
        let fixture = try DeletionFixture()
        let path =
            kind == "never"
            ? fixture.home + "/Documents/folder"
            : kind == "bundleAncestor" ? fixture.itemPath + ".app/Contents/folder" : fixture.itemPath
        if kind == "file" { try fixture.file(path) } else if kind != "missing" { try fixture.file(path + "/child") }
        let hooks = DeletionWorker.Hooks(device: { _, actual in kind == "mount" ? actual &+ 1 : actual })
        let snapshot = await DeletionChokepoint(testHome: fixture.home, live: false, hooks: hooks).contentsSnapshot(
            of: path)
        #expect(snapshot == nil)
        #expect(!fixture.exists(fixture.staging))
        try fixture.sentinelSurvives()
    }

    @Test func partialDirectoryConflictIncludesRemovalError() async throws {
        let fixture = try DeletionFixture()
        try fixture.file(fixture.itemPath + "/a")
        try fixture.file(fixture.itemPath + "/b")
        let item = fixture.itemPath
        let failure = DeletionFailure.system("injected directory removal", EIO)
        let hooks = DeletionWorker.Hooks(beforeUnlink: { path in if path == item { throw failure } })
        let run = await DeletionChokepoint(testHome: fixture.home, hooks: hooks).run([try await fixture.plan()])
        #expect(
            run.items[0].outcome
                == .conflict("disposal interrupted; remaining object restored: " + String(describing: failure)))
        #expect(try fixture.children(item).isEmpty)
        #expect(try fixture.children(fixture.staging + "/Objects").isEmpty)
        try fixture.sentinelSurvives()
    }
}
