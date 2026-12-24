import Foundation

/// Decides what a plan selects, from what was found. Pure: no file system, no clock.
///
/// The rules it protects: an outer item never takes something the user kept, anything unknown blocks, Safe never
/// contains Review, and each byte counts once.
struct CleanPlanResolver {
    /// A `reportOnly` rule's row.
    struct Information {
        let rule: CleanRule
        let total: CleanInformation
    }

    /// Places where something may have been missed. Exact paths are indexed: a rule can leave out thousands.
    struct Gaps {
        private var exact: Set<String> = []
        private var above: Set<String> = []
        private var patterns: [CleanTemplate] = []
        private let home: String

        init(home: String) { self.home = home }

        mutating func add(path: String) {
            let key = DeletionPolicy.key(path)
            guard exact.insert(key).inserted else { return }
            above.formUnion(CleanObject.ancestors(of: key))
        }

        mutating func add(_ template: CleanTemplate) {
            if template.placeholders.isEmpty {
                add(path: template.sample(home: home))
            } else {
                patterns.append(template)
            }
        }

        /// Something missed could be this object, in it, or around it.
        func overlap(_ object: CleanObject) -> Bool {
            if exact.contains(object.key) || above.contains(object.key) { return true }
            if CleanObject.ancestors(of: object.key).contains(where: exact.contains) { return true }
            guard !patterns.isEmpty else { return false }
            let parts = object.candidate.path.dropFirst(home.count).split(separator: "/")
            let path = CleanTemplate(components: parts.map { .literal(String($0)) })
            return patterns.contains { $0.overlaps(path) }
        }
    }

    struct Selected {
        /// Index of the object, and of everything merged into it.
        let object: Int
        let nested: [Int]
    }

    private(set) var objects: [CleanObject]
    /// The objects inside each one, at any depth, by path.
    private let inside: [[Int]]
    /// Files elsewhere that are the same file as one in this folder, through a hard link.
    private let linked: [[Int]]
    private let containers: [[Int]]

    /// `objects` are distinct paths. Blocks for dismissals, reading, size and the Trash are already on them.
    init(_ objects: [CleanObject]) {
        self.objects = objects
        let index = Dictionary(uniqueKeysWithValues: objects.indices.map { (objects[$0].key, $0) })
        containers = objects.map { CleanObject.ancestors(of: $0.key).compactMap { index[$0] } }
        var inside = Array(repeating: [Int](), count: objects.count)
        for (object, containers) in containers.enumerated() { for outer in containers { inside[outer].append(object) } }
        self.inside = inside
        var files: [UInt64: [Int]] = [:]
        for (index, object) in objects.enumerated() where !object.isDirectory {
            files[object.candidate.inode, default: []].append(index)
        }
        linked = objects.indices.map { index in
            guard objects[index].isDirectory, !files.isEmpty else { return [] }
            return objects[index].size?.linked.keys.flatMap { files[$0] ?? [] } ?? []
        }
        // One file under two names has one state.
        for same in files.values where same.count > 1 {
            let blocks = same.flatMap { objects[$0].blocks }
                .reduce(into: [CleanObject.Block]()) { if !$0.contains($1) { $0.append($1) } }
            for index in same { self.objects[index].blocks = blocks }
        }
        // Tier before anything else: a Safe folder with a Review candidate in it is Review, for every preset.
        for index in objects.indices where contained(index).contains(where: { objects[$0].tier == .review }) {
            self.objects[index].tier = .review
        }
    }

    private func contained(_ index: Int) -> [Int] { inside[index] + linked[index] }

    /// Blocks what could hide or contain something kept.
    mutating func protect(gaps: Gaps, information: [String]) {
        var covered = Set<String>()
        for path in information {
            let key = DeletionPolicy.key(path)
            covered.insert(key)
            covered.formUnion(CleanObject.ancestors(of: key))
        }
        for index in objects.indices where gaps.overlap(objects[index]) { objects[index].block(.incomplete) }
        let blocked = objects.map { !$0.blocks.isEmpty }
        for index in objects.indices
        where covered.contains(objects[index].key) || contained(index).contains(where: { blocked[$0] }) {
            objects[index].block(.containsKept)
        }
    }

    /// Ticks, then one item per outermost ticked folder. An outer folder is ticked only with everything in it.
    func select(_ preset: CleanPreset) -> [Selected] {
        let ticks = objects.map { $0.blocks.isEmpty && preset.ticks($0.tier) }
        let ticked = objects.indices.map { ticks[$0] && contained($0).allSatisfy { ticks[$0] } }
        return objects.indices.filter { index in ticked[index] && !containers[index].contains { ticked[$0] } }
            .map { Selected(object: $0, nested: inside[$0]) }
    }

    // MARK: - Totals

    /// The bytes of all these objects, counting what's in several of them once. An object of unknown size adds only
    /// what's known inside it.
    private func union(_ members: [Int]) -> UInt64 {
        let known = Set(members.filter { objects[$0].bytes?.reclaimable != nil })
        var linked = Set<UInt64>()
        return known.filter { !containers[$0].contains(where: known.contains) }
            .reduce(0) { $0 &+ bytes(of: $1, counted: &linked) }
    }

    private func bytes(of index: Int, counted: inout Set<UInt64>) -> UInt64 {
        guard let size = objects[index].size, let single = size.single.reclaimable else { return 0 }
        return size.linked.reduce(single) { counted.insert($1.key).inserted ? $0 &+ ($1.value.reclaimable ?? 0) : $0 }
    }

    private func unknown(_ members: [Int]) -> Int { members.count { objects[$0].bytes?.reclaimable == nil } }

    /// The open apps to quit so this Safe object could be selected, when nothing else blocks it. Nil for one that
    /// overlaps another: what it would take isn't settled until it's planned again. Every block must go away with
    /// these apps: each guard it could come from is an app, or a reviewed helper of one that also blocks it. A tool
    /// without an app, or something running from inside the item, keeps it nil.
    func unblockedByQuitting(_ index: Int) -> [String]? {
        let object = objects[index]
        guard object.tier == .safe, !object.blocks.isEmpty, object.blocks.allSatisfy({ $0.reason == .appRunning }),
            contained(index).isEmpty, containers[index].isEmpty
        else { return nil }
        let guards = object.rules.flatMap(\.guards.processes)
        let sources = object.blocks.map { block in guards.filter { block.app != nil && $0.app == block.app } }
        var apps: [String] = []
        for id in sources.joined().compactMap(\.bundleID) where !apps.contains(id) { apps.append(id) }
        let quits = { (process: CleanRule.ProcessGuard) in
            process.bundleID != nil || process.helperOf.map(apps.contains) == true
        }
        guard !apps.isEmpty, sources.allSatisfy({ !$0.isEmpty && $0.allSatisfy(quits) }) else { return nil }
        return apps
    }

    /// Per-rule Safe bytes blocked only by an open app, without the hard links eligible ones already count.
    func openAppSafeBytesByRule(record: (String, UInt64) -> Void = { _, _ in }) -> [String: UInt64] {
        var linked = Set<UInt64>()
        for index in objects.indices where objects[index].blocks.isEmpty { _ = bytes(of: index, counted: &linked) }
        var byRule: [String: UInt64] = [:]
        for index in objects.indices where unblockedByQuitting(index) != nil {
            let contribution = bytes(of: index, counted: &linked)
            byRule[objects[index].rule.id, default: 0] &+= contribution
            if contribution > 0 { record(objects[index].candidate.path, contribution) }
        }
        return byRule
    }

    /// Per-rule eligible Safe bytes, counting nested and hard-linked objects once in deterministic object order.
    /// The sum across all rules equals `totals.eligible.safeBytes`.
    func eligibleSafeBytesByRule(record: (String, UInt64) -> Void = { _, _ in }) -> [String: UInt64] {
        let safe = objects.indices.filter { objects[$0].blocks.isEmpty && objects[$0].tier == .safe }
        let known = Set(safe.filter { objects[$0].bytes?.reclaimable != nil })
        var linked = Set<UInt64>()
        var byRule: [String: UInt64] = [:]
        for index in safe where known.contains(index) && !containers[index].contains(where: known.contains) {
            let contribution = bytes(of: index, counted: &linked)
            if contribution > 0 {
                byRule[objects[index].rule.id, default: 0] &+= contribution
                record(objects[index].candidate.path, contribution)
            }
        }
        return byRule
    }

    func totals(_ selection: [Selected], information: [Information]) -> CleanTotals {
        let all = Array(objects.indices)
        let eligible = all.filter { objects[$0].blocks.isEmpty }
        let safe = eligible.filter { objects[$0].tier == .safe }
        let safeBytes = union(safe)
        let eligibleBytes = union(eligible)
        let blocked = all.filter { !objects[$0].blocks.isEmpty }

        var groups: [CleanTotals.Group] = []
        var counted = Set<UInt64>()
        // Safe first, so a file shared through a hard link counts as Safe.
        let chosen = selection.map(\.object)
        let ordered =
            chosen.filter { objects[$0].tier == .safe } + chosen.filter { objects[$0].tier == .review }
        for index in ordered {
            let object = objects[index]
            let tier = CleanPlanItem.Tier(object.tier)
            let position =
                groups.firstIndex { $0.id == object.rule.group.id && $0.tier == tier }
                ?? {
                    let group = object.rule.group
                    groups.append(
                        .init(
                            id: group.id, name: group.name, symbol: group.symbol, tier: tier, bytes: 0, items: 0,
                            unknownSizeItems: 0))
                    return groups.count - 1
                }()
            groups[position].items += 1
            if object.bytes?.reclaimable == nil {
                groups[position].unknownSizeItems += 1
            } else {
                groups[position].bytes &+= bytes(of: index, counted: &counted)
            }
        }
        groups.sort { ($1.bytes, $0.id, $0.tier.rawValue) < ($0.bytes, $1.id, $1.tier.rawValue) }
        func sum(_ tier: CleanPlanItem.Tier) -> UInt64 {
            groups.filter { $0.tier == tier }.reduce(0) { $0 &+ $1.bytes }
        }

        return CleanTotals(
            eligible: .init(
                safeBytes: safeBytes, reviewBytes: eligibleBytes - min(safeBytes, eligibleBytes),
                safeItems: safe.count, reviewItems: eligible.count - safe.count, unknownSizeItems: unknown(eligible)),
            selected: .init(
                safeBytes: sum(.safe), reviewBytes: sum(.review), estimatedDeletedBytes: sum(.safe),
                estimatedTrashedBytes: sum(.review), items: chosen.count, unknownSizeItems: unknown(chosen),
                groups: groups),
            blocked: {
                let both = union(all)
                return .init(
                    bytes: both - min(eligibleBytes, both), items: blocked.count, unknownSizeItems: unknown(blocked))
            }(),
            reportOnly: .init(
                bytes: information.reduce(0) { $0 &+ ($1.total.bytes ?? 0) }, items: information.count,
                unknownSizeItems: information.count { $0.total.bytes == nil && $0.total.reason != .notFound }))
    }
}
