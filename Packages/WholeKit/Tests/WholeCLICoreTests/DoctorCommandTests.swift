import Foundation
import Synchronization
import Testing
import WholeKit
import WholeTestSupport

@testable import WholeCLICore

private struct DoctorFiles: DoctorFileSystem {
    static let home = "/fake-home"
    static let app = "/fake-app/Whole.app"
    static let root = app + "/Contents/Resources/Skills"
    // Deliberately includes a skill doctor didn't know about when written.
    static let names = ["whole", "whole-network", "whole-awake", "whole-clean"]
    var kinds: [String: DoctorFileKind] = [:]
    var links: [String: String] = [:]
    var denied: Set<String> = []
    var shipped: [String] = names

    init() {
        kinds[Self.home + "/.claude"] = .directory
        kinds[Self.home + "/.codex"] = .directory
        for name in Self.names {
            kinds[Self.root + "/" + name] = .directory
            for directory in [".claude/skills", ".agents/skills"] {
                let link = Self.home + "/" + directory + "/" + name
                kinds[link] = .symlink
                links[link] = Self.root + "/" + name
            }
        }
    }

    func kind(at path: String) throws -> DoctorFileKind {
        if denied.contains(path) { throw CocoaError(.fileReadNoPermission) }
        return kinds[path] ?? .missing
    }

    func children(at path: String) throws -> [String] {
        if denied.contains(path) { throw CocoaError(.fileReadNoPermission) }
        return path == Self.root ? shipped : []
    }

    func resolvingSymlinks(_ path: String) -> String { links[path] ?? path }
}

private final class DoctorClient: IPCConnecting, IPCSession {
    let connects = Mutex(0)
    let requests = Mutex<[(String, ContinuousClock.Instant)]>([])
    let helloAck: Frame.HelloAck
    let failure: IPCConnectFailure?
    let response: Result<JSONValue, IPCRequestFailure>

    init(
        ack: Frame.HelloAck = .init(protocolVersion: IPCProtocol.version, appVersion: Whole.version, flavor: "debug"),
        failure: IPCConnectFailure? = nil, response: Result<JSONValue, IPCRequestFailure> = .success(doctorStatus())
    ) {
        helloAck = ack
        self.failure = failure
        self.response = response
    }

    func connect(until deadline: ContinuousClock.Instant) async -> Result<any IPCSession, IPCConnectFailure> {
        connects.withLock { $0 += 1 }
        if let failure { return .failure(failure) }
        return .success(self)
    }

    func request(
        _ method: String, params: JSONValue, until deadline: ContinuousClock.Instant,
        onProgress: (@Sendable (JSONValue) -> Void)?
    ) async -> Result<JSONValue, IPCRequestFailure> {
        requests.withLock { $0.append((method, deadline)) }
        return response
    }
}

private func doctorStatus(fda: String = "granted", screen: String? = "denied", login: String = "enabled") -> JSONValue {
    var permissions: [String: JSONValue] = ["fullDiskAccess": .string(fda)]
    if let screen { permissions["screenRecording"] = .string(screen) }
    return .object([
        "app": .object(["launchAtLogin": .string(login)]),
        "permissions": .object(permissions),
        "futureField": .bool(true),
    ])
}

private func doctorContext(
    client: any IPCConnecting = DoctorClient(), files: any DoctorFileSystem = DoctorFiles(),
    launcher: FakeLauncher = FakeLauncher(), flavor: Flavor = .debug
) -> CLIContext {
    CLIContext(
        bundleIdentifier: flavor.cliBundleIdentifier, supportDirectory: "/fake-support", launcher: launcher,
        makeClient: { _, _ in client }, timing: fastTiming(startup: .milliseconds(50)),
        homeDirectory: DoctorFiles.home, doctorFileSystem: files,
        locateApp: { _ in URL(fileURLWithPath: DoctorFiles.app) })
}

private struct DoctorEnvelope: Decodable {
    var schema: String
    var ok: Bool
    var data: Data
    struct Data: Decodable {
        var healthy: Bool
        var checks: [DoctorCheck]

        subscript(_ id: String) -> DoctorCheck? { checks.first { $0.id == id } }
    }
}

private func doctorReport(_ outcome: CLIOutcome) throws -> DoctorEnvelope.Data {
    #expect(outcome.exitCode == 0)
    #expect(outcome.stderr.isEmpty)
    #expect(outcome.stdout.filter { $0 == "\n" }.count == 1)
    let envelope = try WholeJSON.makeDecoder().decode(DoctorEnvelope.self, from: Data(outcome.stdout.utf8))
    #expect(envelope.schema == "whole/v1")
    #expect(envelope.ok)
    let checks = envelope.data.checks
    #expect(Set(checks.map(\.id)).count == checks.count)
    for check in checks {
        #expect(!check.detail.isEmpty)
        if check.state == .ok {
            #expect(check.fix == nil)
        } else {
            #expect(check.fix?.isEmpty == false)
            #expect(check.fix?.contains("\n") == false)
        }
    }
    return envelope.data
}

@Suite struct DoctorCommandTests {
    @Test(arguments: [["doctor", "--json"], ["--json", "doctor"]])
    func reportsDynamicSkillsWithOneStatusRequest(_ arguments: [String]) async throws {
        let client = DoctorClient()
        let launcher = FakeLauncher()
        let outcome = await WholeCLI.run(
            arguments: arguments, context: doctorContext(client: client, launcher: launcher))
        let report = try doctorReport(outcome)
        #expect(report.healthy)
        #expect(report.checks.count == 15)
        #expect(report["screen-recording"]?.state == .ok)
        #expect(report["screen-recording"]?.detail.contains("Not granted") == true)
        #expect(report["skill-codex-whole-awake"]?.state == .ok)
        #expect(report["skill-claude-whole-awake"]?.state == .ok)
        #expect(report["skill-codex-whole-clean"]?.state == .ok)
        #expect(report["skill-claude-whole-clean"]?.state == .ok)
        #expect(client.connects.withLock { $0 } == 1)
        let sent = client.requests.withLock { $0 }
        #expect(sent.map(\.0) == ["status"])
        #expect(sent[0].1 <= .now + .seconds(2))
        #expect(launcher.count == 0)
    }

    @Test func unavailableAppStillReportsEveryLocalSkillAndAllStatusChecks() async throws {
        let client = DoctorClient(failure: .notRunning)
        let launcher = FakeLauncher()
        let began = ContinuousClock.now
        let report = try doctorReport(
            await WholeCLI.run(
                arguments: ["doctor", "--json"], context: doctorContext(client: client, launcher: launcher)))
        #expect(!report.healthy)
        #expect(report["app"]?.state == .failed)
        for id in ["versions", "protocol", "flavor", "full-disk-access", "screen-recording"] {
            #expect(report[id]?.state == .unknown)
        }
        // A Debug build never launches at login, reachable or not.
        #expect(report["launch-at-login"]?.state == .ok)
        #expect(report["skill-codex-whole-clean"]?.state == .ok)
        #expect(report.checks.count == 15)
        #expect(launcher.count == 1)
        #expect(client.requests.withLock { $0.isEmpty })
        #expect(began.duration(to: .now) < .seconds(1))
    }

    @Test func missingAppIsReportData() async throws {
        let launcher = FakeLauncher { _ throws(WholeError) in
            throw WholeError(.appNotFound, "No app", hint: "Reinstall Whole.")
        }
        let report = try doctorReport(
            await WholeCLI.run(
                arguments: ["doctor", "--json"],
                context: doctorContext(client: DoctorClient(failure: .notRunning), launcher: launcher)))
        #expect(report["app"]?.state == .failed)
        #expect(report["app"]?.fix == "Reinstall Whole.")
        #expect(report["skill-claude-whole"]?.state == .ok)
    }

    @Test func deniedSocketNeverLaunchesAndStillInspectsSkills() async throws {
        let launcher = FakeLauncher()
        let report = try doctorReport(
            await WholeCLI.run(
                arguments: ["doctor", "--json"],
                context: doctorContext(client: DoctorClient(failure: .permissionDenied("sandbox")), launcher: launcher))
        )
        #expect(report["app"]?.state == .failed)
        #expect(report["app"]?.fix?.contains("sandbox") == true)
        #expect(report["skill-codex-whole"]?.state == .ok)
        #expect(launcher.count == 0)
    }

    @Test(arguments: ["0.0.1", "9.0.0"])
    func versionSkewWarns(_ version: String) async throws {
        let client = DoctorClient(
            ack: .init(protocolVersion: IPCProtocol.version, appVersion: version, flavor: "debug"))
        let report = try doctorReport(
            await WholeCLI.run(arguments: ["doctor", "--json"], context: doctorContext(client: client)))
        #expect(!report.healthy)
        #expect(report["versions"]?.state == .warning)
        #expect(report["versions"]?.detail.contains(version) == true)
        #expect(report["protocol"]?.state == .ok)
    }

    @Test(arguments: [0, IPCProtocol.version + 1])
    func realIncompatibleHandshakeKeepsVersionsAndSendsNoStatus(_ version: Int) async throws {
        let temp = TempDir()
        var configuration = testConfiguration(flavor: .release)
        configuration.protocolVersion = version
        let calls = Mutex(0)
        let host = try startHost(
            temp.paths,
            handler: ClosureHandler { _, _ in
                calls.withLock { $0 += 1 }
                return .data(doctorStatus())
            }, configuration: configuration)
        defer { host.stop() }
        var context = doctorContext()
        context.supportDirectory = temp.path
        context.makeClient = { IPCClient(paths: $0, flavor: $1) }
        let report = try doctorReport(await WholeCLI.run(arguments: ["doctor", "--json"], context: context))
        #expect(report["app"]?.state == .ok)
        #expect(report["versions"]?.state == .ok)
        #expect(report["protocol"]?.state == .failed)
        #expect(report["protocol"]?.detail.contains("app protocol \(version)") == true)
        #expect(report["flavor"]?.state == .failed)
        #expect(report["flavor"]?.detail == "CLI debug, app release.")
        #expect(report["full-disk-access"]?.state == .unknown)
        #expect(report["launch-at-login"]?.state == .ok)  // A Debug CLI: Debug builds never launch at login.
        #expect(calls.withLock { $0 } == 0)
    }

    @Test func realWrongFlavorIsDiagnosedWithoutSendingStatus() async throws {
        let temp = TempDir()
        let calls = Mutex(0)
        let host = try startHost(
            temp.paths,
            handler: ClosureHandler { _, _ in
                calls.withLock { $0 += 1 }
                return .data(doctorStatus())
            }, configuration: testConfiguration(flavor: .release))
        defer { host.stop() }
        var context = doctorContext()
        context.supportDirectory = temp.path
        context.makeClient = { IPCClient(paths: $0, flavor: $1) }
        let report = try doctorReport(await WholeCLI.run(arguments: ["doctor", "--json"], context: context))
        #expect(report["protocol"]?.state == .ok)
        #expect(report["flavor"]?.state == .failed)
        #expect(calls.withLock { $0 } == 0)
    }

    @Test(arguments: [
        IPCRequestFailure.timedOut, .protocolError("bad frame"), .app(WholeError(.unsupportedMethod, "Old app")),
    ])
    func statusFailureRetainsHandshake(_ failure: IPCRequestFailure) async throws {
        let report = try doctorReport(
            await WholeCLI.run(
                arguments: ["doctor", "--json"],
                context: doctorContext(client: DoctorClient(response: .failure(failure)))))
        #expect(report["app"]?.state == .failed)
        #expect(report["versions"]?.state == .ok)
        #expect(report["protocol"]?.state == .ok)
        #expect(report["full-disk-access"]?.state == .unknown)
        #expect(report["skill-codex-whole"]?.state == .ok)
    }

    @Test(arguments: ["granted", "partial", "denied", "unknown", "future-value"])
    func fullDiskAccessStates(_ value: String) async throws {
        let report = try doctorReport(
            await WholeCLI.run(
                arguments: ["doctor", "--json"],
                context: doctorContext(client: DoctorClient(response: .success(doctorStatus(fda: value))))))
        let expected: DoctorCheck.State =
            value == "granted" ? .ok : (["partial", "denied"].contains(value) ? .warning : .unknown)
        #expect(report["full-disk-access"]?.state == expected)
        #expect(report.healthy == (expected == .ok))
        if expected != .ok { #expect(report["full-disk-access"]?.fix?.contains("Full Disk Access") == true) }
    }

    @Test(arguments: ["enabled", "disabled", "requiresApproval", "unknown", "future-value"])
    func loginStates(_ value: String) async throws {
        let report = try doctorReport(
            await WholeCLI.run(
                arguments: ["doctor", "--json"],
                context: doctorContext(
                    client: DoctorClient(
                        ack: .init(protocolVersion: IPCProtocol.version, appVersion: Whole.version, flavor: "release"),
                        response: .success(doctorStatus(login: value))),
                    flavor: .release)))
        let expected: DoctorCheck.State =
            ["enabled", "disabled"].contains(value) ? .ok : (value == "requiresApproval" ? .warning : .unknown)
        #expect(report["launch-at-login"]?.state == expected)
        // Needing approval may be the user's own choice (turned off in System Settings), so it doesn't make the
        // setup unhealthy; an unreadable state does.
        #expect(report.healthy == (expected != .unknown))
        if expected != .ok { #expect(report["launch-at-login"]?.fix?.contains("Login Items & Extensions") == true) }
    }

    @Test(arguments: ["enabled", "disabled", "requiresApproval", "unknown"])
    func debugBuildsNeverNeedLaunchAtLogin(_ value: String) async throws {
        let report = try doctorReport(
            await WholeCLI.run(
                arguments: ["doctor", "--json"],
                context: doctorContext(client: DoctorClient(response: .success(doctorStatus(login: value))))))
        #expect(report["launch-at-login"]?.state == .ok)
        #expect(report["launch-at-login"]?.fix == nil)
    }

    @Test(arguments: Flavor.allCases)
    func skillLinksAreCheckedAgainstTheReleaseApp(_ flavor: Flavor) {
        let asked = Mutex<[Flavor]>([])
        var context = doctorContext(flavor: flavor)
        context.locateApp = { flavor in
            asked.withLock { $0.append(flavor) }
            return URL(fileURLWithPath: DoctorFiles.app)
        }
        _ = DoctorInstallation.inspect(context: context)
        #expect(asked.withLock { $0 } == [.release])
    }

    @Test(arguments: [nil, "granted", "denied", "unknown", "future-value"])
    func screenRecordingIsAlwaysInformational(_ value: String?) async throws {
        let report = try doctorReport(
            await WholeCLI.run(
                arguments: ["doctor", "--json"],
                context: doctorContext(client: DoctorClient(response: .success(doctorStatus(screen: value))))))
        #expect(report.healthy)
        #expect(report["screen-recording"]?.state == (["granted", "denied"].contains(value ?? "") ? .ok : .unknown))
    }

    @Test func olderOrMalformedStatusDoesntDiscardOtherChecks() async throws {
        let report = try doctorReport(
            await WholeCLI.run(
                arguments: ["doctor", "--json"],
                context: doctorContext(
                    client: DoctorClient(
                        ack: .init(protocolVersion: IPCProtocol.version, appVersion: Whole.version, flavor: "release"),
                        response: .success(.object([:]))), flavor: .release)))
        #expect(report["full-disk-access"]?.state == .unknown)
        #expect(report["launch-at-login"]?.state == .unknown)
        #expect(report["versions"]?.state == .ok)
        #expect(report["skill-claude-whole"]?.state == .ok)
    }

    @Test(arguments: [["doctor", "--help"], ["help", "doctor", "--json"], ["doctor", "--nope", "--json"]])
    func helpAndUsageNeverTouchTheApp(_ arguments: [String]) async {
        let client = DoctorClient()
        let outcome = await WholeCLI.run(arguments: arguments, context: doctorContext(client: client))
        #expect(client.connects.withLock { $0 } == 0)
        if arguments.contains("--nope") {
            #expect(outcome.exitCode == 64)
        } else {
            #expect(outcome.exitCode == 0)
            #expect(outcome.stdout.contains("OUTPUT (--json)"))
            #expect(outcome.stdout.contains("whole doctor --json"))
            #expect(outcome.stdout.contains("data.healthy"))
            #expect(outcome.stdout.contains("Read-only"))
        }
    }

    @Test func humanOutputHasAlignedStatesAndFixesBelowWarnings() async {
        let client = DoctorClient(
            ack: .init(protocolVersion: IPCProtocol.version, appVersion: Whole.version, flavor: "release"),
            response: .success(doctorStatus(fda: "partial", login: "requiresApproval")))
        let outcome = await WholeCLI.run(
            arguments: ["doctor"], context: doctorContext(client: client, flavor: .release))
        #expect(outcome.exitCode == 0)
        #expect(outcome.stderr.isEmpty)
        #expect(outcome.stdout.contains("App                OK       Whole \(Whole.version)"))
        #expect(
            outcome.stdout.contains(
                "Full Disk Access   WARNING  Partially granted.\n                   → Allow Whole in System Settings"
            ))
        #expect(
            outcome.stdout.contains(
                "Launch at login    WARNING  Off: needs approval, or was turned off in System Settings.\n"
                    + "                   →"))
        #expect(!outcome.stdout.contains("\u{1B}"))
    }
}

@Suite struct DoctorInstallationTests {
    @Test func stalledInspectionReturnsUnknownAndDiscardsTheLateResult() async {
        let unblock = DispatchSemaphore(value: 0)
        defer { unblock.signal() }
        var context = doctorContext()
        context.locateApp = { _ in
            _ = unblock.wait(timeout: .now() + 5)
            return URL(fileURLWithPath: DoctorFiles.app)
        }
        let began = ContinuousClock.now
        let checks = await DoctorInstallation.read(
            context: context, on: DispatchQueue(label: "doctor-test.stalled"))
        #expect(began.duration(to: .now) < .seconds(2))
        #expect(checks.count == 1)
        #expect(checks[0].state == .unknown)
        #expect(checks[0].detail.contains("timed out"))
    }

    @Test func missingWrongDanglingAndOccupiedSkillsWarnWithoutHidingOtherSkills() {
        var files = DoctorFiles()
        files.kinds[DoctorFiles.home + "/.agents/skills/whole-clean"] = .missing
        files.links[DoctorFiles.home + "/.claude/skills/whole"] = "/another-app/whole"
        files.links[DoctorFiles.home + "/.agents/skills/whole-network"] = "/missing/whole-network"
        files.kinds[DoctorFiles.home + "/.claude/skills/whole-awake"] = .directory
        let checks = DoctorInstallation.inspect(context: doctorContext(files: files))
        #expect(checks.count == 8)
        #expect(checks.filter { $0.state == .warning }.count == 4)
        #expect(checks.first { $0.id == "skill-codex-whole-clean" }?.fix?.contains("make install") == true)
        #expect(checks.first { $0.id == "skill-claude-whole-awake" }?.fix?.contains("yourself") == true)
    }

    @Test func absentAgentsAreSkippedAndUnrelatedBundleFilesAreIgnored() {
        var files = DoctorFiles()
        files.kinds[DoctorFiles.home + "/.claude"] = .missing
        files.shipped.append("README.md")
        files.kinds[DoctorFiles.root + "/README.md"] = .other
        let checks = DoctorInstallation.inspect(context: doctorContext(files: files))
        #expect(checks.count == 4)
        #expect(checks.allSatisfy { $0.id.hasPrefix("skill-codex-") && $0.state == .ok })
        files.kinds[DoctorFiles.home + "/.codex"] = .missing
        let none = DoctorInstallation.inspect(context: doctorContext(files: files))
        #expect(none.count == 1)
        #expect(none[0].id == "skills")
        #expect(none[0].state == .ok)
    }

    /// Codex, Gemini, Grok and Cursor read the same folder.
    @Test func agentsSharingAFolderAreCheckedOnce() {
        var files = DoctorFiles()
        files.kinds[DoctorFiles.home + "/.claude"] = .missing
        for agent in [".gemini", ".grok", ".cursor"] { files.kinds[DoctorFiles.home + "/" + agent] = .directory }
        #expect(DoctorInstallation.inspect(context: doctorContext(files: files)).count == 4)
        files.kinds[DoctorFiles.home + "/.codex"] = .missing
        let checks = DoctorInstallation.inspect(context: doctorContext(files: files))
        #expect(checks.count == 4)
        #expect(checks.allSatisfy { $0.id.hasPrefix("skill-gemini-") && $0.state == .ok })
    }

    @Test func unreadableBundleAgentHomeAndLinksAreUnknown() {
        var files = DoctorFiles()
        files.denied = [DoctorFiles.home + "/.claude", DoctorFiles.home + "/.agents/skills/whole"]
        let checks = DoctorInstallation.inspect(context: doctorContext(files: files))
        #expect(checks.first { $0.id == "skills-claude" }?.state == .unknown)
        #expect(checks.first { $0.id == "skill-codex-whole" }?.state == .unknown)
        #expect(checks.first { $0.id == "skill-codex-whole-awake" }?.state == .ok)
        files.denied.insert(DoctorFiles.root)
        let bundle = DoctorInstallation.inspect(context: doctorContext(files: files))
        #expect(bundle.count == 1)
        #expect(bundle[0].state == .unknown)
    }

    @Test func missingBundleAndEmptyBundleAreReported() {
        var context = doctorContext()
        context.locateApp = { _ throws(WholeError) in
            throw WholeError(.appNotFound, "No bundle.", hint: "Install Whole.")
        }
        let missing = DoctorInstallation.inspect(context: context)[0]
        #expect(missing.state == .unknown)
        // The error's sentence and hint, never its debug description.
        #expect(missing.detail.hasSuffix(": No bundle.") && !missing.detail.contains("WholeError"))
        #expect(missing.fix == "Install Whole.")
        var files = DoctorFiles()
        files.shipped = []
        #expect(DoctorInstallation.inspect(context: doctorContext(files: files))[0].state == .warning)
    }

    @Test func realSymlinksAndOccupiedFolderInAFakeHomeRemainUntouched() throws {
        let temp = TempDir()
        let fm = FileManager.default
        let app = temp.path + "/Whole.app"
        let root = app + "/Contents/Resources/Skills"
        let home = temp.path + "/home"
        let skill = root + "/whole-new-skill"
        for path in [skill, home + "/.claude/skills", home + "/.codex", home + "/.agents/skills/whole-new-skill"] {
            try fm.createDirectory(atPath: path, withIntermediateDirectories: true)
        }
        let link = home + "/.claude/skills/whole-new-skill"
        try fm.createSymbolicLink(
            atPath: link, withDestinationPath: "../../../Whole.app/Contents/Resources/Skills/whole-new-skill")
        let sentinel = home + "/.agents/skills/whole-new-skill/keep.txt"
        try Data("keep".utf8).write(to: URL(fileURLWithPath: sentinel))
        var context = doctorContext(files: LocalDoctorFileSystem())
        context.homeDirectory = home
        context.locateApp = { _ in URL(fileURLWithPath: app) }
        let checks = DoctorInstallation.inspect(context: context)
        #expect(checks.count == 2)
        #expect(checks[0].state == .ok)
        #expect(checks[1].state == .warning)
        #expect(
            try fm.destinationOfSymbolicLink(atPath: link)
                == "../../../Whole.app/Contents/Resources/Skills/whole-new-skill")
        #expect(try String(contentsOfFile: sentinel, encoding: .utf8) == "keep")
        #expect(try LocalDoctorFileSystem().kind(at: home + "/absent") == .missing)
        let dangling = home + "/dangling"
        try fm.createSymbolicLink(atPath: dangling, withDestinationPath: home + "/absent")
        #expect(try LocalDoctorFileSystem().kind(at: dangling) == .symlink)
    }
}
