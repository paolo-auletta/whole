import CoreGraphics
import Foundation
import Testing

@testable import WholeKit

@Suite struct CaptureCouncilTests {
    private func line(
        _ text: String, top: CGFloat = 0.8, x: CGFloat = 0.1, width: CGFloat = 0.5, height: CGFloat = 0.02
    ) -> RecognizedPiece {
        .init(text: text, box: .init(x: x, y: top - height, width: width, height: height))
    }
    private func paragraph(_ lines: [RecognizedPiece], transcript: String? = nil, title: Bool = false)
        -> CaptureDocumentInput.Paragraph
    {
        .init(
            lines: lines, box: lines.map(\.box).reduce(CGRect.null) { $0.union($1) }, isTitle: title,
            transcript: transcript)
    }
    private func list(_ text: String, marker: String, ordered: Bool = false, top: CGFloat = 0.8)
        -> CaptureDocumentInput.List
    {
        let value = line(marker + " " + text, top: top)
        return .init(
            items: [
                .init(text: text, marker: marker, kind: ordered ? .ordered : .unordered, box: value.box, line: value)
            ], box: value.box)
    }

    @Test func completeVisionTranscriptPreservesCompoundsAndItsOwnWordJoining() {
        let pieces = [line("An open-", top: 0.9), line("source utility.", top: 0.87)]
        let document = CaptureDocument(.init(paragraphs: [paragraph(pieces, transcript: "An open-source utility.")]))
        #expect(document.text == "An open-source utility.")
        let visionJoined = CaptureDocument(
            .init(paragraphs: [paragraph([line("An exam-"), line("ple.", top: 0.77)], transcript: "An example.")]))
        #expect(visionJoined.text == "An example.")
        #expect(CapturedText.joiningLines("open-\nsource") == "open-source")
        #expect(CapturedText.joiningLines("exam\u{00AD}\nple") == "example")
    }

    @Test func aHyphenInsideAFlagIsNotAListMarker() {
        let value = line("--timeout controls the wait time.")
        let document = CaptureDocument(
            .init(
                paragraphs: [paragraph([value], transcript: value.text)],
                lists: [
                    .init(
                        items: [
                            .init(
                                text: "-timeout controls the wait time.", marker: "-", kind: .unordered, box: value.box,
                                line: value)
                        ], box: value.box)
                ]))
        #expect(document.blocks == [.paragraph(value.text)])
        #expect(document.text == value.text)
        #expect(!CaptureResult(document: document).canToggle)
        #expect(!CaptureReconciliation.validMarker("-", text: "timeout", line: "- timeouts"))
    }

    @Test func titleMatchingTheFirstParagraphLineIsEmittedOnce() throws {
        let source = try CaptureCouncilFixtures.load("word-preservation")
        let title = try #require(source.paragraphs.first { $0.isTitle })
        let body = try #require(source.paragraphs.first { $0.lines.count == 2 })
        let document = CaptureDocument(
            .init(paragraphs: [
                paragraph(title.lines + body.lines, transcript: title.lines[0].text + " " + (body.transcript ?? "")),
                title,
            ]))
        #expect(document.text == title.lines[0].text + "\n\n" + (body.transcript ?? ""))
        #expect(document.text.components(separatedBy: title.lines[0].text).count == 2)
        let complete = CaptureDocument(source)
        #expect(complete.text.contains("Whole is an open-source utility for the Mac."))
        #expect(complete.blocks.contains(.paragraph("--timeout controls the wait time.")))
    }

    @Test func alignedParagraphBreaksStillReadWholeColumnsAndKeepEdgeBlocks() throws {
        let document = CaptureDocument(try CaptureCouncilFixtures.load("aligned-columns"))
        let text = document.text
        let left1 = try #require(text.range(of: "The first left paragraph"))
        let left2 = try #require(text.range(of: "The second left paragraph"))
        let right1 = try #require(text.range(of: "The first right paragraph"))
        let right2 = try #require(text.range(of: "The second right paragraph"))
        #expect(
            left1.lowerBound < left2.lowerBound && left2.lowerBound < right1.lowerBound
                && right1.lowerBound < right2.lowerBound)
        #expect(text.hasPrefix("Aligned article columns\n\n"))
        #expect(text.hasSuffix("This full-width footer follows the complete article and belongs after both columns."))
    }

    @Test func numberedParentsOwnTheirNestedBullets() throws {
        let document = CaptureDocument(try CaptureCouncilFixtures.load("install-guide"))
        let lists = document.blocks.compactMap { block -> CaptureDocument.CaptureList? in
            guard case .list(let list) = block else { return nil }; return list
        }
        let ordered = try #require(lists.first { $0.ordered })
        #expect(lists.count == 1)
        #expect(ordered.items.map(\.text) == ["Download the package", "Install the application", "Check the result"])
        #expect(ordered.items.allSatisfy { $0.children.count == 1 && $0.children[0].items.count == 2 })
        #expect(document.markdown.contains("1. Download the package\n   - Open the release page"))

        var source = try CaptureCouncilFixtures.load("install-guide")
        source.paragraphs.append(paragraph([line("Other tasks", top: 0.36, x: 0.03)]))
        source.lists.append(list("An unrelated bullet", marker: "•", top: 0.3))
        source.lists[source.lists.count - 1].items[0].box.origin.x = 0.13
        let separate = CaptureDocument(source)
        #expect(
            separate.blocks.last
                == .list(.init(ordered: false, items: [.init(text: "An unrelated bullet", marker: "•")])))
    }

    @Test func wrappedDescriptionsUseAnEstablishedGridEvenBesideAnExplicitTable() throws {
        var input = try CaptureCouncilFixtures.load("wrapped-table")
        input.tables = []
        let native = CaptureDocumentInput.Table(
            cells: [
                .init(text: "Key", rows: 0...0, columns: 0...0),
                .init(text: "Value", rows: 0...0, columns: 1...1),
                .init(text: "Known", rows: 1...1, columns: 0...0),
                .init(text: "table", rows: 1...1, columns: 1...1),
            ],
            box: .init(x: 0.1, y: 0.1, width: 0.5, height: 0.05))
        input.tables = [native]
        let tables = CaptureDocument(input).blocks.compactMap { block -> [[String]]? in
            guard case .table(let rows) = block else { return nil }; return rows
        }
        #expect(tables.count == 2)
        #expect(tables.contains { $0.first == ["Option", "Description"] }, "\(CaptureDocument(input).markdown)")
        let options = try #require(tables.first { $0.first == ["Option", "Description"] })
        #expect(options.count == 4)
        #expect(options[1][0] == "--timeout")
        #expect(
            options[1][1]
                == "Wait for a bounded amount of time before returning the current result. The application stays responsive while the request finishes in the background."
        )
    }

    @Test func shortSentencesInMostCellsAreProse() {
        var elements: [CaptureLayout.Element] = []
        for (index, pair) in [["Hello.", "Welcome!"], ["Ready?", "Yes."], ["Done.", "Thanks!"]].enumerated() {
            for (column, text) in pair.enumerated() {
                elements.append(
                    .init(
                        box: line(text, top: 0.9 - CGFloat(index) * 0.04, x: column == 0 ? 0.1 : 0.6, width: 0.15).box,
                        block: .paragraph(text), lineCount: 1))
            }
        }
        #expect(
            !CaptureLayout.blocks(elements, inferTables: true).contains {
                if case .table = $0 { return true }; return false
            })
    }

    @Test func sameSizeMonospaceCommandIsNotAHeading() throws {
        let input = try CaptureCouncilFixtures.load("mixed-font")
        let command = try #require(input.paragraphs.flatMap(\.lines).first { $0.text == "pip install whole-cli" })
        let size = CaptureTypography(lines: input.paragraphs.flatMap(\.lines)).ratios([command])
        #expect(size.advance >= 1.2 && size.combined >= 1.16)
        let document = CaptureDocument(input)
        #expect(document.blocks.contains(.paragraph("pip install whole-cli")))
        #expect(
            !document.blocks.contains {
                if case .heading(_, "pip install whole-cli") = $0 { return true }; return false
            })
    }

    @Test func anIsolatedCommandStaysPlain() throws {
        let input = try CaptureCouncilFixtures.load("mixed-font")
        let command = try #require(input.paragraphs.first { $0.transcript == "pip install whole-cli" })
        let document = CaptureDocument(.init(paragraphs: [command]))
        #expect(document.blocks == [.paragraph("pip install whole-cli")])
        #expect(!CaptureResult(document: document).canToggle)
    }

    @Test func aSameSizeSingleCodeTokenIsNotAHeading() throws {
        var input = try CaptureCouncilFixtures.load("mixed-font")
        let index = try #require(input.paragraphs.firstIndex { $0.transcript == "pip install whole-cli" })
        // Vision's range box for the final token of the measured command.
        let token = RecognizedPiece(
            text: "whole-cli", box: .init(x: 0.188014, y: 0.850198, width: 0.119473, height: 0.010267))
        input.paragraphs[index] = paragraph([token], transcript: token.text)
        let size = CaptureTypography(lines: input.paragraphs.flatMap(\.lines)).ratios([token])
        #expect(size.advance >= 1.2 && size.combined >= 1.16)
        #expect(CaptureDocument(input).blocks.contains(.paragraph(token.text)))
    }

    @Test func escapingIsSpecificToGFMContext() {
        let document = CaptureDocument(
            .init(
                paragraphs: [paragraph([line("~gone~ <x@y.z> x <y")])],
                lists: [list("[x] completed", marker: "•", top: 0.7)]))
        #expect(document.markdown == "\\~gone\\~ \\<x@y.z> x <y\n\n- \\[x] completed")
        #expect(CaptureDocument.escapeMarkdown("~~gone~~") == "\\~\\~gone\\~\\~")
        #expect(CaptureDocument.escapeMarkdown("<https://example.com>") == "\\<https://example.com>")
        #expect(CaptureDocument.escapeMarkdown("<x@localhost>") == "\\<x@localhost>")
        #expect(CaptureDocument.escapeMarkdown("~5 ms, x ~~ y, ~mismatch~~") == "~5 ms, x ~~ y, ~mismatch~~")
        let unchecked = CaptureDocument(.init(lists: [list("[ ] pending", marker: "•")]))
        #expect(unchecked.markdown == "- \\[ ] pending")
    }

    @Test func adjacentOrderedListsStaySeparateAndRetainBothStarts() {
        let document = CaptureDocument(
            .init(lists: [
                list("Third", marker: "3.", ordered: true, top: 0.9),
                list("Seventh", marker: "7.", ordered: true, top: 0.6),
            ]))
        #expect(document.markdown == "3. Third\n\n<!-- -->\n\n7. Seventh")
        #expect(document.html.contains("<ol start=\"3\">"))
        #expect(document.html.contains("<ol start=\"7\">"))
    }

    @Test func identicalListTextStillOffersHTMLButPlainProseDoesNot() {
        var result = CaptureResult(document: CaptureDocument(.init(lists: [list("Item", marker: "-")])))
        #expect(result.original == "- Item" && result.markdown == "- Item")
        #expect(result.canToggle)
        result.toggle()
        #expect(result.copiedHTML?.contains("<ul><li>Item</li></ul>") == true)
        let prose = CaptureDocument(.init(paragraphs: [paragraph([line("The label reads ~example~.")])]))
        #expect(prose.markdown != prose.text)
        #expect(!CaptureResult(document: prose).canToggle)
    }

    @Test func fallbackKeepsMarkerBoundariesAndJoinsOnlyWraps() {
        let values = [
            line("1. Prepare the open-", top: 0.9), line("source folder", top: 0.87, x: 0.12),
            line("• Next task", top: 0.84), line("a) Continue", top: 0.81),
        ]
        #expect(CapturedText.clean(values) == "1. Prepare the open-source folder\n• Next task\na) Continue")
        #expect(CapturedText.joiningParagraphs("1. First\n* Second\ncontinuation") == "1. First\n* Second continuation")
        #expect(
            CapturedText.clean([
                line("Status.", top: 0.9, width: 0.10), line("Enabled in the menu.", top: 0.87, width: 0.33),
            ]) == "Status.\nEnabled in the menu.")
        let fields = [
            line("Name", top: 0.9, width: 0.15), line("Value", top: 0.9, x: 0.6, width: 0.15),
            line("Appearance", top: 0.87, width: 0.15), line("Dark", top: 0.87, x: 0.6, width: 0.15),
        ]
        #expect(CapturedText.clean(fields) == "Name Value\nAppearance Dark")
    }

    @Test func cancellationAfterFallbackOCRThrowsInsteadOfReturningText() async {
        let started = CaptureRecognizerFallbackTests.Gate()
        let finish = CaptureRecognizerFallbackTests.Gate()
        let task = Task {
            try await CaptureRecognizer(
                document: { throw CaptureRecognizerFallbackTests.Failure.expected },
                text: {
                    await started.release(); await finish.wait(); return CaptureTestLines.pieces("late OCR")
                }
            ).recognize()
        }
        await started.wait(); task.cancel(); await finish.release()
        do { _ = try await task.value; Issue.record("Expected cancellation") } catch {
            #expect(error is CancellationError)
        }
    }
}
