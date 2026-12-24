import Foundation
import Testing
import WholeKit
import WholeTestSupport

@testable import WholeCLICore

@Suite struct CleanReceiptCommandTests {
    static let id = "0123456789ab"

    // MARK: - Replies, as the app sends them

    private static func summary(
        counts: String = #"{"deleted":1,"trashed":1,"skipped":1}"#, deleted: UInt64 = 3_000_000_000,
        trashed: UInt64 = 2_000_000_000, restored: UInt64 = 0, potential: UInt64 = 1_000_000_000, unknown: Int = 0,
        free: String = "-5000000", kind: String = "clean", dryRun: Bool = false,
        ended: String = #""2026-12-15T10:01:00Z""#, extra: String = ""
    ) -> String {
        """
        {"id":"\(id)","kind":"\(kind)","runID":"run-1","planID":"plan-1","origin":"cli","command":"apply",
        "dryRun":\(dryRun),"startedAt":"2026-12-15T10:00:00Z","endedAt":\(ended),"restorableItems":1,\(extra)
        "totals":{"counts":\(counts),"deletedBytes":\(deleted),"trashedBytes":\(trashed),
        "restoredBytes":\(restored),"potentialBytes":\(potential),"unknownSizeItems":\(unknown),
        "freeSpaceChange":\(free)},"futureField":true}
        """
    }

    private static let items = """
        [{"id":"p-1","rule":"cache","path":"/Users/me/Library/Caches/one","kind":"directory","disposal":"delete",
        "outcome":"deleted","estimatedBytes":3000000000,
        "restore":{"status":"not-restorable","checkedAt":"2026-12-15T10:00:30Z"}},
        {"id":"p-2","rule":"old-downloads","label":"Old Downloads item","kind":"file","disposal":"trash",
        "outcome":"trashed","estimatedBytes":2000000000,
        "restore":{"status":"available","checkedAt":"2026-12-15T10:00:40Z"}},
        {"id":"p-3","rule":"cache","path":"/Users/me/Library/Caches/two","kind":"directory","disposal":"delete",
        "outcome":"skipped","reason":"appRunning","recovered":true,"estimatedBytes":null}]
        """

    private static func json(_ text: String) throws -> JSONValue {
        try WholeJSON.makeDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }

    private static func receipt(_ summary: String = summary(), items: String = items, omitted: Int = 0) throws
        -> JSONValue
    { try json(#"{"receipt":\#(summary),"items":\#(items),"omittedItems":\#(omitted)}"#) }

    private static func list(_ summaries: [String], omitted: Int = 0, corrupt: String = "[]") throws -> JSONValue {
        try json(
            #"{"receipts":[\#(summaries.joined(separator: ","))],"omittedReceipts":\#(omitted),"corruptIDs":\#(corrupt)}"#
        )
    }

    private func run(_ arguments: [String], data: JSONValue = .object([:])) async -> (CLIOutcome, FakeClient) {
        let client = FakeClient(data: data)
        let outcome = await WholeCLI.run(
            arguments: arguments,
            context: CLIContext(
                bundleIdentifier: Flavor.debug.cliBundleIdentifier, supportDirectory: "/nonexistent",
                launcher: FakeLauncher(), makeClient: { _, _ in client }, timing: fastTiming()))
        return (outcome, client)
    }

    private func show(_ data: JSONValue) async -> String {
        let (outcome, _) = await run(["clean", "receipt", Self.id], data: data)
        #expect(outcome.exitCode == 0, "\(outcome.stderr)")
        return outcome.stdout
    }

    private func expect(_ text: String, _ parts: [String]) {
        for part in parts { #expect(text.contains(part), "Missing \(part) in \(text)") }
    }

    // MARK: - Routing

    @Test(arguments: [
        (["clean", "receipt"], "clean.receipt.list", JSONValue.object([:])),
        (["clean", "receipt", id], "clean.receipt.show", .object(["receiptId": .string(id)])),
    ])
    func routesOneRequestAndPassesTheReplyThrough(
        _ arguments: [String], _ method: String, _ params: JSONValue
    ) async throws {
        for arguments in [["--json"] + arguments, arguments + ["--json"]] {
            let (outcome, client) = await run(arguments, data: .object(["futureField": .bool(true)]))
            #expect(outcome.exitCode == 0 && outcome.stderr.isEmpty)
            #expect(client.requests.withLock { $0 } == [method])
            #expect(client.sent.withLock { $0.map(\.params) } == [params])
            let envelope = try #require(jsonObject(outcome.stdout))
            #expect(envelope["schema"] as? String == "whole/v1" && envelope["ok"] as? Bool == true)
            #expect((envelope["data"] as? [String: Any])?["futureField"] as? Bool == true)
        }
    }

    @Test(arguments: [
        [""], ["0123456"], ["0123456789abcdef0"], ["0123456789AB"], ["../0123456789"], ["/tmp/receipt"],
        ["~/Downloads/taxes.pdf"], ["0123456\u{202E}9ab"], ["０１２３４５６７"], ["list"], [id, id], [id, "--origin", "app"],
        ["--path", "/tmp"],
    ])
    func invalidArgumentsAreUsageWithoutConnecting(_ arguments: [String]) async throws {
        let (outcome, client) = await run(["clean", "receipt"] + arguments + ["--json"])
        #expect(outcome.exitCode == WholeCLI.usageExitCode && outcome.stderr.isEmpty)
        let error = try #require(jsonObject(outcome.stdout)?["error"] as? [String: Any])
        #expect(error["code"] as? String == "usage")
        #expect(client.connects.withLock { $0 } == 0)
    }

    @Test(arguments: [[], [id]])
    func malformedReplyIsAnErrorNeverAnEmptyReceipt(_ arguments: [String]) async {
        let (outcome, _) = await run(["clean", "receipt"] + arguments, data: .object(["unexpected": .bool(true)]))
        #expect(outcome.exitCode == 1 && outcome.stdout.isEmpty)
        #expect(outcome.stderr.hasPrefix("Error: Couldn't read the app's clean receipt"))
    }

    // MARK: - Human output

    @Test func showKeepsEveryFigureApart() async throws {
        let text = await show(try Self.receipt(omitted: 2))
        expect(
            text,
            [
                "Apply, live, from the CLI", "run-1", "plan-1", "2026-12-15T10:01:00Z",
                TextRow.row("Deleted", "3.0 GB estimated (1 item)"),
                TextRow.row("Moved to Trash", "2.0 GB estimated (1 item); at the time, not freed"),
                TextRow.row("Potential", "1.0 GB estimated; not removed, not freed"),
                TextRow.row("Free-space change", "-5.0 MB; measured, includes other activity"),
                "[deleted] 3.0 GB  /Users/me/Library/Caches/one  [p-1]", "not possible (permanently deleted)",
                "[moved to Trash] 2.0 GB  Old Downloads item  [p-2]", "available when checked 2026-12-15T10:00:40Z",
                "[skipped] unknown size  /Users/me/Library/Caches/two  [p-3]", "Reason: app running\n",
                "Recovered after an interruption", "2 items left out",
            ])
        // No figure is a sum of others, and nothing but a disclaimer says freed.
        for sum in ["4.0 GB", "5.0 GB", "6.0 GB"] { #expect(!text.contains(sum)) }
        #expect(!text.replacingOccurrences(of: "not freed", with: "").lowercased().contains("freed"))
        #expect(!text.lowercased().contains("reclaimed"))
    }

    @Test func unknownValuesAreNeverZero() async throws {
        let text = await show(
            try Self.receipt(
                Self.summary(
                    counts: #"{"deleted":1,"skipped":2}"#, deleted: 0, trashed: 0, potential: 0, unknown: 3,
                    free: "null", ended: "null")))
        expect(
            text,
            [
                TextRow.row("Deleted", "unknown size (1 item)"), TextRow.row("Moved to Trash", "0 B (0 items)"),
                TextRow.row("Potential", "unknown size"), TextRow.row("Unknown size", "3 items; in none of these"),
                TextRow.row("Free-space change", "unknown"), TextRow.row("Ended", "Not finished"),
            ])
    }

    @Test func dryRunAndUndoSayWhatTheyDid() async throws {
        let dry = await show(
            try Self.receipt(
                Self.summary(
                    counts: #"{"wouldDelete":1}"#, deleted: 0, trashed: 0, free: "null", dryRun: true), items: "[]"))
        expect(
            dry,
            [
                "dry run (nothing was removed)", TextRow.row("Deleted", "0 B (0 items)"),
                TextRow.row("Free-space change", "not measured"), "would delete 1", "No items in this run.",
            ])
        let undo = await show(
            try Self.receipt(
                Self.summary(
                    counts: #"{"restored":1}"#, deleted: 0, trashed: 0, restored: 7, potential: 0, kind: "undo",
                    extra: #""undoes":"ba9876543210","#), items: "[]"))
        expect(
            undo,
            ["Undo, live", TextRow.row("Undoes receipt", "ba9876543210"), TextRow.row("Put back", "7 B estimated")])
        #expect(!undo.contains("Deleted") && !undo.contains("Potential"))
    }

    @Test func listShowsOmittedAndUnreadable() async throws {
        let (outcome, _) = await run(
            ["clean", "receipt"], data: try Self.list([Self.summary()], omitted: 2, corrupt: #"["ffffffffffff"]"#))
        #expect(outcome.exitCode == 0)
        expect(
            outcome.stdout,
            [
                "Cleanup receipts (1):", Self.id, "Deleted: 3.0 GB estimated", "Moved to Trash: 2.0 GB estimated",
                "Restorable: 1 item when last checked", "2 older receipts left out.", "couldn't read ffffffffffff.",
            ])
        let (empty, _) = await run(["clean", "receipt"], data: try Self.list([]))
        #expect(empty.stdout == "No cleanup receipts.\n")
        let (corrupt, _) = await run(["clean", "receipt"], data: try Self.list([], corrupt: #"["ffffffffffff"]"#))
        expect(corrupt.stdout, ["No cleanup receipts to show.", "couldn't read ffffffffffff."])
    }

    @Test func aLabelWinsOverAPathThatShouldNotBeThere() async throws {
        let text = await show(
            try Self.receipt(
                items: """
                    [{"id":"p-1","rule":"old-downloads","label":"Old Downloads item","path":"/Users/me/Downloads/taxes",
                    "location":"/Users/me/Downloads/taxes 2","kind":"file","disposal":"trash","outcome":"conflict",
                    "reason":"restoredBeside","estimatedBytes":1}]
                    """))
        #expect(text.contains("Old Downloads item") && !text.contains("taxes"))
    }

    @Test func hostileAndUnrecognizedTextIsSafe() async throws {
        let hostile = #"x\u001b[2J‮\n y"#
        let text = await show(
            try Self.receipt(
                Self.summary(
                    counts: #"{"\#(hostile)":1}"#, kind: "later", extra: #""sessionID":"\#(hostile)","#),
                items: """
                    [{"id":"\(hostile)","rule":"\(hostile)","path":"/\(hostile)","location":"/\(hostile)",
                    "kind":"later","disposal":"later","outcome":"later","reason":"later","estimatedBytes":1,
                    "restore":{"status":"later","checkedAt":"2026-12-15T10:00:30Z"}}]
                    """))
        expect(
            text,
            [#"/x\u{1B}[2J\u{202E}\u{A}\u{2028}y"#, "Unrecognized run", "unrecognized outcome", "unrecognized state"])
        let (list, _) = await run(["clean", "receipt"], data: try Self.list([], corrupt: #"["\#(hostile)"]"#))
        for text in [text, list.stdout] {
            for raw in ["\u{1B}", "\u{202E}", "\u{2028}"] { #expect(!text.contains(raw)) }
        }
    }

    // MARK: - `clean safe` and `clean apply`

    @Test(arguments: ["safe", "apply"])
    func runReportShowsItsReceipt(_ command: String) async throws {
        guard case .object(let sample) = CleanRunCommandTests.sampleDryRun else { return }
        func report(_ extra: [String: JSONValue]) async -> String {
            let (outcome, _) = await run(
                ["clean", command, "plan-1"], data: .object(sample.merging(extra) { $1 }))
            #expect(outcome.exitCode == 0)
            return outcome.stdout
        }
        #expect(await !report([:]).lowercased().contains("receipt"))
        #expect(await !report(["receiptError": .null]).lowercased().contains("receipt"))
        let id = TextRow.row("Receipt", Self.id)
        let shown = await report(["receiptID": .string(Self.id)])
        #expect(shown.contains(id) && !shown.contains("Warning"))
        let missing = await report(["receiptError": .string("disk\u{1B} full")])
        #expect(missing.contains(#"The receipt is missing: disk\u{1B} full"#))
        let partial = await report([
            "receiptID": .string(Self.id),
            "receiptError": .object(["code": .string("x"), "message": .string("Receipt storage is busy.")]),
        ])
        #expect(
            partial.contains(id)
                && partial.contains("Receipt error during cleanup or recovery: Receipt storage is busy."))
        #expect(await report(["receiptError": .bool(true)]).contains("The receipt is missing: Unknown reason."))

        let (json, _) = await run(
            ["clean", command, "plan-1", "--json"],
            data: .object(sample.merging(["receiptID": .string(Self.id)]) { $1 }))
        #expect((jsonObject(json.stdout)?["data"] as? [String: Any])?["receiptID"] as? String == Self.id)
    }

    /// Whatever form `receiptError` takes, the report of the run survives and the JSON is the reply's own.
    @Test(
        arguments: [
            .string("clean-receipt-storage-unavailable"), .object(["message": .string("Busy.")]), .bool(true), .int(5),
            .array([]),
        ] as [JSONValue])
    func anyReceiptErrorKeepsTheRunReport(_ error: JSONValue) async throws {
        guard case .object(let sample) = CleanRunCommandTests.sampleLiveSuccess else { return }
        let data = JSONValue.object(sample.merging(["receiptError": error]) { $1 })
        let (text, _) = await run(["clean", "apply", "plan-1"], data: data)
        #expect(text.exitCode == 0 && text.stdout.contains("The receipt is missing: "))
        expect(text.stdout, ["run-live-002", "Deleted", "Items (3):"])
        let (json, _) = await run(["clean", "apply", "plan-1", "--json"], data: data)
        #expect(json.exitCode == 0)
        guard case .object(let envelope) = try Self.json(json.stdout) else { throw POSIXError(.EINVAL) }
        #expect(envelope["data"] == data)
    }

    @Test func aLiveRunWithoutAReceiptFailsAndSaysWhy() async throws {
        guard case .object(var sample) = CleanRunCommandTests.sampleLiveNoneRemoved,
            case .array(let items)? = sample["items"], case .object(var item)? = items.first
        else { throw POSIXError(.EINVAL) }
        item["reason"] = .string("receiptUnavailable")
        sample["items"] = .array([.object(item)])
        sample["stopped"] = .string("receiptUnavailable")
        sample["logFailed"] = .bool(false)
        sample["receiptError"] = .string("clean-receipt-not-found")
        let (text, _) = await run(["clean", "safe", "plan-1"], data: .object(sample))
        #expect(text.exitCode == 1 && !text.stdout.lowercased().contains("operations log"))
        expect(
            text.stdout,
            [
                TextRow.row("Stopped", "cleanup receipt unavailable"), "Reason: cleanup receipt unavailable",
                "The receipt is missing: clean-receipt-not-found", "No items were removed.",
            ])
        let (json, _) = await run(["clean", "safe", "plan-1", "--json"], data: .object(sample))
        #expect(json.exitCode == 1)

        sample["receiptID"] = .string("0123456789ab")
        let (blocked, _) = await run(["clean", "safe", "plan-1"], data: .object(sample))
        #expect(blocked.exitCode == 1 && blocked.stdout.contains("0123456789ab"))
        #expect(blocked.stdout.contains("Receipt error during cleanup or recovery: clean-receipt-not-found"))
        #expect(!blocked.stdout.contains("The receipt is incomplete"))
    }

    @Test(arguments: [
        (["clean", "receipt"], ["trashedBytes", "potentialBytes", "freeSpaceChange", "corruptIDs", "EXAMPLES"]),
        (["clean", "safe"], ["data.receiptID", "data.receiptError"]),
        (["clean", "apply"], ["data.receiptID", "data.receiptError"]),
    ])
    func helpDocumentsFieldsAndNeverConnects(_ arguments: [String], _ required: [String]) async {
        let (outcome, client) = await run(arguments + ["--help", "--json"])
        #expect(outcome.exitCode == 0 && outcome.stderr.isEmpty)
        expect(outcome.stdout, required)
        #expect(client.connects.withLock { $0 } == 0)
    }
}
