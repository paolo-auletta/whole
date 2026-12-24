// Part B2: an incremental update of the arena from FSEvents' changed directories: re-list each changed folder, fix its
// own totals and push the difference up to the root, drop subfolders that are gone (or replaced: another file id under
// the same name), and scan new ones whole.

import Darwin
import Foundation

struct Listing {
    var listed = false
    var readable = false
    var ownBytes: UInt64 = 0
    var ownFiles: UInt32 = 0
    var clonedFiles: UInt32 = 0
    var subfolders: [([UInt8], UInt64)] = []
    var files: [PendingFile] = []
    var names: [UInt8] = []
}

/// One folder, not recursive, on the calling thread (which must have materialization off). Hard links: a fresh set,
/// so a hard-linked file counts once per listing (see Caveats).
func listFolder(_ path: String, expectedFileID: UInt64?, device: Int32) -> Listing {
    let reader = Reader()
    defer { reader.free() }
    var stats = Stats()
    var l = Listing()
    let (listed, readable) = reader.read(
        path: path, expectedFileID: expectedFileID, device: device, links: LinkSet(), stats: &stats,
        folder: { cName, entry in
            let length = strlen(cName)
            let name = cName.withMemoryRebound(to: UInt8.self, capacity: length) {
                Array(UnsafeBufferPointer(start: $0, count: length))
            }
            l.subfolders.append((name, entry.fileid))
        },
        file: { entry in
            l.ownBytes += entry.allocsize
            l.ownFiles += 1
            let flags: UInt8 = entry.extflags & UInt64(EF_MAY_SHARE_BLOCKS) != 0 ? fileFlagCloned : 0
            if flags != 0 { l.clonedFiles += 1 }
            guard let cName = entry.name else { return }
            let length = strlen(cName)
            let offset = UInt32(l.names.count)
            cName.withMemoryRebound(to: UInt8.self, capacity: length) {
                l.names.append(contentsOf: UnsafeBufferPointer(start: $0, count: length))
            }
            l.files.append(PendingFile(size: entry.allocsize, nameOffset: offset, nameLength: UInt16(length), flags: flags))
        },
        batch: {})
    l.listed = listed
    l.readable = readable
    return l
}

/// Biggest first, then by name, so the top K is the same whatever order the folder was listed in.
func sortForRanking(_ files: inout [PendingFile], names: [UInt8]) {
    files.sort { a, b in
        if a.size != b.size { return a.size > b.size }
        return names[Int(a.nameOffset)..<Int(a.nameOffset) + Int(a.nameLength)].lexicographicallyPrecedes(
            names[Int(b.nameOffset)..<Int(b.nameOffset) + Int(b.nameLength)])
    }
}

struct ApplyStats {
    var relisted = 0
    var subtreesRescanned = 0
    var dropped = 0
    var grafted = 0
    var missing = 0
    var fullRescan = false
    var seconds = 0.0
}

extension Arena {
    /// Adds a difference to `node` and every ancestor.
    mutating func propagate(_ node: Int, bytes: Int64, files f: Int64, cloned: Int64) {
        var c = node
        while true {
            allocated[c] = UInt64(Int64(allocated[c]) + bytes)
            files[c] = UInt32(Int64(files[c]) + f)
            clonedFiles[c] = UInt32(Int64(clonedFiles[c]) + cloned)
            if c == 0 { break }
            c = Int(parent[c])
        }
    }

    /// Unlinks a subtree, takes its totals off its ancestors and marks it removed (its slots are garbage until the
    /// arena is compacted).
    mutating func detach(_ node: Int) {
        let p = Int(parent[node])
        if firstChild[p] == UInt32(node) {
            firstChild[p] = nextSibling[node]
        } else {
            var c = Int(firstChild[p])
            while nextSibling[c] != UInt32(node) { c = Int(nextSibling[c]) }
            nextSibling[c] = nextSibling[node]
        }
        propagate(p, bytes: -Int64(allocated[node]), files: -Int64(files[node]), cloned: -Int64(clonedFiles[node]))
        var stack = [node]
        while let n = stack.popLast() {
            flags[n] |= folderRemoved
            var c = firstChild[n]
            while c != noNode {
                stack.append(Int(c))
                c = nextSibling[Int(c)]
            }
        }
        parent[node] = noNode
        nextSibling[node] = noNode
    }

    /// Appends a freshly scanned subtree under `p` as `name`.
    mutating func graft(_ sub: Arena, under p: Int, name: [UInt8]) {
        let base = UInt32(count)
        let nameBase = UInt32(names.count)
        names.append(contentsOf: sub.names)
        let rootName = UInt32(names.count)
        names.append(contentsOf: name)
        let fileBase = UInt32(fileAllocated.count)
        func remap(_ v: UInt32) -> UInt32 { v == noNode ? noNode : base + v }
        for k in 0..<sub.count {
            parent.append(k == 0 ? UInt32(p) : base + sub.parent[k])
            firstChild.append(remap(sub.firstChild[k]))
            nextSibling.append(k == 0 ? noNode : remap(sub.nextSibling[k]))
            nameOffset.append(k == 0 ? rootName : nameBase + sub.nameOffset[k])
            nameLength.append(k == 0 ? UInt16(name.count) : sub.nameLength[k])
            flags.append(sub.flags[k])
            fileID.append(sub.fileID[k])
            allocated.append(sub.allocated[k])
            files.append(sub.files[k])
            clonedFiles.append(sub.clonedFiles[k])
            ownBytes.append(sub.ownBytes[k])
            ownFiles.append(sub.ownFiles[k])
            if !policy.none {
                fileStart.append(fileBase + sub.fileStart[k])
                fileCount.append(sub.fileCount[k])
            }
        }
        fileAllocated.append(contentsOf: sub.fileAllocated)
        fileNameLength.append(contentsOf: sub.fileNameLength)
        fileFlags.append(contentsOf: sub.fileFlags)
        for o in sub.fileNameOffset { fileNameOffset.append(nameBase + o) }
        nextSibling[Int(base)] = firstChild[p]
        firstChild[p] = base
        propagate(p, bytes: Int64(allocated[Int(base)]), files: Int64(files[Int(base)]), cloned: Int64(clonedFiles[Int(base)]))
    }

    /// Re-lists one folder and reconciles it.
    mutating func relist(_ node: Int, device: Int32, checkIdentity: Bool, threads: Int, stats: inout ApplyStats) {
        let path = self.path(node)
        var l = listFolder(path, expectedFileID: fileID[node], device: device)
        guard l.listed else {
            // Gone or replaced since: its parent changed too, and the parent's relist reconciles it.
            stats.missing += 1
            return
        }
        stats.relisted += 1
        // The folder's own cloned count isn't stored: it's the subtree's minus the children's.
        var childCloned: UInt32 = 0
        var k = firstChild[node]
        while k != noNode {
            childCloned += clonedFiles[Int(k)]
            k = nextSibling[Int(k)]
        }
        propagate(
            node, bytes: Int64(l.ownBytes) - Int64(ownBytes[node]), files: Int64(l.ownFiles) - Int64(ownFiles[node]),
            cloned: Int64(l.clonedFiles) - Int64(clonedFiles[node] - childCloned))
        ownBytes[node] = l.ownBytes
        ownFiles[node] = l.ownFiles
        flags[node] = l.readable ? 0 : folderUnreadable
        if !policy.none {
            sortForRanking(&l.files, names: l.names)
            fileStart[node] = UInt32(fileAllocated.count)
            var kept: UInt32 = 0
            for (rank, f) in l.files.enumerated() where policy.keeps(rank: rank, size: f.size) {
                fileNameOffset.append(UInt32(names.count))
                names.append(contentsOf: l.names[Int(f.nameOffset)..<Int(f.nameOffset) + Int(f.nameLength)])
                fileNameLength.append(f.nameLength)
                fileAllocated.append(f.size)
                fileFlags.append(f.flags)
                kept += 1
            }
            fileCount[node] = kept
        }
        var existing: [[UInt8]: Int] = [:]
        var c = firstChild[node]
        while c != noNode {
            existing[Array(nameBytes(Int(c)))] = Int(c)
            c = nextSibling[Int(c)]
        }
        let prefix = path.hasSuffix("/") ? path : path + "/"
        for (name, id) in l.subfolders {
            if let old = existing.removeValue(forKey: name) {
                if !checkIdentity || fileID[old] == id { continue }
                detach(old)
                stats.dropped += 1
            }
            let (sub, _) = scanArena(
                root: prefix + String(decoding: name, as: UTF8.self), policy: policy, threads: threads)
            graft(sub, under: node, name: name)
            stats.grafted += 1
        }
        for (_, old) in existing {
            detach(old)
            stats.dropped += 1
        }
    }

    mutating func rescanSubtree(_ node: Int, threads: Int) {
        let p = Int(parent[node])
        let name = Array(nameBytes(node))
        let path = self.path(node)
        detach(node)
        let (sub, _) = scanArena(root: path, policy: policy, threads: threads)
        graft(sub, under: p, name: name)
    }

    /// Relative path → the folder's totals and kept files, for every folder reachable from the root.
    func folderMap() -> [String: String] {
        var map: [String: String] = [:]
        var stack: [(Int, String)] = [(0, "")]
        while let (n, rel) = stack.popLast() {
            var kept: [String] = []
            if !policy.none {
                let s = Int(fileStart[n])
                for j in s..<s + Int(fileCount[n]) { kept.append("\(fileName(j)):\(fileAllocated[j])") }
                kept.sort()
            }
            map[rel] =
                "alloc=\(allocated[n]) files=\(files[n]) own=\(ownBytes[n])/\(ownFiles[n]) flags=\(flags[n]) kept=[\(kept.joined(separator: ","))]"
            var c = firstChild[n]
            while c != noNode {
                let childName = name(Int(c))
                stack.append((Int(c), rel.isEmpty ? childName : rel + "/" + childName))
                c = nextSibling[Int(c)]
            }
        }
        return map
    }
}

func compareTrees(_ x: Arena, _ y: Arena) -> (mismatched: Int, onlyInFirst: Int, onlyInSecond: Int, examples: [String]) {
    let a = x.folderMap()
    let b = y.folderMap()
    var mismatched = 0
    var onlyA = 0
    var examples: [String] = []
    for (k, v) in a {
        guard let w = b[k] else {
            onlyA += 1
            if examples.count < 6 { examples.append("only in first: \(k.isEmpty ? "." : k)") }
            continue
        }
        if v != w {
            mismatched += 1
            if examples.count < 6 { examples.append("\(k.isEmpty ? "." : k): \(v)  vs  \(w)") }
        }
    }
    let onlyB = b.keys.filter { a[$0] == nil }.count
    return (mismatched, onlyA, onlyB, examples)
}
