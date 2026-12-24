import Darwin
import Foundation
import os

extension DiskScanResult {
    /// Apply confirmed removals to a snapshot. Folders have exact subtree counts.
    /// Loose files have no individual rows, so measure their parent's direct entries once.
    ///
    /// The snapshot may have been taken before or after a removal (a scan that overlapped Quick Clean), so a removed
    /// folder's row and subtree leave only when its path is known to be absent now. Anything at the path (the cleaned
    /// folder recreated by its app, whatever the scan saw of it), a symlink on the way to it, or a path that can't be
    /// read keeps the row as the snapshot has it until the next scan. A folder the snapshot lacks stays absent, and
    /// nothing is walked to find out: the check is one no-follow `fstatat` per path on an owned queue.
    ///
    /// A hard-linked file is counted in the first folder the scan found it in, so a removed subtree may hold the only
    /// counted copy of a file that still has a link elsewhere. Those bytes leave the tree and nothing else gains them;
    /// against a fresh volume reading they show as hidden space until the next scan, never in the wrong folder.
    @concurrent public func afterCleaning(_ changes: [CleanTarget.File]) async -> Self {
        guard root == "/", !changes.isEmpty else { return self }
        let signposter = OSSignposter(subsystem: "dev.whole", category: "QuickClean")
        let interval = signposter.beginInterval("Update disk tree", id: signposter.makeSignpostID())
        defer { signposter.endInterval("Update disk tree", interval) }
        var folders = Set<Int>()
        var parents = Set<Int>()
        for file in changes where !file.pathRedacted && file.path.hasPrefix("/") {
            if file.kind == "directory" {
                if let i = tree.index(of: file.path), i != 0 { folders.insert(i) }
            } else if file.kind == "file", let i = tree.index(of: (file.path as NSString).deletingLastPathComponent),
                i != 0
            {
                parents.insert(i)
            }
        }
        guard !folders.isEmpty || !parents.isEmpty else { return self }
        // The tree's own spelling of each path, so the check and the row name the same one.
        let presence = await Self.presence(of: Set(folders.union(parents).map { tree.path(of: $0) }))
        var removed = folders.filter { presence[tree.path(of: $0)] == .absent }
        var rows = tree.folders
        var stack = Array(removed)
        while let i = stack.popLast() {
            for child in rows[i].children where removed.insert(child).inserted { stack.append(child) }
        }
        func subtract(_ bytes: UInt64, _ files: Int, _ clones: Int, from index: Int?) {
            var next = index
            while let i = next {
                rows[i].allocatedBytes -= min(bytes, rows[i].allocatedBytes)
                rows[i].files -= min(files, rows[i].files)
                rows[i].clonedFiles -= min(clones, rows[i].clonedFiles)
                next = rows[i].parent
            }
        }
        for i in removed {
            let row = rows[i]
            guard let parent = row.parent, !removed.contains(parent) else { continue }
            subtract(row.allocatedBytes, row.files, row.clonedFiles, from: parent)
        }
        // A loose file's parent is walked only while it's a real folder reached through no symlink.
        for i in parents.subtracting(removed) where rows[i].isReadable {
            let path = tree.path(of: i)
            guard presence[path] == .folder else { continue }
            var options = DiskScanner.Options(workers: 1)
            options.background = true
            let scan = DiskScanner(options: options).start(root: path)
            for await event in scan.events {
                guard case .finished(let measured) = event, measured.root.utf8.elementsEqual(path.utf8),
                    measured.tree.root.isReadable, measured.hardLinkDuplicates == 0
                else { continue }
                let old = tree.filesHere(at: i)
                let new = measured.tree.filesHere(at: 0)
                guard new.files < old.files, new.allocatedBytes <= old.allocatedBytes else { continue }
                func directClones(_ tree: DiskTree, _ index: Int) -> Int {
                    let row = tree.folders[index]
                    return row.clonedFiles - row.children.reduce(0) { $0 + tree.folders[$1].clonedFiles }
                }
                subtract(
                    old.allocatedBytes - new.allocatedBytes, old.files - new.files,
                    max(0, directClones(tree, i) - directClones(measured.tree, 0)), from: i)
            }
        }
        guard !removed.isEmpty || rows != tree.folders else { return self }
        var map = Array(repeating: -1, count: rows.count)
        var count = 0
        for i in rows.indices where !removed.contains(i) { map[i] = count; count += 1 }
        var compact: [DiskFolder] = []
        compact.reserveCapacity(count)
        for i in rows.indices where map[i] >= 0 {
            var row = rows[i]
            row.parent = row.parent.map { map[$0] }
            row.children = row.children.compactMap { map[$0] >= 0 ? map[$0] : nil }
            compact.append(row)
        }
        var updated = self
        updated.fileNames = nil  // Parent IDs belong to the previous tree.
        updated.tree = DiskTree(folders: compact)
        updated.folders = compact.count
        updated.reclaimableBytes = nil
        return updated
    }

    enum Presence: Sendable { case absent, folder, other }

    /// The blocking checks run here, never on the Swift cooperative pool.
    private static let presenceQueue = DispatchQueue(label: "dev.whole.disk.after-clean", qos: .utility)

    /// What's at each path now, read with `fstatat(…, AT_SYMLINK_NOFOLLOW_ANY)`: a symlink in any component fails
    /// with `ELOOP` without being followed, and a `stat` never downloads an iCloud item. Only `ENOENT` or `ENOTDIR`
    /// (an ancestor is now a file) is `absent`; a real folder is `folder`; anything else (a symlink, a file, `ELOOP`,
    /// `EACCES`, …) is `other`.
    static func presence(of paths: Set<String>) async -> [String: Presence] {
        await withCheckedContinuation { continuation in
            presenceQueue.async {
                var found: [String: Presence] = [:]
                for path in paths {
                    var info = stat()
                    if fstatat(AT_FDCWD, path, &info, AT_SYMLINK_NOFOLLOW_ANY) == 0 {
                        found[path] = info.st_mode & S_IFMT == S_IFDIR ? .folder : .other
                    } else {
                        found[path] = errno == ENOENT || errno == ENOTDIR ? .absent : .other
                    }
                }
                continuation.resume(returning: found)
            }
        }
    }
}
