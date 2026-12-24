import Foundation
import Testing
import WholeKit
import WholeTestSupport

@testable import WholeCLICore

private let fullStats = SystemStats(
    sampledAt: Date(timeIntervalSince1970: 1_800_000_000),
    cpu: .init(usagePercent: 12.4, cores: [8.2, 15, 3.4, 40.6].map { .init(usagePercent: $0) }, windowMs: 503),
    gpu: .init(usagePercent: 3),
    memory: .init(
        totalBytes: 17_179_869_184, usedBytes: 11_811_160_064, appBytes: 1, wiredBytes: 1, compressedBytes: 1,
        cachedBytes: 1, pressure: .normal),
    temperatures: .init(cpuCelsius: 48.2, gpuCelsius: 41, hottestCelsius: 48.2),
    disk: .init(totalBytes: 494_384_795_648, availableBytes: 120_300_000_000, purgeableBytes: 12_100_000_000))

private let emptyStats = SystemStats(
    sampledAt: Date(timeIntervalSince1970: 1_800_000_000), cpu: .init(usagePercent: nil, cores: nil, windowMs: nil),
    gpu: .init(usagePercent: nil), memory: .init(nil), temperatures: .init(nil), disk: .init(nil))

@Suite struct SysStatsCommandTests {
    private func run(_ arguments: [String], data: JSONValue) async -> (CLIOutcome, FakeClient) {
        let client = FakeClient(data: data)
        let context = CLIContext(
            bundleIdentifier: Flavor.debug.cliBundleIdentifier, supportDirectory: "/nonexistent",
            launcher: FakeLauncher(), makeClient: { _, _ in client })
        return (await WholeCLI.run(arguments: arguments, context: context), client)
    }

    @Test(arguments: [["sys", "stats", "--json"], ["--json", "sys", "stats"], ["sys", "--json", "stats"]])
    func jsonPassesTheAppsDataThrough(_ arguments: [String]) async throws {
        guard case .object(var data) = try WholeJSON.value(of: fullStats) else {
            Issue.record("expected an object")
            return
        }
        data["addedByANewerApp"] = .bool(true)
        let (outcome, client) = await run(arguments, data: .object(data))
        #expect(outcome.exitCode == 0)
        #expect(outcome.stderr.isEmpty)
        let object = try #require(jsonObject(outcome.stdout))
        #expect(object["ok"] as? Bool == true)
        let payload = try #require(object["data"] as? [String: Any])
        #expect(payload["addedByANewerApp"] as? Bool == true)
        #expect((payload["cpu"] as? [String: Any])?["windowMs"] as? Int == 503)
        #expect(client.requests.withLock { $0 } == ["sys.stats"])
    }

    @Test func humanOutput() async throws {
        let (outcome, _) = await run(["sys", "stats"], data: try WholeJSON.value(of: fullStats))
        #expect(outcome.exitCode == 0)
        #expect(
            outcome.stdout == """
                CPU                12%
                Cores              8% 15% 3% 41%
                GPU                3%
                Memory             11.0 GB of 16.0 GB used
                Memory pressure    Normal
                Temperature        CPU 48 °C, GPU 41 °C
                Disk               120.3 GB available (+12.1 GB purgeable) of 494.4 GB

                """)
    }

    @Test func humanOutputWithNothingReadable() {
        #expect(
            SysStatsText.render(emptyStats) == """
                CPU                Couldn't read
                GPU                Couldn't read
                Memory             Couldn't read
                Memory pressure    Couldn't read
                Temperature        Couldn't read
                Disk               Couldn't read

                """)
    }

    @Test func manyCoresWrapEightPerLine() {
        var stats = emptyStats
        stats.cpu.cores = (0..<10).map { .init(usagePercent: Double($0)) }
        #expect(
            SysStatsText.render(stats).contains(
                "Cores              0% 1% 2% 3% 4% 5% 6% 7%\n                   8% 9%\n"))
    }

    @Test func bareGroupShowsHelpOrAUsageError() async throws {
        let (text, textClient) = await run(["sys"], data: .null)
        #expect(text.exitCode == 0)
        #expect(text.stdout.contains("stats"))
        #expect(textClient.connects.withLock { $0 } == 0)

        let (json, jsonClient) = await run(["sys", "--json"], data: .null)
        #expect(json.exitCode == 64)
        let object = try #require(jsonObject(json.stdout))
        #expect((object["error"] as? [String: Any])?["code"] as? String == "usage")
        #expect(jsonClient.connects.withLock { $0 } == 0)
    }

    @Test func helpFollowsTheContract() async {
        let (outcome, client) = await run(["sys", "stats", "--help"], data: .null)
        #expect(outcome.exitCode == 0)
        #expect(outcome.stdout.contains("Read-only"))
        #expect(outcome.stdout.contains("OUTPUT (--json)"))
        #expect(outcome.stdout.contains("whole sys stats --json"))
        #expect(client.connects.withLock { $0 } == 0)
        let (root, _) = await run(["--help"], data: .null)
        #expect(root.stdout.contains("sys"))
    }

    @Test func byteFormatting() {
        #expect(TextRow.diskBytes(999) == "999 B")
        #expect(TextRow.diskBytes(1_500) == "1.5 KB")
        #expect(TextRow.diskBytes(494_384_795_648) == "494.4 GB")
        #expect(TextRow.memoryBytes(17_179_869_184) == "16.0 GB")
    }
}

@Suite struct StatusHeadlineTextTests {
    private func render(_ headline: StatusSnapshot.Headline?) -> String {
        StatusText.render(
            StatusSnapshot(
                app: .init(flavor: .release, version: "1.0.0", launchAtLogin: .enabled),
                cpu: .init(sampledAt: Date(), usagePercent: 12.4), permissions: .init(fullDiskAccess: .granted),
                headline: headline))
    }

    @Test func showsTheHeadline() {
        let text = render(
            .init(
                memory: .init(pressure: .warning), temperatures: .init(hottestCelsius: 55.6),
                disk: .init(availableBytes: 120_300_000_000)))
        #expect(
            text.hasPrefix(
                """
                CPU                12%
                Memory pressure    Warning
                Temperature        56 °C
                Disk               120.3 GB available
                Full Disk Access   Granted

                """))
    }

    @Test func nullsAreCouldntRead() {
        let text = render(
            .init(
                memory: .init(pressure: nil), temperatures: .init(hottestCelsius: nil), disk: .init(availableBytes: nil)
            ))
        #expect(text.contains("Memory pressure    Couldn't read\n"))
        #expect(text.contains("Temperature        Couldn't read\n"))
        #expect(text.contains("Disk               Couldn't read\n"))
    }

    /// An app that predates #11 sends no headline: no lines rather than "Couldn't read".
    @Test func anOlderAppShowsNoHeadlineLines() {
        let text = render(nil)
        #expect(!text.contains("Memory"))
        #expect(!text.contains("Temperature"))
        #expect(!text.contains("\nDisk "))  // Not "Full Disk Access".
    }
}
