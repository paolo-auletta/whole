import ArgumentParser
import Foundation
import WholeKit

enum CleanRunIPC {
    static let safeMethod = "clean.safe"
    static let applyMethod = "clean.apply"
    /// Bounded client timeout for `clean.safe` and `clean.apply`.
    static let runTimeout: Duration = .seconds(300)
}

/// Shared selection options and execution helper for `whole clean safe` and `whole clean apply`.
/// Never accepts paths or approval flags (approvals arrive in #111).
struct CleanRunOptions: ParsableArguments {
    @Argument(help: "A live plan id from whole clean plan.")
    var planId: String

    @Option(parsing: .singleValue, help: "Only run these plan item ids (comma-separated or repeatable).")
    var only: [String] = []

    @Option(parsing: .singleValue, help: "Skip these plan item ids (comma-separated or repeatable).")
    var exclude: [String] = []

    @OptionGroup var output: OutputOptions

    private static func looksLikePath(_ id: String) -> Bool {
        id.contains("/") || id.contains("\\") || id.hasPrefix("~") || id == "." || id == ".."
    }

    func validate() throws {
        if Self.looksLikePath(planId) {
            throw ValidationError("Expected a plan id, not a path.")
        }
        guard CleanLogService.validPlanID(planId) else {
            throw ValidationError("<plan-id> must be a nonempty id of at most 256 bytes without controls.")
        }
        _ = try Self.parseItemIDs(only, option: "--only")
        _ = try Self.parseItemIDs(exclude, option: "--exclude")
    }

    func params() throws(WholeError) -> JSONValue {
        var fields: [String: JSONValue] = ["planId": .string(planId)]
        do {
            if !only.isEmpty {
                let ids = try Self.parseItemIDs(only, option: "--only")
                fields["only"] = .array(ids.map(JSONValue.string))
            }
            if !exclude.isEmpty {
                let ids = try Self.parseItemIDs(exclude, option: "--exclude")
                fields["exclude"] = .array(ids.map(JSONValue.string))
            }
        } catch {
            throw CLIErrors.usage(error.localizedDescription)
        }
        return .object(fields)
    }

    func run(method: String, in context: CLIContext, flavor: Flavor) async throws(WholeError) -> CommandOutput {
        let requestParams = try params()
        var onProgress: (@Sendable (JSONValue) -> Void)?
        if let statusLine = context.statusLine {
            onProgress = { data in
                guard let progress = try? WholeJSON.decode(CleanRunProgress.self, from: data) else { return }
                statusLine(CleanRunText.progress(progress))
            }
        }
        defer { context.statusLine?("") }

        let data = try await AppLink(context: context, flavor: flavor).request(
            method, params: requestParams, timeout: CleanRunIPC.runTimeout, onProgress: onProgress)
        var fields: [String: JSONValue] = [:]
        if case .object(let object) = data { fields = object }
        // Read apart from the result, so that no form of it can cost the report of what the run did.
        let receiptError = CleanRunText.receiptError(fields.removeValue(forKey: "receiptError"))
        let result: CleanRunResult
        do {
            result = try WholeJSON.decode(CleanRunResult.self, from: .object(fields))
        } catch {
            throw WholeError(.internal, "Couldn't read the app's clean run result.")
        }
        let exitCode: Int32 = result.succeeded ? 0 : 1
        func id(_ name: String) -> String? {
            guard case .string(let id)? = fields[name] else { return nil }
            return id
        }
        let (sessionID, receiptID) = (id("sessionID"), id("receiptID"))
        return CommandOutput(data: data, exitCode: exitCode) {
            CleanRunText.render(result, sessionID: sessionID, receiptID: receiptID, receiptError: receiptError)
        }
    }

    static func parseItemIDs(_ rawValues: [String], option: String) throws -> [String] {
        var seen: Set<String> = []
        var parsed: [String] = []
        for raw in rawValues {
            for part in raw.split(separator: ",", omittingEmptySubsequences: false) {
                let id = String(part)
                guard CleanLogService.validPlanID(id) else {
                    throw ValidationError(
                        "\(option) must contain nonempty item ids of at most 256 bytes without controls.")
                }
                if looksLikePath(id) {
                    throw ValidationError("\(option) takes plan item ids, not paths.")
                }
                if seen.insert(id).inserted {
                    parsed.append(id)
                }
            }
        }
        return parsed
    }
}

/// `whole clean safe <plan-id> [--only <ids>] [--exclude <ids>] [--json]`
struct CleanSafeCommand: ParsableCommand, WholeRunnable {
    static let configuration = CommandConfiguration(
        commandName: "safe",
        abstract: "Run only the selected Safe items from a live cleanup plan.",
        discussion: """
            Starts Whole in the background if needed. Uses up the live plan in one step and re-validates every
            selected Safe (truly regenerable, delete) item right before touching it. Never rescans and never
            accepts file paths. Review and report-only items are never touched by `safe`.

            Release permanently deletes eligible Safe items. It never quits apps. Dry runs only report what
            would be deleted. Progress appears on stderr in a terminal. Ctrl-C stops after the current item.

            Exit status is 0 for dry runs, empty selections, or live runs that remove at least one item; 1 for
            refusals or live runs that had items and removed none; 64 for usage errors.

            OUTPUT (--json)
              data.runID, data.planID         Operations log run id and plan id
              data.sessionID                  Optional cleanup session the run joined or started
              data.receiptID                  Optional receipt of the run, for `whole clean receipt <id>`
              data.receiptError               Optional: why the receipt is missing or incomplete
              data.command, data.origin       "safe" and "cli"
              data.dryRun, data.closedGates[] True when a required gate is off ("safeDeletion", "reviewTrash")
              data.stopped                    Reason remaining items were skipped, if stopped early
              data.items[]                    id, rule, label (fixed text, no paths), tier, disposal, outcome,
                                              reason, reasonApp, estimatedBytes (null when unknown)
              data.totals                     deleted, trashed, wouldDelete, wouldTrash, skipped, failed,
                                              conflict — each {bytes, items, unknownSizeItems}
              data.freeSpaceChange            Measured volume free-space delta in bytes, or null (always null dry)
              data.logFailed                  True if the operations log could not be written in full
              data.recovery                   Optional {runID, restored, conflicts} from pre-run recovery

            EXAMPLES
              whole clean safe a1b2c3d4-e5f6-4789-abcd-ef0123456789
              whole clean safe a1b2c3d4-e5f6-4789-abcd-ef0123456789 --only a1b2c3d4-1,a1b2c3d4-2 --json
              whole clean safe a1b2c3d4-e5f6-4789-abcd-ef0123456789 --exclude a1b2c3d4-3 --json
            """
    )

    @OptionGroup var options: CleanRunOptions

    func validate() throws {
        try options.validate()
    }

    func execute(in context: CLIContext, flavor: Flavor) async throws(WholeError) -> CommandOutput {
        try await options.run(method: CleanRunIPC.safeMethod, in: context, flavor: flavor)
    }
}

/// `whole clean apply <plan-id> [--only <ids>] [--exclude <ids>] [--json]`
struct CleanApplyCommand: ParsableCommand, WholeRunnable {
    static let configuration = CommandConfiguration(
        commandName: "apply",
        abstract: "Apply a live cleanup plan or a narrowed subset of its selected items.",
        discussion: """
            Starts Whole in the background if needed. Uses up the live plan in one step and re-validates every
            selected item right before touching it. Never rescans and never accepts file paths.

            Safe-only selections run without approval. Any selection that includes Review items is refused with
            `approval-required` (approvals are not built yet), leaving the plan usable. Report-only items are
            never selectable. Release permanently deletes eligible Safe items. It never quits apps. Dry runs
            only report what would be deleted. Progress appears on stderr in a terminal. Ctrl-C stops after
            the current item.

            Exit status is 0 for dry runs, empty selections, or live runs that remove at least one item; 1 for
            refusals or live runs that had items and removed none; 64 for usage errors.

            OUTPUT (--json)
              data.runID, data.planID         Operations log run id and plan id
              data.sessionID                  Optional cleanup session the run joined or started
              data.receiptID                  Optional receipt of the run, for `whole clean receipt <id>`
              data.receiptError               Optional: why the receipt is missing or incomplete
              data.command, data.origin       "apply" and "cli"
              data.dryRun, data.closedGates[] True when a required gate is off ("safeDeletion", "reviewTrash")
              data.stopped                    Reason remaining items were skipped, if stopped early
              data.items[]                    id, rule, label (fixed text, no paths), tier, disposal, outcome,
                                              reason, reasonApp, estimatedBytes (null when unknown)
              data.totals                     deleted, trashed, wouldDelete, wouldTrash, skipped, failed,
                                              conflict — each {bytes, items, unknownSizeItems}
              data.freeSpaceChange            Measured volume free-space delta in bytes, or null (always null dry)
              data.logFailed                  True if the operations log could not be written in full
              data.recovery                   Optional {runID, restored, conflicts} from pre-run recovery

            EXAMPLES
              whole clean apply a1b2c3d4-e5f6-4789-abcd-ef0123456789
              whole clean apply a1b2c3d4-e5f6-4789-abcd-ef0123456789 --only a1b2c3d4-1 --json
              whole clean apply a1b2c3d4-e5f6-4789-abcd-ef0123456789 --exclude a1b2c3d4-2 --json
            """
    )

    @OptionGroup var options: CleanRunOptions

    func validate() throws {
        try options.validate()
    }

    func execute(in context: CLIContext, flavor: Flavor) async throws(WholeError) -> CommandOutput {
        try await options.run(method: CleanRunIPC.applyMethod, in: context, flavor: flavor)
    }
}
