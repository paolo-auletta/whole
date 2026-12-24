import Foundation
import Synchronization
import Testing
import WholeKit
import WholeTestSupport

@testable import WholeCLICore

/// Client that fails every request with a fixed `IPCRequestFailure`.
private final class FailingRunClient: IPCConnecting, IPCSession {
    let requests = Mutex<[String]>([])
    let failure: IPCRequestFailure
    var helloAck: Frame.HelloAck { .init(protocolVersion: 1, appVersion: Whole.version, flavor: "debug") }

    init(failure: IPCRequestFailure) {
        self.failure = failure
    }

    func connect(until deadline: ContinuousClock.Instant) async -> Result<any IPCSession, IPCConnectFailure> {
        .success(self)
    }

    func request(
        _ method: String, params: JSONValue, until deadline: ContinuousClock.Instant,
        onProgress: (@Sendable (JSONValue) -> Void)?
    ) async -> Result<JSONValue, IPCRequestFailure> {
        requests.withLock { $0.append(method) }
        return .failure(failure)
    }
}

#if DEBUG
    /// Mock IPC transport backed by real `CleanPlans` and `CleanEngine` from `CleanPlanFixture`.
    private final class CleanEngineMockClient: IPCConnecting, IPCSession {
        let plans: CleanPlans
        let engine: CleanEngine
        let requests = Mutex<[String]>([])
        var helloAck: Frame.HelloAck { .init(protocolVersion: 1, appVersion: Whole.version, flavor: "debug") }

        init(plans: CleanPlans, engine: CleanEngine) {
            self.plans = plans
            self.engine = engine
        }

        func connect(until deadline: ContinuousClock.Instant) async -> Result<any IPCSession, IPCConnectFailure> {
            .success(self)
        }

        func request(
            _ method: String, params: JSONValue, until deadline: ContinuousClock.Instant,
            onProgress: (@Sendable (JSONValue) -> Void)?
        ) async -> Result<JSONValue, IPCRequestFailure> {
            requests.withLock { $0.append(method) }
            do {
                switch method {
                case CleanRunIPC.safeMethod, CleanRunIPC.applyMethod:
                    guard case .object(let map) = params, case .string(let planID) = map["planId"] else {
                        return .failure(.app(WholeError(.usage, "Invalid planId.")))
                    }
                    let only: Set<String>? =
                        if case .array(let items) = map["only"] {
                            Set(items.compactMap { if case .string(let s) = $0 { s } else { nil } })
                        } else {
                            nil
                        }
                    let exclude: Set<String> =
                        if case .array(let items) = map["exclude"] {
                            Set(items.compactMap { if case .string(let s) = $0 { s } else { nil } })
                        } else {
                            []
                        }
                    let command: CleanRunCommand = method == CleanRunIPC.safeMethod ? .safe : .apply
                    let result = try await engine.run(
                        .init(planID: planID, command: command, only: only, exclude: exclude),
                        of: plans, origin: .cli
                    ) { progress in
                        if let encoded = try? WholeJSON.value(of: progress) {
                            onProgress?(encoded)
                        }
                    }
                    return .success(try WholeJSON.value(of: result))

                default:
                    return .failure(.app(WholeError(.unsupportedMethod, "Unsupported method \(method).")))
                }
            } catch let error as WholeError {
                return .failure(.app(error))
            } catch {
                return .failure(.app(WholeError(.internal, "Unexpected error.")))
            }
        }
    }
#endif

@Suite struct CleanRunCommandTests {
    // MARK: - Sample wire payloads matching actual WholeKit CleanRunResult JSON

    private static func amountJSON(bytes: Int64 = 0, items: Int64 = 0, unknownSizeItems: Int64 = 0) -> JSONValue {
        .object([
            "bytes": .int(bytes),
            "items": .int(items),
            "unknownSizeItems": .int(unknownSizeItems),
        ])
    }

    static let sampleDryRun: JSONValue = .object([
        "runID": .string("run-dry-001"),
        "planID": .string("a1b2c3d4-e5f6-4789-abcd-ef0123456789"),
        "command": .string("safe"),
        "origin": .string("cli"),
        "dryRun": .bool(true),
        "closedGates": .array([.string("safeDeletion")]),
        "items": .array([
            .object([
                "id": .string("a1b2c3d4-1"),
                "rule": .string("chrome-cache"),
                "label": .string("Google Chrome cache"),
                "tier": .string("safe"),
                "disposal": .string("delete"),
                "outcome": .string("wouldDelete"),
                "estimatedBytes": .int(1_200_000_000),
            ]),
            .object([
                "id": .string("a1b2c3d4-2"),
                "rule": .string("safari-cache"),
                "label": .string("Safari cache"),
                "tier": .string("safe"),
                "disposal": .string("delete"),
                "outcome": .string("skipped"),
                "reason": .string("appRunning"),
                "reasonApp": .string("Safari"),
                "estimatedBytes": .int(200_000_000),
            ]),
        ]),
        "totals": .object([
            "deleted": amountJSON(),
            "trashed": amountJSON(),
            "wouldDelete": amountJSON(bytes: 1_200_000_000, items: 1),
            "wouldTrash": amountJSON(),
            "skipped": amountJSON(bytes: 200_000_000, items: 1),
            "failed": amountJSON(),
            "conflict": amountJSON(),
        ]),
        "freeSpaceChange": .null,
        "logFailed": .bool(false),
        "futureField": .bool(true),
    ])

    static let sampleLiveSuccess: JSONValue = .object([
        "runID": .string("run-live-002"),
        "planID": .string("a1b2c3d4-e5f6-4789-abcd-ef0123456789"),
        "command": .string("apply"),
        "origin": .string("cli"),
        "dryRun": .bool(false),
        "closedGates": .array([]),
        "items": .array([
            .object([
                "id": .string("a1b2c3d4-1"),
                "rule": .string("chrome-cache"),
                "label": .string("Google Chrome cache"),
                "tier": .string("safe"),
                "disposal": .string("delete"),
                "outcome": .string("deleted"),
                "estimatedBytes": .int(500_000_000),
            ]),
            .object([
                "id": .string("a1b2c3d4-2"),
                "rule": .string("old-downloads"),
                "label": .string("Old Downloads item"),
                "tier": .string("review"),
                "disposal": .string("trash"),
                "outcome": .string("trashed"),
                "estimatedBytes": .null,
            ]),
            .object([
                "id": .string("a1b2c3d4-3"),
                "rule": .string("xcode-cache"),
                "label": .string("Xcode cache"),
                "tier": .string("safe"),
                "disposal": .string("delete"),
                "outcome": .string("failed"),
                "reason": .string("systemError"),
                "estimatedBytes": .int(100_000_000),
            ]),
        ]),
        "totals": .object([
            "deleted": amountJSON(bytes: 500_000_000, items: 1),
            "trashed": amountJSON(bytes: 0, items: 1, unknownSizeItems: 1),
            "wouldDelete": amountJSON(),
            "wouldTrash": amountJSON(),
            "skipped": amountJSON(),
            "failed": amountJSON(bytes: 100_000_000, items: 1),
            "conflict": amountJSON(),
        ]),
        "freeSpaceChange": .int(480_000_000),
        "logFailed": .bool(false),
        "recovery": .object([
            "runID": .string("run-rec-001"),
            "restored": .int(2),
            "conflicts": .int(1),
        ]),
    ])

    static let sampleLiveNoneRemoved: JSONValue = .object([
        "runID": .string("run-live-003"),
        "planID": .string("a1b2c3d4-e5f6-4789-abcd-ef0123456789"),
        "command": .string("safe"),
        "origin": .string("cli"),
        "dryRun": .bool(false),
        "closedGates": .array([]),
        "stopped": .string("recoveryBusy"),
        "items": .array([
            .object([
                "id": .string("a1b2c3d4-1"),
                "rule": .string("chrome-cache"),
                "label": .string("Google Chrome cache"),
                "tier": .string("safe"),
                "disposal": .string("delete"),
                "outcome": .string("skipped"),
                "reason": .string("recoveryBusy"),
                "estimatedBytes": .int(500_000_000),
            ])
        ]),
        "totals": .object([
            "deleted": amountJSON(),
            "trashed": amountJSON(),
            "wouldDelete": amountJSON(),
            "wouldTrash": amountJSON(),
            "skipped": amountJSON(bytes: 500_000_000, items: 1),
            "failed": amountJSON(),
            "conflict": amountJSON(),
        ]),
        "freeSpaceChange": .null,
        "logFailed": .bool(true),
        "futureField": .string("kept"),
    ])

    static let sampleLiveEmpty: JSONValue = .object([
        "runID": .string("run-live-empty"),
        "planID": .string("a1b2c3d4-e5f6-4789-abcd-ef0123456789"),
        "command": .string("safe"),
        "origin": .string("cli"),
        "dryRun": .bool(false),
        "closedGates": .array([]),
        "items": .array([]),
        "totals": .object([
            "deleted": amountJSON(),
            "trashed": amountJSON(),
            "wouldDelete": amountJSON(),
            "wouldTrash": amountJSON(),
            "skipped": amountJSON(),
            "failed": amountJSON(),
            "conflict": amountJSON(),
        ]),
        "freeSpaceChange": .null,
        "logFailed": .bool(false),
    ])

    // MARK: - Helpers

    private func run(
        _ arguments: [String], data: JSONValue = Self.sampleDryRun, progress: [JSONValue] = [],
        statusLine: (@Sendable (String) -> Void)? = nil
    ) async -> (CLIOutcome, FakeClient) {
        let client = FakeClient(data: data, progress: progress)
        let context = CLIContext(
            bundleIdentifier: Flavor.debug.cliBundleIdentifier, supportDirectory: "/nonexistent",
            launcher: FakeLauncher(), makeClient: { _, _ in client }, timing: fastTiming(), statusLine: statusLine)
        return (await WholeCLI.run(arguments: arguments, context: context), client)
    }

    private func runFailing(_ arguments: [String], failure: IPCRequestFailure) async -> (CLIOutcome, FailingRunClient) {
        let client = FailingRunClient(failure: failure)
        let context = CLIContext(
            bundleIdentifier: Flavor.debug.cliBundleIdentifier, supportDirectory: "/nonexistent",
            launcher: FakeLauncher(), makeClient: { _, _ in client }, timing: fastTiming())
        return (await WholeCLI.run(arguments: arguments, context: context), client)
    }

    // MARK: - Routing, params, JSON envelope, bounded timeout

    @Test(arguments: [
        ("safe", "clean.safe"),
        ("apply", "clean.apply"),
    ])
    func routesCommandWithBoundedTimeoutAndPreservesFutureFields(_ subcommand: String, _ method: String) async throws {
        let before = ContinuousClock.now
        let (outcome, client) = await run(["clean", subcommand, "plan-1", "--json"])
        #expect(outcome.exitCode == 0 && outcome.stderr.isEmpty)
        #expect(client.requests.withLock { $0 } == [method])
        #expect(client.sent.withLock { $0.first?.params } == .object(["planId": .string("plan-1")]))
        let deadline = try #require(client.sent.withLock { $0.first?.deadline })
        let limit = before.duration(to: deadline)
        #expect(limit >= .seconds(295) && limit <= .seconds(305))

        let envelope = try #require(jsonObject(outcome.stdout))
        #expect(envelope["schema"] as? String == "whole/v1" && envelope["ok"] as? Bool == true)
        #expect((envelope["data"] as? [String: Any])?["futureField"] as? Bool == true)
    }

    @Test func jsonFlagWorksBeforeSubcommand() async {
        let (outcome, client) = await run(["--json", "clean", "safe", "plan-1"])
        #expect(outcome.exitCode == 0 && outcome.stderr.isEmpty)
        #expect(client.requests.withLock { $0 } == ["clean.safe"])
    }

    @Test func onlyAndExcludeSupportCommaSeparatedRepeatableAndDeduplicate() async {
        let (outcome, client) = await run([
            "clean", "apply", "plan-1",
            "--only", "p1-1,p1-2",
            "--only", "p1-2,p1-3",
            "--exclude", "p1-4",
            "--exclude", "p1-5,p1-4",
            "--json",
        ])
        #expect(outcome.exitCode == 0 && outcome.stderr.isEmpty)
        #expect(client.requests.withLock { $0 } == ["clean.apply"])
        #expect(
            client.sent.withLock { $0.first?.params }
                == .object([
                    "planId": .string("plan-1"),
                    "only": .array([.string("p1-1"), .string("p1-2"), .string("p1-3")]),
                    "exclude": .array([.string("p1-4"), .string("p1-5")]),
                ]))
    }

    // MARK: - Exit status (CleanRunResult.succeeded)

    @Test func exitStatusFollowsCleanRunResultSucceeded() async throws {
        // Dry run -> exit 0
        let (dryHuman, _) = await run(["clean", "safe", "plan-1"], data: Self.sampleDryRun)
        #expect(dryHuman.exitCode == 0 && dryHuman.stderr.isEmpty)

        // Live run with empty items -> exit 0
        let (emptyHuman, _) = await run(["clean", "safe", "plan-1"], data: Self.sampleLiveEmpty)
        #expect(emptyHuman.exitCode == 0 && emptyHuman.stderr.isEmpty)
        #expect(emptyHuman.stdout.contains("No items selected to clean."))

        // Live run with >=1 removed -> exit 0
        let (liveOK, _) = await run(["clean", "apply", "plan-1"], data: Self.sampleLiveSuccess)
        #expect(liveOK.exitCode == 0 && liveOK.stderr.isEmpty)

        // Live run with items and 0 removed -> exit 1 in both human and JSON, still returning result data
        let (liveFailHuman, _) = await run(["clean", "safe", "plan-1"], data: Self.sampleLiveNoneRemoved)
        #expect(liveFailHuman.exitCode == 1 && liveFailHuman.stderr.isEmpty)
        #expect(liveFailHuman.stdout.contains("No items were removed."))
        #expect(liveFailHuman.stdout.contains("Stopped            recovery busy in another run"))

        let (liveFailJSON, _) = await run(["clean", "safe", "plan-1", "--json"], data: Self.sampleLiveNoneRemoved)
        #expect(liveFailJSON.exitCode == 1 && liveFailJSON.stderr.isEmpty)
        let envelope = try #require(jsonObject(liveFailJSON.stdout))
        #expect(envelope["ok"] as? Bool == true)
        let data = try #require(envelope["data"] as? [String: Any])
        #expect(data["runID"] as? String == "run-live-003")
        #expect(data["futureField"] as? String == "kept")
    }

    // MARK: - Progress frames

    @Test func humanRunStreamsProgressAndClearsStatusLine() async {
        let lines = Mutex<[String]>([])
        let frames: [JSONValue] = [
            .object([
                "done": .int(0), "total": .int(3), "estimatedDeletedBytes": .int(0), "estimatedTrashedBytes": .int(0),
            ]),
            .object([
                "done": .int(1), "total": .int(3), "estimatedDeletedBytes": .int(500_000_000),
                "estimatedTrashedBytes": .int(0),
            ]),
            .object([
                "done": .int(2), "total": .int(3), "estimatedDeletedBytes": .int(500_000_000),
                "estimatedTrashedBytes": .int(250_000_000),
            ]),
            .object([
                "done": .int(1), "total": .int(0), "estimatedDeletedBytes": .int(0), "estimatedTrashedBytes": .int(0),
            ]),
            .object([
                "done": .int(0), "total": .int(0), "estimatedDeletedBytes": .int(0), "estimatedTrashedBytes": .int(0),
            ]),
            .object(["malformed": .bool(true)]),
        ]
        let (outcome, _) = await run(
            ["clean", "safe", "plan-1"], progress: frames,
            statusLine: { line in lines.withLock { $0.append(line) } })
        #expect(outcome.exitCode == 0 && outcome.stderr.isEmpty)
        #expect(
            lines.withLock { $0 } == [
                "Cleaning… 0/3 items",
                "Cleaning… 1/3 items  (500.0 MB deleted)",
                "Cleaning… 2/3 items  (500.0 MB deleted, 250.0 MB trashed)",
                "Cleaning… 1 item",
                "Cleaning…",
                "",
            ])
    }

    @Test func jsonRunNeverWritesProgress() async {
        let lines = Mutex<[String]>([])
        let frames: [JSONValue] = [
            .object([
                "done": .int(0), "total": .int(2), "estimatedDeletedBytes": .int(0), "estimatedTrashedBytes": .int(0),
            ])
        ]
        let (outcome, _) = await run(
            ["clean", "safe", "plan-1", "--json"], progress: frames,
            statusLine: { line in lines.withLock { $0.append(line) } })
        #expect(outcome.exitCode == 0 && outcome.stderr.isEmpty)
        #expect(lines.withLock { $0 }.isEmpty)
    }

    // MARK: - Human rendering: dry run clarity, live run, recovery, logFailed, unknown enums

    @Test func dryRunWordingIsClearAndNeverClaimsDeletion() async {
        let (outcome, _) = await run(["clean", "safe", "plan-1"], data: Self.sampleDryRun)
        #expect(outcome.exitCode == 0 && outcome.stderr.isEmpty)
        let text = outcome.stdout
        for expected in [
            "Run                run-dry-001",
            "Plan               a1b2c3d4-e5f6-4789-abcd-ef0123456789",
            "Command            Safe",
            "Mode               Dry run (nothing was deleted or moved to Trash)",
            "Closed gates       Safe deletion disabled",
            "Would delete       1.2 GB (1 item)",
            "Skipped            200.0 MB (1 item)",
            "[would delete] 1.2 GB  Google Chrome cache  [a1b2c3d4-1]",
            "Rule: chrome-cache · Safe · delete",
            "[skipped] 200.0 MB  Safari cache  [a1b2c3d4-2]",
            "Reason: app running (Safari)",
        ] {
            #expect(text.contains(expected), "Missing: \(expected)\nActual:\n\(text)")
        }
        #expect(!text.contains("[deleted]"))
        #expect(!text.contains("Free-space change"))
        #expect(!text.contains("No items were removed."))
    }

    @Test func liveRunRendersSeparateTotalsRecoveryAndUnknownSizes() async {
        let (outcome, _) = await run(["clean", "apply", "plan-1"], data: Self.sampleLiveSuccess)
        #expect(outcome.exitCode == 0 && outcome.stderr.isEmpty)
        let text = outcome.stdout
        for expected in [
            "Command            Apply",
            "Mode               Live",
            "Recovery           Restored 2 items, 1 conflict (see whole clean log) [run run-rec-001]",
            "Deleted            500.0 MB estimated (1 item)",
            "Trashed            0 B (+1 unknown size) (1 item)",
            "Free-space change  +480.0 MB",
            "Failed             100.0 MB (1 item)",
            "[deleted] 500.0 MB  Google Chrome cache  [a1b2c3d4-1]",
            "[trashed] unknown  Old Downloads item  [a1b2c3d4-2]",
            "Rule: old-downloads · Review · Trash",
            "[failed] 100.0 MB  Xcode cache  [a1b2c3d4-3]",
            "Reason: system error (see whole clean log)",
        ] {
            #expect(text.contains(expected), "Missing: \(expected)\nActual:\n\(text)")
        }
    }

    @Test func hostileWireStringsAreEscapedAndUnknownValuesStaySafe() throws {
        let hostile: JSONValue = .object([
            "runID": .string("run-\u{1B}[31m\nfake"),
            "planID": .string("plan-\u{202E}bidi\\slash"),
            "command": .string("safe"),
            "origin": .string("cli"),
            "dryRun": .bool(true),
            "closedGates": .array([.string("futureGate")]),
            "stopped": .string("futureStop"),
            "items": .array([
                .object([
                    "id": .string("id-\u{2066}x"),
                    "rule": .string("rule\r\nforged"),
                    "label": .string("Label\u{2028}\u{2029}\u{1B}[2J"),
                    "tier": .string("futureTier"),
                    "disposal": .string("futureDisposal"),
                    "outcome": .string("futureOutcome"),
                    "reason": .string("appRunning"),
                    "reasonApp": .string("Evil\u{1B}App"),
                    "estimatedBytes": .int(100),
                ])
            ]),
            "totals": .object([
                "deleted": Self.amountJSON(),
                "trashed": Self.amountJSON(),
                "wouldDelete": Self.amountJSON(),
                "wouldTrash": Self.amountJSON(),
                "skipped": Self.amountJSON(),
                "failed": Self.amountJSON(),
                "conflict": Self.amountJSON(),
            ]),
            "freeSpaceChange": .null,
            "logFailed": .bool(true),
            "recovery": .object([
                "runID": .string("rec\u{1B}id"),
                "restored": .int(1),
                "conflicts": .int(0),
            ]),
        ])
        let decoded = try WholeJSON.decode(CleanRunResult.self, from: hostile)
        let text = CleanRunText.render(decoded)
        for forbidden in ["\u{1B}", "\u{202E}", "\u{2066}", "\u{2028}", "\u{2029}", "\r"] {
            #expect(!text.contains(forbidden))
        }
        #expect(text.contains("run-\\u{1B}[31m\\u{A}fake"))
        #expect(text.contains("plan-\\u{202E}bidi\\\\slash"))
        #expect(text.contains("Closed gates       unrecognized gate"))
        #expect(text.contains("Stopped            unrecognized reason (update whole)"))
        #expect(text.contains("[run rec\\u{1B}id]"))
        #expect(text.contains("Warning            Operations log write failed"))
        #expect(text.contains("[unknown] 100 B  Label\\u{2028}\\u{2029}\\u{1B}[2J  [id-\\u{2066}x]"))
        #expect(text.contains("Rule: rule\\u{D}\\u{A}forged · Unrecognized tier · unrecognized disposal"))
        #expect(text.contains("Reason: app running (Evil\\u{1B}App)"))
    }

    // MARK: - Invalid arguments (exit 64, never connects)

    @Test(arguments: [
        ["clean", "safe", "--json"],
        ["clean", "apply", "--json"],
        ["clean", "safe", "", "--json"],
        ["clean", "safe", "/tmp/example", "--json"],
        ["clean", "apply", "~/Downloads", "--json"],
        ["clean", "apply", "..", "--json"],
        ["clean", "safe", "plan-1", "--only", ".", "--json"],
        ["clean", "safe", "bad\nid", "--json"],
        ["clean", "safe", String(repeating: "a", count: 257), "--json"],
        ["clean", "safe", "plan-1", "extra", "--json"],
        ["clean", "apply", "plan-1", "--approval", "req-1", "--json"],
        ["clean", "safe", "plan-1", "--approval", "req-1", "--json"],
        ["clean", "safe", "plan-1", "--only", "", "--json"],
        ["clean", "safe", "plan-1", "--only", "a,,b", "--json"],
        ["clean", "safe", "plan-1", "--only", ",a", "--json"],
        ["clean", "safe", "plan-1", "--only", "a,", "--json"],
        ["clean", "safe", "plan-1", "--only", "bad\nid", "--json"],
        ["clean", "safe", "plan-1", "--only", String(repeating: "x", count: 257), "--json"],
        ["clean", "safe", "plan-1", "--exclude", "", "--json"],
        ["clean", "apply", "plan-1", "--exclude", "a,,b", "--json"],
        ["clean", "safe", "plan-1", "--only", "/Users/me/Library/Caches/foo", "--json"],
        ["clean", "safe", "plan-1", "--only", "~/Library/Caches/foo", "--json"],
        ["clean", "apply", "plan-1", "--exclude", "dir/item", "--json"],
        ["clean", "apply", "plan-1", "--exclude", "dir\\item", "--json"],
    ])
    func invalidArgumentsAreUsageWithoutConnecting(_ arguments: [String]) async throws {
        let (outcome, client) = await run(arguments)
        #expect(outcome.exitCode == WholeCLI.usageExitCode && outcome.stderr.isEmpty)
        #expect(client.requests.withLock { $0 }.isEmpty)
        let envelope = try #require(jsonObject(outcome.stdout))
        #expect(envelope["ok"] as? Bool == false)
        #expect((envelope["error"] as? [String: Any])?["code"] as? String == "usage")
    }

    // MARK: - Refusal and malformed reply handling

    @Test(arguments: [
        ("clean-plan-not-found", "There's no plan with this id."),
        ("clean-plan-expired", "This plan has expired."),
        ("clean-plan-used", "This plan was already used."),
        ("clean-selection-invalid", "The selection names an item this plan doesn't select."),
        ("approval-required", "The selection has items that need approval."),
        ("unsupported-method", "The app does not support clean.apply."),
    ])
    func ipcRefusalsSurfaceInJSONAndHumanMode(_ code: String, _ message: String) async throws {
        let error = WholeError(WholeError.Code(rawValue: code), message, hint: "Make a new plan.")
        let (json, _) = await runFailing(["clean", "apply", "plan-1", "--json"], failure: .app(error))
        #expect(json.exitCode == 1 && json.stderr.isEmpty)
        let errObj = try #require(jsonObject(json.stdout)?["error"] as? [String: Any])
        #expect(errObj["code"] as? String == code && errObj["message"] as? String == message)

        let (human, _) = await runFailing(["clean", "apply", "plan-1"], failure: .app(error))
        #expect(human.exitCode == 1 && human.stdout.isEmpty)
        #expect(human.stderr.contains("Error: \(message)"))
    }

    @Test func malformedReplyFailsCleanlyInBothModes() async {
        let malformed: JSONValue = .object(["unexpected": .bool(true)])
        let (human, _) = await run(["clean", "safe", "plan-1"], data: malformed)
        #expect(human.exitCode == 1 && human.stderr.contains("Error: Couldn't read the app's clean run result."))

        let (json, _) = await run(["clean", "safe", "plan-1", "--json"], data: malformed)
        #expect(json.exitCode == 1 && json.stderr.isEmpty)
        #expect((jsonObject(json.stdout)?["error"] as? [String: Any])?["code"] as? String == "internal")
    }

    @Test func helpDocumentsFieldsAndDoesNotConnect() async {
        for (args, expected) in [
            (
                ["clean", "safe", "--help", "--json"],
                ["OUTPUT (--json)", "data.dryRun", "whole clean safe", "--only", "--exclude", "EXAMPLES"]
            ),
            (
                ["clean", "apply", "--help", "--json"],
                ["OUTPUT (--json)", "approval-required", "whole clean apply", "--only", "--exclude", "EXAMPLES"]
            ),
        ] {
            let (outcome, client) = await run(args)
            #expect(outcome.exitCode == 0 && outcome.stderr.isEmpty)
            #expect(client.requests.withLock { $0 }.isEmpty)
            for fragment in expected {
                #expect(outcome.stdout.contains(fragment), "Missing \(fragment) in \(args)")
            }
            #expect(!outcome.stdout.contains("--approval"))
        }
    }

    // MARK: - End-to-end with real CleanPlanFixture + CleanEngine

    #if DEBUG
        @Test func endToEndWithRealCleanPlanFixtureAndEngine() async throws {
            let suite = "whole.tests.clean-run-cli.\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }

            let plans = try CleanPlanFixture.make(summaries: .defaults(defaults))
            let engine = CleanPlanFixture.engine(for: plans)
            let mockClient = CleanEngineMockClient(plans: plans, engine: engine)
            let progressLines = Mutex<[String]>([])
            func runMock(_ arguments: [String], captureProgress: Bool = false) async -> CLIOutcome {
                let statusLine: (@Sendable (String) -> Void)? =
                    captureProgress ? { @Sendable line in progressLines.withLock { $0.append(line) } } : nil
                let context = CLIContext(
                    bundleIdentifier: Flavor.debug.cliBundleIdentifier, supportDirectory: "/nonexistent",
                    launcher: FakeLauncher(), makeClient: { _, _ in mockClient }, timing: fastTiming(),
                    statusLine: statusLine)
                return await WholeCLI.run(arguments: arguments, context: context)
            }

            let plan = try await plans.plan(.deep)
            let firstPath: String? = plan.items.compactMap { item in
                if case .file(let file) = item.target { file.path } else { nil }
            }.first

            // `apply` on a Deep plan with Review items is refused with approval-required and leaves plan usable.
            let refused = await runMock(["clean", "apply", plan.id, "--json"])
            #expect(refused.exitCode == 1 && refused.stderr.isEmpty)
            #expect((jsonObject(refused.stdout)?["error"] as? [String: Any])?["code"] as? String == "approval-required")

            // `safe` on the same Deep plan runs dry over Safe items only, streams progress, exits 0, has no paths.
            let safeHuman = await runMock(["clean", "safe", plan.id], captureProgress: true)
            #expect(safeHuman.exitCode == 0 && safeHuman.stderr.isEmpty)
            #expect(safeHuman.stdout.contains("Dry run (nothing was deleted or moved to Trash)"))
            #expect(safeHuman.stdout.contains("[would delete]"))
            if let firstPath { #expect(!safeHuman.stdout.contains(firstPath)) }
            #expect(!safeHuman.stdout.contains("/Library/Caches/"))
            let captured = progressLines.withLock { $0 }
            #expect(captured.first?.hasPrefix("Cleaning… 0/") == true)
            #expect(captured.last == "")

            // Reusing the same plan fails with clean-plan-used.
            let reused = await runMock(["clean", "safe", plan.id, "--json"])
            #expect(reused.exitCode == 1 && reused.stderr.isEmpty)
            #expect((jsonObject(reused.stdout)?["error"] as? [String: Any])?["code"] as? String == "clean-plan-used")

            // New Deep plan narrowed via --exclude to Safe items succeeds with `apply`.
            let plan2 = try await plans.plan(.deep)
            let reviewIDs: [String] = plan2.items.filter { $0.isExecutable && $0.tier == .review }.map(\.id)
            let narrowed = await runMock(
                ["clean", "apply", plan2.id, "--exclude", reviewIDs.joined(separator: ","), "--json"])
            #expect(narrowed.exitCode == 0 && narrowed.stderr.isEmpty)
            let data = try #require(jsonObject(narrowed.stdout)?["data"] as? [String: Any])
            #expect(data["command"] as? String == "apply")
            #expect(data["dryRun"] as? Bool == true)
            if let firstPath { #expect(!narrowed.stdout.contains(firstPath)) }
        }
    #endif
}
