import CoreGraphics
import CoreText
import Foundation
import Testing

@testable import WholeKit

/// Headings, lists and tables whose pieces Vision joined, left out or misread.
@Suite struct CaptureStructureTests {
    private static let scale: CGFloat = 0.0012

    private static func width(_ text: String) -> CGFloat { CaptureTypography.referenceWidth(text) * scale }

    private static func piece(
        _ text: String, x: CGFloat, y: CGFloat, width: CGFloat? = nil, height: CGFloat = 0.02
    ) -> RecognizedPiece {
        .init(text: text, box: CGRect(x: x, y: y, width: width ?? Self.width(text), height: height))
    }

    private static func input(
        _ lines: [RecognizedPiece], tables: [CaptureDocumentInput.Table] = [], lists: [CaptureDocumentInput.List] = []
    ) -> CaptureDocumentInput {
        .init(paragraphs: lines.map { .init(lines: [$0], box: $0.box) }, lists: lists, tables: tables)
    }

    /// A table with its columns at `edges`, ending at 0.9.
    private static func table(_ rows: [[String]], edges: [CGFloat], top: CGFloat = 0.8) -> CaptureDocumentInput.Table {
        let cells = rows.enumerated().flatMap { row, texts in
            texts.enumerated().map { column, text in
                let end = column + 1 < edges.count ? edges[column + 1] : 0.9
                return CaptureDocumentInput.Cell(
                    text: text, rows: row...row, columns: column...column,
                    box: CGRect(
                        x: edges[column], y: top - CGFloat(row + 1) * 0.04, width: end - edges[column], height: 0.04))
            }
        }
        return .init(cells: cells, box: cells.compactMap(\.box).reduce(CGRect.null) { $0.union($1) })
    }

    // MARK: Markers

    @Test(arguments: [
        ("• One", "•", "One"), ("1. One", "1.", "One"), ("2) Two", "2)", "Two"), ("・準備", "・", "準備"),
        ("1.準備", "1.", "準備"), ("2、選択", "2、", "選択"), ("1.전원", "1.", "전원"), ("- dash", "-", "dash"),
    ])
    func readsMarkers(_ line: String, _ marker: String, _ content: String) throws {
        let found = try #require(CaptureMarker(line))
        #expect(found.text == marker)
        #expect(found.content == content)
    }

    @Test(arguments: ["1.5 kg", "-flag", "3.2.1", "•", "word"])
    func otherTextHasNoMarker(_ line: String) { #expect(CaptureMarker(line) == nil) }

    @Test func aLetterAboveASecondItemIsTheFirst() {
        let list = [Self.piece("I. Fill the pots", x: 0.1, y: 0.7), Self.piece("2. Plant basil", x: 0.1, y: 0.67)]
        #expect(CaptureMarker.restoringFirstNumber(Self.input(list)).paragraphs[0].lines[0].text == "1. Fill the pots")
        let alone = Self.input([list[0], Self.piece("Plant basil", x: 0.1, y: 0.67)])
        #expect(CaptureMarker.restoringFirstNumber(alone).paragraphs == alone.paragraphs)
    }

    @Test func aSingleBulletIsAList() {
        let doc = CaptureDocument(
            Self.input([
                Self.piece("The release notes list what changed since the last version.", x: 0.1, y: 0.8),
                Self.piece("• Support for the old format", x: 0.12, y: 0.7),
            ]))
        #expect(doc.markdown.hasSuffix("- Support for the old format"))
    }

    @Test func anItemVisionLeftOutJoinsItsList() {
        let lines = ["1. Fill the pots", "2. Plant basil", "3. Water it"].enumerated().map {
            Self.piece($1, x: 0.1, y: 0.7 - CGFloat($0) * 0.03)
        }
        let items = lines.dropFirst().map { line in
            CaptureDocumentInput.Item(
                text: String(line.text.dropFirst(3)), marker: String(line.text.prefix(2)), kind: .ordered,
                box: line.box, line: line)
        }
        let doc = CaptureDocument(
            Self.input(lines, lists: [.init(items: items, box: lines[1].box.union(lines[2].box))]))
        #expect(doc.markdown == "1. Fill the pots\n2. Plant basil\n3. Water it")
    }

    @Test func shortBulletsAreNotCode() {
        // Evenly wide by chance.
        let lines = ["• 400 g spaghetti", "• Salt and pepper", "• 100 g of butter", "• Two big lemons"].enumerated().map
        {
            Self.piece($1, x: 0.1, y: 0.7 - CGFloat($0) * 0.03, width: CGFloat($1.count) * 0.01)
        }
        #expect(CaptureCode.blocks(in: lines).isEmpty)
    }

    // MARK: Cells

    private static let edges: [CGFloat] = [0.1, 0.3, 0.5]

    @Test func splitsALineJoinedAcrossTwoCells() {
        let joined = Self.piece(
            "Frankfurt Available", x: 0.31, y: 0.73, width: 0.51 + Self.width("Available") - 0.31)
        let input = Self.input(
            [
                Self.piece("Region", x: 0.11, y: 0.77), Self.piece("City", x: 0.31, y: 0.77),
                Self.piece("Status", x: 0.51, y: 0.77), Self.piece("Europe", x: 0.11, y: 0.73), joined,
                Self.piece("South America", x: 0.11, y: 0.69), Self.piece("Lima", x: 0.31, y: 0.69),
                Self.piece("Not planned", x: 0.51, y: 0.69),
            ],
            tables: [
                Self.table(
                    [
                        ["Region", "City", "Status"], ["Europe", "Frankfurt Available", ""],
                        ["South America", "Lima", "Not planned"],
                    ], edges: Self.edges)
            ])
        let cells = CaptureColumns.prepare(input, code: []).tables[0].cells.map(\.text)
        #expect(cells[3...5] == ["Europe", "Frankfurt", "Available"])
    }

    @Test func aLongCellBesideAnEmptyOneStays() {
        let input = Self.input(
            [
                Self.piece("Region", x: 0.11, y: 0.77), Self.piece("City", x: 0.31, y: 0.77),
                Self.piece("Status", x: 0.51, y: 0.77), Self.piece("Europe", x: 0.11, y: 0.73),
                Self.piece("Frankfurt am Main", x: 0.31, y: 0.73),
            ],
            tables: [
                Self.table(
                    [["Region", "City", "Status"], ["Europe", "Frankfurt am Main", ""]], edges: Self.edges)
            ])
        let cells = CaptureColumns.prepare(input, code: []).tables[0].cells.map(\.text)
        #expect(cells[3...5] == ["Europe", "Frankfurt am Main", ""])
    }

    @Test func amountsOnTheRightAreCutBeforeTheNumber() {
        func row(_ label: String, _ amount: String, y: CGFloat) -> [RecognizedPiece] {
            [Self.piece(label, x: 0.1, y: y), Self.piece(amount, x: 0.3 - Self.width(amount), y: y)]
        }
        let lines =
            row("Item", "Cost", y: 0.7) + [Self.piece("Flights €180", x: 0.1, y: 0.66, width: 0.2)]
            + row("Hotel", "€420", y: 0.62) + row("Food", "€200", y: 0.58)
        let prose = Self.piece("What the trip will cost, without the tickets for the museum.", x: 0.1, y: 0.8)
        #expect(
            CaptureDocument(CaptureColumns.prepare(Self.input([prose] + lines), code: [])).markdown.hasSuffix(
                "| Item | Cost |\n| --- | --- |\n| Flights | €180 |\n| Hotel | €420 |\n| Food | €200 |"))
    }

    @Test func letterLikeDigitsComeBackOnlyAmongNumbers() {
        func column(_ values: [String]) -> [String] {
            let table = Self.table([["Name"]] + values.map { [$0] }, edges: [0.1])
            return CaptureCellRepair.restoringDigits(.init(tables: [table])).tables[0].cells.dropFirst().map(\.text)
        }
        #expect(column(["30", "З", "$o", "12"]) == ["30", "3", "$0", "12"])
        #expect(column(["A", "O", "B", "AB"]) == ["A", "O", "B", "AB"])
    }

    // MARK: Headings

    @Test func headingsOfOneSizeShareALevelWhateverTheirLetters() {
        func heading(_ text: String, y: CGFloat, size: CGFloat) -> RecognizedPiece {
            let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil)!
            let line = CTLineCreateWithAttributedString(
                NSAttributedString(string: text, attributes: [.init(kCTFontAttributeName as String): font]))
            return Self.piece(
                text, x: 0.1, y: y, width: CTLineGetTypographicBounds(line, nil, nil, nil) * Self.scale, height: 0.03)
        }
        let doc = CaptureDocument(
            Self.input([
                heading("Handbook", y: 0.9, size: 32), heading("Install", y: 0.8, size: 24),
                Self.piece("Everything you need is in the box, apart from the batteries.", x: 0.1, y: 0.75),
                heading("Common mistakes", y: 0.7, size: 24), heading("準備", y: 0.6, size: 24),
                heading("困ったとき", y: 0.5, size: 24),
            ]))
        let levels = doc.blocks.compactMap { if case .heading(let level, _) = $0 { level } else { nil } }
        #expect(levels == [1, 2, 2, 2, 2])
    }

    @Test func shortBulletsDontSetTheSizeOfText() {
        // The gap after a bullet makes these a fifth wider than their letters.
        let bullets = ["• app", "• home", "• jobs", "• routes", "• server", "• widgets"].enumerated().map {
            Self.piece($1, x: 0.12, y: 0.8 - CGFloat($0) * 0.03, width: Self.width($1) * 1.2)
        }
        let doc = CaptureDocument(
            Self.input(
                bullets + [
                    Self.piece("Guides", x: 0.1, y: 0.55, width: Self.width("Guides") * 1.22, height: 0.022),
                    Self.piece("Short texts for people who are new here.", x: 0.1, y: 0.5),
                ]))
        #expect(doc.blocks.contains(.heading(level: 1, text: "Guides")))
    }
}
