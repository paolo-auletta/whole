import Foundation
import Synchronization
import Testing
import WholeKit
import WholeTestSupport

@testable import WholeCLICore

private func item(
    _ name: String, _ path: String, _ bytes: UInt64, protected: Bool = false, complete: Bool = true,
    reclaimable: UInt64?? = nil, children: [DiskAnalysis.Item]? = nil
) -> DiskAnalysis.Item {
    DiskAnalysis.Item(
        name: name, path: path, allocatedBytes: bytes, isProtected: protected, files: protected ? nil : 3,
        complete: protected ? nil : complete, reclaimableBytes: reclaimable, children: protected ? nil : children)
}

private let sample: DiskAnalysis = {
    let json: JSONValue = .object([
        "root": try! WholeJSON.value(
            of: item(
                "me", "/Users/me", 412_300_000_000, complete: false,
                children: [
                    item("Library", "/Users/me/Library", 210_100_000_000, children: nil),
                    item("Documents", "/Users/me/Documents", 100_000_000_000, protected: true),
                    item("Projects", "/Users/me/Projects", 2_100_000, complete: false, children: nil),
                ])),
        "depth": .int(1), "scannedAt": .string("2026-11-25T10:00:00Z"), "durationMs": .int(123_400),
        "files": .int(1_234_567), "folders": .int(23_456), "refusedFolders": .int(541), "failedReads": .int(2),
        "iCloudOnlyFiles": .int(12_345), "iCloudOnlyBytes": .int(45_600_000_000), "iCloudOnlyFolders": .int(3),
        "otherVolumes": .int(0), "hardLinkDuplicates": .int(7),
    ])
    return try! WholeJSON.decode(DiskAnalysis.self, from: json)
}()

@Suite struct DiskAnalyzeCommandTests {
    @Test func retainedAnalysisUsesSeparateRoute() async throws {
        let id = UUID().uuidString
        let (_, client) = await run(["disk", "analyze", "--keep", "--json"])
        #expect(client.sent.withLock { $0.first?.params["keep"] } == .bool(true))
        let (_, reader) = await run(["disk", "analyze", "~/Library", "--from", id, "--json"])
        #expect(reader.requests.withLock { $0 } == [DiskAnalyzeService.reuseMethod])
        #expect(reader.sent.withLock { $0.first?.params["scanID"] } == .string(id))
        for args in [
            ["--from", id], [".", "--from", "invalid"], [".", "--from", id, "--keep"], ["--keep", "--reclaimable"],
            [".", "--from", id, "--reclaimable"],
        ] {
            let (outcome, invalid) = await run(["disk", "analyze"] + args)
            #expect(outcome.exitCode == 64 && invalid.requests.withLock { $0.isEmpty })
        }
    }

    private func run(
        _ arguments: [String], data: JSONValue = (try? WholeJSON.value(of: sample)) ?? .null,
        progress: [JSONValue] = [], statusLine: (@Sendable (String) -> Void)? = nil
    ) async -> (CLIOutcome, FakeClient) {
        let client = FakeClient(data: data, progress: progress)
        let context = CLIContext(
            bundleIdentifier: Flavor.debug.cliBundleIdentifier, supportDirectory: "/nonexistent",
            launcher: FakeLauncher(), makeClient: { _, _ in client }, timing: fastTiming(),
            homeDirectory: "/Users/me", currentDirectory: "/Users/me/work", statusLine: statusLine)
        return (await WholeCLI.run(arguments: arguments, context: context), client)
    }

    @Test(arguments: [
        ([String](), "/Users/me"), (["~"], "/Users/me"), (["~/Library"], "/Users/me/Library"),
        (["/tmp/x/../y"], "/tmp/x/../y"), (["sub/../other"], "/Users/me/work/sub/../other"),
        (["."], "/Users/me/work/."),
    ])
    func thePathIsMadeAbsoluteAndLeftForTheAppToWalk(arguments: [String], expected: String) async throws {
        let (outcome, client) = await run(["disk", "analyze", "--json"] + arguments)
        #expect(outcome.exitCode == 0)
        let params = try #require(client.sent.withLock { $0.first?.params })
        #expect(params == .object(["path": .string(expected), "depth": .int(1), "reclaimable": .bool(false)]))
        #expect(client.requests.withLock { $0 } == [DiskAnalyzeService.method])
    }

    @Test func depthAndReclaimableAreSent() async throws {
        let (_, client) = await run(["disk", "analyze", "/x", "--depth", "3", "--reclaimable", "--json"])
        let params = try #require(client.sent.withLock { $0.first?.params })
        #expect(params == .object(["path": .string("/x"), "depth": .int(3), "reclaimable": .bool(true)]))
    }

    @Test func topIsSentWithReclaimable() async throws {
        let (outcome, client) = await run(["disk", "analyze", "/x", "--top", "5", "--reclaimable", "--json"])
        #expect(outcome.exitCode == 0)
        let params = try #require(client.sent.withLock { $0.first?.params })
        #expect(
            params == .object(["path": .string("/x"), "depth": .int(1), "reclaimable": .bool(true), "top": .int(5)]))
    }

    @Test(arguments: [
        ["--depth", "-1"], ["--depth", "33"], ["--depth", "two"],
        ["--top", "-1"], ["--top", "0"], ["--top", "101"], ["--top", "five"], ["/a", "/b"],
    ])
    func badArgumentsAreUsageErrors(arguments: [String]) async throws {
        let (outcome, client) = await run(["disk", "analyze", "--json"] + arguments)
        #expect(outcome.exitCode == WholeCLI.usageExitCode)
        let error = try #require(jsonObject(outcome.stdout)?["error"] as? [String: Any])
        #expect(error["code"] as? String == "usage")
        #expect(client.requests.withLock { $0 }.isEmpty)
    }

    @Test func textShowsOmittedSubfolders() {
        var analysis = sample
        analysis.root.omittedChildren = 1
        #expect(DiskAnalyzeText.render(analysis).contains("(incomplete, 1 more subfolder omitted)"))
    }

    @Test func theRequestHasNoDeadline() async throws {
        let before = ContinuousClock.now
        let (_, client) = await run(["disk", "analyze", "--json"])
        let deadline = try #require(client.sent.withLock { $0.first?.deadline })
        #expect(before.duration(to: deadline) > .seconds(365 * 86_400))
    }

    @Test func jsonPassesTheAppsDataThroughAndWritesNoProgress() async throws {
        guard case .object(var data) = try WholeJSON.value(of: sample) else { Issue.record("not an object"); return }
        data["addedByANewerApp"] = .bool(true)
        let lines = Mutex<[String]>([])
        let progress = try WholeJSON.value(of: DiskAnalyzeProgress(phase: .scanning, entries: 5))
        let (outcome, _) = await run(
            ["--json", "disk", "analyze"], data: .object(data), progress: [progress],
            statusLine: { line in lines.withLock { $0.append(line) } })
        #expect(outcome.exitCode == 0 && outcome.stderr.isEmpty)
        let payload = try #require(jsonObject(outcome.stdout)?["data"] as? [String: Any])
        #expect(payload["addedByANewerApp"] as? Bool == true)
        #expect((payload["root"] as? [String: Any])?["protected"] as? Bool == false)
        #expect(lines.withLock { $0 }.isEmpty)
    }

    @Test func humanModeShowsProgressThenClearsIt() async throws {
        let lines = Mutex<[String]>([])
        let frames =
            try [
                DiskAnalyzeProgress(phase: .waiting),
                DiskAnalyzeProgress(
                    phase: .scanning, entries: 1_234, allocatedBytes: 5_600_000, currentPath: "/Users/me/x"),
            ].map(WholeJSON.value(of:)) + [.object(["phase": .string("fromTheFuture"), "entries": .int(9)])]
        let (outcome, _) = await run(
            ["disk", "analyze"], progress: frames, statusLine: { line in lines.withLock { $0.append(line) } })
        #expect(outcome.exitCode == 0)
        #expect(
            lines.withLock { $0 } == [
                "Waiting for another analysis to finish…", "Scanning… 1,234 items, 5.6 MB  /Users/me/x",
                "Scanning… 9 items, 0 B", "",
            ])
    }

    @Test func humanOutput() {
        #expect(
            DiskAnalyzeText.render(sample) == """
                412.3 GB  /Users/me  (incomplete)
                210.1 GB    Library
                100.0 GB    Documents  (protected)
                  2.1 MB    Projects  (incomplete)

                1,234,567 files in 23,456 folders, scanned in 2 min 3 s.
                541 folders couldn't be read: Whole isn't allowed to. Full Disk Access includes most of them.
                2 folders or files couldn't be read for another reason.
                iCloud-only, not downloaded and not counted: 12,345 files (45.6 GB) and 3 folders.
                Protected folders show one total. Only the Whole app shows what's inside them.

                """)
    }

    @Test func humanOutputWithReclaimableAndAVolume() throws {
        var analysis = sample
        analysis.root.children = nil
        analysis.root.reclaimableBytes = .some(nil)
        analysis.refusedFolders = 0
        analysis.failedReads = 0
        analysis.iCloudOnlyFiles = 0
        analysis.iCloudOnlyFolders = 0
        analysis.durationMs = 2_345
        analysis.volume = .init(totalBytes: 500_000_000_000, usedBytes: 420_000_000_000, hiddenBytes: 7_700_000_000)
        #expect(
            DiskAnalyzeText.render(analysis) == """
                412.3 GB  /Users/me  (incomplete, reclaimable unknown)

                1,234,567 files in 23,456 folders, scanned in 2.3 s.
                Hidden space: 7.7 GB used on the volume but not found by the scan (420.0 GB used of 500.0 GB).

                """)
    }

    @Test func humanOutputSaysTheRootsCategories() {
        var analysis = sample
        analysis.root.categories = ["system": 200_000_000_000, "developer": 150_000_000_000, "future": 7_000_000]
        #expect(
            DiskAnalyzeText.render(analysis).contains(
                "\nBy category: System 200.0 GB, Developer 150.0 GB, future 7.0 MB.\n"))
    }

    @Test func categoriesPassThroughJSON() throws {
        var analysis = sample
        analysis.root.categories = ["apps": 5, "other": 7]
        let decoded = try WholeJSON.decode(DiskAnalysis.self, from: try WholeJSON.value(of: analysis))
        #expect(decoded.root.categories == ["apps": 5, "other": 7])
        // An item without them (an older app, a protected folder) has none.
        #expect(decoded.root.children?[1].categories == nil)
    }

    @Test func namesCantForgeOrRestyleRows() {
        var analysis = sample
        analysis.root.children = [item("evil\n999.9 GB    fake\u{1B}[31m\u{202E}", "/Users/me/evil", 1_000)]
        let text = DiskAnalyzeText.render(analysis)
        #expect(text.contains("evil\\u{A}999.9 GB    fake\\u{1B}[31m\\u{202E}"))
        #expect(!text.contains("\u{1B}") && !text.contains("\u{202E}"))
        let line = DiskAnalyzeText.progress(.init(phase: .scanning, currentPath: "/a\rb"))
        #expect(line.hasSuffix("/a\\u{D}b"))
    }

    @Test func statusLinesFitTheTerminal() {
        #expect(TerminalStatusLine.fit("short", width: 10) == "short")
        #expect(TerminalStatusLine.fit("0123456789abcdef", width: 9) == "0123…cdef")
        // Wide characters take two columns each: the line stays within the width.
        let wide = TerminalStatusLine.fit("日本語のフォルダ名です", width: 9)
        #expect(wide == "日本…です")
        #expect(TerminalStatusLine.columns(wide) <= 9)
        #expect(TerminalStatusLine.columns(TerminalStatusLine.fit("/a/📁📁📁📁📁📁/b", width: 8)) <= 8)
    }

    @Test func anUnreadableProtectedFolderSaysSo() {
        var analysis = sample
        analysis.root.children = [
            DiskAnalysis.Item(
                name: "Documents", path: "/Users/me/Documents", allocatedBytes: 0, isProtected: true, files: nil,
                complete: false, unreadable: true, children: nil)
        ]
        // Its size is unknown, never "0 B".
        #expect(DiskAnalyzeText.render(analysis).contains("\n       ?    Documents  (protected, not readable)\n"))
        #expect(DiskAnalyzeText.render(analysis, appName: "Whole Dev").contains("Only the Whole Dev app shows"))
        // An app that predates `unreadable` says it with `complete: false` alone.
        analysis.root.children![0].unreadable = false
        #expect(DiskAnalyzeText.render(analysis).contains("       ?    Documents  (protected, not readable)"))
    }

    @Test func anUnreadableFolderSaysSo() throws {
        var analysis = sample
        analysis.root.children = [
            DiskAnalysis.Item(
                name: "locked", path: "/Users/me/locked", allocatedBytes: 0, isProtected: false, files: 0,
                complete: false, unreadable: true, children: []),
            DiskAnalysis.Item(
                name: "half", path: "/Users/me/half", allocatedBytes: 4_096, isProtected: false, files: 1,
                complete: false, unreadable: true, children: []),
        ]
        let text = DiskAnalyzeText.render(analysis)
        #expect(text.contains("\n       ?    locked  (not readable)\n"))
        #expect(text.contains("\n  4.1 KB    half  (not readable)\n"))  // A lower bound: what was read before.
        // Encoded only when true, and decoded back.
        let json = try WholeJSON.value(of: analysis)
        let decoded = try WholeJSON.decode(DiskAnalysis.self, from: json)
        #expect(decoded.root.children?.map(\.unreadable) == [true, true])
        #expect(decoded.root.unreadable == false)
        guard case .object(let root) = json, case .object(let item) = root["root"] else {
            Issue.record("not an object")
            return
        }
        #expect(item["unreadable"] == nil)
    }
}
