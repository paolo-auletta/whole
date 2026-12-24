import Darwin
import Foundation
import Synchronization
import Testing

@testable import WholeKit

/// What the guards see, changed by a test while a run is going.
final class World: Sendable {
    struct State: Sendable {
        var apps: [String]? = []
        var processReads = 0
        var onApps: (@Sendable () -> Void)?
        var dismissals: [CleanDismissal] = []
        var now = Date()
        var denied: Set<String> = []
    }
    let state = Mutex(State())
    func set(_ change: (inout State) -> Void) { state.withLock { change(&$0) } }
}

/// A fake home with made-up rules, its plans, and an engine whose gates a test opens.
final class EngineFixture: Sendable {
    let disk: DeletionFixture
    let world = World()
    let plans: CleanPlans
    private final class Clock: Sendable { let value = Mutex(ContinuousClock.now) }
    private let clock = Clock()

    static let open = DeletionGates(safeDeletion: true, reviewTrash: true)
    static let guarded = CleanRule.ProcessGuard(
        app: "Example", bundleID: "example", executable: nil, family: [], singletonLock: nil)

    init(_ rules: [CleanRule], _ files: String...) throws {
        let disk = try DeletionFixture()
        let world = world
        self.disk = disk
        let sources = CleanProcessCheck.Sources(
            apps: {
                world.state.withLock { $0.onApps }?()
                return world.state.withLock { $0.apps }.map {
                    .init($0.map { RunningApp(pid: 1, bundleID: $0, bundlePath: nil, name: nil, policy: .regular) })
                }
            },
            processes: {
                world.set { $0.processReads += 1 }; return .init([])
            }, resolve: { .path($0) }, fileIdentity: { _ in .missing },
            readlink: { _ in .absent }, probe: { _ in ESRCH }, hostname: { nil }, protected: { _ in false })
        let planner = CleanPlanner(
            testHome: disk.home, catalog: .init(version: 1, groups: [], rules: rules),
            matcher: CleanRuleMatcher(
                testHome: disk.home, sources: sources, now: { world.state.withLock { $0.now } }),
            dismissals: { world.state.withLock { $0.dismissals } },
            canOpen: { rule in world.state.withLock { !$0.denied.contains(rule?.id ?? "trash") } })
        let clock = clock
        plans = CleanPlans(
            planner: planner, summaries: .init(load: { _ in nil }, save: { _ in }), capacity: 4,
            clock: { clock.value.withLock { $0 } })
        for file in files { try write(file) }
    }

    func advance(_ duration: Duration) { clock.value.withLock { $0 += duration } }

    func path(_ name: String) -> String { disk.home + "/" + name }
    func write(_ name: String, _ bytes: Int = 10_000) throws {
        try disk.directory((path(name) as NSString).deletingLastPathComponent)
        try Data(repeating: 7, count: bytes).write(to: URL(filePath: path(name)))
    }
    func exists(_ name: String) -> Bool { disk.exists(path(name)) }
    func dismissal(_ name: String, named: Bool) throws -> CleanDismissal {
        var info = stat()
        try #require(lstat(path(name), &info) == 0)
        return .init(path: named ? path(name) : nil, device: info.st_dev, inode: info.st_ino)
    }

    func chokepoint(
        _ gates: DeletionGates = open, _ hooks: DeletionWorker.Hooks = .init(),
        tool: OwningToolConfiguration = .init(testPath: nil),
        logSync: @escaping @Sendable (Int32) throws -> Void = { try DeletionFS.sync($0) },
        receiptSync: @escaping @Sendable (Int32) throws -> Void = { try DeletionFS.sync($0) }
    ) -> DeletionChokepoint {
        DeletionChokepoint(
            testHome: disk.home, gates: gates, hooks: hooks, logging: true, tool: tool, logSync: logSync,
            receipts: DeletionReceipts(home: disk.home, sync: receiptSync))
    }
    func engine(_ gates: DeletionGates = open, _ hooks: DeletionWorker.Hooks = .init()) -> CleanEngine {
        CleanEngine(chokepoint: chokepoint(gates, hooks))
    }
    func log() throws -> [OperationsLogEntry] { try OperationsLogWriter(home: disk.home).read() }

    /// Plans, then runs it all with `safe`.
    func runSafe(
        _ gates: DeletionGates = open, _ hooks: DeletionWorker.Hooks = .init(),
        before change: () throws -> Void = {}
    ) async throws -> CleanRunResult {
        let plan = try await plans.plan()
        try change()
        return try await engine(gates, hooks).run(.init(planID: plan.id, command: .safe), of: plans, origin: .cli)
    }

    /// Everything in the home folder except Whole's log and receipts.
    func tree() throws -> [String] {
        let files = try #require(FileManager.default.enumerator(atPath: disk.home))
        return files.compactMap { $0 as? String }.filter {
            !$0.contains("OperationsLog") && !$0.contains("CleanReceipts")
        }.sorted().map { name in
            var info = stat()
            lstat(path(name), &info)
            // The log and receipt folders are made in this one.
            let changes =
                name.hasSuffix("Application Support/Whole")
                ? "" : "\(info.st_size) \(info.st_mtimespec) \(info.st_ctimespec)"
            return "\(name) \(info.st_ino) \(info.st_mode) \(changes)"
        }
    }
}

private func safe(_ id: String, _ path: String, running: Bool = false) -> CleanRule {
    CleanPlanFixture.rule(
        id, id, ["~/Library/Caches/" + path], processes: running ? [EngineFixture.guarded] : [])
}
private func review(_ id: String, _ path: String, regenerates: Bool = false) -> CleanRule {
    CleanPlanFixture.rule(id, id, ["~/Library/Caches/" + path], tier: .review, regenerates: regenerates)
}
private let a = "Library/Caches/a"
private let b = "Library/Caches/b"
private let c = "Library/Caches/c"

private func code(_ work: () async throws -> some Sendable) async -> WholeError.Code? {
    do { _ = try await work() } catch { return (error as? WholeError)?.code }
    return nil
}

@Suite struct CleanEngineRunTests {
    @Test func safeDeletionReportsOnlyRemovedItems() async throws {
        let f = try EngineFixture([safe("one", "a", running: true), safe("two", "b")], a + "/file", b + "/file")
        let result = try await f.runSafe(EngineFixture.open) {
            f.world.set { $0.apps = ["example"] }
        }
        let (message, warning) = await CleanReviewController.runOutcome(result)
        #expect(warning && message.hasPrefix("1 deleted, 1 skipped."))
        #expect(f.exists(a + "/file") && !f.exists(b + "/file"))
    }

    @Test func partialDryRunReportsPassedAndSkippedWithoutRemovingEither() async throws {
        let f = try EngineFixture([safe("one", "a", running: true), safe("two", "b")], a + "/file", b + "/file")
        let result = try await f.runSafe(.dryRun) {
            f.world.set { $0.apps = ["example"] }
        }
        let (message, warning) = await CleanReviewController.runOutcome(result)
        #expect(warning && message == "Safe dry run: 1 passed, 1 skipped. No files removed.")
        #expect(f.exists(a + "/file") && f.exists(b + "/file"))
    }

    @Test func processListsAreSharedOnlyWithinOnePass() async throws {
        let rule = try ShippedCatalog.rule("go-build-cache")
        let f = try EngineFixture([rule], "Library/Caches/go-build/00/file", "Library/Caches/go-build/fe/file")
        let result = try await f.runSafe(.dryRun) {
            f.world.set { $0.processReads = 0 }
        }
        #expect(result.items.count == 2 && result.items.allSatisfy { $0.outcome == .wouldDelete })
        // A fresh list before and after each item's walk, regardless of the number of guards.
        #expect(f.world.state.withLock { $0.processReads } == 4)
    }

    @Test(arguments: [false, true])
    func changesAfterStagingRestoreTheCache(_ keepAdded: Bool) async throws {
        let f = try EngineFixture([safe("one", "a", running: true)], a + "/file")
        let keep = try f.dismissal(a + "/file", named: true)
        let result = try await f.runSafe(
            EngineFixture.open,
            .init(afterStaging: {
                f.world.set {
                    if keepAdded { $0.dismissals = [keep] } else { $0.apps = ["example"] }
                }
            }))
        #expect(result.items.first?.outcome == .skipped)
        #expect(f.exists(a + "/file"))
    }

    @Test func stagedMutationDuringActivityCheckRestoresCache() async throws {
        let f = try EngineFixture([safe("one", "a", running: true)], a + "/nested/original")
        let folder = f.disk.staging + "/Objects"
        let result = try await f.runSafe(
            EngineFixture.open,
            .init(beforeRemoval: {
                let token = try #require(FileManager.default.contentsOfDirectory(atPath: folder).first)
                f.world.set {
                    $0.onApps = {
                        try? Data("new".utf8).write(to: URL(filePath: folder + "/" + token + "/nested/new"))
                    }
                }
            }))
        #expect(result.items.first?.outcome == .skipped)
        #expect(f.exists(a + "/nested/original") && f.exists(a + "/nested/new"))
    }

    @Test func appStartingAfterPreflightStopsStaging() async throws {
        let f = try EngineFixture([safe("one", "a", running: true)], a + "/file")
        let result = try await f.runSafe(
            .init(safeDeletion: true, reviewTrash: false),
            .init(afterValidation: { f.world.set { $0.apps = ["example"] } }))
        #expect(result.items.map(\.reason) == [.appRunning])
        #expect(f.exists(a + "/file"))
    }

    @Test(arguments: [false, true])
    func nestedCacheChangeRequiresFreshPlan(_ live: Bool) async throws {
        let f = try EngineFixture([safe("one", "a")], a + "/nested/original")
        let result = try await f.runSafe(.init(safeDeletion: live, reviewTrash: false)) {
            try f.write(a + "/nested/new")
        }
        #expect(result.items.map(\.reason) == [.changed])
        #expect(f.exists(a + "/nested/new") && f.exists(a + "/nested/original"))
    }

    @Test(arguments: ["Library/Caches", a, a + "/original"])
    func keepAddedDuringPreflightPreventsRemoval(_ path: String) async throws {
        let f = try EngineFixture([safe("one", "a")], a + "/original")
        let keep = try f.dismissal(path, named: true)
        let result = try await f.runSafe(
            EngineFixture.open,
            .init(afterValidation: {
                f.world.set { $0.dismissals = [keep] }
            }))
        #expect(result.items.first?.outcome == .skipped)
        #expect(f.exists(a + "/original"))
    }

    @Test func keptFileLinkedDuringStagingRollsBack() async throws {
        let f = try EngineFixture([safe("one", "a")], a + "/original", b + "/keep")
        let keep = try f.dismissal(b + "/keep", named: true)
        f.world.set { $0.dismissals = [keep] }
        let result = try await f.runSafe(
            EngineFixture.open,
            .init(afterValidation: {
                try FileManager.default.linkItem(atPath: f.path(b + "/keep"), toPath: f.path(a + "/linked"))
            }))
        #expect(result.items.map(\.reason) == [.containsKept])
        #expect(f.exists(a + "/original") && f.exists(a + "/linked") && f.exists(b + "/keep"))
    }

    @Test func unwritableDescendantsBlockBeforeAnyRemoval() async throws {
        let f = try EngineFixture([safe("one", "a")], a + "/original", a + "/locked/x")
        let folder = f.path(a + "/locked")
        defer { _ = chmod(folder, 0o700) }
        let result = try await f.runSafe { try #require(chmod(folder, 0o500) == 0) }
        #expect(result.items.first?.outcome == .skipped)
        #expect(f.exists(a + "/original") && f.exists(a + "/locked/x"))
        let plan = try await f.plans.plan()
        #expect(plan.items.first?.isExecutable == false)
    }

    @Test func datalessAndLockedFlagsBlockBeforeOpening() throws {
        try DeletionWorker.checkFlags(0)
        for flag in [
            UInt32(SF_DATALESS), UInt32(UF_IMMUTABLE), UInt32(SF_IMMUTABLE), UInt32(UF_APPEND), UInt32(SF_APPEND),
        ] {
            #expect(throws: DeletionFailure.self) { try DeletionWorker.checkFlags(flag) }
        }
    }

    @Test func safeOnADeepPlanTouchesOnlySafeItems() async throws {
        let f = try EngineFixture([safe("one", "a"), review("two", "b")], a + "/x", b + "/x")
        let plan = try await f.plans.plan(.deep)
        let progress = Mutex<[CleanRunProgress]>([])
        let result = try await f.engine().run(.init(planID: plan.id, command: .safe), of: f.plans, origin: .app) {
            value in progress.withLock { $0.append(value) }
        }
        #expect(!f.exists(a) && f.exists(b + "/x"))
        let item = try #require(plan.items.first { $0.rule == "one" })
        #expect(result.items.map(\.id) == [item.id] && result.items[0].outcome == .deleted)
        #expect(result.items[0].estimatedBytes == item.reclaimableBytes && result.items[0].label == "one")
        #expect(!result.dryRun && result.closedGates.isEmpty && result.stopped == nil && result.succeeded)
        #expect(result.totals.deleted == .init(bytes: item.reclaimableBytes ?? 0, items: 1))
        #expect(result.freeSpaceChange != nil && !result.logFailed && result.recovery == nil)
        #expect(progress.withLock { $0 }.map(\.done) == [0, 1])
        #expect(progress.withLock { $0.last?.estimatedDeletedBytes } == item.reclaimableBytes)
        // One run in the log, with the result's id.
        let log = try f.log()
        #expect(log.map(\.kind) == ["start", "item", "run"])
        #expect(log.allSatisfy { $0.runID == result.runID && $0.planID == plan.id })
        #expect(log[0].dryRun == false && log[2].dryRun == false && log[0].origin == "app" && log[2].origin == "app")
        #expect(log[1].itemID == item.id && log[1].path == f.path(a))
        try f.disk.sentinelSurvives()
    }

    @Test func refusalsRunNothingAndLeaveThePlanUsable() async throws {
        let f = try EngineFixture(
            [
                safe("one", "a"), review("outer", "b"), safe("inner", "b/in"), safe("busy", "c", running: true),
                CleanPlanFixture.rule("logs", "logs", ["~/Library/Logs"], tier: .review, disposal: .reportOnly),
            ], a + "/x", b + "/in/x", c + "/x", "Library/Logs/x")
        f.world.set { $0.apps = ["example"] }
        let plan = try await f.plans.plan(.deep)
        func id(_ rule: String) throws -> String { try #require(plan.items.first { $0.rule == rule }?.id) }
        let nested = try #require(plan.items.first { $0.rule == "outer" }?.nested.first?.id)
        let before = try f.tree()
        let engine = f.engine()
        func refused(_ command: CleanRunCommand, _ ids: [String]?) async -> WholeError.Code? {
            await code {
                try await engine.run(
                    .init(planID: plan.id, command: command, only: ids.map(Set.init)), of: f.plans, origin: .cli)
            }
        }
        for command in [CleanRunCommand.safe, .apply] {
            for bad in [nested, "unknown", try id("busy"), try id("logs"), f.path(a)] {
                #expect(await refused(command, [try id("one"), bad]) == .cleanSelectionInvalid)
            }
        }
        #expect(await refused(.safe, [try id("outer")]) == .cleanSelectionInvalid)
        #expect(await refused(.apply, [try id("outer")]) == .cleanApprovalRequired)
        #expect(await refused(.apply, nil) == .cleanApprovalRequired)
        // Unticked, it can't be named at all.
        let balanced = try await f.plans.plan()
        let unticked = try #require(balanced.items.first { $0.rule == "outer" }?.id)
        #expect(
            await code {
                try await engine.run(
                    .init(planID: balanced.id, command: .apply, only: [unticked]), of: f.plans, origin: .cli)
            } == .cleanSelectionInvalid)
        #expect(try f.tree() == before && f.log().isEmpty)
        // Narrowed to Safe items, `apply` needs no approval.
        let result = try await engine.run(
            .init(planID: plan.id, command: .apply, exclude: [try id("outer")]), of: f.plans, origin: .cli)
        #expect(result.items.map(\.rule) == ["one"] && result.command == .apply && f.exists(b + "/in/x"))
        #expect(await refused(.safe, nil) == .cleanPlanUsed)

        f.advance(CleanPlans.lifetime)
        #expect(
            await code {
                try await engine.run(.init(planID: balanced.id, command: .safe), of: f.plans, origin: .cli)
            } == .cleanPlanExpired)
    }

    @Test func dryRunsCheckEverythingAndChangeOnlyTheLog() async throws {
        let f = try EngineFixture([safe("one", "a"), safe("two", "b", running: true)], a + "/x", b + "/x")
        let before = try f.tree()
        let result = try await f.runSafe(.dryRun) { f.world.set { $0.apps = ["example"] } }
        #expect(result.dryRun && result.closedGates == [.safeDeletion] && result.succeeded)
        #expect(result.items.map(\.outcome) == [.wouldDelete, .skipped])
        #expect(result.items[0].reason == nil)
        #expect(result.items[1].reason == .appRunning && result.items[1].reasonApp == "Example")
        #expect(result.totals.wouldDelete.items == 1 && result.totals.wouldDelete.bytes > 0)
        #expect(result.totals.deleted.bytes == 0 && result.totals.trashed.bytes == 0)
        #expect(result.freeSpaceChange == nil && result.recovery == nil)
        #expect(try f.tree() == before)
        let log = try f.log()
        #expect(log.map(\.kind) == ["start", "item", "item", "run"] && log.allSatisfy { $0.runID == result.runID })
        #expect(log[0].dryRun == true && log[3].dryRun == true)
        #expect(log[1].reason == "dry run" && log[2].reason == "appRunning")
    }

    @Test func nothingSelectedSucceeds() async throws {
        let f = try EngineFixture([review("one", "a")], a + "/x")
        let plan = try await f.plans.plan(.deep)
        let engine = f.engine()
        let result = try await engine.run(.init(planID: plan.id, command: .safe), of: f.plans, origin: .cli)
        #expect(result.items.isEmpty && result.succeeded && result.totals == .init())
        #expect(try f.log().map(\.kind) == ["start", "run"] && f.log().allSatisfy { $0.planID == plan.id })
        #expect(!f.disk.exists(f.disk.staging))
    }

    @Test func simultaneousRunsGiveOne() async throws {
        let f = try EngineFixture([safe("one", "a"), safe("two", "b")], a + "/x", b + "/x")
        let (plan, engine) = (try await f.plans.plan(), f.engine())
        let codes = await withTaskGroup(of: WholeError.Code?.self) { group in
            for index in 0..<12 {
                group.addTask {
                    await code {
                        try await engine.run(
                            .init(planID: plan.id, command: index.isMultiple(of: 2) ? .safe : .apply), of: f.plans,
                            origin: .cli)
                    }
                }
            }
            return await group.reduce(into: []) { $0.append($1) }
        }
        #expect(codes.count { $0 == nil } == 1 && codes.count { $0 == .cleanPlanUsed } == 11)
        #expect(try f.log().map(\.kind) == ["start", "item", "item", "run"])
    }

    @Test func theDebugFixtureRunsDry() async throws {
        let plans = try CleanPlanFixture.make(summaries: .init(load: { _ in nil }, save: { _ in }))
        let home = try #require(plans.planner.home)
        defer { withExtendedLifetime(plans) {} }
        let engine = CleanPlanFixture.engine(for: plans)
        let plan = try await plans.plan(.deep)
        #expect(
            await code {
                try await engine.run(.init(planID: plan.id, command: .apply), of: plans, origin: .cli)
            } == .cleanApprovalRequired)
        let result = try await engine.run(.init(planID: plan.id, command: .safe), of: plans, origin: .cli)
        #expect(result.dryRun && !result.items.isEmpty && result.items.allSatisfy { $0.outcome == .wouldDelete })
        #expect(FileManager.default.fileExists(atPath: home + "/Library/Caches/example-tool/packages/data"))
    }

    @Test func aLiveRunThatRemovesNothingFails() async throws {
        let f = try EngineFixture([safe("one", "a", running: true)], a + "/x")
        let result = try await f.runSafe { f.world.set { $0.apps = ["example"] } }
        #expect(!result.dryRun && !result.succeeded && f.exists(a + "/x") && !f.disk.exists(f.disk.staging))
    }

    @Test func unknownSizesStayUnknown() throws {
        let item = CleanRunItem(
            id: "1", rule: "r", label: "l", tier: .safe, disposal: .delete, outcome: .deleted, reason: nil,
            reasonApp: nil, estimatedBytes: nil)
        var totals = CleanRunTotals()
        totals.add(item)
        #expect(totals.deleted == .init(bytes: 0, items: 1, unknownSizeItems: 1))
        let text = String(decoding: try WholeJSON.makeEncoder().encode(item), as: UTF8.self)
        #expect(text.contains(#""estimatedBytes":null"#))
        var value = DeletionResult(path: "/x", outcome: .skipped("dry run"), deletedBytes: 0, trashedBytes: 0)
        value.estimatedBytes = nil
        #expect(OperationsLogEntry.item(value, runID: "r").estimatedBytes == nil)
        let summary = OperationsLogEntry.summary(.init(items: [value], freeSpaceChange: nil), runID: "r")
        #expect(summary.totals?.unknownSizeItems == 1 && summary.totals?.skippedBytes == 0)
    }

    @Test func aFailedLogStopsTheRunAndSaysSo() async throws {
        let f = try EngineFixture([safe("one", "a")], a + "/x")
        let plan = try await f.plans.plan()
        let engine = CleanEngine(chokepoint: f.chokepoint(logSync: { _ in throw POSIXError(.EIO) }))
        let result = try await engine.run(.init(planID: plan.id, command: .safe), of: f.plans, origin: .cli)
        #expect(result.logFailed && result.items.map(\.reason) == [.logUnavailable] && f.exists(a + "/x"))
    }

    @Test func noRunStartsATool() async throws {
        let f = try EngineFixture([safe("one", "a")], a + "/x")
        let calls = f.disk.root + "/calls"
        let script = f.disk.root + "/tool"
        try Data("#!/bin/sh\necho x >> '\(calls)'\n".utf8).write(to: URL(filePath: script))
        #expect(chmod(script, 0o755) == 0)
        let engine = CleanEngine(chokepoint: f.chokepoint(tool: .init(testPath: script)))
        let plan = try await f.plans.plan()
        await engine.startLaunchRecovery()
        _ = try await engine.run(.init(planID: plan.id, command: .safe), of: f.plans, origin: .cli)
        #expect(!f.exists(a) && !f.disk.exists(calls))
    }
}

@Suite struct CleanEngineGuardTests {
    enum Flip: CaseIterable { case running, unknown, dismissed, dismissedInside, access }

    private func flip(_ flip: Flip, _ f: EngineFixture) throws -> CleanRunItem.Reason {
        switch flip {
        case .running: f.world.set { $0.apps = ["example"] }
        case .unknown: f.world.set { $0.apps = nil }
        case .dismissed:
            let value = try f.dismissal(b, named: true)
            f.world.set { $0.dismissals = [value] }
        case .dismissedInside:
            let value = try f.dismissal(b + "/deep/x", named: false)
            f.world.set { $0.dismissals = [value] }
        case .access: f.world.set { $0.denied = ["two"] }
        }
        return switch flip {
        case .running: .appRunning
        case .unknown: .processUnknown
        case .dismissed: .dismissed
        case .dismissedInside: .containsKept
        case .access: .guardUnknown
        }
    }

    private func fixture() throws -> EngineFixture {
        let two = CleanPlanFixture.rule(
            "two", "two", ["~/Library/Caches/b"], privateNames: true, processes: [EngineFixture.guarded])
        return try EngineFixture([safe("one", "a"), two], a + "/x", b + "/deep/x")
    }

    @Test(arguments: Flip.allCases) func aGuardFlipsAfterPlanning(_ kind: Flip) async throws {
        let f = try fixture()
        let reason = Mutex(CleanRunItem.Reason.unknown)
        let result = try await f.runSafe {
            let value = try flip(kind, f); reason.withLock { $0 = value }
        }
        #expect(result.items.map(\.outcome) == [.deleted, .skipped])
        #expect(result.items[1].reason == reason.withLock { $0 } && f.exists(b + "/deep/x"))
    }

    /// Each item is asked about after the one before it is finished, never once for all.
    @Test(arguments: Flip.allCases) func aGuardFlipsBetweenTwoItems(_ kind: Flip) async throws {
        let f = try fixture()
        let reason = Mutex(CleanRunItem.Reason.unknown)
        let hooks = DeletionWorker.Hooks(afterDisposal: {
            let value = try flip(kind, f)
            reason.withLock { $0 = value }
        })
        let result = try await f.runSafe(EngineFixture.open, hooks)
        #expect(result.items.map(\.outcome) == [.deleted, .skipped])
        #expect(result.items[1].reason == reason.withLock { $0 } && f.exists(b + "/deep/x"))
    }

    @Test func ageAndNewestVersionsAreCheckedAgain() async throws {
        let f = try EngineFixture(
            [
                CleanPlanFixture.rule("old", "old", ["~/Library/Caches/a"], minimumAgeDays: 30),
                CleanPlanFixture.rule(
                    "versions", "versions", ["~/Library/Caches/v/{deviceSupportVersion}"], keepNewest: 1),
            ], a + "/deep/x", "Library/Caches/v/17.0/x", "Library/Caches/v/18.0/x")
        f.world.set { $0.now = Date().addingTimeInterval(40 * 86_400) }
        // The newest went away, so the older one is now the one to keep. And the clock was wrong.
        var result = try await f.runSafe {
            try f.disk.fm.removeItem(atPath: f.path("Library/Caches/v/18.0"))
            f.world.set { $0.now = Date() }
        }
        #expect(result.items.map(\.reason) == [.tooRecent, .keptNewest] && result.totals.deleted.items == 0)
        // A hole in the list, and a folder that can't be read: unknown.
        f.world.set { $0.now = Date().addingTimeInterval(40 * 86_400) }
        try f.write("Library/Caches/v/18.0/x")
        result = try await f.runSafe {
            try f.disk.fm.createSymbolicLink(
                atPath: f.path("Library/Caches/v/19.0"), withDestinationPath: "18.0")
            chmod(f.path(a + "/deep"), 0)
        }
        chmod(f.path(a + "/deep"), 0o755)
        #expect(result.items.map(\.reason) == [.guardUnknown, .guardUnknown])
        try f.disk.fm.removeItem(atPath: f.path("Library/Caches/v/19.0"))
        result = try await f.runSafe()
        #expect(result.totals.deleted.items == 2 && f.exists("Library/Caches/v/18.0/x"))
    }

    @Test func aNestedItemsGuardSkipsTheMergedOne() async throws {
        let f = try EngineFixture([safe("outer", "a"), safe("inner", "a/in", running: true)], a + "/x", a + "/in/x")
        let result = try await f.runSafe { f.world.set { $0.apps = ["example"] } }
        #expect(result.items.map(\.rule) == ["outer"] && result.items[0].reason == .appRunning)
        #expect(f.exists(a + "/x") && f.exists(a + "/in/x"))
    }

    @Test func everyRuleThatMatchedOneObjectIsAsked() async throws {
        let f = try EngineFixture([safe("first", "a"), safe("second", "a", running: true)], a + "/x")
        let result = try await f.runSafe { f.world.set { $0.apps = ["example"] } }
        #expect(result.items.map(\.reason) == [.appRunning])
    }

    @Test func anItemReplacedOrGoneIsSkipped() async throws {
        let f = try EngineFixture([safe("one", "a"), safe("two", "b")], a + "/x", b + "/x")
        let result = try await f.runSafe {
            try f.disk.fm.moveItem(atPath: f.path(a), toPath: f.path("moved"))
            try f.write(a + "/new")
            try f.disk.fm.moveItem(atPath: f.path(b), toPath: f.path("moved-too"))
        }
        #expect(result.items.map(\.outcome) == [.skipped, .skipped])
        #expect(result.items.map(\.reason) == [.changed, .changed] && f.exists(a + "/new"))
    }

    @Test func aCheckThatHangsIsUnknown() async throws {
        let f = try DeletionFixture()
        try f.file(f.itemPath)
        var request = DeletionRunRequest(items: [try await f.plan()])
        request.check = { _ in
            try? await Task.sleep(for: .seconds(60))
            return .proceed()
        }
        request.checkTimeout = .milliseconds(100)
        let run = await DeletionChokepoint(testHome: f.home).run(request)
        #expect(run.items.map(\.outcome) == [.skipped("guardUnknown")] && f.exists(f.itemPath))
    }

    @Test func wordsMapToReasons() {
        typealias Reason = CleanRunItem.Reason
        for guarded in ["appRunning", "processUnknown", "guardUnknown", "tooRecent", "keptNewest", "dismissed"]
            + ["containsKept", "trashUnavailable"]
        {
            #expect(Reason(skipped: guarded).rawValue == guarded)
            #expect(CleanPlanItem.Reason(rawValue: guarded) != nil)
        }
        #expect(Reason(skipped: "Never path") == .refused && Reason(skipped: "mount point") == .otherVolume)
        #expect(Reason(skipped: "another clean is running") == .anotherRun)
        #expect(Reason(skipped: DeletionRecorder.logUnavailable) == .logUnavailable)
        #expect(Reason(skipped: DeletionRecorder.receiptUnavailable) == .receiptUnavailable)
        #expect(Reason(conflict: "original name occupied; restored beside it") == .restoredBeside)
        #expect(Reason(conflict: "kept in staging: x") == .keptInStaging)
        #expect(
            Reason(conflict: "disposal interrupted; remaining object restored beside occupied name") == .partlyRemoved)
    }
}

/// Nothing can approve a Review item yet (#111), so these take a plan's frozen items to the chokepoint themselves.
@Suite struct CleanEngineReviewTests {
    private func items(_ f: EngineFixture, _ preset: CleanPreset = .deep) async throws -> [CleanFrozenPlan.Item] {
        let frozen = CleanFrozenPlan(
            try await f.plans.planner.draft(preset), id: "planid00", checkedAt: Date(), expiresAt: Date())
        return frozen.plan.items.compactMap { frozen.items[$0.id] }
    }

    enum Change: CaseIterable { case none, added, removed, replaced, modified, missingSnapshot }

    @Test(arguments: Change.allCases, [true, false])
    func anyChangeInAReviewFolderLeavesItWhole(_ change: Change, _ regenerates: Bool) async throws {
        let f = try EngineFixture([review("one", "a", regenerates: regenerates)], a + "/in/x", a + "/in/y")
        var item = try #require(try await items(f).first).deletion
        // Whatever the flag says, a folder that goes to the Trash is compared in full.
        item = DeletionItem(
            path: item.path, device: item.device, inode: item.inode, modifiedSeconds: item.modifiedSeconds,
            modifiedNanoseconds: item.modifiedNanoseconds, kind: item.kind, regenerates: regenerates,
            estimatedBytes: item.estimatedBytes, disposal: item.disposal,
            contents: change == .missingSnapshot ? nil : item.contents, planID: item.planID, rule: item.rule,
            itemID: item.itemID)
        switch change {
        case .none, .missingSnapshot: break
        case .added: try f.write(a + "/in/new")
        case .removed: try f.disk.fm.removeItem(atPath: f.path(a + "/in/x"))
        case .replaced:
            try f.write("other")
            #expect(rename(f.path("other"), f.path(a + "/in/x")) == 0)
        case .modified:
            let handle = try FileHandle(forWritingTo: URL(filePath: f.path(a + "/in/x")))
            try handle.write(contentsOf: Data("new".utf8))
            try handle.close()
        }
        let before = try f.tree()
        let run = await f.chokepoint().run([item])
        if change == .none {
            #expect(run.items[0].outcome == .trashed && f.exists(".Trash/a/in/y"))
        } else {
            #expect(run.items[0].outcome == .skipped("directory contents changed or missing snapshot"))
            #expect(try f.tree() == before)
        }
    }

    @Test func aMixedRunWithOneGateOffIsAllDry() async throws {
        let f = try EngineFixture([safe("one", "a"), review("two", "b")], a + "/x", b + "/x")
        let mixed = try await items(f).map(\.deletion)
        #expect(mixed.map(\.disposal) == [.permanently, .trash])
        for gates in [
            DeletionGates.shipped, .init(safeDeletion: false, reviewTrash: true),
        ] {
            let before = try f.tree()
            let run = await f.chokepoint(gates).run(mixed)
            #expect(run.dryRun && run.items.allSatisfy { $0.outcome == .skipped("dry run") })
            #expect(gates.closed(for: mixed.map(\.disposal)) == [gates.safeDeletion ? .reviewTrash : .safeDeletion])
            #expect(try f.tree() == before)
        }
        // Each gate alone opens only its own kind.
        let run = await f.chokepoint(.shipped).run([mixed[0]])
        #expect(!run.dryRun && run.items.map(\.outcome) == [.deleted])
    }

    @Test func releaseEnablesOnlySafeDeletion() {
        #expect(DeletionGates.shipped == .init(safeDeletion: true, reviewTrash: false))
        // What the app makes, whose only input is its flavor.
        #expect(DeletionChokepoint(flavor: .release).gates == .shipped)
        #expect(CleanEngine(flavor: .release).allowsSafeDeletion)
        #if WHOLE_LOCAL_SAFE_CLEAN
            #expect(DeletionChokepoint(flavor: .debug).gates == .shipped)
        #else
            #expect(DeletionChokepoint(flavor: .debug).gates == .dryRun)
        #endif
    }

    @Test func theTrashIsCheckedAgain() async throws {
        let f = try EngineFixture([review("one", "a")], a + "/x")
        let item = try #require(try await items(f).first)
        #expect(await f.plans.planner.recheck(item).block == nil)
        f.world.set { $0.denied = ["trash"] }
        #expect(await f.plans.planner.recheck(item).block == .init(.trashUnavailable))
        try f.disk.fm.removeItem(atPath: f.path(".Trash"))
        let run = await f.chokepoint(.shipped).run([item.deletion])
        #expect(run.items.map(\.outcome) == [.skipped("trashUnavailable")])
    }
}

@Suite struct CleanEngineStopTests {
    private func fixture() throws -> EngineFixture {
        try EngineFixture([safe("one", "a"), safe("two", "b"), safe("three", "c")], a + "/x", b + "/x", c + "/x")
    }

    @Test func goingAwayBeforeThePlanIsUsedRunsNothing() async throws {
        let f = try fixture()
        let (plan, engine) = (try await f.plans.plan(), f.engine())
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            return try await engine.run(.init(planID: plan.id, command: .safe), of: f.plans, origin: .cli)
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(try f.log().isEmpty)
        #expect(try await f.plans.show(plan.id) == plan)
    }

    @Test(arguments: [false, true]) func stoppingFinishesTheCurrentItemOnly(_ quit: Bool) async throws {
        let f = try fixture()
        let plan = try await f.plans.plan()
        let (reached, go) = (DispatchSemaphore(value: 0), DispatchSemaphore(value: 0))
        // Stopped while the first item is staged: halfway.
        let engine = f.engine(
            EngineFixture.open,
            .init(beforeRemoval: {
                reached.signal()
                go.wait()
            }))
        let task = Task { try await engine.run(.init(planID: plan.id, command: .safe), of: f.plans, origin: .cli) }
        await withCheckedContinuation { done in
            DispatchQueue.global().async {
                reached.wait(); done.resume()
            }
        }
        let quitting = quit ? Task { await engine.quit() } : nil
        if quit {
            // It refuses new runs at once, which shows the stop was asked.
            let other = try await f.plans.plan()
            while true {
                let refused = Task {
                    try await engine.run(
                        .init(planID: other.id, command: .safe, only: ["unknown"]), of: f.plans, origin: .cli)
                }
                if case .failure(let error) = await refused.result, error is CancellationError { break }
                await Task.yield()
            }
        } else {
            task.cancel()
        }
        go.signal()
        let result = try await task.value
        await quitting?.value
        let reason: CleanRunItem.Reason = quit ? .appQuitting : .clientDisconnected
        #expect(result.items.map(\.outcome) == [.deleted, .skipped, .skipped])
        #expect(result.items.map(\.reason) == [nil, reason, reason] && result.stopped == reason && result.succeeded)
        #expect(!f.exists(a) && f.exists(b + "/x") && f.exists(c + "/x"))
        #expect(try f.disk.children(f.disk.staging + "/Objects").isEmpty)
        let log = try f.log()
        #expect(log.map(\.kind) == ["start", "item", "item", "item", "run"])
        #expect(log[2].reason == reason.rawValue && log[4].totals?.counts == ["deleted": 1, "skipped": 2])
        #expect(await code { try await f.plans.show(plan.id) } == .cleanPlanUsed)
    }
}

@Suite struct CleanEngineRecoveryTests {
    enum Crash: CaseIterable { case beforeStaging, staged, beforeRemoval }

    private func hooks(_ crash: Crash) -> DeletionWorker.Hooks {
        let stop: @Sendable () throws -> Void = { throw DeletionFailure.interrupted }
        return switch crash {
        case .beforeStaging: .init(afterValidation: stop)
        case .staged: .init(afterStaging: stop)
        case .beforeRemoval: .init(beforeRemoval: stop)
        }
    }

    /// Leaves `a` as a crash would, with `b` still to clean.
    private func crashed(_ crash: Crash = .staged) async throws -> EngineFixture {
        let f = try EngineFixture([safe("one", "a"), safe("two", "b")], a + "/x", b + "/x")
        let plan = try await f.plans.plan()
        let one = try #require(plan.items.first { $0.rule == "one" }?.id)
        _ = try await f.engine(EngineFixture.open, hooks(crash)).run(
            .init(planID: plan.id, command: .safe, only: [one]), of: f.plans, origin: .cli)
        #expect(f.exists(a) == (crash == .beforeStaging))
        #expect(try f.disk.children(f.disk.staging + "/Records").count == 1)
        return f
    }

    private func runTwo(_ f: EngineFixture, _ engine: CleanEngine) async throws -> CleanRunResult {
        let plan = try await f.plans.plan()
        let two = try #require(plan.items.first { $0.rule == "two" }?.id)
        return try await engine.run(.init(planID: plan.id, command: .safe, only: [two]), of: f.plans, origin: .cli)
    }

    @Test(arguments: Crash.allCases) func relaunchRestores(_ crash: Crash) async throws {
        let f = try await crashed(crash)
        let engine = f.engine()
        await engine.startLaunchRecovery()
        await engine.quit()  // Waits for it.
        #expect(f.exists(a + "/x"))
        #expect(try f.disk.children(f.disk.staging + "/Records").isEmpty)
    }

    @Test(arguments: Crash.allCases, [true, false])
    func aLiveRunRestoresFirst(_ crash: Crash, _ launched: Bool) async throws {
        let f = try await crashed(crash)
        let before = try f.log().count
        let engine = f.engine()
        if launched { await engine.startLaunchRecovery() }
        let result = try await runTwo(f, engine)
        #expect(f.exists(a + "/x") && !f.exists(b) && result.totals.deleted.items == 1)
        if !launched {
            #expect(result.recovery?.restored == 1 && result.recovery?.conflicts == 0)
            #expect(result.recovery?.runID != result.runID)
        }
        let log = Array(try f.log().dropFirst(before))
        #expect(log.filter { $0.runID == result.runID }.map(\.kind) == ["start", "item", "run"])
        #expect(log.filter { $0.runID != result.runID }.map(\.kind) == ["start", "item", "run"])
        #expect(log.first?.runID == result.runID ? !launched : launched)
        #expect(log.suffix(2).allSatisfy { $0.runID == result.runID })
    }

    @Test func queuedRunRecoversThePrecedingInterruption() async throws {
        let f = try EngineFixture([safe("one", "a"), safe("two", "b")], a + "/x", b + "/x")
        let first = try await f.plans.plan()
        let second = try await f.plans.plan()
        let one = try #require(first.items.first { $0.rule == "one" }?.id)
        let two = try #require(second.items.first { $0.rule == "two" }?.id)
        let started = Mutex(false)
        let resume = DispatchSemaphore(value: 0)
        let engine = f.engine(
            EngineFixture.open,
            .init(afterStaging: {
                if started.withLock({ value in
                    defer { value = true }; return !value
                }) {
                    _ = resume.wait(timeout: .now() + 5)
                    throw DeletionFailure.interrupted
                }
            }))
        let task = Task {
            try await engine.run(.init(planID: first.id, command: .safe, only: [one]), of: f.plans, origin: .cli)
        }
        let deadline = ContinuousClock.now + .seconds(5)
        while !started.withLock({ $0 }), ContinuousClock.now < deadline { await Task.yield() }
        let result = try await engine.run(
            .init(planID: second.id, command: .safe, only: [two]), of: f.plans, origin: .cli,
            progress: { if $0.done == 0 { resume.signal() } })
        _ = try await task.value
        #expect(result.recovery?.restored == 1)
        #expect(f.exists(a + "/x") && !f.exists(b))
    }

    @Test func aRetainedConflictDoesNotBlockOtherItems() async throws {
        let f = try await crashed()
        try f.write(a + "/new")
        let result = try await runTwo(f, f.engine())
        #expect(result.recovery?.conflicts == 1 && result.totals.deleted.items == 1 && f.exists(a + "/new"))
    }

    @Test func directoryDisguisedAsUpdateBlocksDisposalButAllowsRestoration() async throws {
        let f = try await crashed()
        let path = f.disk.staging + "/Records/" + UUID().uuidString + ".update-" + UUID().uuidString
        try f.disk.directory(path)
        let result = try await runTwo(f, f.engine())
        #expect(result.stopped == .recoveryFailed)
        #expect(f.disk.exists(path) && f.exists(a + "/x") && f.exists(b + "/x"))
    }

    @Test func failedRollbackStopsCurrentRun() async throws {
        let f = try EngineFixture([safe("one", "a"), safe("two", "b")], a + "/x", b + "/x")
        let plan = try await f.plans.plan()
        let engine = f.engine(
            EngineFixture.open,
            .init(
                afterStaging: { throw POSIXError(.EIO) }, beforeRestore: { throw POSIXError(.EIO) }))
        let result = try await engine.run(.init(planID: plan.id, command: .safe), of: f.plans, origin: .cli)
        #expect(result.stopped == .recoveryFailed && result.items.last?.reason == .recoveryFailed)
        #expect(!f.exists(a) && f.exists(b + "/x"))
    }

    @Test func unverifiableAlternateBlocksFollowingDisposal() async throws {
        let f = try await crashed()
        try f.write(a + "/new")
        let recovery = await f.chokepoint().recover()
        let alternate = try #require(recovery.items.first?.location)
        try FileManager.default.moveItem(atPath: alternate, toPath: f.path("moved"))
        let result = try await runTwo(f, f.engine())
        #expect(result.stopped == .recoveryFailed && f.exists(b + "/x"))
    }

    @Test(arguments: [false, true])
    func stagedReplacementBlocksRestore(_ collision: Bool) async throws {
        let f = try await crashed()
        if collision { try f.write(a + "/new") }
        let receipts = CleanReceiptStore(testHome: f.disk.home)
        let prior = try await receipts.recent()
        let id = try #require(prior.receipts.first?.id)
        let objects = f.disk.staging + "/Objects"
        let path = objects + "/" + (try #require(f.disk.children(objects).first))
        let attempts = Mutex(0)
        let engine = f.engine(
            EngineFixture.open,
            .init(beforeRestore: {
                let attempt = attempts.withLock {
                    $0 += 1; return $0
                }
                guard attempt == (collision ? 2 : 1) else { return }
                try FileManager.default.moveItem(atPath: path, toPath: f.path("saved"))
                try f.disk.directory(path)
            }))
        let result = try await runTwo(f, engine)
        #expect(result.stopped == .recoveryFailed && f.exists(b + "/x"))
        #expect(f.exists("saved/x") && f.disk.exists(path))
        #expect(f.exists(a) == collision)
        let entry = try #require(f.log().last { $0.outcome == "conflict" })
        #expect(entry.location == nil && entry.reason == "original location unknown")
        let receipt = try await receipts.receipt(id)
        let item = try #require(receipt.items.first)
        #expect(item.outcome == .conflict && item.reason == .unknown && item.location == nil)
        #expect(try f.disk.children(f.disk.staging + "/Records").count == 1)
    }

    @Test func movedObjectsDirectoryCannotSupplyAReportedLocation() async throws {
        let f = try await crashed()
        let objects = f.disk.staging + "/Objects"
        let token = try #require(f.disk.children(objects).first)
        let engine = f.engine(
            EngineFixture.open,
            .init(beforeRestore: {
                try FileManager.default.moveItem(atPath: objects, toPath: f.path("saved"))
                try f.disk.directory(objects + "/" + token)
                throw POSIXError(.EIO)
            }))
        let result = try await runTwo(f, engine)
        #expect(result.stopped == .recoveryFailed && f.exists(b + "/x"))
        let entry = try #require(f.log().last { $0.outcome == "conflict" })
        #expect(entry.location == nil && entry.reason == "original location unknown")
        #expect(f.exists("saved/" + token + "/x"))
    }

    @Test func failedRestoreBlocksFollowingDisposal() async throws {
        let f = try await crashed()
        let engine = f.engine(EngineFixture.open, .init(beforeRestore: { throw POSIXError(.EIO) }))
        let result = try await runTwo(f, engine)
        #expect(result.stopped == .recoveryFailed && f.exists(b + "/x"))
        #expect(!f.exists(a))
    }

    @Test func busyRecoveryRunsNothing() async throws {
        let f = try await crashed()
        let lock = try DeletionFD(open(f.disk.staging, DeletionFS.directoryFlags))
        #expect(lock.lockExclusive() == nil)
        let result = try await runTwo(f, f.engine())
        #expect(result.stopped == .recoveryBusy && result.items.map(\.reason) == [.recoveryBusy])
        #expect(f.exists(b + "/x") && !result.dryRun && !result.succeeded)
        withExtendedLifetime(lock) {}
    }

    @Test func unreadableStagingRunsNothing() async throws {
        let f = try await crashed()
        #expect(chmod(f.disk.staging, 0o755) == 0)
        let result = try await runTwo(f, f.engine())
        #expect(result.stopped == .recoveryFailed && f.exists(b + "/x"))
    }

    @Test(arguments: [false, true])
    func unknownStagingBlocksDisposal(_ corrupt: Bool) async throws {
        let f = try await crashed()
        let records = f.disk.staging + "/Records"
        let name = try #require(FileManager.default.contentsOfDirectory(atPath: records).first)
        let path = records + "/" + name
        if corrupt {
            try Data("invalid".utf8).write(to: URL(filePath: path))
        } else {
            try FileManager.default.removeItem(atPath: path)
        }
        let result = try await runTwo(f, f.engine())
        #expect(result.stopped == .recoveryFailed && f.exists(b + "/x"))
    }

    @Test(arguments: [1, 2]) func aFailedRecoveryLogRunsNothing(_ failAt: Int) async throws {
        let f = try await crashed()
        let failures = Mutex(failAt)
        let engine = CleanEngine(
            chokepoint: f.chokepoint(logSync: { fd in
                var info = stat()
                guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return try DeletionFS.sync(fd) }
                let fail = failures.withLock { left in
                    defer { left -= 1 }
                    return left == 1
                }
                if fail { throw POSIXError(.EIO) }
                try DeletionFS.sync(fd)
            }))
        let result = try await runTwo(f, engine)
        #expect(result.items.map(\.reason) == [.logUnavailable])
        #expect(failAt == 1 ? result.logFailed : result.stopped == .logUnavailable)
        #expect(f.exists(b + "/x") && !f.exists(a))
    }

    @Test func withTheGatesOffNothingIsRecovered() async throws {
        let f = try await crashed()
        let before = try f.tree()
        let count = try f.log().count
        let engine = f.engine(.dryRun)
        await engine.startLaunchRecovery()
        let result = try await runTwo(f, engine)
        await engine.quit()
        #expect(result.dryRun && result.recovery == nil && result.totals.wouldDelete.items == 1)
        #expect(try f.tree() == before && f.log().count == count + 3)
    }

    @Test(arguments: [true, false])
    func intentClearFailurePreservesDisposalOutcomeAndStopsNextItem(_ unlinkFails: Bool) async throws {
        let f = try EngineFixture([safe("one", "a"), safe("two", "b")], a + "/x", b + "/x")
        let records = f.disk.staging + "/Records"
        defer { _ = chmod(records, 0o700) }
        let hooks =
            unlinkFails
            ? DeletionWorker.Hooks(beforeForget: { _ = chmod(records, 0o500) })
            : DeletionWorker.Hooks(afterForgetUnlink: { throw POSIXError(.EIO) })
        let plan = try await f.plans.plan()
        let result = try await f.engine(EngineFixture.open, hooks).run(
            .init(planID: plan.id, command: .safe), of: f.plans, origin: .cli)
        #expect(result.items.map(\.outcome) == [.deleted, .skipped])
        #expect(result.items.last?.reason == .recoveryFailed && result.stopped == .recoveryFailed)
        #expect(!f.exists(a) && f.exists(b + "/x"))
        let receipt = try await CleanReceiptStore(testHome: f.disk.home).receipt(#require(result.receiptID))
        #expect(receipt.items.map(\.outcome) == [.deleted, .skipped])
        let logged = try f.log().filter { $0.kind == "item" }
        #expect(logged.map(\.outcome) == ["deleted", "skipped"])
        #expect(unlinkFails ? (try f.disk.children(records).count == 1) : (try f.disk.children(records).isEmpty))
    }

    @Test func intentClearFailureOnRollbackPreservesOutcomeAndStopsNextItem() async throws {
        let f = try EngineFixture([safe("one", "a"), safe("two", "b")], a + "/x", b + "/x")
        let plan = try await f.plans.plan()
        let hooks = DeletionWorker.Hooks(
            afterStaging: { throw DeletionFailure.skip("staged item changed") },
            beforeForget: { throw POSIXError(.EIO) })
        let result = try await f.engine(EngineFixture.open, hooks).run(
            .init(planID: plan.id, command: .safe), of: f.plans, origin: .cli)
        #expect(result.items.map(\.outcome) == [.skipped, .skipped])
        #expect(result.items.first?.reason == .changed && result.items.last?.reason == .recoveryFailed)
        #expect(result.stopped == .recoveryFailed)
        #expect(f.exists(a + "/x") && f.exists(b + "/x"))
    }

    @Test(arguments: [true, false])
    func intentClearFailureDuringSettledReceiptRecoveryStopsLiveRun(_ unlinkFails: Bool) async throws {
        let f = try EngineFixture([safe("one", "a"), safe("two", "b")], a + "/x", b + "/x")
        let firstPlan = try await f.plans.plan()
        let one = try #require(firstPlan.items.first { $0.rule == "one" }?.id)
        let first = try await f.engine(
            EngineFixture.open, .init(beforeForget: { throw DeletionFailure.interrupted })
        ).run(.init(planID: firstPlan.id, command: .safe, only: [one]), of: f.plans, origin: .cli)
        #expect(first.items.map(\.outcome) == [.deleted] && !f.exists(a))
        let priorID = try #require(first.receiptID)
        let priorReceiptPath = f.path("Library/Application Support/Whole/CleanReceipts/receipt-\(priorID).json")
        let priorReceiptBefore = try f.disk.text(priorReceiptPath)
        let priorLogItems = try f.log().filter { $0.kind == "item" }.count
        let records = f.disk.staging + "/Records"
        #expect(try f.disk.children(records).count == 1)

        defer { _ = chmod(records, 0o700) }
        let hooks =
            unlinkFails
            ? DeletionWorker.Hooks(beforeForget: { _ = chmod(records, 0o500) })
            : DeletionWorker.Hooks(afterForgetUnlink: { throw POSIXError(.EIO) })
        let result = try await runTwo(f, f.engine(EngineFixture.open, hooks))
        #expect(result.stopped == .recoveryFailed)
        #expect(result.items.map(\.reason) == [.recoveryFailed])
        #expect(f.exists(b + "/x"))
        #expect(try f.disk.text(priorReceiptPath) == priorReceiptBefore)
        #expect(try f.log().filter { $0.kind == "item" }.count == priorLogItems + 1)
    }

    @Test(arguments: ["in-place-restore", "verified-at-original"])
    func intentClearFailureDuringRecoveryRestoreStopsLiveRun(_ mode: String) async throws {
        let f = try EngineFixture([safe("one", "a"), safe("two", "b")], a + "/x", b + "/x")
        let firstPlan = try await f.plans.plan()
        let one = try #require(firstPlan.items.first { $0.rule == "one" }?.id)
        let crash =
            mode == "in-place-restore"
            ? DeletionWorker.Hooks(afterStaging: { throw DeletionFailure.interrupted })
            : DeletionWorker.Hooks(afterValidation: { throw DeletionFailure.interrupted })
        _ = try await f.engine(EngineFixture.open, crash).run(
            .init(planID: firstPlan.id, command: .safe, only: [one]), of: f.plans, origin: .cli)
        let result = try await runTwo(f, f.engine(EngineFixture.open, .init(beforeForget: { throw POSIXError(.EIO) })))
        #expect(result.stopped == .recoveryFailed)
        #expect(result.items.map(\.reason) == [.recoveryFailed])
        #expect(f.exists(a + "/x") && f.exists(b + "/x"))
    }

    @Test(arguments: [true, false])
    func postPublishIntentSyncFailureRecordsTokenAndBlocksWhenClearFails(_ clearFails: Bool) async throws {
        let f = try EngineFixture([safe("one", "a"), safe("two", "b")], a + "/x", b + "/x")
        let records = f.disk.staging + "/Records"
        defer { _ = chmod(records, 0o700) }
        let failedOnce = Mutex(false)
        let hooks = DeletionWorker.Hooks(
            afterRecordPublish: {
                let shouldFail = failedOnce.withLock { already in
                    defer { already = true }
                    return !already
                }
                if shouldFail { throw POSIXError(.EIO) }
            },
            beforeForget: {
                if clearFails { _ = chmod(records, 0o500) }
            })
        let plan = try await f.plans.plan()
        let result = try await f.engine(EngineFixture.open, hooks).run(
            .init(planID: plan.id, command: .safe), of: f.plans, origin: .cli)
        let logged = try f.log().filter { $0.kind == "item" }
        #expect(logged.first?.outcome == "failed" && logged.first?.operationID != nil)
        let receipt = try await CleanReceiptStore(testHome: f.disk.home).receipt(#require(result.receiptID))
        #expect(receipt.items.first?.outcome == .failed)
        if clearFails {
            #expect(result.items.map(\.outcome) == [.failed, .skipped])
            #expect(result.items.last?.reason == .recoveryFailed && result.stopped == .recoveryFailed)
            #expect(f.exists(a + "/x") && f.exists(b + "/x"))
            #expect(try f.disk.children(records).count == 1)
        } else {
            #expect(result.items.map(\.outcome) == [.failed, .deleted])
            #expect(result.stopped == nil)
            #expect(f.exists(a + "/x") && !f.exists(b))
            #expect(try f.disk.children(records).isEmpty)
        }
    }
}

@Suite struct CleanEnginePrivacyTests {
    private static let secret = "Zebra divorce 2031"

    /// Safe, which no catalog allows here, so that the engine itself can run it.
    private func fixture() throws -> EngineFixture {
        let rule = CleanPlanFixture.rule(
            "downloads", "Old Downloads", ["~/Downloads/" + Self.secret], privateNames: true)
        return try EngineFixture([rule], "Downloads/" + Self.secret + "/Zebra inside")
    }

    private func expectPrivate(_ f: EngineFixture, _ values: [any Encodable]) async throws {
        for value in values {
            let text = String(decoding: try WholeJSON.makeEncoder().encode(value), as: UTF8.self)
            #expect(!text.lowercased().contains("zebra"), "\(text)")
        }
        for folder in ["OperationsLog", "CleanReceipts"].map({ f.path("Library/Application Support/Whole/" + $0) })
        where f.disk.exists(folder) {
            for name in try f.disk.children(folder) {
                let text = try f.disk.text(folder + "/" + name)
                #expect(!text.lowercased().contains("zebra"), "\(name)")
            }
        }
        let reply = await CleanLogService(log: OperationsLog(testHome: f.disk.home)).respond(
            to: CleanLogService.method, params: .object([:]))
        guard case .data(let data) = reply else { Issue.record("no log"); return }
        #expect(!String(decoding: try WholeJSON.makeEncoder().encode(data), as: UTF8.self).contains("Zebra"))
    }

    enum Case: CaseIterable { case dry, live, failed, crashed, rolledBack }

    @Test(arguments: Case.allCases) func theNameNeverLeavesThePlan(_ kind: Case) async throws {
        let f = try fixture()
        let plan = try await f.plans.plan()
        #expect(String(decoding: try WholeJSON.makeEncoder().encode(plan), as: UTF8.self).contains("Zebra"))
        let path = f.path("Downloads/" + Self.secret)
        let hooks: DeletionWorker.Hooks =
            switch kind {
            case .dry, .live: .init()
            // Foundation's text for this error holds the path.
            case .failed: .init(afterStaging: { _ = try String(contentsOfFile: path, encoding: .utf8) })
            case .crashed: .init(afterStaging: { throw DeletionFailure.interrupted })
            case .rolledBack:
                .init(afterStaging: {
                    try f.disk.directory(path)
                    throw DeletionFailure.skip("staged item changed")
                })
            }
        let progress = Mutex<[CleanRunProgress]>([])
        let engine = f.engine(kind == .dry ? .dryRun : EngineFixture.open, hooks)
        let result = try await engine.run(.init(planID: plan.id, command: .safe), of: f.plans, origin: .cli) {
            value in progress.withLock { $0.append(value) }
        }
        let expected: CleanRunItem.Outcome =
            switch kind {
            case .dry: .wouldDelete
            case .live: .deleted
            case .failed: .failed
            case .crashed, .rolledBack: .conflict
            }
        #expect(result.items.map(\.outcome) == [expected] && result.items[0].label == "Old Downloads item")
        try await expectPrivate(f, [result, progress.withLock { $0 }])
        let entry = try #require(f.log().first { $0.kind == "item" })
        #expect(entry.label == "Old Downloads item" && entry.path == nil && entry.location == nil)
        #expect(entry.itemID == plan.items[0].id && entry.rule == "downloads")

        guard kind == .crashed else { return }
        // The private record has what's needed to put it back, and its recovery keeps the name too.
        let records = f.disk.staging + "/Records"
        #expect(try f.disk.text(records + "/" + #require(f.disk.children(records).first)).contains("Zebra"))
        try f.disk.directory(path)
        let recovered = await f.chokepoint().recover()
        #expect(recovered.items[0].location?.contains("Zebra") == true)
        try await expectPrivate(f, [])
        let last = try #require(f.log().last { $0.kind == "item" })
        #expect(last.outcome == "conflict" && last.label == "Old Downloads item" && last.itemID == entry.itemID)
        #expect(last.location == nil && last.reason == "original name occupied; restored beside it")
    }

    @Test func refusalsDontRepeatWhatTheyWereGiven() async throws {
        let f = try fixture()
        let plan = try await f.plans.plan()
        do {
            _ = try await f.engine().run(
                .init(planID: plan.id, command: .apply, only: [Self.secret]), of: f.plans, origin: .cli)
            Issue.record("Expected a refusal")
        } catch { #expect(!String(describing: error).contains("Zebra")) }
    }

    /// A caller that forgets the label, and a line written before labels existed.
    @Test func theLogItselfHidesProtectedPaths() async throws {
        let f = try fixture()
        let path = f.path("Downloads/" + Self.secret)
        let entry = OperationsLogEntry(
            recordedAt: Date(), runID: "r", kind: "item", rule: "x", path: path, outcome: "conflict",
            location: path + " (restored by Whole)")
        let writer = OperationsLogWriter(home: f.disk.home, limit: 2_000)
        for _ in 0..<20 { try writer.append(entry) }
        #expect(
            try f.disk.children(f.path("Library/Application Support/Whole/OperationsLog")).contains("previous.jsonl"))
        try await expectPrivate(f, [])
        let current = f.path("Library/Application Support/Whole/OperationsLog/current.jsonl")
        var line = try WholeJSON.makeEncoder().encode(entry)
        line.append(10)
        let handle = try FileHandle(forWritingTo: URL(filePath: current))
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: line)
        try handle.close()
        let read = try #require(f.log().last)
        #expect(read.path == nil && read.location == nil && read.label == "Protected item" && read.rule == "x")
        // Caches keep their paths.
        try writer.append(.init(recordedAt: Date(), runID: "r", kind: "item", path: f.path(a)))
        #expect(try f.log().last?.path == f.path(a))
    }
}
