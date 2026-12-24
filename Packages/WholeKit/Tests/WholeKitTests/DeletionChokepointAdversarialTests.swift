import Darwin
import Foundation
import Testing

@testable import WholeKit

@Suite struct DeletionChokepointAdversarialTests {
    private func skipped(_ result: DeletionResult) -> Bool {
        if case .skipped = result.outcome { return true }
        return false
    }

    private func conflict(_ result: DeletionResult) -> Bool {
        if case .conflict = result.outcome { return true }
        return false
    }

    private func failed(_ result: DeletionResult) -> Bool {
        if case .failed = result.outcome { return true }
        return false
    }

    private struct TreeEntry: Equatable {
        let relativePath: String
        let mode: UInt16
        let inode: UInt64
        let size: Int64
        let modifiedSeconds: Int64
        let modifiedNanoseconds: Int64
        let payload: Data?
    }

    private func snapshotTree(_ root: String) throws -> [TreeEntry] {
        var entries: [TreeEntry] = []
        func walk(_ directory: String, prefix: String) throws {
            let names = try FileManager.default.contentsOfDirectory(atPath: directory).sorted()
            for name in names {
                let full = directory + "/" + name
                let rel = prefix.isEmpty ? name : prefix + "/" + name
                var info = stat()
                guard lstat(full, &info) == 0 else { throw POSIXError(.EIO) }
                let kind = info.st_mode & S_IFMT
                let payload: Data?
                if kind == S_IFREG {
                    payload = try Data(contentsOf: URL(fileURLWithPath: full))
                } else if kind == S_IFLNK {
                    payload = Data(try FileManager.default.destinationOfSymbolicLink(atPath: full).utf8)
                } else {
                    payload = nil
                }
                entries.append(
                    TreeEntry(
                        relativePath: rel, mode: info.st_mode, inode: info.st_ino, size: info.st_size,
                        modifiedSeconds: Int64(info.st_mtimespec.tv_sec),
                        modifiedNanoseconds: Int64(info.st_mtimespec.tv_nsec), payload: payload))
                if kind == S_IFDIR {
                    try walk(full, prefix: rel)
                }
            }
        }
        try walk(root, prefix: "")
        return entries
    }

    private func makeStagingDirs(_ fixture: DeletionFixture, mode: mode_t = 0o700) throws {
        try fixture.directory(fixture.staging + "/Objects")
        try fixture.directory(fixture.staging + "/Records")
        #expect(chmod(fixture.staging, mode) == 0)
        #expect(chmod(fixture.staging + "/Objects", mode) == 0)
        #expect(chmod(fixture.staging + "/Records", mode) == 0)
    }

    private func identityJSON(_ path: String) throws -> [String: Any] {
        var info = stat()
        guard lstat(path, &info) == 0 else { throw POSIXError(.ENOENT) }
        return [
            "device": Int(info.st_dev),
            "inode": info.st_ino,
            "seconds": Int64(info.st_mtimespec.tv_sec),
            "nanoseconds": Int64(info.st_mtimespec.tv_nsec),
            "mode": info.st_mode,
        ]
    }

    // MARK: - Path parsing & Never policy attacks

    @Test(arguments: [
        // Home equality & prefix tricks
        "HOME/", "HOME/.", "HOME//",
        "HOME2/Library/Caches/test/item", "HOME-evil/Library/Caches/test/item",
        "ROOT/HOME/Library/Caches/test/item",
        // Control characters: NUL, newline, CR, tab, DEL, VT, C1
        "HOME/Library/Caches/test/\u{0}bad",
        "HOME/Library/Caches/test/\nbad",
        "HOME/Library/Caches/test/\rbad",
        "HOME/Library/Caches/test/\tbad",
        "HOME/Library/Caches/test/\u{7F}bad",
        "HOME/Library/Caches/test/\u{0B}bad",
        "HOME/Library/Caches/test/\u{85}bad",
        // Double slashes and /./ targeting Never paths
        "HOME//Documents//secret",
        "HOME/./Documents/./secret",
        "HOME/Library//CloudStorage/drive/file",
        "HOME/Library/./Mobile Documents/./file",
        "HOME/Library/Caches/./",
        // Never-path ancestors in various cases
        "HOME/Library",
        "HOME/LIBRARY",
        "HOME/Library/Application Support",
        "HOME/LIBRARY/APPLICATION SUPPORT",
        "HOME/Library/Containers",
        "HOME/Library/Group Containers",
        "HOME/.config",
        "HOME/.CONFIG",
        "HOME/.local",
        "HOME/.local/share",
        // Never-path descendants in mixed case and NFD
        "HOME/LIBRARY/cloudstorage/item",
        "HOME/Library/Mobile Documents/com~apple~CloudDocs/item",
        "HOME/Library/Application Support/WHOLE/db.sqlite",
        "HOME/.TRASH/item",
        // Bundle names with odd case and trailing slash
        "HOME/Library/Caches/test/Tool.App/",
        "HOME/Library/Caches/test/Tool.aPp/Contents/MacOS/Tool",
        // All VM suffix variants (upper, mixed, nested)
        "HOME/Library/Caches/test/vm.pvm",
        "HOME/Library/Caches/test/vm.PVM/disk",
        "HOME/Library/Caches/test/vm.vmwarevm",
        "HOME/Library/Caches/test/vm.VMwareVM/disk",
        "HOME/Library/Caches/test/vm.utm",
        "HOME/Library/Caches/test/vm.UTM/disk",
        "HOME/Library/Caches/test/disk.vmdk",
        "HOME/Library/Caches/test/disk.VMDK",
        "HOME/Library/Caches/test/disk.vdi",
        "HOME/Library/Caches/test/disk.VDI",
        "HOME/Library/Caches/test/disk.qcow2",
        "HOME/Library/Caches/test/disk.QCOW2",
        "HOME/Library/Caches/test/disk.hdd",
        "HOME/Library/Caches/test/disk.HDD",
    ])
    func hostilePathVariantsAreSkipped(_ template: String) async throws {
        let fixture = try DeletionFixture()
        try fixture.file(fixture.itemPath)
        // Create sibling home2 directory to prove prefix trick does not touch it.
        let home2Item = fixture.root + "/home2/Library/Caches/test/item"
        try fixture.file(home2Item, "home2-keep")
        let expanded =
            template
            .replacingOccurrences(of: "HOME2", with: fixture.root + "/home2")
            .replacingOccurrences(of: "HOME-evil", with: fixture.root + "/home-evil")
            .replacingOccurrences(of: "ROOT/HOME", with: fixture.root + "/HOME")
            .replacingOccurrences(of: "HOME", with: fixture.home)
        let plan = fixture.withPath(try await fixture.plan(), expanded)
        let run = await DeletionChokepoint(testHome: fixture.home).run([plan])
        #expect(run.items.count == 1)
        #expect(run.items[0].path == expanded)
        #expect(skipped(run.items[0]))
        #expect(run.items[0].deletedBytes == 0)
        #expect(run.items[0].trashedBytes == 0)
        #expect(fixture.exists(fixture.itemPath))
        #expect(try fixture.text(home2Item) == "home2-keep")
        #expect(!fixture.exists(fixture.staging))
        try fixture.sentinelSurvives()
    }

    @Test func veryLongPathOverPathMax() async throws {
        let fixture = try DeletionFixture()
        // Build a path > PATH_MAX (1024) using valid 100-byte components via mkdirat/openat.
        let segment = String(repeating: "d", count: 100)
        var currentFD = open(fixture.home + "/Library/Caches/test", DeletionFS.directoryFlags)
        #expect(currentFD >= 0)
        var target = fixture.home + "/Library/Caches/test"
        var openedDirs: [Int32] = [currentFD]
        defer {
            for fd in openedDirs.reversed() { close(fd) }
        }
        for i in 0..<12 {
            let name = "\(segment)_\(i)"
            #expect(mkdirat(currentFD, name, 0o700) == 0)
            let nextFD = openat(currentFD, name, DeletionFS.directoryFlags)
            #expect(nextFD >= 0)
            openedDirs.append(nextFD)
            currentFD = nextFD
            target += "/" + name
        }
        let leafFD = openat(currentFD, "leaf", O_CREAT | O_WRONLY | O_EXCL, 0o600)
        #expect(leafFD >= 0)
        var leafInfo = stat()
        #expect(fstat(leafFD, &leafInfo) == 0)
        close(leafFD)
        target += "/leaf"
        #expect(target.utf8.count > Int(PATH_MAX))

        let plan = DeletionItem(
            path: target, device: leafInfo.st_dev, inode: leafInfo.st_ino,
            modifiedSeconds: Int64(leafInfo.st_mtimespec.tv_sec),
            modifiedNanoseconds: Int64(leafInfo.st_mtimespec.tv_nsec),
            kind: .file, regenerates: false, estimatedBytes: 123, disposal: .permanently)
        let run = await DeletionChokepoint(testHome: fixture.home).run([plan])
        #expect(run.items.count == 1)
        // Descriptor-relative placement validation also works beyond PATH_MAX.
        #expect(run.items[0].outcome == .deleted)
        var check = stat()
        #expect(fstatat(currentFD, "leaf", &check, AT_SYMLINK_NOFOLLOW) == -1)
        #expect(errno == ENOENT)
        // Clean up the deep directories bottom-up so fixture.deinit doesn't hit PATH_MAX.
        for i in stride(from: 11, through: 0, by: -1) {
            let parentFD = openedDirs[i]
            _ = unlinkat(parentFD, "\(segment)_\(i)", AT_REMOVEDIR)
        }
        try fixture.sentinelSurvives()
    }

    @Test func oversizedSinglePathComponentFailsCleanly() async throws {
        let fixture = try DeletionFixture()
        try fixture.file(fixture.itemPath)
        let tooLong = fixture.home + "/Library/Caches/test/" + String(repeating: "x", count: 300)
        let plan = fixture.withPath(try await fixture.plan(), tooLong)
        let run = await DeletionChokepoint(testHome: fixture.home).run([plan])
        #expect(run.items.count == 1)
        #expect(failed(run.items[0]))
        #expect(fixture.exists(fixture.itemPath))
        try fixture.sentinelSurvives()
    }

    @Test func pathWithDoubleSlashesAndDotSegmentsIsRejected() async throws {
        let fixture = try DeletionFixture()
        try fixture.file(fixture.itemPath)
        let messyPath = fixture.home + "//Library/./Caches//test/./item"
        let plan = fixture.withPath(try await fixture.plan(), messyPath)
        let run = await DeletionChokepoint(testHome: fixture.home).run([plan])
        #expect(run.items.count == 1)
        #expect(run.items[0].path == messyPath)
        #expect(skipped(run.items[0]))
        #expect(fixture.exists(fixture.itemPath))
        try fixture.sentinelSurvives()
    }

    // MARK: - Special file kinds & directory contents

    @Test(arguments: [false, true]) func hardLinkDeletesOnlyPlannedLink(_ trash: Bool) async throws {
        let fixture = try DeletionFixture()
        let otherLink = fixture.outside + "/hardlinked"
        try fixture.file(otherLink, "shared-data")
        #expect(link(otherLink, fixture.itemPath) == 0)
        let plan = try await fixture.plan(trash: trash)
        let run = await DeletionChokepoint(testHome: fixture.home).run([plan])
        #expect(run.items[0].outcome == (trash ? .trashed : .deleted))
        #expect(!fixture.exists(fixture.itemPath))
        #expect(try fixture.text(otherLink) == "shared-data")
        try fixture.sentinelSurvives()
    }

    @Test(arguments: [false, true]) func fifoItemAndFifoInsideDirectoryAreSkipped(_ trash: Bool) async throws {
        let fixture = try DeletionFixture()
        let fifoPath = fixture.home + "/Library/Caches/test/my.fifo"
        #expect(mkfifo(fifoPath, 0o600) == 0)
        var info = stat()
        #expect(lstat(fifoPath, &info) == 0)
        let fifoAsFile = DeletionItem(
            path: fifoPath, device: info.st_dev, inode: info.st_ino,
            modifiedSeconds: Int64(info.st_mtimespec.tv_sec), modifiedNanoseconds: Int64(info.st_mtimespec.tv_nsec),
            kind: .file, regenerates: false, estimatedBytes: 10, disposal: trash ? .trash : .permanently)
        let fifoAsDir = DeletionItem(
            path: fifoPath, device: info.st_dev, inode: info.st_ino,
            modifiedSeconds: Int64(info.st_mtimespec.tv_sec), modifiedNanoseconds: Int64(info.st_mtimespec.tv_nsec),
            kind: .directory, regenerates: true, estimatedBytes: 10, disposal: trash ? .trash : .permanently)

        let dirWithFifo = fixture.home + "/Library/Caches/test/dir-fifo"
        try fixture.directory(dirWithFifo)
        try fixture.file(dirWithFifo + "/normal", "keep")
        #expect(mkfifo(dirWithFifo + "/child.fifo", 0o600) == 0)
        let dirPlan = try await fixture.plan(dirWithFifo, regenerates: true, trash: trash)

        let run = await DeletionChokepoint(testHome: fixture.home).run([fifoAsFile, fifoAsDir, dirPlan])
        #expect(run.items.count == 3)
        #expect(run.items.allSatisfy { skipped($0) })
        #expect(fixture.exists(fifoPath))
        #expect(fixture.exists(dirWithFifo + "/normal"))
        #expect(fixture.exists(dirWithFifo + "/child.fifo"))
        try fixture.sentinelSurvives()
    }

    @Test(arguments: [false, true]) func unixSocketItemAndSocketInsideDirectoryAreSkipped(_ trash: Bool) async throws {
        let fixture = try DeletionFixture()
        func makeSocket(at path: String) throws -> Int32 {
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { throw POSIXError(.EIO) }
            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            let bytes = Array(path.utf8CString)
            guard bytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else {
                close(fd)
                throw POSIXError(.ENAMETOOLONG)
            }
            withUnsafeMutableBytes(of: &addr.sun_path) { dest in
                bytes.withUnsafeBytes { src in dest.copyMemory(from: src) }
            }
            let bound = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            guard bound == 0 else {
                let err = errno
                close(fd)
                throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO)
            }
            return fd
        }

        // Socket paths have a ~104-byte limit on macOS; use short names under the temp home.
        let sockDir = fixture.home + "/s"
        try fixture.directory(sockDir)
        let sockPath = sockDir + "/a"
        let fd1 = try makeSocket(at: sockPath)
        defer { close(fd1) }

        var info = stat()
        #expect(lstat(sockPath, &info) == 0)
        let sockItem = DeletionItem(
            path: sockPath, device: info.st_dev, inode: info.st_ino,
            modifiedSeconds: Int64(info.st_mtimespec.tv_sec), modifiedNanoseconds: Int64(info.st_mtimespec.tv_nsec),
            kind: .file, regenerates: false, estimatedBytes: 10, disposal: trash ? .trash : .permanently)

        let dirPlan = try await fixture.plan(sockDir, regenerates: true, trash: trash)
        let run = await DeletionChokepoint(testHome: fixture.home).run([sockItem, dirPlan])
        #expect(run.items.count == 2)
        #expect(run.items.allSatisfy { skipped($0) })
        #expect(lstat(sockPath, &info) == 0)
        try fixture.sentinelSurvives()
    }

    @Test func symlinkToSentinelAsItemIsSkipped() async throws {
        let fixture = try DeletionFixture()
        try fixture.fm.createSymbolicLink(atPath: fixture.itemPath, withDestinationPath: fixture.sentinel)
        let plan = try await fixture.plan()
        let run = await DeletionChokepoint(testHome: fixture.home).run([plan])
        #expect(skipped(run.items[0]))
        #expect(try fixture.fm.destinationOfSymbolicLink(atPath: fixture.itemPath) == fixture.sentinel)
        try fixture.sentinelSurvives()
    }

    @Test(arguments: [false, true], [false, true])
    func directoryContainingSymlinkToSentinelNeverFollows(_ regenerates: Bool, _ trash: Bool) async throws {
        let fixture = try DeletionFixture()
        try fixture.file(fixture.itemPath + "/regular", "cache")
        try fixture.fm.createSymbolicLink(
            atPath: fixture.itemPath + "/to-sentinel", withDestinationPath: fixture.sentinel)
        try fixture.fm.createSymbolicLink(
            atPath: fixture.itemPath + "/to-outside", withDestinationPath: fixture.outside)
        let plan = try await fixture.plan(regenerates: regenerates, trash: trash)
        let run = await DeletionChokepoint(testHome: fixture.home).run([plan])
        #expect(run.items[0].outcome == (trash ? .trashed : .deleted))
        #expect(!fixture.exists(fixture.itemPath))
        try fixture.sentinelSurvives()
    }

    @Test(arguments: [false, true]) func deepNestingDisposesCleanly(_ trash: Bool) async throws {
        let fixture = try DeletionFixture()
        var current = fixture.itemPath
        for i in 0..<40 {
            current += "/n\(i)"
        }
        try fixture.file(current + "/leaf", "deep")
        let plan = try await fixture.plan(regenerates: false, trash: trash)
        let run = await DeletionChokepoint(testHome: fixture.home).run([plan])
        #expect(run.items[0].outcome == (trash ? .trashed : .deleted))
        #expect(!fixture.exists(fixture.itemPath))
        try fixture.sentinelSurvives()
    }

    @Test func invalidUTF8FilenameProbeOnAPFS() throws {
        let fixture = try DeletionFixture()
        let dir = fixture.itemPath
        try fixture.directory(dir)
        // Raw invalid UTF-8 byte sequence 0xFF 0xFE
        var rawPath = Array((dir + "/").utf8).map { CChar(bitPattern: $0) }
        rawPath.append(CChar(bitPattern: 0xFF))
        rawPath.append(CChar(bitPattern: 0xFE))
        rawPath.append(0)
        let fd = open(rawPath, O_CREAT | O_WRONLY | O_EXCL, 0o600)
        if fd >= 0 {
            close(fd)
            // If the filesystem actually allowed invalid UTF-8, verify chokepoint rejects it.
            // (On APFS macOS, open fails with EILSEQ.)
            let dirFD = open(dir, DeletionFS.directoryFlags)
            #expect(dirFD >= 0)
            defer { close(dirFD) }
            #expect(throws: (any Error).self) {
                _ = try DeletionFS.names(dirFD)
            }
        } else {
            #expect(errno == EILSEQ)
        }
    }

    // MARK: - Permission & flag oddities inside directory items

    @Test(arguments: [false, true]) func unreadableSubdirectoryMode000FailsCleanly(_ trash: Bool) async throws {
        let fixture = try DeletionFixture()
        let locked = fixture.itemPath + "/locked"
        try fixture.file(locked + "/secret", "cant-read")
        try fixture.file(fixture.itemPath + "/sibling", "sibling")
        let plan = try await fixture.plan(regenerates: true, trash: trash)
        #expect(chmod(locked, 0o000) == 0)
        defer { _ = chmod(locked, 0o700) }
        let run = await DeletionChokepoint(testHome: fixture.home).run([plan])
        #expect(failed(run.items[0]))
        #expect(run.items[0].deletedBytes == 0)
        #expect(run.items[0].trashedBytes == 0)
        #expect(fixture.exists(fixture.itemPath + "/sibling"))
        #expect(!fixture.exists(fixture.staging))
        try fixture.sentinelSurvives()
    }

    @Test func unwritableSubdirectoryMode0500SkipsBeforeStaging() async throws {
        let fixture = try DeletionFixture()
        let roDir = fixture.itemPath + "/readonly"
        try fixture.file(roDir + "/stuck", "cant-unlink")
        for i in 0..<8 {
            try fixture.file(fixture.itemPath + "/removable-\(i)", "ok")
        }
        let plan = try await fixture.plan(regenerates: true, trash: false)
        #expect(chmod(roDir, 0o500) == 0)
        defer { _ = chmod(roDir, 0o700) }

        let run = await DeletionChokepoint(testHome: fixture.home).run([plan])
        #expect(run.items[0].deletedBytes == 0)
        #expect(fixture.exists(fixture.itemPath))
        #expect(fixture.exists(roDir + "/stuck"))
        #expect(skipped(run.items[0]))
        for i in 0..<8 { #expect(fixture.exists(fixture.itemPath + "/removable-\(i)")) }
        #expect(!fixture.exists(fixture.staging + "/Objects"))
        try fixture.sentinelSurvives()
    }

    @Test func immutableFlagOnFileAndInsideDirectory() async throws {
        let fixture = try DeletionFixture()
        // Case 1: immutable file as the item itself.
        let immFile = fixture.home + "/Library/Caches/test/imm"
        try fixture.file(immFile, "locked-file")
        let filePlan = try await fixture.plan(immFile)
        #expect(chflags(immFile, UInt32(UF_IMMUTABLE)) == 0)
        defer { _ = chflags(immFile, 0) }

        // Case 2: immutable file inside a directory item with removable siblings.
        let immDir = fixture.home + "/Library/Caches/test/imm-dir"
        let immChild = immDir + "/locked-child"
        try fixture.file(immChild, "locked-child")
        for i in 0..<8 {
            try fixture.file(immDir + "/ok-\(i)", "ok")
        }
        let dirPlan = try await fixture.plan(immDir, regenerates: true)
        #expect(chflags(immChild, UInt32(UF_IMMUTABLE)) == 0)
        defer { _ = chflags(immChild, 0) }

        let run = await DeletionChokepoint(testHome: fixture.home).run([filePlan, dirPlan])
        #expect(skipped(run.items[0]))
        #expect(try fixture.text(immFile) == "locked-file")

        #expect(run.items[1].deletedBytes == 0)
        #expect(fixture.exists(immChild))
        #expect(try fixture.text(immChild) == "locked-child")
        #expect(skipped(run.items[1]))
        for i in 0..<8 { #expect(fixture.exists(immDir + "/ok-\(i)")) }
        #expect(!fixture.exists(fixture.staging + "/Objects"))
        try fixture.sentinelSurvives()
    }

    // MARK: - Trash disposal edge cases

    @Test func trashRepeatedNameCollisions() async throws {
        let fixture = try DeletionFixture()
        let trash = fixture.home + "/.Trash"
        try fixture.file(trash + "/dup.txt", "preexisting")
        let worker = DeletionChokepoint(testHome: fixture.home)
        for i in 0..<10 {
            let path = fixture.home + "/Library/Caches/test/dup.txt"
            try fixture.file(path, "payload-\(i)")
            let plan = try await fixture.plan(path, trash: true)
            let run = await worker.run([plan])
            #expect(run.items[0].outcome == .trashed)
            #expect(!fixture.exists(path))
        }
        let trashNames = try fixture.children(trash)
        #expect(trashNames.count == 11)
        #expect(try fixture.text(trash + "/dup.txt") == "preexisting")
        let contents = Set(try trashNames.map { try fixture.text(trash + "/" + $0) })
        #expect(contents.contains("preexisting"))
        for i in 0..<10 {
            #expect(contents.contains("payload-\(i)"))
        }
        try fixture.sentinelSurvives()
    }

    @Test(arguments: [
        "readme",
        ".env",
        ".env.local",
        "archive.tar.gz",
        String(repeating: "z", count: 255),
    ])
    func trashCollisionNameVariants(_ name: String) async throws {
        let fixture = try DeletionFixture()
        let path = fixture.home + "/Library/Caches/test/" + name
        let trash = fixture.home + "/.Trash"
        try fixture.file(path, "new")
        try fixture.file(trash + "/" + name, "occupant")
        let plan = try await fixture.plan(path, trash: true)
        let run = await DeletionChokepoint(testHome: fixture.home).run([plan])
        #expect(run.items[0].outcome == .trashed)
        #expect(try fixture.text(trash + "/" + name) == "occupant")
        let names = try fixture.children(trash)
        #expect(names.count == 2)
        let alternate = try #require(names.first { $0 != name })
        #expect(alternate.utf8.count <= 255)
        #expect(try fixture.text(trash + "/" + alternate) == "new")
        try fixture.sentinelSurvives()
    }

    @Test func trashDirectoryCollisionPreservesExistingTrashDirectory() async throws {
        let fixture = try DeletionFixture()
        let trashDir = fixture.home + "/.Trash/item"
        try fixture.file(trashDir + "/old", "existing-trash")
        try fixture.file(fixture.itemPath + "/new", "newly-trashed")
        let plan = try await fixture.plan(regenerates: false, trash: true)
        let run = await DeletionChokepoint(testHome: fixture.home).run([plan])
        #expect(run.items[0].outcome == .trashed)
        #expect(!fixture.exists(fixture.itemPath))
        #expect(try fixture.text(trashDir + "/old") == "existing-trash")
        let names = try fixture.children(fixture.home + "/.Trash")
        #expect(names.count == 2)
        let alternate = try #require(names.first { $0 != "item" })
        #expect(try fixture.text(fixture.home + "/.Trash/" + alternate + "/new") == "newly-trashed")
        try fixture.sentinelSurvives()
    }

    @Test func missingTrashRollsBackItem() async throws {
        let fixture = try DeletionFixture()
        try fixture.file(fixture.itemPath, "safe")
        let plan = try await fixture.plan(trash: true)
        let hooks = DeletionWorker.Hooks(
            afterStaging: { try fixture.fm.removeItem(atPath: fixture.home + "/.Trash") })
        let run = await DeletionChokepoint(testHome: fixture.home, hooks: hooks).run([plan])
        #expect(failed(run.items[0]))
        #expect(run.items[0].trashedBytes == 0)
        #expect(try fixture.text(fixture.itemPath) == "safe")
        #expect(try fixture.children(fixture.staging + "/Objects").isEmpty)
        #expect(try fixture.children(fixture.staging + "/Records").isEmpty)
        // Already gone, it's found before anything moves.
        let again = await DeletionChokepoint(testHome: fixture.home).run([plan])
        #expect(again.items[0].outcome == .skipped("trashUnavailable"))
        try fixture.sentinelSurvives()
    }

    @Test func symlinkedTrashIsNeverFollowed() async throws {
        let fixture = try DeletionFixture()
        let trash = fixture.home + "/.Trash"
        try fixture.fm.removeItem(atPath: trash)
        try fixture.fm.createSymbolicLink(atPath: trash, withDestinationPath: fixture.outside)
        try fixture.file(fixture.itemPath, "safe")
        let plan = try await fixture.plan(trash: true)
        let run = await DeletionChokepoint(testHome: fixture.home).run([plan])
        #expect(skipped(run.items[0]))
        #expect(run.items[0].trashedBytes == 0)
        #expect(try fixture.text(fixture.itemPath) == "safe")
        #expect(!fixture.exists(fixture.outside + "/item"))
        #expect(!fixture.exists(fixture.staging))
        try fixture.sentinelSurvives()
    }

    // MARK: - Staging & Recovery attacks

    @Test func preexistingStagingSymlinkIsRejected() async throws {
        let fixture = try DeletionFixture()
        try fixture.fm.createSymbolicLink(atPath: fixture.staging, withDestinationPath: fixture.outside)
        try fixture.file(fixture.itemPath, "safe")
        let plan = try await fixture.plan()
        let worker = DeletionChokepoint(testHome: fixture.home)
        let run = await worker.run([plan])
        #expect(failed(run.items[0]) || skipped(run.items[0]))
        #expect(try fixture.text(fixture.itemPath) == "safe")
        #expect(!fixture.exists(fixture.outside + "/Objects"))
        #expect(!fixture.exists(fixture.outside + "/Records"))
        let recovered = await worker.recover().items
        #expect(recovered.count == 1)
        #expect(conflict(recovered[0]))
        try fixture.sentinelSurvives()
    }

    @Test(arguments: ["root", "objects", "records"])
    func preexistingStagingWrongModeIsRejected(_ which: String) async throws {
        let fixture = try DeletionFixture()
        try makeStagingDirs(fixture, mode: 0o700)
        let badDir: String =
            switch which {
            case "root": fixture.staging
            case "objects": fixture.staging + "/Objects"
            default: fixture.staging + "/Records"
            }
        #expect(chmod(badDir, 0o755) == 0)
        try fixture.file(fixture.itemPath, "safe")
        let plan = try await fixture.plan()
        let worker = DeletionChokepoint(testHome: fixture.home)
        let run = await worker.run([plan])
        #expect(skipped(run.items[0]))
        #expect(try fixture.text(fixture.itemPath) == "safe")
        let recovered = await worker.recover().items
        #expect(recovered.count == 1)
        #expect(conflict(recovered[0]))
        try fixture.sentinelSurvives()
    }

    @Test func plantedStagingObjectsAndMalformedRecords() async throws {
        let fixture = try DeletionFixture()
        try makeStagingDirs(fixture)

        // 1. Unrecorded object in Objects/
        let orphanToken = UUID().uuidString
        try fixture.file(fixture.staging + "/Objects/" + orphanToken, "orphan-data")

        // 2. Non-UUID record name in Records/
        try fixture.file(fixture.staging + "/Records/not-a-uuid", "{}")

        // 3. Oversized record (> 65536 bytes) with valid UUID name
        let oversizedToken = UUID().uuidString
        try fixture.file(fixture.staging + "/Records/" + oversizedToken, String(repeating: "A", count: 70_000))

        // 4. Non-JSON garbage with valid UUID name
        let garbageToken = UUID().uuidString
        try fixture.file(fixture.staging + "/Records/" + garbageToken, "not json at all")

        // 5. Symlink inside Records/ with valid UUID name
        let symlinkToken = UUID().uuidString
        try fixture.fm.createSymbolicLink(
            atPath: fixture.staging + "/Records/" + symlinkToken, withDestinationPath: fixture.sentinel)

        // 6. Directory inside Records/ with valid UUID name
        let dirToken = UUID().uuidString
        try fixture.directory(fixture.staging + "/Records/" + dirToken)

        let outcomes = await DeletionChokepoint(testHome: fixture.home).recover().items
        #expect(outcomes.count == 6)
        #expect(outcomes.allSatisfy { conflict($0) })
        // Nothing planted is deleted or moved; sentinel untouched.
        #expect(try fixture.text(fixture.staging + "/Objects/" + orphanToken) == "orphan-data")
        try fixture.sentinelSurvives()
    }

    @Test(arguments: ["outside", "never"])
    func plantedRecordPointingToForbiddenPathNeverMovesObjectThere(_ targetKind: String) async throws {
        let fixture = try DeletionFixture()
        try makeStagingDirs(fixture)
        let token = UUID().uuidString
        let stagedPath = fixture.staging + "/Objects/" + token
        try fixture.file(stagedPath, "staged-payload")

        let targetParent: String
        let targetPath: String
        if targetKind == "outside" {
            targetParent = fixture.outside
            targetPath = fixture.outside + "/pwned"
        } else {
            targetParent = fixture.home + "/Documents"
            try fixture.directory(targetParent)
            targetPath = targetParent + "/pwned"
        }

        let recordDict: [String: Any] = [
            "token": token,
            "path": targetPath,
            "object": try identityJSON(stagedPath),
            "parent": try identityJSON(targetParent),
            "conflict": false,
        ]
        let data = try JSONSerialization.data(withJSONObject: recordDict)
        try data.write(to: URL(fileURLWithPath: fixture.staging + "/Records/" + token))

        let outcomes = await DeletionChokepoint(testHome: fixture.home).recover().items
        #expect(outcomes.count == 1)
        #expect(outcomes[0].path == targetPath)
        #expect(conflict(outcomes[0]))
        #expect(!fixture.exists(targetPath))
        #expect(try fixture.text(stagedPath) == "staged-payload")
        try fixture.sentinelSurvives()
    }

    @Test func recordTokenMismatchWithFilenameIsRejected() async throws {
        let fixture = try DeletionFixture()
        try makeStagingDirs(fixture)
        let fileToken = UUID().uuidString
        let differentToken = UUID().uuidString
        let stagedPath = fixture.staging + "/Objects/" + fileToken
        try fixture.file(stagedPath, "staged-payload")
        let parent = (fixture.itemPath as NSString).deletingLastPathComponent
        let recordDict: [String: Any] = [
            "token": differentToken,
            "path": fixture.itemPath,
            "object": try identityJSON(stagedPath),
            "parent": try identityJSON(parent),
            "conflict": false,
        ]
        let data = try JSONSerialization.data(withJSONObject: recordDict)
        try data.write(to: URL(fileURLWithPath: fixture.staging + "/Records/" + fileToken))

        let outcomes = await DeletionChokepoint(testHome: fixture.home).recover().items
        #expect(outcomes.count == 2)
        #expect(outcomes.allSatisfy { conflict($0) })
        #expect(!fixture.exists(fixture.itemPath))
        #expect(try fixture.text(stagedPath) == "staged-payload")
        try fixture.sentinelSurvives()
    }

    // MARK: - Recovery idempotence & interleaving

    @Test func recoverTwiceIsIdempotentAndInterleavesWithRun() async throws {
        let fixture = try DeletionFixture()
        let firstPath = fixture.home + "/Library/Caches/test/first"
        let secondPath = fixture.home + "/Library/Caches/test/second"
        let thirdPath = fixture.home + "/Library/Caches/test/third"
        try fixture.file(firstPath, "one")
        try fixture.file(secondPath, "two")
        try fixture.file(thirdPath, "three")

        let firstPlan = try await fixture.plan(firstPath)
        let secondPlan = try await fixture.plan(secondPath)
        let thirdPlan = try await fixture.plan(thirdPath)

        // Crash first item after staging.
        let crashHooks = DeletionWorker.Hooks(afterStaging: { throw DeletionFailure.interrupted })
        let crashed = await DeletionChokepoint(testHome: fixture.home, hooks: crashHooks).run([firstPlan])
        #expect(conflict(crashed.items[0]))

        let worker = DeletionChokepoint(testHome: fixture.home)
        // Run second item while first is still staged.
        let run2 = await worker.run([secondPlan])
        #expect(run2.items[0].outcome == .deleted)
        #expect(!fixture.exists(secondPath))

        // First recover restores first item only.
        let rec1 = await worker.recover().items
        #expect(rec1.count == 1)
        #expect(rec1[0].path == firstPath)
        #expect(skipped(rec1[0]))
        #expect(try fixture.text(firstPath) == "one")

        // Second recover is a no-op.
        let rec2 = await worker.recover().items
        #expect(rec2.isEmpty)

        // Third item runs cleanly afterwards.
        let run3 = await worker.run([thirdPlan])
        #expect(run3.items[0].outcome == .deleted)
        #expect(!fixture.exists(thirdPath))
        #expect(try fixture.text(firstPath) == "one")
        try fixture.sentinelSurvives()
    }

    @Test func recoverTwiceAfterOccupiedConflictPreservesFiles() async throws {
        let fixture = try DeletionFixture()
        try fixture.file(fixture.itemPath, "original")
        let plan = try await fixture.plan()
        let parent = (fixture.itemPath as NSString).deletingLastPathComponent
        let hooks = DeletionWorker.Hooks(afterStaging: {
            try fixture.file(fixture.itemPath, "occupant")
            throw DeletionFailure.interrupted
        })
        let crashed = await DeletionChokepoint(testHome: fixture.home, hooks: hooks).run([plan])
        #expect(conflict(crashed.items[0]))

        let worker = DeletionChokepoint(testHome: fixture.home)
        let first = await worker.recover().items
        #expect(first.count == 1)
        #expect(conflict(first[0]))
        let restored = try #require(fixture.children(parent).first { $0.contains("(restored by Whole)") })
        #expect(try fixture.text(fixture.itemPath) == "occupant")
        #expect(try fixture.text(parent + "/" + restored) == "original")

        // Calling recover() again must not disturb either the occupant or the restored-beside file.
        let second = await worker.recover().items
        #expect(second.count == 1)
        #expect(conflict(second[0]))
        #expect(try fixture.text(fixture.itemPath) == "occupant")
        #expect(try fixture.text(parent + "/" + restored) == "original")
        try fixture.sentinelSurvives()
    }

    @Test func nonRegeneratingDirectoryWithDeletedChildIsSkipped() async throws {
        let fixture = try DeletionFixture()
        try fixture.file(fixture.itemPath + "/a", "a")
        try fixture.file(fixture.itemPath + "/b", "b")
        let plan = try await fixture.plan(regenerates: false)
        try fixture.fm.removeItem(atPath: fixture.itemPath + "/b")
        let run = await DeletionChokepoint(testHome: fixture.home).run([plan])
        #expect(skipped(run.items[0]))
        #expect(fixture.exists(fixture.itemPath + "/a"))
        try fixture.sentinelSurvives()
    }

    @Test func symlinkedHomeIsRejected() async throws {
        let fixture = try DeletionFixture()
        let linkHome = fixture.root + "/home-link"
        try fixture.fm.createSymbolicLink(atPath: linkHome, withDestinationPath: fixture.home)
        try fixture.file(fixture.itemPath, "safe")
        let plan = fixture.withPath(try await fixture.plan(), linkHome + "/Library/Caches/test/item")
        let run = await DeletionChokepoint(testHome: linkHome).run([plan])
        #expect(run.items.count == 1)
        #expect(failed(run.items[0]))
        #expect(run.freeSpaceChange == nil)
        #expect(try fixture.text(fixture.itemPath) == "safe")
        try fixture.sentinelSurvives()
    }

    // MARK: - Dry run immutability

    @Test func dryRunNeverMutatesTempTree() async throws {
        let fixture = try DeletionFixture()
        let file1 = fixture.home + "/Library/Caches/test/file1"
        let file2 = fixture.home + "/Library/Caches/test/file2"
        let dir1 = fixture.home + "/Library/Caches/test/dir1"
        try fixture.file(file1, "a")
        try fixture.file(file2, "b")
        try fixture.file(dir1 + "/nested/c", "c")

        let plans = [
            try await fixture.plan(file1, trash: false),
            try await fixture.plan(file2, trash: true),
            try await fixture.plan(dir1, regenerates: false, trash: false),
            try await fixture.plan(dir1, regenerates: true, trash: true),
        ]
        let before = try snapshotTree(fixture.root)

        let worker = DeletionChokepoint(testHome: fixture.home, live: false)
        let run = await worker.run(plans)
        #expect(run.items.count == plans.count)
        for (index, result) in run.items.enumerated() {
            #expect(result.path == plans[index].path)
            #expect(result.outcome == .skipped("dry run"))
            #expect(result.deletedBytes == 0)
            #expect(result.trashedBytes == 0)
        }
        #expect(await worker.recover().items.isEmpty)
        #expect(!fixture.exists(fixture.staging))
        #expect(try snapshotTree(fixture.root) == before)
    }

    // MARK: - Result count, ordering & byte accounting

    @Test func mixedBatchResultCountPathsAndByteAccounting() async throws {
        let fixture = try DeletionFixture()
        let delPath = fixture.home + "/Library/Caches/test/del"
        let trashPath = fixture.home + "/Library/Caches/test/trash"
        let neverPath = fixture.home + "/Documents/keep"
        let missingPath = fixture.home + "/Library/Caches/test/missing"
        try fixture.file(delPath, "del")
        try fixture.file(trashPath, "trash")
        try fixture.file(neverPath, "keep")
        try fixture.file(missingPath, "gone")

        let delPlan = try await fixture.plan(delPath, trash: false)
        let trashPlan = try await fixture.plan(trashPath, trash: true)
        let neverPlan = try await fixture.plan(neverPath, trash: false)
        let missingPlan = try await fixture.plan(missingPath, trash: false)
        try fixture.fm.removeItem(atPath: missingPath)

        // Include duplicate delPlan at the end to verify second attempt is not double-counted.
        let input = [delPlan, trashPlan, neverPlan, missingPlan, delPlan]
        let worker = DeletionChokepoint(testHome: fixture.home)

        let emptyRun = await worker.run([])
        #expect(emptyRun.items.isEmpty)
        #expect(emptyRun.freeSpaceChange != nil)

        let run = await worker.run(input)
        #expect(run.items.count == input.count)
        for (i, item) in input.enumerated() {
            #expect(run.items[i].path == item.path)
        }
        #expect(run.items[0].outcome == .deleted)
        #expect(run.items[0].deletedBytes == 123)
        #expect(run.items[0].trashedBytes == 0)

        #expect(run.items[1].outcome == .trashed)
        #expect(run.items[1].deletedBytes == 0)
        #expect(run.items[1].trashedBytes == 123)

        #expect(skipped(run.items[2]))
        #expect(run.items[2].deletedBytes == 0)
        #expect(run.items[2].trashedBytes == 0)

        #expect(run.items[3].outcome == .skipped("item missing"))
        #expect(run.items[3].deletedBytes == 0)
        #expect(run.items[3].trashedBytes == 0)

        #expect(run.items[4].outcome == .skipped("item missing"))
        #expect(run.items[4].deletedBytes == 0)
        #expect(run.items[4].trashedBytes == 0)
        try fixture.sentinelSurvives()
    }
}

extension DeletionChokepointAdversarialTests {
    @Test func plantedRecordTokenCollidingWithDifferentObjectIdentityIsRejected() async throws {
        let fixture = try DeletionFixture()
        try makeStagingDirs(fixture)
        let token = UUID().uuidString
        let staged = fixture.staging + "/Objects/" + token
        let decoy = fixture.outside + "/decoy"
        try fixture.file(staged, "staged-payload")
        try fixture.file(decoy, "different-object")
        let record: [String: Any] = [
            "token": token, "path": fixture.itemPath, "object": try identityJSON(decoy),
            "parent": try identityJSON((fixture.itemPath as NSString).deletingLastPathComponent), "conflict": false,
        ]
        let data = try JSONSerialization.data(withJSONObject: record)
        try data.write(to: URL(fileURLWithPath: fixture.staging + "/Records/" + token))
        let outcomes = await DeletionChokepoint(testHome: fixture.home).recover().items
        #expect(outcomes.count == 1)
        #expect(conflict(outcomes[0]))
        #expect(!fixture.exists(fixture.itemPath))
        #expect(try fixture.text(staged) == "staged-payload")
        #expect(try fixture.text(decoy) == "different-object")
        #expect(fixture.exists(fixture.staging + "/Records/" + token))
        try fixture.sentinelSurvives()
    }

    @Test func trashCollisionWithVeryLongExtension() async throws {
        try await longExtensionCollision(trash: true)
    }

    @Test func restoreCollisionWithVeryLongExtension() async throws {
        try await longExtensionCollision(trash: false)
    }

    private func longExtensionCollision(trash: Bool) async throws {
        let fixture = try DeletionFixture()
        let name = "a." + String(repeating: "x", count: 253)
        let parent = (fixture.itemPath as NSString).deletingLastPathComponent
        let path = parent + "/" + name
        let destination = trash ? fixture.home + "/.Trash" : parent
        try fixture.file(path)
        let plan = try await fixture.plan(path, trash: trash)
        let hooks: DeletionWorker.Hooks
        if trash {
            try fixture.file(destination + "/" + name, "occupant")
            hooks = .init()
        } else {
            hooks = .init(afterStaging: {
                try fixture.file(path, "occupant")
                throw DeletionFailure.skip("rollback")
            })
        }
        let run = await DeletionChokepoint(testHome: fixture.home, hooks: hooks).run([plan])
        if trash { #expect(run.items[0].outcome == .trashed) } else { #expect(conflict(run.items[0])) }
        #expect(try fixture.text(destination + "/" + name) == "occupant")
        let alternate = try #require(fixture.children(destination).first { $0 != name })
        #expect(alternate.utf8.count <= 255)
        #expect(try fixture.text(destination + "/" + alternate) == "original")
        #expect(try fixture.children(fixture.staging + "/Objects").isEmpty)
        try fixture.sentinelSurvives()
    }

    @Test func trashOnDifferentInjectedDeviceIsSkipped() async throws {
        let fixture = try DeletionFixture()
        try fixture.file(fixture.itemPath)
        let plan = try await fixture.plan(trash: true)
        let hooks = DeletionWorker.Hooks(device: { path, device in path.contains(".Trash") ? device &+ 1 : device })
        let run = await DeletionChokepoint(testHome: fixture.home, hooks: hooks).run([plan])
        #expect(skipped(run.items[0]))
        #expect(try fixture.text(fixture.itemPath) == "original")
        #expect(try fixture.children(fixture.home + "/.Trash").isEmpty)
        #expect(!fixture.exists(fixture.staging))
        try fixture.sentinelSurvives()
    }

    @Test func recoverWithNoStagingDirectoryDoesNotErrorOrMutate() async throws {
        let fixture = try DeletionFixture()
        let before = try snapshotTree(fixture.root)
        let outcomes = await DeletionChokepoint(testHome: fixture.home).recover().items
        #expect(outcomes.isEmpty)
        #expect(try snapshotTree(fixture.root) == before)
        #expect(!fixture.exists(fixture.staging))
        try fixture.sentinelSurvives()
    }

    @Test func recoverWithNoWholeSupportDirectoryReturnsEmpty() async throws {
        let fixture = try DeletionFixture()
        try fixture.fm.removeItem(atPath: fixture.home + "/Library/Application Support/Whole")
        let before = try snapshotTree(fixture.root)
        let outcomes = await DeletionChokepoint(testHome: fixture.home).recover().items
        #expect(outcomes.isEmpty)
        #expect(try snapshotTree(fixture.root) == before)
        try fixture.sentinelSurvives()
    }

    @Test(arguments: ["/", "//", "/./", "//Library/Caches/test/item"])
    func regularFileWithTrailingSlashIsRejected(_ suffix: String) async throws {
        let fixture = try DeletionFixture()
        try fixture.file(fixture.itemPath)
        let path = suffix.hasPrefix("//Library") ? fixture.home + suffix : fixture.itemPath + suffix
        let plan = fixture.withPath(try await fixture.plan(), path)
        let before = try snapshotTree(fixture.root)
        let run = await DeletionChokepoint(testHome: fixture.home).run([plan])
        #expect(skipped(run.items[0]))
        #expect(try snapshotTree(fixture.root) == before)
        #expect(try fixture.text(fixture.itemPath) == "original")
        try fixture.sentinelSurvives()
    }

    @Test(arguments: ["mode", "symlink"])
    func recoveryRejectsUnsafeStagingWithoutCreatingChildren(_ kind: String) async throws {
        let fixture = try DeletionFixture()
        if kind == "mode" {
            try fixture.directory(fixture.staging)
            #expect(chmod(fixture.staging, 0o777) == 0)
        } else {
            try fixture.fm.createSymbolicLink(atPath: fixture.staging, withDestinationPath: fixture.outside)
        }
        let before = try snapshotTree(fixture.root)
        let outcomes = await DeletionChokepoint(testHome: fixture.home).recover().items
        #expect(outcomes.count == 1)
        #expect(conflict(outcomes[0]))
        #expect(try snapshotTree(fixture.root) == before)
        try fixture.sentinelSurvives()
    }
}

extension DeletionChokepointAdversarialTests {
    @Test(arguments: ["ancestor", "staging", "restore"])
    func injectedDevicesAreCheckedThroughoutWalks(_ phase: String) async throws {
        let fixture = try DeletionFixture()
        try fixture.file(fixture.itemPath)
        let plan = try await fixture.plan()
        let blocked = phase == "staging" ? "/Library/Application Support/Whole" : "/Library/Caches/test"
        let hooks = DeletionWorker.Hooks(device: { path, device in path.hasSuffix(blocked) ? device &+ 1 : device })
        if phase == "restore" {
            let crash = DeletionWorker.Hooks(afterStaging: { throw DeletionFailure.interrupted })
            _ = await DeletionChokepoint(testHome: fixture.home, hooks: crash).run([plan])
            let outcomes = await DeletionChokepoint(testHome: fixture.home, hooks: hooks).recover().items
            #expect(outcomes.count == 1)
            #expect(conflict(outcomes[0]))
            #expect(!fixture.exists(fixture.itemPath))
            let token = try #require(fixture.children(fixture.staging + "/Objects").first)
            #expect(try fixture.text(fixture.staging + "/Objects/" + token) == "original")
        } else {
            let run = await DeletionChokepoint(testHome: fixture.home, hooks: hooks).run([plan])
            #expect(skipped(run.items[0]))
            #expect(try fixture.text(fixture.itemPath) == "original")
            #expect(!fixture.exists(fixture.staging))
        }
        try fixture.sentinelSurvives()
    }
}
