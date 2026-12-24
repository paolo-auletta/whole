import Testing

@testable import WholeKit

@Suite struct CaptureLayoutRegressionTests {
    @Test(arguments: [
        "short-parents", "variable-indent", "childless-step", "lettered-substeps",
        "install-heading-break", "wrapped-bullets", "chat-six-messages", "short-columns",
        "argument-table", "command-lines", "proportional-headings",
    ])
    func rendersCapturedVisionBoxes(_ name: String) throws {
        let document = CaptureDocument(try CaptureCouncilFixtures.load(name))
        let expected = try CaptureCouncilFixtures.markdown(name)
        #expect(document.markdown == expected)
    }

    @Test func wrappedListItemsCanUseTheirOwnTranscripts() throws {
        var input = try CaptureCouncilFixtures.load("wrapped-bullets")
        input.paragraphs.removeAll { $0.transcript?.hasPrefix("• ") == true }
        let expected = try CaptureCouncilFixtures.markdown("wrapped-bullets")
        #expect(CaptureDocument(input).markdown == expected)
    }

    @Test func proseSeparatesNumberedStepsInTheSameColumn() throws {
        var input = try CaptureCouncilFixtures.load("install-heading-break")
        let index = try #require(input.paragraphs.firstIndex { $0.transcript == "Installation" })
        let prose = "Resume the sequence after reading these instructions."
        input.paragraphs[index].transcript = prose
        input.paragraphs[index].lines[0].text = prose

        let document = CaptureDocument(input)
        let expected = try CaptureCouncilFixtures.markdown("install-heading-break")
        #expect(document.markdown == expected.replacingOccurrences(of: "## Installation", with: prose))
    }
}
