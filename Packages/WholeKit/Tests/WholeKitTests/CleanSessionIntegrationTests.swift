import Darwin
import Foundation
import Synchronization
import Testing
import WholeTestSupport

@testable import WholeKit

private let a = "Library/Caches/a"
private let b = "Library/Caches/b"
private let outer = "Library/Caches/outer"

private func safe(_ id: String, _ path: String, running: Bool = false) -> CleanRule {
    CleanPlanFixture.rule(
        id, id, ["~/Library/Caches/" + path], processes: running ? [EngineFixture.guarded] : [])
}
private func downloads(_ id: String, _ paths: String...) -> CleanRule {
    CleanPlanFixture.rule(
        id, "Old Downloads", paths.map { "~/Downloads/" + $0 }, tier: .review, privateNames: true)
}

/// What the app wires together, over one fake home: `restart()` gives a new one over the same files.
private final class Wired: Sendable {
    let f: EngineFixture
    let plans: CleanPlans
    let sessions: CleanSessions
    let service: CleanPlanService
    let engine: CleanEngine
    let router: IPCRouter
    private let gates: DeletionGates
    private let clock = Box(ContinuousClock.now)
    let date = Box(Date())
    private let policy: CleanSessionRetentionPolicy
    private let failing: Box<Bool>

    final class Box<Value: Sendable>: Sendable {
        let value: Mutex<Value>
        init(_ value: Value) { self.value = Mutex(value) }
        func get() -> Value { value.withLock { $0 } }
        func set(_ new: Value) { value.withLock { $0 = new } }
    }

    init(
        _ f: EngineFixture, gates: DeletionGates = .dryRun, capacity: Int = 4,
        policy: CleanSessionRetentionPolicy = .init(), onSync: @escaping @Sendable () -> Void = {}
    ) {
        self.f = f
        self.gates = gates
        self.policy = policy
        let (clock, date, failing) = (clock, date, Box(false))
        self.failing = failing
        let sessions = CleanSessions(
            testHome: f.disk.home, policy: policy, now: { date.get() },
            sync: {
                onSync(); if failing.get() { throw POSIXError(.EIO) } else { try DeletionFS.sync($0) }
            })
        self.sessions = sessions
        let summaries = CleanPlanSummaryStore(load: { _ in nil }, save: { _ in })
        let plans = CleanPlans(
            planner: f.plans.planner, summaries: summaries, capacity: capacity, sessions: sessions,
            clock: { clock.get() })
        self.plans = plans
        let service = CleanPlanService(summaries: summaries, loadTimeout: .seconds(60), sessions: sessions) { plans }
        self.service = service
        engine = f.engine(gates)
        let runs = CleanRunService(plans: service, engine: engine)
        let keeping = CleanSessionService(plans: service)
        router = IPCRouter(
            CleanPlanService.methods.map { ($0, service) } + CleanRunService.methods.map { ($0, runs) }
                + CleanSessionService.methods.map { ($0, keeping) })
    }

    func restart() -> Wired { Wired(f, gates: gates, policy: policy) }
    func advance(_ duration: Duration) { clock.value.withLock { $0 += duration } }
    func failWrites(_ fails: Bool) { failing.set(fails) }

    // MARK: IPC

    func send(_ method: String, _ params: [String: JSONValue] = [:]) async throws(WholeError) -> JSONValue {
        switch await router.respond(to: method, params: .object(params)) {
        case .data(let value): return value
        case .failure(let error): throw error
        }
    }
    func plan(_ session: String? = nil, _ preset: String = "balanced") async throws -> CleanPlan {
        var params: [String: JSONValue] = ["preset": .string(preset)]
        params["session"] = session.map(JSONValue.string)
        return try WholeJSON.decode(CleanPlan.self, from: try await send("clean.plan", params))
    }
    func run(_ plan: String) async throws -> CleanRunResult {
        try WholeJSON.decode(
            CleanRunResult.self, from: try await send("clean.safe", ["planId": .string(plan)]))
    }
    func list() async throws -> [CleanSessionSummary] {
        try WholeJSON.decode(CleanSessionList.self, from: try await send("clean.session.list")).sessions
    }
    func show(_ id: String) async throws -> CleanSessionDetail {
        try WholeJSON.decode(
            CleanSessionDetail.self, from: try await send("clean.session.show", ["sessionId": .string(id)]))
    }
    @discardableResult func keep(_ items: String..., in id: String, undo: Bool = false) async throws
        -> CleanSessionDetail
    {
        let value = try await send(
            undo ? "clean.session.restoreDismissed" : "clean.session.dismiss",
            ["sessionId": .string(id), "items": .array(items.map(JSONValue.string))])
        return try WholeJSON.decode(CleanSessionDetail.self, from: value)
    }

    // MARK: Disk

    var folder: String { f.disk.home + "/Library/Application Support/Whole/CleanSessions" }
    func file(_ id: String) -> String { folder + "/session-\(id).json" }
    func stored(_ id: String) throws -> Data { try Data(contentsOf: URL(filePath: file(id))) }
    /// Everything Whole wrote in the sessions folder, as text.
    func written() throws -> String {
        try FileManager.default.contentsOfDirectory(atPath: folder)
            .map { String(decoding: try Data(contentsOf: URL(filePath: folder + "/" + $0)), as: UTF8.self) }
            .joined(separator: "\n")
    }
    func replace(_ name: String) throws {
        try FileManager.default.moveItem(atPath: f.path(name), toPath: f.disk.outside + "/" + UUID().uuidString)
        try f.write(name + "/x")
    }
}

extension CleanPlan {
    fileprivate func item(_ rule: String) throws -> CleanPlanItem { try #require(items.first { $0.rule == rule }) }
}

private func code(_ work: () async throws -> some Sendable) async -> WholeError.Code? {
    do { _ = try await work() } catch { return (error as? WholeError)?.code }
    return nil
}

private func two(
    gates: DeletionGates = .dryRun, capacity: Int = 4, policy: CleanSessionRetentionPolicy = .init()
) throws -> Wired {
    Wired(
        try EngineFixture([safe("one", "a"), safe("two", "b")], a + "/x", b + "/x"), gates: gates, capacity: capacity,
        policy: policy)
}

/// `inner` is below `outer`, in no rule between them.
private func nested(gates: DeletionGates = .dryRun) throws -> Wired {
    Wired(
        try EngineFixture(
            [safe("outer", "outer"), safe("inner", "outer/deep/inner"), safe("one", "a")],
            outer + "/x", outer + "/deep/inner/x", a + "/x"), gates: gates)
}

@Suite struct CleanSessionStartTests {
    @Test func aReviewStartsOneSessionAndOthersJoinIt() async throws {
        let w = try two()
        let plan = try await w.plan("new")
        let id = try #require(plan.sessionID)
        #expect(try await w.send("clean.show", ["planId": .string(plan.id)]) == WholeJSON.value(of: plan))
        var detail = try await w.show(id)
        #expect(detail.plans.map(\.planID) == [plan.id] && detail.plans[0].provenance.origin == .cli)
        #expect(Set(detail.candidates.map(\.itemID)) == Set(plan.items.map(\.id)))
        #expect(detail.candidates.allSatisfy { $0.identity.createdSeconds != nil && $0.measuredAt == plan.checkedAt })

        let review = try await w.service.review(.balanced, in: .existing(id))
        #expect(review.sessionID == id)
        detail = try await w.show(id)
        #expect(detail.plans.map(\.provenance.origin) == [.cli, .app])
        #expect(try await w.list().map(\.id) == [id])
        #expect(try await w.service.review(.balanced).sessionID != id)
        #expect(try await w.list().count == 2)
    }

    @Test func aDryRunStartsASessionOrJoinsItsPlans() async throws {
        let w = try two()
        let plain = try await w.plan()
        #expect(plain.sessionID == nil)
        let first = try await w.run(plain.id)
        let made = try #require(first.sessionID)
        #expect(first.dryRun && first.totals.wouldDelete.items == 2)
        var detail = try await w.show(made)
        #expect(detail.runs.map(\.runID) == [first.runID] && detail.runs[0].dryRun)
        #expect(detail.plans.map(\.planID) == [plain.id] && detail.candidates.count == 2)

        let plan = try await w.plan("new")
        let joined = try await w.run(plan.id)
        #expect(joined.sessionID == plan.sessionID && joined.sessionID != made)
        detail = try await w.show(try #require(plan.sessionID))
        #expect(detail.runs.count == 1 && detail.plans.count == 1)
        #expect(try await w.list().count == 2)
        #expect(w.f.exists(a + "/x") && w.f.exists(b + "/x"))
    }

    @Test func passiveReadsAndRefusalsStartAndPushOutNone() async throws {
        let w = try two(policy: .init(maxSessions: 1))
        // Nothing at all is written before the first session.
        _ = try await w.plan()
        _ = try await w.service.refreshSummary(.balanced)
        #expect(try await w.list().isEmpty)
        await w.service.pruneSessions()
        #expect(!FileManager.default.fileExists(atPath: w.folder))

        let plan = try await w.plan("new")
        let id = try #require(plan.sessionID)
        _ = try await w.run(plan.id)
        let before = try w.stored(id)
        w.date.set(Date().addingTimeInterval(60))
        for _ in 0..<100 {
            w.advance(CleanPlans.lifetime)
            let plain = try await w.plan()
            _ = try await w.send("clean.show", ["planId": .string(plain.id)])
            _ = try await w.send("clean.plan.last", ["preset": .string("balanced")])
            _ = try await w.service.refreshSummary(.balanced)
            // Used, and after many others no longer known.
            #expect(await code { try await w.run(plan.id) } != nil)
            let wrong: [String: JSONValue] = ["planId": .string(plain.id), "only": .array([.string("other-1")])]
            #expect(await code { try await w.send("clean.safe", wrong) } == .cleanSelectionInvalid)
            #expect(await code { try await w.plan("0123456789ab") } == .cleanSessionNotFound)
            #expect(await code { try await w.keep("00000000-1", in: id) } == .cleanSessionItemNotFound)
        }
        #expect(try w.stored(id) == before)
        #expect(try await w.list().map(\.id) == [id])
    }

    @Test func aPlanThatIsNotKeptStartsNone() async throws {
        let w = try two(capacity: 1)
        _ = try await w.plan()
        #expect(await code { try await w.plan("new") } == .cleanPlansBusy)
        let small = CleanPlans(
            planner: w.f.plans.planner, summaries: .init(load: { _ in nil }, save: { _ in }), capacity: 1,
            maxPayloadBytes: 1000, sessions: w.sessions)
        let request = CleanSessionRequest(session: .new, origin: .cli)
        #expect(await code { try await small.plan(.balanced, in: request) } == .replyTooLarge)
        #expect(try await w.list().isEmpty)
    }

    @Test func aPlansIdsStayWhileItIsLiveOrRunning() async throws {
        let w = try two(policy: .init(maxSessionFileBytes: 16 << 10))
        let plan = try await w.plan("new")
        let id = try #require(plan.sessionID)
        func fill() async throws {
            for _ in 0..<12 {
                let other = try await w.plan(id)
                _ = try await w.plans.use(other.id)
                w.sessions.release(id, plan: other.id)
            }
        }
        func stored() async throws -> Bool {
            Set(try await w.show(id).candidates.map(\.itemID)).isSuperset(of: plan.items.map(\.id))
        }
        try await fill()
        #expect(try await w.show(id).omittedCount > 0)
        #expect(try await stored())
        _ = try await w.plans.use(plan.id)
        try await fill()
        #expect(try await stored())
        w.sessions.release(id, plan: plan.id)
        try await fill()
        #expect(try await !stored())
    }

    @Test func anOldSessionsPlanAndIdsCantBeApplied() async throws {
        let w = try two(gates: EngineFixture.open)
        let old = try await w.plan("new")
        let id = try #require(old.sessionID)
        w.advance(CleanPlans.lifetime)
        #expect(await code { try await w.run(old.id) } == .cleanPlanExpired)
        let fresh = try await w.plan(id)
        let params: [String: JSONValue] = ["planId": .string(fresh.id), "only": .array([.string(old.items[0].id)])]
        #expect(await code { try await w.send("clean.safe", params) } == .cleanSelectionInvalid)
        let again = w.restart()
        #expect(await code { try await again.run(fresh.id) } == .cleanPlanNotFound)
        #expect(try await again.show(id).runs.isEmpty && w.f.exists(a) && w.f.exists(b))
    }

    @Test func sessionsWithALivePlanAreNeverPushedOut() async throws {
        let w = try two(policy: .init(maxSessions: 1))
        let first = try #require(try await w.plan("new").sessionID)
        w.date.set(Date().addingTimeInterval(60))
        let second = try #require(try await w.plan("new").sessionID)
        #expect(try await Set(w.list().map(\.id)) == [first, second])
        w.advance(CleanPlans.lifetime)
        w.date.set(Date().addingTimeInterval(120))
        let third = try #require(try await w.plan("new").sessionID)
        #expect(try await w.list().map(\.id) == [third])
    }

    @Test func storageThatCantBeWrittenNeverStopsAPlanOrARun() async throws {
        let w = try two()
        let plan = try await w.plan()
        w.failWrites(true)
        #expect(await code { try await w.plan("new") } == .cleanSessionStorageUnavailable)
        let result = try await w.run(plan.id)
        #expect(result.sessionID == nil && result.totals.wouldDelete.items == 2)
        _ = try await w.plan()
    }
}

@Suite struct CleanSessionKeepTests {
    @Test func aKeepOutlivesItsPlanAndARestart() async throws {
        let old = try nested()
        let plan = try await old.plan("new")
        let id = try #require(plan.sessionID)
        // `inner` goes with `outer`, and can still be kept alone.
        let inner = try #require(try plan.item("outer").nested.first?.id)
        let w = old.restart()
        #expect(await code { try await w.send("clean.show", ["planId": .string(plan.id)]) } == .cleanPlanNotFound)
        let kept = try await w.keep(inner, in: id)
        #expect(kept.dismissals.map(\.itemID) == [inner] && kept.dismissals[0].provenance.origin == .cli)

        let next = try await w.plan(id)
        #expect(try next.item("inner").reason == .dismissed && !next.item("inner").selected)
        #expect(try next.item("outer").reason == .containsKept && next.item("one").selected)
        #expect(try await w.plan("new").item("outer").selected)
        #expect(try await w.plan().item("outer").selected)

        // Any of its ids in the session lifts it, and that ticks nothing in the live plan.
        let again = try next.item("inner").id
        #expect(try await w.show(id).candidates.first { $0.itemID == again }?.dismissed == true)
        #expect(try await w.keep(again, in: id, undo: true).dismissals.isEmpty)
        #expect(try await w.plans.show(next.id) == next)
        w.advance(CleanPlans.lifetime)
        #expect(try await w.plan(id).item("outer").selected)
    }

    @Test func whatReplacesAKeptItemIsShownAgain() async throws {
        let w = try nested()
        let plan = try await w.plan("new")
        let id = try #require(plan.sessionID)
        try await w.keep(try #require(try plan.item("outer").nested.first?.id), plan.item("one").id, in: id)
        #expect(try await w.plan(id).item("one").reason == .dismissed)
        try w.replace(a)
        try w.replace(outer + "/deep/inner")
        let next = try await w.plan(id)
        #expect(try next.item("one").selected && next.item("outer").selected)
    }

    @Test func theCreationTimeTellsAReplacementWithTheSameInode() async throws {
        let w = try nested()
        let plan = try await w.plan("new")
        let id = try #require(plan.sessionID)
        try await w.keep(try #require(try plan.item("outer").nested.first?.id), in: id)
        #expect(try await w.plan(id).item("outer").reason == .containsKept)
        try FileManager.default.setAttributes(
            [.creationDate: Date(timeIntervalSince1970: 1_000_000_000)],
            ofItemAtPath: w.f.path(outer + "/deep/inner"))
        #expect(try await w.plan(id).item("outer").selected)
    }

    @Test func everythingInAKeptFolderIsKeptWithoutItsRule() async throws {
        let w = try nested()
        let plan = try await w.plan("new")
        let id = try #require(plan.sessionID)
        try await w.keep(try plan.item("outer").id, in: id)
        let planner = CleanPlanner(
            testHome: w.f.disk.home,
            catalog: .init(version: 1, groups: [], rules: [safe("inner", "outer/deep/inner")]),
            matcher: CleanRuleMatcher(
                testHome: w.f.disk.home, sources: .init(apps: { .init([]) }, processes: { .init([]) })))
        let draft = try await planner.draft(.balanced, kept: try await w.sessions.kept(in: id))
        #expect(draft.entries.map(\.item.reason) == [.dismissed])
        // A folder that replaced it keeps nothing.
        try w.replace(outer)
        try w.f.write(outer + "/deep/inner/x")
        let after = try await planner.draft(.balanced, kept: try await w.sessions.kept(in: id))
        #expect(after.entries.map(\.item.reason) == [nil])
    }

    @Test func aKeepMadeAfterPlanningCountsInTheRun() async throws {
        let w = try nested(gates: EngineFixture.open)
        let plan = try await w.plan("new")
        let id = try #require(plan.sessionID)
        try await w.keep(try #require(try plan.item("outer").nested.first?.id), in: id)
        let result = try await w.run(plan.id)
        #expect(result.items.first { $0.rule == "outer" }?.reason == .dismissed)
        #expect(result.items.first { $0.rule == "one" }?.outcome == .deleted)
        #expect(w.f.exists(outer + "/deep/inner/x") && w.f.exists(outer + "/x") && !w.f.exists(a))
        #expect(try await w.show(id).skips.map(\.reason) == [.dismissed])
    }

    @Test func aKeepInsideAnItemNoRuleNestedIsFoundInTheRun() async throws {
        // The plan that's run has only `outer`: what was kept in it is known from the disk alone.
        let w = try nested(gates: EngineFixture.open)
        let plan = try await w.plan("new")
        let id = try #require(plan.sessionID)
        try await w.keep(try #require(try plan.item("outer").nested.first?.id), in: id)
        let planner = CleanPlanner(
            testHome: w.f.disk.home, catalog: .init(version: 1, groups: [], rules: [safe("outer", "outer")]),
            matcher: CleanRuleMatcher(
                testHome: w.f.disk.home, sources: .init(apps: { .init([]) }, processes: { .init([]) })))
        let frozen = CleanFrozenPlan(
            try await planner.draft(.balanced), id: "planid00", checkedAt: Date(), expiresAt: Date())
        let item = try #require(frozen.items.values.first)
        let (block, kept) = await planner.recheck(
            item,
            keeps: { [sessions = w.sessions] in
                try await sessions.kept(in: id)
            })
        #expect(block == nil && !kept.isEmpty)
        let run = await w.f.chokepoint().run(
            DeletionRunRequest(items: [item.deletion], origin: "cli", check: { _ in .proceed(kept: kept) }))
        #expect(run.items.map(\.outcome) == [.skipped("containsKept")] && w.f.exists(outer + "/x"))
    }

    @Test func aKeepMadeDuringARunCountsForItsNextItem() async throws {
        let w = try two(gates: EngineFixture.open)
        // Its session starts with the run, so it's the only one listed.
        let plan = try await w.plan()
        let second = try plan.item("two").id
        let result = try await w.engine.run(.init(planID: plan.id, command: .safe), of: w.plans, origin: .app) { now in
            guard now.done == 1 else { return }
            let done = DispatchSemaphore(value: 0)
            Task {
                if let id = try? await w.list().first?.id { _ = try? await w.keep(second, in: id) }
                done.signal()
            }
            done.wait()
        }
        #expect(result.items.map(\.outcome) == [.deleted, .skipped] && result.items[1].reason == .dismissed)
        #expect(!w.f.exists(a) && w.f.exists(b + "/x"))
        let detail = try await w.show(try #require(result.sessionID))
        #expect(detail.runs.map(\.provenance.origin) == [.app] && detail.dismissals.count == 1)
    }

    @Test func aSessionThatCantBeReadSkipsEveryItem() async throws {
        let w = try two(gates: EngineFixture.open)
        let plan = try await w.plan("new")
        let id = try #require(plan.sessionID)
        try Data("{}".utf8).write(to: URL(filePath: w.file(id)))
        let result = try await w.run(plan.id)
        #expect(result.items.map(\.reason) == [.guardUnknown, .guardUnknown] && result.sessionID == nil)
        #expect(w.f.exists(a + "/x") && w.f.exists(b + "/x"))
        // It names itself, and blocks only plans of its own.
        do { _ = try await w.plan(id); Issue.record("Joined a corrupt session") } catch let error as WholeError {
            #expect(error.code == .cleanSessionCorrupt && error.message.contains(id))
        }
        #expect(await code { try await w.show(id) } == .cleanSessionCorrupt)
        #expect(try await w.plan().sessionID == nil)
        #expect(try await w.plan("new").sessionID != id)
    }

    @Test func anExpiredSessionCantBeBroughtBack() async throws {
        let w = try two()
        let plan = try await w.plan("new")
        let id = try #require(plan.sessionID)
        w.advance(CleanPlans.lifetime)
        w.date.set(Date().addingTimeInterval(31 * 86_400))
        #expect(await code { try await w.keep(plan.items[0].id, in: id) } == .cleanSessionNotFound)
        #expect(await code { try await w.plan(id) } == .cleanSessionNotFound)
        #expect(try await w.list().isEmpty && FileManager.default.fileExists(atPath: w.file(id)))
        await w.service.pruneSessions()
        #expect(!FileManager.default.fileExists(atPath: w.file(id)) && w.f.exists(a + "/x"))
    }

    @Test func theAppAndTheCLILoseNoKeep() async throws {
        let w = try two()
        let plan = try await w.plan("new")
        let id = try #require(plan.sessionID)
        let app = CleanSessionService(plans: w.service)
        let (one, second) = (try plan.item("one").id, try plan.item("two").id)
        async let mine = app.dismiss([one], in: id)
        async let theirs = w.keep(second, in: id)
        async let joined = w.plan(id)
        _ = try await (mine, theirs, joined)
        let detail = try await w.show(id)
        #expect(Set(detail.dismissals.map(\.itemID)) == [one, second] && detail.plans.count == 2)
        #expect(detail.dismissals.first { $0.itemID == one }?.provenance.origin == .app)
        #expect(detail.dismissals.first { $0.itemID == second }?.provenance.origin == .cli)
    }
}

@Suite struct CleanSessionPrivacyTests {
    @Test func aDownloadsNameIsInNoSessionFileReplyOrError() async throws {
        let w = Wired(
            try EngineFixture(
                [downloads("folder", "Zebra"), downloads("inner", "Zebra/deep/Yak"), downloads("other", "Xerus")],
                "Downloads/Zebra/deep/Yak", "Downloads/Zebra/x", "Downloads/Xerus"))
        let plan = try await w.plan("new", "deep")
        let id = try #require(plan.sessionID)
        let inner = try #require(try plan.item("folder").nested.first?.id)
        var replies = [
            try await w.send("clean.session.show", ["sessionId": .string(id)]), try await w.send("clean.session.list"),
        ]
        let keep: [String: JSONValue] = ["sessionId": .string(id), "items": .array([.string(inner)])]
        replies.append(try await w.send("clean.session.dismiss", keep))
        let detail = try await w.show(id)
        #expect(detail.candidates.count == 3)
        #expect(
            detail.candidates.allSatisfy {
                $0.identity.path == nil && $0.identity.pathRedacted && $0.label == "Old Downloads item"
            })

        // The digest alone still keeps it, and what contains it.
        let next = try await w.plan(id, "deep")
        #expect(try next.item("inner").reason == .dismissed && next.item("folder").reason == .containsKept)
        #expect(try next.item("other").selected)
        replies.append(try await w.send("clean.safe", ["planId": .string(next.id)]))
        replies.append(try await w.send("clean.session.restoreDismissed", keep))
        for items in ["Zebra", "Zebra/deep/Yak", w.f.path("Downloads/Zebra")] {
            let params: [String: JSONValue] = ["sessionId": .string(id), "items": .array([.string(items)])]
            do { _ = try await w.send("clean.session.dismiss", params); Issue.record("Kept a name") } catch {
                #expect(error.code == .usage)
                replies.append(.string("\(error)"))
            }
        }
        let text = try replies.map { String(decoding: try WholeJSON.makeEncoder().encode($0), as: UTF8.self) }
        for text in text + [try w.written()] {
            for name in ["Zebra", "Yak", "Xerus"] { #expect(!text.contains(name)) }
        }
    }

    @Test func aMovedOrReplacedDownloadIsShownAgain() async throws {
        let w = Wired(
            try EngineFixture([downloads("one", "Zebra", "Renamed")], "Downloads/Zebra"))
        let plan = try await w.plan("new", "deep")
        let id = try #require(plan.sessionID)
        try await w.keep(plan.items[0].id, in: id)
        #expect(try await w.plan(id, "deep").items.map(\.reason) == [.dismissed])
        try FileManager.default.moveItem(
            atPath: w.f.path("Downloads/Zebra"), toPath: w.f.path("Downloads/Renamed"))
        #expect(try await w.plan(id, "deep").items.map(\.reason) == [nil])
        try FileManager.default.removeItem(atPath: w.f.path("Downloads/Renamed"))
        try w.f.write("Downloads/Zebra")
        #expect(try await w.plan(id, "deep").items.map(\.reason) == [nil])
    }
}

@Suite struct CleanSessionParameterTests {
    @Test(arguments: [
        ("clean.plan", #"{"preset":"deep","session":null}"#), ("clean.plan", #"{"preset":"deep","session":true}"#),
        ("clean.plan", #"{"session":"new"}"#), ("clean.plan", #"{"preset":"deep","session":"new","origin":"app"}"#),
        ("clean.plan", #"{"preset":"deep","session":"new","client":"x"}"#),
        ("clean.plan.last", #"{"preset":"deep","session":"new"}"#),
        ("clean.safe", #"{"planId":"a","session":"new"}"#), ("clean.safe", #"{"planId":"a","sessionId":"x"}"#),
        ("clean.session.list", "null"), ("clean.session.list", "[]"), ("clean.session.list", #"{"all":true}"#),
        ("clean.session.show", "{}"), ("clean.session.show", #"{"sessionId":1}"#),
        ("clean.session.show", #"{"sessionId":"0123456789ab","items":[]}"#),
        ("clean.session.dismiss", #"{"sessionId":"0123456789ab"}"#),
        ("clean.session.dismiss", #"{"sessionId":"0123456789ab","items":[]}"#),
        ("clean.session.dismiss", #"{"sessionId":"0123456789ab","items":"00000000-1"}"#),
        ("clean.session.dismiss", #"{"sessionId":"0123456789ab","items":["00000000-1",2]}"#),
        ("clean.session.dismiss", #"{"sessionId":"0123456789ab","items":["00000000-1"],"origin":"app"}"#),
        ("clean.session.dismiss", #"{"sessionId":"0123456789ab","items":["00000000-1"],"approved":true}"#),
        ("clean.session.restoreDismissed", #"{"sessionId":"0123456789ab","items":["/etc"]}"#),
        ("clean.session.restoreDismissed", #"{"sessionId":"0123456789ab","items":["00000000-1"],"tick":true}"#),
    ]) func otherParametersAreRefused(_ method: String, _ json: String) async throws {
        let w = try two()
        let params = try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
        guard case .failure(let error) = await w.router.respond(to: method, params: params) else {
            Issue.record("\(method) took \(json)")
            return
        }
        #expect(error.code == .usage)
        #expect(!FileManager.default.fileExists(atPath: w.folder))
    }

    @Test(arguments: ["", "New", "../../x", "session-1", "0123456789ABCDEF", "0123456789abcdef0"])
    func somethingElseIsNoSession(_ id: String) async throws {
        let w = try two()
        #expect(await code { try await w.plan(id) } == .cleanSessionInvalidID)
        #expect(await code { try await w.show(id) } == .cleanSessionInvalidID)
    }

    @Test func theDebugFixtureNeverSharesASessionWithTheRealHome() async throws {
        let w = try two()
        let real = try #require(try await w.plan("new").sessionID)
        func fixture(_ session: String) async throws -> CleanPlan {
            let params: [String: JSONValue] = [
                "preset": .string("balanced"), "session": .string(session), "fixture": .bool(true),
            ]
            return try WholeJSON.decode(CleanPlan.self, from: try await w.send("clean.plan", params))
        }
        let before = try w.written()
        let plan = try await fixture("new")
        let id = try #require(plan.sessionID)
        #expect(try await fixture(id).sessionID == id)
        #expect(await code { try await fixture(real) } == .cleanSessionNotFound)
        #expect(await code { try await w.plan(id) } == .cleanSessionNotFound)
        let kept = try await w.keep(plan.items[0].id, in: id)
        #expect(kept.dismissals.count == 1)
        #expect(try await w.run(plan.id).sessionID == id)
        #expect(try await w.show(id).runs.count == 1)
        #expect(try await w.list().map(\.id) == [real])
        #expect(try w.written() == before)
    }
}

@Test(arguments: [false, true])
func quickCleanReusesOnlyAFreshMeasurementOnce(_ expired: Bool) async throws {
    let f = try EngineFixture([safe("one", "a"), safe("two", "b")], a + "/file")
    let wired = Wired(f)
    _ = try await wired.service.refreshSummary(.balanced)
    #expect(try await wired.list().isEmpty)
    try f.write(b + "/file")
    wired.advance(.seconds(expired ? 901 : 600))
    let first = try await wired.service.review(.balanced)
    #expect(first.items.count == (expired ? 2 : 1))
    #expect(first.sessionID != nil)
    let second = try await wired.service.review(.balanced)
    #expect(second.items.count == 2)
}

@MainActor @Test func rescanInvalidatesDraftEvenWithNoViewer() async throws {
    let f = try EngineFixture([safe("one", "a"), safe("two", "b")], a + "/file")
    let wired = Wired(f)
    _ = try await wired.service.refreshSummary(.balanced)
    let controller = CleanSummaryController(service: wired.service)
    controller.invalidateForScan()
    #expect(!controller.isChecking)
    try f.write(b + "/file")
    let plan = try await wired.service.review(.balanced)
    #expect(plan.items.count == 2)
    let viewer = CleanSummaryViewer(.popover)
    controller.open(viewer)
    #expect(controller.isChecking)
    controller.close(viewer)
}

/// An app that opened after the caches were measured: invalidating, as its launch does, makes the next preview see it
/// open, so it offers to quit it. Without that, the reused measurement says it's closed.
@Test(arguments: [false, true])
func aLaunchedAppIsOpenInTheNextPreviewOnceInvalidated(_ invalidated: Bool) async throws {
    let f = try EngineFixture([safe("one", "a", running: true)], a + "/file")
    let wired = Wired(f)
    _ = try await wired.service.refreshSummary(.balanced)
    f.world.set { $0.apps = ["example"] }
    if invalidated { wired.service.invalidatePrepared() }
    let plan = try await wired.service.review(.balanced)
    let item = try #require(plan.items.first { $0.rule == "one" })
    #expect(item.waitsForQuit == invalidated)
    #expect(item.unblockedByQuitting == (invalidated ? ["example"] : nil))
}

/// Quick Clean's preview, once it's ready, by its one contributor's open apps.
@MainActor private func previewedOpenApps(_ wired: Wired) async throws -> Set<String> {
    let review = CleanReviewController(service: wired.service)
    defer { review.discard() }
    review.open()
    let deadline = ContinuousClock.now + .seconds(10)
    while case .loading = review.state, ContinuousClock.now < deadline { await Task.yield() }
    guard case .ready(let list, expired: false) = review.state else { throw CancellationError() }
    return try #require(list.contributors.first).openApps
}

/// The summary's check is held back while apps settle, but a preview made in that time must not reuse the measurement
/// from before the app opened: the event itself drops it.
@MainActor @Test func aPreviewRightAfterAnAppOpensHasItOpen() async throws {
    let f = try EngineFixture([safe("one", "a", running: true)], a + "/file")
    let wired = Wired(f)
    let summary = CleanSummaryController(service: wired.service)
    let viewer = CleanSummaryViewer(.popover)
    summary.open(viewer)
    defer { summary.close(viewer) }
    let deadline = ContinuousClock.now + .seconds(10)
    while summary.isChecking, ContinuousClock.now < deadline { await Task.yield() }
    try #require(!summary.isChecking && summary.summary != nil)
    f.world.set { $0.apps = ["example"] }
    summary.applicationOpenedOrQuit()
    // Only `invalidateForScan`, later, checks again.
    #expect(!summary.isChecking && summary.summary != nil)
    #expect(try await previewedOpenApps(wired) == ["example"])
}

/// An app that opens while the summary is measuring: that measurement is the old one, so it's kept for no preview.
@MainActor @Test func aMeasurementUnderwayWhenAnAppOpensIsNotReused() async throws {
    let f = try EngineFixture([safe("one", "a", running: true)], a + "/file")
    let wired = Wired(f)
    let reached = Gate()
    let resume = DispatchSemaphore(value: 0)
    f.world.set {
        $0.onApps = {
            f.world.set { $0.onApps = nil }
            reached.open()
            _ = resume.wait(timeout: .now() + 10)
        }
    }
    let summary = CleanSummaryController(service: wired.service)
    let viewer = CleanSummaryViewer(.popover)
    summary.open(viewer)
    defer { summary.close(viewer) }
    try #require(await reached.wait(timeout: .seconds(10)))
    summary.applicationOpenedOrQuit()
    resume.signal()
    let deadline = ContinuousClock.now + .seconds(10)
    while summary.isChecking, ContinuousClock.now < deadline { await Task.yield() }
    f.world.set { $0.apps = ["example"] }
    #expect(try await previewedOpenApps(wired) == ["example"])
}

@MainActor @Test func rescanningReleasesEachPreviewSlot() async throws {
    let wired = Wired(try EngineFixture([safe("one", "a")], a + "/file"))
    let controller = CleanReviewController(service: wired.service)
    for _ in 0..<5 {
        controller.open()
        while case .loading = controller.state { try await Task.sleep(for: .milliseconds(5)) }
        guard case .ready = controller.state else { Issue.record("Preview unavailable"); return }
        controller.discard()
    }
    _ = try await wired.plan()
}

@Test func derivedDataNamesStayInTheLivePlan() async throws {
    let project = "PrivateProject-" + String(repeating: "a", count: 28)
    let path = "Library/Developer/Xcode/DerivedData/" + project + "/Build"
    let f = try EngineFixture([ShippedCatalog.rule("xcode-derived-data")], path + "/file")
    let w = Wired(f)
    let plan = try await w.plan("new")
    let id = try #require(plan.sessionID)
    let item = try plan.item("xcode-derived-data")
    guard case .file(let file) = item.target else { Issue.record("Missing build directory"); return }
    #expect(file.path == f.path(path) && item.selected)
    let result = try await w.run(plan.id)
    let receiptID = try #require(result.receiptID)
    let receipt = try await CleanReceiptStore(testHome: f.disk.home).receipt(receiptID)
    let detail = try await w.show(id)
    #expect(detail.candidates.allSatisfy { $0.identity.pathRedacted && $0.identity.path == nil })
    #expect(try !w.written().contains(project))
    #expect(try !String(decoding: WholeJSON.makeEncoder().encode(receipt), as: UTF8.self).contains(project))
    #expect(try !String(decoding: WholeJSON.makeEncoder().encode(f.log()), as: UTF8.self).contains(project))
    #expect(CleanPrivacy(home: f.disk.home).isPrivate(f.path(path)))
}

@MainActor @Test func cancellingDuringSessionCommitReleasesSlot() async throws {
    let reached = Mutex(false)
    let resume = DispatchSemaphore(value: 0)
    let wired = Wired(try EngineFixture([safe("one", "a")], a + "/file"), capacity: 1) {
        if reached.withLock({ value in
            defer { value = true }; return !value
        }) {
            _ = resume.wait(timeout: .now() + 10)
        }
    }
    let controller = CleanReviewController(service: wired.service)
    controller.open()
    let deadline = ContinuousClock.now + .seconds(5)
    while !reached.withLock({ $0 }), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
    #expect(reached.withLock { $0 })
    controller.discard()
    try await Task.sleep(for: .milliseconds(30))
    resume.signal()
    _ = try await wired.plan()
}

private struct PausedPlanReply: IPCHandler {
    let service: CleanPlanService
    let published = Gate()
    let resume = Gate()
    func respond(to method: String, params: JSONValue) async -> IPCReply {
        await respond(to: method, params: params, progress: .ignored)
    }
    func respond(to method: String, params: JSONValue, progress: IPCProgress) async -> IPCReply {
        let reply = await service.respond(to: method, params: params, progress: progress)
        if case .data = reply { published.open() }
        _ = await resume.wait(timeout: .seconds(5))
        return reply
    }
}

@Test func socketDisconnectAfterPublicationRevokesPlan() async throws {
    let w = Wired(try EngineFixture([safe("one", "a")], a + "/file"), capacity: 1)
    let handler = PausedPlanReply(service: w.service)
    let temp = TempDir()
    let host = try startHost(temp.paths, handler: handler)
    defer { host.stop() }
    let raw = try #require(RawClient(path: temp.paths.socket))
    raw.send(
        try FrameCodec.encode(.hello(.init(protocolVersion: IPCProtocol.version)))
            + FrameCodec.encode(
                .request(.init(id: "test", method: "clean.plan", params: .object(["preset": .string("balanced")])))))
    try #require(await handler.published.wait(timeout: .seconds(5)))
    #expect(shutdown(raw.fd, SHUT_RDWR) == 0)
    handler.resume.open()
    let deadline = ContinuousClock.now + .seconds(3)
    while true {
        do { _ = try await w.plan(); return } catch let error as WholeError
            where error.code == .cleanPlansBusy && ContinuousClock.now < deadline
        {
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

@Test func keepCommittedDuringFinalProbeRestoresStagedItem() async throws {
    let rule = CleanPlanFixture.rule("one", "one", ["~/Library/Caches/a"], processes: [EngineFixture.guarded])
    let f = try EngineFixture([rule], a + "/file")
    let w = Wired(f, gates: EngineFixture.open)
    let plan = try await w.plan("new")
    let session = try #require(plan.sessionID)
    let item = try plan.item("one").id
    let reached = Gate()
    let resume = DispatchSemaphore(value: 0)
    let engine = f.engine(
        EngineFixture.open,
        .init(beforeRemoval: {
            f.world.set {
                $0.onApps = {
                    reached.open()
                    _ = resume.wait(timeout: .now() + 10)
                }
            }
        }))
    let task = Task {
        try await engine.run(.init(planID: plan.id, command: .safe), of: w.plans, origin: .app)
    }
    try #require(await reached.wait(timeout: .seconds(5)))
    _ = try await w.keep(item, in: session)
    resume.signal()
    let result = try await task.value
    #expect(result.items.first?.outcome == .skipped && f.exists(a + "/file"))
}

@Test func keepWritesAndFinalDecisionExcludeEachOther() {
    let gate = CleanKeepGate()
    let initial = gate.generation
    #expect(gate.beginWrite("s"))
    #expect(!gate.reserve("s", since: initial))
    gate.endWrite("s")
    #expect(!gate.reserve("s", since: initial))
    #expect(gate.reserve("s", since: gate.generation))
    #expect(!gate.beginWrite("s"))
    gate.release("s")
    #expect(gate.beginWrite("s"))
    gate.endWrite("s")
}

@MainActor @Test func quickCleanLiveProgressAndRefresh() async throws {
    let f = try EngineFixture([safe("one", "a")], a + "/file")
    let wired = Wired(f, gates: .init(safeDeletion: true, reviewTrash: false))
    let summary = CleanSummaryController(service: wired.service)
    let viewer = CleanSummaryViewer(.window)
    summary.open(viewer)
    defer { summary.close(viewer) }
    let deadline = ContinuousClock.now + .seconds(10)
    while summary.isChecking, ContinuousClock.now < deadline { await Task.yield() }
    let review = CleanReviewController(service: wired.service, engine: wired.engine)
    var progress: CleanRunProgress?
    var succeeded = false
    review.onProgress = { progress = $0 }
    review.onClean = { success in
        succeeded = success
        summary.invalidateForScan()
        #expect(summary.presentation().readyBytes == nil)
    }
    review.open()
    while !review.canRunSafe, ContinuousClock.now < deadline { await Task.yield() }
    try #require(review.canRunSafe)
    review.runSafe()
    while case .running = review.state, ContinuousClock.now < deadline { await Task.yield() }
    while summary.isChecking, ContinuousClock.now < deadline { await Task.yield() }
    #expect(succeeded)
    #expect(progress?.done == 1)
    #expect(!f.exists(a + "/file"))
    #expect(summary.presentation().readyBytes == 0)
}

@Test func cleanedTreePreservesSnapshotAndReindexesSurvivors() async {
    let tree = DiskTree(folders: [
        .init(name: "/", parent: nil, children: [1, 3], allocatedBytes: 120, files: 3, clonedFiles: 1),
        .init(name: "gone", parent: 0, children: [2], allocatedBytes: 80, files: 2, clonedFiles: 1),
        .init(name: "nested", parent: 1, allocatedBytes: 80, files: 2, clonedFiles: 1),
        .init(name: "keep", parent: 0, allocatedBytes: 40, files: 1),
    ])
    let original = DiskScanResult(root: "/", tree: tree, scannedAt: .now, duration: .zero)
    let removed = CleanTarget.File(
        path: "/gone", pathRedacted: false, device: 1, inode: 1,
        kind: "directory", modifiedSeconds: 0, modifiedNanoseconds: 0)
    let updated = await original.afterCleaning([removed, removed])
    #expect(updated.tree.index(of: "keep") == 1)
    #expect(updated.tree.root.allocatedBytes == 40)
    #expect(updated.tree.root.files == 1)
    #expect(updated.tree.root.clonedFiles == 0)
    #expect(updated.scannedAt == original.scannedAt)
    #expect(updated.folders == 2)
    let before = await DiskSunburst.make(DiskBrowser(result: original, home: "/Users/test"))
    let after = await DiskSunburst.make(DiskBrowser(result: updated, home: "/Users/test"))
    #expect(before.center == after.center && before.scannedAt == after.scannedAt)
    #expect(before.arc(of: 3) != nil && after.arc(of: 3) == nil)
    #expect(after.ring(1).compactMap(\.folder).map { updated.tree.path(of: $0) } == ["/keep"])
}

@Test func reusedQuickCleanPlanExpiresWithItsMeasurement() async throws {
    let f = try EngineFixture([safe("one", "a")], a + "/file")
    let wired = Wired(f)
    _ = try await wired.service.refreshSummary(.balanced)
    wired.advance(.seconds(600))
    let plan = try await wired.service.review(.balanced)
    wired.advance(.seconds(301))
    #expect(await code { try await wired.plans.show(plan.id) } == .cleanPlanExpired)
}

/// Quick Clean over a live engine in a fake home, with `one`'s app open and `two`'s closed.
@MainActor private func openAppReview() async throws -> (EngineFixture, CleanReviewController, CleanContributor) {
    let f = try EngineFixture([safe("one", "a", running: true), safe("two", "b")], a + "/file", b + "/file")
    f.world.set { $0.apps = ["example"] }
    let wired = Wired(f, gates: .init(safeDeletion: true, reviewTrash: false))
    // The summary's measurement still has the app open: the plan after a quit must not reuse one.
    _ = try await wired.service.refreshSummary(.balanced)
    let review = CleanReviewController(service: wired.service, engine: wired.engine)
    review.open()
    let deadline = ContinuousClock.now + .seconds(10)
    while !review.canRunSafe, ContinuousClock.now < deadline { await Task.yield() }
    guard case .ready(let list, _) = review.state else { throw CancellationError() }
    #expect(list.contributors.count == 2)
    return (f, review, try #require(list.contributors.first { $0.isOpen }))
}

@MainActor private func finished(_ review: CleanReviewController) async throws -> (String, Bool, String?) {
    let deadline = ContinuousClock.now + .seconds(10)
    while case .running = review.state, ContinuousClock.now < deadline { await Task.yield() }
    guard case .finished(_, let message, let warning, let cleared) = review.state else { throw CancellationError() }
    return (message, warning, cleared)
}

@MainActor private func everyID(_ review: CleanReviewController) -> Set<String> {
    guard case .ready(let list, _) = review.state else { return [] }
    return list.contributors.reduce(into: []) { $0.formUnion($1.itemIDs) }
}

@MainActor @Test func anAppThatQuitsHasItsCachesCleaned() async throws {
    let (f, review, open) = try await openAppReview()
    #expect(open.openItemIDs == open.itemIDs && open.itemIDs.count == 1 && open.openApps == ["example"])
    review.runSafe(only: everyID(review)) {
        f.world.set { $0.apps = [] }
        return []
    }
    let (_, warning, cleared) = try await finished(review)
    #expect(!warning && cleared != nil)
    #expect(!f.exists(a + "/file") && !f.exists(b + "/file"))
}

@MainActor @Test func anAppThatStaysOpenKeepsItsCachesAndTheRestIsCleaned() async throws {
    let (f, review, _) = try await openAppReview()
    review.runSafe(only: everyID(review)) { [("example", "Example")] }
    let (message, warning, cleared) = try await finished(review)
    #expect(warning && cleared != nil)
    #expect(message.hasPrefix("Kept the caches for Example."))
    #expect(f.exists(a + "/file") && !f.exists(b + "/file"))
}

@MainActor @Test func aSkippedAppThatExitsBeforeReplanningStillKeepsItsCaches() async throws {
    let (f, review, _) = try await openAppReview()
    review.runSafe(only: everyID(review)) {
        f.world.set { $0.apps = [] }
        return [("example", "Example")]
    }
    let (_, warning, cleared) = try await finished(review)
    #expect(warning && cleared != nil)
    #expect(f.exists(a + "/file") && !f.exists(b + "/file"))
}

/// The running apps a `CleanAppQuits` over `table` sees.
private final class OpenCopies: Sendable {
    let list = Mutex<[RunningApp]>([])

    /// Each copy's process runs from its own bundle.
    var table: ProcessTable {
        let identity: @Sendable (Int32) -> ProcessReading? = { pid in
            self.list.withLock { apps in
                apps.first { $0.pid == pid }.map {
                    ProcessReading(
                        pid: pid, uid: getuid(), name: "Example",
                        path: ($0.bundlePath ?? "") + "/Contents/MacOS/Example",
                        start: ProcessStart(seconds: 1, microseconds: 0), footprintBytes: nil, cpuNanoseconds: nil)
                }
            }
        }
        return ProcessTable(
            pids: { self.list.withLock { $0.map(\.pid) } }, process: identity, identity: identity,
            gpuClients: { [] }, apps: { self.list.withLock { $0 } }, exists: { identity($0) != nil }, now: { 0 },
            uid: getuid(), ownPID: 1, ownBundleID: nil)
    }
}

/// One copy's instance, counting the quits asked of it.
private final class CountingCopy: RunningAppHandle {
    let pid: Int32
    let open: OpenCopies
    let quits = Mutex(0)

    init(_ pid: Int32, in open: OpenCopies) {
        self.pid = pid
        self.open = open
    }

    func describe() -> RunningApp? { open.list.withLock { $0.first { $0.handle === self } } }
    var isTerminated: Bool { describe() == nil }
    func terminate() -> Bool {
        quits.withLock { $0 += 1 }
        return false
    }
}

/// Two copies at discovery leave no app to ask. Both quit before the fresh plan, which would then clean their caches:
/// they weren't asked, so the caches stay, and nobody is asked to quit.
@MainActor @Test func twoCopiesThatBothQuitBeforeReplanningKeepTheirCaches() async throws {
    let (f, review, open) = try await openAppReview()
    let running = OpenCopies()
    let copies = [CountingCopy(400, in: running), CountingCopy(401, in: running)]
    running.list.withLock { apps in
        apps = copies.map {
            RunningApp(
                pid: $0.pid, bundleID: "example", bundlePath: "/Applications/Example \($0.pid).app", name: "Example",
                policy: .regular, handle: $0)
        }
    }
    let table = running.table
    let quits = CleanAppQuits(
        sampler: ConsumerSampler(table: table, sleep: { _ in }),
        quitter: AppQuitter(table: table, wait: .zero, sleep: { _ in }), wait: .zero)
    let found = await quits.discover(Dictionary(uniqueKeysWithValues: open.openApps.map { ($0, open.name) }))
    #expect(found.targets.isEmpty && found.unasked == ["example": open.name])
    review.runSafe(only: everyID(review)) {
        running.list.withLock { $0 = [] }
        f.world.set { $0.apps = [] }
        return found.kept(await quits.quit(found.targets) { _ in true })
    }
    let (message, warning, cleared) = try await finished(review)
    #expect(warning && cleared != nil && message.hasPrefix("Kept the caches for \(open.name)."))
    #expect(f.exists(a + "/file") && !f.exists(b + "/file"))
    #expect(copies.allSatisfy { $0.quits.withLock { $0 } == 0 })
}

@MainActor @Test func allOpenDryRunsReleaseTheirPreviewSlots() async throws {
    let f = try EngineFixture([safe("one", "a", running: true)], a + "/file")
    f.world.set { $0.apps = ["example"] }
    let wired = Wired(f, capacity: 1)
    let review = CleanReviewController(service: wired.service, engine: wired.engine)
    for _ in 0..<3 {
        review.open()
        let deadline = ContinuousClock.now + .seconds(10)
        while case .loading = review.state, ContinuousClock.now < deadline { await Task.yield() }
        try #require(review.canRunSafe)
        review.runSafe(only: [], leavingOpen: ["Example"])
        let (_, warning, cleared) = try await finished(review)
        #expect(warning && cleared == nil)
        review.close()
    }
    _ = try await wired.plan()
    #expect(f.exists(a + "/file"))
}

@MainActor @Test func nothingRunsWhenTheOnlyPickedAppStaysOpen() async throws {
    let (f, review, open) = try await openAppReview()
    review.runSafe(only: open.itemIDs) { [("example", "Example")] }
    let (message, warning, cleared) = try await finished(review)
    #expect(message == "Kept the caches for Example." && warning && cleared == nil)
    #expect(f.exists(a + "/file") && f.exists(b + "/file"))
}

@MainActor @Test func aPlanMadeAfterAQuitTakesOnlyWhatWasPicked() async throws {
    let (f, review, open) = try await openAppReview()
    review.runSafe(only: open.itemIDs) {
        f.world.set { $0.apps = [] }
        return []
    }
    _ = try await finished(review)
    #expect(!f.exists(a + "/file") && f.exists(b + "/file"))
}

@MainActor @Test func aFolderReplacedWhileItsAppQuitIsKept() async throws {
    let (f, review, open) = try await openAppReview()
    review.runSafe(only: open.itemIDs) {
        f.world.set { $0.apps = [] }
        let folder = f.path(a)
        try? FileManager.default.moveItem(atPath: folder, toPath: folder + "-old")
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: folder + "/file", contents: Data([1]))
        return []
    }
    let (_, warning, cleared) = try await finished(review)
    #expect(warning && cleared == nil)
    #expect(f.exists(a + "/file"))
}

@MainActor @Test func aPlainRunNeverTakesAnOpenAppsCaches() async throws {
    let (f, review, _) = try await openAppReview()
    review.runSafe(only: everyID(review))
    _ = try await finished(review)
    #expect(f.exists(a + "/file") && !f.exists(b + "/file"))
}
