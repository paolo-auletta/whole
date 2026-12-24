import ArgumentParser
import Foundation
import WholeKit

enum CleanSessionIPC {
    static let listMethod = "clean.session.list"
    static let showMethod = "clean.session.show"
    static let dismissMethod = "clean.session.dismiss"
    static let restoreMethod = "clean.session.restoreDismissed"

    /// Session ids are 8 to 16 lowercase hex digits. Anything else (a path, a plan id) never reaches the app.
    static func validateID(_ id: String, _ name: String = "<session-id>") throws {
        let digits = id.utf8
        guard (8...16).contains(digits.count),
            digits.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else {
            throw ValidationError(
                "\(name) must be a session id from whole clean session (8 to 16 lowercase hex digits).")
        }
    }

    static func detail(_ data: JSONValue) throws(WholeError) -> CleanSessionDetail {
        do { return try WholeJSON.decode(CleanSessionDetail.self, from: data) } catch {
            throw WholeError(.internal, "Couldn't read the app's clean session.")
        }
    }
}

/// `whole clean session`. The id is an argument of the default subcommand: on the group itself, ArgumentParser would
/// read `dismiss` as the id.
struct CleanSessionCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "session",
        abstract: "List recent cleanup sessions, or show one.",
        usage: """
            whole clean session [<session-id>] [--json]
            whole clean session dismiss <session-id> --items <item-ids> [--json]
            whole clean session restore-dismissed <session-id> --items <item-ids> [--json]
            """,
        discussion: """
            Starts Whole in the background if needed. Read-only: it scans nothing and creates or updates no session.
            A session remembers the context of a cleanup for 30 days after its last activity. It never carries
            permission to remove anything: acting always needs a new plan. Start one with
            `whole clean plan --session new`.

            Items from a protected folder such as ~/Downloads have no name or path here, only a fixed label.

            OUTPUT (--json), without an id
              data.sessions[]                  Most recently active first
              .id, .createdAt, .updatedAt      Session id and RFC 3339 UTC times
              .lastOrigin                      "app" or "cli", set by Whole
              .lastUnverifiedClientName        Optional name a client gave itself; not verified
              .planCount, .runCount, .candidateCount, .skipCount, .dismissalCount
              .latestPreset, .latestMeasuredAt, .latestTotals   From the latest plan, omitted without one
              data.omittedCount                Sessions left out to fit the reply
              data.corruptSessionIDs[]         Sessions that couldn't be read (never shown as empty)

            OUTPUT (--json), with an id
              data.id, .createdAt, .updatedAt
              data.plans[]                     planID, preset, checkedAt, measuredAt, complete, coverage[], totals,
                                               provenance, recordedAt
              data.runs[]                      runID, planID, command, dryRun, closedGates[], stopped, totals,
                                               freeSpaceChange, logFailed, measuredAt, provenance, recordedAt
              data.approvalRequests[]          requestID, planID, itemCount, estimatedBytes, measuredAt, provenance,
                                               recordedAt (a record, never an approval)
              data.candidates[]                itemID, rule, label, tier, disposal, identity, modifiedAt,
                                               reclaimableBytes, apparentBytes, measuredAt, reason, reasonApp,
                                               dismissed
              data.skips[]                     runID, itemID, rule, label, tier, disposal, reason, reasonApp,
                                               estimatedBytes, measuredAt, recordedAt
              data.dismissals[]                itemID, rule, label, identity, dismissedAt, provenance
              .identity                        device, inode, kind, created time, path and pathRedacted (path is
                                               omitted when redacted)
              data.omittedCount                Entries trimmed from history or omitted to fit the reply

            EXAMPLES
              whole clean session
              whole clean session 0123456789ab --json
              whole clean session dismiss 0123456789ab --items a1b2c3d4-1
            """,
        subcommands: [
            CleanSessionShowCommand.self, CleanSessionDismissCommand.self, CleanSessionRestoreCommand.self,
        ],
        defaultSubcommand: CleanSessionShowCommand.self)

    @OptionGroup var output: OutputOptions
}

/// `whole clean session [<session-id>] [--json]`
struct CleanSessionShowCommand: ParsableCommand, WholeRunnable {
    static let configuration = CommandConfiguration(
        commandName: "show", abstract: "List recent cleanup sessions, or show one.",
        discussion: "The same as `whole clean session [<session-id>]`. See `whole clean session --help` for its output."
    )

    @Argument(help: "A session id. Without it, recent sessions are listed.")
    var sessionId: String?

    @OptionGroup var output: OutputOptions

    func validate() throws {
        if let sessionId { try CleanSessionIPC.validateID(sessionId) }
    }

    func execute(in context: CLIContext, flavor: Flavor) async throws(WholeError) -> CommandOutput {
        let link = AppLink(context: context, flavor: flavor)
        if let sessionId {
            let data = try await link.request(
                CleanSessionIPC.showMethod, params: .object(["sessionId": .string(sessionId)]))
            return CommandOutput(data: data) { () throws(WholeError) -> String in
                CleanSessionText.render(try CleanSessionIPC.detail(data))
            }
        }
        let data = try await link.request(CleanSessionIPC.listMethod, params: .object([:]))
        return CommandOutput(data: data) { () throws(WholeError) -> String in
            do { return CleanSessionText.render(try WholeJSON.decode(CleanSessionList.self, from: data)) } catch {
                throw WholeError(.internal, "Couldn't read the app's clean sessions.")
            }
        }
    }
}

/// The arguments `dismiss` and `restore-dismissed` share.
struct CleanSessionItemOptions: ParsableArguments {
    @Argument(help: "A session id from whole clean session.")
    var sessionId: String

    @Option(parsing: .singleValue, help: "Item ids from the session (comma-separated or repeatable).")
    var items: [String]

    @OptionGroup var output: OutputOptions

    func validate() throws {
        try CleanSessionIPC.validateID(sessionId)
        _ = try CleanRunOptions.parseItemIDs(items, option: "--items")
    }

    func run(_ method: String, in context: CLIContext, flavor: Flavor) async throws(WholeError) -> CommandOutput {
        let ids: [String]
        do { ids = try CleanRunOptions.parseItemIDs(items, option: "--items") } catch {
            throw CLIErrors.usage(String(describing: error))
        }
        let data = try await AppLink(context: context, flavor: flavor).request(
            method,
            params: .object(["sessionId": .string(sessionId), "items": .array(ids.map(JSONValue.string))]))
        return CommandOutput(data: data) { () throws(WholeError) -> String in
            CleanSessionText.renderKept(try CleanSessionIPC.detail(data))
        }
    }
}

/// `whole clean session dismiss <session-id> --items <ids> [--json]`
struct CleanSessionDismissCommand: ParsableCommand, WholeRunnable {
    static let configuration = CommandConfiguration(
        commandName: "dismiss",
        abstract: "Keep items: later plans of the session don't select them.",
        discussion: """
            Starts Whole in the background if needed. Works after the plan has expired and scans nothing: item ids are
            the session's candidates. An unknown id is an error and changes nothing. A kept item also protects the
            folders that contain it, and it counts at once, even for a live plan. If the item is replaced by another
            one, it's offered again.

            OUTPUT (--json)
              Same shape as `whole clean session <session-id> --json`; see data.dismissals[] and
              data.candidates[].dismissed

            EXAMPLES
              whole clean session dismiss 0123456789ab --items a1b2c3d4-1
              whole clean session dismiss 0123456789ab --items a1b2c3d4-1,a1b2c3d4-2 --json
            """)

    @OptionGroup var options: CleanSessionItemOptions

    func execute(in context: CLIContext, flavor: Flavor) async throws(WholeError) -> CommandOutput {
        try await options.run(CleanSessionIPC.dismissMethod, in: context, flavor: flavor)
    }
}

/// `whole clean session restore-dismissed <session-id> --items <ids> [--json]`
struct CleanSessionRestoreCommand: ParsableCommand, WholeRunnable {
    static let configuration = CommandConfiguration(
        commandName: "restore-dismissed",
        abstract: "Stop keeping items, so later plans can offer them again.",
        discussion: """
            Starts Whole in the background if needed. Removes dismissals only: it ticks, approves and removes nothing.
            An id that isn't dismissed in the session is an error and changes nothing.

            OUTPUT (--json)
              Same shape as `whole clean session <session-id> --json`

            EXAMPLES
              whole clean session restore-dismissed 0123456789ab --items a1b2c3d4-1 --json
            """)

    @OptionGroup var options: CleanSessionItemOptions

    func execute(in context: CLIContext, flavor: Flavor) async throws(WholeError) -> CommandOutput {
        try await options.run(CleanSessionIPC.restoreMethod, in: context, flavor: flavor)
    }
}
