import Foundation
import Testing
import WholeKit
import WholeTestSupport

@testable import WholeCLICore

private let start = ProcessStart(seconds: 1_800_000_000, microseconds: 0)

/// An app instance that's already gone: these tests only render replies, nothing here can be asked to quit.
private final class GoneApp: RunningAppHandle {
    func describe() -> RunningApp? { nil }
    var isTerminated: Bool { true }
    func terminate() -> Bool { false }
}

private func consumer(_ name: String, kind: Consumer.Kind, bundleID: String?, value: Double, processes: Int = 1)
    -> Consumer
{
    Consumer(
        id: name, name: name, kind: kind, bundleID: bundleID, bundlePath: nil, pid: 300, processes: processes,
        value: value,
        target: bundleID.map {
            QuitTarget(
                pid: 300, start: start, bundleID: $0, bundlePath: "/Applications/\(name).app", name: name,
                handle: GoneApp())
        })
}

private func report(_ resource: ConsumerResource, _ rows: [Consumer]) -> ConsumersReport {
    ConsumersReport(
        resource: resource,
        measured: .init(
            rows: rows, snapshot: ProcessSnapshot(takenAt: 0, processes: [:], apps: []),
            windowNanoseconds: resource == .memory ? nil : 503_000_000),
        sampledAt: Date(timeIntervalSince1970: 1_800_000_000))
}

private let plan = QuitPlans.Plan(
    id: "quit-0123456789abcdef",
    target: QuitTarget(
        pid: 300, start: start, bundleID: "com.apple.TextEdit", bundlePath: "/System/Applications/TextEdit.app",
        name: "TextEdit", handle: GoneApp()),
    observed: .init(
        memoryBytes: 52_428_800, cpuPercent: 1.4, gpuPercent: nil, observedAt: .init(timeIntervalSince1970: 0)),
    createdAt: Date(timeIntervalSince1970: 1_800_000_000), expiresAt: Date(timeIntervalSince1970: 1_800_000_300),
    deadline: ContinuousClock.now + .seconds(300))

@Suite struct SysConsumersCommandTests {
    private func run(_ arguments: [String], data: JSONValue) async -> (CLIOutcome, FakeClient) {
        let client = FakeClient(data: data)
        let context = CLIContext(
            bundleIdentifier: Flavor.debug.cliBundleIdentifier, supportDirectory: "/nonexistent",
            launcher: FakeLauncher(), makeClient: { _, _ in client })
        return (await WholeCLI.run(arguments: arguments, context: context), client)
    }

    @Test func sendsTheResourceAndPassesTheDataThrough() async throws {
        let data = try WholeJSON.value(
            of: report(.cpu, [consumer("Xcode", kind: .app, bundleID: "com.apple.dt.Xcode", value: 180)]))
        let (outcome, client) = await run(["sys", "consumers", "--resource", "cpu", "--json"], data: data)
        #expect(outcome.exitCode == 0)
        #expect(outcome.stderr.isEmpty)
        #expect(client.requests.withLock { $0 } == ["sys.consumers"])
        #expect(client.sent.withLock { $0.first?.params } == .object(["resource": .string("cpu")]))
        let object = try #require(jsonObject(outcome.stdout))
        let payload = try #require(object["data"] as? [String: Any])
        #expect(payload["windowMs"] as? Int == 503)
        #expect(try #require(payload["consumers"] as? [[String: Any]]).first?["cpuPercent"] as? Double == 180)
    }

    @Test func memoryIsTheDefault() async throws {
        let (_, client) = await run(["sys", "consumers", "--json"], data: try WholeJSON.value(of: report(.memory, [])))
        #expect(client.sent.withLock { $0.first?.params } == .object(["resource": .string("memory")]))
    }

    @Test func anUnknownResourceIsAUsageError() async {
        let (outcome, client) = await run(["sys", "consumers", "--resource", "disk", "--json"], data: .object([:]))
        #expect(outcome.exitCode == 64)
        #expect(client.requests.withLock { $0 }.isEmpty)
    }

    @Test func humanOutput() {
        let text = ConsumersText.render(
            report(
                .memory,
                [
                    consumer(
                        "Google Chrome", kind: .app, bundleID: "com.google.Chrome", value: 2_254_857_830, processes: 14),
                    consumer("node", kind: .process, bundleID: nil, value: 524_288_000),
                ]))
        #expect(
            text == """
                  2.1 GB  Google Chrome (14 processes)  com.google.Chrome
                500.0 MB  node

                """)
        #expect(ConsumersText.render(report(.gpu, [])) == "Nothing to list.\n")
        #expect(
            ConsumersText.render(
                report(.gpu, [consumer("Safari", kind: .app, bundleID: "com.apple.Safari", value: 12)]))
                == "12%  Safari  com.apple.Safari\n\nGPU time per app is approximate.\n")
    }

    @Test func planSendsOnlyTheBundleID() async throws {
        let (outcome, client) = await run(
            ["sys", "quit", "plan", "--app", "com.apple.TextEdit"], data: try WholeJSON.value(of: QuitPlanReport(plan)))
        #expect(outcome.exitCode == 0)
        #expect(client.requests.withLock { $0 } == ["sys.quit.plan"])
        #expect(client.sent.withLock { $0.first?.params } == .object(["bundleId": .string("com.apple.TextEdit")]))
        #expect(
            outcome.stdout == """
                Plan quit-0123456789abcdef: quit TextEdit (com.apple.TextEdit, pid 300), using 50.0 MB memory, 1% CPU.
                Run `whole sys quit apply quit-0123456789abcdef` within 5 minutes to ask it to quit.

                """)
    }

    @Test func applySendsOnlyThePlanID() async throws {
        let (outcome, client) = await run(
            ["sys", "quit", "apply", "quit-0123456789abcdef", "--json"],
            data: try WholeJSON.value(of: QuitApplyReport(plan: plan, outcome: .stillRunning)))
        #expect(outcome.exitCode == 0)
        #expect(client.requests.withLock { $0 } == ["sys.quit.apply"])
        #expect(client.sent.withLock { $0.first?.params } == .object(["planId": .string("quit-0123456789abcdef")]))
        let object = try #require(jsonObject(outcome.stdout))
        let payload = try #require(object["data"] as? [String: Any])
        #expect(payload["outcome"] as? String == "stillRunning")
    }

    @Test(arguments: [
        ["sys", "quit", "plan", "--json"], ["sys", "quit", "plan", "--pid", "300", "--json"],
        ["sys", "quit", "apply", "--json"], ["sys", "quit", "apply", "x", "--force", "--json"],
        ["sys", "quit", "--json"],
    ])
    func noOtherWayToQuit(_ arguments: [String]) async {
        let (outcome, client) = await run(arguments, data: .object([:]))
        #expect(outcome.exitCode == 64)
        #expect(client.requests.withLock { $0 }.isEmpty)
    }

    @Test func applyOutcomesInWords() {
        func text(_ outcome: QuitOutcome) -> String {
            ConsumersText.render(apply: QuitApplyReport(plan: plan, outcome: outcome))
        }
        #expect(text(.terminated) == "TextEdit quit.\n")
        #expect(text(.stillRunning).contains("still running"))
        #expect(text(.targetChanged).contains("Nothing was sent"))
        #expect(text(.expired).contains("Nothing was sent"))
        #expect(text(.cancelled).contains("Nothing was sent"))
        #expect(text(.requestSent).contains("couldn't tell"))
    }

    @Test func anUnknownOutcomeDecodes() throws {
        let decoded = try WholeJSON.decode(QuitOutcome.self, from: .string("somethingNew"))
        #expect(decoded == .unknown)
    }

    @Test func anUnknownOutcomeIsNeutralInWords() throws {
        // A newer app's outcome says nothing of whether a request went out: not "asked to quit", not "nothing sent".
        let report = try WholeJSON.decode(
            QuitApplyReport.self,
            from: .object([
                "planId": .string("quit-0123456789abcdef"), "outcome": .string("somethingNew"),
                "app": try WholeJSON.value(of: QuitApplyReport(plan: plan, outcome: .terminated).app),
            ]))
        let text = ConsumersText.render(apply: report)
        #expect(text.hasPrefix("Unrecognized outcome for TextEdit."))
        #expect(!text.contains("Asked"))
        #expect(!text.contains("Nothing was sent"))
        #expect(!text.contains(" quit."))
    }
}
