import Darwin
import Foundation

/// What a read-only look at one item found: whether disposal would accept it, its size and its contents.
struct DeletionExamination: Sendable {
    struct Request: Sendable {
        let item: DeletionItem
        /// Ask for a complete snapshot of at most this many entries. Nil takes none.
        var snapshotLimit: Int?
        var entryLimit: Int
        /// What the user chose to keep, looked for at any depth.
        var kept = CleanKept()
    }

    enum Failure: Error {
        /// The policy or the no-follow walk refuses it, so a run would too.
        case refused
        case otherVolume
        /// Something in it couldn't be read, or changed meanwhile.
        case incomplete
        case tooLarge

        init(_ reason: String) {
            self =
                switch reason {
                case "tooLarge": .tooLarge
                case "second volume", "mount point", "second volume or mount point": .otherVolume
                case "item changed", "item missing", "directory changed", "not downloaded": .incomplete
                default: .refused
                }
        }
    }

    /// Bytes of one kind each: what removal frees (`PRIVATESIZE`, nil when the file system doesn't say) and the
    /// logical size.
    struct Bytes: Sendable {
        var reclaimable: UInt64? = 0
        var apparent: UInt64 = 0

        mutating func add(_ other: Bytes) {
            reclaimable = reclaimable.flatMap { a in other.reclaimable.map { a &+ $0 } }
            apparent &+= other.apparent
        }
    }

    /// Everything except files with several hard links.
    private(set) var single = Bytes()
    /// Files with several links, by inode, so a plan counts each once wherever its links are.
    private(set) var linked: [UInt64: Bytes] = [:]
    /// The newest modification of the item or anything in it.
    private(set) var newest = Date.distantPast
    var contents: [DeletionItem.ContentsEntry]?
    var containsKept = false
    var entryLimit = CleanPlanLimits().itemEntries
    var cacheStamp = CacheStamp()

    /// A process-local change detector for regenerable directories. Enumeration order can change
    /// after staging. Never serialized or used in place of a required full contents snapshot.
    struct CacheStamp: Equatable, Sendable {
        private var entries = 0
        private var sum = 0

        mutating func add(_ path: String, _ info: stat) {
            var hash = Hasher()
            var path = path
            path.withUTF8 { hash.combine(bytes: UnsafeRawBufferPointer($0)) }
            hash.combine(info.st_ino)
            hash.combine(info.st_mode)
            hash.combine(info.st_size)
            hash.combine(info.st_mtimespec.tv_sec)
            hash.combine(info.st_mtimespec.tv_nsec)
            entries += 1
            sum &+= hash.finalize()
        }
    }

    init(contents: [DeletionItem.ContentsEntry]?) { self.contents = contents }

    var total: Bytes { linked.values.reduce(into: single) { $0.add($1) } }

    private mutating func add(_ info: stat, _ bytes: Bytes) {
        newest = max(newest, Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec)))
        if info.st_mode & S_IFMT != S_IFDIR, info.st_nlink > 1 {
            linked[info.st_ino] = bytes
        } else {
            single.add(bytes)
        }
    }

    /// Reuse the no-follow stat already checked by the walk.
    mutating func count(_ name: String, in folder: Int32, info: stat) {
        let isFile = info.st_mode & S_IFMT == S_IFREG
        add(
            info,
            Bytes(
                reclaimable: isFile ? Self.privateSize(name, in: folder) : UInt64(max(info.st_blocks, 0)) * 512,
                apparent: isFile ? UInt64(max(info.st_size, 0)) : 0))
    }

    /// `ATTR_CMNEXT_PRIVATESIZE`: bytes no clone or snapshot shares. Nil unless the file system returned it.
    private static func privateSize(_ name: String, in folder: Int32) -> UInt64? {
        var list = attrlist()
        list.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        list.commonattr = attrgroup_t(bitPattern: Int32(truncatingIfNeeded: ATTR_CMN_RETURNED_ATTRS))
        list.forkattr = attrgroup_t(ATTR_CMNEXT_PRIVATESIZE)
        // The length, the returned set, then the size.
        let offset = MemoryLayout<UInt32>.size + MemoryLayout<attribute_set_t>.size
        var buffer = [UInt8](repeating: 0, count: offset + MemoryLayout<off_t>.size)
        let options = UInt(FSOPT_NOFOLLOW) | UInt(FSOPT_ATTR_CMN_EXTENDED)
        guard getattrlistat(folder, name, &list, &buffer, buffer.count, options) == 0 else { return nil }
        return buffer.withUnsafeBytes { raw -> UInt64? in
            guard Int(raw.loadUnaligned(as: UInt32.self)) >= raw.count,
                raw.loadUnaligned(fromByteOffset: MemoryLayout<UInt32>.size, as: attribute_set_t.self).forkattr
                    & attrgroup_t(ATTR_CMNEXT_PRIVATESIZE) != 0
            else { return nil }
            return UInt64(exactly: raw.loadUnaligned(fromByteOffset: offset, as: off_t.self))
        }
    }
}
