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
    private let bodyHeight: CGFloat
    private let bodyAdvance: CGFloat

    init(lines: [RecognizedPiece]) {
        let values = lines.compactMap(Self.measure)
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

    static func referenceWidth(_ text: String) -> CGFloat {
        let normalized = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(
                string: normalized, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): referenceFont])
        )
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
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
