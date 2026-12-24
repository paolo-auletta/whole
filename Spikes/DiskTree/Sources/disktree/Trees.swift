// The two tree layouts measured: today's DiskFolder/DiskTree (a faithful copy of WholeKit's struct and its summarize
// step) and a compact struct-of-arrays arena with names in one UTF-8 buffer.

import Darwin
import Foundation

// MARK: - (a) Today's layout

/// Same stored properties, in the same order, as WholeKit's `DiskFolder`.
struct DiskFolder {
    var name: String
    var parent: Int?
    var children: [Int]
    var allocatedBytes: UInt64
    var files: Int
    var clonedFiles: Int
    var isReadable: Bool
    var isProtected: Bool
    var listingFailed: Bool

    init(name: String, parent: Int?) {
        self.name = name
        self.parent = parent
        children = []
        allocatedBytes = 0
        files = 0
        clonedFiles = 0
        isReadable = true
        isProtected = false
        listingFailed = false
    }
}

/// WholeKit's `summarize`, minus cancellation and the reclaimable sum.
func summarizeStrings(root: String, outputs: [WorkerOutput], folderCount: Int) -> [DiskFolder] {
    var folders = [DiskFolder](repeating: DiskFolder(name: "", parent: nil), count: folderCount)
    folders[0].name = root
    for output in outputs {
        for record in output.folderRecords {
            folders[record.id].name = record.name
            folders[record.id].parent = record.parent
        }
        for record in output.contentRecords {
            folders[record.id].allocatedBytes += record.bytes
            folders[record.id].files += record.files
            folders[record.id].clonedFiles += record.clonedFiles
            folders[record.id].isReadable = folders[record.id].isReadable && record.isReadable
            folders[record.id].listingFailed = folders[record.id].listingFailed || record.listingFailed
        }
    }
    for id in 1..<max(folderCount, 1) {
        folders[folders[id].parent!].children.append(id)
    }
    for id in stride(from: folderCount - 1, through: 1, by: -1) {
        let child = folders[id]
        let parent = child.parent!
        folders[parent].allocatedBytes += child.allocatedBytes
        folders[parent].files += child.files
        folders[parent].clonedFiles += child.clonedFiles
    }
    return folders
}

/// Heap bytes of the folders array, out-of-line names (a native Swift String keeps up to 15 UTF-8 bytes inline on
/// 64-bit) and children arrays (32-byte header + 8 bytes per slot of capacity), rounded as malloc rounds.
func computedBytes(_ folders: [DiskFolder]) -> (total: Int, array: Int, names: Int, children: Int) {
    let array = folders.capacity * MemoryLayout<DiskFolder>.stride
    var names = 0
    var children = 0
    for f in folders {
        let count = f.name.utf8.count
        if count > 15 { names += malloc_good_size(32 + count + 1) }
        if f.children.capacity > 0 { children += malloc_good_size(32 + 8 * f.children.capacity) }
    }
    return (array + names + children, array, names, children)
}

// MARK: - (b, c, d) The arena

/// Folders as parallel arrays indexed by folder id (0 is the root), children as a first-child/next-sibling list, names
/// as offset + length into `names`. Kept files: parallel arrays, each folder's contiguous (`fileStart`, `fileCount`).
struct Arena {
    var root: String
    var policy: FilePolicy

    // Per folder.
    var parent: [UInt32] = []
    var firstChild: [UInt32] = []
    var nextSibling: [UInt32] = []
    var nameOffset: [UInt32] = []
    var nameLength: [UInt16] = []
    var flags: [UInt8] = []
    /// The folder's own file id, so a relist can tell a folder replaced under the same name.
    var fileID: [UInt64] = []
    /// Subtree totals.
    var allocated: [UInt64] = []
    var files: [UInt32] = []
    var clonedFiles: [UInt32] = []
    /// Files directly inside (the "N smaller files" row, and the base for an incremental update).
    var ownBytes: [UInt64] = []
    var ownFiles: [UInt32] = []
    /// Kept files, only when the policy keeps any.
    var fileStart: [UInt32] = []
    var fileCount: [UInt32] = []

    var names: [UInt8] = []

    // Per kept file.
    var fileAllocated: [UInt64] = []
    var fileNameOffset: [UInt32] = []
    var fileNameLength: [UInt16] = []
    var fileFlags: [UInt8] = []

    var count: Int { parent.count }

    init(root: String, policy: FilePolicy) {
        self.root = root
        self.policy = policy
    }

    static func build(
        root: String, rootFileID: UInt64, outputs: [WorkerOutput], folderCount n: Int, policy: FilePolicy
    ) -> Arena {
        var a = Arena(root: root, policy: policy)
        a.parent = [UInt32](repeating: noNode, count: n)
        a.firstChild = [UInt32](repeating: noNode, count: n)
        a.nextSibling = [UInt32](repeating: noNode, count: n)
        a.nameOffset = [UInt32](repeating: 0, count: n)
        a.nameLength = [UInt16](repeating: 0, count: n)
        a.flags = [UInt8](repeating: 0, count: n)
        a.fileID = [UInt64](repeating: 0, count: n)
        a.ownBytes = [UInt64](repeating: 0, count: n)
        a.ownFiles = [UInt32](repeating: 0, count: n)
        a.clonedFiles = [UInt32](repeating: 0, count: n)
        if !policy.none {
            a.fileStart = [UInt32](repeating: 0, count: n)
            a.fileCount = [UInt32](repeating: 0, count: n)
        }
        a.fileID[0] = rootFileID
        a.names.reserveCapacity(outputs.reduce(0) { $0 + $1.names.count })
        let totalFiles = outputs.reduce(0) { $0 + $1.fileAllocated.count }
        a.fileAllocated.reserveCapacity(totalFiles)
        a.fileNameOffset.reserveCapacity(totalFiles)
        a.fileNameLength.reserveCapacity(totalFiles)
        a.fileFlags.reserveCapacity(totalFiles)
        for out in outputs {
            let nameBase = UInt32(a.names.count)
            let fileBase = UInt32(a.fileAllocated.count)
            a.names.append(contentsOf: out.names)
            for f in out.arenaFolders {
                let id = Int(f.id)
                a.parent[id] = f.parent
                a.nameOffset[id] = nameBase + f.nameOffset
                a.nameLength[id] = f.nameLength
                a.fileID[id] = f.fileID
            }
            for c in out.arenaContents {
                let id = Int(c.id)
                a.ownBytes[id] += c.ownBytes
                a.ownFiles[id] += c.ownFiles
                a.clonedFiles[id] += c.clonedFiles
                a.flags[id] |= c.flags
                if !policy.none {
                    a.fileStart[id] = fileBase + c.fileStart
                    a.fileCount[id] = c.fileCount
                }
            }
            a.fileAllocated.append(contentsOf: out.fileAllocated)
            a.fileNameLength.append(contentsOf: out.fileNameLength)
            a.fileFlags.append(contentsOf: out.fileFlags)
            for o in out.fileNameOffset { a.fileNameOffset.append(nameBase + o) }
        }
        // Children in id order; a child's id is always above its parent's, so one pass down sums the subtrees.
        for id in stride(from: n - 1, through: 1, by: -1) {
            let p = Int(a.parent[id])
            a.nextSibling[id] = a.firstChild[p]
            a.firstChild[p] = UInt32(id)
        }
        a.allocated = a.ownBytes
        a.files = a.ownFiles
        for id in stride(from: n - 1, through: 1, by: -1) {
            let p = Int(a.parent[id])
            a.allocated[p] += a.allocated[id]
            a.files[p] += a.files[id]
            a.clonedFiles[p] += a.clonedFiles[id]
        }
        return a
    }

    /// Bytes held by the arrays (capacity × element size; malloc rounding aside).
    var memoryBytes: (total: Int, folders: Int, names: Int, files: Int) {
        func bytes<T>(_ a: [T]) -> Int { a.capacity * MemoryLayout<T>.stride }
        let folders =
            bytes(parent) + bytes(firstChild) + bytes(nextSibling) + bytes(nameOffset) + bytes(nameLength)
            + bytes(flags) + bytes(fileID) + bytes(allocated) + bytes(files) + bytes(clonedFiles) + bytes(ownBytes)
            + bytes(ownFiles) + bytes(fileStart) + bytes(fileCount)
        let filesBytes = bytes(fileAllocated) + bytes(fileNameOffset) + bytes(fileNameLength) + bytes(fileFlags)
        let namesBytes = bytes(names)
        return (folders + filesBytes + namesBytes, folders, namesBytes, filesBytes)
    }

    func name(_ id: Int) -> String {
        if id == 0 { return root }
        let o = Int(nameOffset[id])
        return String(decoding: names[o..<o + Int(nameLength[id])], as: UTF8.self)
    }

    func fileName(_ j: Int) -> String {
        let o = Int(fileNameOffset[j])
        return String(decoding: names[o..<o + Int(fileNameLength[j])], as: UTF8.self)
    }

    func nameBytes(_ id: Int) -> ArraySlice<UInt8> {
        let o = Int(nameOffset[id])
        return names[o..<o + Int(nameLength[id])]
    }

    func relativePath(_ id: Int) -> String {
        var parts: [String] = []
        var c = id
        while c != 0 {
            parts.append(name(c))
            c = Int(parent[c])
        }
        return parts.reversed().joined(separator: "/")
    }

    func path(_ id: Int) -> String {
        let rel = relativePath(id)
        return rel.isEmpty ? root : (root.hasSuffix("/") ? root : root + "/") + rel
    }

    func child(of node: Int, named name: some Collection<UInt8>) -> Int? {
        var c = firstChild[node]
        while c != noNode {
            if nameBytes(Int(c)).elementsEqual(name) { return Int(c) }
            c = nextSibling[Int(c)]
        }
        return nil
    }

    /// The folder at `relative` ("a/b"; "" is the root), nil when the tree doesn't have it.
    func lookup(_ relative: String) -> Int? {
        var node = 0
        for part in relative.utf8.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: true) {
            guard let next = child(of: node, named: part) else { return nil }
            node = next
        }
        return node
    }
}
