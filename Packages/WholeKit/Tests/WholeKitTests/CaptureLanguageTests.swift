import CoreGraphics
import Foundation
import Testing

@testable import WholeKit

/// Paragraphs hold together in every writing system, by where their lines end and not by which words they use.
@Suite struct CaptureLanguageTests {
    private static func line(_ text: String, _ row: Int, width: CGFloat, height: CGFloat = 0.032) -> RecognizedPiece {
        .init(text: text, box: CGRect(x: 0.1, y: 0.9 - CGFloat(row) * 0.04, width: width, height: height))
    }

    private static func document(_ paragraphs: [[RecognizedPiece]]) -> CaptureDocument {
        CaptureDocument(
            CaptureDocumentInput(
                paragraphs: paragraphs.map { lines in
                    .init(lines: lines, box: lines.map(\.box).reduce(CGRect.null) { $0.union($1) })
                }))
    }

    @Test(arguments: [
        (["周四的会议改到下周，因为大会议室无法使用。请确认", "您是否能参加新的时间，并在周五前回复我们。"], ""),
        (["木曜日の会議は、大会議室が使えないため来週に延期さ", "れました。新しい日程をご確認ください。"], ""),
        (["목요일 회의는 큰 회의실을 사용할 수 없어 다음 주로", "연기되었습니다. 새 일정을 확인해 주시기 바랍니다."], " "),
        (
            [
                "تم تأجيل اجتماع الخميس إلى الأسبوع المقبل لأن القاعة",
                "الكبيرة غير متاحة. يرجى تأكيد الحضور قبل الجمعة.",
            ], " "
        ),
    ])
    func scriptsWithoutCapitalsReflow(_ lines: [String], _ separator: String) {
        let pieces = lines.enumerated().map { Self.line($1, $0, width: 0.8) }
        #expect(CapturedText.clean(pieces) == lines.joined(separator: separator))
        #expect(Self.document([pieces]).text == lines.joined(separator: separator))
    }

    /// A selection can start in the middle of a sentence.
    @Test(arguments: [
        [
            "della settimana prossima porta una sala nuova", "chi vuole vedere la mappa della scuola trova",
            "una copia presso la segreteria",
        ],
        [
            "semaine prochaine porte sur le nouveau plan", "chaque groupe garde une copie du document",
            "pour la prochaine rencontre",
        ],
        [
            "the harbor crane lifts every barge at dawn", "crews watch gulls circle above calm water",
            "until evening bells ring",
        ],
    ])
    func aSelectionStartingMidSentenceReflows(_ lines: [String]) {
        let scale = 0.8 / CaptureTypography.referenceWidth(lines[0])
        let pieces = lines.enumerated().map { index, text in
            Self.line(text, index, width: index == 2 ? CaptureTypography.referenceWidth(text) * scale : 0.8)
        }
        #expect(CapturedText.clean(pieces) == lines.joined(separator: " "))
    }

    /// Commands end wherever they end, so their lines stay.
    @Test func commandsKeepTheirLines() {
        let lines = ["brew install redis", "brew services start redis", "redis-cli ping"]
        let pieces = zip(lines, [0.32, 0.45, 0.25]).enumerated().map { Self.line($1.0, $0, width: $1.1) }
        #expect(CapturedText.clean(pieces) == lines.joined(separator: "\n"))
    }

    /// Vision can report each wrapped line as its own paragraph.
    @Test(arguments: [
        ("Per completare l'iscrizione allegate il documento e la", "ricevuta del pagamento."),
        ("Bitte prüfen Sie, ob Sie am neuen Termin teilnehmen und geben", "Sie bis Freitag Bescheid."),
        ("Gli studenti potranno iscriversi, se vogliono, agli appelli dal", "7 gennaio."),
    ])
    func linesReportedAloneFormOneParagraph(_ first: String, _ second: String) {
        let document = Self.document([
            [Self.line(first, 0, width: 0.8)], [Self.line(second, 1, width: 0.35)],
        ])
        #expect(document.blocks == [.paragraph(first + " " + second)])
    }

    @Test func aTiltedLineIsTheSameSize() {
        let first = "Per completare l'iscrizione allegate il documento e la"
        let second = "ricevuta del pagamento."
        let scale = 0.8 / CaptureTypography.referenceWidth(first)
        let document = Self.document([
            [Self.line(first, 0, width: 0.8, height: 0.044)],
            [Self.line(second, 1, width: CaptureTypography.referenceWidth(second) * scale)],
        ])
        #expect(document.blocks == [.paragraph(first + " " + second)])
    }

    @Test func aFinishedLineAndACapitalStayTwoParagraphs() {
        let document = Self.document([
            [Self.line("The second column discusses the result.", 0, width: 0.8)],
            [Self.line("Plain text keeps paragraph breaks.", 1, width: 0.6)],
        ])
        #expect(document.blocks.count == 2)
    }

    @Test func theRetryMarginTakesTheSelectionsColor() throws {
        let context = try #require(
            CGContext(
                data: nil, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
        let image = TextRecognizer.addingMargin(try #require(context.makeImage()))
        #expect(image.width == 160)
        #expect(image.height == 140)
        let data = try #require(image.dataProvider?.data as Data?)
        #expect(data[2] > 200)
        #expect(data[0] < 60)
    }
}
