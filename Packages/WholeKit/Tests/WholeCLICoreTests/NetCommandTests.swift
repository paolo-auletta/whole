import Foundation
import Synchronization
import Testing
import WholeKit
import WholeTestSupport

@testable import WholeCLICore

private let lastTest = SpeedTestResult(
    testedAt: Date(timeIntervalSince1970: 1_800_000_000), durationMs: 12_276, downloadBitsPerSecond: 233_261_504,
    uploadBitsPerSecond: 330_833_760, idleLatencyMs: 28.6, interface: "en0")

private let status = NetworkStatus(
    sampledAt: Date(timeIntervalSince1970: 1_800_000_000),
    throughput: .init(downloadBitsPerSecond: 1_200_000, uploadBitsPerSecond: 32_000, windowMs: 503),
    speedTest: .init(state: "idle", last: lastTest, progress: nil))

@Suite struct NetCommandTests {
    private func run(
        _ arguments: [String], data: JSONValue, progress: [JSONValue] = [],
        statusLine: (@Sendable (String) -> Void)? = nil
    ) async -> (CLIOutcome, FakeClient) {
        let client = FakeClient(data: data, progress: progress)
        let context = CLIContext(
            bundleIdentifier: Flavor.debug.cliBundleIdentifier, supportDirectory: "/nonexistent",
            launcher: FakeLauncher(), makeClient: { _, _ in client }, statusLine: statusLine)
        return (await WholeCLI.run(arguments: arguments, context: context), client)
    }

    @Test(arguments: [["net", "--json"], ["--json", "net"]])
    func jsonPassesTheAppsDataThrough(_ arguments: [String]) async throws {
        let (outcome, client) = await run(arguments, data: try WholeJSON.value(of: status))
        #expect(outcome.exitCode == 0)
        #expect(outcome.stderr.isEmpty)
        let object = try #require(jsonObject(outcome.stdout))
        let payload = try #require(object["data"] as? [String: Any])
        #expect((payload["throughput"] as? [String: Any])?["windowMs"] as? Int == 503)
        #expect(client.requests.withLock { $0 } == ["net.status"])
    }

    @Test func humanOutput() {
        let now = Date(timeIntervalSince1970: 1_800_000_000 + 150)
        #expect(
            NetText.render(status, now: now) == """
                Download           1.2 Mbps
                Upload             32 Kbps
                Speed test         2 min ago: 233 Mbps down, 331 Mbps up
                                   29 ms idle latency

                """)
    }

    @Test func humanOutputBeforeAnyTestAndWhileOneRuns() {
        var none = status
        none.throughput = .init(downloadBitsPerSecond: nil, uploadBitsPerSecond: nil, windowMs: nil)
        none.speedTest = .init(state: "idle", last: nil, progress: nil)
        #expect(
            NetText.render(none) == """
                Download           Couldn't read
                Upload             Couldn't read
                Speed test         Not run yet → whole net speedtest

                """)
        none.speedTest = .init(state: "running", last: lastTest, progress: .starting)
        #expect(NetText.render(none).contains("Speed test         Running…"))
        // A timed-out test whose process is still exiting: never the earlier test's figures as if they were its own.
        none.speedTest = .init(state: "finishing", last: lastTest, progress: nil)
        #expect(
            NetText.render(none) == """
                Download           Couldn't read
                Upload             Couldn't read
                Speed test         Timed out; its process is still exiting

                """)
    }

    @Test func speedTestIsALongRequestWithProgressOnTheStatusLine() async throws {
        let lines = LineLog()
        let frames = try [
            SpeedTestProgress(phase: .download, downloadBitsPerSecond: 50_000_000),
            SpeedTestProgress(phase: .upload, downloadBitsPerSecond: 50_000_000, uploadBitsPerSecond: 9_000_000),
        ].map { try WholeJSON.value(of: $0) }
        let (outcome, client) = await run(
            ["net", "speedtest"], data: try WholeJSON.value(of: lastTest), progress: frames,
            statusLine: { lines.append($0) })
        #expect(outcome.exitCode == 0)
        #expect(
            outcome.stdout == """
                Download           233 Mbps
                Upload             331 Mbps
                Idle latency       29 ms
                Interface          en0
                Took               12 s

                """)
        #expect(client.requests.withLock { $0 } == ["net.speedtest"])
        // No deadline: the app ends it.
        let deadline = try #require(client.sent.withLock { $0.first?.deadline })
        #expect(deadline > .now + .seconds(86_400))
        #expect(
            lines.all == [
                "Starting the speed test…", "Testing download… 50.0 Mbps", "Testing upload… 9.0 Mbps  (↓ 50.0 Mbps)",
                "",
            ])
    }

    @Test func speedTestJSONWritesNothingToStderr() async throws {
        let lines = LineLog()
        let (outcome, _) = await run(
            ["net", "speedtest", "--json"], data: try WholeJSON.value(of: lastTest),
            progress: [try WholeJSON.value(of: SpeedTestProgress.starting)], statusLine: { lines.append($0) })
        #expect(outcome.exitCode == 0)
        #expect(outcome.stderr.isEmpty)
        #expect(lines.all.isEmpty)
        let object = try #require(jsonObject(outcome.stdout))
        let payload = try #require(object["data"] as? [String: Any])
        #expect(payload["downloadBitsPerSecond"] as? Int == 233_261_504)
        #expect(payload["responsivenessRPM"] == nil)
    }

    @Test func helpListsTheCommands() async {
        let (outcome, _) = await run(["--help"], data: .object([:]))
        #expect(outcome.stdout.contains("net"))
        let (net, _) = await run(["net", "--help"], data: .object([:]))
        #expect(net.stdout.contains("speedtest"))
    }
}

/// The status lines a command showed, in order.
private final class LineLog: Sendable {
    private let lines = Mutex<[String]>([])
    func append(_ line: String) { lines.withLock { $0.append(line) } }
    var all: [String] { lines.withLock { $0 } }
}
