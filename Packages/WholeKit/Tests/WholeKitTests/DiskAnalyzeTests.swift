import Darwin
import Foundation
import Synchronization
import Testing
import WholeTestSupport

@testable import WholeKit

/// `disk.analyze` and the protected-roots rule, against a fake home folder in a temp directory, never the real one.
///
/// Every protected root in the fake home holds files and folders whose names contain `secret`. No reply, error or
/// progress frame may contain that word.
@Suite struct DiskAnalyzeTests {
    @Test func cacheEvidenceUsesStructureWithoutCountingProfileData() async throws {
        let app = "Library/Application Support/Unfamiliar"
        let profile = "Library/Caches/Unknown Vendor/Browser/Profile 2"
        for root in [app, profile, "Documents/Private", "Projects/Lookalike"] {
            try write(root + "/Cache/a")
            try write(root + "/GPUCache/b")
            try write(root + "/IndexedDB/data", size: 131072)
        }
        let shader = try write(app + "/ShaderCache/shader")
        try write("Library/Application Support/Ambiguous/Cache/c")
        try write("Library/Application Support/Ambiguous/ShaderCache/shader")
        try write(".cache/unknown/data")
        let analyzer = DiskAnalyzeService(home: home, workers: 1)
        let result = try await analyzer.analyze(.init(path: home, depth: 6))
        for path in [app, profile] {
            let row = try #require(find(home + "/" + path, in: result.root))
            #expect(row.cacheFootprint?.layout == "chromium")
            #expect(
                row.cacheFootprint?.allocatedBytes == allocated(home + "/" + path + "/Cache/a")
                    + allocated(home + "/" + path + "/GPUCache/b") + (path == app ? allocated(shader) : 0))
            let clipped = try await analyzer.analyze(.init(path: home + "/" + path, depth: 1, top: 1))
            #expect(clipped.root.cacheFootprint == row.cacheFootprint)
            #expect(clipped.root.children?.first?.name == "IndexedDB")
        }
        for path in ["Documents", "Projects/Lookalike", "Library/Application Support/Ambiguous"] {
            let row = try #require(find(home + "/" + path, in: result.root))
            #expect(row.cacheFootprint == nil)
        }
        #expect(find(home + "/.cache/unknown", in: result.root)?.cacheFootprint?.layout == "cacheLocation")
    }

    @Test func rootAllocationIsOutsideChildSubtrees() {
        let tree = DiskTree(folders: [
            DiskFolder(name: home, parent: nil, children: [1], allocatedBytes: 12288),
            DiskFolder(name: "child", parent: 0, allocatedBytes: 8192),
        ])
        let scan = DiskScanResult(root: home, tree: tree, scannedAt: Date(), duration: .zero)
        #expect(DiskAnalysis(scan, depth: 0).directFileBytes == 4096)
    }

    @Test func directFilesExcludeUnlistedSubfolders() async throws {
        let file = try write("direct")
        try write("one/file")
        try write("two/file")
        let analyzer = service()
        for depth in [0, 1] {
            let view = try await analyzer.analyze(.init(path: home, depth: depth, top: 1))
            #expect(view.directFileBytes == allocated(file) + allocated(home))
        }
    }

    @Test func retainedTreeDoesNotReopenFolders() async throws {
        try write("small/deep/file")
        try write("big/file", size: 131072)
        try write("Documents/secret/file")
        let analyzer = service()
        var request = DiskAnalyzeService.Parameters(path: home, depth: 1, top: 1)
        request.keep = true
        let first = try await analyzer.analyze(request)
        #expect(first.root.children?.map(\.name) == ["big"])
        let id = try #require(first.scanID)
        try FileManager.default.moveItem(atPath: home + "/small", toPath: home + "/renamed")
        var query = DiskAnalyzeService.Parameters(path: home + "/small", depth: 2)
        query.scanID = id
        let reply = await analyzer.respond(to: DiskAnalyzeService.reuseMethod, params: query.json)
        guard case .data(let data) = reply else { Issue.record("Missing retained view"); return }
        let view = try WholeJSON.decode(DiskAnalysis.self, from: data)
        #expect(view.reused == true && view.scanRoot == home)
        #expect(view.root.children?.first?.name == "deep")
        #expect(view.directFileBytes == allocated(home + "/renamed"))
        #expect(view.root.files == 1 && view.files == first.files)
        query.path = home + "/Documents"
        let protected = try await analyzer.analyze(query)
        #expect(protected.directFileBytes == nil)
        #expect(protected.root.isProtected && protected.root.children == nil)
        for path in [home + "/Documents/secret", home + "/Documents/absent", home + "more", home + "/renamed"] {
            query.path = path
            guard
                case .failure(let error) = await analyzer.respond(
                    to: DiskAnalyzeService.reuseMethod, params: query.json)
            else {
                Issue.record("Unexpected lookup"); continue
            }
            #expect(error.code == "scan-path-unavailable")
            #expect(!error.message.contains("secret"))
        }
        let fresh = try await analyzer.analyze(.init(path: home, depth: 1))
        #expect(fresh.scanID == nil && fresh.root.children?.contains { $0.name == "renamed" } == true)
        query.path = home
        #expect(try await analyzer.analyze(query).scanID == id)
        _ = try await analyzer.analyze(request)
        guard case .failure(let error) = await analyzer.respond(to: DiskAnalyzeService.reuseMethod, params: query.json)
        else {
            Issue.record("Replaced scan still available"); return
        }
        #expect(error.code == "scan-unavailable")
    }

    @Test func expiredScanUnavailableImmediately() async {
        let cache = RetainedDiskScan()
        let tree = DiskTree(folders: [DiskFolder(name: home, parent: nil)])
        await cache.save(
            .init(DiskScanResult(root: home, tree: tree, scannedAt: Date(), duration: .zero), home: home), id: "a",
            lifetime: .zero)
        #expect(await cache.read("a") == nil)
    }

    private let dir = TempDir()
    /// The fake home, resolved (`/tmp` is `/private/tmp`), as replies name it.
    private let home: String
    private static let marker = "secret"

    init() throws {
        let resolved = realpath(dir.path, nil)!
        defer { free(resolved) }
        home = String(cString: resolved) + "/home"
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
    }

    /// The production policy, with the system-wide roots under `home/sys` instead of `/`, so one scan of the fake home
    /// meets every root.
    private var roots: ProtectedRoots { .diskIPC(home: home, system: home + "/sys") }

    /// Every protected folder of the production policy, relative to the fake home: each configured folder, a container
    /// in each containers folder, and a folder of each protected name wherever it is.
    private static let protectedFolders =
        ProtectedRoots.homeFolders + ["Library/Developer/Xcode/DerivedData"]
        + ProtectedRoots.systemFolders.map { "sys/" + $0 }
        + ProtectedRoots.homeContainers.map { $0 + "/com.example.app" }
        + ProtectedRoots.protectedNameSuffixes.map { "Projects/old/Some Name" + $0.uppercased() }
        + ["Pictures/Photos Library.photoslibrary"]

    @discardableResult
    private func write(_ relativePath: String, size: Int = 8_192) throws -> String {
        let path = home + "/" + relativePath
        try FileManager.default.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data(repeating: 7, count: size).write(to: URL(fileURLWithPath: path))
        return path
    }

    private func allocated(_ path: String) -> UInt64 {
        var info = stat()
        precondition(lstat(path, &info) == 0)
        return UInt64(info.st_blocks) * 512
    }

    /// Fills every protected folder with secrets two levels deep, and adds ordinary folders around them.
    private func makeHome() throws {
        for folder in Self.protectedFolders {
            try write("\(folder)/\(Self.marker)-file")
            try write("\(folder)/\(Self.marker)-folder/\(Self.marker)-inner/\(Self.marker)-deep", size: 20_000)
        }
        try write("Projects/app/main.swift", size: 50_000)
        try write("Library/Caches/cache.db", size: 30_000)
    }

    private func service(calls: DiskScanner.Calls = .live) -> DiskAnalyzeService {
        DiskAnalyzeService(protectedRoots: roots, calls: calls, workers: 2, progressInterval: .zero)
    }

    /// The reply for `path`, as the JSON text the CLI would print, with progress frames collected.
    private func reply(
        _ path: String, depth: Int = DiskAnalyzeService.maxDepth, reclaimable: Bool = false,
        top: Int? = nil, calls: DiskScanner.Calls = .live
    ) async -> (reply: IPCReply, text: String, progress: [DiskAnalyzeProgress]) {
        let frames = Mutex<[DiskAnalyzeProgress]>([])
        let progress = IPCProgress { data in
            let decoded = try! WholeJSON.decode(DiskAnalyzeProgress.self, from: data)
            frames.withLock { $0.append(decoded) }
        }
        let params = DiskAnalyzeService.Parameters(path: path, depth: depth, reclaimable: reclaimable, top: top).json
        let reply = await service(calls: calls).respond(
            to: DiskAnalyzeService.method, params: params, progress: progress)
        let text: String
        switch reply {
        case .data(let data): text = String(decoding: try! WholeJSON.makeEncoder().encode(data), as: UTF8.self)
        case .failure(let error): text = "\(error.code.rawValue) \(error.message) \(error.hint ?? "")"
        }
        return (reply, text, frames.withLock { $0 })
    }

    private func analysis(_ reply: IPCReply) throws -> DiskAnalysis {
        guard case .data(let data) = reply else { throw Failure("not data: \(reply)") }
        return try WholeJSON.decode(DiskAnalysis.self, from: data)
    }

    /// The reply without what changes from one scan to the next (when, how long).
    private func comparable(_ reply: IPCReply) throws -> DiskAnalysis {
        var analysis = try analysis(reply)
        analysis.scannedAt = Date(timeIntervalSince1970: 0)
        analysis.durationMs = 0
        return analysis
    }

    private struct Failure: Error, CustomStringConvertible {
        var description: String
        init(_ description: String) { self.description = description }
    }

    private func find(_ path: String, in item: DiskAnalysis.Item) -> DiskAnalysis.Item? {
        if item.path == path { return item }
        for child in item.children ?? [] {
            if let found = find(path, in: child) { return found }
        }
        return nil
    }

    // MARK: Protected roots in a scan

    @Test func protectedRootsAreOneAggregateAtAnyDepth() async throws {
        try makeHome()
        let (reply, text, progress) = await reply(home)
        let result = try analysis(reply)
        #expect(!text.contains(Self.marker))
        #expect(!progress.isEmpty)
        for frame in progress { #expect(!(frame.currentPath ?? "").contains(Self.marker)) }

        for folder in Self.protectedFolders {
            let path = home + "/" + folder
            let item = try #require(find(path, in: result.root), "\(folder) missing")
            #expect(item.isProtected)
            #expect(item.children == nil && item.files == nil && item.complete == nil)
            let expected =
                allocated(path + "/\(Self.marker)-file")
                + allocated(path + "/\(Self.marker)-folder/\(Self.marker)-inner/\(Self.marker)-deep")
            #expect(item.allocatedBytes == expected, "\(folder)")
        }
        // The folders holding other apps' containers aren't protected: each container is listed, as one aggregate.
        let containers = try #require(find(home + "/Library/Containers", in: result.root))
        #expect(!containers.isProtected && containers.children?.map(\.name) == ["com.example.app"])
        // Ordinary folders are listed in full, and the totals include the protected roots' sizes.
        #expect(find(home + "/Projects/app", in: result.root)?.files == 1)
        #expect(result.root.allocatedBytes == result.root.children!.reduce(0) { $0 + $1.allocatedBytes })
    }

    @Test func childrenAreSortedBiggestFirstToTheDepth() async throws {
        try write("small/a", size: 4_096)
        try write("big/a", size: 100_000)
        try write("big/nested/b", size: 4_096)
        let result = try analysis(await reply(home, depth: 1).reply)
        #expect(result.depth == 1)
        #expect(result.root.name == "home" && result.root.path == home)
        #expect(result.root.children?.map(\.name) == ["big", "small"])
        #expect(result.root.children?.allSatisfy { $0.children == nil } == true)  // Cut at the depth.
        let shallow = try analysis(await reply(home, depth: 0).reply)
        #expect(shallow.root.children == nil)
    }

    @Test func topLimitsEachParentWithoutChangingScanTotals() async throws {
        try write("big/largest/a", size: 100_000)
        try write("big/medium/b", size: 40_000)
        try write("big/small/c", size: 4_096)
        try write("Downloads/secret-folder/secret-file", size: 20_000)
        try write("locked/d")
        let locked = home + "/locked"
        let refused = DiskScanner.Calls(
            openDirectory: { path in path == locked ? -EACCES : DiskScanner.Calls.live.openDirectory(path) },
            disableMaterialization: DiskScanner.Calls.live.disableMaterialization)

        let full = try analysis(await reply(home, depth: 2, calls: refused).reply)
        let limited = await reply(home, depth: 2, top: 2, calls: refused)
        let result = try analysis(limited.reply)
        let big = try #require(result.root.children?.first)
        let downloads = try #require(result.root.children?.last)
        #expect(result.root.children?.map(\.name) == ["big", "Downloads"])
        #expect(result.root.omittedChildren == 1)
        #expect(big.children?.map(\.name) == ["largest", "medium"])
        #expect(big.omittedChildren == 1)
        #expect(big.children?.allSatisfy { $0.children == nil && $0.omittedChildren == nil } == true)
        #expect(downloads.isProtected && downloads.children == nil && downloads.omittedChildren == nil)
        #expect(!limited.text.contains(Self.marker))
        #expect(result.root.complete == false)
        #expect(result.refusedFolders == 1)
        #expect(result.files == full.files && result.folders == full.folders)
        #expect(result.root.allocatedBytes == full.root.allocatedBytes)
        #expect(result.root.categories == full.root.categories)
        #expect(big.allocatedBytes == full.root.children?.first?.allocatedBytes)
        #expect(try WholeJSON.value(of: full)["root"]?["omittedChildren"] == nil)

        let shallow = try analysis(await reply(home, depth: 0, top: 1, calls: refused).reply)
        #expect(shallow.root.children == nil && shallow.root.omittedChildren == nil)
    }

    @Test func withoutFullDiskAccessTheShapeIsTheSame() async throws {
        try makeHome()
        let protectedPaths = Self.protectedFolders.map { home + "/" + $0 }
        // macOS refuses to list a protected folder without Full Disk Access.
        let refused = DiskScanner.Calls(
            openDirectory: { path in
                protectedPaths.contains(where: { path == $0 || path.hasPrefix($0 + "/") })
                    ? -EPERM : DiskScanner.Calls.live.openDirectory(path)
            },
            disableMaterialization: DiskScanner.Calls.live.disableMaterialization)
        let granted = try analysis(await reply(home).reply)
        let (deniedReply, deniedText, _) = await reply(home, calls: refused)
        let denied = try analysis(deniedReply)
        #expect(!deniedText.contains(Self.marker))
        #expect(denied.refusedFolders == Self.protectedFolders.count)

        func shape(_ item: DiskAnalysis.Item) -> [String] {
            [item.path + (item.isProtected ? " protected" : "")] + (item.children ?? []).flatMap(shape)
        }
        #expect(Set(shape(granted.root)) == Set(shape(denied.root)))  // The order follows the sizes.
        for folder in Self.protectedFolders {
            // Not read at all: the size is unknown, and the item says so.
            let item = find(home + "/" + folder, in: denied.root)
            #expect(item?.allocatedBytes == 0 && item?.complete == false && item?.unreadable == true, "\(folder)")
            let readable = find(home + "/" + folder, in: granted.root)
            #expect(readable?.complete == nil && readable?.unreadable == false, "\(folder)")
        }
        #expect(denied.root.complete == false && !denied.root.unreadable)
        #expect(!deniedText.contains(#""unreadable":false"#))  // Encoded only when true.
        #expect(deniedText.contains(#""unreadable":true"#))
    }

    /// A folder that can't be listed is unreadable, its size unknown, not an empty folder; its parents are only
    /// incomplete.
    @Test func aFolderThatCantBeListedIsUnreadableNotEmpty() async throws {
        try makeHome()
        let locked = home + "/Projects/app"
        let refused = DiskScanner.Calls(
            openDirectory: { path in path == locked ? -EACCES : DiskScanner.Calls.live.openDirectory(path) },
            disableMaterialization: DiskScanner.Calls.live.disableMaterialization)
        let result = try analysis(await reply(home, calls: refused).reply)
        let item = try #require(find(locked, in: result.root))
        #expect(item.unreadable && item.complete == false && item.allocatedBytes == 0)
        let parent = try #require(find(home + "/Projects", in: result.root))
        #expect(!parent.unreadable && parent.complete == false)
        #expect(!result.root.unreadable)
        #expect(find(home + "/Library/Caches", in: result.root)?.unreadable == false)
    }

    /// The scan's own root, found but refused when it's listed: marked unreadable, protected or not, never an empty
    /// folder.
    @Test func anUnreadableRootIsNeverEmpty() async throws {
        try makeHome()
        let mail = home + "/Library/Mail"
        let refused = DiskScanner.Calls(
            openDirectory: { path in
                path == mail || path == home + "/Projects" ? -EPERM : DiskScanner.Calls.live.openDirectory(path)
            },
            disableMaterialization: DiskScanner.Calls.live.disableMaterialization)
        let protected = try analysis(await reply(mail, calls: refused).reply)
        #expect(protected.directFileBytes == nil)
        #expect(protected.root.isProtected && protected.root.unreadable && protected.root.complete == false)
        let ordinary = try analysis(await reply(home + "/Projects", calls: refused).reply)
        #expect(ordinary.root.unreadable && ordinary.root.complete == false && ordinary.root.children == [])
    }

    /// What couldn't be read inside a protected root isn't reported, on the root or above it: it would tell what's inside.
    @Test func aRefusalInsideAProtectedRootIsNotReported() async throws {
        try makeHome()
        let protectedPaths = Self.protectedFolders.map { home + "/" + $0 }
        let refusedInside = DiskScanner.Calls(
            openDirectory: { path in
                protectedPaths.contains(where: { path.hasPrefix($0 + "/") })
                    ? -EPERM : DiskScanner.Calls.live.openDirectory(path)
            },
            disableMaterialization: DiskScanner.Calls.live.disableMaterialization)
        let granted = try comparable(await reply(home).reply)
        let refused = try analysis(await reply(home, calls: refusedInside).reply)
        #expect(refused.refusedFolders > 0)  // The scan's counts include protected subtrees as totals.
        #expect(refused.root.complete == granted.root.complete)
        for folder in Self.protectedFolders {
            let item = find(home + "/" + folder, in: refused.root)
            #expect(item?.complete == nil && item?.unreadable == false, "\(folder)")
        }
    }

    // MARK: A path at or below a protected root

    /// Every protected root in turn, in one test: one fake home, scans one after another.
    @Test func aPathBelowAProtectedRootGivesTheRootAlone() async throws {
        try makeHome()
        for folder in Self.protectedFolders {
            let root = home + "/" + folder
            let atRoot = await reply(root)
            let existing = await reply(root + "/\(Self.marker)-folder/\(Self.marker)-inner")
            let existingFile = await reply(root + "/\(Self.marker)-file")
            let missing = await reply(root + "/\(Self.marker)-missing/\(Self.marker)-nothing")
            let missingThenUp = await reply(root + "/\(Self.marker)-missing/../../\(Self.marker)-elsewhere")

            let expected = try comparable(atRoot.reply)
            #expect(
                expected.root.path == root && expected.root.isProtected && expected.root.children == nil, "\(folder)")
            for other in [existing, existingFile, missing, missingThenUp] {
                #expect(try comparable(other.reply) == expected, "\(folder)")
                #expect(!other.text.contains(Self.marker), "\(folder)")
                for frame in other.progress { #expect(frame.currentPath == nil || frame.currentPath == root) }
            }
            #expect(Set(existing.progress.map(\.phase)) == Set(missing.progress.map(\.phase)), "\(folder)")
        }
    }

    @Test func aSymlinkIntoAProtectedRootIsNoWayIn() async throws {
        try makeHome()
        let mail = home + "/Library/Mail"
        try FileManager.default.createSymbolicLink(
            atPath: home + "/Projects/to-mail", withDestinationPath: mail + "/\(Self.marker)-folder")
        try FileManager.default.createSymbolicLink(
            atPath: home + "/Projects/to-missing", withDestinationPath: mail + "/\(Self.marker)-missing")
        try FileManager.default.createSymbolicLink(
            atPath: home + "/Projects/relative", withDestinationPath: "../Library")

        // Through the link: the walk follows it, meets Mail, and answers Mail.
        let through = try comparable(await reply(home + "/Projects/to-mail/\(Self.marker)-inner").reply)
        let throughMissing = try comparable(await reply(home + "/Projects/to-missing/anything").reply)
        let relative = try comparable(await reply(home + "/Projects/relative/Mail/\(Self.marker)-folder").reply)
        let mailReply = try comparable(await reply(mail).reply)
        #expect(through == mailReply && throughMissing == mailReply && relative == mailReply)

        // The link itself: described, never followed.
        for path in [home + "/Projects/to-mail", home + "/Projects/to-mail/", home + "/Projects/to-missing/."] {
            let (reply, text, _) = await reply(path)
            let link = try analysis(reply)
            #expect(link.root.path == home + "/Projects/" + (path.contains("missing") ? "to-missing" : "to-mail"))
            #expect(!link.root.isProtected && link.root.children == [] && link.files == 1)
            #expect(!text.contains(Self.marker))  // Only the link's own name, never what's behind it.
        }

        // In a scan, a link is a file: nothing behind it is read.
        let (_, text, _) = await reply(home + "/Projects")
        #expect(!text.contains(Self.marker))
    }

    @Test func aProtectedRootMovedBehindALinkIsAnsweredAsItsTarget() async throws {
        try makeHome()
        let link = home + "/Library/Application Support/MobileSync"
        let target = home + "/Elsewhere/MobileSync"
        try FileManager.default.removeItem(atPath: link)
        try write("Elsewhere/MobileSync/\(Self.marker)-backup/\(Self.marker)-file")
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: target)

        let atLink = await reply(link)
        let expected = try comparable(atLink.reply)
        #expect(expected.root.path == target && expected.root.isProtected && expected.root.children == nil)
        for path in [link + "/\(Self.marker)-backup", link + "/\(Self.marker)-missing/x", link + "/"] {
            let other = await reply(path)
            #expect(try comparable(other.reply) == expected, "\(path)")
            #expect(!other.text.contains(Self.marker))
        }
        #expect(!atLink.text.contains(Self.marker))
    }

    @Test func aContainerMovedBehindALinkIsProtectedAtItsDestination() async throws {
        try makeHome()
        let target = home + "/Moved/com.linked.app"
        try write("Moved/com.linked.app/\(Self.marker)-data/\(Self.marker)-file")
        try FileManager.default.createSymbolicLink(
            atPath: home + "/Library/Containers/com.linked.app", withDestinationPath: target)

        for path in [home, home + "/Moved"] {  // A scan that meets the destination.
            let (reply, text, progress) = await reply(path)
            #expect(!text.contains(Self.marker), "\(path)")
            for frame in progress { #expect(!(frame.currentPath ?? "").contains(Self.marker)) }
            #expect(find(target, in: try analysis(reply).root)?.isProtected == true, "\(path)")
        }
        let atTarget = try comparable(await reply(target).reply)
        #expect(atTarget.root.isProtected && atTarget.root.path == target)
        for path in [
            target + "/\(Self.marker)-data", home + "/Library/Containers/com.linked.app",
            home + "/Library/Containers/com.linked.app/\(Self.marker)-missing",
        ] {
            #expect(try comparable(await reply(path).reply) == atTarget, "\(path)")
        }
    }

    @Test func aRootReachedThroughDotDotOrAnotherSpellingIsTheSame() async throws {
        try makeHome()
        try write("Library/Caches/x")
        let mail = try comparable(await reply(home + "/Library/Mail").reply)
        for path in [
            home + "/Library/Caches/../Mail/\(Self.marker)-folder",
            home + "/./Library//Mail/./\(Self.marker)-missing/..",
            home + "/library/MAIL/\(Self.marker)-folder",  // The temp volume is case-insensitive, like most Macs.
            home + "/Library/Mail/../Safari/../Mail",  // Stops at the first protected root met.
        ] {
            #expect(try comparable(await reply(path).reply) == mail, "\(path)")
        }
        let safari = try comparable(await reply(home + "/Library/Safari").reply)
        #expect(safari != mail)
    }

    @Test func aProtectedRootReplacedDuringTheScanStaysProtected() async throws {
        try makeHome()
        let mail = home + "/Library/Mail"
        let swapped = Atomic(false)
        // Just before `Library` is listed, Mail is moved away and a new folder takes its place.
        let calls = DiskScanner.Calls(
            openDirectory: { [home] path in
                if path == home + "/Library", !swapped.exchange(true, ordering: .relaxed) {
                    try? FileManager.default.moveItem(atPath: mail, toPath: home + "/Library/Old Mail")
                    try? FileManager.default.createDirectory(
                        atPath: mail + "/\(Self.marker)-new/\(Self.marker)-inner", withIntermediateDirectories: true)
                }
                return DiskScanner.Calls.live.openDirectory(path)
            },
            disableMaterialization: { true })
        let (reply, text, _) = await reply(home, calls: calls)
        let result = try analysis(reply)
        let didSwap = swapped.load(ordering: .relaxed)
        #expect(didSwap)
        #expect(!text.contains(Self.marker))
        #expect(find(mail, in: result.root)?.isProtected == true)  // By its place.
        #expect(find(home + "/Library/Old Mail", in: result.root)?.isProtected == true)  // By its identity.
    }

    /// `Library` is a link to the real folder: a root put in place there during the scan matches by its place, which
    /// is recorded with the link's target (what the scan meets), not the link.
    @Test func aProtectedRootReplacedBehindALinkedParentStaysProtected() async throws {
        try makeHome()
        let library = home + "/Elsewhere/Library"
        try FileManager.default.createDirectory(atPath: home + "/Elsewhere", withIntermediateDirectories: true)
        try FileManager.default.moveItem(atPath: home + "/Library", toPath: library)
        try FileManager.default.createSymbolicLink(atPath: home + "/Library", withDestinationPath: library)
        let swapped = Atomic(false)
        let calls = DiskScanner.Calls(
            openDirectory: { path in
                if path == library, !swapped.exchange(true, ordering: .relaxed) {
                    try? FileManager.default.moveItem(atPath: library + "/Mail", toPath: library + "/Old Mail")
                    try? FileManager.default.createDirectory(
                        atPath: library + "/Mail/\(Self.marker)-new/\(Self.marker)-inner",
                        withIntermediateDirectories: true)
                }
                return DiskScanner.Calls.live.openDirectory(path)
            },
            disableMaterialization: { true })
        let (reply, text, _) = await reply(home + "/Elsewhere", calls: calls)
        let result = try analysis(reply)
        let didSwap = swapped.load(ordering: .relaxed)
        #expect(didSwap)
        #expect(!text.contains(Self.marker))
        #expect(find(library + "/Mail", in: result.root)?.isProtected == true)  // By its place.
    }

    @Test func aPathListedTwiceDoesNotStopTheReclaimableCheck() throws {
        // A folder changed during the scan can be found twice under one name.
        let child = #"{"name":"a","path":"/x/a","allocatedBytes":1,"protected":false,"files":0,"complete":true}"#
        let json = """
            {"root":{"name":"x","path":"/x","allocatedBytes":2,"protected":false,"files":0,"complete":true,
            "children":[\(child),\(child)]},"depth":1,"scannedAt":0,"durationMs":0,"files":0,"folders":3,
            "refusedFolders":0,"failedReads":0,"iCloudOnlyFiles":0,"iCloudOnlyBytes":0,"iCloudOnlyFolders":0,
            "otherVolumes":0,"hardLinkDuplicates":0}
            """
        let analysis = try JSONDecoder().decode(DiskAnalysis.self, from: Data(json.utf8))
        let smallest = analysis.withSmallestReclaimable()
        #expect(smallest.root.children?.map(\.reclaimableBytes) == [.some(0), .some(0)])
    }

    @Test func aProtectedRootWhoseParentIsReplacedDuringTheScanStaysProtected() async throws {
        try makeHome()
        let swapped = Atomic(false)
        // After the scan resolved its roots, before it lists the home folder: a new `Library`, with a new `Mail`.
        let calls = DiskScanner.Calls(
            openDirectory: { [home] path in
                if path == home, !swapped.exchange(true, ordering: .relaxed) {
                    try? FileManager.default.moveItem(atPath: home + "/Library", toPath: home + "/Library Old")
                    try? FileManager.default.createDirectory(
                        atPath: home + "/Library/Mail/\(Self.marker)-new/\(Self.marker)-inner",
                        withIntermediateDirectories: true)
                }
                return DiskScanner.Calls.live.openDirectory(path)
            },
            disableMaterialization: { true })
        let (reply, text, progress) = await reply(home, calls: calls)
        let result = try analysis(reply)
        let didSwap = swapped.load(ordering: .relaxed)
        #expect(didSwap)
        #expect(!text.contains(Self.marker))
        for frame in progress { #expect(!(frame.currentPath ?? "").contains(Self.marker)) }
        #expect(find(home + "/Library/Mail", in: result.root)?.isProtected == true)  // By its path.
        #expect(find(home + "/Library Old/Mail", in: result.root)?.isProtected == true)  // By its identity.
    }

    @Test func aFolderThatCanOnlyBeSearchedIsAWayThrough() async throws {
        try write("locked/open/file")
        chmod(home + "/locked", 0o311)  // Search, no listing.
        defer { chmod(home + "/locked", 0o755) }
        let result = try analysis(await reply(home + "/locked/open").reply)
        #expect(result.root.path == home + "/locked/open" && result.files == 1)
    }

    @Test func dotDotGoesToTheRealParentAcrossAFirmlink() async throws {
        // `/System/Volumes/Data/Users` is the firmlinked `/Users`: its real parent is `/`, not the data volume.
        let refuseAll = DiskScanner.Calls(openDirectory: { _ in -EPERM }, disableMaterialization: { true })
        let scanner = DiskScanner(options: .init(workers: 1, protectedRoots: roots), calls: refuseAll)
        #expect(try await scanner.scan(root: "/System/Volumes/Data/Users/..").root == "/")
        #expect(try await scanner.scan(root: "/System/Volumes/Data/Users/../Users").root == "/Users")
        #expect(try await scanner.scan(root: "/Users/..").root == "/")
    }

    // MARK: Errors

    @Test func errorsNeverNameThePath() async throws {
        try makeHome()
        let missing = await reply(home + "/\(Self.marker)-nothing/here")
        guard case .failure(let error) = missing.reply else { throw Failure("expected an error") }
        #expect(error.code == .pathNotFound)
        #expect(!missing.text.contains(Self.marker) && !missing.text.contains(home))

        let notAFolder = await reply(home + "/Projects/app/main.swift/\(Self.marker)")
        guard case .failure(let error) = notAFolder.reply else { throw Failure("expected an error") }
        #expect(error.code == .pathNotFound && !notAFolder.text.contains(Self.marker))
    }

    @Test(arguments: [
        JSONValue.object([:]), .object(["path": .string("relative")]), .object(["path": .int(1)]),
        .object(["path": .string("/"), "depth": .int(-1)]),
        .object(["path": .string("/"), "depth": .int(Int64(DiskAnalyzeService.maxDepth) + 1)]),
        .object(["path": .string("/"), "depth": .string("2")]),
        .object(["path": .string("/"), "reclaimable": .string("yes")]),
        .object(["path": .string("/dev/null"), "top": .int(0)]),
        .object(["path": .string("/dev/null"), "top": .int(Int64(DiskAnalyzeService.topRange.upperBound) + 1)]),
        .object(["path": .string("/dev/null"), "top": .string("5")]),
    ])
    func badParametersAreAUsageError(params: JSONValue) async {
        let reply = await service().respond(to: DiskAnalyzeService.method, params: params)
        guard case .failure(let error) = reply else { return #expect(Bool(false), "\(reply)") }
        #expect(error.code == .usage)
    }

    @Test func otherMethodsAreUnsupported() async {
        #expect(await service().respond(to: "disk.other", params: .null) == .unsupported("disk.other"))
    }

    @Test func aReplyTooLargeForAFrameIsAnError() async throws {
        for index in 0..<20 { try write("many/f\(index)/x") }
        let small = DiskAnalyzeService(protectedRoots: roots, workers: 1, maxReplyBytes: 1_000)
        let reply = await small.respond(
            to: DiskAnalyzeService.method, params: .object(["path": .string(home), "depth": .int(3)]))
        guard case .failure(let error) = reply else { throw Failure("expected an error") }
        #expect(error.code == .replyTooLarge)
    }

    @Test func aTreeTooLargeIsReportedBeforeAnyReclaimableWalk() async throws {
        for index in 0..<20 { try write("many/f\(index)/x") }
        let opens = Atomic(0)
        let counting = DiskScanner.Calls(
            openDirectory: { path in
                opens.add(1, ordering: .relaxed)
                return DiskScanner.Calls.live.openDirectory(path)
            },
            disableMaterialization: { true })
        let small = DiskAnalyzeService(protectedRoots: roots, calls: counting, workers: 1, maxReplyBytes: 1_000)
        let reply = await small.respond(
            to: DiskAnalyzeService.method,
            params: DiskAnalyzeService.Parameters(path: home, depth: 3, reclaimable: true).json)
        guard case .failure(let error) = reply else { throw Failure("expected an error") }
        #expect(error.code == .replyTooLarge)
        let opened = opens.load(ordering: .relaxed)
        #expect(opened == 22)  // One walk: home, many, and its 20 folders.
    }

    @Test func theEarlySizeCheckCountsTheReclaimableField() async throws {
        for index in 0..<20 { try write("many/f\(index)/x") }
        let parameters = DiskAnalyzeService.Parameters(path: home, depth: 3)
        var tree = try await service().analyze(parameters)
        let bare = try WholeJSON.makeEncoder().encode(tree).count
        tree.setReclaimable(Dictionary(uniqueKeysWithValues: tree.listedPaths.map { ($0, .some(0)) }))
        let withField = try WholeJSON.makeEncoder().encode(tree).count
        #expect(withField > bare + 20 * 20)

        let opens = Atomic(0)
        let counting = DiskScanner.Calls(
            openDirectory: { path in
                opens.add(1, ordering: .relaxed)
                return DiskScanner.Calls.live.openDirectory(path)
            },
            disableMaterialization: { true })
        // The tree fits; with the reclaimable field it can't.
        let tight = DiskAnalyzeService(
            protectedRoots: roots, calls: counting, workers: 1, maxReplyBytes: (bare + withField) / 2)
        var reclaimable = parameters
        reclaimable.reclaimable = true
        let reply = await tight.respond(to: DiskAnalyzeService.method, params: reclaimable.json)
        guard case .failure(let error) = reply else { throw Failure("expected an error") }
        #expect(error.code == .replyTooLarge)
        let opened = opens.load(ordering: .relaxed)
        #expect(opened == 22)  // The main walk only.
    }

    // MARK: Reclaimable, the volume, one at a time

    @Test func reclaimableIsReadForEachListedItem() async throws {
        try makeHome()
        let result = try analysis(await reply(home, depth: 2, reclaimable: true).reply)
        var listed = 0
        func check(_ item: DiskAnalysis.Item) {
            listed += 1
            #expect(item.reclaimableBytes != nil, "\(item.path)")  // Asked for: present, maybe null.
            item.children?.forEach(check)
        }
        check(result.root)
        #expect(listed > 3)
        let projects = try #require(find(home + "/Projects", in: result.root))
        #expect(projects.reclaimableBytes == .some(projects.allocatedBytes))  // Nothing shared, nothing refused.
        let mail = try #require(find(home + "/Library/Mail", in: result.root))
        #expect(mail.reclaimableBytes == .some(mail.allocatedBytes))

        let json = try WholeJSON.value(of: try analysis(await reply(home, depth: 1).reply))
        #expect(json["root"]?["reclaimableBytes"] == nil)  // Not asked for: omitted.
    }

    @Test func topKeepsReclaimableTotalsForTheFullSubtree() async throws {
        try write("big/main/a", size: 40_000)
        try write("big/extra/b", size: 8_192)
        try write("small/c", size: 4_096)
        let result = try analysis(await reply(home, depth: 2, reclaimable: true, top: 1).reply)
        let big = try #require(result.root.children?.first)
        let main = try #require(big.children?.first)
        #expect(result.listedPaths == [home, home + "/big", home + "/big/main"])
        #expect(result.root.reclaimableBytes == .some(result.root.allocatedBytes))
        #expect(big.reclaimableBytes == .some(big.allocatedBytes))
        #expect(main.reclaimableBytes == .some(main.allocatedBytes))
        #expect(result.root.allocatedBytes > big.allocatedBytes && big.allocatedBytes > main.allocatedBytes)
    }

    @Test func aVolumeRootReportsHiddenSpace() async throws {
        #expect(try analysis(await reply(home).reply).volume == nil)

        let image = TempDir()
        let mountPoint = home + "/volume"
        try FileManager.default.createDirectory(atPath: mountPoint, withIntermediateDirectories: false)
        try hdiutil(["create", "-size", "4m", "-fs", "HFS+", "-volname", "WholeTest", image.path + "/v.dmg"])
        try hdiutil(["attach", "-nobrowse", "-noverify", "-mountpoint", mountPoint, image.path + "/v.dmg"])
        defer { try? hdiutil(["detach", mountPoint, "-force"]) }
        try Data(count: 200_000).write(to: URL(fileURLWithPath: mountPoint + "/file"))

        // A disk image is a removable volume, so `disk.analyze` keeps it opaque; the space math is checked on the scan.
        let result = DiskAnalysis(try await DiskScanner(options: .init(workers: 1)).scan(root: mountPoint), depth: 1)
        let volume = try #require(result.volume)
        #expect(volume.totalBytes > 0 && volume.usedBytes <= volume.totalBytes)
        #expect(volume.hiddenBytes == volume.usedBytes - result.root.allocatedBytes)
    }

    @Test func aVolumeUnderVolumesIsProtectedAsAWhole() async throws {
        let image = TempDir()
        let name = "WholeTest\(UInt32.random(in: 0..<UInt32.max))"
        try hdiutil(["create", "-size", "4m", "-fs", "HFS+", "-volname", name, image.path + "/v.dmg"])
        try hdiutil(["attach", "-nobrowse", "-noverify", image.path + "/v.dmg"])  // At /Volumes/<name>.
        let mountPoint = "/Volumes/" + name
        defer { try? hdiutil(["detach", mountPoint, "-force"]) }
        try FileManager.default.createDirectory(
            atPath: mountPoint + "/\(Self.marker)-folder/\(Self.marker)-inner", withIntermediateDirectories: true)

        let atVolume = await reply(mountPoint)
        let expected = try comparable(atVolume.reply)
        #expect(expected.root.path == mountPoint && expected.root.isProtected && expected.root.children == nil)
        #expect(expected.volume == nil)
        for path in [mountPoint + "/\(Self.marker)-folder", mountPoint + "/\(Self.marker)-missing/x"] {
            let other = await reply(path)
            #expect(try comparable(other.reply) == expected, "\(path)")
            #expect(!other.text.contains(Self.marker))
            for frame in other.progress { #expect(frame.currentPath == nil || frame.currentPath == mountPoint) }
        }
    }

    private func hdiutil(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments + ["-quiet"]
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0, "hdiutil \(arguments[0]) failed")
    }

    @Test func oneAnalysisRunsAtATime() async throws {
        try write("a/file")
        let opened = DispatchSemaphore(value: 0)
        let gate = DispatchSemaphore(value: 0)
        let first = Atomic(true)
        // The first scan's first folder waits until the second request is in line.
        let calls = DiskScanner.Calls(
            openDirectory: { path in
                if first.exchange(false, ordering: .relaxed) {
                    opened.signal()
                    gate.wait()
                }
                return DiskScanner.Calls.live.openDirectory(path)
            },
            disableMaterialization: { true })
        let service = DiskAnalyzeService(protectedRoots: roots, calls: calls, workers: 1, progressInterval: .zero)
        let params = DiskAnalyzeService.Parameters(path: home).json
        let firstReply = Task { await service.respond(to: DiskAnalyzeService.method, params: params) }
        await waitForSignal(opened)
        let phases = Mutex<[DiskAnalyzeProgress.Phase]>([])
        let progress = IPCProgress { data in
            let decoded = try! WholeJSON.decode(DiskAnalyzeProgress.self, from: data)
            phases.withLock { $0.append(decoded.phase) }
        }
        let secondReply = Task {
            await service.respond(to: DiskAnalyzeService.method, params: params, progress: progress)
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(phases.withLock { $0 } == [.waiting])  // In line, not scanning.
        gate.signal()
        guard case .data = await firstReply.value, case .data = await secondReply.value else {
            throw Failure("both should succeed")
        }
        #expect(phases.withLock { $0 }.contains(.scanning))
    }

    @Test func aWaiterThatGoesAwayLeavesTheLine() async throws {
        try write("a/file")
        let opened = DispatchSemaphore(value: 0)
        let gate = DispatchSemaphore(value: 0)
        let first = Atomic(true)
        let calls = DiskScanner.Calls(
            openDirectory: { path in
                if first.exchange(false, ordering: .relaxed) {
                    opened.signal()
                    gate.wait()
                }
                return DiskScanner.Calls.live.openDirectory(path)
            },
            disableMaterialization: { true })
        let service = DiskAnalyzeService(protectedRoots: roots, calls: calls, workers: 1, progressInterval: .zero)
        let params = DiskAnalyzeService.Parameters(path: home).json
        let firstReply = Task { await service.respond(to: DiskAnalyzeService.method, params: params) }
        await waitForSignal(opened)
        let gone = Task { await service.respond(to: DiskAnalyzeService.method, params: params) }
        try await Task.sleep(for: .milliseconds(100))
        gone.cancel()
        guard case .failure = await gone.value else { throw Failure("a cancelled waiter fails") }
        gate.signal()
        guard case .data = await firstReply.value else { throw Failure("the first should succeed") }
        // The line is free again.
        guard case .data = await service.respond(to: DiskAnalyzeService.method, params: params) else {
            throw Failure("the next should succeed")
        }
    }

    @Test func aClientThatGoesAwayKeepsTheTurnUntilItsScanStops() async throws {
        try write("a/file")
        let opened = DispatchSemaphore(value: 0)
        let gate = DispatchSemaphore(value: 0)
        let first = Atomic(true)
        let calls = DiskScanner.Calls(
            openDirectory: { path in
                if first.exchange(false, ordering: .relaxed) {
                    opened.signal()
                    gate.wait()  // A stalled file system call.
                }
                return DiskScanner.Calls.live.openDirectory(path)
            },
            disableMaterialization: { true })
        let service = DiskAnalyzeService(protectedRoots: roots, calls: calls, workers: 1, progressInterval: .zero)
        let params = DiskAnalyzeService.Parameters(path: home).json
        let gone = Task { await service.respond(to: DiskAnalyzeService.method, params: params) }
        await waitForSignal(opened)
        gone.cancel()
        let phases = Mutex<[DiskAnalyzeProgress.Phase]>([])
        let progress = IPCProgress { data in
            let decoded = try! WholeJSON.decode(DiskAnalyzeProgress.self, from: data)
            phases.withLock { $0.append(decoded.phase) }
        }
        let next = Task { await service.respond(to: DiskAnalyzeService.method, params: params, progress: progress) }
        try await Task.sleep(for: .milliseconds(200))
        #expect(phases.withLock { $0 } == [.waiting])  // The stalled worker still holds the turn.
        gate.signal()
        guard case .failure = await gone.value, case .data = await next.value else {
            throw Failure("the first is cancelled, the next succeeds")
        }
    }

    private func waitForSignal(_ semaphore: DispatchSemaphore) async {
        await withCheckedContinuation { continuation in
            Thread.detachNewThread {
                semaphore.wait()
                continuation.resume()
            }
        }
    }
}
