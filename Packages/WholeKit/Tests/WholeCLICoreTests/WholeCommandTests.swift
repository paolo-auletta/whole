import Testing
import WholeCLICore

@Test func commandIsNamedWhole() {
    #expect(WholeCommand.configuration.commandName == "whole")
}

@Test func parsesWithNoArguments() throws {
    _ = try WholeCommand.parse([])
}
