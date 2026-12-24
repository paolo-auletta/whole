import Foundation
import Testing
import WholeKit
import WholeTestSupport

@testable import WholeCLICore

@Suite struct DiskCommandTests {
    private static let sample: JSONValue = .object([
        "sampledAt": .string("2026-12-02T12:30:00Z"), "scanning": .bool(false), "state": .string("available"),
        "last": .object([
            "root": .string("/"), "scannedWholeDisk": .bool(true),
            "scannedAt": .string("2026-12-02T10:00:00Z"), "finishedAt": .string("2026-12-02T10:02:00Z"),
            "durationMs": .int(120_000), "categories": .object(["apps": .int(180_000_000_000)]),
            "largest": .array([
                .object([
                    "path": .string("/Applications"), "allocatedBytes": .int(25_000_000_000), "complete": .bool(true),
                ])
            ]),
            "volume": .object([
                "totalBytes": .int(500_000_000_000), "availableBytes": .int(150_000_000_000), "purgeableBytes": .null,
            ]),
            "summary": .object([
                "refusedFolders": .int(4), "failedReads": .int(2), "iCloudOnlyFiles": .int(7),
                "iCloudOnlyBytes": .int(900_000_000), "iCloudOnlyFolders": .int(3), "hiddenBytes": .int(68_000_000_000),
            ]),
        ]), "futureField": .bool(true),
    ])

    private func run(_ arguments: [String], data: JSONValue = Self.sample) async -> (CLIOutcome, FakeClient) {
        let client = FakeClient(data: data)
        let context = CLIContext(
            bundleIdentifier: Flavor.debug.cliBundleIdentifier, supportDirectory: "/nonexistent",
            launcher: FakeLauncher(), makeClient: { _, _ in client }, timing: fastTiming())
        return (await WholeCLI.run(arguments: arguments, context: context), client)
    }

    @Test(arguments: [["disk", "--json"], ["--json", "disk"]])
    func bareNounSendsOneStatusRequestAndPassesJSONThrough(_ arguments: [String]) async throws {
        let (output, client) = await run(arguments)
        #expect(output.exitCode == 0 && output.stderr.isEmpty)
        #expect(client.requests.withLock { $0 } == [DiskStatusService.method])
        let payload = try #require(jsonObject(output.stdout)?["data"] as? [String: Any])
        #expect(payload["futureField"] as? Bool == true)
        #expect(payload["state"] as? String == "available")
    }

    @Test func rescanIsExplicitAndTakesNoPath() async {
        let (output, client) = await run(["disk", "rescan", "--json"], data: .object(["state": .string("queued")]))
        #expect(output.exitCode == 0)
        #expect(client.requests.withLock { $0 } == [DiskRescanService.method])
        #expect((jsonObject(output.stdout)?["data"] as? [String: Any])?["state"] as? String == "queued")
        let (bad, unused) = await run(["disk", "rescan", "/tmp"])
        #expect(bad.exitCode != 0)
        #expect(unused.requests.withLock { $0 }.isEmpty)
    }

    @Test func humanOutputIncludesAgeSavedFiguresAndScope() async {
        let (output, client) = await run(["disk"])
        #expect(output.exitCode == 0 && output.stderr.isEmpty)
        #expect(client.requests.withLock { $0 } == [DiskStatusService.method])
        #expect(
            output.stdout == """
                Last finished scan: 2 hours ago, of the whole disk (/).
                By category: Apps 180.0 GB.
                Largest folders (protected ones as totals only):
                25.0 GB  /Applications
                Volume at scan: 150.0 GB free of 500.0 GB, purgeable unknown.
                4 folders refused; 2 other reads failed.
                iCloud-only, not counted: 7 files (900.0 MB) and 3 folders.
                Hidden space: 68.0 GB, including snapshots, other volumes and unreadable space.
                For fresh numbers: whole disk analyze [path]. A home scan can take minutes.

                """)
    }

    @Test func emptyAndRunningAreClearInBothModes() async throws {
        let none: JSONValue = .object([
            "sampledAt": .string("2026-12-02T12:30:00Z"), "scanning": .bool(true),
            "state": .string("none"), "last": .null,
        ])
        let (human, _) = await run(["disk"], data: none)
        #expect(
            human.stdout == """
                A disk scan is running in Whole Dev.
                No saved disk overview. Open Whole Dev's Disk section or run whole disk analyze.

                """)
        let (json, _) = await run(["disk", "--json"], data: none)
        #expect(json.exitCode == 0)
        #expect((jsonObject(json.stdout)?["data"] as? [String: Any])?["last"] is NSNull)
    }

    @Test func helpDocumentsBothCommandsWithoutConnecting() async {
        let (output, client) = await run(["disk", "--help", "--json"])
        #expect(output.exitCode == 0 && output.stderr.isEmpty)
        for required in ["OUTPUT (--json)", "data.last", "data.scanning", "EXAMPLES", "analyze", "--json"] {
            #expect(output.stdout.contains(required))
        }
        #expect(client.requests.withLock { $0 }.isEmpty)
    }

    @Test(
        arguments: zip(
            [0, 60, 3599, 3600, 7200, 86400, 3 * 86400, -5] as [Double],
            [
                "less than a minute ago", "1 minute ago", "59 minutes ago", "1 hour ago", "2 hours ago", "1 day ago",
                "3 days ago", "less than a minute ago",
            ]))
    func agesArePlural(_ seconds: Double, _ text: String) {
        #expect(DiskStatusText.age(seconds) == text)
    }

    @Test func countsHaveThousandsSeparators() throws {
        var result = try WholeJSON.decode(DiskStatus.self, from: Self.sample)
        result.last?.summary.iCloudOnlyFiles = 443_448
        result.last?.summary.refusedFolders = 1_273
        let text = DiskStatusText.render(result)
        #expect(text.contains("iCloud-only, not counted: 443,448 files"))
        #expect(text.contains("1,273 folders refused"))
    }

    @Test func terminalControlsCannotForgeFolderRows() throws {
        var result = try WholeJSON.decode(DiskStatus.self, from: Self.sample)
        result.last?.largest[0].path = "/Applications/evil\nrow\u{1B}\u{202E}"
        result.last?.largest[0].complete = false
        result.last?.largest[0].allocatedBytes = 0
        let text = DiskStatusText.render(result)
        #expect(text.contains("?  /Applications/evil\\u{A}row\\u{1B}\\u{202E}  (incomplete)"))
        #expect(!text.contains("\u{1B}") && !text.contains("\u{202E}"))
    }
}
