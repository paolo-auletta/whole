import Foundation
import Synchronization
import Testing
import WholeKit
import WholeTestSupport

@testable import WholeCLICore

/// Fails every request the same way.
private final class FailingSessionClient: IPCConnecting, IPCSession {
    let failure: IPCRequestFailure
    var helloAck: Frame.HelloAck { .init(protocolVersion: 1, appVersion: Whole.version, flavor: "debug") }

    init(_ failure: IPCRequestFailure) { self.failure = failure }

    func connect(until deadline: ContinuousClock.Instant) async -> Result<any IPCSession, IPCConnectFailure> {
        .success(self)
    }

    func request(
        _ method: String, params: JSONValue, until deadline: ContinuousClock.Instant,
        onProgress: (@Sendable (JSONValue) -> Void)?
    ) async -> Result<JSONValue, IPCRequestFailure> { .failure(failure) }
}

@Suite struct CleanSessionCommandTests {
    static let id = "0123456789ab"
    private static let measured = Date(timeIntervalSince1970: 1_790_000_000)
    private static let acted = Date(timeIntervalSince1970: 1_790_003_600)

    // MARK: - Replies, encoded from the app's own types

    private static func totals() throws -> CleanTotals {
        let none = #"{"bytes":0,"items":0,"unknownSizeItems":0}"#
        return try WholeJSON.makeDecoder().decode(
            CleanTotals.self,
            from: Data(
                """
                {"eligible":{"safeBytes":3000000000,"reviewBytes":1000000000,"safeItems":1,"reviewItems":1,
                "unknownSizeItems":0},"selected":{"safeBytes":3000000000,"reviewBytes":0,
                "estimatedDeletedBytes":3000000000,"estimatedTrashedBytes":0,"items":1,"unknownSizeItems":0,
                "groups":[]},"blocked":\(none),"reportOnly":\(none)}
                """.utf8))
    }

    private static func identity(_ path: String?, redacted: Bool) -> CleanSessionObjectIdentity {
        .init(
            device: 1, inode: 42, kind: .directory, createdSeconds: 1, createdNanoseconds: 2, path: path,
            pathRedacted: redacted)
    }

    private static func detail(
        path: String = "/Users/me/Library/Caches/Example", label: String = "Example cache",
        privatePath: String? = nil, client: String? = nil, omitted: Int = 0
    ) throws -> JSONValue {
        let provenance = CleanSessionProvenance(origin: .cli, unverifiedClientName: client)
        let run = try WholeJSON.decode(CleanRunResult.self, from: CleanRunCommandTests.sampleDryRun)
        let session = CleanSessionDetail(
            id: id, createdAt: measured, updatedAt: acted,
            plans: [
                .init(
                    planID: "plan-1", preset: .deep, checkedAt: measured, measuredAt: measured, complete: true,
                    coverage: [], totals: try totals(), provenance: provenance, recordedAt: measured)
            ],
            runs: [
                .init(
                    runID: "run-1", planID: "plan-1", command: .safe, dryRun: true, closedGates: [.safeDeletion],
                    stopped: .clientDisconnected, totals: run.totals, freeSpaceChange: nil, logFailed: true,
                    measuredAt: measured, provenance: provenance, recordedAt: acted)
            ],
            approvalRequests: [
                .init(
                    requestID: "request-1", planID: "plan-1", itemCount: 1, estimatedBytes: nil, measuredAt: measured,
                    provenance: provenance, recordedAt: measured)
            ],
            candidates: [
                .init(
                    itemID: "p1-1", rule: "example-cache", label: label, tier: .safe, disposal: .delete,
                    identity: identity(path, redacted: false), modifiedAt: nil, reclaimableBytes: 3_000_000_000,
                    apparentBytes: nil, measuredAt: measured, reason: nil),
                .init(
                    itemID: "p1-2", rule: "old-downloads", label: "Old Downloads item", tier: .review,
                    disposal: .trash, identity: identity(privatePath, redacted: true), modifiedAt: nil,
                    reclaimableBytes: nil, apparentBytes: nil, measuredAt: measured, reason: .dismissed,
                    dismissed: true),
            ],
            skips: [
                .init(
                    runID: "run-1", itemID: "p1-1", rule: "example-cache", label: label, tier: .safe,
                    disposal: .delete, reason: .appRunning, reasonApp: "Example", estimatedBytes: 1_000,
                    measuredAt: measured, recordedAt: acted)
            ],
            dismissals: [
                .init(
                    itemID: "p1-2", rule: "old-downloads", label: "Old Downloads item",
                    identity: identity(privatePath, redacted: true), dismissedAt: acted, provenance: provenance)
            ],
            omittedCount: omitted)
        return adding(try WholeJSON.value(of: session))
    }

    private static func list(client: String? = nil, omitted: Int = 0, corrupt: [String] = []) throws -> JSONValue {
        adding(
            try WholeJSON.value(
                of: CleanSessionList(
                    sessions: [
                        .init(
                            id: id, createdAt: measured, updatedAt: acted, lastOrigin: .app,
                            lastUnverifiedClientName: client, planCount: 2, runCount: 1, candidateCount: 3,
                            skipCount: 0, dismissalCount: 1, latestPreset: .deep, latestMeasuredAt: measured,
                            latestTotals: try totals())
                    ], omittedCount: omitted, corruptSessionIDs: corrupt)))
    }

    /// A field a newer app might add.
    private static func adding(_ value: JSONValue) -> JSONValue {
        guard case .object(var fields) = value else { return value }
        fields["futureField"] = .bool(true)
        return .object(fields)
    }

    // MARK: - Helpers

    private func run(_ arguments: [String], data: JSONValue = .object([:])) async -> (CLIOutcome, FakeClient) {
        let client = FakeClient(data: data)
        return (await run(arguments, client), client)
    }

    private func run(_ arguments: [String], _ client: any IPCConnecting) async -> CLIOutcome {
        await WholeCLI.run(
            arguments: arguments,
            context: CLIContext(
                bundleIdentifier: Flavor.debug.cliBundleIdentifier, supportDirectory: "/nonexistent",
                launcher: FakeLauncher(), makeClient: { _, _ in client }, timing: fastTiming()))
    }

    // MARK: - Routing

    struct Route: Sendable {
        var arguments: [String]
        var method: String
        var params: JSONValue
    }

    static let routes: [Route] = [
        .init(arguments: ["clean", "session"], method: "clean.session.list", params: .object([:])),
        .init(
            arguments: ["clean", "session", id], method: "clean.session.show",
            params: .object(["sessionId": .string(id)])),
        .init(
            arguments: ["clean", "session", "dismiss", id, "--items", "p1-1,p1-2", "--items", "p1-2"],
            method: "clean.session.dismiss",
            params: .object(["sessionId": .string(id), "items": .array([.string("p1-1"), .string("p1-2")])])),
        .init(
            arguments: ["clean", "session", "restore-dismissed", "--items", "p1-2", id],
            method: "clean.session.restoreDismissed",
            params: .object(["sessionId": .string(id), "items": .array([.string("p1-2")])])),
        .init(
            arguments: ["clean", "plan", "--session", "new"], method: "clean.plan",
            params: .object(["preset": .string("balanced"), "session": .string("new")])),
        .init(
            arguments: ["clean", "plan", "--preset", "deep", "--session", id], method: "clean.plan",
            params: .object(["preset": .string("deep"), "session": .string(id)])),
    ]

    @Test(arguments: routes, [true, false])
    func routesOneRequestAndPassesTheReplyThrough(_ route: Route, jsonFirst: Bool) async throws {
        let data = JSONValue.object(["futureField": .bool(true)])
        let (outcome, client) = await run(
            jsonFirst ? ["--json"] + route.arguments : route.arguments + ["--json"], data: data)
        #expect(outcome.exitCode == 0 && outcome.stderr.isEmpty)
        #expect(client.requests.withLock { $0 } == [route.method])
        #expect(client.sent.withLock { $0.map(\.params) } == [route.params])
        let envelope = try #require(jsonObject(outcome.stdout))
        #expect(envelope["schema"] as? String == "whole/v1" && envelope["ok"] as? Bool == true)
        #expect((envelope["data"] as? [String: Any])?["futureField"] as? Bool == true)
    }

    @Test(arguments: [
        ["clean", "session", "new"],
        ["clean", "session", ""],
        ["clean", "session", "0123456"],
        ["clean", "session", "0123456789abcdef0"],
        ["clean", "session", "0123456789AB"],
        ["clean", "session", "../0123456789"],
        ["clean", "session", "0123456\u{202E}9ab"],
        ["clean", "session", id, "extra"],
        ["clean", "session", id, "dismiss", "--items", "p1-1"],
        ["clean", "session", id, "--items", "p1-1"],
        ["clean", "session", "dismiss"],
        ["clean", "session", "dismiss", id],
        ["clean", "session", "dismiss", "--items", "p1-1"],
        ["clean", "session", "dismiss", "nope", "--items", "p1-1"],
        ["clean", "session", "dismiss", id, "--items", ""],
        ["clean", "session", "dismiss", id, "--items", "p1-1,"],
        ["clean", "session", "dismiss", id, "--items", "bad\nid"],
        ["clean", "session", "dismiss", id, "--items", "~/Downloads/taxes.pdf"],
        ["clean", "session", "dismiss", id, "--items", String(repeating: "a", count: 257)],
        ["clean", "session", "dismiss", id, "--items", "p1-1", "--origin", "app"],
        ["clean", "session", "restore-dismissed", id],
        ["clean", "session", "restore-dismissed", id, "--items", "/tmp/x"],
        ["clean", "plan", "--session"],
        ["clean", "plan", "--session", ""],
        ["clean", "plan", "--session", "NEW"],
        ["clean", "plan", "--session", "../../x"],
        ["clean", "plan", "--session", "new", "--last"],
        ["clean", "plan", "--session", id, "--last"],
    ])
    func invalidArgumentsAreUsageWithoutConnecting(_ arguments: [String]) async throws {
        let (outcome, client) = await run(arguments + ["--json"])
        #expect(outcome.exitCode == WholeCLI.usageExitCode && outcome.stderr.isEmpty)
        let error = try #require(jsonObject(outcome.stdout)?["error"] as? [String: Any])
        #expect(error["code"] as? String == "usage")
        #expect(client.connects.withLock { $0 } == 0)
    }

    // MARK: - Errors

    @Test(
        arguments: [
            WholeError.Code.cleanSessionNotFound, .cleanSessionCorrupt, .cleanSessionItemNotFound,
            .cleanSessionInvalidID, .cleanSessionStorageUnavailable, .unsupportedMethod,
        ], routes)
    func appErrorsPassThrough(_ code: WholeError.Code, _ route: Route) async throws {
        let client = FailingSessionClient(.app(WholeError(code, "Session \(Self.id) failed.", hint: "Try again.")))
        let json = await run(route.arguments + ["--json"], client)
        #expect(json.exitCode == 1 && json.stderr.isEmpty)
        let error = try #require(jsonObject(json.stdout)?["error"] as? [String: Any])
        #expect(error["code"] as? String == code.rawValue)
        #expect(error["message"] as? String == "Session \(Self.id) failed.")

        let human = await run(route.arguments, client)
        #expect(human.exitCode == 1 && human.stdout.isEmpty)
        #expect(human.stderr == "Error: Session \(Self.id) failed.\nTry again.\n")
    }

    @Test(arguments: routes.prefix(4))
    func malformedReplyIsAnErrorNeverAnEmptySession(_ route: Route) async {
        let (outcome, _) = await run(route.arguments, data: .object(["unexpected": .bool(true)]))
        #expect(outcome.exitCode == 1 && outcome.stdout.isEmpty)
        #expect(outcome.stderr.hasPrefix("Error: Couldn't read the app's clean session"))
    }

    // MARK: - Human output

    @Test func listShowsCountsMeasuredTimesOmittedAndUnreadable() async throws {
        let (outcome, _) = await run(
            ["clean", "session"], data: try Self.list(client: "agent", omitted: 2, corrupt: ["ffffffffffff"]))
        #expect(outcome.exitCode == 0)
        for text in [
            "Cleanup sessions (1):", Self.id, "2 plans · 1 run · 3 candidates · 0 skips · 1 kept",
            "last from the app, client \"agent\" (unverified)", "Latest plan (Deep): Safe 3.0 GB potential",
            "measured 2026-09-21T14:13:20Z", "2 more sessions left out", "Warning: couldn't read ffffffffffff.",
        ] { #expect(outcome.stdout.contains(text), "Missing \(text) in \(outcome.stdout)") }
    }

    @Test func emptyListNeverHidesUnreadableOrOmittedSessions() throws {
        #expect(CleanSessionText.render(CleanSessionList(sessions: [])).contains("No cleanup sessions. Run"))
        let corrupt = CleanSessionText.render(CleanSessionList(sessions: [], corruptSessionIDs: [Self.id]))
        #expect(corrupt.contains("No cleanup sessions to show.") && corrupt.contains("couldn't read \(Self.id)"))
        let omitted = CleanSessionText.render(CleanSessionList(sessions: [], omittedCount: 1))
        #expect(omitted.contains("No cleanup sessions to show.") && omitted.contains("1 more session left out"))
    }

    @Test func detailShowsEverySectionAndGrantsNothing() async throws {
        let (outcome, _) = await run(["clean", "session", Self.id], data: try Self.detail(omitted: 1))
        #expect(outcome.exitCode == 0)
        for text in [
            "Plans (1):", "plan-1  Deep · from the CLI", "Runs (1):", "run-1  Safe, dry run",
            "would delete 1.2 GB (1 item), skipped 200.0 MB (1 item)", "Stopped: client disconnected",
            "log may be incomplete", "Approval requests (1):", "Candidates (2):",
            "[remembered] 3.0 GB  Example cache  [p1-1]", "Path: /Users/me/Library/Caches/Example",
            "[kept] unknown size  Old Downloads item  [p1-2]", "Skipped (1):", "app running (Example)", "Kept (1):",
            "1 older entry left out", "gives no permission", "whole clean plan --session \(Self.id)",
        ] { #expect(outcome.stdout.contains(text), "Missing \(text) in \(outcome.stdout)") }
    }

    @Test func dismissAndRestoreShowWhatIsKept() async throws {
        let (kept, _) = await run(["clean", "session", "dismiss", Self.id, "--items", "p1-2"], data: try Self.detail())
        #expect(kept.exitCode == 0)
        #expect(kept.stdout.contains("Kept (1):") && kept.stdout.contains("[p1-2]"))
        #expect(!kept.stdout.contains("Candidates"))

        var session = try WholeJSON.decode(CleanSessionDetail.self, from: try Self.detail())
        session.dismissals = []
        let (restored, _) = await run(
            ["clean", "session", "restore-dismissed", Self.id, "--items", "p1-2"],
            data: try WholeJSON.value(of: session))
        #expect(restored.exitCode == 0 && restored.stdout.contains("No items are kept in this session."))
    }

    @Test func redactedPathIsNeverPrintedEvenIfTheReplyHasOne() async throws {
        let data = try Self.detail(privatePath: "/Users/me/Downloads/taxes.pdf")
        for arguments in [["clean", "session", Self.id], ["clean", "session", "dismiss", Self.id, "--items", "p1-2"]] {
            let (outcome, _) = await run(arguments, data: data)
            #expect(outcome.exitCode == 0 && !outcome.stdout.contains("taxes"))
            #expect(outcome.stdout.contains("Path: not shown (private)"))
        }
    }

    @Test func hostileTextIsEscaped() async throws {
        let hostile = "x\u{1B}[2J\u{202E}\n\u{2028}y\\"
        let escaped = #"x\u{1B}[2J\u{202E}\u{A}\u{2028}y\\"#
        let (outcome, _) = await run(
            ["clean", "session", Self.id],
            data: try Self.detail(path: "/" + hostile, label: hostile, client: "a\u{202E}b"))
        #expect(outcome.exitCode == 0)
        #expect(outcome.stdout.contains("Path: /" + escaped))
        #expect(outcome.stdout.contains(escaped + "  [p1-1]"))
        #expect(outcome.stdout.contains(#"client "ab" (unverified)"#))  // Stripped when decoded.
        let (list, _) = await run(["clean", "session"], data: try Self.list(client: "a\u{202E}b", corrupt: [hostile]))
        #expect(list.exitCode == 0 && list.stdout.contains("couldn't read " + escaped))
        #expect(list.stdout.contains(#"client "a\u{202E}b" (unverified)"#))
        for text in [outcome.stdout, list.stdout] {
            for raw in ["\u{1B}", "\u{202E}", "\u{2028}"] { #expect(!text.contains(raw)) }
        }
    }

    @Test func runReportShowsTheSessionItJoined() async throws {
        guard case .object(var fields) = CleanRunCommandTests.sampleDryRun else { return }
        let (without, _) = await run(["clean", "safe", "plan-1"], data: .object(fields))
        #expect(without.exitCode == 0 && !without.stdout.contains("Session"))
        fields["sessionID"] = .string(Self.id)
        let (with, _) = await run(["clean", "safe", "plan-1"], data: .object(fields))
        #expect(with.exitCode == 0 && with.stdout.contains(TextRow.row("Session", Self.id)))
    }

    @Test(arguments: [
        (
            ["clean", "session"],
            ["data.sessions[]", "data.candidates[]", "dismiss", "restore-dismissed", "omittedCount"]
        ),
        (["clean", "session", "dismiss"], ["--items", "data.dismissals[]", "EXAMPLES"]),
        (["clean", "session", "restore-dismissed"], ["--items", "OUTPUT (--json)", "EXAMPLES"]),
        (["clean", "plan"], ["--session"]),
    ])
    func helpDocumentsFieldsAndNeverConnects(_ arguments: [String], _ required: [String]) async {
        let (outcome, client) = await run(arguments + ["--help", "--json"])
        #expect(outcome.exitCode == 0 && outcome.stderr.isEmpty)
        for token in required { #expect(outcome.stdout.contains(token), "Missing \(token)") }
        #expect(client.connects.withLock { $0 } == 0)
    }
}
