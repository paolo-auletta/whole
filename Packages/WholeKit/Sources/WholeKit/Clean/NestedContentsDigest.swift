import CryptoKit
import Darwin
import Foundation

/// A versioned digest of everything inside one folder, for a receipt (#109) to keep and undo (#110) to compare.
/// It shows that names, kinds, identities, sizes or dates changed. It never reads file contents, so an equal digest
/// means "no change found", not "identical". The folder itself isn't part of it: its identity is recorded separately.
struct NestedContentsDigest: Codable, Sendable, Equatable {
    /// Raise it with any change to the encoding. Digests of different versions can't be compared.
    static let currentVersion = 1

    enum Kind: UInt8, Sendable {
        case file = 1
        case directory = 2
        case symlink = 3
    }

    /// A snapshot entry with the kind and size that `ContentsEntry` doesn't carry.
    struct Entry: Sendable {
        let snapshot: DeletionItem.ContentsEntry
        let kind: Kind
        let size: UInt64

        init(snapshot: DeletionItem.ContentsEntry, kind: Kind, size: UInt64) {
            self.snapshot = snapshot
            self.kind = kind
            self.size = size
        }

        /// Everything from one no-follow `stat`, so the fields describe the same moment. Nil for a kind that
        /// disposal refuses too.
        init?(path: String, info: stat) {
            switch info.st_mode & S_IFMT {
            case S_IFREG: kind = .file
            case S_IFDIR: kind = .directory
            case S_IFLNK: kind = .symlink
            default: return nil
            }
            guard let size = UInt64(exactly: info.st_size) else { return nil }
            self.size = size
            snapshot = .init(
                path: path, device: info.st_dev, inode: info.st_ino,
                modifiedSeconds: Int64(info.st_mtimespec.tv_sec),
                modifiedNanoseconds: Int64(info.st_mtimespec.tv_nsec))
        }
    }

    enum Failure: Error {
        /// There is no complete snapshot, or an entry's own folder is missing from it.
        case incomplete
        case tooLarge
        /// A path outside the folder, not in plain form, or listed twice.
        case malformed
    }

    let version: Int
    /// Lowercase hex.
    let sha256: String

    /// `entries` is the complete snapshot below `root`, in any order and without `root`, with paths that start with
    /// `root`. Nil means it was partial, as in `DeletionExamination`. A missing entry that nothing else depends on
    /// can't be noticed here: completeness is the caller's to guarantee.
    init(root: String, entries: [Entry]?, limit: Int = CleanPlanLimits().itemSnapshot) throws {
        guard let entries else { throw Failure.incomplete }
        guard entries.count <= limit else { throw Failure.tooLarge }

        // Bytes, never `String`: its equality, order and hash treat different Unicode spellings as one name.
        let prefix = Array(root.utf8) + [UInt8(ascii: "/")]
        var items: [(path: [UInt8], entry: Entry)] = []
        items.reserveCapacity(entries.count)
        var folders: Set<[UInt8]> = [[]]
        for entry in entries {
            let full = entry.snapshot.path.utf8
            guard full.starts(with: prefix) else { throw Failure.malformed }
            let path = Array(full.dropFirst(prefix.count))
            let isPlain = path.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false).allSatisfy {
                !$0.isEmpty && !$0.elementsEqual(".".utf8) && !$0.elementsEqual("..".utf8) && !$0.contains(0)
            }
            guard isPlain else { throw Failure.malformed }
            if entry.kind == .directory { folders.insert(path) }
            items.append((path, entry))
        }
        items.sort { $0.path.lexicographicallyPrecedes($1.path) }

        // Every field has a fixed width or its length in front, so two snapshots never encode to the same bytes.
        var hash = SHA256()
        hash.update(data: Data("whole.nested-contents\0".utf8))
        hash.update(Int64(Self.currentVersion))
        hash.update(UInt64(items.count))
        var previous: [UInt8]?
        for (path, entry) in items {
            guard path != previous else { throw Failure.malformed }
            previous = path
            let parent = path.lastIndex(of: UInt8(ascii: "/")).map { Array(path[..<$0]) } ?? []
            guard folders.contains(parent) else { throw Failure.incomplete }
            hash.update(UInt64(path.count))
            hash.update(data: path)
            hash.update(entry.kind.rawValue)
            hash.update(entry.snapshot.device)
            hash.update(entry.snapshot.inode)
            hash.update(entry.size)
            hash.update(entry.snapshot.modifiedSeconds)
            hash.update(entry.snapshot.modifiedNanoseconds)
        }
        version = Self.currentVersion
        sha256 = hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

extension SHA256 {
    /// Big-endian, at the type's full width.
    fileprivate mutating func update(_ value: some FixedWidthInteger) {
        withUnsafeBytes(of: value.bigEndian) { update(bufferPointer: $0) }
    }
}
