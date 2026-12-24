import Foundation

/// The reply to `disk.analyze` (`whole disk analyze`, docs/CLI.md): a scan's folders to a depth, biggest first, and its
/// counts. Built only from a scan with `ProtectedRoots`, so a protected root is one item with its size and nothing below.
public struct DiskAnalysis: Sendable, Equatable, Codable {
    /// Root allocation and direct entries outside child subtrees. Absent for protected or partial views.
    public var directFileBytes: UInt64?
    public var scanID: String?
    public var scanRoot: String?
    public var reused: Bool?
    /// The folder scanned, and its subfolders to `depth`.
    public var root: Item
    /// Levels of subfolders listed below `root`.
    public var depth: Int
    public var scannedAt: Date
    public var durationMs: Int
    /// Files and folders in the scan, hard links once. Folders inside protected roots aren't counted.
    public var files: Int
    public var folders: Int
    public var refusedFolders: Int
    public var failedReads: Int
    public var iCloudOnlyFiles: Int
    public var iCloudOnlyBytes: UInt64
    public var iCloudOnlyFolders: Int
    public var otherVolumes: Int
    public var hardLinkDuplicates: Int
    /// Only when `root` is a volume's mount point.
    public var volume: Volume?

    /// Storage evidence only. A matching layout never creates a cleanup candidate.
    public struct CacheFootprint: Sendable, Equatable, Codable {
        public let layout: String
        public let allocatedBytes: UInt64
    }

    public struct Item: Sendable, Equatable, Codable {
        /// The folder's name; for the root, its last path component (`/` for the volume root).
        public var name: String
        public var path: String
        public var allocatedBytes: UInt64
        /// A protected root: only its size is listed.
        public var isProtected: Bool
        /// Files below it, hard links once. Nil for a protected root.
        public var files: Int?
        /// False when some folder below it couldn't be read. For a protected root, false when Whole couldn't read the
        /// root itself (its size is then unknown, not zero), and nil otherwise: nothing inside it is reported here. The
        /// scan's counts and `reclaimableBytes` (null when part couldn't be read) still cover it as totals.
        public var complete: Bool?
        /// True when Whole couldn't open or list the folder itself (not allowed, as a protected root is without Full
        /// Disk Access, or another error): its size is unknown, not zero. Encoded only when true.
        public var unreadable: Bool
        /// Only when asked for: what deleting it would free, null when unknown (`.some(nil)`).
        public var reclaimableBytes: UInt64??
        /// Subfolders, biggest first. Nil at the depth limit and for a protected root.
        public var children: [Item]?
        /// Direct subfolders omitted by `--top`. Nil when none were omitted by the option.
        public var omittedChildren: Int?
        /// Its allocated bytes by category (`DiskCategory`'s raw values; only those with bytes), as the window's
        /// colors show them. Nil for a protected root (its parent's mix counts it). Extensible: a newer app may send a
        /// category this one doesn't know.
        public var categories: [String: UInt64]?

        public var cacheFootprint: CacheFootprint?

        public init(
            name: String, path: String, allocatedBytes: UInt64, isProtected: Bool, files: Int?, complete: Bool?,
            unreadable: Bool = false, reclaimableBytes: UInt64?? = nil, children: [Item]?,
            categories: [String: UInt64]? = nil, omittedChildren: Int? = nil
        ) {
            self.name = name
            self.path = path
            self.allocatedBytes = allocatedBytes
            self.isProtected = isProtected
            self.files = files
            self.complete = complete
            self.unreadable = unreadable
            self.reclaimableBytes = reclaimableBytes
            self.children = children
            self.omittedChildren = omittedChildren
            self.categories = categories
        }

        enum CodingKeys: String, CodingKey {
            case name, path, allocatedBytes, files, complete, unreadable, reclaimableBytes, children, categories
            case omittedChildren, cacheFootprint
            case isProtected = "protected"
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = try container.decode(String.self, forKey: .name)
            path = try container.decode(String.self, forKey: .path)
            allocatedBytes = try container.decode(UInt64.self, forKey: .allocatedBytes)
            isProtected = try container.decodeIfPresent(Bool.self, forKey: .isProtected) ?? false
            files = try container.decodeIfPresent(Int.self, forKey: .files)
            complete = try container.decodeIfPresent(Bool.self, forKey: .complete)
            unreadable = try container.decodeIfPresent(Bool.self, forKey: .unreadable) ?? false
            if container.contains(.reclaimableBytes) {
                reclaimableBytes = .some(try container.decodeIfPresent(UInt64.self, forKey: .reclaimableBytes))
            } else {
                reclaimableBytes = nil
            }
            children = try container.decodeIfPresent([Item].self, forKey: .children)
            omittedChildren = try container.decodeIfPresent(Int.self, forKey: .omittedChildren)
            cacheFootprint = try container.decodeIfPresent(CacheFootprint.self, forKey: .cacheFootprint)
            categories = try container.decodeIfPresent([String: UInt64].self, forKey: .categories)
        }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(name, forKey: .name)
            try container.encode(path, forKey: .path)
            try container.encode(allocatedBytes, forKey: .allocatedBytes)
            try container.encode(isProtected, forKey: .isProtected)
            try container.encodeIfPresent(files, forKey: .files)
            try container.encodeIfPresent(complete, forKey: .complete)
            if unreadable { try container.encode(true, forKey: .unreadable) }
            // Asked for but unknown is `null`; not asked for is omitted.
            if let reclaimableBytes { try container.encode(reclaimableBytes, forKey: .reclaimableBytes) }
            try container.encodeIfPresent(children, forKey: .children)
            try container.encodeIfPresent(omittedChildren, forKey: .omittedChildren)
            try container.encodeIfPresent(cacheFootprint, forKey: .cacheFootprint)
            try container.encodeIfPresent(categories, forKey: .categories)
        }
    }

    public struct Volume: Sendable, Equatable, Codable {
        public var totalBytes: UInt64
        public var usedBytes: UInt64
        /// Used on the volume but not found by the scan: snapshots, other volumes in the container, what the scan
        /// couldn't read. Zero when the scan found more than the volume reports used.
        public var hiddenBytes: UInt64

        public init(totalBytes: UInt64, usedBytes: UInt64, hiddenBytes: UInt64) {
            self.totalBytes = totalBytes
            self.usedBytes = usedBytes
            self.hiddenBytes = hiddenBytes
        }
    }

    /// The reply for `result` to `depth` levels below its root, each item with its mix of categories, by the rules
    /// with `~` as `home` (`DiskCategoryRules`).
    public init(_ result: DiskScanResult, depth: Int, home: String? = nil, top: Int? = nil) {
        self.init(Prepared(result, home: home), depth: depth, top: top, focus: 0)
    }

    /// Compute whole-tree metadata once even when several views use the same scan.
    struct Prepared: Sendable {
        let result: DiskScanResult
        let complete: [Bool]
        let categories: DiskCategoryMap
        let home: String?

        init(_ result: DiskScanResult, home: String?) {
            self.result = result
            self.home = home
            complete = result.tree.completeSubtrees()
            categories = DiskCategoryMap(result, home: home)
        }
    }

    init(_ prepared: Prepared, depth: Int, top: Int?, focus: Int) {
        let result = prepared.result
        let tree = result.tree
        let folders = tree.folders
        // A folder is complete when it and every folder below it could be read.
        let complete = prepared.complete
        let categories = prepared.categories

        func item(_ index: Int, name: String, level: Int) -> Item {
            let folder = folders[index]
            let path = tree.path(of: index)
            guard !folder.isProtected else {
                return Item(
                    name: name, path: path, allocatedBytes: folder.allocatedBytes, isProtected: true, files: nil,
                    complete: folder.isReadable ? nil : false, unreadable: folder.listingFailed, children: nil)
            }
            var children: [Item]?
            var omittedChildren: Int?
            if level < depth {
                let sorted = tree.childrenBySize(of: index)
                let listed = sorted.prefix(max(0, top ?? sorted.count))
                if listed.count < sorted.count { omittedChildren = sorted.count - listed.count }
                children = listed.map { item($0, name: folders[$0].name, level: level + 1) }
            }
            var row = Item(
                name: name, path: path, allocatedBytes: folder.allocatedBytes, isProtected: false, files: folder.files,
                complete: complete[index], unreadable: folder.listingFailed, children: children,
                categories: Self.json(categories.totals(of: index)), omittedChildren: omittedChildren)
            row.cacheFootprint = prepared.cacheFootprint(at: index, path: path)
            return row
        }

        root = item(focus, name: focus == 0 ? result.rootName : folders[focus].name, level: 0)
        if !root.isProtected && root.complete == true && !root.unreadable {
            directFileBytes = tree.filesHere(at: focus).allocatedBytes
        }
        self.depth = depth
        scannedAt = result.scannedAt
        let (seconds, attoseconds) = result.duration.components
        durationMs = Int(seconds) * 1000 + Int(attoseconds / 1_000_000_000_000_000)
        files = result.files
        self.folders = result.folders
        refusedFolders = result.refusedFolders
        failedReads = result.failedReads
        iCloudOnlyFiles = result.iCloudOnlyFiles
        iCloudOnlyBytes = result.iCloudOnlyBytes
        iCloudOnlyFolders = result.iCloudOnlyFolders
        otherVolumes = result.otherVolumes
        hardLinkDuplicates = result.hardLinkDuplicates
        volume = result.volume.map {
            Volume(totalBytes: $0.totalBytes, usedBytes: $0.usedBytes, hiddenBytes: result.hiddenBytes ?? 0)
        }
    }

    /// `{"developer": 120, "system": 80}`: only the categories with bytes.
    static func json(_ totals: DiskCategoryTotals) -> [String: UInt64] {
        Dictionary(uniqueKeysWithValues: totals.largestFirst.map { ($0.category.rawValue, $0.bytes) })
    }

    /// Every listed item's path, the root first, parents before their children.
    public var listedPaths: [String] {
        var paths: [String] = []
        func visit(_ item: Item) {
            paths.append(item.path)
            item.children?.forEach(visit)
        }
        visit(root)
        return paths
    }

    /// This reply with `reclaimableBytes` at its smallest (`0`) on every listed item, to check the reply's size before
    /// measuring. Not `uniqueKeysWithValues`: a folder changed during the scan can be listed twice under one path.
    func withSmallestReclaimable() -> DiskAnalysis {
        var smallest = self
        smallest.setReclaimable(Dictionary(listedPaths.map { ($0, .some(0)) }, uniquingKeysWith: { first, _ in first }))
        return smallest
    }

    /// Sets each listed item's `reclaimableBytes` from `values`, by path; a path missing from it gets `null`.
    public mutating func setReclaimable(_ values: [String: UInt64?]) {
        func fill(_ item: inout Item) {
            item.reclaimableBytes = .some(values[item.path] ?? nil)
            if item.children != nil {
                for index in item.children!.indices { fill(&item.children![index]) }
            }
        }
        fill(&root)
    }
}

/// A `progress` frame's `data` for `disk.analyze` (docs/CLI.md).
public struct DiskAnalyzeProgress: Sendable, Equatable, Codable {
    public enum Phase: String, Sendable, Equatable, Codable {
        /// Another analysis is running; this one starts when it ends.
        case waiting
        case scanning
        /// The walk is done; building the tree.
        case summarizing
        /// Reading what each listed item would free (`--reclaimable`).
        case reclaimable
    }

    public var phase: Phase
    /// Entries seen so far. In the `reclaimable` phase, in the item being measured.
    public var entries: Int
    /// Bytes allocated by the files counted so far. In the `reclaimable` phase, in the item being measured.
    public var allocatedBytes: UInt64
    /// The folder being read. Inside a protected root it's the root's path, never one below it. Null when there's
    /// none.
    public var currentPath: String?

    public init(phase: Phase, entries: Int = 0, allocatedBytes: UInt64 = 0, currentPath: String? = nil) {
        self.phase = phase
        self.entries = entries
        self.allocatedBytes = allocatedBytes
        self.currentPath = currentPath
    }

    enum CodingKeys: String, CodingKey { case phase, entries, allocatedBytes, currentPath }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // An unknown phase from a newer app reads as scanning, so the CLI can still show the counts.
        phase = (try? container.decode(Phase.self, forKey: .phase)) ?? .scanning
        entries = try container.decodeIfPresent(Int.self, forKey: .entries) ?? 0
        allocatedBytes = try container.decodeIfPresent(UInt64.self, forKey: .allocatedBytes) ?? 0
        currentPath = try container.decodeIfPresent(String.self, forKey: .currentPath)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(phase, forKey: .phase)
        try container.encode(entries, forKey: .entries)
        try container.encode(allocatedBytes, forKey: .allocatedBytes)
        try container.encode(currentPath, forKey: .currentPath)  // `null`, not omitted.
    }
}

extension DiskAnalysis.Prepared {
    // Use the already scanned children, including those omitted by --top. No extra reads.
    func cacheFootprint(at index: Int, path: String) -> DiskAnalysis.CacheFootprint? {
        guard let home, complete[index], path.hasPrefix(home + "/") else { return nil }
        let folders = result.tree.folders
        let folder = folders[index]
        let relative = path.dropFirst(home.count + 1)
        let support = relative.hasPrefix("Library/Application Support/")
        let caches = relative.hasPrefix("Library/Caches/")
        let xdg = relative.hasPrefix(".cache/")
        guard support || caches || xdg else { return nil }
        let parts = relative.split(separator: "/")
        let app = parts.count == 3 && support
        let session = parts.count == 4 && support && parts.last == "sessionData"
        let profile =
            (support || caches) && (4...6).contains(parts.count)
            && CleanTemplate.Placeholder.chromiumProfile.matches(String(parts[parts.count - 1]))
        if app || session || profile {
            // Only count extra shaders after the usual web leaves establish the layout.
            let evidence = folder.children.filter { CleanRulePolicy.webLeaves.contains(folders[$0].name) }
            let leaves =
                support && !profile
                ? folder.children.filter { CleanRulePolicy.electronLeaves.contains(folders[$0].name) }
                : evidence
            // A lone "Cache" is weak evidence. Require two different web cache directories.
            if evidence.count >= 2 && leaves.allSatisfy({ !folders[$0].isProtected && complete[$0] }) {
                let bytes = leaves.reduce(UInt64(0)) { $0 + folders[$1].allocatedBytes }
                return .init(layout: "chromium", allocatedBytes: bytes)
            }
        }
        if (caches && parts.count == 3) || (xdg && parts.count == 2) {
            return .init(layout: "cacheLocation", allocatedBytes: folder.allocatedBytes)
        }
        return nil
    }
}
