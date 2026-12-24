import Compression
import Darwin
import Foundation

/// The last finished disk scan and the volume reading taken when it started, persisted across app launches.
public struct DiskScanSnapshot: Sendable, Equatable {
    public var result: DiskScanResult
    public var volume: DiskUsage?

    public init(result: DiskScanResult, volume: DiskUsage? = nil) {
        self.result = result
        self.volume = volume
    }
}

public enum DiskScanStoreError: Error, Sendable, Equatable {
    case invalidTree
    case corruptFile(String)
    case compressionFailed
    case ioFailed(String, Int32)
}

/// What's saved: an overview, or (a file from before #66) only a tree.
public enum DiskScanSaved: Sendable, Equatable {
    /// The scan's overview, read without its tree.
    case overview(DiskScanOverview)
    /// A file in the first format, which has no overview: the app loads the tree (`load()`) and saves it again.
    case treeOnly
}

/// Persists the last finished disk scan (`DiskScanSnapshot`) and its overview (`DiskScanOverview`) to a single
/// flavor-scoped file inside `~/Library/Application Support/<Whole|WholeDev>/disk-scan.bin` (`IPCPaths.diskScan`).
///
/// A startup disk tree holds hundreds of thousands of folders; storing it as a compact, versioned, LZFSE-compressed
/// binary (a few MB on disk, tens of ms to write or load) keeps quits, crashes, and Force Quits from losing the last
/// analysis without bloating `UserDefaults` or slowing launch. The overview comes first in its own compressed block,
/// so launch reads it (`loadOverview()`) without decompressing or building the tree, which takes tens of megabytes
/// in memory; the tree is read only when it's browsed (`load()`). Writes are atomic (`0600` temp file + `fsync` +
/// `rename`) and reads use `O_NOFOLLOW` with strict bounds and tree-invariant checks, so a corrupted, truncated, or
/// replaced file never crashes the app.
///
/// Format 2: magic `"WHDS"`, version `2`, LZFSE tag `1`, then the overview (its uncompressed size and compressed size
/// as little-endian `UInt64`s, then its bytes), then the tree (its uncompressed size, then its bytes to the end).
/// Format 1, read for the upgrade only, is the same without the overview.
public struct DiskScanStore: Sendable, Equatable {
    /// Magic header `"WHDS"` + format version + LZFSE compression tag `1`.
    private static let magic: [UInt8] = [0x57, 0x48, 0x44, 0x53]
    private static let version: UInt8 = 2
    private static let treeOnlyVersion: UInt8 = 1
    private static let compressionLZFSE: UInt8 = 1
    private static let prefixSize = 4 + 1 + 1

    /// Hard ceilings on the overview: a few rows and a few numbers.
    private static let maxOverviewBytes = 1024 * 1024
    private static let maxOverviewRows = 1_000

    /// Hard ceilings on untrusted/corrupted files so a tampered header cannot trigger unbounded allocations.
    private static let maxFileBytes = 64 * 1024 * 1024
    private static let maxUncompressedBytes = 256 * 1024 * 1024
    private static let maxFolders = 10_000_000

    public let path: String

    public init(path: String) {
        self.path = path
    }

    public init(paths: IPCPaths) {
        self.init(path: paths.diskScan)
    }

    /// Reads and validates the persisted snapshot, tree and all. Returns `nil` when no scan has been saved yet
    /// (`ENOENT`); throws on I/O, symlink, or format errors.
    public func load() throws -> DiskScanSnapshot? {
        try readFile().map(Self.decode)
    }

    /// Reads and validates only the overview, without decompressing or building the tree: what launch needs. Returns
    /// `nil` when no scan has been saved yet (`ENOENT`), and `.treeOnly` for a file in the first format.
    public func loadOverview() throws -> DiskScanSaved? {
        try readFile(overviewOnly: true).map(Self.decodeOverview)
    }

    private func readFile(overviewOnly: Bool = false) throws -> Data? {
        let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 {
            let err = errno
            if err == ENOENT { return nil }
            throw DiskScanStoreError.ioFailed("open", err)
        }
        defer { Darwin.close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0 else {
            throw DiskScanStoreError.ioFailed("fstat", errno)
        }
        guard st.st_mode & S_IFMT == S_IFREG else {
            throw DiskScanStoreError.corruptFile("not a regular file")
        }
        guard st.st_size >= 0, st.st_size <= Self.maxFileBytes else {
            throw DiskScanStoreError.corruptFile("file size out of bounds")
        }

        let size = Int(st.st_size)
        guard overviewOnly else { return try Self.readBytes(fd, count: size) }
        // Read only the header, overview block and tree-size header. Never allocate or read the compressed tree.
        var header = try Self.readBytes(fd, count: min(size, Self.prefixSize + 8))
        guard header.count == Self.prefixSize + 8, header[4] == Self.version else { return header }
        guard size >= Self.prefixSize + 16 else { throw DiskScanStoreError.corruptFile("truncated header") }
        header.append(try Self.readBytes(fd, count: 8, offset: header.count))
        let length = Self.readUInt64LE(header, at: Self.prefixSize + 8)
        guard length > 0, length <= UInt64(Self.maxOverviewBytes + 65_536),
            size >= header.count + 8, length <= UInt64(size - header.count - 8)
        else { throw DiskScanStoreError.corruptFile("overview length out of bounds") }
        var data = header
        data.append(try Self.readBytes(fd, count: Int(length) + 8, offset: header.count))
        return data
    }

    private static func readBytes(_ fd: Int32, count: Int, offset: Int = 0) throws -> Data {
        var data = Data(count: count)
        try data.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            var read = 0
            while read < count {
                let n = Darwin.pread(fd, base.advanced(by: read), count - read, off_t(offset + read))
                if n > 0 {
                    read += n
                } else if n < 0, errno == EINTR {
                    continue
                } else if n == 0 {
                    throw DiskScanStoreError.corruptFile("truncated file")
                } else {
                    throw DiskScanStoreError.ioFailed("read", errno)
                }
            }
        }
        return data
    }

    /// Atomically writes `snapshot` and its `overview` to `path` with `0600` permissions, flushing data to disk before
    /// renaming so an interrupted write, crash, or hard close never leaves a partial file.
    public func save(_ snapshot: DiskScanSnapshot, overview: DiskScanOverview) throws {
        let encoded = try Self.encode(snapshot, overview: overview)
        try ensureParentDirectory()

        let tempPath = "\(path).tmp.\(UUID().uuidString)"
        let fd = Darwin.open(tempPath, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            throw DiskScanStoreError.ioFailed("open", errno)
        }

        var moved = false
        var fdOpen = true
        defer {
            if fdOpen { _ = Darwin.close(fd) }
            if !moved { _ = Darwin.unlink(tempPath) }
        }

        try writeAll(encoded, to: fd)
        while fsync(fd) != 0 {
            if errno == EINTR { continue }
            throw DiskScanStoreError.ioFailed("fsync", errno)
        }
        fdOpen = false
        if Darwin.close(fd) != 0 {
            throw DiskScanStoreError.ioFailed("close", errno)
        }

        guard Darwin.rename(tempPath, path) == 0 else {
            throw DiskScanStoreError.ioFailed("rename", errno)
        }
        moved = true
    }

    /// Removes the saved scan file if present.
    public func remove() {
        _ = Darwin.unlink(path)
    }

    private func ensureParentDirectory() throws {
        let parent = (path as NSString).deletingLastPathComponent
        guard !parent.isEmpty else { return }
        var st = stat()
        if lstat(parent, &st) == 0 {
            guard st.st_mode & S_IFMT == S_IFDIR else {
                throw DiskScanStoreError.ioFailed("parent is not a directory", ENOTDIR)
            }
            return
        }
        let grandparent = (parent as NSString).deletingLastPathComponent
        if !grandparent.isEmpty {
            try? FileManager.default.createDirectory(atPath: grandparent, withIntermediateDirectories: true)
        }
        if mkdir(parent, 0o700) != 0, errno != EEXIST {
            throw DiskScanStoreError.ioFailed("mkdir", errno)
        }
    }

    private func writeAll(_ data: Data, to fd: Int32) throws {
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let n = Darwin.write(fd, base.advanced(by: offset), raw.count - offset)
                if n > 0 {
                    offset += n
                } else if n < 0, errno == EINTR {
                    continue
                } else {
                    throw DiskScanStoreError.ioFailed("write", errno)
                }
            }
        }
    }

    // MARK: Binary codec

    public static func encode(_ snapshot: DiskScanSnapshot, overview: DiskScanOverview) throws -> Data {
        let head = try overviewPayload(overview)
        guard head.count <= maxOverviewBytes else { throw DiskScanStoreError.compressionFailed }
        let compressedHead = try compressLZFSE(head)
        let tree = try treePayload(snapshot)
        let compressedTree = try compressLZFSE(tree)

        var file = Data()
        file.reserveCapacity(prefixSize + 24 + compressedHead.count + compressedTree.count)
        file.append(contentsOf: magic)
        file.append(version)
        file.append(compressionLZFSE)
        appendUInt64LE(UInt64(head.count), to: &file)
        appendUInt64LE(UInt64(compressedHead.count), to: &file)
        file.append(compressedHead)
        appendUInt64LE(UInt64(tree.count), to: &file)
        file.append(compressedTree)
        return file
    }

    /// The first format, a tree without an overview: only for tests of the upgrade.
    static func encodeTreeOnly(_ snapshot: DiskScanSnapshot) throws -> Data {
        let tree = try treePayload(snapshot)
        var file = Data()
        file.append(contentsOf: magic)
        file.append(treeOnlyVersion)
        file.append(compressionLZFSE)
        appendUInt64LE(UInt64(tree.count), to: &file)
        file.append(try compressLZFSE(tree))
        return file
    }

    private static func appendUInt64LE(_ value: UInt64, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func treePayload(_ snapshot: DiskScanSnapshot) throws -> Data {
        var payload = BinaryWriter()
        let result = snapshot.result
        let folders = result.tree.folders
        guard !folders.isEmpty, folders.count <= maxFolders, folders[0].parent == nil else {
            throw DiskScanStoreError.invalidTree
        }

        payload.writeString(result.root)
        payload.writeUInt64LE(result.scannedAt.timeIntervalSinceReferenceDate.bitPattern)
        let (seconds, attoseconds) = result.duration.components
        payload.writeUInt64LE(UInt64(bitPattern: seconds))
        payload.writeUInt64LE(UInt64(bitPattern: attoseconds))

        var presence: UInt8 = 0
        if result.reclaimableBytes != nil { presence |= 1 << 0 }
        if result.volume != nil { presence |= 1 << 1 }
        if snapshot.volume != nil { presence |= 1 << 2 }
        if snapshot.volume?.purgeableBytes != nil { presence |= 1 << 3 }
        payload.writeByte(presence)

        if let reclaimable = result.reclaimableBytes { payload.writeVarInt(reclaimable) }
        payload.writeVarInt(UInt64(max(result.folders, 0)))
        payload.writeVarInt(UInt64(max(result.hardLinkDuplicates, 0)))
        payload.writeVarInt(UInt64(max(result.refusedFolders, 0)))
        payload.writeVarInt(UInt64(max(result.failedReads, 0)))
        payload.writeVarInt(UInt64(max(result.iCloudOnlyFiles, 0)))
        payload.writeVarInt(result.iCloudOnlyBytes)
        payload.writeVarInt(UInt64(max(result.iCloudOnlyFolders, 0)))
        payload.writeVarInt(UInt64(max(result.otherVolumes, 0)))

        if let volume = result.volume {
            payload.writeVarInt(volume.totalBytes)
            payload.writeVarInt(volume.usedBytes)
        }
        if let usage = snapshot.volume {
            payload.writeVarInt(usage.totalBytes)
            payload.writeVarInt(usage.availableBytes)
            if let purgeable = usage.purgeableBytes { payload.writeVarInt(purgeable) }
        }

        payload.writeVarInt(UInt64(folders.count))
        for index in folders.indices {
            let folder = folders[index]
            if index > 0 {
                guard let parent = folder.parent, parent >= 0, parent < index else {
                    throw DiskScanStoreError.invalidTree
                }
                payload.writeVarInt(UInt64(index - 1 - parent))
            }
            payload.writeVarInt(folder.allocatedBytes)
            payload.writeVarInt(UInt64(max(folder.files, 0)))
            payload.writeVarInt(UInt64(max(folder.clonedFiles, 0)))
            var flags: UInt8 = 0
            if folder.isReadable { flags |= 1 << 0 }
            if folder.isProtected { flags |= 1 << 1 }
            if folder.listingFailed { flags |= 1 << 2 }
            payload.writeByte(flags)
            payload.writeString(folder.name)
        }

        let rawPayload = payload.data
        guard rawPayload.count <= maxUncompressedBytes else {
            throw DiskScanStoreError.compressionFailed
        }
        return rawPayload
    }

    /// Where a file's blocks are: each one's uncompressed size and compressed bytes. No overview in the first format.
    private struct Layout {
        var overview: (size: Int, bytes: Range<Int>)?
        var tree: (size: Int, bytes: Range<Int>)
    }

    private static func layout(_ data: Data) throws -> Layout {
        let start = data.startIndex
        guard data.count >= prefixSize + 8 else {
            throw DiskScanStoreError.corruptFile("truncated header")
        }
        guard Array(data.prefix(4)) == magic else {
            throw DiskScanStoreError.corruptFile("bad magic")
        }
        let version = data[start + 4]
        guard version == Self.version || version == treeOnlyVersion else {
            throw DiskScanStoreError.corruptFile("unsupported version \(version)")
        }
        let compression = data[start + 5]
        guard compression == Self.compressionLZFSE else {
            throw DiskScanStoreError.corruptFile("unsupported compression \(compression)")
        }

        var offset = start + prefixSize
        var overview: (size: Int, bytes: Range<Int>)?
        if version == Self.version {
            guard data.endIndex - offset >= 16 else { throw DiskScanStoreError.corruptFile("truncated header") }
            let size = readUInt64LE(data, at: offset)
            let length = readUInt64LE(data, at: offset + 8)
            offset += 16
            guard size > 0, size <= UInt64(maxOverviewBytes) else {
                throw DiskScanStoreError.corruptFile("overview size out of bounds")
            }
            // The tree's size follows the overview: 8 bytes that must be left.
            let room = data.endIndex - offset - 8
            guard room > 0, length > 0, length <= UInt64(room) else {
                throw DiskScanStoreError.corruptFile("truncated overview")
            }
            overview = (Int(size), offset..<(offset + Int(length)))
            offset += Int(length)
        }
        guard data.endIndex - offset >= 8 else { throw DiskScanStoreError.corruptFile("truncated header") }
        let treeSize = readUInt64LE(data, at: offset)
        offset += 8
        guard treeSize > 0, treeSize <= UInt64(maxUncompressedBytes) else {
            throw DiskScanStoreError.corruptFile("uncompressed size out of bounds")
        }
        return Layout(overview: overview, tree: (Int(treeSize), offset..<data.endIndex))
    }

    private static func readUInt64LE(_ data: Data, at offset: Int) -> UInt64 {
        var le: UInt64 = 0
        _ = withUnsafeMutableBytes(of: &le) { dst in data.copyBytes(to: dst, from: offset..<(offset + 8)) }
        return UInt64(littleEndian: le)
    }

    /// The overview alone; `.treeOnly` for a file in the first format. The tree's block isn't decompressed.
    public static func decodeOverview(_ data: Data) throws -> DiskScanSaved {
        guard let block = try layout(data).overview else { return .treeOnly }
        let payload = try decompressLZFSE(data.subdata(in: block.bytes), expectedSize: block.size)
        return .overview(try overview(from: payload))
    }

    /// The snapshot, tree and all, from a file in either format. The overview's block isn't decompressed.
    public static func decode(_ data: Data) throws -> DiskScanSnapshot {
        let block = try layout(data).tree
        let rawPayload = try decompressLZFSE(data.subdata(in: block.bytes), expectedSize: block.size)
        var reader = BinaryReader(rawPayload)

        let root = try reader.readString()
        let scannedAtBits = try reader.readUInt64LE()
        let scannedAtInterval = Double(bitPattern: scannedAtBits)
        guard scannedAtInterval.isFinite else {
            throw DiskScanStoreError.corruptFile("invalid scannedAt timestamp")
        }
        let scannedAt = Date(timeIntervalSinceReferenceDate: scannedAtInterval)
        let duration = try readDuration(&reader)

        let presence = try reader.readByte()
        guard presence & ~0x0F == 0 else {
            throw DiskScanStoreError.corruptFile("unknown presence flags")
        }
        if (presence & (1 << 3)) != 0 && (presence & (1 << 2)) == 0 {
            throw DiskScanStoreError.corruptFile("purgeable flag without usage")
        }

        let reclaimableBytes: UInt64? = (presence & (1 << 0)) != 0 ? try reader.readVarInt() : nil
        let folderCountMeta = try reader.readInt()
        let hardLinkDuplicates = try reader.readInt()
        let refusedFolders = try reader.readInt()
        let failedReads = try reader.readInt()
        let iCloudOnlyFiles = try reader.readInt()
        let iCloudOnlyBytes = try reader.readVarInt()
        let iCloudOnlyFolders = try reader.readInt()
        let otherVolumes = try reader.readInt()

        let volume: DiskVolumeSpace? =
            (presence & (1 << 1)) != 0
            ? DiskVolumeSpace(totalBytes: try reader.readVarInt(), usedBytes: try reader.readVarInt())
            : nil
        let usage: DiskUsage?
        if (presence & (1 << 2)) != 0 {
            let total = try reader.readVarInt()
            let available = try reader.readVarInt()
            let purgeable: UInt64? = (presence & (1 << 3)) != 0 ? try reader.readVarInt() : nil
            usage = DiskUsage(totalBytes: total, availableBytes: available, purgeableBytes: purgeable)
        } else {
            usage = nil
        }

        let treeCount = try reader.readInt()
        guard treeCount >= 1, treeCount <= maxFolders else {
            throw DiskScanStoreError.corruptFile("folder count out of bounds")
        }
        var folders: [DiskFolder] = []
        folders.reserveCapacity(treeCount)

        for index in 0..<treeCount {
            let parent: Int?
            if index == 0 {
                parent = nil
            } else {
                let delta = try reader.readVarInt()
                guard delta < UInt64(index) else {
                    throw DiskScanStoreError.corruptFile("invalid parent delta")
                }
                parent = index - 1 - Int(delta)
            }
            let allocatedBytes = try reader.readVarInt()
            let files = try reader.readInt()
            let clonedFiles = try reader.readInt()
            let flags = try reader.readByte()
            guard flags & ~0x07 == 0 else {
                throw DiskScanStoreError.corruptFile("unknown folder flags")
            }
            let name = try reader.readString()
            folders.append(
                DiskFolder(
                    name: name, parent: parent, children: [], allocatedBytes: allocatedBytes, files: files,
                    clonedFiles: clonedFiles, isReadable: (flags & (1 << 0)) != 0,
                    isProtected: (flags & (1 << 1)) != 0, listingFailed: (flags & (1 << 2)) != 0))
            if let parent { folders[parent].children.append(index) }
        }

        guard reader.isAtEnd else {
            throw DiskScanStoreError.corruptFile("trailing bytes")
        }

        let result = DiskScanResult(
            root: root, tree: DiskTree(folders: folders), reclaimableBytes: reclaimableBytes, folders: folderCountMeta,
            hardLinkDuplicates: hardLinkDuplicates, refusedFolders: refusedFolders, failedReads: failedReads,
            iCloudOnlyFiles: iCloudOnlyFiles, iCloudOnlyBytes: iCloudOnlyBytes, iCloudOnlyFolders: iCloudOnlyFolders,
            otherVolumes: otherVolumes, volume: volume, scannedAt: scannedAt, duration: duration)
        return DiskScanSnapshot(result: result, volume: usage)
    }

    // MARK: Overview codec

    private static func overviewPayload(_ overview: DiskScanOverview) throws -> Data {
        guard overview.largest.count <= maxOverviewRows else { throw DiskScanStoreError.invalidTree }
        var payload = BinaryWriter()
        payload.writeString(overview.root)
        let summary = overview.summary
        var flags: UInt8 = 0
        if overview.scannedWholeDisk { flags |= 1 << 0 }
        if overview.volume != nil { flags |= 1 << 1 }
        if overview.volume?.purgeableBytes != nil { flags |= 1 << 2 }
        if summary.hiddenBytes != nil { flags |= 1 << 3 }
        payload.writeByte(flags)
        if let volume = overview.volume {
            payload.writeVarInt(volume.totalBytes)
            payload.writeVarInt(volume.availableBytes)
            if let purgeable = volume.purgeableBytes { payload.writeVarInt(purgeable) }
        }
        writeCategories(overview.categories, to: &payload)

        payload.writeVarInt(UInt64(max(summary.refusedFolders, 0)))
        payload.writeVarInt(UInt64(max(summary.failedReads, 0)))
        payload.writeVarInt(UInt64(max(summary.iCloudOnlyFiles, 0)))
        payload.writeVarInt(summary.iCloudOnlyBytes)
        payload.writeVarInt(UInt64(max(summary.iCloudOnlyFolders, 0)))
        if let hidden = summary.hiddenBytes { payload.writeVarInt(hidden) }
        payload.writeUInt64LE(summary.scannedAt.timeIntervalSinceReferenceDate.bitPattern)
        let (seconds, attoseconds) = summary.duration.components
        payload.writeUInt64LE(UInt64(bitPattern: seconds))
        payload.writeUInt64LE(UInt64(bitPattern: attoseconds))

        payload.writeVarInt(UInt64(overview.largest.count))
        for row in overview.largest {
            guard row.id >= 0 else { throw DiskScanStoreError.invalidTree }
            payload.writeVarInt(UInt64(row.id))
            payload.writeString(row.name)
            payload.writeString(row.path)
            payload.writeVarInt(row.allocatedBytes)
            payload.writeUInt64LE(row.share.bitPattern)
            payload.writeVarInt(UInt64(max(row.files, 0)))
            var rowFlags: UInt8 = 0
            if row.canOpen { rowFlags |= 1 << 0 }
            if row.isReadable { rowFlags |= 1 << 1 }
            if row.listingFailed { rowFlags |= 1 << 2 }
            if row.isProtected { rowFlags |= 1 << 3 }
            payload.writeByte(rowFlags)
            writeCategories(row.categories, to: &payload)
        }
        return payload.data
    }

    private static func overview(from data: Data) throws -> DiskScanOverview {
        var reader = BinaryReader(data)
        let root = try reader.readString()
        let flags = try reader.readByte()
        guard flags & ~0x0F == 0 else { throw DiskScanStoreError.corruptFile("unknown overview flags") }
        if flags & (1 << 2) != 0 && flags & (1 << 1) == 0 {
            throw DiskScanStoreError.corruptFile("purgeable flag without usage")
        }
        var volume: DiskUsage?
        if flags & (1 << 1) != 0 {
            let total = try reader.readVarInt()
            let available = try reader.readVarInt()
            let purgeable: UInt64? = flags & (1 << 2) != 0 ? try reader.readVarInt() : nil
            volume = DiskUsage(totalBytes: total, availableBytes: available, purgeableBytes: purgeable)
        }
        let categories = try readCategories(&reader)

        let refusedFolders = try reader.readInt()
        let failedReads = try reader.readInt()
        let iCloudOnlyFiles = try reader.readInt()
        let iCloudOnlyBytes = try reader.readVarInt()
        let iCloudOnlyFolders = try reader.readInt()
        let hiddenBytes: UInt64? = flags & (1 << 3) != 0 ? try reader.readVarInt() : nil
        let scannedAt = Double(bitPattern: try reader.readUInt64LE())
        guard scannedAt.isFinite else { throw DiskScanStoreError.corruptFile("invalid scannedAt timestamp") }
        let duration = try readDuration(&reader)
        let summary = DiskScanSummary(
            refusedFolders: refusedFolders, failedReads: failedReads, iCloudOnlyFiles: iCloudOnlyFiles,
            iCloudOnlyBytes: iCloudOnlyBytes, iCloudOnlyFolders: iCloudOnlyFolders, hiddenBytes: hiddenBytes,
            scannedAt: Date(timeIntervalSinceReferenceDate: scannedAt),
            duration: duration)

        let count = try reader.readInt()
        guard count <= maxOverviewRows else { throw DiskScanStoreError.corruptFile("too many overview rows") }
        var largest: [DiskBrowser.Row] = []
        largest.reserveCapacity(count)
        for _ in 0..<count {
            let id = try reader.readInt()
            let name = try reader.readString()
            let path = try reader.readString()
            let allocatedBytes = try reader.readVarInt()
            let share = Double(bitPattern: try reader.readUInt64LE())
            guard share.isFinite, share >= 0, share <= 1 else {
                throw DiskScanStoreError.corruptFile("invalid row share")
            }
            let files = try reader.readInt()
            let rowFlags = try reader.readByte()
            guard rowFlags & ~0x0F == 0 else { throw DiskScanStoreError.corruptFile("unknown row flags") }
            largest.append(
                DiskBrowser.Row(
                    id: id, name: name, path: path, allocatedBytes: allocatedBytes, share: share, files: files,
                    canOpen: rowFlags & (1 << 0) != 0, isReadable: rowFlags & (1 << 1) != 0,
                    listingFailed: rowFlags & (1 << 2) != 0, isProtected: rowFlags & (1 << 3) != 0,
                    categories: try readCategories(&reader)))
        }
        guard reader.isAtEnd else { throw DiskScanStoreError.corruptFile("trailing bytes") }
        return DiskScanOverview(
            root: root, scannedWholeDisk: flags & (1 << 0) != 0, categories: categories, largest: largest,
            summary: summary, volume: volume)
    }

    /// The categories in `DiskCategory`'s order, after their count, so a file from a build with other categories is
    /// refused rather than misread.
    private static func writeCategories(_ totals: DiskCategoryTotals, to payload: inout BinaryWriter) {
        payload.writeVarInt(UInt64(DiskCategory.allCases.count))
        for category in DiskCategory.allCases { payload.writeVarInt(totals[category]) }
    }

    /// Their sum is checked too: `DiskCategoryTotals.total` adds them, and an overflow there would trap.
    private static func readCategories(_ reader: inout BinaryReader) throws -> DiskCategoryTotals {
        guard try reader.readInt() == DiskCategory.allCases.count else {
            throw DiskScanStoreError.corruptFile("unknown categories")
        }
        var totals = DiskCategoryTotals()
        var sum: UInt64 = 0
        for category in DiskCategory.allCases {
            let bytes = try reader.readVarInt()
            let (next, overflow) = sum.addingReportingOverflow(bytes)
            guard !overflow else { throw DiskScanStoreError.corruptFile("category totals overflow") }
            sum = next
            totals[category] = bytes
        }
        return totals
    }

    /// The longest scan a file may say it took: a year. Anything else is a broken file, and `DiskFormat.duration`
    /// works in milliseconds in an `Int`, which a corrupted number of seconds would overflow.
    private static let maxDurationSeconds: Int64 = 366 * 86_400

    /// A scan's duration: whole seconds, then attoseconds under one second, both checked, since `Duration` and the
    /// arithmetic on it trap on values out of range.
    private static func readDuration(_ reader: inout BinaryReader) throws -> Duration {
        let seconds = Int64(bitPattern: try reader.readUInt64LE())
        let attoseconds = Int64(bitPattern: try reader.readUInt64LE())
        guard (0...maxDurationSeconds).contains(seconds), (0..<1_000_000_000_000_000_000).contains(attoseconds) else {
            throw DiskScanStoreError.corruptFile("invalid duration")
        }
        return Duration(secondsComponent: seconds, attosecondsComponent: attoseconds)
    }

    // MARK: LZFSE streaming compression

    private static func compressLZFSE(_ input: Data) throws -> Data {
        try runStream(operation: COMPRESSION_STREAM_ENCODE, input: input, maxOutput: input.count + 4096)
    }

    private static func decompressLZFSE(_ input: Data, expectedSize: Int) throws -> Data {
        let output = try runStream(operation: COMPRESSION_STREAM_DECODE, input: input, maxOutput: expectedSize)
        guard output.count == expectedSize else {
            throw DiskScanStoreError.corruptFile("decompressed size mismatch")
        }
        return output
    }

    private static func runStream(
        operation: compression_stream_operation, input: Data, maxOutput: Int
    ) throws -> Data {
        var stream = compression_stream(
            dst_ptr: UnsafeMutablePointer<UInt8>(bitPattern: 1)!, dst_size: 0,
            src_ptr: UnsafePointer<UInt8>(bitPattern: 1)!, src_size: 0, state: nil)
        guard compression_stream_init(&stream, operation, COMPRESSION_LZFSE) == COMPRESSION_STATUS_OK else {
            throw DiskScanStoreError.compressionFailed
        }
        defer { compression_stream_destroy(&stream) }

        let chunkSize = 64 * 1024
        var chunk = [UInt8](repeating: 0, count: chunkSize)
        var output = Data()

        return try input.withUnsafeBytes { raw in
            let srcBase = raw.bindMemory(to: UInt8.self).baseAddress
            stream.src_ptr = srcBase ?? UnsafePointer<UInt8>(bitPattern: 1)!
            stream.src_size = raw.count

            while true {
                let status: compression_status = chunk.withUnsafeMutableBufferPointer { dst in
                    stream.dst_ptr = dst.baseAddress!
                    stream.dst_size = dst.count
                    let s = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                    let written = dst.count - stream.dst_size
                    if written > 0 { output.append(dst.baseAddress!, count: written) }
                    return s
                }
                if output.count > maxOutput {
                    throw DiskScanStoreError.corruptFile("decompressed payload exceeded declared size")
                }
                switch status {
                case COMPRESSION_STATUS_OK:
                    continue
                case COMPRESSION_STATUS_END:
                    return output
                default:
                    throw operation == COMPRESSION_STREAM_ENCODE
                        ? DiskScanStoreError.compressionFailed
                        : DiskScanStoreError.corruptFile("invalid LZFSE stream")
                }
            }
        }
    }
}

// MARK: Binary reader / writer

private struct BinaryWriter {
    var data = Data()

    mutating func writeByte(_ byte: UInt8) {
        data.append(byte)
    }

    mutating func writeUInt64LE(_ value: UInt64) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    mutating func writeVarInt(_ value: UInt64) {
        var v = value
        while v >= 0x80 {
            data.append(UInt8((v & 0x7F) | 0x80))
            v >>= 7
        }
        data.append(UInt8(v))
    }

    mutating func writeString(_ string: String) {
        let utf8 = string.utf8
        writeVarInt(UInt64(utf8.count))
        data.append(contentsOf: utf8)
    }
}

private struct BinaryReader {
    private let bytes: [UInt8]
    private var offset = 0

    init(_ data: Data) {
        self.bytes = Array(data)
    }

    var isAtEnd: Bool { offset == bytes.count }

    mutating func readByte() throws -> UInt8 {
        guard offset < bytes.count else { throw DiskScanStoreError.corruptFile("unexpected EOF") }
        let b = bytes[offset]
        offset += 1
        return b
    }

    mutating func readUInt64LE() throws -> UInt64 {
        guard offset + 8 <= bytes.count else { throw DiskScanStoreError.corruptFile("unexpected EOF") }
        var value: UInt64 = 0
        for i in 0..<8 {
            value |= UInt64(bytes[offset + i]) << (i * 8)
        }
        offset += 8
        return value
    }

    mutating func readVarInt() throws -> UInt64 {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while true {
            let byte = try readByte()
            if shift == 63 && byte > 1 {
                throw DiskScanStoreError.corruptFile("varint overflow")
            }
            result |= UInt64(byte & 0x7F) << shift
            if byte & 0x80 == 0 { return result }
            shift += 7
            if shift > 63 { throw DiskScanStoreError.corruptFile("varint overflow") }
        }
    }

    mutating func readInt() throws -> Int {
        let value = try readVarInt()
        guard value <= UInt64(Int.max) else {
            throw DiskScanStoreError.corruptFile("integer overflow")
        }
        return Int(value)
    }

    mutating func readString() throws -> String {
        let count = try readInt()
        guard count <= bytes.count - offset else {
            throw DiskScanStoreError.corruptFile("truncated string")
        }
        let slice = bytes[offset..<(offset + count)]
        offset += count
        return String(decoding: slice, as: UTF8.self)
    }
}
