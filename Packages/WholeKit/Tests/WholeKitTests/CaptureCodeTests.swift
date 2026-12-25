import CoreGraphics
import Foundation
import Testing

@testable import WholeKit

@Suite struct CaptureCodeTests {
    /// Lines as Vision reports them in a font where every character is `width` wide, with their words' positions.
    static func monospaced(
        _ rows: [String], left: CGFloat = 0.1, top: CGFloat = 0.9, width: CGFloat = 0.01, pitch: CGFloat = 0.04
    ) -> [RecognizedPiece] {
        rows.enumerated().compactMap { index, row in
            guard let first = row.firstIndex(where: { $0 != " " }) else { return nil }
            func x(_ index: String.Index) -> CGFloat {
                left + CGFloat(CaptureScript.columns(row[..<index])) * width
            }
            let text = row[first...].split(separator: " ").joined(separator: " ")
            var piece = RecognizedPiece(
                text: text,
                box: CGRect(
                    x: x(first), y: top - CGFloat(index) * pitch, width: x(row.endIndex) - x(first), height: pitch * 0.7
                ))
            piece.words = row.split(separator: " ").map { .init(text: String($0), minX: x($0.startIndex)) }
            return piece
        }
    }

    /// The same in a font where each character has its own width.
    static func proportional(_ rows: [String], left: CGFloat = 0.1, top: CGFloat = 0.9) -> [RecognizedPiece] {
        rows.enumerated().map { index, text in
            func width(_ text: some StringProtocol) -> CGFloat {
                CaptureTypography.referenceWidth(text + ".") * 0.0012 - CaptureTypography.referenceWidth(".") * 0.0012
            }
            var piece = RecognizedPiece(
                text: text,
                box: CGRect(x: left, y: top - CGFloat(index) * 0.04, width: width(text), height: 0.028))
            piece.words = text.split(separator: " ").map {
                .init(text: String($0), minX: left + width(text[..<$0.startIndex]))
            }
            return piece
        }
    }

    static let swift = [
        "struct Reader {",
        "    let limit: Int",
        "",
        "    func read(_ path: String) -> [String] {",
        "        guard limit > 0 else { return [] }",
        "        return lines(of: path)",
        "    }",
        "}",
    ]

    @Test func codeKeepsItsLinesIndentationAndBlankRows() {
        let blocks = CaptureCode.blocks(in: Self.monospaced(Self.swift))
        #expect(blocks.map(\.text) == [Self.swift.joined(separator: "\n")])
    }

    @Test func codeRendersVerbatimInEveryFormat() {
        let lines = Self.monospaced(Self.swift)
        let document = CaptureDocument(
            CaptureDocumentInput(paragraphs: lines.map { .init(lines: [$0], box: $0.box) }))
        let text = Self.swift.joined(separator: "\n")
        #expect(document.blocks == [.code(text)])
        #expect(document.text == text)
        #expect(document.markdown == "```\n" + text + "\n```")
        #expect(document.html.contains("<pre><code>struct Reader {\n    let limit: Int\n\n"))
        #expect(document.html.contains("-&gt; [String]"))
        #expect(CapturedText.clean(lines) == text)
    }

    @Test func fenceIsLongerThanTheBackticksInside() {
        let rows = ["Write the block like this:", "```", "swift build --release", "```", "and close it with a fence."]
        let lines = Self.monospaced(rows)
        let document = CaptureDocument(
            CaptureDocumentInput(paragraphs: lines.map { .init(lines: [$0], box: $0.box) }))
        #expect(document.markdown.hasPrefix("````\n"))
        #expect(document.markdown.hasSuffix("\n````"))
    }

    @Test func alignedColumnsKeepTheirSpaces() {
        let rows = [
            "$ git log --oneline | head -2", "4f2a91c Read every row of a block", "91be07d Keep the last brace",
            "$ ls -l Sources", "Reader.swift    1204 Dec 10 09:14", "Writer.swift   40960 Dec 11 18:02",
            "$ swift build --configuration release", "[14/14] Linking the command line tool",
            "Build complete! (3.41 seconds)", "$ open .build/release",
        ]
        #expect(CaptureCode.blocks(in: Self.monospaced(rows)).map(\.text) == [rows.joined(separator: "\n")])
    }

    @Test(arguments: [
        ["Welcome back to the", "illustrated journal of", "small mammals, moths", "and willow gardens."],
        ["La riunione di giovedì è", "stata spostata alla fine", "della settimana prossima."],
        ["Settings", "Notifications", "Wallpaper", "Accessibility", "Mission Control"],
    ])
    func proportionalTextIsNeverCode(_ rows: [String]) {
        #expect(CaptureCode.blocks(in: Self.proportional(rows)).isEmpty)
    }

    /// Widths can agree by chance; without the words' positions nothing confirms it.
    @Test func linesWithoutWordPositionsAreNotCode() {
        var lines = Self.monospaced(Self.swift)
        for index in lines.indices { lines[index].words = [] }
        #expect(CaptureCode.blocks(in: lines).isEmpty)
    }

    @Test func proseInATypewriterFontStillReflows() {
        let lines = Self.monospaced([
            "The committee met on Thursday to review the three", "remaining proposals. Most members favored the second",
            "option, although two of them asked for a revised", "budget before giving their final approval.",
        ])
        let box = lines.map(\.box).reduce(CGRect.null) { $0.union($1) }
        let document = CaptureDocument(CaptureDocumentInput(paragraphs: [.init(lines: lines, box: box)]))
        #expect(document.blocks.count == 1)
        #expect(!document.text.contains("\n"))
        #expect(!CapturedText.clean(lines).contains("\n"))
    }

    static func document(_ lines: [RecognizedPiece]) -> CaptureDocument {
        CaptureDocument(CaptureDocumentInput(paragraphs: lines.map { .init(lines: [$0], box: $0.box) }))
    }

    /// Many people write their notes in a monospaced font. It's a document like any other.
    @Test func notesInAMonospacedFontAreNotCode() {
        let lines = Self.monospaced([
            "The boat leaves twice a day, and it only waits when the",
            "wind is too strong to cross the bay.", "",
            "There are two ways to get a seat:",
            "\u{2022} Ask at the harbour before nine.",
            "\u{2022} Call the office the day before.", "",
            "Bring something warm, because the crossing is cold.",
        ])
        #expect(CaptureCode.blocks(in: lines).isEmpty)
        #expect(!Self.document(lines).markdown.contains("```"))
    }

    @Test(arguments: [
        ["Der Laden ist am Freitag geschlossen.", "Bitte kommt am Montag um acht wieder.", "Danke für eure Geduld."],
        ["1. Wash the pot", "2. Fill it with cold water", "3. Add the salt last"],
        ["Мы приехали поздно вечером, когда магазины уже", "закрылись, и долго искали гостиницу у старой реки."],
    ])
    func monospacedProseIsNotCodeInAnyLanguage(_ rows: [String]) {
        #expect(CaptureCode.blocks(in: Self.monospaced(rows)).isEmpty)
    }

    @Test func codeInsideMonospacedNotesIsTheOnlyPartFenced() {
        let code = ["def total(prices):", "    amount = 0", "    for price in prices:", "        amount += price"]
        let above = [
            "The till adds up every price it has seen since the", "shop opened, and it starts again the next day.",
        ]
        let lines = Self.monospaced(above + [""] + code + ["", "It never looks at the discounts."])
        #expect(CaptureCode.blocks(in: lines).map(\.text) == [code.joined(separator: "\n")])
    }

    /// A docstring reads as prose, and a commit message can too. What's around them says they're code.
    @Test(arguments: [
        [
            "def total(prices):", "", "    Add up every price that the till has seen since",
            "    the shop opened in the morning.", "", "    return sum(prices)",
        ],
        [
            "$ git status", "On branch main", "Your branch is up to date with 'origin/main'.", "",
            "no changes added to commit",
        ],
        ["git fetch origin", "git switch main", "git pull origin"],
        ["INFO Starting the service", "INFO Connecting to storage", "WARN Request timed out"],
        ["name: build", "runs-on: macos-latest", "steps: [checkout, test]"],
    ])
    func proseInsideCodeStaysInIt(_ rows: [String]) {
        #expect(CaptureCode.blocks(in: Self.monospaced(rows)).map(\.text) == [rows.joined(separator: "\n")])
    }

    /// Vision reads inline code as a piece of its own, in a lower box.
    @Test func inlineCodeStaysInItsSentence() {
        func line(_ text: String, _ x: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CaptureDocumentInput.Paragraph {
            let box = CGRect(x: x, y: 0.5 - height / 2, width: width, height: height)
            return .init(lines: [.init(text: text, box: box)], box: box)
        }
        let document = CaptureDocument(
            CaptureDocumentInput(paragraphs: [
                line("seats[row]", 0.1, 0.1, 0.02), line("holds the free places of that row.", 0.212, 0.34, 0.031),
            ]))
        #expect(document.blocks == [.paragraph("seats[row] holds the free places of that row.")])
    }

    @Test(arguments: [
        (#""name': "whole","#, #""name": "whole","#),
        (#""dev': "next dev --turbo',"#, #""dev": "next dev --turbo","#),
        (#"[[ -n "$certificate' ]] || die "missing""#, #"[[ -n "$certificate" ]] || die "missing""#),
        (#"say "the users' turn" now"#, #"say "the users' turn" now"#),
        (#"sh -c "echo 'done'"#, #"sh -c "echo 'done'"#),
        (#"grep 'a "b" c' file"#, #"grep 'a "b" c' file"#),
        (#"echo "it's here""#, #"echo "it's here""#),
    ])
    func aStringClosesWithTheQuoteItOpenedWith(_ read: String, _ expected: String) {
        #expect(CaptureCode.closingQuotes(.init(text: read, box: .zero)).text == expected)
    }

    @Test func tildesReadAsQuestionMarksAreRepaired() {
        #expect(TextRecognizer.repairingTilde("cd ¿/Library") == "cd ~/Library")
        #expect(TextRecognizer.repairingTilde("HEAD¿2") == "HEAD~2")
        #expect(TextRecognizer.repairingTilde("¿Tiene alguna duda?") == "¿Tiene alguna duda?")
    }
}

/// The recovery composes an image and reads the answer back, so the page is drawn and the reading is supplied.
@Suite struct CaptureCodeRepairTests {
    private static let rows = CaptureCodeTests.swift

    /// A page 1000 pixels square with a black bar where each row's text goes.
    private static func page() throws -> CGImage {
        let context = try #require(
            CGContext(
                data: nil, width: 1000, height: 1000, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 1000, height: 1000))
        context.setFillColor(gray: 0, alpha: 1)
        for line in CaptureCodeTests.monospaced(rows) {
            context.fill(
                CGRect(
                    x: line.box.minX * 1000 + 1, y: line.box.minY * 1000, width: line.box.width * 1000 - 2,
                    height: line.box.height * 1000))
        }
        return try #require(context.makeImage())
    }

    private static func repair() throws -> (CaptureCodeRepair, [RecognizedPiece]) {
        let read = Array(CaptureCodeTests.monospaced(rows).dropLast(2))  // Vision left out both closing braces.
        let block = try #require(CaptureCode.blocks(in: read).first)
        return (try #require(CaptureCodeRepair(block, in: page())), read)
    }

    private static func reading(_ text: String, row: CGFloat, of repair: CaptureCodeRepair) -> RecognizedPiece {
        // Two rows of 1.6 pitches between margins of two.
        let y = 1 - (2 + 1.6 * (row + 0.5)) * 40 / CGFloat(repair.image.height)
        return .init(text: text, box: CGRect(x: 0.1, y: y - 0.02, width: 0.5, height: 0.04))
    }

    @Test func bracesVisionLeftOutReturnToTheirPlace() throws {
        let (repair, read) = try Self.repair()
        let paragraphs = repair.apply(
            [Self.reading("struct }", row: 0, of: repair), Self.reading("struct}", row: 1, of: repair)],
            to: read.map { .init(lines: [$0], box: $0.box) })
        let block = try #require(CaptureCode.blocks(in: paragraphs.flatMap(\.lines)).first)
        #expect(block.text == Self.rows.joined(separator: "\n"))
    }

    @Test(arguments: ["}", "strict }", "struct s", "struct }}}}"])
    func readingsThatDontCheckOutAreDropped(_ text: String) throws {
        let (repair, _) = try Self.repair()
        #expect(repair.lines([Self.reading(text, row: 0, of: repair)]).isEmpty)
    }

    @Test func aBlockReadWholeNeedsNoRepair() throws {
        let block = try #require(CaptureCode.blocks(in: CaptureCodeTests.monospaced(Self.rows)).first)
        #expect(try CaptureCodeRepair(block, in: Self.page()) == nil)
    }
}
