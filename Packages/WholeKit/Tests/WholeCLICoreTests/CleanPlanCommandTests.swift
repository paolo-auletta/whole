import Foundation
import Synchronization
import Testing
import WholeKit
import WholeTestSupport

@testable import WholeCLICore

/// Client that fails every request with a fixed `IPCRequestFailure`.
private final class FailingClient: IPCConnecting, IPCSession {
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
    /// Mock IPC transport backed by an actual `CleanPlans` actor (for example from `CleanPlanFixture.make`).
    private final class CleanPlansMockClient: IPCConnecting, IPCSession {
        let plans: CleanPlans
        let requests = Mutex<[String]>([])
        var helloAck: Frame.HelloAck { .init(protocolVersion: 1, appVersion: Whole.version, flavor: "debug") }

        init(plans: CleanPlans) {
            self.plans = plans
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
                case CleanPlanIPC.planMethod:
                    guard case .object(let map) = params, case .string(let raw) = map["preset"],
                        let preset = CleanPreset(rawValue: raw)
                    else {
                        return .failure(.app(WholeError(.usage, "Invalid preset.")))
                    }
                    let plan = try await plans.plan(preset) { progress in
                        if let encoded = try? WholeJSON.value(of: progress) {
                            onProgress?(encoded)
                        }
                    }
                    return .success(try WholeJSON.value(of: plan))

                case CleanPlanIPC.showMethod:
                    guard case .object(let map) = params, case .string(let planId) = map["planId"] else {
                        return .failure(.app(WholeError(.usage, "Invalid planId.")))
                    }
                    let plan = try await plans.show(planId)
                    return .success(try WholeJSON.value(of: plan))

                case CleanPlanIPC.lastMethod:
                    guard case .object(let map) = params, case .string(let raw) = map["preset"],
                        let preset = CleanPreset(rawValue: raw)
                    else {
                        return .failure(.app(WholeError(.usage, "Invalid preset.")))
                    }
                    let summaryValue: JSONValue =
                        if let summary = plans.lastSummary(preset) {
                            try WholeJSON.value(of: summary)
                        } else {
                            .null
                        }
                    return .success(.object(["preset": .string(preset.rawValue), "summary": summaryValue]))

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

@Suite struct CleanPlanCommandTests {
    // MARK: - Sample wire payloads matching actual WholeKit CleanPlan / CleanPlanSummary JSON

    static let sampleBalancedPlan: JSONValue = .object([
        "id": .string("plan-0123456789abcdef"),
        "preset": .string("balanced"),
        "checkedAt": .string("2026-12-15T16:00:00Z"),
        "expiresAt": .string("2026-12-15T16:15:00Z"),
        "complete": .bool(true),
        "coverage": .array([
            .object([
                "rule": .string("chrome-cache"), "name": .string("Google Chrome cache"),
                "status": .string("complete"), "omittedCount": .null,
            ]),
            .object([
                "rule": .string("old-downloads"), "name": .string("Old downloads"),
                "status": .string("complete"), "omittedCount": .null,
            ]),
            .object([
                "rule": .string("unavailable-simulators"), "name": .string("Unavailable simulators"),
                "status": .string("complete"), "omittedCount": .null,
            ]),
        ]),
        "totals": .object([
            "eligible": .object([
                "safeBytes": .int(1_200_000_000),
                "reviewBytes": .int(450_000_000),
                "safeItems": .int(1),
                "reviewItems": .int(2),
                "unknownSizeItems": .int(1),
            ]),
            "selected": .object([
                "safeBytes": .int(1_200_000_000),
                "reviewBytes": .int(0),
                "estimatedDeletedBytes": .int(1_200_000_000),
                "estimatedTrashedBytes": .int(0),
                "items": .int(1),
                "unknownSizeItems": .int(0),
                "groups": .array([
                    .object([
                        "id": .string("browser-caches"), "name": .string("Browser caches"),
                        "symbol": .string("globe"), "tier": .string("safe"),
                        "bytes": .int(1_200_000_000), "items": .int(1), "unknownSizeItems": .int(0),
                    ])
                ]),
            ]),
            "blocked": .object([
                "bytes": .int(200_000_000),
                "items": .int(1),
                "unknownSizeItems": .int(0),
            ]),
            "reportOnly": .object([
                "bytes": .int(85_000_000),
                "items": .int(1),
                "unknownSizeItems": .int(0),
            ]),
        ]),
        "items": .array([
            .object([
                "id": .string("item-safe-1"),
                "target": .object([
                    "type": .string("file"),
                    "path": .string("/Users/me/Library/Caches/Google/Chrome/Default/Cache"),
                    "pathRedacted": .bool(false),
                    "device": .int(16_777_234),
                    "inode": .int(98_765_432),
                    "kind": .string("directory"),
                    "modifiedSeconds": .int(1_796_889_600),
                    "modifiedNanoseconds": .int(0),
                ]),
                "description": .string("Google Chrome cache (Default)"),
                "group": .object([
                    "id": .string("browser-caches"), "name": .string("Browser caches"), "symbol": .string("globe"),
                ]),
                "rule": .string("chrome-cache"),
                "source": .string("rule"),
                "tier": .string("safe"),
                "regenerates": .bool(true),
                "disposal": .string("delete"),
                "explanation": .object([
                    "why": .string("Browser web cache."),
                    "afterRemoval": .string("Chrome rebuilds it as you browse."),
                    "unknown": .string("Pages may load slightly slower once."),
                ]),
                "reclaimableBytes": .int(1_200_000_000),
                "apparentBytes": .int(1_250_000_000),
                "modifiedAt": .string("2026-12-10T08:00:00Z"),
                "selected": .bool(true),
                "authorization": .string("automatic"),
                "nested": .array([]),
            ]),
            .object([
                "id": .string("item-review-unticked"),
                "target": .object([
                    "type": .string("file"),
                    "path": .string("/Users/me/Downloads/OldArchive"),
                    "pathRedacted": .bool(true),
                    "device": .int(16_777_234),
                    "inode": .int(11_223_344),
                    "kind": .string("directory"),
                    "modifiedSeconds": .int(1_785_578_400),
                    "modifiedNanoseconds": .int(0),
                ]),
                "description": .string("Old Downloads item"),
                "group": .object([
                    "id": .string("downloads"), "name": .string("Old downloads"),
                    "symbol": .string("arrow.down.circle"),
                ]),
                "rule": .string("old-downloads"),
                "source": .string("rule"),
                "tier": .string("review"),
                "regenerates": .bool(false),
                "disposal": .string("trash"),
                "explanation": .object([
                    "why": .string("Untouched download older than 90 days."),
                    "afterRemoval": .string("Moved to Trash until you empty it."),
                    "unknown": .string("You may still need this file."),
                ]),
                "reclaimableBytes": .int(450_000_000),
                "apparentBytes": .int(450_000_000),
                "modifiedAt": .string("2026-08-01T10:00:00Z"),
                "selected": .bool(false),
                "authorization": .string("approval"),
                "reason": .string("notTicked"),
                "nested": .array([]),
            ]),
            .object([
                "id": .string("item-review-unknown-size"),
                "target": .object([
                    "type": .string("file"),
                    "path": .string("/Users/me/Downloads/UnknownSizeFile"),
                    "pathRedacted": .bool(false),
                    "device": .int(16_777_234),
                    "inode": .int(11_223_345),
                    "kind": .string("file"),
                    "modifiedSeconds": .int(1_785_578_400),
                    "modifiedNanoseconds": .int(0),
                ]),
                "description": .string("Old download with unknown size"),
                "group": .object([
                    "id": .string("downloads"), "name": .string("Old downloads"),
                    "symbol": .string("arrow.down.circle"),
                ]),
                "rule": .string("old-downloads"),
                "source": .string("rule"),
                "tier": .string("review"),
                "regenerates": .bool(false),
                "disposal": .string("trash"),
                "explanation": .object([
                    "why": .string("Untouched download older than 90 days."),
                    "afterRemoval": .string("Moved to Trash."),
                    "unknown": .string("Size could not be determined."),
                ]),
                "reclaimableBytes": .null,
                "apparentBytes": .null,
                "modifiedAt": .null,
                "selected": .bool(false),
                "authorization": .string("approval"),
                "reason": .string("notTicked"),
                "nested": .array([]),
            ]),
            .object([
                "id": .string("item-blocked-app"),
                "target": .object([
                    "type": .string("file"),
                    "path": .string("/Users/me/Library/Caches/com.apple.Safari"),
                    "pathRedacted": .bool(false),
                    "device": .int(16_777_234),
                    "inode": .int(22_334_455),
                    "kind": .string("directory"),
                    "modifiedSeconds": .int(1_796_889_600),
                    "modifiedNanoseconds": .int(0),
                ]),
                "description": .string("Safari cache"),
                "group": .object([
                    "id": .string("browser-caches"), "name": .string("Browser caches"), "symbol": .string("globe"),
                ]),
                "rule": .string("safari-cache"),
                "source": .string("rule"),
                "tier": .string("safe"),
                "regenerates": .bool(true),
                "disposal": .string("delete"),
                "explanation": .object([
                    "why": .string("Safari web cache."),
                    "afterRemoval": .string("Safari rebuilds it."),
                    "unknown": .string("Active tabs may reload."),
                ]),
                "reclaimableBytes": .int(200_000_000),
                "apparentBytes": .int(200_000_000),
                "modifiedAt": .null,
                "selected": .bool(false),
                "authorization": .string("none"),
                "reason": .string("appRunning"),
                "reasonApp": .string("Safari"),
                "nested": .array([]),
            ]),
            .object([
                "id": .string("item-info-sims"),
                "target": .object([
                    "type": .string("informational")
                ]),
                "description": .string("Unavailable simulators"),
                "group": .object([
                    "id": .string("simulators"), "name": .string("Simulators"), "symbol": .string("iphone"),
                ]),
                "rule": .string("unavailable-simulators"),
                "source": .string("rule"),
                "tier": .string("review"),
                "regenerates": .bool(false),
                "disposal": .string("reportOnly"),
                "explanation": .object([
                    "why": .string("Simulators for runtimes no longer installed."),
                    "afterRemoval": .string("The app data inside is lost."),
                    "unknown": .string("May contain app test data."),
                    "whyNotActing": .string("Whole does not run simctl to delete simulators."),
                ]),
                "reclaimableBytes": .int(85_000_000),
                "apparentBytes": .int(85_000_000),
                "modifiedAt": .null,
                "count": .int(2),
                "selected": .bool(false),
                "authorization": .string("none"),
                "reason": .string("reportOnly"),
                "nested": .array([]),
            ]),
        ]),
        "futureField": .bool(true),
    ])

    static let sampleLastSummary: JSONValue = .object([
        "preset": .string("balanced"),
        "summary": .object([
            "preset": .string("balanced"),
            "checkedAt": .string("2026-12-15T15:30:00Z"),
            "complete": .bool(false),
            "coverage": .array([
                .object([
                    "rule": .string("chrome-cache"), "name": .string("Google Chrome cache"),
                    "status": .string("complete"), "omittedCount": .null,
                ]),
                .object([
                    "rule": .string("old-downloads"), "name": .string("Old downloads"),
                    "status": .string("needsPermission"), "omittedCount": .null,
                ]),
                .object([
                    "rule": .string("xcode-derived-data"), "name": .string("Xcode DerivedData"),
                    "status": .string("incomplete"), "reason": .string("overBudget"),
                    "omittedCount": .int(14),
                ]),
                .object([
                    "rule": .string("homebrew-cache"), "name": .string(""),
                    "status": .string("incomplete"), "reason": .string("searchLimit"),
                    "omittedCount": .null,
                ]),
            ]),
            "totals": .object([
                "eligible": .object([
                    "safeBytes": .int(500_000_000), "reviewBytes": .int(100_000_000),
                    "safeItems": .int(3), "reviewItems": .int(1), "unknownSizeItems": .int(0),
                ]),
                "selected": .object([
                    "safeBytes": .int(500_000_000), "reviewBytes": .int(0),
                    "estimatedDeletedBytes": .int(500_000_000), "estimatedTrashedBytes": .int(0),
                    "items": .int(3), "unknownSizeItems": .int(0),
                    "groups": .array([
                        .object([
                            "id": .string("browser-caches"), "name": .string("Browser caches"),
                            "symbol": .string("globe"), "tier": .string("safe"),
                            "bytes": .int(500_000_000), "items": .int(3), "unknownSizeItems": .int(0),
                        ])
                    ]),
                ]),
                "blocked": .object(["bytes": .int(0), "items": .int(0), "unknownSizeItems": .int(0)]),
                "reportOnly": .object(["bytes": .int(20_000_000), "items": .int(1), "unknownSizeItems": .int(0)]),
            ]),
        ]),
        "futureField": .string("kept"),
    ])

    static let sampleLastEmpty: JSONValue = .object([
        "preset": .string("deep"),
        "summary": .null,
    ])

    // MARK: - Helpers

    private func run(
        _ arguments: [String], data: JSONValue = Self.sampleBalancedPlan, progress: [JSONValue] = [],
        statusLine: (@Sendable (String) -> Void)? = nil
    ) async -> (CLIOutcome, FakeClient) {
        let client = FakeClient(data: data, progress: progress)
        let context = CLIContext(
            bundleIdentifier: Flavor.debug.cliBundleIdentifier, supportDirectory: "/nonexistent",
            launcher: FakeLauncher(), makeClient: { _, _ in client }, timing: fastTiming(), statusLine: statusLine)
        return (await WholeCLI.run(arguments: arguments, context: context), client)
    }

    private func runFailing(_ arguments: [String], failure: IPCRequestFailure) async -> (CLIOutcome, FailingClient) {
        let client = FailingClient(failure: failure)
        let context = CLIContext(
            bundleIdentifier: Flavor.debug.cliBundleIdentifier, supportDirectory: "/nonexistent",
            launcher: FakeLauncher(), makeClient: { _, _ in client }, timing: fastTiming())
        return (await WholeCLI.run(arguments: arguments, context: context), client)
    }

    // MARK: - Routing, presets, --last, --json, deadlines

    @Test func planDefaultsToBalancedWithFiniteTimeout() async throws {
        let before = ContinuousClock.now
        let (outcome, client) = await run(["clean", "plan", "--json"])
        #expect(outcome.exitCode == 0 && outcome.stderr.isEmpty)
        #expect(client.requests.withLock { $0 } == ["clean.plan"])
        #expect(client.sent.withLock { $0.first?.params } == .object(["preset": .string("balanced")]))
        let deadline = try #require(client.sent.withLock { $0.first?.deadline })
        let limit = before.duration(to: deadline)
        #expect(limit >= .seconds(115) && limit <= .seconds(125))

        let envelope = try #require(jsonObject(outcome.stdout))
        #expect(envelope["schema"] as? String == "whole/v1" && envelope["ok"] as? Bool == true)
        #expect((envelope["data"] as? [String: Any])?["futureField"] as? Bool == true)
    }

    @Test(arguments: ["light", "balanced", "deep"])
    func planSendsRequestedPreset(_ preset: String) async throws {
        let (outcome, client) = await run(["--json", "clean", "plan", "--preset", preset])
        #expect(outcome.exitCode == 0 && outcome.stderr.isEmpty)
        #expect(client.requests.withLock { $0 } == ["clean.plan"])
        #expect(client.sent.withLock { $0.first?.params } == .object(["preset": .string(preset)]))
    }

    @Test func planLastUsesLastMethodAndNormalDeadline() async throws {
        let before = ContinuousClock.now
        let (outcome, client) = await run(["clean", "plan", "--last", "--json"], data: Self.sampleLastSummary)
        #expect(outcome.exitCode == 0 && outcome.stderr.isEmpty)
        #expect(client.requests.withLock { $0 } == ["clean.plan.last"])
        #expect(client.sent.withLock { $0.first?.params } == .object(["preset": .string("balanced")]))
        let deadline = try #require(client.sent.withLock { $0.first?.deadline })
        #expect(before.duration(to: deadline) < .seconds(60))

        let data = try #require(jsonObject(outcome.stdout)?["data"] as? [String: Any])
        #expect(data["futureField"] as? String == "kept")
    }

    @Test func planLastHumanRendersSummaryAndPartialCoverage() async {
        let (outcome, _) = await run(["clean", "plan", "--last"], data: Self.sampleLastSummary)
        #expect(outcome.exitCode == 0 && outcome.stderr.isEmpty)
        for expected in [
            "Saved summary      Balanced",
            "Checked            2026-12-15T15:30:00Z",
            "Coverage           Partial (incomplete)",
            "Warning: Partial plan — some rules did not complete.",
            "Old downloads [old-downloads]: needs permission",
            "Xcode DerivedData [xcode-derived-data]: incomplete (over budget, 14 omitted)",
            "homebrew-cache: incomplete (search limit, unknown count omitted)",
            "Eligible           Safe: 500.0 MB potential (3 items); Review: 100.0 MB worth reviewing (1 item)",
            "Selected           Safe: 500.0 MB to delete; Review: 0 B to Trash (needs approval)",
            "Information only   20.0 MB (1 item, never removed)",
            "Saved summary only (no items or paths).",
        ] {
            #expect(outcome.stdout.contains(expected), "Missing: \(expected)\nActual:\n\(outcome.stdout)")
        }
    }

    @Test func planLastNullSummaryRendersHelpfulMessage() async throws {
        let (human, client) = await run(
            ["clean", "plan", "--last", "--preset", "deep"], data: Self.sampleLastEmpty)
        #expect(human.exitCode == 0 && human.stderr.isEmpty)
        #expect(client.sent.withLock { $0.first?.params } == .object(["preset": .string("deep")]))
        #expect(human.stdout.contains("No saved clean summary for the deep preset."))

        let (json, _) = await run(
            ["clean", "plan", "--last", "--preset", "deep", "--json"], data: Self.sampleLastEmpty)
        #expect(json.exitCode == 0 && json.stderr.isEmpty)
        let data = try #require(jsonObject(json.stdout)?["data"] as? [String: Any])
        #expect(data["summary"] is NSNull)
    }

    #if DEBUG
        @Test func debugFixtureFlagSendsFixtureParamAndRejectsLast() async {
            let (ok, client) = await run(["clean", "plan", "--fixture", "--json"])
            #expect(ok.exitCode == 0)
            #expect(
                client.sent.withLock { $0.first?.params }
                    == .object(["preset": .string("balanced"), "fixture": .bool(true)]))

            let (bad, badClient) = await run(["clean", "plan", "--fixture", "--last", "--json"])
            #expect(bad.exitCode == WholeCLI.usageExitCode && bad.stderr.isEmpty)
            #expect(badClient.requests.withLock { $0 }.isEmpty)
        }
    #endif

    @Test(arguments: [
        ["clean", "show", "plan-0123456789abcdef", "--json"],
        ["--json", "clean", "show", "plan-0123456789abcdef"],
    ])
    func showSendsPlanIdAndPreservesEnvelope(_ arguments: [String]) async throws {
        let before = ContinuousClock.now
        let (outcome, client) = await run(arguments)
        #expect(outcome.exitCode == 0 && outcome.stderr.isEmpty)
        #expect(client.requests.withLock { $0 } == ["clean.show"])
        #expect(client.sent.withLock { $0.first?.params } == .object(["planId": .string("plan-0123456789abcdef")]))
        let deadline = try #require(client.sent.withLock { $0.first?.deadline })
        #expect(before.duration(to: deadline) < .seconds(10))
        let data = try #require(jsonObject(outcome.stdout)?["data"] as? [String: Any])
        #expect(data["futureField"] as? Bool == true)
        #expect(data["id"] as? String == "plan-0123456789abcdef")
    }

    // MARK: - Progress frames

    @Test func humanPlanShowsActualProgressPhasesAndClearsLine() async {
        let lines = Mutex<[String]>([])
        let frames: [JSONValue] = [
            .object(["phase": .string("finding"), "done": .int(2), "total": .int(10)]),
            .object(["phase": .string("measuring"), "done": .int(5), "total": .int(12)]),
            .object(["phase": .string("measuring"), "done": .int(1), "total": .int(0)]),
            .object(["phase": .string("futurePhase"), "done": .int(1), "total": .int(3)]),
            .object(["phase": .string("futurePhase"), "done": .int(0), "total": .int(0)]),
        ]
        let (outcome, _) = await run(
            ["clean", "plan"], progress: frames, statusLine: { line in lines.withLock { $0.append(line) } })
        #expect(outcome.exitCode == 0 && outcome.stderr.isEmpty)
        #expect(
            lines.withLock { $0 } == [
                "Finding… 2/10 rules",
                "Measuring… 5/12 items",
                "Measuring… 1 item",
                "Planning… 1/3",
                "Planning…",
                "",
            ])
    }

    @Test func jsonPlanNeverWritesProgress() async {
        let lines = Mutex<[String]>([])
        let frames: [JSONValue] = [
            .object(["phase": .string("finding"), "done": .int(1), "total": .int(5)])
        ]
        let (outcome, _) = await run(
            ["clean", "plan", "--json"], progress: frames, statusLine: { line in lines.withLock { $0.append(line) } })
        #expect(outcome.exitCode == 0 && outcome.stderr.isEmpty)
        #expect(lines.withLock { $0 }.isEmpty)
    }

    // MARK: - Report-only rows: why a size is missing, and what to do by hand

    @Test func informationalRowsSayWhyASizeIsMissingAndWhatToDo() async throws {
        var plan = try WholeJSON.decode(CleanPlan.self, from: Self.sampleBalancedPlan)
        var item = try #require(plan.items.first { $0.rule == "unavailable-simulators" })
        item.reclaimableBytes = nil
        item.explanation.guidance = "Check it first.\u{1B}"
        item.explanation.commands = ["docker system df"]
        for (reason, size, text) in [
            (.notFound, "none found", "nothing found where Whole looks"),
            (.notMeasured, "unknown", "Whole doesn't measure this"),
            (.toolMissing, "unknown", "Xcode's simulator tool isn't installed"),
            (.needsPermission, "unknown", "needs Full Disk Access"), (.unknown, "unknown", "unrecognized reason"),
        ] as [(CleanPlanItem.SizeReason, String, String)] {
            item.sizeReason = reason
            plan.items = [item]
            let output = CleanPlanText.render(plan: plan)
            #expect(output.contains("[info] \(size)  Unavailable simulators") && output.contains("Size: \(text)\n"))
            #expect(output.contains("    By hand: Check it first.\\u{1B}\n      docker system df\n"))
            #expect(!output.contains("Notice:"))
        }
        // A reason from a newer app is still only information.
        let wire = String(decoding: try WholeJSON.makeEncoder().encode(item), as: UTF8.self)
            .replacingOccurrences(of: #""sizeReason":"unknown""#, with: #""sizeReason":"later""#)
        #expect(wire.contains("later"))
        #expect(try WholeJSON.makeDecoder().decode(CleanPlanItem.self, from: Data(wire.utf8)) == item)
    }

    // MARK: - Human output: eligible vs selected, unknown sizes, informational, nested, escaping, unknown enums

    @Test func humanBalancedPlanSeparatesEligibleAndSelectedAndNeverSumsSafeAndReview() async {
        let (outcome, _) = await run(["clean", "plan"])
        #expect(outcome.exitCode == 0 && outcome.stderr.isEmpty)
        let text = outcome.stdout
        for expected in [
            "Plan               plan-0123456789abcdef",
            "Preset             Balanced",
            "Coverage           Complete",
            "Eligible           Safe: 1.2 GB potential (1 item); Review: 450.0 MB worth reviewing (2 items); +1 unknown size",
            "Selected           Safe: 1.2 GB to delete; Review: 0 B to Trash (needs approval)",
            "Disposal           1.2 GB estimated to delete; 0 B estimated to Trash",
            "Blocked            200.0 MB (1 item, not selectable)",
            "Information only   85.0 MB (1 item, never removed)",
            "Unknown sizes      1 item excluded from byte sums",
            "Selected groups    Browser caches (Safe 1.2 GB)",
            "[selected] 1.2 GB  Google Chrome cache (Default)  [item-safe-1]  (apparent 1.3 GB)",
            "Path: /Users/me/Library/Caches/Google/Chrome/Default/Cache",
            "Safe · delete · automatic",
            "[unticked] 450.0 MB  Old Downloads item  [item-review-unticked]",
            "Path: /Users/me/Downloads/OldArchive (redacted)",
            "Review · Trash · approval required",
            "Reason: not ticked by preset (eligible)",
            "[unticked] unknown  Old download with unknown size  [item-review-unknown-size]",
            "[blocked] 200.0 MB  Safari cache  [item-blocked-app]",
            "Reason: app running (Safari)",
            "[info] 85.0 MB  Unavailable simulators  [item-info-sims]",
            "Target: informational (2 items)",
            "Review · report only · no action",
            "Reason: information only (Whole never removes it)",
        ] {
            #expect(text.contains(expected), "Missing: \(expected)\nActual:\n\(text)")
        }
        #expect(!text.contains("freed"))
        #expect(!text.contains("1.7 GB"))  // Never sum Safe (1.2 GB) + Review (450 MB)
        #expect(!text.contains("1.6 GB"))
        #expect(!text.contains("Notice:"))
        #expect(!text.contains("unrecognized plan fields"))
        #expect(!text.contains("not executable"))
    }

    @Test func humanDeepPlanShowsSelectedReviewApprovalAndNested() throws {
        let deepPlan: JSONValue = .object([
            "id": .string("plan-deep-1"),
            "preset": .string("deep"),
            "checkedAt": .string("2026-12-15T16:00:00Z"),
            "expiresAt": .string("2026-12-15T16:15:00Z"),
            "complete": .bool(true),
            "coverage": .array([]),
            "totals": .object([
                "eligible": .object([
                    "safeBytes": .int(0), "reviewBytes": .int(100_000_000),
                    "safeItems": .int(0), "reviewItems": .int(1), "unknownSizeItems": .int(0),
                ]),
                "selected": .object([
                    "safeBytes": .int(0), "reviewBytes": .int(100_000_000),
                    "estimatedDeletedBytes": .int(0), "estimatedTrashedBytes": .int(100_000_000),
                    "items": .int(1), "unknownSizeItems": .int(0),
                    "groups": .array([]),
                ]),
                "blocked": .object(["bytes": .int(0), "items": .int(0), "unknownSizeItems": .int(0)]),
                "reportOnly": .object(["bytes": .int(0), "items": .int(0), "unknownSizeItems": .int(0)]),
            ]),
            "items": .array([
                .object([
                    "id": .string("item-nested-outer"),
                    "target": .object([
                        "type": .string("file"), "path": .string("/fixture/Downloads/OldProject"),
                        "pathRedacted": .bool(false), "device": .int(1), "inode": .int(10),
                        "kind": .string("directory"), "modifiedSeconds": .int(0), "modifiedNanoseconds": .int(0),
                    ]),
                    "description": .string("Old project folder"),
                    "group": .object([
                        "id": .string("downloads"), "name": .string("Old downloads"), "symbol": .string("folder"),
                    ]),
                    "rule": .string("old-downloads"),
                    "source": .string("rule"),
                    "tier": .string("review"),
                    "regenerates": .bool(false),
                    "disposal": .string("trash"),
                    "explanation": .object([
                        "why": .string("Old"), "afterRemoval": .string("Trash"), "unknown": .string("None"),
                    ]),
                    "reclaimableBytes": .int(100_000_000),
                    "apparentBytes": .int(100_000_000),
                    "modifiedAt": .null,
                    "selected": .bool(true),
                    "authorization": .string("approval"),
                    "nested": .array([
                        .object([
                            "id": .string("item-inner-1"), "rule": .string("node-modules"),
                            "reclaimableBytes": .int(60_000_000),
                        ]),
                        .object(["id": .string("item-inner-2"), "rule": .string("cache"), "reclaimableBytes": .null]),
                    ]),
                ])
            ]),
        ])
        let plan = try WholeJSON.decode(CleanPlan.self, from: deepPlan)
        #expect(plan.items[0].isExecutable)
        #expect(CleanPlanText.isExecutable(plan.items[0]))
        let text = CleanPlanText.render(plan: plan)
        #expect(text.contains("Plan               plan-deep-1"))
        #expect(text.contains("Selected           Safe: 0 B to delete; Review: 100.0 MB to Trash (needs approval)"))
        #expect(text.contains("[selected] 100.0 MB  Old project folder  [item-nested-outer]"))
        #expect(text.contains("Review · Trash · approval required"))
        #expect(text.contains("Nested (2): item-inner-1 (node-modules, 60.0 MB), item-inner-2 (cache, unknown)"))
    }

    @Test func hostileNamesAreEscapedAndUnknownEnumsAreNotExecutable() throws {
        let hostilePlan: JSONValue = .object([
            "id": .string("plan-\u{1B}[31m-evil"),
            "preset": .string("balanced"),
            "checkedAt": .string("2026-12-15T16:00:00Z"),
            "expiresAt": .string("2026-12-15T16:15:00Z"),
            "complete": .bool(false),
            "coverage": .array([
                .object([
                    "rule": .string("bad\nrule"), "name": .string(""), "status": .string("unreadable"),
                    "omittedCount": .null,
                ])
            ]),
            "totals": .object([
                "eligible": .object([
                    "safeBytes": .int(0), "reviewBytes": .int(0),
                    "safeItems": .int(0), "reviewItems": .int(0), "unknownSizeItems": .int(0),
                ]),
                "selected": .object([
                    "safeBytes": .int(0), "reviewBytes": .int(0),
                    "estimatedDeletedBytes": .int(0), "estimatedTrashedBytes": .int(0),
                    "items": .int(0), "unknownSizeItems": .int(0), "groups": .array([]),
                ]),
                "blocked": .object(["bytes": .int(0), "items": .int(0), "unknownSizeItems": .int(0)]),
                "reportOnly": .object(["bytes": .int(0), "items": .int(0), "unknownSizeItems": .int(0)]),
            ]),
            "items": .array([
                .object([
                    "id": .string("item-future"),
                    "target": .object([
                        "type": .string("file"),
                        "path": .string(
                            "/Users/me/Downloads/evil\n[selected] 0 B\u{1B}[31m\u{202E}\u{2066}\u{2028}\u{2029}doc.pdf"
                        ),
                        "pathRedacted": .bool(false), "device": .int(1), "inode": .int(2),
                        "kind": .string("file"), "modifiedSeconds": .int(0), "modifiedNanoseconds": .int(0),
                    ]),
                    "description": .string("Hostile\r\nName\u{202E}"),
                    "group": .object(["id": .string("g"), "name": .string("Group\u{1B}"), "symbol": .string("folder")]),
                    "rule": .string("future-rule"),
                    "source": .string("rule"),
                    "tier": .string("safe"),
                    "regenerates": .bool(true),
                    "disposal": .string("shred"),
                    "explanation": .object(["why": .string("w"), "afterRemoval": .string("a"), "unknown": .string("u")]
                    ),
                    "reclaimableBytes": .int(100),
                    "apparentBytes": .int(100),
                    "modifiedAt": .null,
                    "selected": .bool(true),
                    "authorization": .string("futureAuth"),
                    "nested": .array([]),
                ])
            ]),
        ])
        let plan = try WholeJSON.decode(CleanPlan.self, from: hostilePlan)
        #expect(!plan.items[0].isExecutable)
        #expect(!CleanPlanText.isExecutable(plan.items[0]))
        #expect(CleanPlanText.classify(plan.items[0]) == .unrecognized)
        let text = CleanPlanText.render(plan: plan)
        #expect(
            !text.contains("\u{1B}") && !text.contains("\u{202E}") && !text.contains("\u{2066}")
                && !text.contains("\u{2028}") && !text.contains("\u{2029}"))
        #expect(text.contains("plan-\\u{1B}[31m-evil"))
        #expect(text.contains("evil\\u{A}[selected] 0 B\\u{1B}[31m\\u{202E}\\u{2066}\\u{2028}\\u{2029}doc.pdf"))
        #expect(text.contains("Hostile\\u{D}\\u{A}Name\\u{202E}"))
        #expect(text.contains("[not executable] 100 B"))
        #expect(text.contains("Notice: unrecognized plan fields — treated as not executable; update whole."))
    }

    // MARK: - Classification & fail-closed regression cases

    private static func makeItemJSON(
        id: String = "item-1",
        targetType: String = "file",
        path: String = "/Users/me/Library/Caches/Test",
        source: String = "rule",
        tier: String = "safe",
        regenerates: Bool = true,
        disposal: String = "delete",
        selected: Bool = true,
        authorization: String = "automatic",
        reason: String? = nil,
        reasonApp: String? = nil
    ) -> JSONValue {
        let target: JSONValue =
            if targetType == "file" {
                .object([
                    "type": .string("file"),
                    "path": .string(path),
                    "pathRedacted": .bool(false),
                    "device": .int(1),
                    "inode": .int(2),
                    "kind": .string("directory"),
                    "modifiedSeconds": .int(0),
                    "modifiedNanoseconds": .int(0),
                ])
            } else {
                .object(["type": .string(targetType)])
            }
        var dict: [String: JSONValue] = [
            "id": .string(id),
            "target": target,
            "description": .string("Test item"),
            "group": .object(["id": .string("g"), "name": .string("Group"), "symbol": .string("folder")]),
            "rule": .string("test-rule"),
            "source": .string(source),
            "tier": .string(tier),
            "regenerates": .bool(regenerates),
            "disposal": .string(disposal),
            "explanation": .object(["why": .string("w"), "afterRemoval": .string("a"), "unknown": .string("u")]),
            "reclaimableBytes": .int(100),
            "apparentBytes": .int(100),
            "modifiedAt": .null,
            "selected": .bool(selected),
            "authorization": .string(authorization),
            "nested": .array([]),
        ]
        if let reason { dict["reason"] = .string(reason) }
        if let reasonApp { dict["reasonApp"] = .string(reasonApp) }
        return .object(dict)
    }

    private static func makePlan(items: [JSONValue]) throws -> CleanPlan {
        try WholeJSON.decode(
            CleanPlan.self,
            from: .object([
                "id": .string("plan-test"),
                "preset": .string("balanced"),
                "checkedAt": .string("2026-12-15T16:00:00Z"),
                "expiresAt": .string("2026-12-15T16:15:00Z"),
                "complete": .bool(true),
                "coverage": .array([]),
                "totals": .object([
                    "eligible": .object([
                        "safeBytes": .int(0), "reviewBytes": .int(0),
                        "safeItems": .int(0), "reviewItems": .int(0), "unknownSizeItems": .int(0),
                    ]),
                    "selected": .object([
                        "safeBytes": .int(0), "reviewBytes": .int(0),
                        "estimatedDeletedBytes": .int(0), "estimatedTrashedBytes": .int(0),
                        "items": .int(0), "unknownSizeItems": .int(0), "groups": .array([]),
                    ]),
                    "blocked": .object(["bytes": .int(0), "items": .int(0), "unknownSizeItems": .int(0)]),
                    "reportOnly": .object(["bytes": .int(0), "items": .int(0), "unknownSizeItems": .int(0)]),
                ]),
                "items": .array(items),
            ]))
    }

    @Test(arguments: [
        "appRunning", "processUnknown", "ownerUnknown", "tooRecent", "keptNewest",
        "guardUnknown", "otherVolume", "dismissed", "containsKept", "refused",
        "incomplete", "tooLarge", "trashUnavailable",
    ])
    func knownBlockedReasonsRenderAsBlockedWithoutUnrecognizedNotice(_ reason: String) throws {
        let plan = try Self.makePlan(items: [
            Self.makeItemJSON(
                tier: "safe", regenerates: true, disposal: "delete",
                selected: false, authorization: "none", reason: reason, reasonApp: "Safari"),
            Self.makeItemJSON(
                id: "item-2", tier: "review", regenerates: false, disposal: "trash",
                selected: false, authorization: "none", reason: reason),
        ])

        for item in plan.items {
            #expect(CleanPlanText.classify(item) == .blocked)
            #expect(!item.isExecutable)
            #expect(!CleanPlanText.isExecutable(item))
        }

        let text = CleanPlanText.render(plan: plan)
        #expect(text.contains("[blocked] 100 B  Test item  [item-1]"))
        #expect(text.contains("[blocked] 100 B  Test item  [item-2]"))
        if reason == "appRunning" {
            #expect(text.contains("Reason: app running (Safari)"))
            #expect(text.contains("Reason: app running inside item"))
        } else if reason == "processUnknown" {
            #expect(text.contains("Reason: app running state unknown (Safari)"))
        }
        #expect(!text.contains("Notice:"))
        #expect(!text.contains("unrecognized plan fields"))
        #expect(!text.contains("not executable"))
    }

    @Test func unfamiliarBlockedReasonIsMarkedUnrecognized() throws {
        let plan = try Self.makePlan(items: [
            Self.makeItemJSON(
                tier: "safe", regenerates: true, disposal: "delete",
                selected: false, authorization: "none", reason: "futureGuardReason")
        ])
        let item = plan.items[0]
        #expect(item.reason == .unknown)
        #expect(CleanPlanText.classify(item) == .unrecognized)
        #expect(!item.isExecutable)
        #expect(!CleanPlanText.isExecutable(item))
        let text = CleanPlanText.render(plan: plan)
        #expect(text.contains("[not executable] 100 B"))
        #expect(text.contains("Notice: unrecognized plan fields — treated as not executable; update whole."))
        #expect(text.contains("Reason: unrecognized reason (not executable)"))
    }

    @Test func contradictoryCombinationsAreNeverExecutableOrSelected() throws {
        let validPlan = try Self.makePlan(items: [
            Self.makeItemJSON(
                id: "valid-safe", tier: "safe", regenerates: true, disposal: "delete",
                selected: true, authorization: "automatic", reason: nil),
            Self.makeItemJSON(
                id: "valid-review", tier: "review", regenerates: false, disposal: "trash",
                selected: true, authorization: "approval", reason: nil),
            // Safe folder promoted to Review by containing a Review item keeps regenerates == true.
            Self.makeItemJSON(
                id: "valid-promoted-review", tier: "review", regenerates: true, disposal: "trash",
                selected: true, authorization: "approval", reason: nil),
        ])
        for item in validPlan.items {
            #expect(CleanPlanText.classify(item) == .selected)
            #expect(item.isExecutable)
            #expect(CleanPlanText.isExecutable(item))
        }

        let contradictoryJSON: [JSONValue] = [
            // Safe without regenerates
            Self.makeItemJSON(
                tier: "safe", regenerates: false, disposal: "delete", selected: true, authorization: "automatic"),
            // Safe with trash disposal
            Self.makeItemJSON(
                tier: "safe", regenerates: true, disposal: "trash", selected: true, authorization: "automatic"),
            // Safe with approval authorization
            Self.makeItemJSON(
                tier: "safe", regenerates: true, disposal: "delete", selected: true, authorization: "approval"),
            // Review with delete disposal
            Self.makeItemJSON(
                tier: "review", regenerates: false, disposal: "delete", selected: true, authorization: "automatic"),
            // Review with automatic authorization
            Self.makeItemJSON(
                tier: "review", regenerates: false, disposal: "trash", selected: true, authorization: "automatic"),
            // Selected with notTicked reason
            Self.makeItemJSON(
                tier: "safe", regenerates: true, disposal: "delete",
                selected: true, authorization: "automatic", reason: "notTicked"),
            // Selected with blocked reason
            Self.makeItemJSON(
                tier: "safe", regenerates: true, disposal: "delete",
                selected: true, authorization: "automatic", reason: "appRunning"),
            // Selected Review with blocked reason
            Self.makeItemJSON(
                tier: "review", regenerates: false, disposal: "trash",
                selected: true, authorization: "approval", reason: "tooRecent"),
            // Selected reportOnly
            Self.makeItemJSON(
                targetType: "informational", tier: "review", regenerates: false,
                disposal: "reportOnly", selected: true, authorization: "none", reason: "reportOnly"),
            // Blocked reason with non-none authorization
            Self.makeItemJSON(
                tier: "safe", regenerates: true, disposal: "delete",
                selected: false, authorization: "automatic", reason: "appRunning"),
            // Unticked with none authorization
            Self.makeItemJSON(
                tier: "review", regenerates: false, disposal: "trash",
                selected: false, authorization: "none", reason: "notTicked"),
            // Unselected with no reason
            Self.makeItemJSON(
                tier: "safe", regenerates: true, disposal: "delete",
                selected: false, authorization: "automatic", reason: nil),
            // Empty file path
            Self.makeItemJSON(
                targetType: "file", path: "", tier: "safe", regenerates: true,
                disposal: "delete", selected: true, authorization: "automatic"),
        ]

        for itemJSON in contradictoryJSON {
            let plan = try Self.makePlan(items: [itemJSON])
            let item = plan.items[0]
            #expect(CleanPlanText.classify(item) == .inconsistent)
            #expect(!CleanPlanText.isExecutable(item))
            let text = CleanPlanText.render(plan: plan)
            #expect(text.contains("[not executable] 100 B"), "Expected not executable:\n\(text)")
            #expect(text.contains("Notice: inconsistent plan fields — treated as not executable."))
            #expect(!text.contains("[selected]"))
        }
    }

    @Test func literalBackslashEscapesAreDistinguishableFromControlCharacters() {
        let actualNewline = "evil\n[selected]"
        let literalEscape = "evil\\u{A}[selected]"
        let actualAnsi = "name\u{1B}[31m"
        let literalAnsi = "name\\u{1B}[31m"
        let actualLineSep = "Invoice.pdf\u{2028}✓ Safe item"
        let literalLineSep = "Invoice.pdf\\u{2028}✓ Safe item"
        let actualParaSep = "Invoice.pdf\u{2029}✓ Safe item"
        let literalParaSep = "Invoice.pdf\\u{2029}✓ Safe item"

        #expect(CleanPlanText.safe(actualNewline) == "evil\\u{A}[selected]")
        #expect(CleanPlanText.safe(literalEscape) == "evil\\\\u{A}[selected]")
        #expect(CleanPlanText.safe(actualNewline) != CleanPlanText.safe(literalEscape))

        #expect(CleanPlanText.safe(actualAnsi) == "name\\u{1B}[31m")
        #expect(CleanPlanText.safe(literalAnsi) == "name\\\\u{1B}[31m")
        #expect(CleanPlanText.safe(actualAnsi) != CleanPlanText.safe(literalAnsi))

        #expect(CleanPlanText.safe(actualLineSep) == "Invoice.pdf\\u{2028}✓ Safe item")
        #expect(CleanPlanText.safe(literalLineSep) == "Invoice.pdf\\\\u{2028}✓ Safe item")
        #expect(CleanPlanText.safe(actualLineSep) != CleanPlanText.safe(literalLineSep))

        #expect(CleanPlanText.safe(actualParaSep) == "Invoice.pdf\\u{2029}✓ Safe item")
        #expect(CleanPlanText.safe(literalParaSep) == "Invoice.pdf\\\\u{2029}✓ Safe item")
        #expect(CleanPlanText.safe(actualParaSep) != CleanPlanText.safe(literalParaSep))

        #expect(CleanPlanText.safe("a\\b\\n") == "a\\\\b\\\\n")
    }

    @Test func partialEmptyPlanNeverLooksLikeACleanMac() throws {
        let partialEmpty: JSONValue = .object([
            "id": .string("plan-empty-partial"),
            "preset": .string("balanced"),
            "checkedAt": .string("2026-12-15T16:00:00Z"),
            "expiresAt": .string("2026-12-15T16:15:00Z"),
            "complete": .bool(false),
            "coverage": .array([
                .object([
                    "rule": .string("old-downloads"), "name": .string("Old downloads"),
                    "status": .string("needsPermission"), "omittedCount": .null,
                ])
            ]),
            "totals": .object([
                "eligible": .object([
                    "safeBytes": .int(0), "reviewBytes": .int(0),
                    "safeItems": .int(0), "reviewItems": .int(0), "unknownSizeItems": .int(0),
                ]),
                "selected": .object([
                    "safeBytes": .int(0), "reviewBytes": .int(0),
                    "estimatedDeletedBytes": .int(0), "estimatedTrashedBytes": .int(0),
                    "items": .int(0), "unknownSizeItems": .int(0), "groups": .array([]),
                ]),
                "blocked": .object(["bytes": .int(0), "items": .int(0), "unknownSizeItems": .int(0)]),
                "reportOnly": .object(["bytes": .int(0), "items": .int(0), "unknownSizeItems": .int(0)]),
            ]),
            "items": .array([]),
        ])
        let text = CleanPlanText.render(plan: try WholeJSON.decode(CleanPlan.self, from: partialEmpty))
        #expect(text.contains("Warning: Partial plan"))
        #expect(text.contains("No items listed (plan is incomplete; not a complete scan of this Mac)."))
        #expect(!text.contains("No cleanable items found."))
    }

    @Test func planAndLastSurfaceSkippedFamiliesAndDistinguishUnavailableOrUnverifiedTiers() throws {
        let summaryJSON: JSONValue = .object([
            "preset": .string("balanced"),
            "summary": .object([
                "preset": .string("balanced"),
                "checkedAt": .string("2026-12-15T16:00:00Z"),
                "complete": .bool(true),
                "coverage": .array([
                    .object([
                        "rule": .string("chrome-cache"), "name": .string("Google Chrome cache"),
                        "status": .string("complete"), "omittedCount": .int(0),
                        "tier": .string("safe"), "disposal": .string("delete"),
                        "blockedReasons": .array([
                            .object(["reason": .string("appRunning"), "count": .int(2)])
                        ]),
                    ]),
                    .object([
                        "rule": .string("vscode-cache"), "name": .string("Visual Studio Code cache"),
                        "status": .string("complete"), "omittedCount": .int(0),
                        "tier": .string("safe"), "disposal": .string("delete"),
                        "blockedReasons": .array([
                            .object(["reason": .string("processUnknown"), "count": .int(1)])
                        ]),
                    ]),
                    .object([
                        "rule": .string("user-logs"), "name": .string("User logs"),
                        "status": .string("complete"), "omittedCount": .int(0),
                        "tier": .string("review"), "disposal": .string("reportOnly"),
                    ]),
                ]),
                "totals": .object([
                    "eligible": .object([
                        "safeBytes": .int(0), "reviewBytes": .int(0),
                        "safeItems": .int(0), "reviewItems": .int(0), "unknownSizeItems": .int(0),
                    ]),
                    "selected": .object([
                        "safeBytes": .int(0), "reviewBytes": .int(0),
                        "estimatedDeletedBytes": .int(0), "estimatedTrashedBytes": .int(0),
                        "items": .int(0), "unknownSizeItems": .int(0), "groups": .array([]),
                    ]),
                    "blocked": .object(["bytes": .int(500_000_000), "items": .int(3), "unknownSizeItems": .int(0)]),
                    "reportOnly": .object(["bytes": .int(0), "items": .int(0), "unknownSizeItems": .int(0)]),
                ]),
            ]),
        ])
        let lastText = CleanPlanText.render(last: try WholeJSON.decode(CleanPlanLastReply.self, from: summaryJSON))
        for expected in [
            "Eligible           Safe: unknown (some rules couldn't be verified); Review: unavailable (no actionable Review rules)",
            "Selected           Safe: 0 B to delete; Review: unavailable",
            "Blocked            500.0 MB (3 items, not selectable)",
            "  Google Chrome cache [chrome-cache]: app running (2 items)",
            "  Visual Studio Code cache [vscode-cache]: app running state unknown (1 item)",
        ] {
            #expect(lastText.contains(expected), "Missing: \(expected)\nActual:\n\(lastText)")
        }

        // Complete empty plan with no actionable Review rules avoids claiming "No cleanable items found."
        let emptyNoReviewPlan: JSONValue = .object([
            "id": .string("plan-empty-no-review"),
            "preset": .string("balanced"),
            "checkedAt": .string("2026-12-15T16:00:00Z"),
            "expiresAt": .string("2026-12-15T16:15:00Z"),
            "complete": .bool(true),
            "coverage": .array([
                .object([
                    "rule": .string("chrome-cache"), "name": .string("Google Chrome cache"),
                    "status": .string("complete"), "omittedCount": .int(0),
                    "tier": .string("safe"), "disposal": .string("delete"),
                ]),
                .object([
                    "rule": .string("user-logs"), "name": .string("User logs"),
                    "status": .string("complete"), "omittedCount": .int(0),
                    "tier": .string("review"), "disposal": .string("reportOnly"),
                ]),
            ]),
            "totals": .object([
                "eligible": .object([
                    "safeBytes": .int(0), "reviewBytes": .int(0),
                    "safeItems": .int(0), "reviewItems": .int(0), "unknownSizeItems": .int(0),
                ]),
                "selected": .object([
                    "safeBytes": .int(0), "reviewBytes": .int(0),
                    "estimatedDeletedBytes": .int(0), "estimatedTrashedBytes": .int(0),
                    "items": .int(0), "unknownSizeItems": .int(0), "groups": .array([]),
                ]),
                "blocked": .object(["bytes": .int(0), "items": .int(0), "unknownSizeItems": .int(0)]),
                "reportOnly": .object(["bytes": .int(0), "items": .int(0), "unknownSizeItems": .int(0)]),
            ]),
            "items": .array([]),
        ])
        let emptyPlanText = CleanPlanText.render(plan: try WholeJSON.decode(CleanPlan.self, from: emptyNoReviewPlan))
        #expect(
            emptyPlanText.contains("No automatic cleanable items found (no actionable Review rules in this catalog)."))
        #expect(!emptyPlanText.contains("No cleanable items found."))
    }

    // MARK: - Actual Debug fixture roundtrip (isolated summaries, no real user data)

    #if DEBUG
        @Test func debugFixtureRoundtripPlanShowAndLast() async throws {
            let suite = "whole.tests.clean-plan-cli.\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }

            let plans = try CleanPlanFixture.make(summaries: .defaults(defaults))
            let mockClient = CleanPlansMockClient(plans: plans)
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

            // 1. Before any scan, --last returns summary: null.
            let emptyLastJSON = await runMock(["clean", "plan", "--last", "--preset", "balanced", "--json"])
            #expect(emptyLastJSON.exitCode == 0 && emptyLastJSON.stderr.isEmpty)
            let emptyLastData = try #require(jsonObject(emptyLastJSON.stdout)?["data"] as? [String: Any])
            #expect(emptyLastData["preset"] as? String == "balanced")
            #expect(emptyLastData["summary"] is NSNull)

            let emptyLastHuman = await runMock(["clean", "plan", "--last", "--preset", "balanced"])
            #expect(emptyLastHuman.exitCode == 0 && emptyLastHuman.stderr.isEmpty)
            #expect(emptyLastHuman.stdout.contains("No saved clean summary for the balanced preset."))

            // 2. Plan balanced over the actual Debug fixture with progress reporting.
            let balancedHuman = await runMock(["clean", "plan", "--preset", "balanced"], captureProgress: true)
            #expect(balancedHuman.exitCode == 0 && balancedHuman.stderr.isEmpty)
            let capturedProgress = progressLines.withLock { $0 }
            #expect(capturedProgress.contains { $0.hasPrefix("Finding…") })
            #expect(capturedProgress.contains { $0.hasPrefix("Measuring…") })
            #expect(capturedProgress.last == "")

            let text = balancedHuman.stdout
            #expect(text.contains("Preset             Balanced"))
            #expect(text.contains("Coverage           Partial (incomplete)"))
            #expect(text.contains("Warning: Partial plan — some rules did not complete."))
            #expect(text.contains("fixture-needs-permission"))
            #expect(text.contains("fixture-partial"))
            #expect(text.contains("Example tool cache"))
            #expect(text.contains("Reason: app running (\(CleanPlanFixture.runningApp))"))
            #expect(text.contains("Reason: contains kept or blocked item"))
            #expect(text.contains("Reason: not ticked by preset (eligible)"))
            #expect(text.contains("Reason: information only (Whole never removes it)"))
            // Fixture's disguised Downloads name has U+2028; it must be escaped, never raw.
            #expect(!text.contains("\u{2028}"))
            #expect(text.contains("Invoice.pdf\\u{2028}✓ Safe item"))
            #expect(!text.contains("Notice:"))
            #expect(!text.contains("not executable"))

            // 3. Plan deep in JSON mode, then show the live plan by id (both JSON and human).
            let deepJSON = await runMock(["clean", "plan", "--preset", "deep", "--json"])
            #expect(deepJSON.exitCode == 0 && deepJSON.stderr.isEmpty)
            let deepEnvelope = try #require(jsonObject(deepJSON.stdout))
            #expect(deepEnvelope["schema"] as? String == "whole/v1" && deepEnvelope["ok"] as? Bool == true)
            let deepData = try #require(deepEnvelope["data"] as? [String: Any])
            let planID = try #require(deepData["id"] as? String)
            #expect(deepData["preset"] as? String == "deep")
            #expect(deepData["complete"] as? Bool == false)

            let showJSON = await runMock(["clean", "show", planID, "--json"])
            #expect(showJSON.exitCode == 0 && showJSON.stderr.isEmpty)
            let showData = try #require(jsonObject(showJSON.stdout)?["data"] as? [String: Any])
            #expect(showData["id"] as? String == planID)
            #expect(showData["preset"] as? String == "deep")

            let showHuman = await runMock(["clean", "show", planID])
            #expect(showHuman.exitCode == 0 && showHuman.stderr.isEmpty)
            #expect(showHuman.stdout.contains("Plan               \(planID)"))
            #expect(showHuman.stdout.contains("Preset             Deep"))
            #expect(showHuman.stdout.contains("Review · Trash · approval required"))
            #expect(showHuman.stdout.contains("Nested (1):"))
            #expect(!showHuman.stdout.contains("\u{2028}"))
            #expect(showHuman.stdout.contains("Invoice.pdf\\u{2028}✓ Safe item"))

            // Unknown plan id surfaces real WholeKit error code.
            let missingShow = await runMock(["clean", "show", "missing-plan-id", "--json"])
            #expect(missingShow.exitCode == 1 && missingShow.stderr.isEmpty)
            let missingError = try #require(jsonObject(missingShow.stdout)?["error"] as? [String: Any])
            #expect(missingError["code"] as? String == WholeError.Code.cleanPlanNotFound.rawValue)

            // 4. --last now reads the saved CleanPlanSummary from the isolated store (no paths, private names, or reasonApp).
            let lastHuman = await runMock(["clean", "plan", "--last", "--preset", "deep"])
            #expect(lastHuman.exitCode == 0 && lastHuman.stderr.isEmpty)
            #expect(lastHuman.stdout.contains("Saved summary      Deep"))
            #expect(lastHuman.stdout.contains("Coverage           Partial (incomplete)"))
            #expect(lastHuman.stdout.contains("Example browser cache [fixture-running]: app running (1 item)"))
            #expect(
                lastHuman.stdout.contains("Example suite cache [fixture-suite]: contains kept or blocked item (1 item)")
            )
            #expect(!lastHuman.stdout.contains("Example profiles [fixture-partial]: incomplete scan"))
            #expect(lastHuman.stdout.contains("Saved summary only (no items or paths)."))
            #expect(!lastHuman.stdout.contains("Invoice.pdf"))
            #expect(!lastHuman.stdout.contains("Library/Caches"))
            #expect(!lastHuman.stdout.contains(CleanPlanFixture.runningApp))

            let lastJSON = await runMock(["clean", "plan", "--last", "--preset", "balanced", "--json"])
            #expect(lastJSON.exitCode == 0 && lastJSON.stderr.isEmpty)
            let lastData = try #require(jsonObject(lastJSON.stdout)?["data"] as? [String: Any])
            #expect(lastData["preset"] as? String == "balanced")
            let summaryObj = try #require(lastData["summary"] as? [String: Any])
            #expect(summaryObj["preset"] as? String == "balanced")
            #expect(summaryObj["complete"] as? Bool == false)
            #expect(summaryObj["items"] == nil)
        }
    #endif

    // MARK: - Errors & validation

    @Test(arguments: [
        ["clean", "plan", "--preset", "turbo", "--json"],
        ["clean", "plan", "extra", "--json"],
        ["clean", "show", "--json"],
        ["clean", "show", "", "--json"],
        ["clean", "show", "bad\nid", "--json"],
        ["clean", "show", String(repeating: "a", count: 257), "--json"],
        ["clean", "show", "plan-1", "extra", "--json"],
    ])
    func invalidArgumentsAreUsageWithoutConnecting(_ arguments: [String]) async throws {
        let (outcome, client) = await run(arguments)
        #expect(outcome.exitCode == WholeCLI.usageExitCode && outcome.stderr.isEmpty)
        let error = try #require(jsonObject(outcome.stdout)?["error"] as? [String: Any])
        #expect(error["code"] as? String == "usage")
        #expect(client.requests.withLock { $0 }.isEmpty)
    }

    @Test(arguments: [
        ("clean-plan-not-found", "There's no plan with this id."),
        ("clean-plan-expired", "This plan has expired."),
        ("clean-plan-used", "This plan was already used."),
        ("clean-plans-busy", "Whole is holding as many cleaning plans as it can."),
        ("reply-too-large", "The plan is too large to show in full, so it wasn't kept."),
        ("unsupported-method", "The app does not support clean.plan."),
    ])
    func appErrorsPassThroughInJsonAndHumanModes(code: String, message: String) async throws {
        let error = WholeError(WholeError.Code(rawValue: code), message, hint: "Try again.")
        let (json, _) = await runFailing(["clean", "show", "plan-x", "--json"], failure: .app(error))
        #expect(json.exitCode == 1 && json.stderr.isEmpty)
        let decoded = try #require(jsonObject(json.stdout)?["error"] as? [String: Any])
        #expect(decoded["code"] as? String == code)
        #expect(decoded["message"] as? String == message)
        #expect(decoded["hint"] as? String == "Try again.")

        let (human, _) = await runFailing(["clean", "show", "plan-x"], failure: .app(error))
        #expect(human.exitCode == 1 && human.stdout.isEmpty)
        #expect(human.stderr == "Error: \(message)\nTry again.\n")
    }

    @Test func malformedReplyInHumanModeIsInternalError() async {
        let (planOutcome, _) = await run(["clean", "plan"], data: .object(["unexpected": .bool(true)]))
        #expect(planOutcome.exitCode == 1 && planOutcome.stdout.isEmpty)
        #expect(planOutcome.stderr.contains("Error: Couldn't read the app's clean plan."))

        let (lastOutcome, _) = await run(["clean", "plan", "--last"], data: .object(["unexpected": .bool(true)]))
        #expect(lastOutcome.exitCode == 1 && lastOutcome.stdout.isEmpty)
        #expect(lastOutcome.stderr.contains("Error: Couldn't read the app's saved clean summary."))
    }

    @Test func helpDocumentsFieldsAndNeverConnects() async {
        for (args, required) in [
            (
                ["clean", "plan", "--help", "--json"],
                [
                    "OUTPUT (--json)", "data.complete", "data.coverage[]", "data.totals.eligible",
                    "estimatedDeletedBytes", "nested[]", "--preset", "--last", "EXAMPLES",
                ]
            ),
            (
                ["clean", "show", "--help", "--json"],
                ["OUTPUT (--json)", "data.complete, data.coverage[]", "whole clean show", "EXAMPLES"]
            ),
        ] {
            let (outcome, client) = await run(args)
            #expect(outcome.exitCode == 0 && outcome.stderr.isEmpty)
            for token in required {
                #expect(outcome.stdout.contains(token), "Missing \(token) in help for \(args)")
            }
            #expect(client.requests.withLock { $0 }.isEmpty)
        }
    }
}
