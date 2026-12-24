import CoreGraphics
import Foundation
import Testing

@testable import WholeKit

@Suite struct CaptureLayoutTests {
    private func cell(
        _ text: String, x: CGFloat, top: CGFloat, width: CGFloat = 0.1, height: CGFloat = 0.02,
        lines: Int = 1
    ) -> CaptureLayout.Element {
        .init(
            box: .init(x: x, y: top - height, width: width, height: height), block: .paragraph(text), lineCount: lines)
    }

    private func row(_ texts: [String], top: CGFloat, starts: [CGFloat] = [0.1, 0.4, 0.7]) -> [CaptureLayout.Element] {
        zip(texts, starts).map { cell($0, x: $1, top: top) }
    }

    @Test func overlapRowsReadLeftToRightRegardlessOfGlyphTop() {
        let elements = [
            cell("Right", x: 0.7, top: 0.905), cell("Next right", x: 0.7, top: 0.805),
            cell("Left", x: 0.1, top: 0.9), cell("Next left", x: 0.1, top: 0.8),
        ]
        #expect(
            CaptureLayout.blocks(elements, inferTables: false) == [
                .paragraph("Left"), .paragraph("Right"), .paragraph("Next left"), .paragraph("Next right"),
            ])
        // Two-column grids require three rows, so ordering also holds when inference is on.
        #expect(CaptureLayout.blocks(elements, inferTables: true) == CaptureLayout.blocks(elements, inferTables: false))
    }

    @Test func stackedParagraphsInOneColumnKeepVerticalOrderDespiteXJitter() {
        let elements = [
            cell("Right bottom", x: 0.549, top: 0.85, width: 0.35, height: 0.04, lines: 2),
            cell("Left paragraph", x: 0.1, top: 0.9, width: 0.35, height: 0.09, lines: 4),
            cell("Right top", x: 0.551, top: 0.9, width: 0.3),
        ]
        #expect(
            CaptureLayout.blocks(elements, inferTables: true) == [
                .paragraph("Left paragraph"), .paragraph("Right top"), .paragraph("Right bottom"),
            ])
    }

    @Test func visualRowsUseTheLegacyHalfHeightOverlapThreshold() {
        let a = cell("A", x: 0.1, top: 1, height: 0.25)
        let overlapping = cell("B", x: 0.7, top: 0.875, height: 0.25)
        let separate = cell("C", x: 0.7, top: 0.874, height: 0.25)
        #expect(CaptureLayout.visualRows([a, overlapping]).count == 1)
        #expect(CaptureLayout.visualRows([a, separate]).count == 2)
    }

    @Test func readmeRealBoxesRecoverTheFourByThreeTableInReadingOrder() throws {
        let url = try #require(
            Bundle.module.url(forResource: "CaptureHeadingGeometry", withExtension: "json", subdirectory: "Fixtures"))
        let pages = try JSONDecoder().decode([CaptureMeasuredHeadingTests.Page].self, from: Data(contentsOf: url))
        let page = try #require(pages.first { $0.name == "readme" })
        var input = CaptureDocumentInput(
            paragraphs: page.paragraphs.map {
                let lines = $0.lines.map(\.piece)
                return .init(
                    lines: lines, box: lines.map(\.box).reduce(CGRect.null) { $0.union($1) }, isTitle: $0.level == 1)
            })
        input.lists = page.paragraphs.filter(\.structure).map {
            let box = $0.lines.map(\.piece.box).reduce(CGRect.null) { $0.union($1) }
            return .init(items: [.init(text: $0.text, marker: "", kind: .unordered, box: box)], box: box)
        }
        let document = CaptureDocument(input)
        let tables = document.blocks.compactMap { block -> [[String]]? in
            guard case .table(let cells) = block else { return nil }
            return cells
        }
        #expect(
            tables == [
                [
                    ["Tool", "Price", "Open source"], ["Whole", "Free", "Yes"],
                    ["Example One", "$40/year", "No"], ["¡tem Two", "$12", "No"],
                ]
            ])
        #expect(document.markdown.contains("| Tool | Price | Open source |\n| --- | --- | --- |"))
        #expect(document.text.contains("Tool\tPrice\tOpen source\nWhole\tFree\tYes"))
    }

    @Test func renderedTwoColumnProseKeepsEveryParagraphAndHasNoTable() throws {
        let url = try #require(
            Bundle.module.url(forResource: "CaptureProseGeometry", withExtension: "json", subdirectory: "Fixtures"))
        let page = try #require(
            JSONDecoder().decode([CaptureMeasuredHeadingTests.Page].self, from: Data(contentsOf: url)).first)
        #expect(page.paragraphs.filter { $0.lines.count > 1 }.count == 6)
        let input = CaptureDocumentInput(
            paragraphs: page.paragraphs.map {
                let lines = $0.lines.map(\.piece)
                return .init(
                    lines: lines, box: lines.map(\.box).reduce(CGRect.null) { $0.union($1) }, isTitle: $0.level == 1)
            })
        let document = CaptureDocument(input)
        #expect(
            !document.blocks.contains {
                if case .table = $0 { return true }; return false
            })
        let paragraphs = document.blocks.compactMap { block -> String? in
            guard case .paragraph(let text) = block else { return nil }
            return text
        }
        #expect(paragraphs == page.paragraphs.filter { $0.level == 0 }.map(\.text))
        #expect(paragraphs.count == 7)
        #expect(paragraphs[1].hasPrefix("The first column explains"))
        #expect(paragraphs[2].hasPrefix("Short labels are different"))
        #expect(paragraphs[3] == "The second column discusses the result.")
    }

    @Test func fullWidthTitleAndFooterBracketBothColumns() throws {
        let url = try #require(
            Bundle.module.url(forResource: "CaptureProseGeometry", withExtension: "json", subdirectory: "Fixtures"))
        let page = try #require(
            JSONDecoder().decode([CaptureMeasuredHeadingTests.Page].self, from: Data(contentsOf: url)).first)
        let paragraphs = page.paragraphs.filter { $0.level == 0 }
        let body: [CaptureLayout.Element] = paragraphs.map {
            .init(
                box: $0.lines.map(\.piece.box).reduce(CGRect.null) { $0.union($1) }, block: .paragraph($0.text),
                lineCount: $0.lines.count)
        }
        let title = CaptureLayout.Element(
            box: CGRect(x: 0.02, y: 0.94, width: 0.96, height: 0.04),
            block: .heading(level: 1, text: "Full-width title"))
        let footer = CaptureLayout.Element(
            box: CGRect(x: 0.02, y: 0.58, width: 0.96, height: 0.03), block: .paragraph("Full-width footer."),
            lineCount: 1)
        let shuffled = [footer] + body.reversed() + [title]
        let expected = [title.block] + paragraphs.map { CaptureDocument.Block.paragraph($0.text) } + [footer.block]
        #expect(CaptureLayout.blocks(shuffled, inferTables: true) == expected)
        #expect(CaptureLayout.blocks(shuffled, inferTables: false) == expected)
    }

    @Test func tableBoxesAreAtomicDuringColumnCuts() {
        let left = CaptureLayout.Element(
            box: CGRect(x: 0.1, y: 0.5, width: 0.35, height: 0.3), block: .table([["Left", "Value"], ["A", "1"]]))
        let right = CaptureLayout.Element(
            box: CGRect(x: 0.55, y: 0.5, width: 0.35, height: 0.3), block: .table([["Right", "Value"], ["B", "2"]]))
        #expect(CaptureLayout.blocks([right, left], inferTables: false) == [left.block, right.block])
    }

    @Test func oneRowOfLabelsAndTwoRowsOfTwoColumnsStayParagraphs() {
        let toolbar = row(["Name", "Value", "Help"], top: 0.9)
        #expect(CaptureLayout.blocks(toolbar, inferTables: true) == toolbar.map(\.block))
        let twoRows = row(["Name", "Value"], top: 0.9) + row(["Locale", "English"], top: 0.86)
        #expect(CaptureLayout.blocks(twoRows, inferTables: true) == twoRows.map(\.block))
    }

    @Test func severalWrappedDescriptionsDoNotCreateAPageColumn() {
        let elements =
            row(["Option", "Description"], top: 0.9)
            + row(["mode", "Fast"], top: 0.85)
            + [
                cell("port", x: 0.1, top: 0.8),
                cell("Port used by the local service.", x: 0.4, top: 0.8, width: 0.35, height: 0.045, lines: 2),
                cell("cache", x: 0.1, top: 0.73),
                cell("Folder used for cached files.", x: 0.4, top: 0.73, width: 0.35, height: 0.045, lines: 2),
            ]
        #expect(
            CaptureLayout.blocks(elements, inferTables: true) == [
                .table([
                    ["Option", "Description"], ["mode", "Fast"], ["port", "Port used by the local service."],
                    ["cache", "Folder used for cached files."],
                ])
            ])
    }

    @Test func threeSettingsKeyValueRowsBecomeATwoColumnTable() {
        let elements =
            row(["Setting", "Value"], top: 0.9)
            + row(["Appearance", "Dark"], top: 0.86)
            + row(["Locale", "English"], top: 0.82)
        #expect(
            CaptureLayout.blocks(elements, inferTables: true) == [
                .table([
                    ["Setting", "Value"], ["Appearance", "Dark"], ["Locale", "English"],
                ])
            ])
    }

    @Test func threeColumnTableNeedsOnlyTwoRowsAndPlacesOneMissingCell() {
        let elements =
            row(["Tool", "Price", "Open"], top: 0.9)
            + row(["Whole", "Yes"], top: 0.86, starts: [0.1, 0.7])
        #expect(
            CaptureLayout.blocks(elements, inferTables: true) == [
                .table([
                    ["Tool", "Price", "Open"], ["Whole", "", "Yes"],
                ])
            ])
    }

    @Test func missingCellInTwoColumnGridStillRequiresTwoFullRows() {
        let elements =
            row(["Setting"], top: 0.9) + row(["Appearance", "Dark"], top: 0.86)
            + row(["Locale", "English"], top: 0.82)
        #expect(
            CaptureLayout.blocks(elements, inferTables: true) == [
                .table([
                    ["Setting", ""], ["Appearance", "Dark"], ["Locale", "English"],
                ])
            ])
        let insufficient = row(["A"], top: 0.9) + row(["B"], top: 0.86) + row(["C", "D"], top: 0.82)
        #expect(
            !CaptureLayout.blocks(insufficient, inferTables: true).contains {
                if case .table = $0 { return true }; return false
            })
    }

    @Test func ambiguousMissingCellsAreNotGuessed() {
        let elements =
            row(["A", "B", "C"], top: 0.9)
            + [cell("Wide value", x: 0.1, top: 0.86, width: 0.4), cell("End", x: 0.7, top: 0.86)]
        // The wide value could match either the first column's left or the second column's right edge.
        #expect(CaptureLayout.blocks(elements, inferTables: true) == elements.map(\.block))
    }

    @Test func rightAlignedNumbersCanVaryInWidth() {
        let elements = [
            cell("Count", x: 0.1, top: 0.9), cell("1000000000", x: 0.55, top: 0.9, width: 0.4),
            cell("Today", x: 0.1, top: 0.86), cell("2", x: 0.93, top: 0.86, width: 0.02),
            cell("Yesterday", x: 0.1, top: 0.82), cell("123", x: 0.87, top: 0.82, width: 0.08),
        ]
        #expect(
            CaptureLayout.blocks(elements, inferTables: true) == [
                .table([
                    ["Count", "1000000000"], ["Today", "2"], ["Yesterday", "123"],
                ])
            ])
    }

    @Test func wrappedProseInTwoColumnsIsNeverAGrid() {
        let elements = [
            cell(
                "The first column contains a paragraph that wraps across several lines.", x: 0.1, top: 0.9, width: 0.35,
                height: 0.08, lines: 3),
            cell(
                "The second column also contains a complete paragraph of ordinary prose.", x: 0.55, top: 0.9,
                width: 0.35, height: 0.08, lines: 3),
            cell(
                "Another paragraph in the first column continues the article.", x: 0.1, top: 0.78, width: 0.35,
                height: 0.08, lines: 3),
            cell(
                "Another paragraph in the second column supplies further context.", x: 0.55, top: 0.78, width: 0.35,
                height: 0.08, lines: 3),
        ]
        #expect(
            CaptureLayout.blocks(elements, inferTables: true) == [
                elements[0].block, elements[2].block, elements[1].block, elements[3].block,
            ])
    }

    @Test func alignedSingleLineProseSentencesStayProse() {
        let elements =
            row(["This sentence explains the first result.", "This sentence explains the second result."], top: 0.9)
            + row(
                [
                    "The report describes another useful observation.",
                    "The report describes its practical consequences.",
                ], top: 0.86)
            + row(
                ["Readers can compare the different outcomes.", "Readers can inspect the supporting evidence."],
                top: 0.82)
        #expect(CaptureLayout.blocks(elements, inferTables: true) == [0, 2, 4, 1, 3, 5].map { elements[$0].block })
    }

    @Test func unalignedRowsAndLargeGapsDoNotMakeTables() {
        let unaligned =
            row(["A", "B", "C"], top: 0.9)
            + row(["D", "E", "F"], top: 0.86, starts: [0.3, 0.6, 0.9])
        #expect(CaptureLayout.blocks(unaligned, inferTables: true) == unaligned.map(\.block))
        let separated = row(["A", "B", "C"], top: 0.9) + row(["D", "E", "F"], top: 0.6)
        #expect(CaptureLayout.blocks(separated, inferTables: true) == separated.map(\.block))
    }

    @Test func aTallerParagraphBetweenGridRowsBreaksTheRun() {
        let elements =
            row(["A", "B", "C"], top: 0.9)
            + [cell("An intervening paragraph that wraps.", x: 0.1, top: 0.865, width: 0.8, height: 0.03, lines: 2)]
            + row(["D", "E", "F"], top: 0.83)
        #expect(CaptureLayout.blocks(elements, inferTables: true) == elements.map(\.block))
    }

    @Test func headingsAndListBlocksCannotBecomeGridCells() {
        var elements = row(["A", "B", "C"], top: 0.9) + row(["D", "E", "F"], top: 0.86)
        elements[0].block = .heading(level: 2, text: "A")
        #expect(CaptureLayout.blocks(elements, inferTables: true) == elements.map(\.block))
        elements[0].block = .list(.init(ordered: false, items: [.init(text: "A", marker: "•")]))
        #expect(CaptureLayout.blocks(elements, inferTables: true) == elements.map(\.block))
    }
}
