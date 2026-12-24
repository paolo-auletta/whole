import Darwin
import Foundation
import Synchronization
import Testing

@testable import WholeKit

/// A fake home, rules made up for each test and a planner over them.
private struct PlanFixture {
    let disk: DeletionFixture
    var rules: [CleanRule] = []
    var limits = CleanPlanLimits()
    var dismissals: [CleanDismissal] = []
    var denied: Set<String> = []
    var trashDenied = false
    var apps: [String]? = []
    var processes: [ProcessReading] = []
    var appRead: @Sendable () -> Void = {}
    var simulators: Data?
    var now = Date()
    var candidateLimit = CleanRuleMatcher.defaultCandidateLimit

    static let guarded = CleanRule.ProcessGuard(
        app: "Example", bundleID: "example", executable: nil, family: [], singletonLock: nil)

    init(_ rules: [CleanRule] = []) throws {
        disk = try DeletionFixture()
        self.rules = rules
    }

    var home: String { disk.home }
    func write(_ path: String, _ bytes: Int = 10_000) throws {
        let url = URL(filePath: home + "/" + path)
        try disk.directory(url.deletingLastPathComponent().path)
        try Data(repeating: 7, count: bytes).write(to: url)
    }

    var planner: CleanPlanner {
        let (apps, processes, denied, trashDenied, dismissals) = (apps, processes, denied, trashDenied, dismissals)
        let appRead = appRead
        let sources = CleanProcessCheck.Sources(
            apps: {
                appRead()
                return apps.map {
                    .init($0.map { RunningApp(pid: 1, bundleID: $0, bundlePath: nil, name: nil, policy: .regular) })
                }
            },
            processes: { .init(processes) }, resolve: { .path($0) }, fileIdentity: { _ in .missing },
            readlink: { _ in .absent }, probe: { _ in ESRCH }, hostname: { nil }, protected: { _ in false })
        let now = now
        let simulators = simulators
        let disk = disk  // Its folder lives as long as the planner.
        return CleanPlanner(
            testHome: home, catalog: .init(version: 1, groups: [], rules: rules),
            matcher: CleanRuleMatcher(
                testHome: home, sources: sources, now: { now }, candidateLimit: candidateLimit,
                simulators: { simulators }),
            limits: limits, dismissals: { withExtendedLifetime(disk) { dismissals } },
            canOpen: { rule in rule.map { !denied.contains($0.id) } ?? !trashDenied })
    }

    func plans(
        capacity: Int = 4, maxPayloadBytes: Int = FrameCodec.maxPayloadBytes,
        summaries: CleanPlanSummaryStore = .memory(),
        clock: TestClock = .init()
    ) -> CleanPlans {
        CleanPlans(
            planner: planner, summaries: summaries, capacity: capacity, maxPayloadBytes: maxPayloadBytes,
            clock: { clock.instant.withLock { $0 } }, now: { clock.date.withLock { $0 } })
    }

    func plan(_ preset: CleanPreset = .balanced) async throws -> CleanPlan { try await plans().plan(preset) }

    func frozen(_ preset: CleanPreset) async throws -> CleanFrozenPlan {
        CleanFrozenPlan(try await planner.draft(preset), id: "planid00-x", checkedAt: now, expiresAt: now)
    }

    func dismissal(_ path: String, named: Bool = true) throws -> CleanDismissal {
        var info = stat()
        try #require(lstat(home + "/" + path, &info) == 0)
        return .init(path: named ? home + "/" + path : nil, device: info.st_dev, inode: info.st_ino)
    }
}

private final class TestClock: Sendable {
    let instant = Mutex(ContinuousClock.now)
    let date = Mutex(Date(timeIntervalSince1970: 1_800_000_000))
}

extension CleanPlanSummaryStore {
    fileprivate static func memory() -> Self {
        let saved = Box()
        return .init(
            load: { preset in saved.values.withLock { $0[preset] } },
            save: { summary in saved.values.withLock { $0[summary.preset] = summary } })
    }
    private final class Box: Sendable { let values = Mutex<[CleanPreset: CleanPlanSummary]>([:]) }
}

private typealias Fixture = CleanPlanFixture

private func safe(_ id: String, _ paths: String..., running: Bool = false) -> CleanRule {
    Fixture.rule(
        id, id, paths.map { "~/Library/Caches/" + $0 }, processes: running ? [PlanFixture.guarded] : [])
}
private func review(_ id: String, _ paths: String..., regenerates: Bool = false) -> CleanRule {
    Fixture.rule(id, id, paths.map { "~/Library/Caches/" + $0 }, tier: .review, regenerates: regenerates)
}
private func downloads(_ paths: String...) -> CleanRule {
    Fixture.rule("downloads", "Old Downloads", paths.map { "~/Downloads/" + $0 }, tier: .review, privateNames: true)
}
private let logs = Fixture.rule("logs", "Logs", ["~/Library/Logs"], tier: .review, disposal: .reportOnly)

extension CleanPlan {
    fileprivate func item(_ rule: String) throws -> CleanPlanItem {
        let found = items.filter { $0.rule == rule }
        try #require(found.count == 1, "\(rule): \(found.count)")
        return found[0]
    }
    fileprivate func coverage(_ rule: String) throws -> CleanCoverage {
        try #require(coverage.first { $0.rule == rule })
    }
}

private func code(_ work: () async throws -> some Sendable) async -> WholeError.Code? {
    do { _ = try await work() } catch { return (error as? WholeError)?.code }
    return nil
}

@Suite struct CleanPlanSelectionTests {
    @Test(arguments: CleanPreset.allCases) func presetsOnlyTick(_ preset: CleanPreset) async throws {
        let f = try PlanFixture([safe("safe", "a"), review("review", "b"), logs])
        for path in ["Library/Caches/a/x", "Library/Caches/b/x", "Library/Logs/x"] { try f.write(path) }
        let plan = try await f.plan(preset)
        let (safe, review, logs) = (try plan.item("safe"), try plan.item("review"), try plan.item("logs"))
        #expect(safe.selected && safe.authorization == .automatic && safe.reason == nil && safe.isExecutable)
        #expect(safe.disposal == .delete && safe.regenerates)
        #expect(review.selected == (preset == .deep))
        // Ticked or not, it still needs approval.
        #expect(review.authorization == .approval && review.disposal == .trash)
        #expect(review.reason == (preset == .deep ? nil : .notTicked))
        #expect(logs.target == .informational && logs.reason == .reportOnly && logs.authorization == .none)
        #expect(!logs.selected && !logs.isExecutable && logs.tier == .review)
        #expect(plan.complete && plan.sessionID == nil && plan.preset == preset)
        #expect(plan.totals.eligible.reviewBytes == review.reclaimableBytes)
        #expect(plan.totals.reportOnly.bytes == logs.reclaimableBytes)
    }

    @Test func matchedRulesShareAppEnumerationOnlyWithinOnePreview() async throws {
        var f = try PlanFixture([safe("first", "a", running: true), safe("second", "b", running: true)])
        let reads = Mutex(0)
        f.appRead = { reads.withLock { $0 += 1 } }
        let plans = f.plans()
        _ = try await plans.plan(.balanced)
        #expect(reads.withLock { $0 } == 0)
        try f.write("Library/Caches/a/x")
        try f.write("Library/Caches/b/y")
        for expected in 1...2 {
            let plan = try await plans.plan(.balanced)
            #expect(plan.items.filter(\.selected).count == 2)
            #expect(reads.withLock { $0 } == expected)
        }
    }

    @Test func runningAndUnknownAppsBlock() async throws {
        var f = try PlanFixture([safe("safe", "a", running: true)])
        try f.write("Library/Caches/a/x")
        #expect(try await f.plan().item("safe").selected)
        f.apps = ["example"]
        var item = try await f.plan(.deep).item("safe")
        #expect(item.reason == .appRunning && item.reasonApp == "Example" && item.authorization == .none)
        #expect(!item.selected)
        f.apps = nil
        item = try await f.plan(.deep).item("safe")
        #expect(item.reason == .processUnknown && item.reasonApp == "Example" && !item.isExecutable)
    }

    /// Xcode's build service quits with Xcode, so quitting Xcode is offered. A standalone xcodebuild, or something
    /// running from inside the item, would still hold it after Xcode quits.
    @Test func onlyAppsAndTheirHelpersOfferQuitting() async throws {
        let rule = try ShippedCatalog.rule("xcode-products")
        #expect(rule.guards.processes.filter { $0.helperOf == "com.apple.dt.Xcode" }.count == 2)
        var f = try PlanFixture([rule])
        try f.write("Library/Developer/Xcode/Products/Debug/x")
        func running(_ name: String, _ path: String) -> ProcessReading {
            ProcessReading(
                pid: 7, uid: getuid(), name: name, path: path, start: nil, footprintBytes: nil, cpuNanoseconds: nil)
        }
        let xcode = running("Xcode", "/Applications/Xcode.app/Contents/MacOS/Xcode")
        let service = running("SWBBuildService", "/Applications/Xcode.app/Contents/SharedFrameworks/SWBBuildService")
        let xcodebuild = running("xcodebuild", "/Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild")
        let inside = running("App", f.home + "/Library/Developer/Xcode/Products/Debug/App.app/Contents/MacOS/App")
        let cases: [([String], [ProcessReading], [String]?)] = [
            (["com.apple.dt.Xcode"], [xcode], ["com.apple.dt.Xcode"]),
            (["com.apple.dt.Xcode"], [xcode, service], ["com.apple.dt.Xcode"]),
            (["com.apple.dt.Xcode"], [xcode, service, xcodebuild], nil),
            ([], [service], nil),
            ([], [xcodebuild], nil),
            (["com.apple.dt.Xcode"], [xcode, inside], nil),
            (["com.apple.dt.Xcode"], [xcode, service, inside], nil),
        ]
        for (apps, processes, expected) in cases {
            (f.apps, f.processes) = (apps, processes)
            let item = try await f.plan(.deep).item("xcode-products")
            #expect(item.reason == .appRunning && !item.selected, "\(processes.map(\.name))")
            #expect(item.unblockedByQuitting == expected, "\(processes.map(\.name))")
        }
    }

    @Test func recentAndKeptVersionsBlock() async throws {
        var f = try PlanFixture([
            Fixture.rule("recent", "recent", ["~/Library/Caches/a"], minimumAgeDays: 30),
            Fixture.rule("versions", "versions", ["~/Library/Caches/v/{deviceSupportVersion}"], keepNewest: 1),
        ])
        for path in ["a/x", "v/17.0/x", "v/18.0/x", "v/odd/x"] { try f.write("Library/Caches/" + path) }
        var plan = try await f.plan()
        #expect(try plan.item("recent").reason == .tooRecent)
        #expect(plan.items.filter { $0.rule == "versions" }.map(\.reason) == [nil, .keptNewest, .guardUnknown])
        f.now = Date().addingTimeInterval(40 * 86_400)
        #expect(try await f.plan().item("recent").selected)
        // A version list with a hole can't say which are the newest.
        try f.disk.fm.createSymbolicLink(atPath: f.home + "/Library/Caches/v/19.0", withDestinationPath: "18.0")
        plan = try await f.plan()
        #expect(plan.items.filter { $0.rule == "versions" }.allSatisfy { !$0.selected })
        #expect(plan.items.first { $0.rule == "versions" }?.reason == .incomplete)
        #expect(try plan.coverage("versions").status == .incomplete)
    }

    @Test func blocksMapToStableReasons() {
        let pairs: [(CleanBlock, CleanPlanItem.Reason)] = [
            (.appRunning("A"), .appRunning), (.processUnknown("A"), .processUnknown), (.runningInside, .appRunning),
            (.tooRecent, .tooRecent), (.ageUnknown, .guardUnknown), (.keptNewest, .keptNewest),
            (.versionUnknown, .guardUnknown),
        ]
        for (block, reason) in pairs { #expect(CleanObject.Block(match: block).reason == reason) }
        #expect(DeletionExamination.Failure("mount point") == .otherVolume)
        #expect(DeletionExamination.Failure("second volume") == .otherVolume)
        #expect(DeletionExamination.Failure("Never path") == .refused)
        // Everything that blocks has a place in the order.
        let blocking =
            ["appRunning", "processUnknown", "ownerUnknown", "tooRecent", "keptNewest", "guardUnknown"]
            + ["otherVolume", "dismissed", "containsKept", "refused", "incomplete", "tooLarge", "trashUnavailable"]
        #expect(Set(CleanObject.Block.order.map(\.rawValue)) == Set(blocking))
    }

    @Test func refusedByTheChokepoint() async throws {
        let f = try PlanFixture([safe("safe", "a"), safe("other", "b")])
        try f.write("Library/Caches/a/x")
        try f.write("Library/Caches/a/Library.photoslibrary/x")
        try f.write("Library/Caches/b/x")
        let plan = try await f.plan()
        #expect(try plan.item("safe").reason == .refused)
        #expect(try plan.item("safe").reclaimableBytes == nil)
        #expect(try plan.item("other").selected)
        #expect(plan.totals.blocked.unknownSizeItems == 1 && plan.totals.blocked.bytes == 0)
    }

    @Test func unknownValuesNeverExecute() async throws {
        let f = try PlanFixture([safe("safe", "a")])
        try f.write("Library/Caches/a/x")
        let text = String(decoding: try WholeJSON.makeEncoder().encode(try await f.plan().item("safe")), as: UTF8.self)
        func decoded(_ from: String, _ to: String) throws -> CleanPlanItem {
            try #require(text.contains(from))
            return try WholeJSON.makeDecoder().decode(
                CleanPlanItem.self, from: Data(text.replacingOccurrences(of: from, with: to).utf8))
        }
        #expect(try decoded("\"safe\"", "\"safe\"").isExecutable)
        #expect(try !decoded("\"tier\":\"safe\"", "\"tier\":\"new\"").isExecutable)
        #expect(try !decoded("\"disposal\":\"delete\"", "\"disposal\":\"new\"").isExecutable)
        #expect(try !decoded("\"authorization\":\"automatic\"", "\"authorization\":\"new\"").isExecutable)
        #expect(try !decoded("\"source\":\"rule\"", "\"source\":\"new\"").isExecutable)
        #expect(try !decoded("\"type\":\"file\"", "\"type\":\"new\"").isExecutable)
        #expect(try !decoded("\"selected\":true", "\"reason\":\"new\",\"selected\":true").isExecutable)
    }
}

@Suite struct CleanPlanNestingTests {
    @Test(arguments: CleanPreset.allCases) func safeFolderWithReviewInsideIsNeverAutomatic(_ preset: CleanPreset)
        async throws
    {
        let f = try PlanFixture([safe("outer", "a"), review("inner", "a/b")])
        try f.write("Library/Caches/a/x", 4_000_000)
        try f.write("Library/Caches/a/b", 6_000_000)
        let plan = try await f.plan(preset)
        let outer = try plan.item("outer")
        #expect(outer.tier == .review && outer.disposal == .trash && outer.authorization == .approval)
        let total = try #require(outer.reclaimableBytes)
        #expect(total >= 10_000_000)
        // The whole folder is worth reviewing whatever is ticked.
        #expect(plan.totals.eligible.reviewBytes == total && plan.totals.eligible.safeBytes == 0)
        if preset == .deep {
            #expect(plan.items.count == 1 && outer.selected && outer.nested.map(\.rule) == ["inner"])
            #expect(plan.totals.selected.reviewBytes == total && plan.totals.selected.estimatedTrashedBytes == total)
            #expect(plan.totals.selected.estimatedDeletedBytes == 0 && plan.totals.selected.groups.map(\.items) == [1])
        } else {
            #expect(outer.reason == .notTicked && outer.nested.isEmpty)
            #expect(try plan.item("inner").reason == .notTicked)
            #expect(plan.totals.selected.items == 0 && plan.totals.selected.reviewBytes == 0)
        }
    }

    @Test func safeInsideReviewCountsAsSafe() async throws {
        let f = try PlanFixture([review("outer", "a"), safe("inner", "a/b")])
        try f.write("Library/Caches/a/x", 1_000_000)
        try f.write("Library/Caches/a/b/y", 2_000_000)
        let balanced = try await f.plan(.balanced)
        let inner = try #require(try balanced.item("inner").reclaimableBytes)
        let outer = try #require(try balanced.item("outer").reclaimableBytes)
        #expect(try balanced.item("inner").selected && balanced.item("outer").reason == .notTicked)
        #expect(balanced.totals.eligible.safeBytes == inner && balanced.totals.eligible.reviewBytes == outer - inner)
        #expect(balanced.totals.selected.safeBytes == inner && balanced.totals.selected.reviewBytes == 0)
        let deep = try await f.plan(.deep)
        #expect(deep.totals.eligible == balanced.totals.eligible)
        #expect(deep.totals.selected.reviewBytes == outer && deep.totals.selected.safeBytes == 0)
    }

    @Test func blockedInsideBlocksEveryOuterFolder() async throws {
        var f = try PlanFixture([safe("top", "a"), safe("middle", "a/b"), safe("live", "a/b/c", running: true)])
        for path in ["a/x", "a/b/x", "a/b/c/x"] { try f.write("Library/Caches/" + path) }
        var plan = try await f.plan()
        #expect(plan.items.count == 1)
        #expect(plan.items[0].nested.map(\.rule) == ["middle", "live"])
        #expect(Set(plan.items.map(\.id) + plan.items[0].nested.map(\.id)).count == 3)
        f.apps = ["example"]
        plan = try await f.plan(.deep)
        #expect(try plan.item("top").reason == .containsKept && plan.item("middle").reason == .containsKept)
        #expect(try plan.item("live").reason == .appRunning)
        #expect(plan.totals.eligible.safeItems == 0 && plan.totals.eligible.safeBytes == 0)
        #expect(try plan.totals.blocked.bytes == plan.item("top").reclaimableBytes)
        #expect(plan.totals.blocked.items == 3)
    }

    @Test func informationalFolderInsideBlocks() async throws {
        let f = try PlanFixture([
            Fixture.rule("outer", "outer", ["~/Library/Example"]),
            Fixture.rule("inner", "inner", ["~/Library/Example/Logs"], tier: .review, disposal: .reportOnly),
        ])
        try f.write("Library/Example/Logs/x")
        #expect(try await f.plan(.deep).item("outer").reason == .containsKept)
    }

    @Test(arguments: [true, false]) func dismissalsProtectWhatIsInsideAndAround(_ named: Bool) async throws {
        var f = try PlanFixture([review("outer", "a"), safe("kept", "a/b"), safe("below", "a/b/c"), safe("free", "d")])
        for path in ["a/x", "a/b/x", "a/b/c/x", "d/x"] { try f.write("Library/Caches/" + path) }
        f.dismissals = [try f.dismissal("Library/Caches/a/b", named: named)]
        let plan = try await f.plan(.deep)
        #expect(try plan.item("outer").reason == .containsKept)
        #expect(try plan.item("kept").reason == .dismissed && plan.item("below").reason == .dismissed)
        #expect(try plan.item("free").selected)
        // Kept without being any rule's candidate now.
        f.rules = [review("outer", "a")]
        f.dismissals = [try f.dismissal("Library/Caches/a/b/c/x", named: named)]
        #expect(try await f.plan(.deep).item("outer").reason == .containsKept)
    }

    @Test func dismissedChildOfOldDownloadsFolderBlocksIt() async throws {
        var f = try PlanFixture([downloads("Old", "Old/deep/secret")])
        try f.write("Downloads/Old/deep/secret")
        f.dismissals = [try f.dismissal("Downloads/Old/deep/secret", named: false)]
        let plan = try await f.plan(.deep)
        #expect(plan.items.map(\.reason) == [.containsKept, .dismissed])
    }

    @Test func twoRulesOnOneObjectCountOnceWithTheStricterState() async throws {
        var f = try PlanFixture([safe("first", "a"), review("second", "A")])
        try f.write("Library/Caches/a/x")
        var plan = try await f.plan(.deep)
        // A case-sensitive volume has no `A`.
        if plan.items.count == 1, plan.items[0].rule == "second" {
            #expect(plan.items[0].authorization == .approval && plan.totals.eligible.safeItems == 0)
            #expect(plan.totals.eligible.reviewBytes == plan.items[0].reclaimableBytes)
        }
        f.rules = [safe("first", "a"), safe("second", "a", running: true)]
        f.apps = ["example"]
        plan = try await f.plan()
        #expect(plan.items.count == 1 && plan.items[0].reason == .appRunning)
    }

    @Test func hardLinksCountOnceAndShareTheirState() async throws {
        var f = try PlanFixture([review("one", "one"), review("two", "two"), safe("folder", "folder")])
        try f.write("Library/Caches/one", 500_000)
        try f.disk.fm.linkItem(atPath: f.home + "/Library/Caches/one", toPath: f.home + "/Library/Caches/two")
        try f.write("Library/Caches/folder/x", 1_000_000)
        var plan = try await f.plan(.deep)
        let one = try #require(try plan.item("one").reclaimableBytes)
        #expect(plan.totals.eligible.reviewBytes == one && plan.totals.selected.reviewBytes == one)
        // A Safe folder with another name of a Review file is Review too, with its contents.
        try f.disk.fm.linkItem(atPath: f.home + "/Library/Caches/one", toPath: f.home + "/Library/Caches/folder/y")
        plan = try await f.plan(.balanced)
        #expect(try plan.item("folder").authorization == .approval && !plan.item("folder").selected)
        let frozen = try await f.frozen(.deep)
        let folder = try #require(frozen.items.values.first { $0.object.rule.id == "folder" })
        #expect(folder.deletion.contents?.count == 2 && folder.nested.isEmpty)
        #expect(frozen.plan.totals.selected.reviewBytes == plan.totals.eligible.reviewBytes)
        // Keeping one name keeps them all.
        f.dismissals = [try f.dismissal("Library/Caches/two")]
        plan = try await f.plan(.deep)
        #expect(try plan.item("one").reason == .dismissed && plan.item("two").reason == .dismissed)
        #expect(try plan.item("folder").reason == .containsKept)
    }

    @Test func mergesAreDeterministic() async throws {
        let f = try PlanFixture([safe("c", "a/b/c", "a/d"), safe("a", "a"), safe("b", "a/b")])
        for path in ["a/b/c/x", "a/d/x", "a/x"] { try f.write("Library/Caches/" + path) }
        let first = try await f.frozen(.balanced).plan
        #expect(first.items.count == 1 && first.items[0].rule == "a")
        #expect(first.items[0].nested.map(\.rule) == ["c", "c", "b"])
        for _ in 0..<3 { #expect(try await f.frozen(.balanced).plan == first) }
    }
}

@Suite struct CleanPlanCoverageTests {
    @Test func missingFoldersAreCompleteAndUnreadableOnesAreNot() async throws {
        let f = try PlanFixture([
            safe("missing", "none"), safe("shut", "shut/{chromiumProfile}"),
            safe("partial", "p/{chromiumProfile}/Cache"),
            safe("around", "p"), safe("free", "free"),
        ])
        for path in ["shut/Default/x", "p/Default/Cache/x", "p/Profile 1/Cache/x", "free/x"] {
            try f.write("Library/Caches/" + path)
        }
        let shut = ["shut", "p/Profile 1"].map { f.home + "/Library/Caches/" + $0 }
        for path in shut { chmod(path, 0) }
        defer { for path in shut { chmod(path, 0o755) } }
        let plan = try await f.plan()
        #expect(!plan.complete)
        #expect(try plan.coverage("missing").status == .complete && plan.coverage("missing").omittedCount == 0)
        #expect(try plan.coverage("shut").status == .unreadable && plan.coverage("shut").omittedCount == nil)
        #expect(try plan.coverage("partial").status == .incomplete && plan.coverage("partial").reason == .readFailed)
        // What was found elsewhere stays available. What could hold the missing part doesn't.
        #expect(try plan.item("partial").selected && plan.item("free").selected)
        #expect(try plan.item("around").reason == .incomplete)
        #expect(try plan.coverage("around").reason == .itemUnreadable && plan.item("around").reclaimableBytes == nil)
    }

    @Test func protectedPlacesAreNotTouchedWithoutAccess() async throws {
        var f = try PlanFixture([
            downloads("Old", "link"), Fixture.rule("outer", "outer", ["~/Downloads"]), safe("free", "a"),
        ])
        try f.write("Downloads/Old/x")
        try f.write("Library/Caches/a/x")
        f.denied = ["downloads", "outer"]
        // Nothing below would fail if it were read: the missing item shows it wasn't.
        let plan = try await f.plan(.deep)
        #expect(plan.items.map(\.rule) == ["free"])
        #expect(try plan.coverage("downloads").status == .needsPermission)
        #expect(try plan.coverage("downloads").omittedCount == nil && !plan.complete)
    }

    @Test func aRuleThatCouldMatchInsideBlocksTheOuterFolder() async throws {
        var f = try PlanFixture([safe("outer", "a"), review("inner", "a/b"), safe("free", "c")])
        for path in ["a/x", "c/x"] { try f.write("Library/Caches/" + path) }
        #expect(try await f.plan().item("outer").selected)
        f.rules[1] = Fixture.rule("inner", "inner", ["~/Library/Caches/a/b"], tier: .review, privateNames: true)
        f.denied = ["inner"]
        let plan = try await f.plan()
        #expect(try plan.item("outer").reason == .incomplete && plan.item("free").selected)
    }

    @Test(arguments: [true, false]) func unavailableTrashBlocksOnlyTrashItems(_ denied: Bool) async throws {
        var f = try PlanFixture([safe("safe", "a"), review("review", "b")])
        for path in ["a/x", "b/x"] { try f.write("Library/Caches/" + path) }
        if denied {
            f.trashDenied = true
        } else {
            try f.disk.fm.moveItem(atPath: f.home + "/.Trash", toPath: f.disk.outside + "/trash")
            try f.disk.fm.createSymbolicLink(atPath: f.home + "/.Trash", withDestinationPath: f.disk.outside + "/trash")
        }
        let plan = try await f.plan(.deep)
        #expect(try plan.item("safe").selected && plan.item("review").reason == .trashUnavailable)
        #expect(try plan.item("review").disposal == .trash)
    }

    @Test func simulatorRowsHaveNoInventedIdentity() async throws {
        let id = UUID().uuidString
        let rule = CleanRule(
            id: "sims", name: "Simulators", group: .init(id: "s", name: "S", symbol: "s"), tier: .review,
            disposal: .reportOnly, regenerates: false, source: .unavailableSimulators, templates: [],
            privateNames: false,
            guards: .init(processes: [], nothingRunningInside: false, minimumAgeDays: nil, keepNewest: nil),
            explanation: .init(why: "w", afterRemoval: "a", unknown: "u", whyNotActing: "n"), paths: [])
        var f = try PlanFixture([rule])
        f.simulators = Data(#"{"devices":{"r":[{"udid":"\#(id)","isAvailable":false}]}}"#.utf8)
        var plan = try await f.plan(.deep)
        #expect(plan.items[0].target == .informational && plan.items[0].count == 1)
        #expect(plan.items[0].reclaimableBytes == nil && plan.items[0].authorization == .none && plan.complete)
        #expect(plan.totals.reportOnly.unknownSizeItems == 1 && plan.totals.reportOnly.bytes == 0)
        let text = String(decoding: try WholeJSON.makeEncoder().encode(plan), as: UTF8.self)
        #expect(text.contains(#""target":{"type":"informational"}"#) && text.contains(#""reclaimableBytes":null"#))
        f.simulators = Data(#"{"devices":{}}"#.utf8)
        #expect(try await f.plan().items.isEmpty)
        f.simulators = nil
        plan = try await f.plan()
        #expect(plan.items.count == 1 && plan.coverage[0].status == .unreadable)
    }

    @Test func planningSimulatorsWritesNoLog() async throws {
        let f = try DeletionFixture()
        let chokepoint = DeletionChokepoint(
            testHome: f.home, live: false, logging: true, tool: .init(testPath: f.root + "/none"))
        #expect(await chokepoint.simulatorList() == Data(#"{"devices":{}}"#.utf8))
        #expect(await DeletionChokepoint(testHome: f.home, live: false).simulatorList() == nil)
        #expect(try f.children(f.home + "/Library/Application Support/Whole").isEmpty)
    }
}

@Suite struct CleanPlanLimitTests {
    private func many(_ count: Int, outer: Bool = true) throws -> PlanFixture {
        let f = try PlanFixture(
            [safe("many", "a/{chromiumProfile}"), safe("free", "b")] + (outer ? [safe("outer", "a")] : []))
        for index in 1...count { try f.write("Library/Caches/a/Profile \(index)/x", index * 10_000) }
        try f.write("Library/Caches/b/x")
        return f
    }

    @Test func itemBudgetKeepsTheLargestAndCountsTheRest() async throws {
        var f = try many(5)
        f.limits.ruleItems = 2
        let plan = try await f.plan()
        let listed = plan.items.filter { $0.rule == "many" }
        #expect(
            listed.compactMap { if case .file(let file) = $0.target { String(file.path.suffix(1)) } else { nil } } == [
                "4", "5",
            ])
        #expect(listed.allSatisfy { $0.selected })
        let coverage = try plan.coverage("many")
        #expect(coverage.status == .incomplete && coverage.reason == .overBudget && coverage.omittedCount == 3)
        #expect(!plan.complete && CleanPlanSummary(plan).coverage == plan.coverage)
        // The folder around the omitted ones could take them. The unrelated cache is fine.
        #expect(try plan.item("outer").reason == .incomplete && plan.item("free").selected)
        let expected = listed.compactMap(\.reclaimableBytes).reduce(0, +)
        #expect(try plan.totals.eligible.safeBytes == expected + (plan.item("free").reclaimableBytes ?? 0))
    }

    @Test func byteBudget() async throws {
        var f = try many(4, outer: false)
        let size = try WholeJSON.makeEncoder().encode(try await f.plan().items[0]).count
        f.limits.ruleBytes = size * 5 / 2
        let plan = try await f.plan()
        #expect(try plan.items.count == 3 && plan.coverage("many").omittedCount == 2)
        f.limits.ruleBytes = 10
        #expect(try await f.plan().items.isEmpty)
    }

    @Test func stoppedSearchHasAnUnknownCount() async throws {
        var f = try many(5)
        f.candidateLimit = 3
        f.limits.ruleItems = 1
        let plan = try await f.plan()
        let coverage = try plan.coverage("many")
        #expect(coverage.reason == .searchLimit && coverage.omittedCount == nil && coverage.status == .incomplete)
        #expect(plan.items.filter { $0.rule == "many" }.allSatisfy { !$0.selected })
        #expect(try plan.item("free").selected)
    }

    @Test func oversizedReplyKeepsNothing() async throws {
        let f = try many(1)
        let summaries = CleanPlanSummaryStore.memory()
        let plans = f.plans(capacity: 1, maxPayloadBytes: 2_000, summaries: summaries)
        #expect(await code { try await plans.plan() } == .replyTooLarge)
        #expect(plans.lastSummary(.balanced) == nil)
        #expect(await code { try await plans.plan() } == .replyTooLarge)  // Not busy: nothing was kept.
    }

    @Test(arguments: [true, false]) func reviewFoldersCarryTheirWholeContents(_ regenerates: Bool) async throws {
        var f = try PlanFixture([review("review", "a", regenerates: regenerates), safe("safe", "b")])
        for path in ["a/x", "a/b/y", "b/x"] { try f.write("Library/Caches/" + path) }
        let frozen = try await f.frozen(.deep)
        let item = try #require(frozen.items.values.first { $0.object.rule.id == "review" }?.deletion)
        #expect(item.contents?.map { String($0.path.dropFirst(item.path.count)) }.sorted() == ["/b", "/b/y", "/x"])
        #expect(try #require(frozen.items.values.first { $0.object.rule.id == "safe" }).deletion.contents == nil)
        // The chokepoint accepts it as planned, and not once anything in it changed.
        let chokepoint = DeletionChokepoint(testHome: f.home, live: false)
        #expect(await chokepoint.run([item]).items[0].outcome == .skipped("dry run"))
        try f.write("Library/Caches/a/b/new")
        #expect(await chokepoint.run([item]).items[0].outcome != .skipped("dry run"))

        f.limits.itemSnapshot = 3
        var plan = try await f.plan(.deep)
        #expect(try plan.item("review").reason == .tooLarge && plan.item("review").reclaimableBytes != nil)
        #expect(try plan.item("safe").selected)
        f.limits = .init()
        f.limits.planSnapshot = 3
        plan = try await f.plan(.deep)
        #expect(try plan.item("review").reason == .tooLarge)
    }

    @Test func mergedItemThatBecameReviewHasASnapshot() async throws {
        let f = try PlanFixture([safe("outer", "a"), review("inner", "a/b")])
        for path in ["a/x", "a/b/y"] { try f.write("Library/Caches/" + path) }
        let item = try #require(try await f.frozen(.deep).items.values.first)
        #expect(item.deletion.contents?.count == 3 && item.deletion.disposal == .trash && !item.deletion.regenerates)
        #expect(item.nested.map(\.rule.id) == ["inner"] && item.nested[0].contents == nil)
    }
}

@Suite struct CleanPlansStoreTests {
    private func fixture() throws -> PlanFixture {
        let f = try PlanFixture([safe("safe", "a"), safe("other", "c"), review("outer", "b"), safe("inner", "b/c")])
        for path in ["a/x", "c/x", "b/c/x"] { try f.write("Library/Caches/" + path) }
        return f
    }

    @Test func aPlanWorksOnceAndShowIsIdentical() async throws {
        let plans = try fixture().plans()
        let plan = try await plans.plan()
        #expect(try await plans.show(plan.id) == plan)
        let reply = try WholeJSON.makeDecoder().decode(CleanPlan.self, from: WholeJSON.makeEncoder().encode(plan))
        #expect(reply == plan)
        let use = try await plans.use(plan.id)
        #expect(use.items.count == 3 && use.items.allSatisfy { $0.deletion.planID == plan.id })
        #expect(await code { try await plans.use(plan.id) } == .cleanPlanUsed)
        #expect(await code { try await plans.show(plan.id) } == .cleanPlanUsed)
        #expect(await code { try await plans.show("x") } == .cleanPlanNotFound)
    }

    @Test func onlySelectedTopLevelItemsCanBeNamed() async throws {
        let plans = try fixture().plans()
        let plan = try await plans.plan(.deep)
        let outer = try plan.item("outer")
        let nested = try #require(outer.nested.first?.id)
        let safe = try plan.item("safe").id
        for ids in [[nested], [safe, nested], ["unknown"], [safe, "unknown"]] {
            #expect(await code { try await plans.use(plan.id, only: Set(ids)) } == .cleanSelectionInvalid)
            #expect(await code { try await plans.use(plan.id, exclude: Set(ids)) } == .cleanSelectionInvalid)
        }
        // Ticked by Deep, and still nothing allows it.
        #expect(await code { try await plans.use(plan.id) } == .cleanApprovalRequired)
        #expect(await code { try await plans.use(plan.id, only: [outer.id]) } == .cleanApprovalRequired)
        // No refusal used it up.
        #expect(try await plans.use(plan.id, only: [safe]).items.map(\.id) == [safe])

        let balanced = try await plans.plan(.balanced)
        let unticked = try balanced.item("outer").id
        #expect(await code { try await plans.use(balanced.id, only: [unticked]) } == .cleanSelectionInvalid)
        #expect(await code { try await plans.use(balanced.id, only: [safe]) } == .cleanSelectionInvalid)
        let rest = try await plans.use(balanced.id, exclude: [try balanced.item("safe").id])
        #expect(rest.items.map(\.object.rule.id) == ["other", "inner"])
        // Nothing left to run isn't a mistake, and uses the plan up like any run.
        let empty = try await plans.plan()
        #expect(try await plans.use(empty.id, only: []).items.isEmpty)
        #expect(await code { try await plans.use(empty.id) } == .cleanPlanUsed)
    }

    @Test func simultaneousUsesHaveOneWinner() async throws {
        let plans = try fixture().plans()
        let id = try await plans.plan().id
        let wins = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<20 { group.addTask { await code { try await plans.use(id) } == nil } }
            return await group.reduce(0) { $0 + ($1 ? 1 : 0) }
        }
        #expect(wins == 1)
    }

    @Test func expiryFollowsTheMonotonicClock() async throws {
        let clock = TestClock()
        let plans = try fixture().plans(clock: clock)
        let plan = try await plans.plan()
        #expect(plan.expiresAt.timeIntervalSince(plan.checkedAt) == 900)
        // Moving the system's time neither extends nor ends it.
        clock.date.withLock { $0 -= 86_400 }
        clock.instant.withLock { $0 += .seconds(899) }
        _ = try await plans.show(plan.id)
        clock.date.withLock { $0 += 10 * 86_400 }
        _ = try await plans.show(plan.id)
        // A night asleep: the continuous clock went on.
        clock.instant.withLock { $0 += .seconds(1) }
        #expect(await code { try await plans.use(plan.id) } == .cleanPlanExpired)
        // Another process has none of them.
        #expect(await code { try await fixture().plans().show(plan.id) } == .cleanPlanNotFound)
    }

    @Test func aFullStoreRefusesNewPlansAndKeepsLiveOnes() async throws {
        let clock = TestClock()
        let summaries = CleanPlanSummaryStore.memory()
        let plans = try fixture().plans(capacity: 2, summaries: summaries, clock: clock)
        let first = try await plans.plan()
        let second = try await plans.plan(.deep)
        clock.date.withLock { $0 += 60 }
        #expect(await code { try await plans.plan() } == .cleanPlansBusy)
        #expect(plans.lastSummary(.balanced)?.checkedAt == first.checkedAt)
        #expect(try await plans.show(first.id) == first)
        #expect(try await plans.show(second.id) == second)
        _ = try await plans.use(first.id)
        _ = try await plans.plan()
        #expect(await code { try await plans.plan() } == .cleanPlansBusy)
        clock.instant.withLock { $0 += CleanPlans.lifetime }
        _ = try await plans.plan()
    }

    @Test func concurrentPlansNeverPassTheCapacity() async throws {
        let plans = try fixture().plans(capacity: 2)
        let made = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<8 { group.addTask { await code { try await plans.plan() } == nil } }
            return await group.reduce(0) { $0 + ($1 ? 1 : 0) }
        }
        #expect(made == 2)
    }

    @Test func cancelledPlansKeepNothing() async throws {
        let plans = try fixture().plans()
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            return try await plans.plan()
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(plans.lastSummary(.balanced) == nil)
    }

    @Test func summariesArePerPresetAndSurviveARestart() async throws {
        let suite = "CleanPlanTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        CleanPresetSetting(preset: .light).save(to: defaults)
        let f = try fixture()
        let plans = f.plans(summaries: .defaults(defaults))
        #expect(plans.lastSummary(.balanced) == nil)
        let balanced = try await plans.plan()
        _ = try await plans.plan(.deep)
        // Reading one needs no planner: the fixture's files are gone.
        try f.disk.fm.removeItem(atPath: f.home + "/Library/Caches")
        let restarted = f.plans(summaries: .defaults(defaults))
        #expect(restarted.lastSummary(.balanced) == CleanPlanSummary(balanced))
        #expect(restarted.lastSummary(.deep)?.totals.selected.reviewBytes != 0)
        #expect(restarted.lastSummary(.light) == nil)
        #expect(CleanPresetSetting(defaults: defaults).preset == .light)
        defaults.set(Data("junk".utf8), forKey: "WholeCleanSummary.balanced")
        #expect(restarted.lastSummary(.balanced) == nil)
    }

    @Test func rememberedPresetDefaultsToBalanced() throws {
        let suite = "CleanPlanTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(CleanPresetSetting(defaults: defaults).preset == .balanced)
        defaults.set("new", forKey: CleanPresetSetting.key)
        #expect(CleanPresetSetting(defaults: defaults).preset == .balanced)
    }
}

@Suite struct CleanPlanPrivacyTests {
    @Test func onlyTopLevelDownloadsNamesShow() {
        let home = "/Users/example"
        func shown(_ path: String) -> String {
            let value = CleanPrivacy.shown(home + path, home: home)
            return String(value.path.dropFirst(home.count)) + (value.redacted ? " redacted" : "")
        }
        #expect(shown("/Library/Caches/a/b") == "/Library/Caches/a/b")
        #expect(shown("/Downloads/Old") == "/Downloads/Old")
        #expect(shown("/downloads/Old/deep/secret") == "/downloads/Old redacted")
        #expect(shown("/Library/Containers/app/Data/x") == "/Library/Containers/app redacted")
        #expect(shown("/Library/Mail/V10/x") == "/Library/Mail redacted")
        #expect(shown("/Code/My.photoslibrary/x") == "/Code/My.photoslibrary redacted")
    }

    @Test func namesAppearOnlyInTheLivePlan() async throws {
        var f = try PlanFixture([downloads("Secret top", "Secret top/secret deep")])
        try f.write("Downloads/Secret top/secret deep")
        let progress = Mutex<[CleanPlanProgress]>([])
        let plans = f.plans()
        let plan = try await plans.plan(.balanced) { value in progress.withLock { $0.append(value) } }
        func text(_ value: some Encodable) throws -> String {
            String(decoding: try WholeJSON.makeEncoder().encode(value), as: UTF8.self).lowercased()
        }
        #expect(try text(plan).contains("secret top") && !text(plan).contains("secret deep"))
        #expect(
            plan.items.compactMap { if case .file(let file) = $0.target { file.pathRedacted } else { nil } } == [
                false, true,
            ])
        #expect(
            try !text(CleanPlanSummary(plan)).contains("secret") && !text(progress.withLock { $0 }).contains("secret"))
        #expect(progress.withLock { $0 }.contains { $0.phase == .measuring && $0.total == 2 })
        f.limits.ruleItems = 1
        #expect(try await !text(f.plan().coverage).contains("secret"))
    }

    @Test func planningChangesNothing() async throws {
        let fixture = try CleanPlanFixture.makeHome()
        let home = fixture.path
        defer { withExtendedLifetime(fixture) {} }
        func state() throws -> [String] {
            let files = try #require(FileManager.default.enumerator(atPath: home))
            return files.compactMap { $0 as? String }.sorted().map { path in
                var info = stat()
                lstat(home + "/" + path, &info)
                return
                    "\(path) \(info.st_ino) \(info.st_mtimespec) \(info.st_ctimespec) \(info.st_size) \(info.st_mode)"
            }
        }
        let before = try state()
        for preset in CleanPreset.allCases { _ = try await CleanPlanFixture.planner(home: fixture).draft(preset) }
        #expect(try state() == before)
        #expect(!before.contains { $0.contains("Application Support") })
    }

    @Test func theDebugFixtureShowsEveryState() async throws {
        let fixture = try CleanPlanFixture.makeHome()
        let home = fixture.path
        #expect(home.contains("/whole-clean-fixture-") && home != userHomeDirectory())
        let plans = CleanPlans(planner: CleanPlanFixture.planner(home: fixture), summaries: .memory())
        let plan = try await plans.plan(.deep)
        #expect(try plan.item("fixture-safe").authorization == .automatic)
        #expect(try plan.item("fixture-running").reasonApp == CleanPlanFixture.runningApp)
        #expect(try plan.item("fixture-outer").nested.map(\.rule) == ["fixture-inner"])
        #expect(try plan.item("fixture-outer").authorization == .approval)
        #expect(try plan.item("fixture-suite").reason == .containsKept)
        #expect(try plan.item("fixture-logs").reason == .reportOnly)
        #expect(try plan.coverage("fixture-needs-permission").status == .needsPermission)
        #expect(try plan.coverage("fixture-partial").status == .incomplete)
        #expect(plan.items.filter { $0.rule == "fixture-downloads" && $0.selected }.count == 2)
        #expect(
            plan.items.contains {
                if case .file(let file) = $0.target {
                    file.path.hasSuffix(CleanPlanFixture.disguisedName)
                } else {
                    false
                }
            })
        #expect(
            plan.items.allSatisfy {
                if case .file(let file) = $0.target { file.path.hasPrefix(home + "/") } else { true }
            })
    }

    @Test func debugPlansKeepTheFixtureAliveAndRemoveItOnRelease() async throws {
        var plans: CleanPlans? = try CleanPlanFixture.make(summaries: .memory())
        let home = try #require(plans?.planner.home)
        var sibling: CleanPlanFixture.Home? = try CleanPlanFixture.makeHome()
        let siblingPath = try #require(sibling?.path)
        try FileManager.default.createSymbolicLink(atPath: home + "/sibling", withDestinationPath: siblingPath)

        let plan = try await #require(plans).plan(.deep)
        #expect(try plan.coverage("fixture-partial").status == .incomplete)
        #expect(FileManager.default.fileExists(atPath: home))

        plans = nil
        #expect(!FileManager.default.fileExists(atPath: home))
        #expect(FileManager.default.fileExists(atPath: siblingPath + "/Library/Caches/example-tool/packages/data"))
        sibling = nil
        #expect(!FileManager.default.fileExists(atPath: siblingPath))
    }

    @Test func debugHomeCleansUpAfterFailedSetup() throws {
        var path: String?
        #expect(throws: POSIXError(.EIO)) {
            try CleanPlanFixture.makeHome { home in
                path = home
                try Data([7]).write(to: URL(filePath: home + "/partial"))
                throw POSIXError(.EIO)
            }
        }
        #expect(try !FileManager.default.fileExists(atPath: #require(path)))
    }

    @Test func debugHomeLeavesAReplacementAtItsOldPath() throws {
        var fixture: CleanPlanFixture.Home? = try CleanPlanFixture.makeHome()
        let path = try #require(fixture?.path)
        let sibling = try CleanPlanFixture.makeHome()
        defer { withExtendedLifetime(sibling) {} }
        let relocated = sibling.path + "/relocated"
        try FileManager.default.moveItem(atPath: path, toPath: relocated)
        try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: sibling.path)
        defer { unlink(path) }

        fixture = nil
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: path) == sibling.path)
        let data = relocated + "/Library/Caches/example-profiles/Profile 1/Cache/data"
        #expect(FileManager.default.fileExists(atPath: data))
    }
}
