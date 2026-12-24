import Foundation
import Testing
import WholeKit
import WholeTestSupport

@testable import WholeCLICore

@Suite struct CleanCommandTests {
    private static let sample: JSONValue = .object([
        "entries": .array([
            .object([
                "recordedAt": .string("2026-12-07T10:00:00Z"), "runID": .string("run-a"), "kind": .string("item"),
                "planID": .string("plan-a"), "rule": .string("cache"), "path": .string("/fake/cache"),
                "estimatedBytes": .int(123), "outcome": .string("conflict"),
                "reason": .string("original name occupied"),
                "location": .string("/fake/cache (restored by Whole) unique"),
            ]),
            .object([
                "recordedAt": .string("2026-12-07T10:00:01Z"), "runID": .string("run-a"), "kind": .string("run"),
                "planID": .string("plan-a"),
                "totals": .object([
                    "counts": .object(["conflict": .int(1)]), "deletedBytes": .int(0), "trashedBytes": .int(0),
                    "skippedBytes": .int(0), "failedBytes": .int(0), "conflictBytes": .int(123),
                    "freeSpaceChange": .null,
                ]),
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

    @Test(arguments: [["clean", "log", "--plan", "plan-a", "--json"], ["--json", "clean", "log", "--plan", "plan-a"]])
    func jsonUsesOneIPCRequestAndPreservesEnvelopeData(_ arguments: [String]) async throws {
        let (output, client) = await run(arguments)
        #expect(output.exitCode == 0 && output.stderr.isEmpty)
        #expect(client.requests.withLock { $0 } == ["clean.log"])
        #expect(client.sent.withLock { $0.first?.params } == .object(["plan": .string("plan-a")]))
        let envelope = try #require(jsonObject(output.stdout))
        #expect(envelope["schema"] as? String == "whole/v1" && envelope["ok"] as? Bool == true)
        #expect((envelope["data"] as? [String: Any])?["futureField"] as? Bool == true)
    }

    @Test func humanOutputShowsOutcomeConflictLocationAndHonestTotals() async {
        let (output, client) = await run(["clean", "log"])
        #expect(output.exitCode == 0 && output.stderr.isEmpty)
        #expect(client.sent.withLock { $0.first?.params } == .object([:]))
        #expect(
            output.stdout == """
                2026-12-07T10:00:00Z  conflict  /fake/cache  123 B estimated  original name occupied  Location: /fake/cache (restored by Whole) unique  Plan: plan-a  Rule: cache
                2026-12-07T10:00:01Z  Run run-a: 0 B estimated deleted, 0 B trashed, 0 B skipped, 0 B failed, 123 B conflict; free-space change unknown; conflict 1  Plan: plan-a

                """)
    }

    @Test func emptyLogIsSuccessAndControlsAreEscaped() async throws {
        let (empty, _) = await run(["clean", "log"], data: .object(["entries": .array([])]))
        #expect(empty.exitCode == 0 && empty.stdout == "No recorded cleaning operations.\n")
        var snapshot = try WholeJSON.decode(OperationsLogSnapshot.self, from: Self.sample)
        snapshot.entries[0].path = "/fake/evil\nrow\u{1B}\u{202E}"
        let text = CleanLogText.render(snapshot)
        #expect(text.contains("/fake/evil\\u{A}row\\u{1B}\\u{202E}"))
        #expect(!text.contains("\u{1B}") && !text.contains("\u{202E}"))
    }

    @Test func corruptLineWarningAndScaledSizesAppearInHumanOutput() async throws {
        var snapshot = try WholeJSON.decode(OperationsLogSnapshot.self, from: Self.sample)
        snapshot.skippedLines = 2
        snapshot.entries[0].estimatedBytes = 1_200_000
        snapshot.entries[1].totals?.freeSpaceChange = -1_200_000
        let data = try WholeJSON.value(of: snapshot)
        let (human, _) = await run(["clean", "log"], data: data)
        #expect(human.stdout.hasPrefix("Skipped 2 corrupt log lines.\n"))
        #expect(human.stdout.contains("1.2 MB estimated"))
        #expect(human.stdout.contains("free-space change -1.2 MB"))
        let (json, _) = await run(["clean", "log", "--json"], data: data)
        let decoded = try #require(jsonObject(json.stdout)?["data"] as? [String: Any])
        #expect(decoded["skippedLines"] as? Int == 2)
        #expect((decoded["entries"] as? [[String: Any]])?.first?["estimatedBytes"] as? Int == 1_200_000)
    }

    @Test(arguments: ["", "bad\nid", String(repeating: "a", count: 257)])
    func invalidPlanIsUsageWithoutConnecting(_ id: String) async {
        let (output, client) = await run(["clean", "log", "--plan", id, "--json"])
        #expect(output.exitCode == 64 && output.stderr.isEmpty)
        #expect(client.requests.withLock { $0 }.isEmpty)
    }

    @Test func helpDocumentsFieldsAndDoesNotConnect() async {
        let (output, client) = await run(["clean", "log", "--help", "--json"])
        #expect(output.exitCode == 0 && output.stderr.isEmpty)
        for required in ["OUTPUT (--json)", "data.entries", "EXAMPLES", "--plan", "--json"] {
            #expect(output.stdout.contains(required))
        }
        #expect(client.requests.withLock { $0 }.isEmpty)
    }

    @Test func omittedPathAndSaturatedBytesDecodeAndRender() async throws {
        var snapshot = try WholeJSON.decode(OperationsLogSnapshot.self, from: Self.sample)
        snapshot.entries[0].path = nil
        snapshot.entries[0].location = nil
        snapshot.entries[0].estimatedBytes = UInt64(Int64.max)
        snapshot.entries[1].totals?.conflictBytes = UInt64(Int64.max)
        let data = try WholeJSON.value(of: snapshot)
        let (human, _) = await run(["clean", "log"], data: data)
        #expect(human.exitCode == 0 && human.stderr.isEmpty)
        #expect(human.stdout.contains("conflict  Path omitted"))
        let (json, _) = await run(["clean", "log", "--json"], data: data)
        #expect(json.exitCode == 0 && json.stderr.isEmpty)
        #expect(json.stdout.contains("\"estimatedBytes\":\(Int64.max)"))
        #expect(json.stdout.contains("\"conflictBytes\":\(Int64.max)"))
    }

    private static func shippedRules() throws -> JSONValue {
        let url = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../../../../Rules/catalog.json").standardizedFileURL
        return try WholeJSON.value(of: CleanRulesReply(CleanCatalog(data: Data(contentsOf: url))))
    }

    @Test func rulesUseOneStaticRequestAndKeepUnknownFields() async throws {
        let data = try WholeJSON.decode([String: JSONValue].self, from: Self.shippedRules())
            .merging(["futureField": .bool(true)]) { $1 }
        let (output, client) = await run(["clean", "rules", "--json"], data: .object(data))
        #expect(output.exitCode == 0 && output.stderr.isEmpty)
        #expect(client.requests.withLock { $0 } == ["clean.rules"])
        #expect(client.sent.withLock { $0.first?.params } == .object([:]))
        let reply = try #require(jsonObject(output.stdout)?["data"] as? [String: Any])
        #expect(reply["futureField"] as? Bool == true)
        let rules = try #require(reply["rules"] as? [[String: Any]])
        for rule in rules where rule["tier"] as? String == "safe" {
            #expect(rule["regenerates"] as? Bool == true && rule["disposal"] as? String == "delete")
        }
        let review = rules.filter { $0["tier"] as? String == "review" }
        #expect(
            review.compactMap { $0["id"] as? String }
                == ["user-logs", "unavailable-simulators", "simulator-runtimes", "docker", "trash"])
        #expect(review.allSatisfy { $0["disposal"] as? String == "reportOnly" && $0["regenerates"] as? Bool == false })
    }

    @Test func humanRulesExplainThemselves() async throws {
        let (output, _) = await run(["clean", "rules"], data: try Self.shippedRules())
        #expect(output.exitCode == 0 && output.stderr.isEmpty)
        for text in [
            "Yarn package cache  [yarn-cache]\n  Safe: can be deleted, comes back when needed\n  Matches    ~/Library/Caches/Yarn/v6\n",
            "npm package cache  [npm-cache]\n  Safe: can be deleted, comes back when needed\n  Matches    ~/.npm/_cacache\n",
            "Go build cache  [go-build-cache]\n  Safe: can be deleted, comes back when needed\n  Matches    ~/Library/Caches/go-build/<build shard>\n",
            "~/Library/Application Support/GitHub Desktop/GPUCache",
            "~/Library/Caches/Google/Chrome/<profile>/Cache",
            "~/Library/Caches/Microsoft Edge/<profile>/Cache",
            "Information only: Whole never removes it",
            "  No action  Logs are a record", "Simulators Xcode reports as unavailable", "not among the newest 2",
            "  Matches    The Trash, as one total", "  By hand    In Finder, open the Trash",
            "             docker system df\n",
        ] { #expect(output.stdout.contains(text), "\(text)") }
        for text in ["{", "Documents", "/Desktop", "Keychains", ".claude", ".codex"] {
            #expect(!output.stdout.contains(text), "\(text)")
        }
    }

    @Test func unfamiliarRuleKindsAreNeverShownAsRemovable() throws {
        var reply = try WholeJSON.decode(CleanRulesReply.self, from: Self.shippedRules())
        reply.rules = [reply.rules[0]]
        reply.rules[0].disposal = "shred"
        reply.rules[0].name = "Evil\u{1B}"
        let text = CleanRulesText.render(reply)
        #expect(text.contains("update the whole command") && !text.contains("can be deleted"))
        #expect(text.contains("Evil\\u{1B}"))
    }

    @Test func rulesHelpDoesNotConnect() async {
        let (output, client) = await run(["clean", "rules", "--help"])
        #expect(output.exitCode == 0 && output.stdout.contains("OUTPUT (--json)"))
        let (extra, other) = await run(["clean", "rules", "extra", "--json"])
        #expect(extra.exitCode == 64)
        #expect(client.requests.withLock { $0 }.isEmpty && other.requests.withLock { $0 }.isEmpty)
    }
}
