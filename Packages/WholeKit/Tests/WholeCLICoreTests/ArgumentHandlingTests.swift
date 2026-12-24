import Foundation
import Testing
import WholeKit
import WholeTestSupport

@testable import WholeCLICore

/// docs/CLI.md "Output and argument rules", row by row, through `WholeCLI.run`.
@Suite struct ArgumentHandlingTests {
    let status: JSONValue = .object([
        "app": .object(["flavor": .string("debug"), "version": .string("0.1.0")]),
        "cpu": .object(["sampledAt": .null, "usagePercent": .null]),
        "permissions": .object(["fullDiskAccess": .string("denied")]),
        "addedByANewerApp": .bool(true),
    ])

    private func run(_ arguments: [String], bundleIdentifier: String? = Flavor.debug.cliBundleIdentifier) async -> (
        CLIOutcome, FakeClient, FakeLauncher
    ) {
        let client = FakeClient(data: status)
        let launcher = FakeLauncher()
        let context = CLIContext(
            bundleIdentifier: bundleIdentifier, supportDirectory: "/nonexistent", launcher: launcher,
            makeClient: { _, _ in client })
        return (await WholeCLI.run(arguments: arguments, context: context), client, launcher)
    }

    @Test(arguments: [["status", "--json"], ["--json", "status"]])
    func jsonInEitherPositionSendsOneRequest(_ arguments: [String]) async throws {
        let (outcome, client, launcher) = await run(arguments)
        #expect(outcome.exitCode == 0)
        #expect(outcome.stderr.isEmpty)
        #expect(outcome.stdout.hasSuffix("}\n"))
        #expect(outcome.stdout.filter { $0 == "\n" }.count == 1)
        let object = try #require(jsonObject(outcome.stdout))
        #expect(object["schema"] as? String == "whole/v1")
        #expect(object["ok"] as? Bool == true)
        let data = try #require(object["data"] as? [String: Any])
        #expect(data["addedByANewerApp"] as? Bool == true)  // The app's data passes through untouched.
        #expect((data["cpu"] as? [String: Any])?["usagePercent"] is NSNull)
        #expect(client.requests.withLock { $0 } == ["status"])
        #expect(launcher.count == 0)
    }

    @Test func humanStatusGoesToStdout() async {
        let (outcome, client, _) = await run(["status"])
        #expect(outcome.exitCode == 0)
        #expect(outcome.stderr.isEmpty)
        #expect(outcome.stdout.contains("CPU                measuring…"))
        #expect(outcome.stdout.contains("Whole Dev 0.1.0"))
        #expect(client.requests.withLock { $0 }.count == 1)
    }

    /// Rows that must not touch the app: no socket attempt, no launch.
    struct OfflineRow: Sendable, CustomTestStringConvertible {
        var arguments: [String]
        var exitCode: Int32
        var output: Output
        enum Output { case textOnStdout, usageEnvelope, textOnStderr }
        var testDescription: String { "whole \(arguments.joined(separator: " "))" }
    }

    static let offlineRows: [OfflineRow] = [
        .init(arguments: ["status", "--nope"], exitCode: 64, output: .textOnStderr),
        .init(arguments: ["status", "--nope", "--json"], exitCode: 64, output: .usageEnvelope),
        .init(arguments: ["--json", "status", "--nope"], exitCode: 64, output: .usageEnvelope),
        .init(arguments: ["teleport", "--json"], exitCode: 64, output: .usageEnvelope),
        .init(arguments: ["teleport"], exitCode: 64, output: .textOnStderr),
        .init(arguments: ["--json"], exitCode: 64, output: .usageEnvelope),
        .init(arguments: [], exitCode: 0, output: .textOnStdout),
        .init(arguments: ["help"], exitCode: 0, output: .textOnStdout),
        .init(arguments: ["help", "status"], exitCode: 0, output: .textOnStdout),
        .init(arguments: ["help", "status", "--json"], exitCode: 0, output: .textOnStdout),
        .init(arguments: ["-h"], exitCode: 0, output: .textOnStdout),
        .init(arguments: ["--help", "--json"], exitCode: 0, output: .textOnStdout),
        .init(arguments: ["status", "--help", "--json"], exitCode: 0, output: .textOnStdout),
        .init(arguments: ["--version"], exitCode: 0, output: .textOnStdout),
        .init(arguments: ["--version", "--json"], exitCode: 0, output: .textOnStdout),
        .init(arguments: ["--generate-completion-script", "zsh"], exitCode: 0, output: .textOnStdout),
        .init(arguments: ["--generate-completion-script", "tcsh"], exitCode: 64, output: .textOnStderr),
        .init(arguments: ["--generate-completion-script", "tcsh", "--json"], exitCode: 64, output: .usageEnvelope),
        // A token after `--` never selects JSON mode.
        .init(arguments: ["status", "--", "--json"], exitCode: 64, output: .textOnStderr),
    ]

    @Test(arguments: offlineRows)
    func offlineRow(_ row: OfflineRow) async throws {
        let (outcome, client, launcher) = await run(row.arguments)
        #expect(outcome.exitCode == row.exitCode)
        switch row.output {
        case .textOnStdout:
            #expect(!outcome.stdout.isEmpty)
            #expect(!outcome.stdout.hasPrefix("{"))
            #expect(outcome.stderr.isEmpty)
        case .textOnStderr:
            #expect(outcome.stdout.isEmpty)
            #expect(outcome.stderr.hasPrefix("Error: "))
        case .usageEnvelope:
            #expect(outcome.stderr.isEmpty)
            let object = try #require(jsonObject(outcome.stdout))
            #expect(object["ok"] as? Bool == false)
            let error = try #require(object["error"] as? [String: Any])
            #expect(error["code"] as? String == "usage")
            #expect(error["message"] is String)
        }
        #expect(client.connects.withLock { $0 } == 0)
        #expect(launcher.count == 0)
    }

    /// Two "clean exit" requests at once: whatever ArgumentParser picks, it's text on stdout with exit 0 and no app.
    @Test func helpAndCompletionScriptTogether() async throws {
        let (outcome, client, launcher) = await run(["--help", "--generate-completion-script", "zsh"])
        #expect(outcome.exitCode == 0)
        #expect(outcome.stderr.isEmpty)
        #expect(!outcome.stdout.isEmpty)
        #expect(jsonObject(outcome.stdout) == nil)
        // ArgumentParser 1.8.2 answers with the completion script, not the help text.
        #expect(outcome.stdout.contains("#compdef whole"))
        #expect(!outcome.stdout.contains("USAGE:"))
        #expect(client.connects.withLock { $0 } == 0)
        #expect(launcher.count == 0)
    }

    @Test func helpListsOnlyExistingCommands() async {
        let (outcome, _, _) = await run(["--help"])
        #expect(outcome.stdout.contains("status"))
        #expect(outcome.stdout.contains("--json"))
        let (statusHelp, _, _) = await run(["status", "--help"])
        #expect(statusHelp.stdout.contains("OUTPUT (--json)"))
        #expect(statusHelp.stdout.contains("data.findings[]"))
        #expect(statusHelp.stdout.contains("data.disk.totalBytes"))
        #expect(statusHelp.stdout.contains("whole status --json"))
        #expect(statusHelp.stdout.contains("read-only"))
    }

    @Test(arguments: [nil, "com.example.other"])
    func unrecognizedBuildIsInternal(_ bundleIdentifier: String?) async throws {
        let (outcome, client, launcher) = await run(["status", "--json"], bundleIdentifier: bundleIdentifier)
        #expect(outcome.exitCode == 1)
        let error = try #require(jsonObject(outcome.stdout)?["error"] as? [String: Any])
        #expect(error["code"] as? String == "internal")
        #expect(client.connects.withLock { $0 } == 0)
        #expect(launcher.count == 0)
    }
}

@Suite struct StatusTextTests {
    @Test func findingsBlockAndCompatibility() throws {
        let old = try WholeJSON.makeDecoder().decode(
            StatusSnapshot.self,
            from: Data(
                #"{"app":{"flavor":"release","version":"1"},"cpu":{"sampledAt":null,"usagePercent":null},"permissions":{"fullDiskAccess":"granted"}}"#
                    .utf8))
        #expect(old.findings == nil)
        let unchanged = StatusText.render(old)
        #expect(
            unchanged
                == "CPU                measuring…\nFull Disk Access   Granted\nLaunch at login    Couldn't check\n\nWhole 1\n"
        )
        var current = old
        current.findings = []
        #expect(StatusText.render(current) == unchanged)
        current.findings = [
            .init(
                id: "memory-pressure", severity: .critical, detail: "Memory is tight.",
                next: "whole sys consumers --resource memory --json"),
            .init(id: "disk-low", severity: .warning, detail: "Disk is low."),
            .init(id: "future", severity: .warning, detail: "A newer app's finding."),
        ]
        #expect(
            StatusText.render(current)
                == "Findings\ncritical: Memory is tight. → whole sys consumers --resource memory --json\nwarning: Disk is low.\n"
                + "warning: A newer app's finding.\n\n"
                + unchanged)
    }

    @Test func rendersDeniedWithTheSettingsPath() {
        let text = StatusText.render(
            StatusSnapshot(
                app: .init(flavor: .debug, version: "0.1.0", launchAtLogin: .unknown),
                cpu: .init(sampledAt: Date(), usagePercent: 12.4),
                permissions: .init(fullDiskAccess: .denied)))
        #expect(
            text == """
                CPU                12%
                Full Disk Access   Not granted
                                   → System Settings › Privacy & Security › Full Disk Access › Whole Dev
                Launch at login    Couldn't check

                Whole Dev 0.1.0

                """)
    }

    @Test func rendersPartialWithTheRootsItCantRead() throws {
        func render(_ roots: [ProtectedRootAccess]?) -> String {
            StatusText.render(
                StatusSnapshot(
                    app: .init(flavor: .release, version: "1.0.0", launchAtLogin: .enabled), cpu: .init(nil),
                    permissions: .init(fullDiskAccess: .partial, protectedRoots: roots)))
        }
        let roots: [ProtectedRootAccess] = [
            .init(name: "Mail", path: "/Users/me/Library/Mail", access: .denied),
            .init(name: "Safari", path: "/Users/me/Library/Safari", access: .readable),
            .init(name: "Messages", path: "/Users/me/Library/Messages", access: .denied),
            .init(name: "Trash", path: "/Users/me/.Trash", access: .unknown),
        ]
        #expect(
            render(roots) == """
                CPU                measuring…
                Full Disk Access   Partial
                                   Not readable: Mail, Messages
                                   → System Settings › Privacy & Security › Full Disk Access › Whole
                Launch at login    On

                Whole 1.0.0

                """)
        // Without the roots (an app that predates them), only the state and the hint.
        #expect(
            render(nil).contains(
                "Full Disk Access   Partial\n                   → System Settings › Privacy & Security › Full Disk Access › Whole\n"
            ))
        // The JSON a newer app sends decodes with its roots.
        let data: JSONValue = .object([
            "app": .object(["flavor": .string("release"), "version": .string("1.0.0")]),
            "cpu": .object(["sampledAt": .null, "usagePercent": .null]),
            "permissions": .object([
                "fullDiskAccess": .string("partial"),
                "protectedRoots": .array([
                    .object([
                        "name": .string("Mail"), "path": .string("/Users/me/Library/Mail"),
                        "access": .string("denied"),
                    ]),
                    .object([
                        "name": .string("Safari"), "path": .string("/Users/me/Library/Safari"),
                        "access": .string("readableSoon"),
                    ]),
                ]),
            ]),
        ])
        let decoded = try WholeJSON.decode(StatusSnapshot.self, from: data)
        #expect(decoded.permissions.protectedRoots?.map(\.access) == [.denied, .unknown])
    }

    @Test func rendersNullCPUAndUnknownAccess() {
        let text = StatusText.render(
            StatusSnapshot(
                app: .init(flavor: .release, version: "1.0.0"), cpu: .init(nil),
                permissions: .init(fullDiskAccess: .unknown)))
        #expect(text.contains("CPU                measuring…\n"))
        #expect(text.contains("Full Disk Access   Couldn't check\n"))
        #expect(text.contains("Launch at login    Couldn't check\n"))
        #expect(text.hasSuffix("Whole 1.0.0\n"))
    }

    @Test func rendersSamplingOnlyWhenPausedOrSlowed() {
        func render(_ sampling: StatusSnapshot.Sampling?) -> String {
            StatusText.render(
                StatusSnapshot(
                    app: .init(flavor: .release, version: "1.0.0"), cpu: .init(nil),
                    permissions: .init(fullDiskAccess: .granted), sampling: sampling))
        }
        #expect(!render(nil).contains("Sampling"))
        #expect(!render(.init(state: .running, intervalSeconds: 3, reasons: [], samples: 9)).contains("Sampling"))
        #expect(
            render(.init(state: .slowed, intervalSeconds: 6, reasons: ["lowPowerMode"], samples: 9)).contains(
                "Sampling           Every 6 s (Low Power Mode)\n"))
        #expect(
            render(
                .init(state: .paused, intervalSeconds: nil, reasons: ["screenLocked", "thermalSerious"], samples: 9)
            )
            .contains("Sampling           Paused (screen locked, Mac is hot)\n"))
        #expect(
            render(.init(state: .unknown, intervalSeconds: 3, reasons: ["solarFlare"], samples: 9)).contains(
                "Sampling           Every 3 s (solarFlare)\n"))
        #expect(
            render(.init(state: .unknown, intervalSeconds: nil, reasons: ["solarFlare"], samples: 9)).contains(
                "Sampling           Unknown (solarFlare)\n"))
        #expect(!render(.init(state: .unknown, intervalSeconds: nil, reasons: [], samples: 9)).contains("Sampling"))
    }

    @Test func rendersLaunchAtLoginStates() {
        func render(_ state: LaunchAtLoginState) -> String {
            StatusText.render(
                StatusSnapshot(
                    app: .init(flavor: .release, version: "1.0.0", launchAtLogin: state), cpu: .init(nil),
                    permissions: .init(fullDiskAccess: .granted)))
        }
        #expect(render(.enabled).contains("Launch at login    On\n"))
        #expect(render(.disabled).contains("Launch at login    Off\n"))
        let settings = "→ System Settings › General › Login Items & Extensions › Whole"
        #expect(
            render(.requiresApproval).contains(
                "Launch at login    Off (needs approval)\n                   \(settings)\n"))
    }
}

@Suite struct QuickCaptureStatusTextTests {
    private func render(_ capture: StatusSnapshot.QuickCapture?, screenRecording: ScreenRecordingAccess?) -> String {
        StatusText.render(
            StatusSnapshot(
                app: .init(flavor: .release, version: "1.0.0", launchAtLogin: .enabled), cpu: .init(nil),
                permissions: .init(fullDiskAccess: .granted, screenRecording: screenRecording),
                quickCapture: capture))
    }

    @Test func showsTheShortcutWhenItsOn() {
        let text = render(.init(enabled: true, shortcut: "⌃⇧⌘O", active: true), screenRecording: .granted)
        #expect(text.contains("Quick capture      On, ⌃⇧⌘O\n"))
        #expect(!text.contains("Screen Recording"))
    }

    @Test func pointsToSettingsWithoutScreenRecording() {
        let text = render(.init(enabled: true, shortcut: "⌃⇧⌘O", active: true), screenRecording: .denied)
        #expect(text.contains("Screen Recording not granted"))
        #expect(text.contains("Screen & System Audio Recording › Whole"))
    }

    @Test func saysWhenTheShortcutCouldntBeRegistered() {
        let text = render(.init(enabled: true, shortcut: "⌃⇧⌘O", active: false), screenRecording: .granted)
        #expect(text.contains("On, but ⌃⇧⌘O couldn’t be registered"))
    }

    @Test func offSaysOffAndNothingAboutThePermission() {
        let text = render(.init(enabled: false, shortcut: "⌃⇧⌘O", active: false), screenRecording: .denied)
        #expect(text.contains("Quick capture      Off\n"))
        #expect(!text.contains("Screen Recording"))
    }

    @Test func anOlderAppHasNoLine() {
        #expect(!render(nil, screenRecording: nil).contains("Quick capture"))
    }

    @Test func encodesTheNewFields() throws {
        let snapshot = StatusSnapshot(
            app: .init(flavor: .release, version: "1.0.0"), cpu: .init(nil),
            permissions: .init(fullDiskAccess: .granted, screenRecording: .denied),
            quickCapture: .init(enabled: true, shortcut: "⌃⇧⌘O", active: true))
        let json = try #require(String(data: try WholeJSON.makeEncoder().encode(snapshot), encoding: .utf8))
        #expect(json.contains(#""quickCapture":{"active":true,"enabled":true,"shortcut":"⌃⇧⌘O"}"#))
        #expect(json.contains(#""screenRecording":"denied""#))
        let decoded = try WholeJSON.decode(StatusSnapshot.self, from: try WholeJSON.value(of: snapshot))
        #expect(decoded == snapshot)
    }
}
