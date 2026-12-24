import ArgumentParser
import WholeKit

/// One of Whole's own commands. Commands hold no I/O: they get everything through `CLIContext`.
protocol WholeRunnable: ParsableCommand {
    func execute(in context: CLIContext, flavor: Flavor) async throws(WholeError) -> CommandOutput
}

/// What a command produced: the `data` of the `whole/v1` envelope, and how to show it to a human.
struct CommandOutput {
    var data: JSONValue
    var exitCode: Int32 = 0
    var text: () throws(WholeError) -> String
}
