import ArgumentParser
import Darwin
import WholeKit

/// What one run of `whole` printed and how it exits. Returned instead of exiting, so every path is testable.
public struct CLIOutcome: Sendable, Equatable {
    public var stdout: String
    public var stderr: String
    public var exitCode: Int32

    public init(stdout: String = "", stderr: String = "", exitCode: Int32) {
        self.stdout = stdout
        self.stderr = stderr
        self.exitCode = exitCode
    }
}

/// Runs `whole` with the output rules of docs/CLI.md: with `--json`, exactly one JSON object on stdout and nothing on
/// stderr; exit 0, 1, or 64 for usage errors.
public enum WholeCLI {
    public static let usageExitCode: Int32 = 64

    public static func main() async {
        let outcome = await run(arguments: Array(CommandLine.arguments.dropFirst()), context: .live())
        if !outcome.stdout.isEmpty { fputs(outcome.stdout, stdout) }
        if !outcome.stderr.isEmpty { fputs(outcome.stderr, stderr) }
        fflush(stdout)
        exit(outcome.exitCode)
    }

    public static func run(arguments: [String], context: CLIContext) async -> CLIOutcome {
        let json = arguments.prefix { $0 != "--" }.contains("--json")
        let command: any ParsableCommand
        do {
            command = try WholeCommand.parseAsRoot(arguments)
        } catch {
            return parseFailure(error, json: json)
        }

        // 1. Bare `whole` or a bare group (`whole sys`): help for humans, a usage error for agents that asked for
        // JSON.
        if command is WholeCommand {
            guard !json else { return failure(CLIErrors.usage("No command given."), json: true) }
            return CLIOutcome(stdout: terminated(WholeCommand.helpMessage()), exitCode: 0)
        }
        if !(command is any WholeRunnable), !type(of: command).configuration.subcommands.isEmpty {
            let name = type(of: command).configuration.commandName ?? ""
            guard !json else { return failure(CLIErrors.usage("No `whole \(name)` command given."), json: true) }
            return CLIOutcome(stdout: terminated(WholeCommand.helpMessage(for: type(of: command))), exitCode: 0)
        }
        // 2. Whole's own commands.
        if let runnable = command as? any WholeRunnable {
            return await execute(runnable, json: json, context: context)
        }
        // 3. Anything else is ArgumentParser's built-in `help` command: its run() throws the help "error", rendered as
        // text with exit 0.
        do {
            var help = command
            try help.run()
            return CLIOutcome(stdout: terminated(WholeCommand.helpMessage()), exitCode: 0)
        } catch {
            return parseFailure(error, json: json)
        }
    }

    /// Help, version and completion scripts arrive as thrown errors with exit 0: text on stdout, even with `--json`.
    /// Anything else is a usage error.
    private static func parseFailure(_ error: any Error, json: Bool) -> CLIOutcome {
        if WholeCommand.exitCode(for: error) == .success {
            return CLIOutcome(stdout: terminated(WholeCommand.fullMessage(for: error)), exitCode: 0)
        }
        if json { return failure(CLIErrors.usage(WholeCommand.message(for: error)), json: true) }
        return CLIOutcome(stderr: terminated(WholeCommand.fullMessage(for: error)), exitCode: usageExitCode)
    }

    private static func execute(_ command: any WholeRunnable, json: Bool, context: CLIContext) async -> CLIOutcome {
        var context = context
        if json { context.statusLine = nil }  // JSON mode writes nothing to stderr.
        guard let flavor = Flavor(cliBundleIdentifier: context.bundleIdentifier) else {
            return failure(CLIErrors.unrecognizedBuild(context.bundleIdentifier), json: json)
        }
        do {
            let output = try await command.execute(in: context, flavor: flavor)
            if json { return CLIOutcome(stdout: Envelope.success(output.data), exitCode: output.exitCode) }
            return CLIOutcome(stdout: try output.text(), exitCode: output.exitCode)
        } catch {
            return failure(error, json: json)
        }
    }

    private static func failure(_ error: WholeError, json: Bool) -> CLIOutcome {
        let exitCode: Int32 = error.code == .usage ? usageExitCode : 1
        if json { return CLIOutcome(stdout: Envelope.failure(error), exitCode: exitCode) }
        var text = "Error: \(error.message)\n"
        if let hint = error.hint { text += hint + "\n" }
        return CLIOutcome(stderr: text, exitCode: exitCode)
    }

    private static func terminated(_ text: String) -> String {
        text.hasSuffix("\n") ? text : text + "\n"
    }
}
