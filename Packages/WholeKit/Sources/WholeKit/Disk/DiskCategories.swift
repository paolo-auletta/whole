import Foundation

/// What a folder's space is for, close to the categories of macOS's Storage settings (docs/design/README.md, "Disk
/// analyzer"). Each folder of a scan has one, given by its path (`DiskCategoryRules`); its space can still be a mix,
/// when folders below it have another (`DiskCategoryMap.totals(of:)`).
public enum DiskCategory: String, CaseIterable, Sendable, Codable {
    /// Applications folders and `.app` bundles, and the data apps keep: their support files, containers, caches, saved
    /// state and web data in `~/Library` and `/Library`, their mail and messages, and their per-user caches and
    /// temporary files (`/private/var/folders`).
    case apps
    /// Documents, Desktop, Downloads, iCloud Drive and other cloud drives, and iPhone and iPad backups.
    case documents
    /// Pictures, Movies, Music.
    case media
    /// Xcode's data, package caches, toolchains and environments, and the dot-folders in the home folder.
    case developer
    /// macOS's own folders (`/System`, `/usr`, …), and the rest of `~/Library`, `/Library` and `/private`.
    case system
    /// Everything else: other users, `/Users/Shared`, the Trash, temporary files (`/private/tmp`), folders of your own.
    case other

    /// `Apps`, `Developer`: its name in a legend.
    public var name: String {
        switch self {
        case .apps: "Apps"
        case .documents: "Documents"
        case .media: "Media"
        case .developer: "Developer"
        case .system: "System"
        case .other: "Other"
        }
    }

    fileprivate var index: Int {
        switch self {
        case .apps: 0
        case .documents: 1
        case .media: 2
        case .developer: 3
        case .system: 4
        case .other: 5
        }
    }
}

/// Bytes by category: a folder's mix.
public struct DiskCategoryTotals: Sendable, Equatable {
    /// One category's share of the mix.
    public struct Part: Sendable, Equatable {
        public var category: DiskCategory
        public var bytes: UInt64

        public init(_ category: DiskCategory, _ bytes: UInt64) {
            self.category = category
            self.bytes = bytes
        }
    }

    /// By `DiskCategory.index`.
    private var values: [UInt64]

    public init() {
        values = Array(repeating: 0, count: DiskCategory.allCases.count)
    }

    /// All of `bytes` in one category.
    public init(_ category: DiskCategory, _ bytes: UInt64) {
        self.init()
        values[category.index] = bytes
    }

    public subscript(category: DiskCategory) -> UInt64 {
        get { values[category.index] }
        set { values[category.index] = newValue }
    }

    /// Every category's bytes together.
    public var total: UInt64 { values.reduce(0, +) }

    /// The categories with any bytes, largest first; ties in `DiskCategory`'s order, so it never changes between calls.
    public var largestFirst: [Part] {
        DiskCategory.allCases.filter { values[$0.index] > 0 }
            .sorted { a, b in values[a.index] != values[b.index] ? values[a.index] > values[b.index] : a.index < b.index
            }
            .map { Part($0, values[$0.index]) }
    }

    /// The order a bar draws them in: `largestFirst`, with System last, as Storage settings puts macOS's gray parts
    /// last, so the colored parts (`DiskCategoryRanking`) run unbroken from the largest.
    public var barOrder: [Part] {
        let parts = largestFirst
        return parts.filter { $0.category != .system } + parts.filter { $0.category == .system }
    }

    public static func + (lhs: Self, rhs: Self) -> Self {
        var sum = lhs
        sum += rhs
        return sum
    }

    public static func += (lhs: inout Self, rhs: Self) {
        for index in lhs.values.indices { lhs.values[index] += rhs.values[index] }
    }
}

/// Which color step each category takes, by size, as macOS's Storage settings colors its bar: the largest category
/// takes the first step of the sequence, the next the second, and so on, so the disk bar (largest first) always reads
/// as one gradient (docs/design/README.md, "Color"). System isn't ranked: it's always the gray, as macOS's own space
/// is in Storage settings. Made once from the scan root's mix, so the bar, every row's segments and the tips agree on
/// a category's color for that scan; categories with no bytes come last, in `DiskCategory`'s order.
public struct DiskCategoryRanking: Sendable, Equatable {
    /// The ranked categories, largest first: every category but System.
    public let order: [DiskCategory]

    /// How many steps the sequence has: one per category but System.
    public static let steps = DiskCategory.allCases.count - 1

    /// Without a scan: `DiskCategory`'s order.
    public static let standard = DiskCategoryRanking(DiskCategoryTotals())

    /// `totals` is the scan root's mix (`DiskCategoryMap.rootTotals`).
    public init(_ totals: DiskCategoryTotals) {
        let ranked = totals.largestFirst.map(\.category)
        order = (ranked + DiskCategory.allCases.filter { !ranked.contains($0) }).filter { $0 != .system }
    }

    /// The category's step, 0 for the largest; nil for System, which is always gray.
    public func step(_ category: DiskCategory) -> Int? {
        order.firstIndex(of: category)
    }
}

/// Which category a folder is, by its path. A folder takes its parent's category unless a rule names it (so
/// `~/Library/Developer` is Developer and `~/Library/Application Support` Apps while `~/Library` is System, and
/// `~/Library/Application Support/JetBrains` is Developer again); a `.app` bundle is Apps where it would otherwise be
/// Other or Documents (one in Downloads, not one Xcode built in DerivedData). Names are compared ignoring case, as
/// APFS does by default, and the data volume's `/System/Volumes/Data` spelling is taken as the usual one.
///
/// Rules are paths: from `/`, or from the home folder (`~`); `~/.*` is any dot-folder in the home folder. The most
/// specific rule wins. A path no rule reaches is Other.
public struct DiskCategoryRules: Sendable {
    /// One rule: the folder at `path` and everything below it, unless a more specific rule says otherwise.
    public struct Rule: Sendable, Equatable {
        public var path: String
        public var category: DiskCategory

        public init(_ path: String, _ category: DiskCategory) {
            self.path = path
            self.category = category
        }
    }

    /// The rules Whole uses, Developer's caches and environments by their usual places.
    public static let standard: [Rule] = {
        var rules: [Rule] = [
            Rule("/Applications", .apps), Rule("~/Applications", .apps),
            Rule("~/Documents", .documents), Rule("~/Desktop", .documents), Rule("~/Downloads", .documents),
            Rule("~/Library/Mobile Documents", .documents), Rule("~/Library/CloudStorage", .documents),
            // iPhone and iPad backups: the user's own data, kept by Finder.
            Rule("~/Library/Application Support/MobileSync", .documents),
            Rule("~/Pictures", .media), Rule("~/Movies", .media), Rule("~/Music", .media),
            Rule("/System", .system), Rule("/Library", .system), Rule("/private", .system), Rule("/usr", .system),
            Rule("/bin", .system), Rule("/sbin", .system), Rule("/cores", .system), Rule("/etc", .system),
            Rule("/var", .system), Rule("~/Library", .system),
            // Temporary files are the apps' and the user's, not macOS's (`/tmp` and `/var` are links into `/private`,
            // which a scan doesn't follow; their spellings are here for a path given by hand).
            Rule("/private/tmp", .other), Rule("/private/var/tmp", .other), Rule("/tmp", .other),
            Rule("/var/tmp", .other),
            // The Trash is a dot-folder, but not a developer's.
            Rule("~/.Trash", .other),
        ]
        // What apps keep in the Libraries: most of `~/Library` is theirs, not macOS's.
        let apps = [
            "~/Library/Application Support", "~/Library/Containers", "~/Library/Group Containers", "~/Library/Caches",
            "~/Library/Saved Application State", "~/Library/WebKit", "~/Library/HTTPStorages", "~/Library/Mail",
            "~/Library/Messages", "/Library/Application Support", "/Library/Caches",
            // Each user's per-app caches and temporary files (`confstr`'s `DARWIN_USER_CACHE_DIR` and `_TEMP_DIR`).
            "/private/var/folders", "/var/folders",
        ]
        rules += apps.map { Rule($0, .apps) }
        let developer = [
            "~/.*", "~/Developer", "~/go", "~/miniconda3", "~/anaconda3", "~/miniforge3", "~/Library/Developer",
            "~/Library/Android", "~/Library/pnpm", "~/Library/Containers/com.docker.docker",
            "~/Library/Group Containers/group.com.docker", "~/Library/Application Support/JetBrains",
            "/Library/Developer", "/opt", "/usr/local",
        ]
        let caches = [
            "Homebrew", "pip", "pypoetry", "CocoaPods", "org.swift.swiftpm", "com.apple.dt.Xcode", "Yarn", "pnpm",
            "node-gyp", "go-build", "ms-playwright", "typescript", "JetBrains", "bazel", "deno", "Cypress",
        ]
        rules += developer.map { Rule($0, .developer) }
        rules += caches.map { Rule("~/Library/Caches/" + $0, .developer) }
        return rules
    }()

    /// A node of the rules as a tree of path components, from `/`.
    fileprivate struct Node: Sendable {
        var category: DiskCategory?
        /// By lowercased name.
        var children: [String: Int] = [:]
        /// Any other name that starts with a dot (`~/.*`).
        var dotChild: Int?
    }

    fileprivate private(set) var nodes = [Node(category: nil)]

    /// `rules` with `~` as `home`; without a home folder, the rules from `~` are left out.
    public init(home: String?, rules: [Rule] = DiskCategoryRules.standard) {
        for rule in rules {
            var path = rule.path
            if path == "~" || path.hasPrefix("~/") {
                guard let home else { continue }
                path = home + path.dropFirst()
            }
            var node = 0
            for component in Self.components(path) {
                let isDot = component == ".*"
                if let next = isDot ? nodes[node].dotChild : nodes[node].children[component] {
                    node = next
                    continue
                }
                nodes.append(Node(category: nil))
                if isDot {
                    nodes[node].dotChild = nodes.count - 1
                } else {
                    nodes[node].children[component] = nodes.count - 1
                }
                node = nodes.count - 1
            }
            nodes[node].category = rule.category
        }
    }

    /// The lowercased components of an absolute path, without the data volume's firmlinked prefix. Split on the `/`
    /// byte: a name may start with a combining mark, which `Character`s would join to the slash before it, so a folder
    /// would take another category scanned directly than reached from its parent.
    static func components(_ path: String) -> [String] {
        var parts = path.lowercased().utf8.split(separator: UInt8(ascii: "/")).map {
            String(decoding: $0, as: UTF8.self)
        }
        if parts.starts(with: ["system", "volumes", "data"]) { parts.removeFirst(3) }
        return parts
    }

    /// Where the walk is after a folder: its category, and its node in the rules (nil once no rule goes deeper).
    fileprivate struct Step {
        var category: DiskCategory
        var node: Int?
    }

    /// Where every walk starts: the root's rule (`/`) when one is given, otherwise Other.
    fileprivate var start: Step { Step(category: nodes[0].category ?? .other, node: 0) }

    /// The step for a folder named `name` in a folder at `parent`.
    fileprivate func step(_ name: String, from parent: Step) -> Step {
        var step = Step(category: parent.category, node: nil)
        var named = false
        if let node = parent.node {
            let lowered = name.lowercased()
            // The `.` byte, not a `Character`: one would join the dot to a combining mark after it.
            let dotted = lowered.utf8.first == UInt8(ascii: ".")
            let next = nodes[node].children[lowered] ?? (dotted ? nodes[node].dotChild : nil)
            if let next {
                step.node = next
                if let category = nodes[next].category {
                    step.category = category
                    named = true
                }
            }
        }
        if !named, step.category == .other || step.category == .documents, Self.isAppBundle(name) {
            step.category = .apps
        }
        return step
    }

    /// The category of the folder at `path`, by itself (for one path; a tree is classified by `DiskCategoryMap`).
    public func category(of path: String) -> DiskCategory {
        Self.components(path).reduce(start) { step($1, from: $0) }.category
    }

    private static func isAppBundle(_ name: String) -> Bool {
        let utf8 = name.utf8
        guard utf8.count > 4 else { return false }
        let tail = utf8.suffix(4).map { $0 | 0x20 }  // ASCII lowercase; `.` (0x2e) is unchanged.
        return tail == Array(".app".utf8)
    }
}

/// Every folder of a scan's tree with its category, and the mix of categories its space is made of, computed once
/// from the tree with no disk reads (docs/design/README.md, "Disk analyzer").
///
/// A folder's own bytes (its allocated size less its subfolders') count in its category; its mix adds its subfolders'
/// mixes. Most folders hold one category all the way down, so only the mixed ones keep a mix of their own: the
/// ancestors of a folder in another category. Two passes over the tree, and a third over the mixed folders.
public struct DiskCategoryMap: Sendable, Equatable {
    private let tree: DiskTree
    /// By folder index, `DiskCategory.allCases` indices.
    private let categories: [UInt8]
    /// The folders whose subtree holds more than their own category.
    private let mixed: [Int: DiskCategoryTotals]

    /// `root` is the path of the tree's root (`DiskScanResult.root`).
    public init(tree: DiskTree, root: String, rules: DiskCategoryRules) {
        self.tree = tree
        let folders = tree.folders
        let all = DiskCategory.allCases
        var steps: [DiskCategoryRules.Step] = []
        steps.reserveCapacity(folders.count)
        // The root's own path walks the rules first: a scan of `~/Library/Developer` is Developer.
        steps.append(
            DiskCategoryRules.components(root).reduce(rules.start) { rules.step($1, from: $0) })
        for index in folders.indices.dropFirst() {
            steps.append(rules.step(folders[index].name, from: steps[folders[index].parent!]))
        }
        let categories = steps.map { UInt8(all.firstIndex(of: $0.category)!) }
        self.categories = categories

        // A folder is uniform when everything with space below it is its own category. A child's index is above its
        // parent's, so one pass from the end settles every subtree before its parent.
        var uniform = Array(repeating: true, count: folders.count)
        for index in stride(from: folders.count - 1, through: 1, by: -1) {
            let parent = folders[index].parent!
            if !uniform[index] || (categories[index] != categories[parent] && folders[index].allocatedBytes > 0) {
                uniform[parent] = false
            }
        }
        var mixed: [Int: DiskCategoryTotals] = [:]
        for index in stride(from: folders.count - 1, through: 0, by: -1) where !uniform[index] {
            let folder = folders[index]
            var totals = DiskCategoryTotals()
            var childBytes: UInt64 = 0
            for child in folder.children {
                childBytes += folders[child].allocatedBytes
                totals +=
                    mixed[child]
                    ?? DiskCategoryTotals(all[Int(categories[child])], folders[child].allocatedBytes)
            }
            let own = folder.allocatedBytes > childBytes ? folder.allocatedBytes - childBytes : 0
            totals[all[Int(categories[index])]] += own
            mixed[index] = totals
        }
        self.mixed = mixed
    }

    /// The scan's map, with `~` as `home` (nil leaves out the rules from the home folder).
    public init(_ result: DiskScanResult, home: String?) {
        self.init(tree: result.tree, root: result.root, rules: DiskCategoryRules(home: home))
    }

    /// The folder's own category, by its path.
    public func category(of index: Int) -> DiskCategory {
        DiskCategory.allCases[Int(categories[index])]
    }

    /// What the folder's space is made of: its allocated bytes by category.
    public func totals(of index: Int) -> DiskCategoryTotals {
        mixed[index] ?? DiskCategoryTotals(category(of: index), tree.folders[index].allocatedBytes)
    }

    /// What most of the folder's space is: its own category when its subtree is all one, otherwise its mix's largest
    /// (ties in `DiskCategory`'s order). The sunburst's arc color (`DiskSunburst`).
    public func dominantCategory(of index: Int) -> DiskCategory {
        mixed[index]?.largestFirst.first?.category ?? category(of: index)
    }

    /// The scan's whole mix: the root's.
    public var rootTotals: DiskCategoryTotals { totals(of: 0) }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.categories == rhs.categories && lhs.mixed == rhs.mixed && lhs.tree == rhs.tree
    }
}

/// The disk bar's used space by category, from the last scan: what the bar's used segments show (docs/design/README.md,
/// "Disk analyzer"). Used space the scan didn't cover is one quiet gray part of its own, never put in a category: the
/// space a scan of the whole disk didn't find (`hidden`: snapshots, other volumes in the container, what couldn't be
/// read), or the rest of the disk after a scan of one folder (`notScanned`; the window scans the startup disk, so only
/// a debug scan of the home folder shows it).
public struct DiskUsedBreakdown: Sendable, Equatable {
    public enum Uncovered: Sendable, Equatable {
        /// The scan covered one folder, not the volume's root: the rest of the disk wasn't scanned.
        case notScanned
        /// The scan covered the whole disk: the rest is hidden from it.
        case hidden

        /// `Not scanned`, `Hidden`: its name in a legend.
        public var name: String {
            switch self {
            case .notScanned: "Not scanned"
            case .hidden: "Hidden"
            }
        }
    }

    /// The categories in `DiskCategoryTotals.barOrder` (largest first, System last), scaled down together when the scan found more than is used now (files deleted
    /// since, or purgeable files the bar shows apart).
    public var parts: [DiskCategoryTotals.Part]
    /// Used but not in any category: zero when the scan found at least what's used.
    public var uncoveredBytes: UInt64
    public var uncovered: Uncovered

    /// `totals` (the scan root's mix) against `usedBytes` (the bar's used space). `wholeDisk` when the scan was of the
    /// volume's root.
    public init(_ totals: DiskCategoryTotals, usedBytes: UInt64, wholeDisk: Bool) {
        uncovered = wholeDisk ? .hidden : .notScanned
        let found = totals.total
        guard found > usedBytes, found > 0 else {
            parts = totals.barOrder
            uncoveredBytes = usedBytes - found
            return
        }
        let scale = Double(usedBytes) / Double(found)
        parts = totals.barOrder.map { .init($0.category, UInt64((Double($0.bytes) * scale).rounded(.down))) }
            .filter { $0.bytes > 0 }
        uncoveredBytes = 0
    }

    /// The bytes of each part in the bar's order: the categories, then the uncovered space.
    public var bytes: [UInt64] { parts.map(\.bytes) + [uncoveredBytes] }

    /// How many of the bar's `used` segments each part takes, in `bytes`' order: in proportion, adding up to `used`,
    /// and at least one for any part with bytes while there are segments to go around (as the bar's used, purgeable
    /// and free).
    public func segments(_ used: Int) -> [Int] {
        MonitorGauge.parts(bytes, segments: used, atLeastOne: true)
    }
}
