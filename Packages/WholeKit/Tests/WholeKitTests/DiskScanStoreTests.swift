import Darwin
import Foundation
import Testing

@testable import WholeKit

@Suite struct DiskScanStoreTests {
    private static let scannedAt = Date(timeIntervalSinceReferenceDate: 800_123_456.75)

    private static func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("whole-disk-store-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func sampleSnapshot() -> DiskScanSnapshot {
        let folders: [DiskFolder] = [
            DiskFolder(
                name: "/", parent: nil, children: [1, 2, 3], allocatedBytes: 120_000_000_000, files: 125_430,
                clonedFiles: 412),
            DiskFolder(
                name: "Users", parent: 0, children: [4, 5], allocatedBytes: 85_000_000_000, files: 90_000,
                clonedFiles: 300),
            DiskFolder(
                name: "Applications", parent: 0, allocatedBytes: 25_000_000_000, files: 30_000, clonedFiles: 100),
            DiskFolder(
                name: "Locked", parent: 0, allocatedBytes: 0, files: 0, isReadable: false, listingFailed: true),
            DiskFolder(
                name: "paolo", parent: 1, children: [6], allocatedBytes: 84_000_000_000, files: 89_500,
                clonedFiles: 299, isReadable: false),
            DiskFolder(name: "Shared", parent: 1, allocatedBytes: 1_000_000_000, files: 500),
            DiskFolder(
                name: "Caf\u{00E9} \u{1F4C1} e\u{0301}", parent: 4, allocatedBytes: 4_200_000_000, files: 123,
                clonedFiles: 5, isReadable: true, isProtected: true, listingFailed: false),
        ]
        let result = DiskScanResult(
            root: "/", tree: DiskTree(folders: folders), reclaimableBytes: 12_345_678_901, folders: 7,
            hardLinkDuplicates: 88, refusedFolders: 14, failedReads: 3, iCloudOnlyFiles: 512,
            iCloudOnlyBytes: 9_876_543_210, iCloudOnlyFolders: 2, otherVolumes: 4,
            volume: DiskVolumeSpace(totalBytes: 494_384_795_648, usedBytes: 205_000_000_000),
            scannedAt: scannedAt,
            duration: Duration(secondsComponent: 41, attosecondsComponent: 300_000_000_000_000_000)
        )
        let usage = DiskUsage(
            totalBytes: 494_384_795_648, availableBytes: 180_000_000_000, purgeableBytes: 14_500_000_000)
        return DiskScanSnapshot(result: result, volume: usage)
    }

    /// The overview the app saves with `snapshot`: the browser's, with the drawer's five rows.
    private static func overview(_ snapshot: DiskScanSnapshot) -> DiskScanOverview {
        DiskScanOverview(
            DiskBrowser(result: snapshot.result, home: "/Users/paolo"), volume: snapshot.volume, largest: 5)
    }

    private static func save(_ snapshot: DiskScanSnapshot, to store: DiskScanStore) throws {
        try store.save(snapshot, overview: overview(snapshot))
    }

    private static func encode(_ snapshot: DiskScanSnapshot) throws -> Data {
        try DiskScanStore.encode(snapshot, overview: overview(snapshot))
    }

    /// Where the tree's uncompressed size sits in a file of the current format: after the prefix, the overview's two
    /// sizes and its bytes.
    private static func treeSizeOffset(_ data: Data) -> Int {
        var le: UInt64 = 0
        _ = withUnsafeMutableBytes(of: &le) { data.copyBytes(to: $0, from: 14..<22) }
        return 22 + Int(UInt64(littleEndian: le))
    }

    @Test func roundTripPreservesAllFieldsAndPermissions() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let nestedDir = dir.appendingPathComponent("Whole", isDirectory: true)
        let store = DiskScanStore(paths: IPCPaths(directory: nestedDir.path))
        #expect(try store.load() == nil)

        let snapshot = Self.sampleSnapshot()
        try Self.save(snapshot, to: store)

        // Private directory (0700) and private file (0600), no leftover temp files.
        var dirStat = stat()
        #expect(lstat(nestedDir.path, &dirStat) == 0)
        #expect(dirStat.st_mode & 0o777 == 0o700)

        var fileStat = stat()
        #expect(lstat(store.path, &fileStat) == 0)
        #expect(fileStat.st_mode & 0o777 == 0o600)

        let entries = try FileManager.default.contentsOfDirectory(atPath: nestedDir.path)
        #expect(entries == ["disk-scan.bin"])

        let loaded = try store.load()
        #expect(loaded == snapshot)
        #expect(try store.loadOverview() == .overview(Self.overview(snapshot)))
    }

    @Test func overviewKeepsWhatTheClosedAppShows() throws {
        let snapshot = Self.sampleSnapshot()
        let overview = Self.overview(snapshot)
        #expect(overview.root == "/")
        #expect(overview.scannedWholeDisk)
        #expect(overview.volume == snapshot.volume)
        #expect(overview.summary == DiskScanSummary(snapshot.result))
        // The home folder's path is opened (`Users`, then `paolo`, give way to their subfolders), largest first.
        #expect(
            overview.largest.map(\.name) == ["Applications", "Caf\u{00E9} \u{1F4C1} e\u{0301}", "Shared", "Locked"])
        #expect(overview.largest.map(\.isProtected) == [false, true, false, false])
        #expect(overview.largest.last?.listingFailed == true)
        #expect(overview.categories.total == DiskBrowser(result: snapshot.result).categories.rootTotals.total)
    }

    @Test func overviewIsReadWithoutTheTree() throws {
        let snapshot = Self.sampleSnapshot()
        var data = try Self.encode(snapshot)
        // A broken tree block: the tree can't be read, the overview still can.
        data[data.count - 3] ^= 0xFF
        data[data.count - 7] ^= 0xFF
        #expect(try DiskScanStore.decodeOverview(data) == .overview(Self.overview(snapshot)))
        #expect(throws: DiskScanStoreError.self) { _ = try DiskScanStore.decode(data) }
    }

    @Test func overviewFileReadNeedsNoTreeBytes() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let snapshot = Self.sampleSnapshot()
        var data = try Self.encode(snapshot)
        // Keep only the overview and the tree's size header, with none of its compressed bytes.
        data = data.prefix(Self.treeSizeOffset(data) + 8)
        let store = DiskScanStore(path: dir.appendingPathComponent("scan.bin").path)
        try data.write(to: URL(fileURLWithPath: store.path))
        #expect(try store.loadOverview() == .overview(Self.overview(snapshot)))
        #expect(throws: DiskScanStoreError.self) { _ = try store.load() }
    }

    @Test func overviewRoundTripsWithoutOptionals() throws {
        let snapshot = Self.sampleSnapshot()
        var overview = Self.overview(snapshot)
        overview.volume = nil
        overview.summary.hiddenBytes = nil
        overview.scannedWholeDisk = false
        overview.largest = []
        let data = try DiskScanStore.encode(snapshot, overview: overview)
        #expect(try DiskScanStore.decodeOverview(data) == .overview(overview))

        overview.volume = DiskUsage(totalBytes: 500, availableBytes: 200, purgeableBytes: nil)
        let again = try DiskScanStore.encode(snapshot, overview: overview)
        #expect(try DiskScanStore.decodeOverview(again) == .overview(overview))
    }

    @Test func aFileInTheFirstFormatIsTreeOnly() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = DiskScanStore(path: dir.appendingPathComponent("scan.bin").path)
        let snapshot = Self.sampleSnapshot()
        let old = try DiskScanStore.encodeTreeOnly(snapshot)
        #expect(FileManager.default.createFile(atPath: store.path, contents: old))

        #expect(try store.loadOverview() == .treeOnly)
        #expect(try store.load() == snapshot)

        // Saved again, it has its overview.
        try Self.save(snapshot, to: store)
        #expect(try store.loadOverview() == .overview(Self.overview(snapshot)))
        #expect(try store.load() == snapshot)
    }

    @Test func roundTripHandlesNilOptionals() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = DiskScanStore(path: dir.appendingPathComponent("scan.bin").path)
        let result = DiskScanResult(
            root: "/Users/me",
            tree: DiskTree(folders: [DiskFolder(name: "/Users/me", parent: nil, allocatedBytes: 42, files: 1)]),
            reclaimableBytes: nil, volume: nil, scannedAt: Self.scannedAt, duration: .milliseconds(50))

        // Nil volume usage
        let snapshotNoUsage = DiskScanSnapshot(result: result, volume: nil)
        try Self.save(snapshotNoUsage, to: store)
        #expect(try store.load() == snapshotNoUsage)

        // Volume usage with nil purgeable
        let snapshotNoPurgeable = DiskScanSnapshot(
            result: result, volume: DiskUsage(totalBytes: 500, availableBytes: 200, purgeableBytes: nil))
        try Self.save(snapshotNoPurgeable, to: store)
        #expect(try store.load() == snapshotNoPurgeable)
    }

    @Test func atomicOverwriteAndRemove() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = DiskScanStore(path: dir.appendingPathComponent("scan.bin").path)
        let first = Self.sampleSnapshot()
        try Self.save(first, to: store)

        var second = first
        second.result.refusedFolders = 999
        second.volume = DiskUsage(totalBytes: 1_000, availableBytes: 500, purgeableBytes: 10)
        try Self.save(second, to: store)

        #expect(try store.load() == second)
        let entries = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(entries == ["scan.bin"])

        store.remove()
        #expect(try store.load() == nil)
    }

    @Test func largeTreeCompressesAndRoundTrips() throws {
        let count = 20_000
        var folders: [DiskFolder] = []
        folders.reserveCapacity(count)
        folders.append(DiskFolder(name: "/", parent: nil, allocatedBytes: UInt64(count) * 4096, files: count))
        for i in 1..<count {
            let parent = (i - 1) / 4
            folders.append(
                DiskFolder(
                    name: "folder-\(i)", parent: parent, allocatedBytes: UInt64(count - i) * 1024, files: i % 50,
                    clonedFiles: i % 5, isReadable: i % 100 != 0))
            folders[parent].children.append(i)
        }
        let result = DiskScanResult(
            root: "/", tree: DiskTree(folders: folders),
            volume: DiskVolumeSpace(totalBytes: 500_000_000_000, usedBytes: 250_000_000_000),
            scannedAt: Self.scannedAt, duration: .seconds(12))
        let snapshot = DiskScanSnapshot(result: result, volume: nil)

        let encoded = try Self.encode(snapshot)
        // Compact binary + LZFSE stays well under 250 KB for 20,000 folders.
        #expect(encoded.count < 250_000)

        let decoded = try DiskScanStore.decode(encoded)
        #expect(decoded == snapshot)
    }

    @Test func rejectsCorruptAndTamperedPayloads() throws {
        let valid = try Self.encode(Self.sampleSnapshot())

        // Truncated header
        #expect(throws: DiskScanStoreError.self) {
            _ = try DiskScanStore.decode(Data([0x57, 0x48]))
        }

        // Bad magic
        var badMagic = valid
        badMagic[0] = 0x00
        #expect(throws: DiskScanStoreError.self) {
            _ = try DiskScanStore.decode(badMagic)
        }

        // Unsupported version
        var badVersion = valid
        badVersion[4] = 99
        #expect(throws: DiskScanStoreError.self) {
            _ = try DiskScanStore.decode(badVersion)
        }

        // Truncated compressed stream
        #expect(throws: DiskScanStoreError.self) {
            _ = try DiskScanStore.decode(valid.prefix(valid.count - 10))
        }

        // Declared size mismatch: the overview's, then the tree's
        var badOverviewSize = valid
        badOverviewSize[6] ^= 0x01
        #expect(throws: DiskScanStoreError.self) {
            _ = try DiskScanStore.decodeOverview(badOverviewSize)
        }
        var badTreeSize = valid
        badTreeSize[Self.treeSizeOffset(valid)] ^= 0x01
        #expect(throws: DiskScanStoreError.self) {
            _ = try DiskScanStore.decode(badTreeSize)
        }

        // No overview, or an empty one
        var zeroSize = valid
        zeroSize.replaceSubrange(6..<14, with: [UInt8](repeating: 0, count: 8))
        #expect(throws: DiskScanStoreError.self) { _ = try DiskScanStore.decodeOverview(zeroSize) }
        #expect(throws: DiskScanStoreError.self) { _ = try DiskScanStore.decode(zeroSize) }

        // An overview longer than the file, leaving no room for the tree's size, or empty
        for length: UInt64 in [0, UInt64(valid.count), UInt64(valid.count - 22 - 7), .max] {
            var badLength = valid
            var le = length.littleEndian
            withUnsafeBytes(of: &le) { badLength.replaceSubrange(14..<22, with: $0) }
            #expect(throws: DiskScanStoreError.self) {
                _ = try DiskScanStore.decodeOverview(badLength)
            }
            #expect(throws: DiskScanStoreError.self) {
                _ = try DiskScanStore.decode(badLength)
            }
        }

        // Truncated anywhere: never a crash, always an error for the tree. The overview reads until its own block
        // or the tree's size is cut, and doesn't need the tree's bytes after that.
        let overviewEnd = Self.treeSizeOffset(valid) + 8
        for length in Array(stride(from: 0, to: valid.count, by: max(valid.count / 40, 1))) + [overviewEnd - 1] {
            let truncated = valid.prefix(length)
            #expect(throws: DiskScanStoreError.self) { _ = try DiskScanStore.decode(truncated) }
            if length < overviewEnd {
                #expect(throws: DiskScanStoreError.self) { _ = try DiskScanStore.decodeOverview(truncated) }
            } else {
                #expect(try DiskScanStore.decodeOverview(truncated) == .overview(Self.overview(Self.sampleSnapshot())))
            }
        }
    }

    /// Values that decode but would trap where they're used are refused: category totals whose sum overflows,
    /// durations out of range, a share that isn't a fraction.
    @Test func rejectsValuesThatWouldTrap() throws {
        let snapshot = Self.sampleSnapshot()
        let good = Self.overview(snapshot)

        var overflowing = good
        overflowing.categories = DiskCategoryTotals()
        overflowing.categories[.apps] = .max
        overflowing.categories[.documents] = 1
        #expect(throws: DiskScanStoreError.self) {
            _ = try DiskScanStore.decodeOverview(try DiskScanStore.encode(snapshot, overview: overflowing))
        }

        var rowOverflow = good
        rowOverflow.largest[0].categories[.media] = .max
        rowOverflow.largest[0].categories[.system] = .max
        #expect(throws: DiskScanStoreError.self) {
            _ = try DiskScanStore.decodeOverview(try DiskScanStore.encode(snapshot, overview: rowOverflow))
        }

        var badShare = good
        badShare.largest[0].share = .nan
        #expect(throws: DiskScanStoreError.self) {
            _ = try DiskScanStore.decodeOverview(try DiskScanStore.encode(snapshot, overview: badShare))
        }

        let badDurations: [Duration] = [
            .seconds(Int64.max), .seconds(-1), Duration(secondsComponent: 400 * 86_400, attosecondsComponent: 0),
        ]
        for duration in badDurations {
            var overview = good
            overview.summary.duration = duration
            #expect(throws: DiskScanStoreError.self) {
                _ = try DiskScanStore.decodeOverview(try DiskScanStore.encode(snapshot, overview: overview))
            }
            var tree = snapshot
            tree.result.duration = duration
            #expect(throws: DiskScanStoreError.self) {
                _ = try DiskScanStore.decode(try DiskScanStore.encode(tree, overview: good))
            }
        }
    }

    @Test func refusesToFollowSymlinkOnLoad() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let realPath = dir.appendingPathComponent("real.bin").path
        let linkPath = dir.appendingPathComponent("link.bin").path
        try Self.save(Self.sampleSnapshot(), to: DiskScanStore(path: realPath))
        #expect(symlink(realPath, linkPath) == 0)

        let store = DiskScanStore(path: linkPath)
        #expect(throws: DiskScanStoreError.self) {
            _ = try store.load()
        }
    }

    @Test func sessionRestoreOnlyAppliesWhenIdle() {
        let snapshot = Self.sampleSnapshot()

        var idle = DiskAnalyzerSession()
        let firstRestore = idle.restore(snapshot.result)
        #expect(firstRestore)
        #expect(idle.phase == .finished)
        #expect(idle.result == snapshot.result)

        // Calling restore again after restore is ignored.
        let other = DiskScanResult(
            root: "/other",
            tree: DiskTree(folders: [DiskFolder(name: "/other", parent: nil)]),
            scannedAt: Self.scannedAt, duration: .seconds(1))
        let secondRestore = idle.restore(other)
        #expect(!secondRestore)
        #expect(idle.result == snapshot.result)

        // A scan already running ignores a late restore.
        var running = DiskAnalyzerSession()
        running.start()
        let runningRestore = running.restore(snapshot.result)
        #expect(!runningRestore)
        #expect(running.phase == .scanning)
        #expect(running.result == nil)
    }

    @Test func sessionRestoresAnOverviewWithoutAResult() {
        var session = DiskAnalyzerSession()
        let restored = session.restore()
        #expect(restored)
        #expect(session.phase == .finished)
        #expect(session.result == nil)
        // Restored once: a later restore, with a tree or not, is ignored.
        let withTree = session.restore(Self.sampleSnapshot().result)
        #expect(!withTree)
        #expect(session.result == nil)
        let again = session.restore()
        #expect(!again)
    }
}
