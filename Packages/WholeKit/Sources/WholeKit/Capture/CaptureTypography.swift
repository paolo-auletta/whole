import CoreGraphics
import CoreText
import Foundation

/// Font-size evidence from OCR geometry. Glyph height alone depends on ascenders/descenders; raw advance per
/// character depends on the letters (Installation is narrower than Comparison). A fixed reference font accounts
/// for that composition without guessing the source font or changing the recognized text.
struct CaptureTypography {
    struct Ratios {
        var height: CGFloat
        var advance: CGFloat
        var combined: CGFloat {
            pow(height, CaptureThresholds.headingHeightWeight) * pow(advance, CaptureThresholds.headingAdvanceWeight)
        }
    }

    private struct Measurement {
        var height: CGFloat
        var advance: CGFloat
        var weight: Int
    }

    // CTFont is immutable; CoreText supports concurrent access to this shared reference.
    nonisolated(unsafe) private static let referenceFont = CTFontCreateWithName("Helvetica" as CFString, 16, nil)
    /// A bold sans-serif and a bold serif: their average fits headings in either within 9%.
    nonisolated(unsafe) private static let headingFonts = [
        CTFontCreateUIFontForLanguage(.emphasizedSystem, 16, nil) ?? referenceFont,
        CTFontCreateWithName("Georgia-Bold" as CFString, 14.4, nil),
    ]
    private let bodyHeight: CGFloat
    private let bodyAdvance: CGFloat

    init(lines: [RecognizedPiece]) {
        // The gap after a bullet widens a short item, so items only count when there's no sentence to go by.
        let text = lines.filter { $0.text.count >= 30 || CaptureMarker($0.text) == nil }
        let values = (text.contains { $0.text.count >= 30 } ? text : lines).compactMap(Self.measure)
        bodyHeight = Self.median(values, key: \.height)
        bodyAdvance = Self.median(values, key: \.advance)
    }

    func ratios(_ lines: [RecognizedPiece]) -> Ratios {
        let values = lines.compactMap(Self.measure)
        return Ratios(
            height: bodyHeight > 0 ? Self.median(values, key: \.height) / bodyHeight : 1,
            advance: bodyAdvance > 0 ? Self.median(values, key: \.advance) / bodyAdvance : 1)
    }

    static func hasShellSyntax(_ text: String) -> Bool {
        text.range(
            of: #"(^|\s)([A-Za-z_][A-Za-z0-9_]*=\S+|--?[A-Za-z][\w-]*\b)|(?:^|\s|[=~.])/[\w./-]+|\w/\w|[$|<>]"#,
            options: .regularExpression) != nil
    }

    static func looksLikeCommand(_ text: String) -> Bool {
        if let first = text.first(where: \.isLetter), first.utf8.count == 1,
            let ascii = first.utf8.first, (97...122).contains(ascii)
        {
            return true
        }
        return hasShellSyntax(text)
    }

    /// A heading's size, to compare with other headings. They're usually bold, and bold widens an `l` more than an `m`:
    /// against a regular font, `Install` came out 18% larger than `Features` at the same size.
    static func headingScale(_ lines: [RecognizedPiece]) -> CGFloat? {
        let scales = lines.compactMap { line -> CGFloat? in
            let width = headingFonts.reduce(0) { $0 + inkWidth(line.text, font: $1) } / 2
            return width > 0 ? line.box.width / width : nil
        }.sorted()
        return scales.isEmpty ? nil : scales[(scales.count - 1) / 2]
    }

    static func referenceWidth(_ text: String) -> CGFloat { referenceWidth(text, font: referenceFont) }

    private static func referenceWidth(_ text: String, font: CTFont) -> CGFloat {
        CGFloat(CTLineGetTypographicBounds(line(text, font: font), nil, nil, nil))
    }

    /// The width a box around the letters has: without the space beside the outer ones, a third of a kana's width.
    private static func inkWidth(_ text: String, font: CTFont) -> CGFloat {
        let width = CTLineGetBoundsWithOptions(line(text, font: font), .useGlyphPathBounds).width
        return width > 0 ? width + 1 : 0
    }

    private static func line(_ text: String, font: CTFont) -> CTLine {
        let normalized = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return CTLineCreateWithAttributedString(
            NSAttributedString(
                string: normalized, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]))
    }

    static func advance(of line: RecognizedPiece) -> CGFloat? {
        measure(line)?.advance
    }

    private static func measure(_ line: RecognizedPiece) -> Measurement? {
        let text = line.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let width = referenceWidth(text)
        guard !text.isEmpty, width > 0, line.box.height > 0, line.box.width > 0 else { return nil }
        // (box.width / character count) / (reference width / character count).
        return .init(height: line.box.height, advance: line.box.width / width, weight: text.count)
    }

    private static func median(_ values: [Measurement], key: KeyPath<Measurement, CGFloat>) -> CGFloat {
        let total = values.reduce(0) { $0 + $1.weight }
        var count = 0
        for value in values.sorted(by: { $0[keyPath: key] < $1[keyPath: key] }) {
            count += value.weight
            if count * 2 >= total { return value[keyPath: key] }
        }
        return 0
    }
}
