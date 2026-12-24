import ArgumentParser
import WholeKit

/// The `whole` command. Subcommands are added per milestone (`status` in #4, `sys` in #11, …).
///
/// Commands only parse; `WholeCLI.run` executes them, so parsing and output stay testable without the app.
public struct WholeCommand: ParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "whole",
        abstract: "Inspect and fix your Mac. The command-line side of the Whole app.",
        version: Whole.version,
        subcommands: [
            StatusCommand.self, DoctorCommand.self, SysCommand.self, DiskCommand.self, NetCommand.self,
            AwakeCommand.self, CleanCommand.self,
        ]
    )

    @OptionGroup var output: OutputOptions

    public init() {}
}

/// `--json`, declared on the root and on every command so it parses before or after the subcommand and shows in help.
public struct OutputOptions: ParsableArguments {
    @Flag(help: "Print one whole/v1 JSON object on stdout, for success and errors.")
    var json = false

    public init() {}
}
