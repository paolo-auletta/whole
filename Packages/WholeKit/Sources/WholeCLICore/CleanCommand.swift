import ArgumentParser
import Foundation
import WholeKit

struct CleanCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "clean", abstract: "Plan, run, and inspect cleanups, rules, and history.",
        subcommands: [
            CleanPlanCommand.self, CleanShowCommand.self, CleanSafeCommand.self, CleanApplyCommand.self,
            CleanSessionCommand.self, CleanReceiptCommand.self, CleanRulesCommand.self, CleanLogCommand.self,
        ])
    @OptionGroup var output: OutputOptions
}

struct CleanRulesCommand: ParsableCommand, WholeRunnable {
    static let configuration = CommandConfiguration(
        commandName: "rules", abstract: "List what Whole's cleaning rules match, and why.",
        discussion: """
            Starts Whole in the background if needed. Read-only and static: it lists the rules shipped with the app.
            It looks in no user folder, runs no tool and doesn't say what is on this Mac.

            OUTPUT (--json)
              data.catalogVersion            Version of the rule format
              data.rules[]                   In catalog order
              .id, .name                     Stable rule id and display name
              .group                         id, name and SF Symbol
              .tier                          "safe" or "review"
              .disposal                      "delete", "trash" or "reportOnly" (information, Whole never acts)
              .regenerates                   Whether the app or tool makes the data again
              .source                        "paths", "folderTotal", "unavailableSimulators",
                                             "simulatorRuntimes", "trashTotal" or "docker"
              .templates[]                   Literal paths; a {placeholder} is one folder name of a known form
              .privateNames                  Matches are names of the user's own protected items
              .guards                        processes[], nothingRunningInside; minimumAgeDays, keepNewest if set
              .explanation                   why, afterRemoval, unknown; for reportOnly also whyNotActing,
                                             guidance and commands[] (for the user, never run by Whole)
              Treat an unknown tier, disposal or source as not removable.

            EXAMPLES
              whole clean rules
              whole clean rules --json
            """)

    @OptionGroup var output: OutputOptions

    func execute(in context: CLIContext, flavor: Flavor) async throws(WholeError) -> CommandOutput {
        let data = try await AppLink(context: context, flavor: flavor).request(
            CleanRulesService.method, params: .object([:]))
        return CommandOutput(data: data) { () throws(WholeError) -> String in
            do { return CleanRulesText.render(try WholeJSON.decode(CleanRulesReply.self, from: data)) } catch {
                throw WholeError(.internal, "Couldn't read the app's cleaning rules.")
            }
        }
    }
}

enum CleanRulesText {
    static func render(_ reply: CleanRulesReply) -> String {
        guard !reply.rules.isEmpty else { return "No cleaning rules.\n" }
        return reply.rules.map { rule in
            let explanation = rule.explanation
            var lines = ["\(rule.name)  [\(rule.id)]", "  " + kind(rule)]
            func add(_ label: String, _ text: String) {
                lines.append("  " + label.padding(toLength: 11, withPad: " ", startingAt: 0) + text)
            }
            switch rule.source {
            case "unavailableSimulators": add("Matches", "Simulators Xcode reports as unavailable")
            case "simulatorRuntimes": add("Matches", "Simulator system versions Xcode installed")
            case "trashTotal": add("Matches", "The Trash, as one total")
            case "docker": add("Matches", "Docker's build cache and unused images, without their size")
            default: break
            }
            for (index, template) in rule.templates.enumerated() {
                add(index == 0 ? "Matches" : "", CleanRulesReply.readable(template))
            }
            add("Why", explanation.why)
            add("After", explanation.afterRemoval)
            add("Unknown", explanation.unknown)
            let guards = guards(rule.guards)
            if !guards.isEmpty { add("Only if", guards.joined(separator: "; ")) }
            if let reason = explanation.whyNotActing { add("No action", reason) }
            if let guidance = explanation.guidance { add("By hand", guidance) }
            for command in explanation.commands ?? [] { add("", command) }
            return lines.map(CleanLogText.safe).joined(separator: "\n")
        }.joined(separator: "\n\n") + "\n"
    }

    private static func kind(_ rule: CleanRulesReply.Rule) -> String {
        let regenerates = rule.regenerates ? "comes back when needed" : "doesn't come back"
        return switch (rule.tier, rule.disposal) {
        case ("safe", "delete"): "Safe: can be deleted, \(regenerates)"
        case ("review", "trash"): "Review: can go to the Trash if you approve it, \(regenerates)"
        case ("review", "reportOnly"): "Information only: Whole never removes it, \(regenerates)"
        default: "\(rule.tier), \(rule.disposal): update the whole command to read this rule"
        }
    }

    private static func guards(_ guards: CleanRulesReply.Guards) -> [String] {
        var apps: [String] = []
        for process in guards.processes where !apps.contains(process.app) { apps.append(process.app) }
        var text: [String] = []
        if !apps.isEmpty { text.append("not running: " + apps.joined(separator: ", ")) }
        if guards.nothingRunningInside { text.append("no app is running from inside it") }
        if let days = guards.minimumAgeDays { text.append("unchanged for \(days) \(days == 1 ? "day" : "days")") }
        if let count = guards.keepNewest { text.append("not among the newest \(count) for its system") }
        return text
    }
}

struct CleanLogCommand: ParsableCommand, WholeRunnable {
    static let configuration = CommandConfiguration(
        commandName: "log", abstract: "Read recorded cleaning outcomes and run totals.",
        discussion: """
            Starts Whole in the background if needed. Read-only. Reads retained log entries through the app.
            The log retains two segments of at most 512 KiB each. A run interrupted by a crash may lack totals.
            Filtering selects entries with the exact plan id. Mixed-plan run totals have no plan id.

            OUTPUT (--json)
              data.skippedLines              Corrupt completed lines skipped across retained segments
              data.entries[]                 Retained entries, oldest first
              .recordedAt, .runID, .kind      RFC 3339 UTC time, run id, "start", "item" or "run"
              .itemCount                     Planned items or discovered recovery records/objects
              .planID, .rule, .path           Optional caller metadata and rule-produced item path
              .itemID                        The plan's id for the item
              .label                         Fixed text instead of .path and .location for a private item
              .dryRun, .origin               On "start" and "run": whether nothing could be touched; "app" or "cli"
              .operationID                   Optional recovery record id for staged or recovered items
              .estimatedBytes                Item's planned reclaimable-byte estimate, omitted when unknown
              .outcome, .reason, .location    Result, reason, current recovery location when known
              .totals                        Run counts by outcome, deletedBytes, trashedBytes,
                                             skippedBytes, failedBytes, conflictBytes,
                                             freeSpaceChange (measured bytes, null if unreadable or dry),
                                             unknownSizeItems (in no byte sum)

            EXAMPLES
              whole clean log
              whole clean log --plan example-id --json
            """)

    @Option(help: "Show entries for this exact plan id.") var plan: String?
    @OptionGroup var output: OutputOptions

    func validate() throws {
        if let plan, !CleanLogService.validPlanID(plan) {
            throw ValidationError("--plan must be a nonempty id of at most 256 bytes without controls.")
        }
    }

    func execute(in context: CLIContext, flavor: Flavor) async throws(WholeError) -> CommandOutput {
        let params: JSONValue = .object(plan.map { ["plan": .string($0)] } ?? [:])
        let data = try await AppLink(context: context, flavor: flavor).request(CleanLogService.method, params: params)
        return CommandOutput(data: data) { () throws(WholeError) -> String in
            do { return CleanLogText.render(try WholeJSON.decode(OperationsLogSnapshot.self, from: data)) } catch {
                throw WholeError(.internal, "Couldn't read the app's operations log.")
            }
        }
    }
}

enum CleanLogText {
    static func safe(_ text: String) -> String {
        text.unicodeScalars.map { scalar in
            CharacterSet.controlCharacters.contains(scalar) || scalar.properties.generalCategory == .format
                ? "\\u{\(String(scalar.value, radix: 16).uppercased())}" : String(scalar)
        }.joined()
    }

    static func render(_ snapshot: OperationsLogSnapshot) -> String {
        let warning =
            snapshot.skippedLines == 0
            ? "" : "Skipped \(snapshot.skippedLines) corrupt log \(snapshot.skippedLines == 1 ? "line" : "lines").\n"
        guard !snapshot.entries.isEmpty else { return warning + "No recorded cleaning operations.\n" }
        let date = ISO8601DateFormatter()
        let bytes = DiskFormat.bytes
        return warning
            + snapshot.entries.map { entry in
                var text = date.string(from: entry.recordedAt) + "  "
                if entry.kind == "start" {
                    text += "Run \(safe(entry.runID)) started"
                    if let count = entry.itemCount { text += ": \(count) items" }
                } else if let totals = entry.totals {
                    text +=
                        "Run \(safe(entry.runID)): \(bytes(totals.deletedBytes)) estimated deleted, \(bytes(totals.trashedBytes)) trashed"
                    text +=
                        ", \(bytes(totals.skippedBytes)) skipped, \(bytes(totals.failedBytes)) failed, \(bytes(totals.conflictBytes)) conflict"
                    text +=
                        "; free-space change \(totals.freeSpaceChange.map { ($0 < 0 ? "-" : "") + bytes($0.magnitude) } ?? "unknown")"
                    if !totals.counts.isEmpty {
                        text +=
                            "; "
                            + totals.counts.keys.sorted().map { "\(safe($0)) \(totals.counts[$0]!)" }.joined(
                                separator: ", ")
                    }
                } else {
                    text += safe(entry.outcome ?? "unknown") + "  " + safe(entry.path ?? entry.label ?? "Path omitted")
                    text += "  " + (entry.estimatedBytes.map { bytes($0) + " estimated" } ?? "unknown size")
                    if let reason = entry.reason { text += "  " + safe(reason) }
                    if let location = entry.location { text += "  Location: " + safe(location) }
                }
                if let plan = entry.planID { text += "  Plan: " + safe(plan) }
                if let rule = entry.rule { text += "  Rule: " + safe(rule) }
                return text
            }.joined(separator: "\n") + "\n"
    }
}
