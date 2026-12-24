import Foundation
import Synchronization
import Testing
import WholeKit
import WholeTestSupport

@testable import WholeCLICore

private let start = Date(timeIntervalSince1970: 1_800_000_000)

private let running = AwakeStatus(
    state: "on", startedAt: start, endsAt: start + 7200, remainingSeconds: 5040, duration: "2h",
    lidClosed: .init(requested: true, state: .holding))

private let off = AwakeStatus(
    state: "off", startedAt: nil, endsAt: nil, remainingSeconds: nil, duration: nil,
    lidClosed: .init(requested: false, state: .off))

@Suite struct AwakeCommandTests {
    private func run(_ arguments: [String], data: JSONValue) async -> (CLIOutcome, FakeClient) {
        let client = FakeClient(data: data)
        let context = CLIContext(
            bundleIdentifier: Flavor.debug.cliBundleIdentifier, supportDirectory: "/nonexistent",
            launcher: FakeLauncher(), makeClient: { _, _ in client })
        return (await WholeCLI.run(arguments: arguments, context: context), client)
    }

    @Test func statusPassesTheAppsDataThrough() async throws {
        let (outcome, client) = await run(["awake", "--json"], data: try WholeJSON.value(of: running))
        #expect(outcome.exitCode == 0)
        let object = try #require(jsonObject(outcome.stdout))
        let payload = try #require(object["data"] as? [String: Any])
        #expect(payload["remainingSeconds"] as? Int == 5040)
        #expect((payload["lidClosed"] as? [String: Any])?["state"] as? String == "holding")
        #expect(client.requests.withLock { $0 } == ["awake.status"])
    }

    @Test(arguments: [
        (["awake", "start", "--for", "90"], "90m", false),
        (["awake", "start", "--for", "2h", "--lid-closed"], "2h", true),
        (["awake", "start", "--indefinitely"], "indefinitely", false),
    ])
    func startSendsItsRequest(_ arguments: [String], _ duration: String, _ lidClosed: Bool) async throws {
        let (outcome, client) = await run(arguments, data: try WholeJSON.value(of: running))
        #expect(outcome.exitCode == 0)
        #expect(client.requests.withLock { $0 } == ["awake.start"])
        let params = try #require(client.sent.withLock { $0.first?.params })
        #expect(
            try WholeJSON.decode(AwakeStartRequest.self, from: params)
                == AwakeStartRequest(duration: duration, lidClosed: lidClosed))
    }

    @Test(arguments: [
        ["awake", "start"], ["awake", "start", "--for", "2h", "--indefinitely"], ["awake", "start", "--for", "0"],
        ["awake", "start", "--for", "soon"],
    ])
    func startNeedsOneValidLength(_ arguments: [String]) async throws {
        let (outcome, client) = await run(arguments, data: .object([:]))
        #expect(outcome.exitCode == 64)
        #expect(client.requests.withLock { $0 }.isEmpty)
    }

    @Test func stop() async throws {
        let (outcome, client) = await run(["awake", "stop"], data: try WholeJSON.value(of: off))
        #expect(outcome.exitCode == 0)
        #expect(outcome.stdout == "Keep awake         Off\n")
        #expect(client.requests.withLock { $0 } == ["awake.stop"])
    }

    @Test func humanOutput() {
        let text = AwakeText.render(running, now: start + 2160)
        let until = (start + 7200).formatted(date: .omitted, time: .shortened)
        #expect(
            text == """
                Keep awake         On, 1 h 24 min left (until \(until))
                Lid closed         Stays awake

                """)
        var forever = running
        forever.endsAt = nil
        forever.remainingSeconds = nil
        forever.lidClosed = .init(requested: true, state: .needsApproval)
        #expect(
            AwakeText.render(forever) == """
                Keep awake         On, until stopped
                Lid closed         Needs approval → System Settings › General › Login Items & Extensions

                """)
    }
}
