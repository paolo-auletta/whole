import ArgumentParser
import WholeKit

extension ConsumerResource: ExpressibleByArgument {}

/// `whole sys consumers`: the apps and processes using the most of one resource, read now.
struct SysConsumersCommand: ParsableCommand, WholeRunnable {
    static let configuration = CommandConfiguration(
        commandName: "consumers",
        abstract: "Show the apps using the most memory, CPU or GPU, read now.",
        discussion: """
            Starts Whole in the background if needed. Read-only. Helpers count for the app they belong to
            (Chrome's helpers for Chrome). Memory is each app's footprint now; CPU and GPU are measured over
            about half a second, with one fully busy core as 100 %, as Activity Monitor counts. GPU values come
            from the driver's per-app counters, which Apple doesn't document: they're approximate. Another
            user's processes can't be read, so they aren't listed. No paths are reported.

            OUTPUT (--json)
              data.resource                    "memory", "cpu" or "gpu"
              data.sampledAt                   RFC 3339 UTC
              data.windowMs                    CPU and GPU: milliseconds measured
              data.approximate                 true for GPU
              data.consumers[].name            The app's name, or the process's
              data.consumers[].kind            "app" or "process"
              data.consumers[].bundleId        Apps only
              data.consumers[].pid             The app's own process
              data.consumers[].processes       Processes counted together
              data.consumers[].memoryBytes     Also cpuPercent, gpuPercent: the
                                               resource's value
              data.consumers[].quittable       Whether whole sys quit plan accepts it

            EXAMPLES
              whole sys consumers
              whole sys consumers --resource cpu --json
            """
    )

    @Option(help: "What to rank by: memory, cpu or gpu.")
    var resource: ConsumerResource = .memory

    @OptionGroup var output: OutputOptions

    func execute(in context: CLIContext, flavor: Flavor) async throws(WholeError) -> CommandOutput {
        let data = try await AppLink(context: context, flavor: flavor).request(
            ConsumersService.method, params: .object(["resource": .string(resource.rawValue)]))
        return CommandOutput(data: data) { () throws(WholeError) -> String in
            do {
                return ConsumersText.render(try WholeJSON.decode(ConsumersReport.self, from: data))
            } catch {
                throw WholeError(.internal, "Couldn't read the app's consumers: \(error)")
            }
        }
    }
}

/// `whole sys quit`: asks one app to quit, plan → apply.
struct SysQuitCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "quit",
        abstract: "Ask one app to quit, the normal way: plan, then apply.",
        discussion: """
            An app is quit in two steps. `plan` names one running app by bundle id and returns a plan id;
            nothing is sent. `apply` checks it's still the same app and asks it to quit, as Quit in its menu
            would: it may save, ask the user, or decline. Never a force quit.
            """,
        subcommands: [SysQuitPlanCommand.self, SysQuitApplyCommand.self]
    )

    @OptionGroup var output: OutputOptions
}

/// `whole sys quit plan --app <bundle-id>`.
struct SysQuitPlanCommand: ParsableCommand, WholeRunnable {
    static let configuration = CommandConfiguration(
        commandName: "plan",
        abstract: "Name one running app to quit, and get a plan id. Nothing is sent.",
        discussion: """
            Starts Whole in the background if needed. Changes nothing. Finds the one running app with this
            bundle id that Whole offers to quit (a current-user app with a window or menu bar item; never
            Whole, Finder, the Dock, SystemUIServer, Control Center, the login window or macOS's own system
            folders outside `/System/Applications` and its cryptex app bundle). Refused, with nothing measured, when no app or more than one copy runs. Then it
            reads what the app uses over about half a second and keeps a plan for that app for five minutes
            (at most 16 plans are kept: the expired, then the oldest, make way). Apply it with
            `whole sys quit apply <plan-id>`.

            OUTPUT (--json)
              data.planId                      Pass to whole sys quit apply
              data.app.name, bundleId, pid     The app the plan names
              data.app.startedAt               When that process started
              data.observed.memoryBytes        Also cpuPercent, gpuPercent (null when
                                               unreadable), observedAt
              data.expiresAt                   After this, apply says "expired"

            EXAMPLES
              whole sys quit plan --app com.apple.TextEdit
              whole sys quit plan --app com.apple.TextEdit --json
            """
    )

    @Option(help: "The app's bundle id, as whole sys consumers --json shows it.")
    var app: String

    @OptionGroup var output: OutputOptions

    func execute(in context: CLIContext, flavor: Flavor) async throws(WholeError) -> CommandOutput {
        let data = try await AppLink(context: context, flavor: flavor).request(
            QuitService.planMethod, params: .object(["bundleId": .string(app)]))
        return CommandOutput(data: data) { () throws(WholeError) -> String in
            do {
                return ConsumersText.render(plan: try WholeJSON.decode(QuitPlanReport.self, from: data))
            } catch {
                throw WholeError(.internal, "Couldn't read the app's plan: \(error)")
            }
        }
    }
}

/// `whole sys quit apply <plan-id>`.
struct SysQuitApplyCommand: ParsableCommand, WholeRunnable {
    static let configuration = CommandConfiguration(
        commandName: "apply",
        abstract: "Ask the app a plan names to quit, if it's still the same app.",
        discussion: """
            Starts Whole in the background if needed. Uses the plan once. Checks the app is still the one the
            plan named (the same app instance and process, same bundle id, still one Whole offers to quit),
            asks that instance (never another copy of the app) to quit the normal way, and waits up to 3
            seconds to see it go. Never forces it.
            With 4 applies already at work it's refused (quit-busy) and the plan is kept: try again shortly.

            OUTPUT (--json)
              data.outcome                     "terminated", "stillRunning" (it may be
                                               asking to save, or declined),
                                               "targetChanged" (nothing sent),
                                               "expired" (nothing sent, also when it
                                               expired while it waited its turn),
                                               "cancelled" (nothing sent), "refused"
                                               (nothing sent) or "requestSent" (sent,
                                               result unknown); more may come
              data.planId, data.app            As the plan returned them

            EXAMPLES
              whole sys quit apply quit-0123456789abcdef
              whole sys quit apply quit-0123456789abcdef --json
            """
    )

    @Argument(help: "A plan id from whole sys quit plan.")
    var planId: String

    @OptionGroup var output: OutputOptions

    func execute(in context: CLIContext, flavor: Flavor) async throws(WholeError) -> CommandOutput {
        let data = try await AppLink(context: context, flavor: flavor).request(
            QuitService.applyMethod, params: .object(["planId": .string(planId)]))
        return CommandOutput(data: data) { () throws(WholeError) -> String in
            do {
                return ConsumersText.render(apply: try WholeJSON.decode(QuitApplyReport.self, from: data))
            } catch {
                throw WholeError(.internal, "Couldn't read the app's reply: \(error)")
            }
        }
    }
}

/// Human output for `whole sys consumers` and `whole sys quit`. No color.
enum ConsumersText {
    static func render(_ report: ConsumersReport) -> String {
        guard !report.consumers.isEmpty else { return "Nothing to list.\n" }
        let resource = report.resource
        let values = report.consumers.map { entry -> String in
            switch resource {
            case .memory: entry.memoryBytes.map { TextRow.memoryBytes($0) } ?? "?"
            case .cpu: entry.cpuPercent.map(TextRow.percent) ?? "?"
            case .gpu: entry.gpuPercent.map(TextRow.percent) ?? "?"
            }
        }
        let width = values.map(\.count).max() ?? 0
        var lines = zip(report.consumers, values).map { entry, value in
            var line = String(repeating: " ", count: width - value.count) + value + "  " + entry.name
            if entry.processes > 1 { line += " (\(entry.processes) processes)" }
            if let bundle = entry.bundleId, entry.quittable { line += "  \(bundle)" }
            return line
        }
        if resource == .gpu { lines.append("\nGPU time per app is approximate.") }
        return lines.joined(separator: "\n") + "\n"
    }

    static func render(plan: QuitPlanReport) -> String {
        var facts: [String] = []
        if let memory = plan.observed.memoryBytes { facts.append("\(TextRow.memoryBytes(memory)) memory") }
        if let cpu = plan.observed.cpuPercent { facts.append("\(TextRow.percent(cpu)) CPU") }
        if let gpu = plan.observed.gpuPercent { facts.append("\(TextRow.percent(gpu)) GPU") }
        var text = "Plan \(plan.planId): quit \(plan.app.name) (\(plan.app.bundleId), pid \(plan.app.pid))"
        if !facts.isEmpty { text += ", using " + facts.joined(separator: ", ") }
        return text + ".\nRun `whole sys quit apply \(plan.planId)` within 5 minutes to ask it to quit.\n"
    }

    static func render(apply report: QuitApplyReport) -> String {
        let name = report.app.name
        let line =
            switch report.outcome {
            case .terminated: "\(name) quit."
            case .stillRunning: "Asked \(name) to quit; it's still running. It may be asking to save, or it declined."
            case .requestSent: "Asked \(name) to quit; Whole couldn't tell whether it did."
            case .cancelled: "The request was withdrawn before it went out. Nothing was sent."
            case .targetChanged: "\(name) isn't the app the plan named any more. Nothing was sent."
            case .expired: "The plan expired. Nothing was sent. Make a new one."
            case .refused: "macOS refused to send the quit request to \(name)."
            // An outcome from a newer app that this CLI doesn't know: it says nothing of whether a request went out.
            case .unknown: "Unrecognized outcome for \(name). This whole may be older than the app: check which whole."
            }
        return line + "\n"
    }
}
