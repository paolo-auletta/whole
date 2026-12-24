import Foundation

/// An app or tool with caches Quick Clean can clear, as the popover lists it: one row and icon for all its rules.
///
/// Its name comes from the reviewed catalog, never from a path or a file, so a saved summary can give it too.
public struct CleanContributor: Sendable, Equatable, Identifiable {
    /// The app's bundle identifier, or the rule's id for a tool without an app.
    public var id: String
    public var name: String
    /// Finds the app's icon; nil for a command-line tool.
    public var bundleID: String?
    /// Counts what two rules share once, so the rows add up to the plan's total.
    public var bytes: UInt64
    /// Some of its items aren't in `bytes`.
    public var hasUnknownSizes = false
    /// The plan's items it stands for; empty from a summary, which can't be run.
    public var itemIDs: Set<String> = []
    /// Those of `itemIDs` an open app blocks: it has to quit, and the plan to be made again, before they can go.
    public var openItemIDs: Set<String> = []
    /// The bundle IDs of those apps. Empty from a summary.
    public var openApps: Set<String> = []
    /// An app it belongs to is open.
    public var isOpen = false
    /// What it's made of, largest first: an app's rules, or what a row of small ones stands for. Empty from a summary.
    public var parts: [Part] = []
    /// The newest of its items.
    public var changedAt: Date?

    public struct Part: Sendable, Equatable, Identifiable {
        public var id: String
        /// Without the app's name, which is right above it.
        public var name: String
        public var bytes: UInt64
        public var hasUnknownSizes = false

        public var size: String { CleanContributor.size(bytes, unknown: hasUnknownSizes) }
    }

    public var size: String { Self.size(bytes, unknown: hasUnknownSizes) }

    private static func size(_ bytes: UInt64, unknown: Bool) -> String {
        guard unknown else { return DiskFormat.bytes(bytes) }
        return bytes == 0 ? MonitorFormat.missing : "at least \(DiskFormat.bytes(bytes))"
    }

    /// The rules that belong to one app, by id. Everything else is named by its rule.
    static let apps: [String: (name: String, bundleID: String)] = {
        let web = (CleanRulePolicy.chromiumOwners + CleanRulePolicy.webCacheOwners).map {
            ($0.id, (name: $0.app, bundleID: $0.bundleID))
        }
        let xcode = (name: "Xcode", bundleID: "com.apple.dt.Xcode")
        let others = [
            ("vscode-cache", (name: "Visual Studio Code", bundleID: "com.microsoft.VSCode")),
            ("firefox-cache", (name: "Firefox", bundleID: "org.mozilla.firefox")),
            ("xcode-derived-data", xcode), ("xcode-products", xcode), ("xcode-cache", xcode),
            ("xcode-device-support", xcode),
        ]
        return Dictionary(web + others) { first, _ in first }
    }()

    /// Largest first, from the rules' eligible Safe bytes and, for a live plan, its Safe items.
    static func list(_ coverage: [CleanCoverage], items: [CleanPlanItem] = []) -> [CleanContributor] {
        let byRule = Dictionary(grouping: items, by: \.rule)
        var order: [String] = []
        var found: [String: CleanContributor] = [:]
        for entry in coverage {
            if let tier = entry.tier, tier != .safe { continue }
            if let disposal = entry.disposal, disposal != .delete { continue }
            let members = byRule[entry.rule] ?? []
            let bytes = entry.offeredSafeBytes
            guard bytes > 0 || !members.isEmpty else { continue }
            let app = apps[entry.rule]
            let name = app?.name ?? CleanSummaryPresentation.conciseRuleName(entry.name)
            let id = app?.bundleID ?? entry.rule
            guard !name.isEmpty else { continue }
            if found[id] == nil { order.append(id) }
            var row = found[id] ?? .init(id: id, name: name, bundleID: app?.bundleID, bytes: 0)
            row.bytes &+= bytes
            row.hasUnknownSizes = row.hasUnknownSizes || members.contains { $0.reclaimableBytes == nil }
            row.itemIDs.formUnion(members.map(\.id))
            let waiting = members.filter(\.waitsForQuit)
            row.openItemIDs.formUnion(waiting.map(\.id))
            row.openApps.formUnion(waiting.flatMap { $0.unblockedByQuitting ?? [] })
            row.isOpen = row.isOpen || !waiting.isEmpty || (entry.openAppSafeBytes ?? 0) > 0
            row.changedAt = (members.map(\.modifiedAt) + [row.changedAt]).compactMap(\.self).max()
            if !members.isEmpty {
                row.parts.append(
                    .init(
                        id: entry.rule, name: partName(entry.name, of: name), bytes: bytes,
                        hasUnknownSizes: members.contains { $0.reclaimableBytes == nil }))
            }
            found[id] = row
        }
        return largestFirst(
            order.compactMap { found[$0] }.map { row in
                var row = row
                row.parts = largestFirst(row.parts, by: \.bytes)
                return row
            }, by: \.bytes)
    }

    private static func largestFirst<Row>(_ rows: [Row], by bytes: (Row) -> UInt64) -> [Row] {
        rows.enumerated()
            .sorted { (bytes($1.element), $0.offset) < (bytes($0.element), $1.offset) }
            .map(\.element)
    }

    /// `Discord web cache` is Discord's `Web cache`.
    private static func partName(_ rule: String, of app: String) -> String {
        let rest = rule.hasPrefix(app + " ") ? String(rule.dropFirst(app.count + 1)) : rule
        return rest.prefix(1).uppercased() + rest.dropFirst()
    }

    /// Stands for the rows that didn't fit (`fitting`).
    public var isRest: Bool { id == Self.restID }
    static let restID = "others"

    /// At most `limit` rows: the smallest become one, so a short list still stands for everything it clears.
    public static func fitting(_ list: [CleanContributor], limit: Int) -> [CleanContributor] {
        guard limit > 1, list.count > limit else { return list }
        let rest = list[(limit - 1)...]
        return list.prefix(limit - 1) + [
            .init(
                id: restID, name: "\(DiskFormat.count(rest.count)) more", bundleID: nil,
                bytes: rest.reduce(0) { $0 &+ $1.bytes }, hasUnknownSizes: rest.contains(where: \.hasUnknownSizes),
                itemIDs: rest.reduce(into: []) { $0.formUnion($1.itemIDs) },
                openItemIDs: rest.reduce(into: []) { $0.formUnion($1.openItemIDs) },
                openApps: rest.reduce(into: []) { $0.formUnion($1.openApps) })
        ]
    }

    /// Below this a row isn't worth its own place in a full list.
    static let smallBytes: UInt64 = 1_000_000

    /// The whole list, with the ones too small to matter in one last row that names them. An unknown size isn't small.
    public static func foldingSmall(_ list: [CleanContributor]) -> [CleanContributor] {
        let small = list.filter { $0.bytes < smallBytes && !$0.hasUnknownSizes }
        guard small.count > 1, small.count < list.count else { return list }
        let ids = Set(small.map(\.id))
        return list.filter { !ids.contains($0.id) } + [
            .init(
                id: restID, name: "\(DiskFormat.count(small.count)) small ones",
                bytes: small.reduce(0) { $0 &+ $1.bytes },
                itemIDs: small.reduce(into: []) { $0.formUnion($1.itemIDs) },
                openItemIDs: small.reduce(into: []) { $0.formUnion($1.openItemIDs) },
                openApps: small.reduce(into: []) { $0.formUnion($1.openApps) },
                parts: small.map { .init(id: $0.id, name: $0.name, bytes: $0.bytes) },
                changedAt: small.compactMap(\.changedAt).max())
        ]
    }

    /// Each app a reviewed Safe guard names, by bundle ID, as the catalog names it: the rows' own apps and the other
    /// editions a rule also guards (`appsMatchTheShippedGuards` checks both against the shipped catalog).
    static let appNames: [String: String] = Dictionary(
        apps.values.map { ($0.bundleID, $0.name) } + [
            ("org.mozilla.firefoxdeveloperedition", "Firefox Developer Edition"),
            ("org.mozilla.nightly", "Firefox Nightly"),
        ]
    ) { first, _ in first }

    /// The bundle IDs of `rows`' open apps, each with the name to show for it: its reviewed guard's app, else the
    /// row's name.
    public static func openAppNames(_ rows: [CleanContributor]) -> [String: String] {
        rows.reduce(into: [:]) { names, row in
            for id in row.openApps where names[id] == nil { names[id] = appNames[id] ?? row.name }
        }
    }

    /// The names of `rows`' open apps, in the rows' order, each once.
    public static func openNames(_ rows: [CleanContributor]) -> [String] {
        let names = openAppNames(rows)
        return once(rows.flatMap { row in row.openApps.compactMap { names[$0] }.sorted() })
    }

    /// `names` without repeats, in their order.
    public static func once(_ names: [String]) -> [String] {
        var seen = Set<String>()
        return names.filter { seen.insert($0).inserted }
    }

    /// `Discord, Figma and Safari`, every one of them: what an app is asked to do is never `and 2 more`.
    public static func names(_ names: [String]) -> String {
        guard let last = names.last, names.count > 1 else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " and " + last
    }

    /// The size of all of `list` together.
    public static func total(_ list: [CleanContributor]) -> String {
        CleanContributor(
            id: "", name: "", bytes: list.reduce(0) { $0 &+ $1.bytes },
            hasUnknownSizes: list.contains(where: \.hasUnknownSizes)
        ).size
    }
}

#if DEBUG
    extension CleanContributor {
        /// Made-up caches of apps every Mac or developer may have, to try long lists and icon stacks. Nothing is read.
        public static func debugSamples(_ count: Int) -> [CleanContributor] {
            // Megabytes, from the largest part.
            let apps: [(String, String?, [(String, Double)])] = [
                ("Discord", "com.hnc.Discord", [("Web cache", 1_104), ("Cache", 273)]),
                ("Visual Studio Code", "com.microsoft.VSCode", [("Web cache", 806), ("Cache", 136)]),
                ("Figma", "com.figma.Desktop", [("Web cache", 815)]), ("npm packages", nil, [("npm packages", 640)]),
                (
                    "Xcode", "com.apple.dt.Xcode",
                    [("Derived data", 391), ("Old device support files", 142), ("Cache", 55)]
                ),
                ("Safari", "com.apple.Safari", [("Cache", 412)]), ("Obsidian", "md.obsidian", [("Web cache", 376)]),
                ("WhatsApp", "net.whatsapp.WhatsApp", [("Web cache", 341)]),
                ("Music", "com.apple.Music", [("Cache", 298)]),
                ("Google Chrome", "com.google.Chrome", [("Cache", 276)]),
                ("Podcasts", "com.apple.podcasts", [("Cache", 231)]),
                ("Helium", "net.imput.helium", [("Cache", 198)]), ("Maps", "com.apple.Maps", [("Cache", 164)]),
                ("Go builds", nil, [("Go builds", 143)]), ("Mail", "com.apple.mail", [("Cache", 121)]),
                ("News", "com.apple.news", [("Cache", 96)]), ("Photos", "com.apple.Photos", [("Cache", 84)]),
                ("TV", "com.apple.TV", [("Cache", 61)]), ("Freeform", "com.apple.freeform", [("Cache", 38)]),
                ("Books", "com.apple.iBooksX", [("Cache", 22)]), ("Stocks", "com.apple.stocks", [("Cache", 0.64)]),
                ("Weather", "com.apple.weather", [("Cache", 0.41)]), ("Home", "com.apple.Home", [("Cache", 0.096)]),
            ]
            let open: Set = ["Discord", "Figma", "Safari"]
            return apps.prefix(count).map { name, bundleID, parts in
                let id = bundleID ?? name
                let parts = parts.map { part, megabytes in
                    Part(id: part, name: part, bytes: UInt64(megabytes * 1_000_000))
                }
                return .init(
                    id: id, name: name, bundleID: bundleID, bytes: parts.reduce(0) { $0 + $1.bytes }, itemIDs: [id],
                    openItemIDs: open.contains(name) ? [id] : [],
                    openApps: open.contains(name) ? [id] : [], isOpen: open.contains(name), parts: parts,
                    changedAt: Date.now.addingTimeInterval(-86_400))
            }
        }
    }
#endif
