import ArgumentParser
import Synchronization
import WholeKit

struct DoctorCommand: ParsableCommand, WholeRunnable {
    static let configuration = CommandConfiguration(
        commandName: "doctor",
        abstract: "Check Whole's connection, versions, permissions, login item and agent skill links.",
        discussion: """
            Starts Whole in the background if needed. Read-only: inspects the handshake, requests status once
            and reads skill links. Never repairs links, changes settings or asks for permissions.
            Reports what it can even if the app can't be reached. It waits at most 3 seconds for the app
            to connect, then at most 2 more for status; skill inspection runs alongside them with a 1-second limit.

            A produced report exits 0 even when it finds problems: check data.healthy and each check's state.
            Screen Recording is informational; only quick capture needs it. Disabled launch at login is OK,
            and so is any reading from a Debug build, which never launches at login.
            Skills are listed from the installed Release app, whose skills `make install` links, even
            for a Debug CLI. Checks the installer's default agent folders.

            OUTPUT (--json)
              data.healthy          All checks are "ok", except Screen Recording and a
                                    launch at login that needs approval (informational)
              data.checks[]         One row per check, including each shipped skill
                                    for each configured agent
                id                  Stable kebab-case identifier
                state               "ok", "warning", "failed" or "unknown";
                                    extensible, treat new values as "unknown"
                detail              Short human explanation
                fix                 One-line next step; omitted when state is "ok"

            EXAMPLES
              whole doctor
              whole doctor --json
            """
    )

    @OptionGroup var output: OutputOptions

    func execute(in context: CLIContext, flavor: Flavor) async throws(WholeError) -> CommandOutput {
        async let installation = DoctorInstallation.read(context: context)
        var bounded = context
        bounded.timing.startup = min(context.timing.startup, .seconds(3))
        bounded.timing.request = min(context.timing.request, .seconds(2))
        let handshake = Mutex<Frame.HelloAck?>(nil)
        let link = AppLink(
            context: bounded, flavor: flavor, observeHandshake: { ack in handshake.withLock { $0 = ack } })
        var data: JSONValue?
        var failure: WholeError?
        do {
            let session = try await link.connect()
            switch await session.request(
                StatusService.method, params: .object([:]), until: .now + bounded.timing.request)
            {
            case .success(let value): data = value
            case .failure(.timedOut): failure = CLIErrors.timeout(flavor)
            case .failure(.protocolError(let detail)): failure = CLIErrors.ipcError(flavor, detail)
            case .failure(.app(let error)): failure = error
            }
        } catch {
            failure = error
        }
        let ack = handshake.withLock { $0 }
        var checks = DoctorChecks.handshake(ack, flavor: flavor, error: failure)
        // A compatible handshake followed by a failed status request still reports the handshake's version/flavor.
        if let ack, ack.protocolVersion == IPCProtocol.version, ack.flavor == flavor.rawValue, let failure {
            checks[0] = DoctorCheck(
                "app", .failed, failure.message, fix: failure.hint ?? "Reopen \(flavor.displayName).")
        }
        checks += DoctorChecks.status(data, flavor: flavor, error: failure)
        checks += await installation
        let report = DoctorReport(checks: checks)
        do {
            return CommandOutput(data: try WholeJSON.value(of: report)) { DoctorText.render(report) }
        } catch {
            throw WholeError(.internal, "Couldn't encode the doctor report: \(error)")
        }
    }
}
