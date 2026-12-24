import CWholeShims
import Darwin
import Dispatch
import Foundation
import Synchronization
import Testing
import WholeKit
import WholeTestSupport

/// Fixture trees in a fresh temp directory, never the real home directory.
@Suite struct DiskScannerTests {
    private let dir = TempDir()
    /// `dir.path` resolved: it's under `/tmp`, a symlink to `/private/tmp`, and results name the resolved path.
    private var real: String { Self.resolved(dir.path) }

    private static func resolved(_ path: String) -> String {
        let resolved = realpath(path, nil)!
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Writes `size` non-zero bytes to `relativePath`, creating the folders on the way, and returns the path.
    @discardableResult
    private func write(_ relativePath: String, size: Int = 64 * 1024) throws -> String {
        let path = dir.path + "/" + relativePath
        try FileManager.default.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }).write(to: URL(fileURLWithPath: path))
        return path
    }

    private func mkdir(_ relativePath: String) throws {
        try FileManager.default.createDirectory(
            atPath: dir.path + "/" + relativePath, withIntermediateDirectories: true)
    }

    /// The file's allocated size, as `du` counts it.
    private func allocated(_ path: String) -> UInt64 {
        var info = stat()
        precondition(lstat(path, &info) == 0)
        return UInt64(info.st_blocks) * 512
    }

    private func scan(workers: Int = 2, calls: DiskScanner.Calls = .live) async throws -> DiskScanResult {
        try await DiskScanner(options: .init(workers: workers), calls: calls).scan(root: dir.path)
    }

    // MARK: Sizes and the tree

    @Test func treeAddsUpEachSubtree() async throws {
        let a = try write("a/one", size: 10_000)
        let b = try write("a/b/two", size: 200_000)
        let c = try write("c/three", size: 5_000)
        try mkdir("a/b/empty")

        let result = try await scan()
        let tree = result.tree
        #expect(result.allocatedBytes == allocated(a) + allocated(b) + allocated(c))
        #expect(result.files == 3)
        #expect(result.folders == 5)  // root, a, a/b, a/b/empty, c
        #expect(tree.folder(at: "a")?.allocatedBytes == allocated(a) + allocated(b))
        #expect(tree.folder(at: "a")?.files == 2)
        #expect(tree.folder(at: "a/b")?.allocatedBytes == allocated(b))
        #expect(tree.folder(at: "a/b/empty")?.allocatedBytes == 0)
        #expect(tree.folder(at: "c")?.allocatedBytes == allocated(c))
        #expect(result.root == real && tree.root.name == real)  // Scanned through `/tmp`, named by its real path.
        #expect(tree.path(of: try #require(tree.index(of: "a/b"))) == real + "/a/b")
        #expect(Set(tree.root.children.map { tree.folders[$0].name }) == ["a", "c"])
        for (index, folder) in tree.folders.enumerated() {
            #expect(folder.isReadable)
            if let parent = folder.parent { #expect(parent < index) }
        }
        #expect(result.refusedFolders == 0 && result.failedReads == 0 && result.otherVolumes == 0)
        #expect(result.reclaimableBytes == nil)  // Not asked for.
        #expect(result.scannedAt <= Date())
    }

    @Test func pathsUnderTheVolumeRootHaveOneSlash() {
        let tree = DiskTree(folders: [
            DiskFolder(name: "/", parent: nil, children: [1]), DiskFolder(name: "usr", parent: 0, children: [2]),
            DiskFolder(name: "bin", parent: 1),
        ])
        #expect(tree.path(of: 0) == "/")
        #expect(tree.path(of: 1) == "/usr")
        #expect(tree.path(of: 2) == "/usr/bin")
        #expect(tree.index(of: "usr/bin") == 2)
    }

    @Test func workerCountDoesntChangeTheResult() async throws {
        for i in 0..<40 { try write("d\(i % 7)/e\(i % 3)/f\(i)", size: 1_000 + i * 100) }
        let one = try await scan(workers: 1)
        let six = try await scan(workers: 6)
        #expect(one.allocatedBytes == six.allocatedBytes)
        #expect(one.files == six.files && one.folders == six.folders)
        for index in one.tree.folders.indices {
            let path = one.tree.path(of: index).dropFirst(real.count + 1)
            #expect(six.tree.folder(at: String(path))?.allocatedBytes == one.tree.folders[index].allocatedBytes)
        }
    }

    @Test func hardLinksAreCountedOnce() async throws {
        let file = try write("one/file", size: 100_000)
        try mkdir("two")
        #expect(link(file, dir.path + "/two/link") == 0)
        #expect(link(file, dir.path + "/one/link") == 0)

        let result = try await scan()
        #expect(result.allocatedBytes == allocated(file))
        #expect(result.files == 1)
        #expect(result.hardLinkDuplicates == 2)
    }

    @Test func clonesCountInFullButReclaimLess() async throws {
        let original = try write("original", size: 256 * 1024)
        let clone = dir.path + "/clone"
        try #require(clonefile(original, clone, 0) == 0, "the temp directory must be on APFS")
        let plain = try write("plain", size: 64 * 1024)

        let result = try await scan()
        #expect(result.allocatedBytes == allocated(original) + allocated(clone) + allocated(plain))
        #expect(result.tree.root.clonedFiles == 2)

        let scanner = DiskScanner()
        let reclaimClone = try #require(try await scanner.reclaimableBytes(of: clone))
        #expect(reclaimClone < allocated(clone))  // Its blocks are shared with the original.
        #expect(try await scanner.reclaimableBytes(of: plain) == allocated(plain))
    }

    @Test func reclaimableCountsHardLinksOnlyWhenEveryLinkIsInside() async throws {
        let inside = try write("in/file", size: 100_000)
        #expect(link(inside, dir.path + "/in/again") == 0)
        let shared = try write("in/shared", size: 50_000)
        try mkdir("out")
        #expect(link(shared, dir.path + "/out/shared") == 0)

        let reclaim = try await DiskScanner().reclaimableBytes(of: dir.path + "/in")
        #expect(reclaim == allocated(inside))  // `shared` stays reachable from `out`.
        #expect(try await DiskScanner().reclaimableBytes(of: dir.path) == allocated(inside) + allocated(shared))
    }

    @Test func aFileRootIsOneItem() async throws {
        let file = try write("file", size: 30_000)
        let result = try await DiskScanner().scan(root: file)
        #expect(result.tree.folders.count == 1)
        #expect(result.files == 1)
        #expect(result.allocatedBytes == allocated(file))
    }

    @Test func aMissingRootFails() async throws {
        await #expect(throws: DiskScanError.rootUnreadable(ENOENT)) {
            try await DiskScanner().scan(root: dir.path + "/missing")
        }
    }

    // MARK: Boundaries

    @Test func symlinksAreNeverFollowed() async throws {
        let outside = TempDir()
        try Data(count: 1_000_000).write(to: URL(fileURLWithPath: outside.path + "/big"))
        let file = try write("file", size: 10_000)
        #expect(symlink(outside.path, dir.path + "/out") == 0)
        #expect(symlink(dir.path, dir.path + "/loop") == 0)
        #expect(symlink(outside.path + "/big", dir.path + "/big") == 0)

        let result = try await scan()
        #expect(result.folders == 1)  // Only the root: no symlink was entered.
        #expect(result.files == 4)  // The file and three symlinks.
        let links = allocated(dir.path + "/out") + allocated(dir.path + "/loop") + allocated(dir.path + "/big")
        #expect(result.allocatedBytes == allocated(file) + links)

        // A symlink as the root is described, not followed.
        let root = try await DiskScanner().scan(root: dir.path + "/out")
        #expect(root.files == 1 && root.folders == 1)
        #expect(root.allocatedBytes < 1_000_000)
        // So is one written with a trailing slash or `/.`, which a plain lookup would follow.
        for path in [dir.path + "/out/", dir.path + "/out//", dir.path + "/out/.", dir.path + "/out/./"] {
            let slash = try await DiskScanner().scan(root: path)
            #expect(slash.files == 1 && slash.folders == 1)
            #expect(slash.allocatedBytes < 1_000_000)
        }
    }

    @Test func symlinksOnThePathToTheRootAreResolvedOnce() async throws {
        let outside = TempDir()
        try FileManager.default.createDirectory(atPath: outside.path + "/nested", withIntermediateDirectories: true)
        try Data(count: 65_536).write(to: URL(fileURLWithPath: outside.path + "/nested/file"))
        #expect(symlink(outside.path, dir.path + "/alias") == 0)

        // The scan covers exactly the folder its result names, never a path that still goes through a symlink.
        let result = try await DiskScanner().scan(root: dir.path + "/alias/nested")
        #expect(result.root == Self.resolved(outside.path) + "/nested")
        #expect(result.files == 1 && result.failedReads == 0)
    }

    @Test func pathsAreSplitOnSlashBytes() async throws {
        // A valid name that starts with a combining mark: as Swift `Character`s, "/\u{301}" is one character, not a
        // slash.
        let name = "\u{301}x"
        let outside = TempDir()
        try FileManager.default.createDirectory(
            atPath: outside.path + "/" + name + "/" + name, withIntermediateDirectories: true)
        try Data(count: 4_096).write(to: URL(fileURLWithPath: outside.path + "/" + name + "/" + name + "/file"))
        #expect(symlink(outside.path, dir.path + "/alias") == 0)

        let result = try await DiskScanner().scan(root: dir.path + "/alias/" + name)
        #expect(result.root.utf8.elementsEqual((Self.resolved(outside.path) + "/" + name).utf8))
        #expect(result.files == 1 && result.failedReads == 0)
        let index = try #require(result.tree.index(of: name))
        #expect(result.tree.folders[index].files == 1)
        let whole = try await DiskScanner().scan(root: outside.path)
        let nested = try #require(whole.tree.index(of: name + "/" + name))
        #expect(whole.tree.path(of: nested).utf8.elementsEqual((whole.root + "/" + name + "/" + name).utf8))
    }

    @Test func aRootWithANULIsRefused() async throws {
        try mkdir("child")
        await #expect(throws: DiskScanError.rootUnreadable(EINVAL)) {
            try await DiskScanner().scan(root: dir.path + "/child\u{0}suffix")
        }
    }

    @Test func aFolderIsNeverOpenedThroughASymlink() throws {
        try mkdir("target/nested")
        #expect(symlink(dir.path + "/target", dir.path + "/alias") == 0)
        let open = DiskScanner.Calls.live.openDirectory
        // As if an ancestor of a queued folder were swapped for a symlink between its listing and its open.
        #expect(open(real + "/alias/nested") == -ELOOP)
        #expect(open(real + "/alias") == -ELOOP)
        let fd = open(real + "/target/nested")
        #expect(fd >= 0)
        close(fd)
    }

    @Test func aFolderSwappedAfterItWasListedIsNotRead() async throws {
        let kept = try write("kept/file", size: 10_000)
        try write("elsewhere/big", size: 500_000)
        // As if `swapped` were replaced (an ancestor turned into a symlink, a volume mounted on it) between its
        // parent's listing and its own open: the path now leads to `elsewhere`.
        try mkdir("swapped")
        let calls = DiskScanner.Calls(
            openDirectory: { [real] path in
                let target = path == real + "/swapped" ? real + "/elsewhere" : path
                return DiskScanner.Calls.live.openDirectory(target)
            },
            disableMaterialization: DiskScanner.Calls.live.disableMaterialization)

        let result = try await scan(calls: calls)
        #expect(result.failedReads == 1)
        #expect(result.tree.folder(at: "swapped")?.isReadable == false)
        #expect(result.tree.folder(at: "swapped")?.allocatedBytes == 0)
        // `elsewhere` itself is still counted once, at its own place.
        #expect(result.allocatedBytes == allocated(kept) + allocated(dir.path + "/elsewhere/big"))
    }

    @Test func anUnreadableFolderIsCounted() async throws {
        let file = try write("open/file", size: 10_000)
        try write("locked/inside/secret", size: 50_000)
        let locked = dir.path + "/locked"
        #expect(chmod(locked, 0) == 0)
        defer { chmod(locked, 0o755) }

        let result = try await scan()
        #expect(result.refusedFolders == 1)
        #expect(result.failedReads == 0)
        #expect(result.tree.folder(at: "locked")?.isReadable == false)
        #expect(result.tree.folder(at: "locked")?.children == [])
        #expect(result.tree.folder(at: "open")?.isReadable == true)
        #expect(result.allocatedBytes == allocated(file))

        // What deleting a folder would free is unknown when part of it couldn't be read.
        #expect(try await DiskScanner().reclaimableBytes(of: dir.path) == nil)
        #expect(try await DiskScanner().reclaimableBytes(of: locked) == nil)
        #expect(try await DiskScanner().reclaimableBytes(of: dir.path + "/open") == allocated(file))
    }

    @Test func aNestedVolumeIsNotCrossed() async throws {
        let image = TempDir()
        let mountPoint = dir.path + "/volume"
        try mkdir("volume")
        try hdiutil(["create", "-size", "4m", "-fs", "HFS+", "-volname", "WholeTest", image.path + "/v.dmg"])
        try hdiutil(["attach", "-nobrowse", "-noverify", "-mountpoint", mountPoint, image.path + "/v.dmg"])
        defer { try? hdiutil(["detach", mountPoint, "-force"]) }
        try Data(count: 500_000).write(to: URL(fileURLWithPath: mountPoint + "/on-the-volume"))
        let file = try write("file", size: 10_000)

        let result = try await scan()
        #expect(result.otherVolumes == 1)
        #expect(result.tree.folder(at: "volume") == nil)
        #expect(result.allocatedBytes == allocated(file))
    }

    private func hdiutil(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments + ["-quiet"]
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0, "hdiutil \(arguments[0]) failed")
    }

    // MARK: Cancellation, failures and progress

    /// Opens folders for real, but the second open waits for `gate` after signalling `reached`.
    private final class GatedOpen: Sendable {
        let opens = Mutex(0)
        let reached = DispatchSemaphore(value: 0)
        let gate = DispatchSemaphore(value: 0)

        func calls() -> DiskScanner.Calls {
            DiskScanner.Calls(
                openDirectory: { [self] path in
                    let count = opens.withLock { count in
                        count += 1
                        return count
                    }
                    if count == 2 {
                        reached.signal()
                        gate.wait()
                    }
                    return DiskScanner.Calls.live.openDirectory(path)
                },
                disableMaterialization: DiskScanner.Calls.live.disableMaterialization)
        }

        /// Waits for the second open without blocking the cooperative pool.
        func waitUntilReached() async {
            await withCheckedContinuation { continuation in
                DispatchQueue.global().async { [self] in
                    reached.wait()
                    continuation.resume()
                }
            }
        }
    }

    @Test func cancelStopsTheWalk() async throws {
        for i in 0..<50 { try mkdir("f\(i)/g") }
        let gated = GatedOpen()
        let scan = DiskScanner(options: .init(workers: 1), calls: gated.calls()).start(root: dir.path)
        await gated.waitUntilReached()
        scan.cancel()
        gated.gate.signal()

        var last: DiskScanEvent?
        for await event in scan.events { last = event }
        #expect(last == .cancelled)
        #expect(gated.opens.withLock { $0 } == 2)  // Nothing opened after the cancel.
    }

    @Test func aConsumerThatGoesAwayStopsTheWalk() async throws {
        for i in 0..<50 { try mkdir("f\(i)/g") }
        let gated = GatedOpen()
        let scanner = DiskScanner(options: .init(workers: 1), calls: gated.calls())
        let task = Task { try await scanner.scan(root: dir.path) }
        await gated.waitUntilReached()
        task.cancel()
        gated.gate.signal()

        await #expect(throws: CancellationError.self) { try await task.value }
        try await Task.sleep(for: .milliseconds(200))
        #expect(gated.opens.withLock { $0 } == 2)
    }

    /// So reads one after another (the window's reclaimable size) never walk two at once.
    @Test func aCancelledScanReturnsOnlyOnceItsWorkersStop() async throws {
        for i in 0..<50 { try mkdir("f\(i)/g") }
        let gated = GatedOpen()
        let scanner = DiskScanner(options: .init(workers: 1), calls: gated.calls())
        final class Returned: Sendable { let value = Mutex(false) }
        let returned = Returned()
        let task = Task {
            defer { returned.value.withLock { $0 = true } }
            return try await scanner.scan(root: dir.path)
        }
        await gated.waitUntilReached()
        task.cancel()
        try await Task.sleep(for: .milliseconds(200))
        #expect(!returned.value.withLock { $0 })  // Its worker is still in a call.
        gated.gate.signal()

        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(gated.opens.withLock { $0 } == 2)
    }

    @Test func noMaterializationPolicyMeansNoReads() async throws {
        try write("a/file")
        let opens = GatedOpen()  // Never gated: the scan opens nothing.
        let calls = DiskScanner.Calls(
            openDirectory: { path in
                opens.opens.withLock { $0 += 1 }
                return DiskScanner.Calls.live.openDirectory(path)
            },
            disableMaterialization: { false })
        await #expect(throws: DiskScanError.materializationNotOff) { try await scan(calls: calls) }
        #expect(opens.opens.withLock { $0 } == 0)
    }

    @Test func aCancelWinsOverAFailureThatCameAfterIt() async throws {
        try write("a/file")
        let gated = GatedOpen()
        // The worker's first call blocks until after the cancel, then fails.
        let calls = DiskScanner.Calls(
            openDirectory: DiskScanner.Calls.live.openDirectory,
            disableMaterialization: {
                gated.reached.signal()
                gated.gate.wait()
                return false
            })
        let scan = DiskScanner(options: .init(workers: 1), calls: calls).start(root: dir.path)
        await gated.waitUntilReached()
        scan.cancel()
        gated.gate.signal()

        var last: DiskScanEvent?
        for await event in scan.events { last = event }
        #expect(last == .cancelled)
    }

    @Test func progressComesBeforeTheResult() async throws {
        for i in 0..<20 { try write("d\(i)/file", size: 4_096) }
        let scan = DiskScanner(options: .init(workers: 2, progressInterval: .zero)).start(root: dir.path)
        var events: [DiskScanEvent] = []
        for await event in scan.events { events.append(event) }

        guard case .finished(let result) = events.last else {
            Issue.record("the scan didn't finish: \(String(describing: events.last))")
            return
        }
        let progress = events.dropLast().compactMap { event -> DiskScanProgress? in
            if case .progress(let progress) = event { progress } else { nil }
        }
        #expect(progress.count == events.count - 1)
        #expect(progress.last?.phase == .summarizing)
        #expect(progress.contains { $0.phase == .scanning && $0.currentFolder?.hasPrefix(real) == true })
        #expect(progress.last?.allocatedBytes == result.allocatedBytes)
        #expect(progress.last?.entries == 40)  // 20 folders and 20 files.
        for (earlier, later) in zip(progress, progress.dropFirst()) {
            #expect(earlier.entries <= later.entries && earlier.allocatedBytes <= later.allocatedBytes)
        }
    }

    @Test(arguments: [Duration.seconds(Int64.max) + .seconds(1), .seconds(-1), .milliseconds(-500)])
    func anyProgressIntervalIsTaken(interval: Duration) async throws {
        try write("a/file")
        let result = try await DiskScanner(options: .init(workers: 1, progressInterval: interval)).scan(root: dir.path)
        #expect(result.files == 1)
    }

    @Test func defaultWorkersFollowThePerformanceCores() {
        #expect((1...6).contains(DiskScanner.defaultWorkers))
        #expect(DiskScanner.Options(workers: 0).workers == 1)
        #expect(DiskScanner.Options(workers: 100).workers == 16)
        var options = DiskScanner.Options()
        options.workers = 0
        #expect(options.workers == 1)
        options.workers = -3
        #expect(options.workers == 1)
        options.workers = 64
        #expect(options.workers == 16)
    }

    // MARK: Decoding

    /// One packed entry with only a name: its length, the returned set, then the name reference and the name.
    private func packedEntry(nameOffset: Int32, nameLength: UInt32, name: String = "abc") -> [UInt8] {
        var returned = attribute_set_t()
        returned.commonattr = attrgroup_t(ATTR_CMN_NAME)
        var reference = attrreference_t(attr_dataoffset: nameOffset, attr_length: nameLength)
        var bytes: [UInt8] = []
        withUnsafeBytes(of: &returned) { bytes += $0 }
        withUnsafeBytes(of: &reference) { bytes += $0 }
        bytes += Array(name.utf8) + [0]
        var length = UInt32(4 + bytes.count)
        return withUnsafeBytes(of: &length) { Array($0) } + bytes
    }

    @Test func decoderReadsANameInsideTheEntry() {
        let bytes = packedEntry(nameOffset: Int32(MemoryLayout<attrreference_t>.size), nameLength: 4)
        bytes.withUnsafeBytes { buffer in
            var entry = WholeScanEntry()
            #expect(whole_scan_decode(buffer.baseAddress!, buffer.count, &entry))
            #expect(entry.name.map { String(cString: $0) } == "abc")  // Points into `bytes`.
            #expect(!entry.complete)  // No volume, type, flags or file id.
        }
    }

    @Test(arguments: [Int32.max, 1 << 20, 64, -8])
    func decoderRejectsANameOutsideTheEntry(offset: Int32) {
        let bytes = packedEntry(nameOffset: offset, nameLength: 4)
        var entry = WholeScanEntry()
        #expect(!bytes.withUnsafeBytes { whole_scan_decode($0.baseAddress!, $0.count, &entry) })
    }
}
