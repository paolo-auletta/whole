import ArgumentParser
import Foundation
import WholeKit

extension CleanPreset: ExpressibleByArgument {}

enum CleanPlanIPC {
    static let planMethod = "clean.plan"
    static let lastMethod = "clean.plan.last"
    static let showMethod = "clean.show"
    /// Finite client timeout for `clean.plan` (pending server-side scan budget alignment).
    static let planTimeout: Duration = .seconds(120)
}

/// `whole clean plan [--preset light|balanced|deep] [--session new|<id>] [--last] [--json]`
struct CleanPlanCommand: ParsableCommand, WholeRunnable {
    static let configuration = CommandConfiguration(
        commandName: "plan",
        abstract: "Build a read-only cleanup plan, or read the last saved summary.",
        discussion: """
            Starts Whole in the background if needed. Read-only: never prompts for permissions, never removes,
            stages or recovers files, and writes nothing to the operations log.

            Without --last, evaluates every cleaning rule for the chosen preset (default: balanced) and keeps a
            single-use plan in Whole's memory for about 15 minutes. Progress appears on stderr when stderr is a
            terminal; Ctrl-C cancels the scan. With --last, reads the last saved summary for the preset without
            scanning (null if that preset has never been planned).

            --session new starts a cleanup session that remembers this plan's summary and candidates; --session <id>
            joins one. Items kept in that session come back unselected, with reason "dismissed". Without --session no
            session is created or updated. See `whole clean session --help`.

            Presets only tick items; Deep ticks Review items, which still require approval and are never automatic.
            Report-only items (user logs, unavailable simulators, simulator runtimes, Docker, the Trash) are
            informational and never selected. explanation.guidance and explanation.commands say how the user can free
            their space; Whole never runs those commands.

            OUTPUT (--json)
              data.id, data.preset             Plan id (pass to `whole clean show`) and preset
              data.checkedAt, data.expiresAt   RFC 3339 UTC timestamps (~15 min expiry)
              data.sessionID                   Optional cleanup session id (omitted for plain plans)
              data.complete                    True when every rule completed without gaps
              data.coverage[]                  Per-rule rule, name, status, reason, omittedCount, tier, disposal,
                                               and optional blockedReasons[] ({reason, count})
              data.totals.eligible             safeBytes, reviewBytes, safeItems, reviewItems, unknownSizeItems
              data.totals.selected             safeBytes, reviewBytes, estimatedDeletedBytes,
                                               estimatedTrashedBytes, items, unknownSizeItems, groups[]
              data.totals.blocked              bytes, items, unknownSizeItems (not selectable)
              data.totals.reportOnly           bytes, items, unknownSizeItems (never removed)
              data.items[]                     id, target (file or informational), description, group, rule,
                                               source, tier, regenerates, disposal, explanation,
                                               reclaimableBytes, apparentBytes, sizeReason, modifiedAt, count,
                                               selected, authorization, reason, reasonApp, nested[]
              With --last:
              data.preset, data.summary        Last saved CleanPlanSummary (preset, checkedAt, complete,
                                               coverage[], totals) or null

            EXAMPLES
              whole clean plan --preset balanced
              whole clean plan --preset deep --json
              whole clean plan --session new --json
              whole clean plan --last --json
            """
    )

    @Option(help: "Preset that chooses which eligible items are ticked: light, balanced or deep.")
    var preset: CleanPreset = .balanced

    @Flag(help: "Read the last saved summary for the preset without scanning.")
    var last = false

    @Option(help: "Start a cleanup session with new, or join one by its id.")
    var session: String?

    #if DEBUG
        @Flag(help: "Debug only: plan over Whole's generated fixture home instead of the real home.")
        var fixture = false
    #endif

    @OptionGroup var output: OutputOptions

    func validate() throws {
        if let session {
            if last { throw ValidationError("--session cannot be used with --last.") }
            if session != "new" { try CleanSessionIPC.validateID(session, "--session") }
        }
        #if DEBUG
            if fixture && last {
                throw ValidationError("--fixture cannot be used with --last.")
            }
        #endif
    }

    func execute(in context: CLIContext, flavor: Flavor) async throws(WholeError) -> CommandOutput {
        if last {
            let data = try await AppLink(context: context, flavor: flavor).request(
                CleanPlanIPC.lastMethod, params: .object(["preset": .string(preset.rawValue)]))
            return CommandOutput(data: data) { () throws(WholeError) -> String in
                do {
                    return try CleanPlanText.render(last: WholeJSON.decode(CleanPlanLastReply.self, from: data))
                } catch {
                    throw WholeError(.internal, "Couldn't read the app's saved clean summary.")
                }
            }
        }

        var params: [String: JSONValue] = ["preset": .string(preset.rawValue)]
        if let session { params["session"] = .string(session) }
        #if DEBUG
            if fixture { params["fixture"] = .bool(true) }
        #endif

        var onProgress: (@Sendable (JSONValue) -> Void)?
        if let statusLine = context.statusLine {
            onProgress = { data in
                guard let progress = try? WholeJSON.decode(CleanPlanProgress.self, from: data) else { return }
                statusLine(CleanPlanText.progress(progress))
            }
        }
        defer { context.statusLine?("") }

        let data = try await AppLink(context: context, flavor: flavor).request(
            CleanPlanIPC.planMethod, params: .object(params), timeout: CleanPlanIPC.planTimeout,
            onProgress: onProgress)
        return CommandOutput(data: data) { () throws(WholeError) -> String in
            do {
                return try CleanPlanText.render(plan: WholeJSON.decode(CleanPlan.self, from: data))
            } catch {
                throw WholeError(.internal, "Couldn't read the app's clean plan.")
            }
        }
    }
}

/// `whole clean show <plan-id> [--json]`
struct CleanShowCommand: ParsableCommand, WholeRunnable {
    static let configuration = CommandConfiguration(
        commandName: "show",
        abstract: "Show an existing live cleanup plan without rescanning.",
        discussion: """
            Starts Whole in the background if needed. Read-only: reads a live plan from Whole's memory without
            scanning, modifying files, creating a session or writing to the operations log. Plans expire after
            about 15 minutes and are dropped when Whole restarts or once used.

            OUTPUT (--json)
              Same shape as `whole clean plan --json`:
              data.id, data.preset             Plan id and preset
              data.checkedAt, data.expiresAt   RFC 3339 UTC timestamps
              data.complete, data.coverage[]   Overall complete flag and per-rule coverage
              data.totals                      Eligible, selected, blocked and reportOnly totals
              data.items[]                     Planned items with targets, sizes, selection and reasons

            EXAMPLES
              whole clean show plan-0123456789abcdef
              whole clean show plan-0123456789abcdef --json
            """
    )

    @Argument(help: "A plan id from whole clean plan.")
    var planId: String

    @OptionGroup var output: OutputOptions

    func validate() throws {
        guard CleanLogService.validPlanID(planId) else {
            throw ValidationError("<plan-id> must be a nonempty id of at most 256 bytes without controls.")
        }
    }

    func execute(in context: CLIContext, flavor: Flavor) async throws(WholeError) -> CommandOutput {
        let data = try await AppLink(context: context, flavor: flavor).request(
            CleanPlanIPC.showMethod, params: .object(["planId": .string(planId)]))
        return CommandOutput(data: data) { () throws(WholeError) -> String in
            do {
                return try CleanPlanText.render(plan: WholeJSON.decode(CleanPlan.self, from: data))
            } catch {
                throw WholeError(.internal, "Couldn't read the app's clean plan.")
            }
        }
    }
}
