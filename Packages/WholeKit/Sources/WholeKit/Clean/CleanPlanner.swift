import Foundation
import os

let cleanTiming = OSSignposter(subsystem: "dev.whole", category: "QuickClean")

/// Makes a plan's contents by reading only: matches every rule, checks and measures each match with the chokepoint's
/// own checks, then lets `CleanPlanResolver` decide. It never prompts, removes, stages, recovers or logs.
public final class CleanPlanner: Sendable {
    let home: String?
    let catalog: CleanCatalog
    private let matcher: CleanRuleMatcher
    private let chokepoint: DeletionChokepoint
    private let dismissals: @Sendable () async -> [CleanDismissal]
    private let limits: CleanPlanLimits
    /// Whether a rule's protected places, or with nil the Trash, can be opened without a permission prompt.
    private let canOpen: @Sendable (CleanRule?) async -> Bool

    /// `access` is the non-prompting probe. Only a full grant opens protected places: with a partial one, opening
    /// Downloads could still prompt.
    public init(
        catalog: CleanCatalog, sources: CleanProcessCheck.Sources, chokepoint: DeletionChokepoint,
        access: @escaping @Sendable () async -> FullDiskAccess,
        dismissals: @escaping @Sendable () async -> [CleanDismissal] = { [] }, limits: CleanPlanLimits = .init()
    ) {
        home = userHomeDirectory()
        self.catalog = catalog
        matcher = CleanRuleMatcher(sources: sources, chokepoint: chokepoint)
        self.chokepoint = chokepoint
        canOpen = { _ in await access() == .granted }
        self.dismissals = dismissals
        self.limits = limits
    }

    #if DEBUG
        /// Internal and absent from Release. Everything is below the fake home, and the chokepoint is never live.
        init(
            testHome: String, catalog: CleanCatalog, matcher: CleanRuleMatcher, limits: CleanPlanLimits = .init(),
            dismissals: @escaping @Sendable () async -> [CleanDismissal] = { [] },
            canOpen: @escaping @Sendable (CleanRule?) async -> Bool = { _ in true }
        ) {
            home = testHome
            self.catalog = catalog
            self.matcher = matcher
            chokepoint = DeletionChokepoint(testHome: testHome, live: false)
            self.canOpen = canOpen
            self.dismissals = dismissals
            self.limits = limits
        }
    #endif

    /// `kept` is what the plan's session keeps. Throws only when cancelled or without a home folder. Anything else that
    /// fails shows in the coverage.
    func draft(
        _ preset: CleanPreset, kept: [CleanDismissal] = [], progress: @Sendable (CleanPlanProgress) -> Void = { _ in }
    ) async throws -> CleanPlanDraft {
        let timing = cleanTiming.beginInterval("Measure caches", id: cleanTiming.makeSignpostID())
        defer { cleanTiming.endInterval("Measure caches", timing) }
        guard let home else { throw WholeError(.internal, "Couldn't find the home folder.") }
        var found = Findings(home: home)
        let planning = matcher.planningSources()

        for (index, rule) in catalog.rules.enumerated() {
            progress(.init(phase: .finding, done: index, total: catalog.rules.count))
            try await find(rule, &found, planning: planning)
            try Task.checkCancellation()
        }
        var objects = found.merged(catalog.rules)
        let dismissed = await dismissals() + kept
        await apply(dismissed, to: &objects)
        let keep = CleanKept(dismissed)
        objects = CleanPlanResolver(objects).objects  // Review tiers, before anything is measured.

        var snapshots = limits.planSnapshot
        var next = 0
        while next < objects.count {
            // Only what needs no contents snapshot is measured together: snapshots share one budget, in order.
            let together = objects[next...].prefix(Self.measuredTogether).prefix { !Self.needsContents($0) }.count
            let batch = next..<next + max(together, 1)
            for index in batch { progress(.init(phase: .measuring, done: index, total: objects.count)) }
            if together > 0 {
                await measure(batch, of: &objects, keep, &found)
            } else {
                await measure(&objects[next], keep, &snapshots, &found)
            }
            try Task.checkCancellation()
            next = batch.upperBound
        }
        // A hard link, known only now, can make a folder Review too. It then needs its snapshot.
        objects = CleanPlanResolver(objects).objects
        for index in objects.indices where Self.needsContents(objects[index]) && objects[index].contents == nil {
            await measure(&objects[index], keep, &snapshots, &found)
            try Task.checkCancellation()
        }
        if objects.contains(where: { $0.tier == .review }) {
            var available = await canOpen(nil)
            if available { available = await chokepoint.trashIsAvailable() }
            if !available {
                for index in objects.indices where objects[index].tier == .review {
                    objects[index].block(.trashUnavailable)
                }
            }
        }
        objects = fit(objects, home: home, &found)
        try Task.checkCancellation()

        var resolver = CleanPlanResolver(objects)
        resolver.protect(gaps: found.gaps, information: found.covered)
        return CleanPlanDraft(
            preset: preset, resolver: resolver, information: found.information, rules: catalog.rules,
            coverage: catalog.rules.map { found.coverage(of: $0) }, home: home)
    }

    // MARK: - Checking again

    /// Every guard of a planned item and of everything merged into it, right before it's touched. It searches for
    /// nothing and writes nothing. The first thing that isn't clearly fine is returned: unknown is never fine.
    /// The chokepoint then compares the item itself, and looks inside it for anything in `kept`.
    ///
    /// `keeps` reads what the run's session keeps now. Failing to is unknown too.
    func recheck(
        _ item: CleanFrozenPlan.Item, keeps: (@Sendable () async throws -> [CleanDismissal])? = nil
    ) async -> (block: CleanObject.Block?, kept: CleanKept) {
        let timing = cleanTiming.beginInterval("Recheck item", id: cleanTiming.makeSignpostID())
        defer { cleanTiming.endInterval("Recheck item", timing) }
        let objects = [item.object] + item.nested
        let none = CleanKept()
        // The slow ones first, so the processes and then the user's own choices are looked at last.
        for object in objects {
            for rule in object.rules {
                if Self.needsAccess(rule), !(await canOpen(rule)) { return (.init(.guardUnknown), none) }
                if let block = await matcher.recheckFiles(rule, object.candidate) { return (.init(match: block), none) }
            }
        }
        if item.deletion.disposal == .trash, !(await canOpen(nil)) { return (.init(.trashUnavailable), none) }
        return await liveCheck(item, keeps: keeps)
    }

    func liveCheck(
        _ item: CleanFrozenPlan.Item, keeps: (@Sendable () async throws -> [CleanDismissal])?, staged: String? = nil
    ) async -> (block: CleanObject.Block?, kept: CleanKept) {
        var objects = [item.object] + item.nested
        let none = CleanKept()
        if let block = await processBlock(item, staged: staged) { return (block, none) }
        var dismissed = await dismissals()
        if let keeps {
            do { dismissed += try await keeps() } catch { return (.init(.guardUnknown), none) }
        }
        await apply(dismissed, to: &objects)
        if let block = objects.lazy.compactMap(\.block).first { return (block, none) }
        return (nil, CleanKept(dismissed))
    }

    private func processBlock(_ item: CleanFrozenPlan.Item, staged: String?) async -> CleanObject.Block? {
        // One new view per item and pass. Never reuse the preview or preflight view at staging.
        let current = matcher.planningSources()
        let objects = [item.object] + item.nested
        var checked: [CleanRule.ProcessGuard] = []
        for object in objects {
            for rule in object.rules {
                let left = rule.guards.processes.filter { !checked.contains($0) }
                checked += left
                let path = object.candidate.path
                let original = item.object.candidate.path
                let moved = staged.flatMap { root in
                    path == original || path.hasPrefix(original + "/") ? root + path.dropFirst(original.count) : nil
                }
                let blocks = await matcher.processBlocks(left, rule, inside: path, staged: moved, planning: current)
                if let block = blocks.first { return .init(match: block) }
            }
        }
        return nil
    }

    private static func needsAccess(_ rule: CleanRule) -> Bool {
        rule.privateNames || rule.paths.contains(where: CleanRulePolicy.isPrivate)
    }

    // MARK: - Finding

    /// Everything the rules turned up so far.
    private struct Findings {
        let home: String
        var objects: [CleanObject] = []
        var information: [CleanPlanResolver.Information] = []
        /// Folders an informational rule covers, whether or not it has a row.
        var covered: [String] = []
        var gaps: CleanPlanResolver.Gaps
        private var states: [String: CleanCoverage] = [:]

        init(home: String) {
            self.home = home
            gaps = .init(home: home)
        }

        /// The first problem stands: an earlier one leaves more unknown.
        mutating func report(
            _ rule: CleanRule, _ status: CleanCoverage.Status, _ reason: CleanCoverage.Reason? = nil, omitted: Int?
        ) {
            guard states[rule.id] == nil else { return }
            states[rule.id] = .init(
                rule: rule.id, name: rule.name, status: status, reason: reason, omittedCount: omitted,
                tier: .init(rule.tier), disposal: .init(rule.disposal))
        }

        /// Replaces an unreadable item's report: leaving items out is the bigger gap. After a search that stopped or
        /// failed, the count stays unknown.
        mutating func overBudget(_ rule: CleanRule, omitted: Int) {
            if states[rule.id]?.reason == .itemUnreadable { states[rule.id] = nil }
            report(rule, .incomplete, .overBudget, omitted: omitted)
        }

        func coverage(of rule: CleanRule) -> CleanCoverage {
            states[rule.id]
                ?? .init(
                    rule: rule.id, name: rule.name, status: .complete, omittedCount: 0,
                    tier: .init(rule.tier), disposal: .init(rule.disposal))
        }

        /// One object for each path, in catalog then path order.
        func merged(_ rules: [CleanRule]) -> [CleanObject] {
            var index: [String: Int] = [:]
            var result: [CleanObject] = []
            for object in objects {
                if let existing = index[object.key] {
                    result[existing].join(object)
                } else {
                    index[object.key] = result.count
                    result.append(object)
                }
            }
            let order = Dictionary(uniqueKeysWithValues: rules.enumerated().map { ($1.id, $0) })
            return result.sorted { (order[$0.rule.id]!, $0.candidate.path) < (order[$1.rule.id]!, $1.candidate.path) }
        }
    }

    private func find(_ rule: CleanRule, _ found: inout Findings, planning: CleanProcessCheck.Sources) async throws {
        switch rule.source {
        case .folderTotal: found.covered += rule.paths.map { $0.sample(home: found.home) }
        case .unavailableSimulators: found.covered.append(found.home + "/Library/Developer/CoreSimulator/Devices")
        case .trashTotal:
            found.covered.append(found.home + "/.Trash")
            guard await canOpen(nil) else {
                found.information.append(.init(rule: rule, total: .init(reason: .needsPermission)))
                return found.report(rule, .needsPermission, omitted: nil)
            }
        case .paths, .simulatorRuntimes, .docker: break
        }
        if Self.needsAccess(rule), !(await canOpen(rule)) {
            rule.paths.forEach { found.gaps.add($0) }
            return found.report(rule, .needsPermission, omitted: nil)
        }
        let scan = await matcher.scan(rule, planning: planning)
        if let total = scan.information {
            // The other reasons are answers: there is no more to check.
            if total.reason == .readFailed { found.report(rule, .unreadable, .readFailed, omitted: nil) }
            // Nothing there isn't worth a row. Unknown is.
            if total.bytes != 0 || (total.count ?? 0) > 0 { found.information.append(.init(rule: rule, total: total)) }
            return
        }
        scan.gaps.forEach { found.gaps.add($0) }
        if !scan.gaps.isEmpty {
            found.report(
                rule, scan.candidates.isEmpty ? .unreadable : .incomplete,
                scan.stoppedEarly ? .searchLimit : .readFailed, omitted: nil)
        }
        // Which versions are the newest can't be told from a partial list.
        func folder(_ path: String) -> String { (DeletionPolicy.key(path) as NSString).deletingLastPathComponent }
        let partial =
            rule.guards.keepNewest == nil ? [] : Set(scan.gaps.map { folder($0.sample(home: found.home)) })
        for candidate in scan.candidates {
            var object = CleanObject(candidate, rule: rule)
            if partial.contains(folder(candidate.path)) { object.block(.incomplete) }
            found.objects.append(object)
        }
    }

    /// Blocks what the user keeps, and everything in it, even when no rule matches the kept folder itself now. What
    /// contains something kept is found by the chokepoint's walks, at any depth.
    private func apply(_ dismissals: [CleanDismissal], to objects: inout [CleanObject]) async {
        let keep = CleanKept(dismissals)
        guard !keep.isEmpty else { return }
        var kept = Set(objects.filter { keep.isItem(.init($0.candidate)) }.map(\.key))
        var folders: [String: String] = [:]
        for path in objects.map(\.candidate.path) {
            var path = path
            while let slash = path.lastIndex(of: "/") {
                path = String(path[..<slash])
                guard let home, path.hasPrefix(home + "/"), folders[path] == nil else { break }
                folders[path] = DeletionPolicy.key(path)
            }
        }
        let probes = await matcher.folders(at: folders.keys.sorted())
        var unreadable = Set(folders.keys)
        for folder in probes {
            unreadable.remove(folder.path)
            if let key = folders[folder.path], keep.isItem(folder) { kept.insert(key) }
        }
        let unknown = Set(unreadable.compactMap { folders[$0] })
        for index in objects.indices {
            let key = objects[index].key
            if kept.contains(key) || CleanObject.ancestors(of: key).contains(where: kept.contains) {
                objects[index].block(.dismissed)
            } else if CleanObject.ancestors(of: key).contains(where: unknown.contains) {
                objects[index].block(.guardUnknown)
            }
        }
    }

    // MARK: - Measuring

    private static func needsContents(_ object: CleanObject) -> Bool {
        object.tier == .review && object.isDirectory && object.blocks.isEmpty
    }

    private func measure(
        _ object: inout CleanObject, _ kept: CleanKept, _ snapshots: inout Int, _ found: inout Findings
    ) async {
        let wantsContents = Self.needsContents(object)
        let request = DeletionExamination.Request(
            item: object.deletionItem(planID: nil),
            snapshotLimit: wantsContents ? min(limits.itemSnapshot, snapshots) : nil, entryLimit: limits.itemEntries,
            kept: kept)
        apply(await examine(request), wantsContents: wantsContents, to: &object, &snapshots, &found)
    }

    /// Few enough that a run waiting for the chokepoint's queue starts soon, and that their open folders (one per level
    /// each) stay well under the 256 files an app may hold.
    private static let measuredTogether = 4

    /// `measure` for items that need no snapshot.
    private func measure(
        _ batch: Range<Int>, of objects: inout [CleanObject], _ kept: CleanKept, _ found: inout Findings
    ) async {
        let requests = batch.map {
            DeletionExamination.Request(
                item: objects[$0].deletionItem(planID: nil), snapshotLimit: nil, entryLimit: limits.itemEntries,
                kept: kept)
        }
        let results = await chokepoint.examine(requests)
        var snapshots = 0
        for (offset, index) in batch.enumerated() {
            let result = await retried(results[offset], requests[offset])
            apply(result, wantsContents: false, to: &objects[index], &snapshots, &found)
        }
    }

    private func examine(_ request: DeletionExamination.Request) async -> Examined {
        await retried(await chokepoint.examine(request), request)
    }

    /// A cache in use changes while it's read. Once more, then it's unknown.
    private func retried(_ result: Examined, _ request: DeletionExamination.Request) async -> Examined {
        if case .failure(.incomplete) = result, !Task.isCancelled { return await chokepoint.examine(request) }
        return result
    }

    private typealias Examined = Result<DeletionExamination, DeletionExamination.Failure>

    private func apply(
        _ result: Examined, wantsContents: Bool, to object: inout CleanObject, _ snapshots: inout Int,
        _ found: inout Findings
    ) {
        switch result {
        case .success(let examination):
            object.size = examination
            snapshots -= examination.contents?.count ?? 0
            if examination.containsKept { object.block(.containsKept) }
            if wantsContents, examination.contents == nil { object.block(.tooLarge) }
        case .failure(.refused): object.block(.refused)
        case .failure(.otherVolume): object.block(.otherVolume)
        case .failure(.tooLarge): object.block(.tooLarge)
        case .failure(.incomplete):
            object.block(.incomplete)
            for rule in object.rules { found.report(rule, .incomplete, .itemUnreadable, omitted: 0) }
        }
    }

    // MARK: - Budget

    /// Keeps each rule's largest items that fit. What's left out blocks whatever it could overlap.
    private func fit(_ objects: [CleanObject], home: String, _ found: inout Findings) -> [CleanObject] {
        var left = Set<Int>()
        for (id, members) in Dictionary(grouping: objects.indices, by: { objects[$0].rule.id }) {
            var bytes = 0
            let sorted = members.sorted {
                let (a, b) = (objects[$0].bytes?.reclaimable ?? 0, objects[$1].bytes?.reclaimable ?? 0)
                return a != b ? a > b : objects[$0].candidate.path < objects[$1].candidate.path
            }
            var fitting = 0
            for index in sorted.prefix(limits.ruleItems) {
                bytes += Self.encodedSize(objects[index], home: home)
                guard bytes <= limits.ruleBytes else { break }
                fitting += 1
            }
            let omitted = sorted.dropFirst(fitting)
            guard !omitted.isEmpty, let rule = catalog.rules.first(where: { $0.id == id }) else { continue }
            left.formUnion(omitted)
            for index in omitted { found.gaps.add(path: objects[index].candidate.path) }
            found.overBudget(rule, omitted: omitted.count)
        }
        return objects.indices.filter { !left.contains($0) }.map { objects[$0] }
    }

    /// With room for an id and the longest reason.
    private static func encodedSize(_ object: CleanObject, home: String) -> Int {
        var item = CleanPlanItem(object, home: home, ticked: false)
        item.id = String(repeating: "0", count: 16)
        item.reason = .trashUnavailable
        item.unblockedByQuitting = object.rules.flatMap(\.guards.processes).compactMap(\.bundleID)
        return ((try? WholeJSON.makeEncoder().encode(item).count) ?? .max / 2) + 1
    }
}

/// A plan's contents, before it has an id.
struct CleanPlanDraft: Sendable {
    struct Entry: Sendable {
        var item: CleanPlanItem
        /// Nil for an informational row.
        let object: CleanObject?
        let nested: [CleanObject]
    }

    let preset: CleanPreset
    let coverage: [CleanCoverage]
    let entries: [Entry]
    /// App-only. Never encoded into a plan, summary or session.
    let folderBytes: [String: UInt64]
    let totals: CleanTotals

    fileprivate init(
        preset: CleanPreset, resolver: CleanPlanResolver, information: [CleanPlanResolver.Information],
        rules: [CleanRule], coverage: [CleanCoverage], home: String
    ) {
        self.preset = preset
        let selection = resolver.select(preset)
        totals = resolver.totals(selection, information: information)
        let selected = Dictionary(uniqueKeysWithValues: selection.map { ($0.object, $0.nested) })
        let merged = Set(selection.flatMap(\.nested))
        var entries = resolver.objects.indices.filter { !merged.contains($0) }.map { index in
            var item = CleanPlanItem(resolver.objects[index], home: home, ticked: selected[index] != nil)
            item.unblockedByQuitting = resolver.unblockedByQuitting(index)
            return Entry(
                item: item, object: resolver.objects[index],
                nested: (selected[index] ?? []).map { resolver.objects[$0] })
        }
        entries += information.map { row in
            var item = CleanPlanItem(
                rule: row.rule, target: .informational, tier: row.rule.tier, disposal: .reportOnly, bytes: nil,
                authorization: .none, reason: .reportOnly)
            item.reclaimableBytes = row.total.bytes
            item.sizeReason = row.total.reason
            item.count = row.total.count
            return Entry(item: item, object: nil, nested: [])
        }
        let order = Dictionary(uniqueKeysWithValues: rules.enumerated().map { ($1.id, $0) })
        let sorted = entries.enumerated()
            .sorted { (order[$0.element.item.rule]!, $0.offset) < (order[$1.element.item.rule]!, $1.offset) }
            .map(\.element)
        self.entries = sorted
        let withBlocked = CleanCoverage.attachingBlockedReasons(from: sorted.map(\.item), to: coverage)
        // Attribute each already de-duplicated contribution to its target and every enclosing folder.
        // Never infer a share for a descendant of a measured cache.
        var folders = [String: UInt64]()
        func record(_ path: String, _ amount: UInt64) {
            var folder = path[...]
            while !folder.isEmpty {
                folders[String(folder), default: 0] &+= amount
                guard folder != "/", let slash = folder.lastIndex(of: "/") else { break }
                folder = slash == folder.startIndex ? folder.prefix(1) : folder[..<slash]
            }
        }
        let withEligible = CleanCoverage.attachingEligibleSafeBytes(
            resolver.eligibleSafeBytesByRule(record: record), to: withBlocked)
        self.coverage = CleanCoverage.attachingOpenAppSafeBytes(
            resolver.openAppSafeBytesByRule(record: record), to: withEligible)
        folderBytes = folders
    }
}
