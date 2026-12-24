import Darwin
import Foundation
import Testing
import WholeTestSupport

@testable import WholeKit

/// `DiskScanResult.afterCleaning` on hand-made snapshots of `/` whose folders lead to a fresh temp directory, so the
/// paths it checks again are real and nothing outside the fixture is read.
@Suite struct DiskAfterCleanTests {
    private let dir = TempDir()
    /// `dir.path` resolved (`/private/var/...`): the tree's names and the scanner's results use it.
    private var base: String {
        let resolved = realpath(dir.path, nil)!
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// A snapshot of `/` holding `base` through its real path, with `below` (path under `base`, own bytes, own files)
    /// under it, parents listed before their children. Every row's totals cover its subtree.
    private func snapshot(_ below: [(String, UInt64, Int)]) -> DiskScanResult {
        var rows = [DiskFolder(name: "/", parent: nil)]
        var index: [String: Int] = [:]
        func add(_ name: String, under parent: Int, key: String, bytes: UInt64 = 0, files: Int = 0) {
            rows.append(DiskFolder(name: name, parent: parent, allocatedBytes: bytes, files: files))
            rows[parent].children.append(rows.count - 1)
            index[key] = rows.count - 1
        }
        var parent = 0
        for name in base.split(separator: "/").map(String.init) {
            add(name, under: parent, key: "@" + name)
            parent = rows.count - 1
        }
        index[""] = parent
        for (path, bytes, files) in below {
            let up = (path as NSString).deletingLastPathComponent
            add((path as NSString).lastPathComponent, under: index[up]!, key: path, bytes: bytes, files: files)
        }
        for i in stride(from: rows.count - 1, through: 1, by: -1) {
            rows[rows[i].parent!].allocatedBytes += rows[i].allocatedBytes
            rows[rows[i].parent!].files += rows[i].files
        }
        return DiskScanResult(
            root: "/", tree: DiskTree(folders: rows), scannedAt: Date(timeIntervalSinceReferenceDate: 800_000_000),
            duration: .zero)
    }

    private func removed(_ path: String, _ identity: (Int32, UInt64) = (0, 0)) -> CleanTarget.File {
        CleanTarget.File(
            path: path, pathRedacted: false, device: identity.0, inode: identity.1, kind: "directory",
            modifiedSeconds: 0, modifiedNanoseconds: 0)
    }

    private func write(_ relativePath: String, size: Int) throws -> String {
        let path = base + "/" + relativePath
        try FileManager.default.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data(repeating: 7, count: size).write(to: URL(fileURLWithPath: path))
        return path
    }

    private func identity(_ path: String) -> (Int32, UInt64) {
        var info = stat()
        precondition(lstat(path, &info) == 0)
        return (info.st_dev, info.st_ino)
    }

    private func allocated(_ path: String) -> UInt64 {
        var info = stat()
        precondition(lstat(path, &info) == 0)
        return UInt64(info.st_blocks) * 512
    }

    private func folder(_ result: DiskScanResult, _ path: String) -> DiskFolder? {
        result.tree.folder(at: base + (path.isEmpty ? "" : "/" + path))
    }

    /// Every row from `path` (under `base`) down, by path, without the indices a removal renumbers.
    private func subtree(_ result: DiskScanResult, _ path: String) -> [String] {
        guard let top = result.tree.index(of: base + "/" + path) else { return [] }
        var lines: [String] = []
        var stack = [top]
        while let i = stack.popLast() {
            let row = result.tree.folders[i]
            lines.append(
                "\(result.tree.path(of: i)) \(row.allocatedBytes) \(row.files) \(row.clonedFiles) \(row.isReadable) "
                    + "\(row.listingFailed) \(row.children.count)")
            stack += row.children
        }
        return lines.sorted()
    }

    /// `scanned` (a real scan of a folder under `base`) grafted into `snapshot` where `parent` (path under `base`) is,
    /// its totals added up the chain, as a scan of `/` would have found it.
    private func graft(_ scanned: DiskScanResult, into snapshot: DiskScanResult, under parent: String) -> DiskScanResult
    {
        var rows = snapshot.tree.folders
        let at = snapshot.tree.index(of: base + (parent.isEmpty ? "" : "/" + parent))!
        let offset = rows.count
        for (i, row) in scanned.tree.folders.enumerated() {
            var row = row
            row.name = i == 0 ? (scanned.root as NSString).lastPathComponent : row.name
            row.parent = i == 0 ? at : row.parent.map { $0 + offset }
            row.children = row.children.map { $0 + offset }
            rows.append(row)
        }
        rows[at].children.append(offset)
        var next: Int? = at
        while let i = next {
            rows[i].allocatedBytes += scanned.tree.root.allocatedBytes
            rows[i].files += scanned.tree.root.files
            rows[i].clonedFiles += scanned.tree.root.clonedFiles
            next = rows[i].parent
        }
        var result = snapshot
        result.tree = DiskTree(folders: rows)
        result.folders = rows.count
        return result
    }

    /// The P2 race: a scan overlapped Quick Clean, and the app recreated its cache before the scanner reached it (or
    /// after). The folder is there, so the row the snapshot has stays as it is, subtree and all, until the next scan;
    /// only the folder that's really gone leaves.
    @Test func recreatedCacheKeepsItsSnapshotRow() async throws {
        let old = try write("cache/old", size: 4096)
        let cleaned = identity((old as NSString).deletingLastPathComponent)
        try FileManager.default.removeItem(atPath: base + "/cache")
        _ = try write("cache/new", size: 20_000)
        let original = snapshot([
            ("cache", 900_000, 40), ("cache/sub", 100_000, 10), ("gone", 50_000, 5), ("keep", 7_000, 1),
        ])
        let before = try #require(folder(original, ""))

        let updated = await original.afterCleaning([removed(base + "/cache", cleaned), removed(base + "/gone")])

        #expect(subtree(updated, "cache") == subtree(original, "cache") && subtree(original, "cache").count == 2)
        #expect(folder(updated, "gone") == nil)
        #expect(folder(updated, "keep")?.allocatedBytes == 7_000)
        let after = try #require(folder(updated, ""))
        #expect(after.allocatedBytes == before.allocatedBytes - 50_000 && after.files == before.files - 5)
        #expect(updated.tree.root.allocatedBytes == after.allocatedBytes)
        #expect(updated.folders == updated.tree.folders.count && updated.scannedAt == original.scannedAt)
        for (i, row) in updated.tree.folders.enumerated() {
            for child in row.children { #expect(child > i && updated.tree.folders[child].parent == i) }
        }
    }

    /// The same race end to end: the cache is cleaned and recreated with new contents, and a real scan of the fixture
    /// captures them. The removal reaches that new snapshot: the recreated folder's row and subtree stay exactly as
    /// scanned, counted once, nothing added; a folder the scan saw before it was removed leaves.
    @Test func overlappingScanKeepsTheRecreatedContentsItFound() async throws {
        let old = try write("data/cache/old", size: 4096)
        let cleaned = identity((old as NSString).deletingLastPathComponent)
        try FileManager.default.removeItem(atPath: base + "/data/cache")
        _ = try write("data/cache/new/a", size: 20_000)
        _ = try write("data/cache/b", size: 8_000)
        _ = try write("data/keep/c", size: 3_000)
        var options = DiskScanner.Options(workers: 1)
        options.background = true
        let scanned = try await DiskScanner(options: options).scan(root: base + "/data")
        #expect(scanned.root == base + "/data")
        // The scanner reached `gone` before Quick Clean removed it.
        let fresh = graft(scanned, into: snapshot([("gone", 50_000, 5)]), under: "")
        let cache = try #require(folder(fresh, "data/cache"))
        #expect(cache.files == 2 && folder(fresh, "data/cache/new") != nil)

        let updated = await fresh.afterCleaning([removed(base + "/data/cache", cleaned), removed(base + "/gone")])

        #expect(folder(updated, "gone") == nil)
        #expect(!subtree(fresh, "data/cache").isEmpty && subtree(updated, "data") == subtree(fresh, "data"))
        let root = try #require(folder(fresh, ""))
        #expect(folder(updated, "")?.allocatedBytes == root.allocatedBytes - 50_000)
        #expect(folder(updated, "")?.files == root.files - 5)
        #expect(updated.folders == fresh.folders - 1)
    }

    /// The scanner passed between the removal and the app recreating the folder, so the snapshot has no row for it:
    /// it stays absent, and nothing is walked or added.
    @Test func recreatedCacheMissingFromSnapshotStaysAbsent() async throws {
        _ = try write("cache/new", size: 12_000)
        let original = snapshot([("keep", 7_000, 1)])
        let updated = await original.afterCleaning([removed(base + "/cache")])
        #expect(updated == original)
    }

    /// The cleaned object itself is still there: the snapshot keeps its row.
    @Test func sameObjectKeepsItsRow() async throws {
        let file = try write("cache/old", size: 4096)
        let original = snapshot([("cache", 900_000, 40)])
        let updated = await original.afterCleaning([
            removed(base + "/cache", identity((file as NSString).deletingLastPathComponent))
        ])
        #expect(updated == original)
    }

    /// A symlink where the folder was, or on the way to it, is never followed or walked, and isn't known absence:
    /// the rows stay as the snapshot has them. A path whose ancestor is now a file is gone.
    @Test func symlinksAreNotFollowedAndKeepRows() async throws {
        _ = try write("elsewhere/big", size: 200_000)
        _ = try write("elsewhere/cache/x", size: 9_000)
        try FileManager.default.createSymbolicLink(atPath: base + "/cache", withDestinationPath: base + "/elsewhere")
        try FileManager.default.createSymbolicLink(atPath: base + "/lib", withDestinationPath: base + "/elsewhere")
        _ = try write("plain", size: 10)
        let original = snapshot([
            ("cache", 900_000, 40), ("lib", 0, 0), ("lib/cache", 300_000, 3), ("lib/gone", 20_000, 2),
            ("plain", 0, 0), ("plain/sub", 4_000, 1), ("elsewhere", 0, 0),
        ])
        let loose = CleanTarget.File(
            path: base + "/lib/cache/file", pathRedacted: false, device: 0, inode: 0, kind: "file",
            modifiedSeconds: 0, modifiedNanoseconds: 0)
        let updated = await original.afterCleaning([
            removed(base + "/cache"), removed(base + "/lib/cache"), removed(base + "/lib/gone"),
            removed(base + "/plain/sub"), loose,
        ])
        #expect(subtree(updated, "cache") == subtree(original, "cache"))
        #expect(subtree(updated, "lib") == subtree(original, "lib") && subtree(original, "lib").count == 3)
        #expect(folder(updated, "elsewhere")?.allocatedBytes == 0)
        #expect(folder(updated, "plain/sub") == nil && folder(updated, "plain")?.allocatedBytes == 0)
        #expect(folder(updated, "")?.allocatedBytes == folder(original, "")!.allocatedBytes - 4_000)
    }

    /// A removed loose file's parent, a real folder, is still walked once for its direct entries.
    @Test func looseFilesParentIsMeasuredWhenItsARealFolder() async throws {
        let left = try write("cache/left", size: 4096)
        let original = snapshot([("cache", 900_000, 5)])
        let loose = CleanTarget.File(
            path: base + "/cache/gone", pathRedacted: false, device: 0, inode: 0, kind: "file",
            modifiedSeconds: 0, modifiedNanoseconds: 0)
        let updated = await original.afterCleaning([loose])
        #expect(folder(updated, "cache")?.allocatedBytes == allocated(left) && folder(updated, "cache")?.files == 1)
        #expect(folder(updated, "")?.allocatedBytes == allocated(left))
    }

    /// A hard-linked file the scan counted in the removed folder, with a link surviving in `alias`: the removed
    /// folder's attributed bytes leave the tree and no other folder gains them (they show as hidden space against a
    /// fresh volume reading), and nothing underflows.
    @Test func survivingHardLinkMovesToNoOtherFolder() async throws {
        let counted = try write("linked/file", size: 30_000)
        try FileManager.default.createDirectory(atPath: base + "/alias", withIntermediateDirectories: true)
        #expect(link(counted, base + "/alias/file") == 0)
        let size = allocated(counted)
        try FileManager.default.removeItem(atPath: base + "/linked")
        // The scan counted the file once, in `linked`, the first folder it found it in.
        let original = snapshot([("linked", size, 1), ("alias", 0, 0), ("keep", 7_000, 1)])
        let updated = await original.afterCleaning([removed(base + "/linked")])
        #expect(folder(updated, "linked") == nil)
        #expect(folder(updated, "alias")?.allocatedBytes == 0 && folder(updated, "alias")?.files == 0)
        #expect(folder(updated, "")?.allocatedBytes == 7_000 && folder(updated, "")?.files == 1)
    }
}
