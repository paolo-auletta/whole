import Foundation

/// One folder of a scan. Sizes and counts cover the whole subtree below it.
public struct DiskFolder: Sendable, Equatable {
    /// The folder's name. The root's is `DiskScanResult.root`.
    public var name: String
    /// The parent's index in `DiskTree.folders`, nil for the root.
    public var parent: Int?
    /// Indices of the subfolders the scan found, in the order it found them, including those it couldn't list
    /// (`isReadable` false).
    public var children: [Int]
    /// Bytes allocated on disk ("apparent" size): every file in the subtree, a hard-linked file counted once, in the
    /// first folder the scan found it in. iCloud-only files take no space and aren't included.
    public var allocatedBytes: UInt64
    /// Files, symlinks and other non-folders in the subtree, hard links once.
    public var files: Int
    /// Files in the subtree that may share blocks with an APFS clone (`EF_MAY_SHARE_BLOCKS`). Deleting such a file can
    /// free less than its allocated size; ask `DiskScanner.reclaimableBytes(of:)` for what it would free.
    public var clonedFiles: Int
    /// False when this folder couldn't be listed, or not completely: refused by permissions or another error, an
    /// iCloud-only root, never listed, or a folder holding an iCloud-only folder, whose contents are unknown. Its size
    /// covers only what was read. For a protected root, false only when the root itself couldn't be listed: what
    /// couldn't be read inside it isn't reported here (the scan's counts still include it as totals).
    public var isReadable: Bool
    /// A protected root (`DiskScanner.Options.protectedRoots`): its size and counts cover everything below it, and
    /// `children` is empty, because the scan recorded nothing below it.
    public var isProtected: Bool
    /// True when this folder itself couldn't be opened or listed (refused by permissions, as a protected root is
    /// without Full Disk Access, or another error): its size is unknown, not what the scan counted (often zero). Never
    /// set by what couldn't be read below it, and so never by anything inside a protected root.
    public var listingFailed: Bool

    public init(
        name: String, parent: Int?, children: [Int] = [], allocatedBytes: UInt64 = 0, files: Int = 0,
        clonedFiles: Int = 0, isReadable: Bool = true, isProtected: Bool = false, listingFailed: Bool = false
    ) {
        self.name = name
        self.parent = parent
        self.children = children
        self.allocatedBytes = allocatedBytes
        self.files = files
        self.clonedFiles = clonedFiles
        self.isReadable = isReadable
        self.isProtected = isProtected
        self.listingFailed = listingFailed
    }
}

/// The folders a scan found, as a tree of allocated sizes. Index 0 is the root (a one-node tree when the root is a file
/// or a symlink), and a parent always comes before its children.
public struct DiskTree: Sendable, Equatable {
    public let folders: [DiskFolder]

    public init(folders: [DiskFolder]) {
        precondition(!folders.isEmpty, "a tree has at least its root")
        self.folders = folders
    }

    public var root: DiskFolder { folders[0] }

    /// The folder's full path: the root's path, then the names down to it.
    public func path(of index: Int) -> String {
        var names: [String] = []
        var current: Int? = index
        while let i = current, i != 0 {
            names.append(folders[i].name)
            current = folders[i].parent
        }
        let root = folders[0].name
        guard !names.isEmpty else { return root }
        // A root ending in "/" (the volume root) takes no second one.
        return (root.utf8.last == UInt8(ascii: "/") ? root : root + "/") + names.reversed().joined(separator: "/")
    }

    /// The index of the folder at `relativePath` below the root ("a/b"; "" is the root), nil if the scan didn't find
    /// it. Names are compared byte for byte, as the file system stored them, and split on the `/` byte (a name may
    /// start with a combining mark, which Swift's `Character`s would join to the slash).
    public func index(of relativePath: String) -> Int? {
        var current = 0
        for name in relativePath.utf8.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: true) {
            guard let next = folders[current].children.first(where: { folders[$0].name.utf8.elementsEqual(name) })
            else { return nil }
            current = next
        }
        return current
    }

    /// Count direct entries from all children, even when a view lists only the largest.
    func filesHere(at index: Int) -> (allocatedBytes: UInt64, files: Int) {
        let folder = folders[index]
        let bytes = folder.children.reduce(UInt64(0)) { $0 + folders[$1].allocatedBytes }
        let count = folder.children.reduce(0) { $0 + folders[$1].files }
        return (folder.allocatedBytes > bytes ? folder.allocatedBytes - bytes : 0, max(folder.files - count, 0))
    }

    public func folder(at relativePath: String) -> DiskFolder? {
        index(of: relativePath).map { folders[$0] }
    }

    /// The folder's children, largest first; ties by name, byte for byte, then by index, so the order never changes
    /// between two calls.
    func childrenBySize(of index: Int) -> [Int] {
        folders[index].children.sorted(by: isLarger)
    }

    /// Whether folder `a` comes before folder `b` in a list by size: larger first; ties by name, byte for byte, then by
    /// index.
    func isLarger(_ a: Int, than b: Int) -> Bool {
        let (x, y) = (folders[a], folders[b])
        if x.allocatedBytes != y.allocatedBytes { return x.allocatedBytes > y.allocatedBytes }
        if !x.name.utf8.elementsEqual(y.name.utf8) { return x.name.utf8.lexicographicallyPrecedes(y.name.utf8) }
        return a < b
    }

    /// Whether each folder and every folder below it could be read (`isReadable`), by index. A child's index is above
    /// its parent's, so one pass from the end settles every subtree before its parent.
    func completeSubtrees() -> [Bool] {
        var complete = folders.map(\.isReadable)
        for index in stride(from: folders.count - 1, through: 1, by: -1) where !complete[index] {
            complete[folders[index].parent!] = false
        }
        return complete
    }
}

/// What a scan saw, including what it couldn't read (docs/design/DATA-NEEDS.md, "Disk analyzer").
public struct DiskScanResult: Sendable, Equatable {
    /// The folder scanned: the path the scan was given, with the folders leading to it resolved (`/tmp/x` is
    /// `/private/tmp/x`). The tree's paths start with it.
    public var root: String
    public var tree: DiskTree
    var fileNames: [DiskFileNames]?
    public var hasFileNames: Bool { fileNames != nil }
    /// Bytes not shared with an APFS clone (`ATTR_CMNEXT_PRIVATESIZE`), summed over the files: about what deleting
    /// the root would free. A hard-linked file counts only when all its links are inside the root. Only when the scan
    /// asked for it (`DiskScanner.Options.reclaimable`), and nil when the file system doesn't report it or the scan
    /// couldn't read part of the root (`refusedFolders`, `failedReads`, `iCloudOnlyFolders`).
    ///
    /// A lower bound: a file whose blocks are shared only with a clone that's also inside the root counts as shared.
    public var reclaimableBytes: UInt64?
    /// Folders found, including the root and those that couldn't be listed (the tree's size).
    public var folders: Int
    /// Extra hard links to a file already counted.
    public var hardLinkDuplicates: Int
    /// Folders the scan wasn't allowed to list (`EPERM`, `EACCES`): TCC-protected folders without Full Disk Access,
    /// other apps' containers, folders the user can't read.
    public var refusedFolders: Int
    /// Folders and entries the scan couldn't read for another reason: a folder deleted or replaced mid-scan, a path
    /// longer than `PATH_MAX` (folders are opened by full path), an entry whose attributes the file system didn't
    /// return.
    public var failedReads: Int
    /// iCloud-only (dataless) files, never opened or downloaded, and their logical size.
    public var iCloudOnlyFiles: Int
    public var iCloudOnlyBytes: UInt64
    /// iCloud-only folders, never listed: listing one would ask iCloud for its contents. Their size is unknown.
    public var iCloudOnlyFolders: Int
    /// Other volumes inside the root (mount points, automount triggers), not entered.
    public var otherVolumes: Int
    /// The volume's space, when the root is the volume's mount point (`/`, `/Volumes/…`), so a reader can tell what
    /// the scan didn't find: snapshots, other volumes in the APFS container, what the scan couldn't read.
    public var volume: DiskVolumeSpace?
    /// When the scan started: every value was read after it.
    public var scannedAt: Date
    public var duration: Duration

    /// A result built by hand (fixtures, the app's debug scans). A real one comes from `DiskScanner`.
    public init(
        root: String, tree: DiskTree, reclaimableBytes: UInt64? = nil, folders: Int? = nil, hardLinkDuplicates: Int = 0,
        refusedFolders: Int = 0, failedReads: Int = 0, iCloudOnlyFiles: Int = 0, iCloudOnlyBytes: UInt64 = 0,
        iCloudOnlyFolders: Int = 0, otherVolumes: Int = 0, volume: DiskVolumeSpace? = nil, scannedAt: Date,
        duration: Duration
    ) {
        self.root = root
        self.tree = tree
        self.reclaimableBytes = reclaimableBytes
        self.folders = folders ?? tree.folders.count
        self.hardLinkDuplicates = hardLinkDuplicates
        self.refusedFolders = refusedFolders
        self.failedReads = failedReads
        self.iCloudOnlyFiles = iCloudOnlyFiles
        self.iCloudOnlyBytes = iCloudOnlyBytes
        self.iCloudOnlyFolders = iCloudOnlyFolders
        self.otherVolumes = otherVolumes
        self.volume = volume
        self.scannedAt = scannedAt
        self.duration = duration
    }

    public var allocatedBytes: UInt64 { tree.root.allocatedBytes }
    public var files: Int { tree.root.files }

    /// The root's last path component, `/` for the volume root. Split on the `/` byte: a name may start with a
    /// combining mark, which `Character`s would join to the slash.
    var rootName: String {
        root.utf8.split(separator: UInt8(ascii: "/")).last.map { String(decoding: $0, as: UTF8.self) } ?? "/"
    }

    /// Used on the volume but not found by the scan: snapshots, other volumes in the container, what the scan couldn't
    /// read. Zero when the scan found more than the volume reports used; nil without volume figures.
    var hiddenBytes: UInt64? {
        volume.map { $0.usedBytes > allocatedBytes ? $0.usedBytes - allocatedBytes : 0 }
    }
}

/// A volume's size and what's used on it, read with `statfs` when the scan started. On APFS both cover the container:
/// `usedBytes` includes the other volumes in it and their snapshots.
public struct DiskVolumeSpace: Sendable, Equatable {
    public var totalBytes: UInt64
    public var usedBytes: UInt64

    public init(totalBytes: UInt64, usedBytes: UInt64) {
        self.totalBytes = totalBytes
        self.usedBytes = usedBytes
    }
}

/// Where a running scan is (DATA-NEEDS C2). Coalesced: a slow reader sees fewer events, never stale totals.
public struct DiskScanProgress: Sendable, Equatable {
    public enum Phase: String, Sendable, Equatable {
        /// Walking the folders.
        case scanning
        /// The walk is done; building the tree.
        case summarizing
    }

    public var phase: Phase
    /// Files, folders and other entries seen so far, including those skipped (other volumes, iCloud-only).
    public var entries: Int
    /// Bytes allocated by the files counted so far.
    public var allocatedBytes: UInt64
    /// The folder a worker just read. Inside a protected root (`DiskScanner.Options.protectedRoots`) it's the root's
    /// own path, never a path below it (DATA-NEEDS C3).
    public var currentFolder: String?

    public init(phase: Phase, entries: Int, allocatedBytes: UInt64, currentFolder: String?) {
        self.phase = phase
        self.entries = entries
        self.allocatedBytes = allocatedBytes
        self.currentFolder = currentFolder
    }
}

public enum DiskScanError: Error, Sendable, Equatable {
    /// The root couldn't be read at all (errno).
    case rootUnreadable(Int32)
    /// A worker couldn't turn iCloud materialization off for its thread, so the scan read nothing more.
    case materializationNotOff
}

/// What a scan's event stream carries. It ends after one of `finished`, `cancelled` or `failed`.
public enum DiskScanEvent: Sendable, Equatable {
    case progress(DiskScanProgress)
    case finished(DiskScanResult)
    case cancelled
    case failed(DiskScanError)
}
