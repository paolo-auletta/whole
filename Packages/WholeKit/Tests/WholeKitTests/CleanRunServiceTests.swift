import Darwin
import Foundation
import Synchronization
import Testing
import WholeTestSupport

@testable import WholeKit

/// The real socket server over `clean.plan`, `clean.show`, `clean.safe` and `clean.apply`, sharing one planner.
final class CleanRunSocket: Sendable {
    /// Says when a run's request was cancelled and when it ended, which a client that left can't see.
    private struct Watched: IPCHandler {
        let inner: CleanRunService
        let cancelled: Gate
        let ended: Gate
        func respond(to method: String, params: JSONValue) async -> IPCReply {
            await respond(to: method, params: params, progress: .ignored)
        }
        func respond(to method: String, params: JSONValue, progress: IPCProgress) async -> IPCReply {
            defer { ended.open() }
            return await withTaskCancellationHandler {
                await inner.respond(to: method, params: params, progress: progress)
            } onCancel: {
                cancelled.open()
            }
        }
    }

    let cancelled = Gate()
    let ended = Gate()
    private let temp = TempDir()
    private let host: IPCHost

    /// `load` runs in the planner's lazy construction, before the first request gets `plans`.
    init(_ plans: CleanPlans, _ engine: CleanEngine, load: @escaping @Sendable () -> Void = {}) throws {
        let made = Mutex<CleanPlans?>(nil)
        let service = CleanPlanService(
            summaries: .init(load: { _ in nil }, save: { _ in }), loadTimeout: .seconds(60),
            fixture: {
                let plans = try CleanPlanFixture.make(summaries: .init(load: { _ in nil }, save: { _ in }))
                made.withLock { $0 = plans }
                return plans
            },
            make: {
                load()
                return plans
            })
        fixture = { made.withLock { $0 } }
        let runs = Watched(inner: CleanRunService(plans: service, engine: engine), cancelled: cancelled, ended: ended)
        let routes: [(method: String, handler: any IPCHandler)] =
            CleanPlanService.methods.map { ($0, service) } + CleanRunService.methods.map { ($0, runs) }
        host = try startHost(temp.paths, handler: IPCRouter(routes))
    }

    /// The Debug fixture's plans, once a request made them.
    let fixture: @Sendable () -> CleanPlans?

    deinit {
        host.stop()
    }

    /// One request on its own connection, as any program of the user can send it.
    func send(
        _ method: String, _ params: [String: JSONValue], onProgress: (@Sendable (JSONValue) -> Void)? = nil
    ) async throws -> Reply {
        try await send(method, .object(params), onProgress: onProgress)
    }

    func send(
        _ method: String, _ params: JSONValue, onProgress: (@Sendable (JSONValue) -> Void)? = nil
    ) async throws -> Reply {
        let deadline = ContinuousClock.now + .seconds(60)
        let session = try await IPCClient(paths: temp.paths, flavor: .debug).connect(until: deadline).get()
        return Reply(result: await session.request(method, params: params, until: deadline, onProgress: onProgress))
    }

    /// Sends a request and gives the open connection: dropping it is the client going away.
    func start(_ method: String, _ params: [String: JSONValue]) throws -> RawClient {
        let client = try #require(RawClient(path: temp.paths.socket))
        try client.send(.hello(.init(protocolVersion: IPCProtocol.version)))
        try client.send(.request(.init(id: "r1", method: method, params: .object(params))))
        return client
    }

    struct Reply {
        let result: Result<JSONValue, IPCRequestFailure>
        var error: WholeError? { if case .failure(.app(let error)) = result { error } else { nil } }
        func run() throws -> CleanRunResult { try WholeJSON.decode(CleanRunResult.self, from: result.get()) }
        func plan() throws -> CleanPlan { try WholeJSON.decode(CleanPlan.self, from: result.get()) }
    }
}

private let a = "Library/Caches/a"
private let b = "Library/Caches/b"
private let c = "Library/Caches/c"

private func rule(_ id: String, _ path: String, _ tier: CleanRule.Tier = .safe) -> CleanRule {
    CleanPlanFixture.rule(id, id, ["~/Library/Caches/" + path], tier: tier)
}

private func three() throws -> EngineFixture {
    try EngineFixture([rule("one", "a"), rule("two", "b"), rule("three", "c")], a + "/x", b + "/x", c + "/x")
}

/// Two Safe items and a Review one.
private func mixed() throws -> EngineFixture {
    try EngineFixture([rule("one", "a"), rule("two", "b"), rule("three", "c", .review)], a + "/x", b + "/x", c + "/x")
}

@Suite struct CleanRunServiceTests {
    @Test(arguments: CleanRunService.methods) func aRunIsDryAndSharesThePlannerOfCleanPlan(_ method: String)
        async throws
    {
        let f = try three()
        let socket = try CleanRunSocket(f.plans, f.engine(.dryRun))
        let planned = try await socket.send("clean.plan", ["preset": .string("balanced")]).plan()
        #expect(try await f.plans.show(planned.id) == planned)
        let before = try f.tree()
        let frames = Mutex<[JSONValue]>([])
        let result = try await socket.send(method, ["planId": .string(planned.id)]) { value in
            frames.withLock { $0.append(value) }
        }.run()

        #expect(result.planID == planned.id && result.command.rawValue == method.dropFirst("clean.".count))
        #expect(result.dryRun && result.closedGates == [.safeDeletion] && result.origin == .cli)
        #expect(result.items.map(\.id) == planned.items.map(\.id))
        #expect(result.items.allSatisfy { $0.outcome == .wouldDelete } && result.freeSpaceChange == nil)
        #expect(try f.tree() == before)
        let log = try f.log()
        #expect(log.map(\.kind) == ["start", "item", "item", "item", "run"])
        #expect(log.allSatisfy { $0.runID == result.runID } && log[0].origin == "cli" && log[4].origin == "cli")
        // Frames are coalesced, so any of them can be missing.
        let seen = try frames.withLock { $0 }.map { try WholeJSON.decode(CleanRunProgress.self, from: $0) }
        #expect(seen.map(\.done) == seen.map(\.done).sorted() && seen.allSatisfy { $0.total == 3 && $0.done <= 3 })

        // Used up, for every method.
        for (method, params) in [
            ("clean.safe", ["planId": JSONValue.string(planned.id)]),
            ("clean.apply", ["planId": .string(planned.id), "only": .array([])]),
            ("clean.show", ["planId": .string(planned.id)]),
        ] { #expect(try await socket.send(method, params).error?.code == .cleanPlanUsed) }
        #expect(try await socket.send(method, ["planId": .string("other")]).error?.code == .cleanPlanNotFound)
        #expect(try f.log().count == 5)
    }

    @Test(arguments: CleanRunService.methods)
    func safeGateAloneRemovesOnlyBalancedSafeItems(_ method: String) async throws {
        let f = try mixed()
        let socket = try CleanRunSocket(f.plans, f.engine(.shipped))
        let plan = try await socket.send("clean.plan", ["preset": .string("balanced")]).plan()
        let result = try await socket.send(method, ["planId": .string(plan.id)]).run()
        #expect(!result.dryRun && result.closedGates.isEmpty && result.origin == .cli)
        #expect(result.items.map(\.rule) == ["one", "two"])
        #expect(result.totals.deleted.items == 2 && result.totals.trashed.items == 0)
        #expect(!f.exists(a) && !f.exists(b) && f.exists(c + "/x"))
        #expect(try await socket.send(method, ["planId": .string(plan.id)]).error?.code == .cleanPlanUsed)
    }

    @Test func aSelectionOnlyShrinks() async throws {
        let f = try mixed()
        let socket = try CleanRunSocket(f.plans, f.engine(.dryRun))
        func run(_ method: String, _ fields: (CleanPlan) throws -> [String: JSONValue]) async throws -> CleanRunResult {
            let plan = try await f.plans.plan(.deep)
            let params = try fields(plan).merging(["planId": .string(plan.id)]) { $1 }
            return try await socket.send(method, params).run()
        }
        func ids(_ plan: CleanPlan, _ rules: String...) -> JSONValue {
            .array(plan.items.filter { rules.contains($0.rule) }.map { .string($0.id) })
        }
        #expect(try await run("clean.safe") { _ in [:] }.items.map(\.rule) == ["one", "two"])
        #expect(try await run("clean.safe") { ["only": ids($0, "two")] }.items.map(\.rule) == ["two"])
        #expect(try await run("clean.apply") { ["exclude": ids($0, "one", "three")] }.items.map(\.rule) == ["two"])
        let both = try await run("clean.apply") { ["only": ids($0, "one", "two"), "exclude": ids($0, "one")] }
        #expect(both.items.map(\.rule) == ["two"])
        // An empty `only` is nothing, never everything.
        #expect(try await run("clean.safe") { _ in ["only": .array([])] }.items.isEmpty)
    }

    /// With every gate open, so that nothing but the refusal keeps the files.
    @Test func nothingInARequestApprovesAReviewItem() async throws {
        let f = try mixed()
        let plan = try await f.plans.plan(.deep)
        let before = try f.tree()
        let socket = try CleanRunSocket(f.plans, f.engine())
        let review = JSONValue.array([.string(try #require(plan.items.first { $0.rule == "three" }?.id))])
        let id = JSONValue.string(plan.id)
        #expect(try await socket.send("clean.apply", ["planId": id]).error?.code == .cleanApprovalRequired)
        #expect(
            try await socket.send("clean.apply", ["planId": id, "only": review]).error?.code == .cleanApprovalRequired)
        #expect(
            try await socket.send("clean.safe", ["planId": id, "only": review]).error?.code == .cleanSelectionInvalid)

        let invented: [String: JSONValue] = [
            "approval": .string("Zebra"), "approved": .bool(true), "approvalId": .string("1"), "yes": .bool(true),
            "force": .bool(true), "origin": .string("app"), "command": .string("safe"), "dryRun": .bool(false),
            "gates": .object(["reviewTrash": .bool(true)]), "reviewTrash": .bool(true), "fixture": .bool(true),
            "path": .string("/Zebra"), "preset": .string("deep"), "planID": id, "Zebra": .null,
        ]
        for method in CleanRunService.methods {
            for (name, value) in invented {
                for only in [nil, review, .array([])] as [JSONValue?] {
                    var params = ["planId": id, name: value]
                    params["only"] = only
                    let error = try await socket.send(method, params).error
                    #expect(error?.code == .usage && error?.message.contains("Zebra") == false, "\(method) \(name)")
                }
            }
        }
        #expect(try f.tree() == before && f.log().isEmpty)
        #expect(try await f.plans.show(plan.id) == plan)  // Still usable.
    }

    @Test(arguments: [
        "null", "[]", "{}", #"{"planId":""}"#, #"{"planId":1}"#, #"{"planId":"a\nb"}"#,
        #"{"planId":"a","only":"a-1"}"#, #"{"planId":"a","only":null}"#, #"{"planId":"a","only":[1]}"#,
        #"{"planId":"a","only":["a-1",null]}"#, #"{"planId":"a","exclude":{}}"#, #"{"planId":"a","exclude":true}"#,
    ]) func malformedParametersAreRefusedBeforeAnythingLoads(_ json: String) async throws {
        let f = try three()
        let loaded = Mutex(false)
        let socket = try CleanRunSocket(f.plans, f.engine(.shipped)) { loaded.withLock { $0 = true } }
        let params = try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
        for method in CleanRunService.methods {
            #expect(try await socket.send(method, params).error?.code == .usage)
        }
        #expect(!loaded.withLock { $0 })
    }

    @Test(arguments: [["clean.safe"], ["clean.apply"], ["clean.safe", "clean.apply"]])
    func simultaneousRequestsGiveOneRun(_ methods: [String]) async throws {
        let f = try three()
        let plan = try await f.plans.plan()
        let socket = try CleanRunSocket(f.plans, f.engine(.shipped))
        let codes = try await withThrowingTaskGroup(of: WholeError.Code?.self) { group in
            for index in 0..<8 {
                group.addTask {
                    try await socket.send(methods[index % methods.count], ["planId": .string(plan.id)]).error?.code
                }
            }
            return try await group.reduce(into: []) { $0.append($1) }
        }
        #expect(codes.count { $0 == nil } == 1 && codes.count { $0 == .cleanPlanUsed } == 7)
        #expect(try f.log().map(\.kind) == ["start", "item", "item", "item", "run"])
    }

    // MARK: Going away

    @Test func aClientThatLeavesBeforeThePlanIsUsedRunsNothing() async throws {
        let f = try three()
        let plan = try await f.plans.plan()
        let before = try f.tree()
        let (loading, go) = (Gate(), DispatchSemaphore(value: 0))
        let socket = try CleanRunSocket(f.plans, f.engine()) {
            loading.open()
            go.wait()
        }
        defer { go.signal() }
        do {
            let client = try socket.start("clean.safe", ["planId": .string(plan.id)])
            #expect(await loading.wait(timeout: .seconds(10)))
            withExtendedLifetime(client) {}
        }  // Closed.
        #expect(await socket.ended.wait(timeout: .seconds(10)))
        go.signal()
        #expect(try f.tree() == before && f.log().isEmpty)
        #expect(try await f.plans.show(plan.id) == plan)
        // And the next client can run it.
        #expect(try await socket.send("clean.safe", ["planId": .string(plan.id)]).run().totals.deleted.items == 3)
    }

    /// An engine that waits halfway through its first item, in the fake home.
    private func halfway(_ f: EngineFixture) -> (engine: CleanEngine, reached: Gate, go: DispatchSemaphore) {
        let (reached, go) = (Gate(), DispatchSemaphore(value: 0))
        let engine = f.engine(
            EngineFixture.open,
            .init(beforeRemoval: {
                reached.open()
                go.wait()
            }))
        return (engine, reached, go)
    }

    private func expectOnlyTheFirst(_ f: EngineFixture, _ plan: CleanPlan, _ reason: CleanRunItem.Reason) throws {
        #expect(!f.exists(a) && f.exists(b + "/x") && f.exists(c + "/x"))
        #expect(try f.disk.children(f.disk.staging + "/Objects").isEmpty)
        let log = try f.log()
        #expect(log.map(\.kind) == ["start", "item", "item", "item", "run"])
        #expect(log.map(\.reason)[2...3] == [reason.rawValue, reason.rawValue])
        #expect(log[4].totals?.counts == ["deleted": 1, "skipped": 2] && log.allSatisfy { $0.planID == plan.id })
    }

    @Test func aClientThatLeavesDuringARunStopsItAfterTheItem() async throws {
        let f = try three()
        let plan = try await f.plans.plan()
        let (engine, reached, go) = halfway(f)
        let socket = try CleanRunSocket(f.plans, engine)
        do {
            let client = try socket.start("clean.safe", ["planId": .string(plan.id)])
            #expect(await reached.wait(timeout: .seconds(10)))
            withExtendedLifetime(client) {}
        }  // Closed.
        #expect(await socket.cancelled.wait(timeout: .seconds(10)))
        for _ in 0..<3 { go.signal() }
        #expect(await socket.ended.wait(timeout: .seconds(10)))
        try expectOnlyTheFirst(f, plan, .clientDisconnected)
        #expect(try await socket.send("clean.safe", ["planId": .string(plan.id)]).error?.code == .cleanPlanUsed)
    }

    @Test func quittingStopsARunAndRefusesTheNext() async throws {
        let f = try three()
        let (plan, other) = (try await f.plans.plan(), try await f.plans.plan())
        let (engine, reached, go) = halfway(f)
        let socket = try CleanRunSocket(f.plans, engine)
        async let reply = socket.send("clean.safe", ["planId": .string(plan.id)])
        #expect(await reached.wait(timeout: .seconds(10)))
        let quitting = Task { await engine.quit() }
        // A refusal for quitting shows that it was asked. Until then the id is the one refused.
        let params: [String: JSONValue] = ["planId": .string(other.id), "only": .array([.string("unknown")])]
        while try await socket.send("clean.safe", params).error?.code == .cleanSelectionInvalid {}
        let error = try await socket.send("clean.safe", ["planId": .string(other.id)]).error
        #expect(error?.code == .internal && error?.message.contains("quitting") == true)
        for _ in 0..<3 { go.signal() }
        let result = try await reply.run()
        await quitting.value
        #expect(result.stopped == .appQuitting && result.items.map(\.outcome) == [.deleted, .skipped, .skipped])
        try expectOnlyTheFirst(f, plan, .appQuitting)
        #expect(try await f.plans.show(other.id) == other)
    }

    // MARK: The Debug fixture

    /// The real engine here is live, which a fixture plan must never reach.
    @Test func aFixturePlanStaysInItsMadeUpHome() async throws {
        let f = try three()
        let real = try await f.plans.plan()
        let before = try f.tree()
        let socket = try CleanRunSocket(f.plans, f.engine())
        let params: [String: JSONValue] = ["preset": .string("deep"), "fixture": .bool(true)]
        let plan = try await socket.send("clean.plan", params).plan()
        let id = JSONValue.string(plan.id)
        let home = try #require(socket.fixture()?.planner.home)
        #expect(try await socket.send("clean.apply", ["planId": id]).error?.code == .cleanApprovalRequired)
        let crossed = JSONValue.array([.string(try #require(real.items.first?.id))])
        #expect(
            try await socket.send("clean.safe", ["planId": id, "only": crossed]).error?.code == .cleanSelectionInvalid)

        let result = try await socket.send("clean.safe", ["planId": id]).run()
        #expect(result.dryRun && result.closedGates == [.safeDeletion] && !result.items.isEmpty)
        #expect(result.items.allSatisfy { $0.outcome == .wouldDelete })
        #expect(FileManager.default.fileExists(atPath: home + "/Library/Caches/example-tool/packages/data"))
        #expect(try OperationsLogWriter(home: home).read().allSatisfy { $0.runID == result.runID })
        #expect(try OperationsLogWriter(home: home).read().count == result.items.count + 2)
        // The used one is still the fixture's, and the real home saw none of it.
        #expect(try await socket.send("clean.safe", ["planId": id]).error?.code == .cleanPlanUsed)
        #expect(try f.tree() == before && f.log().isEmpty)
        #expect(try await socket.send("clean.safe", ["planId": .string(real.id)]).run().totals.deleted.items == 3)
        #expect(try f.log().allSatisfy { $0.planID == real.id })
    }

    @Test func aPrivateNameIsInNoReplyOrProgress() async throws {
        let rule = CleanPlanFixture.rule("downloads", "Old Downloads", ["~/Downloads/Zebra"], privateNames: true)
        let f = try EngineFixture([rule], "Downloads/Zebra/inside")
        let plan = try await f.plans.plan()
        let socket = try CleanRunSocket(f.plans, f.engine(.shipped))
        let frames = Mutex<[JSONValue]>([])
        let params: [String: JSONValue] = ["planId": .string(plan.id), "only": .array([.string("Zebra")])]
        let refusal = try await socket.send("clean.safe", params).error
        #expect(refusal?.code == .cleanSelectionInvalid && !String(describing: refusal).contains("Zebra"))
        let reply = try await socket.send("clean.safe", ["planId": .string(plan.id)]) { value in
            frames.withLock { $0.append(value) }
        }
        #expect(try reply.run().items.map(\.label) == ["Old Downloads item"])
        for value in frames.withLock({ $0 }) + [try reply.result.get()] {
            #expect(!String(decoding: try WholeJSON.makeEncoder().encode(value), as: UTF8.self).contains("Zebra"))
        }
    }
}
