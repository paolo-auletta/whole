import Foundation
import Synchronization
import Testing
import WholeTestSupport

@testable import WholeKit

/// Builds services over isolated fixture homes.
private final class ServiceFixture: Sendable {
    let saved = Mutex<[CleanPreset: CleanPlanSummary]>([:])
    let built = Mutex(0)
    let fixtureBuilt = Mutex(0)

    var summaries: CleanPlanSummaryStore {
        .init(
            load: { [self] preset in saved.withLock { $0[preset] } },
            save: { [self] summary in saved.withLock { $0[summary.preset] = summary } })
    }

    func planner() throws -> CleanPlanner {
        CleanPlanFixture.planner(home: try CleanPlanFixture.makeHome())
    }

    func service(
        planTimeout: Duration = .seconds(60), progressInterval: Duration = .zero, loadTimeout: Duration = .seconds(60),
        make: (@Sendable () throws -> CleanPlans)? = nil
    ) -> CleanPlanService {
        CleanPlanService(
            summaries: summaries, planTimeout: planTimeout, progressInterval: progressInterval,
            loadTimeout: loadTimeout,
            fixture: { [self] in
                fixtureBuilt.withLock { $0 += 1 }
                return CleanPlans(planner: try planner(), summaries: .init(load: { _ in nil }, save: { _ in }))
            },
            make: make ?? { [self] in
                built.withLock { $0 += 1 }
                return CleanPlans(planner: try planner(), summaries: summaries)
            })
    }

    /// Plans whose one rule waits in the dismissals step until the test lets it go, or it's cancelled.
    func stalling(_ started: Gate, _ stopped: Gate, ignoresCancellation: Gate? = nil) throws -> CleanPlans {
        let home = try CleanPlanFixture.makeHome()
        let sources = CleanProcessCheck.Sources(apps: { .init([]) }, processes: { .init([]) })
        return CleanPlans(
            planner: CleanPlanner(
                testHome: home.path, catalog: .init(version: 1, groups: [], rules: []),
                matcher: CleanRuleMatcher(testHome: home.path, sources: sources),
                dismissals: {
                    defer { withExtendedLifetime(home) {} }
                    started.open()
                    if let ignoresCancellation {
                        await ignoresCancellation.wait()
                    } else {
                        try? await Task.sleep(for: .seconds(60))
                    }
                    stopped.open()
                    return []
                }), summaries: summaries)
    }
}

private func params(_ preset: String = "balanced", fixture: Bool = false) -> JSONValue {
    .object(["preset": .string(preset)].merging(fixture ? ["fixture": .bool(true)] : [:]) { $1 })
}

extension IPCReply {
    fileprivate var value: JSONValue? { if case .data(let value) = self { value } else { nil } }
    fileprivate var error: WholeError? { if case .failure(let error) = self { error } else { nil } }
    fileprivate func plan() throws -> CleanPlan { try WholeJSON.decode(CleanPlan.self, from: #require(value)) }
}

private func text(_ value: some Encodable) throws -> String {
    String(decoding: try WholeJSON.makeEncoder().encode(value), as: UTF8.self)
}

@Suite struct CleanPlanServiceTests {
    @Test func planLastAndShowReplyWithTheCoresOwnJSON() async throws {
        let f = ServiceFixture()
        let service = f.service()
        #expect(f.built.withLock { $0 } == 0)  // Nothing is built before a request needs it.
        let none = await service.respond(to: "clean.plan.last", params: params())
        #expect(none == .data(.object(["preset": .string("balanced"), "summary": .null])))
        #expect(f.built.withLock { $0 } == 0)

        let reply = await service.respond(to: "clean.plan", params: params())
        let plan = try reply.plan()
        #expect(plan.preset == .balanced && !plan.items.isEmpty)
        #expect(try reply.value == WholeJSON.value(of: plan))
        #expect(await service.respond(to: "clean.show", params: .object(["planId": .string(plan.id)])) == reply)

        let last = await service.respond(to: "clean.plan.last", params: params())
        #expect(last.value?["preset"] == .string("balanced"))
        #expect(try last.value?["summary"] == WholeJSON.value(of: CleanPlanSummary(plan)))
        #expect(await service.respond(to: "clean.plan.last", params: params("deep")).value?["summary"] == .null)
        #expect(f.built.withLock { $0 } == 1)
        #expect(await service.respond(to: "clean.use", params: params()).error?.code == .unsupportedMethod)
    }

    @Test func fixturePlansShowButNeverReplaceRealSummaries() async throws {
        let f = ServiceFixture()
        let service = f.service()
        let made = await service.respond(to: "clean.plan", params: params(fixture: true))
        let id = try made.plan().id
        #expect(f.saved.withLock { $0 }.isEmpty && f.built.withLock { $0 } == 0)
        #expect(await service.respond(to: "clean.show", params: .object(["planId": .string(id)])) == made)

        // Both kinds live side by side.
        let real = await service.respond(to: "clean.plan", params: params())
        let summary = f.saved.withLock { $0[.balanced] }
        #expect(try summary == CleanPlanSummary(real.plan()))
        _ = try await service.respond(to: "clean.plan", params: params(fixture: true)).plan()
        #expect(f.saved.withLock { $0[.balanced] } == summary)
        #expect(await service.respond(to: "clean.show", params: .object(["planId": .string(id)])) == made)
        let realID = JSONValue.object(["planId": .string(try real.plan().id)])
        #expect(await service.respond(to: "clean.show", params: realID) == real)
        #expect(
            await service.respond(to: "clean.show", params: .object(["planId": .string("other")])).error?.code
                == .cleanPlanNotFound)
        #expect(f.fixtureBuilt.withLock { $0 } == 1)
    }

    @Test(arguments: [
        ("clean.plan", #"null"#), ("clean.plan", #"{}"#), ("clean.plan", #"{"preset":"max"}"#),
        ("clean.plan", #"{"preset":1}"#), ("clean.plan", #"{"preset":"deep","path":"/"}"#),
        ("clean.plan", #"{"preset":"deep","fixture":false}"#), ("clean.plan", #"{"preset":"deep","fixture":"/tmp"}"#),
        ("clean.plan.last", #"{}"#), ("clean.plan.last", #"{"preset":"deep","fixture":true}"#),
        ("clean.show", #"{}"#), ("clean.show", #"{"planId":""}"#), ("clean.show", #"{"planId":"a\nb"}"#),
        ("clean.show", #"{"planId":"a","preset":"deep"}"#),
    ]) func otherParametersAreRefused(_ method: String, _ json: String) async throws {
        let f = ServiceFixture()
        let params = try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
        #expect(await f.service().respond(to: method, params: params).error?.code == .usage)
        #expect(f.built.withLock { $0 } == 0 && f.fixtureBuilt.withLock { $0 } == 0)
    }

    @Test func simultaneousFirstRequestsBuildOnePlanner() async throws {
        let f = ServiceFixture()
        let service = f.service()
        let ids = await withTaskGroup(of: String?.self) { group in
            for _ in 0..<3 {
                group.addTask { try? await service.respond(to: "clean.plan", params: params()).plan().id }
            }
            return await group.reduce(into: Set<String>()) { if let id = $1 { $0.insert(id) } }
        }
        #expect(ids.count == 3 && f.built.withLock { $0 } == 1)
        for id in ids {
            #expect(await service.respond(to: "clean.show", params: .object(["planId": .string(id)])).value != nil)
        }
    }

    @Test func aBrokenCatalogIsAnErrorAndIsTriedAgain() async throws {
        let temp = TempDir()
        let service = CleanPlanService(
            flavor: .debug, resources: URL(filePath: temp.path), summaries: ServiceFixture().summaries,
            apps: { nil }, access: { .denied })
        #expect(
            await service.respond(to: "clean.plan", params: params()).error == CleanRulesService.unreadableCatalog)

        let f = ServiceFixture()
        let attempts = Mutex(0)
        let retried = f.service {
            guard
                attempts.withLock({
                    $0 += 1; return $0
                }) > 1
            else { throw POSIXError(.EIO) }
            return CleanPlans(planner: try f.planner(), summaries: f.summaries)
        }
        #expect(await retried.respond(to: "clean.plan", params: params()).error?.code == .internal)
        #expect(await retried.respond(to: "clean.plan", params: params()).value != nil)
    }

    @Test func aStalledLoadAnswersAtItsDeadline() async throws {
        let f = ServiceFixture()
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let service = f.service(loadTimeout: .milliseconds(50)) {
            release.wait()
            throw POSIXError(.EIO)
        }
        #expect(await service.respond(to: "clean.plan", params: params()).error?.code == .timeout)
    }

    @Test func aPlanAnswersTimeoutBeforeTheClientGivesUp() async throws {
        #expect(CleanPlanService.planTimeout < .seconds(120))
        let f = ServiceFixture()
        let (started, stopped, release) = (Gate(), Gate(), Gate())
        let plans = try f.stalling(started, stopped, ignoresCancellation: release)
        let service = f.service(planTimeout: .milliseconds(100)) { plans }
        // Answered though the work ignores its cancellation, and the next request waits for it no longer than that.
        #expect(await service.respond(to: "clean.plan", params: params()).error?.code == .timeout)
        #expect(await service.respond(to: "clean.plan", params: params()).error?.code == .timeout)
        release.open()
        #expect(await stopped.wait(timeout: .seconds(5)))
        #expect(f.saved.withLock { $0 }.isEmpty)
    }

    @Test func deadlineWinsAgainstResponsiveCancellation() async throws {
        let stopped = Gate()
        let service = ServiceFixture().service(planTimeout: .milliseconds(50))
        do {
            try await service.withDeadline {
                defer { stopped.open() }
                try await Task.sleep(for: .seconds(60))
            }
            Issue.record("Expected a planning timeout")
        } catch let error as WholeError {
            #expect(error.code == .timeout)
        }
        #expect(await stopped.wait(timeout: .seconds(5)))
    }

    @Test func aClientThatGoesAwayStopsThePlan() async throws {
        let f = ServiceFixture()
        let temp = TempDir()
        let (started, stopped) = (Gate(), Gate())
        let plans = try f.stalling(started, stopped)
        let service = f.service { plans }
        let host = try startHost(temp.paths, handler: IPCRouter(CleanPlanService.methods.map { ($0, service) }))
        defer { host.stop() }
        do {
            let client = try #require(RawClient(path: temp.paths.socket))
            try client.send(.hello(.init(protocolVersion: IPCProtocol.version)))
            try client.send(.request(.init(id: "r1", method: "clean.plan", params: params())))
            #expect(await started.wait(timeout: .seconds(5)))
        }  // Closed.
        #expect(await stopped.wait(timeout: .seconds(5)))
        #expect(f.saved.withLock { $0 }.isEmpty)
    }

    @Test func progressIsThrottledPerPhase() async throws {
        let f = ServiceFixture()
        let frames = Mutex<[JSONValue]>([])
        let progress = IPCProgress { value in frames.withLock { $0.append(value) } }
        _ = await f.service(progressInterval: .seconds(60)).respond(
            to: "clean.plan", params: params(), progress: progress)
        let seen = try frames.withLock { $0 }.map { try WholeJSON.decode(CleanPlanProgress.self, from: $0) }
        #expect(seen.map(\.phase) == [.finding, .measuring])
        #expect(seen.allSatisfy { $0.done == 0 && $0.total > 1 })
    }

    @Test func namesCrossOnlyInALivePlan() async throws {
        let f = ServiceFixture()
        let service = f.service()
        let frames = Mutex<[JSONValue]>([])
        let progress = IPCProgress { value in frames.withLock { $0.append(value) } }
        let reply = await service.respond(to: "clean.plan", params: params("deep"), progress: progress)
        #expect(try text(reply.value).contains("Old project") && !text(reply.value).contains("notes.txt"))
        let last = await service.respond(to: "clean.plan.last", params: params("deep"))
        for value in frames.withLock({ $0 }) + [try #require(last.value)] {
            let text = try text(value)
            #expect(!text.contains("Old project") && !text.contains("Invoice") && !text.contains("/"))
        }
        #expect(frames.withLock { $0.count } > 2)

        // An unexpected error's own text stays here.
        let failing = f.service { throw CocoaError(.fileReadNoPermission, userInfo: [NSFilePathErrorKey: "/secret"]) }
        let error = try #require(await failing.respond(to: "clean.plan", params: params()).error)
        #expect(error.code == .internal && !error.message.contains("secret") && error.hint == nil)
    }
}
