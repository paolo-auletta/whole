import CoreGraphics
import Foundation

/// A piece of text OCR found (a Vision observation's best candidate) and where it sits in the image, in Vision's
/// normalized coordinates: 0 to 1 on both axes, origin at the bottom left.
public struct RecognizedPiece: Sendable, Hashable {
    public var text: String
    public var box: CGRect
    /// Where each word starts, when the recognizer says so. Only monospaced text needs it (`CaptureCode`).
    var words: [Word] = []

    struct Word: Sendable, Hashable {
        var text: String
        var minX: CGFloat
    }

    public init(text: String, box: CGRect) {
        self.text = text
        self.box = box
    }
}

/// Pure OCR ordering, soft-wrap joining, and toast previews, tested without Vision or a screen.
public enum CapturedText {
    /// How much two pieces must overlap vertically, as a share of the shorter one's height, to sit on one line.
    static let sameLineOverlap: CGFloat = CaptureThresholds.sameLineOverlap

    /// The pieces in reading order: grouped into lines by vertical overlap, lines from top to bottom, pieces in a line
    /// from left to right, joined by a space within a line and a newline between lines. Empty pieces are dropped.
    ///
    /// A piece joins the line it overlaps most (at least `sameLineOverlap` of the shorter height), so a slightly
    /// tilted or taller word still lands on its line, and two lines that only touch stay apart.
    public static func assemble(_ pieces: [RecognizedPiece]) -> String {
        orderedLines(pieces).map(\.text).joined(separator: "\n")
    }

    /// Reflow OCR rows within each vertical band, preserving larger gaps and multi-column rows.
    public static func clean(_ pieces: [RecognizedPiece]) -> String {
        let blocks = CaptureCode.blocks(in: pieces).filter { !CaptureCode.isWrappedProse($0) }
        if let code = blocks.max(by: { $0.rows.count < $1.rows.count }) {
            let rest = pieces.filter { !CaptureDocument.covers($0.box, by: code.box) }
            let above = clean(rest.filter { $0.box.midY >= code.box.midY })
            let below = clean(rest.filter { $0.box.midY < code.box.midY })
            return [above, code.text, below].filter { !$0.isEmpty }.joined(separator: "\n\n")
        }
        let lines = orderedLines(pieces)
        guard !lines.isEmpty else { return "" }
        let height = median(lines.map { $0.maxY - $0.minY })
        let gaps = zip(lines, lines.dropFirst()).map { max(0, $0.minY - $1.maxY) }
        let normalGaps = gaps.filter { $0 <= height }
        let paragraphGap = max(height, median(normalGaps) * CaptureThresholds.paragraphGapRatio)
        var result = ""
        var start = 0
        while start < lines.count {
            var end = start + 1
            if lines[start].pieces.count == 1 {
                while end < lines.count && lines[end].pieces.count == 1 && gaps[end - 1] <= height
                    && abs(lines[end].piece.box.minX - lines[start].piece.box.minX) <= height
                        * CaptureThresholds.fallbackIndentLines
                { end += 1 }
            }
            if start > 0 { result += gaps[start - 1] > paragraphGap ? "\n\n" : "\n" }
            result += reflow(lines[start..<end].map(\.piece))
            start = end
        }
        return result
    }

    /// Estimate the run's wrap measure from its own lines and join only boundaries supported by prose wrap evidence.
    static func reflow(
        _ lines: [RecognizedPiece], transcript: String? = nil, joining: Set<Int> = []
    ) -> String {
        guard let first = lines.first else { return "" }
        guard lines.count > 1 else { return transcript ?? first.text.trimmingCharacters(in: .whitespacesAndNewlines) }
        let bounds = lines.map(\.box).reduce(CGRect.null) { $0.union($1) }
        let prose = CaptureWrapMeasure.isProse(lines)
        let glyphs = lines.map { $0.box.width / CGFloat(max(1, $0.text.count)) }
        let tolerance = prose ? median(glyphs) * CaptureThresholds.wrapEdgeGlyphs : 0
        let edge = CaptureWrapMeasure.rightEdge(lines).map { $0 - tolerance }
        var result = first.text
        var hasBreak = false
        var inProse = prose && !CaptureWrapMeasure.isStandaloneCommand(at: 0, in: lines)
        for (index, pair) in zip(lines, lines.dropFirst()).enumerated() {
            let (_, next) = pair
            if joining.contains(index)
                || edge.map({
                    CaptureWrapMeasure.allowsJoin(
                        at: index, in: lines, inProseSentence: inProse, left: bounds.minX, right: $0)
                }) == true
            {
                result = joiningLastLine(result, with: next.text)
            } else {
                result += "\n" + next.text
                hasBreak = true
                inProse = prose && !CaptureWrapMeasure.isStandaloneCommand(at: index + 1, in: lines)
            }
        }
        guard !hasBreak, let transcript else { return result }
        let hasSpacedDoubleDashBreak = zip(lines, lines.dropFirst()).contains { line, next in
            let trimmed = line.text.trimmingCharacters(in: .whitespaces)
            return (trimmed == "--" || trimmed.hasSuffix(" --")) && !joinsOptionPrefix(trimmed, with: next.text)
        }
        if hasSpacedDoubleDashBreak { return result }
        // Vision can keep a soft-wrap newline in its paragraph transcript. Retain its recognized words and
        // hyphen decisions, but do not let that separator override the measured wrap boundaries above.
        return transcript.contains(where: \.isNewline) ? joiningLines(transcript) : transcript
    }

    static func looksWrapped(_ line: RecognizedPiece, next: RecognizedPiece, left: CGFloat, right: CGFloat)
        -> Bool
    {
        guard !startsListItem(next.text),
            !line.text.trimmingCharacters(in: .whitespaces).hasSuffix("\\"),
            var word = next.text.split(whereSeparator: \.isWhitespace).first
        else {
            return false
        }
        // Without spaces a line can break after any character.
        if let first = word.first, CaptureScript.isUnspaced(first) { word = word.prefix(1) }
        let nextWidth = CaptureTypography.referenceWidth(next.text)
        let wordWidth =
            CaptureTypography.referenceWidth(String(word))
            + (CaptureTypography.referenceWidth("n n") - CaptureTypography.referenceWidth("nn"))
        let wordAndSpace = nextWidth > 0 ? next.box.width * wordWidth / nextWidth : 0
        return line.box.maxX + wordAndSpace > right
    }

    static func joiningLastLine(_ text: String, with line: String) -> String {
        guard let boundary = text.lastIndex(of: "\n") else { return joiningLines(text + "\n" + line) }
        let start = text.index(after: boundary)
        return String(text[..<start]) + joiningLines(String(text[start...]) + "\n" + line)
    }

    static func startsListItem(_ text: String) -> Bool {
        CaptureMarker(text) != nil
            || text.range(of: #"^\s*(?:[•◦▪‣⁃+*−–-]|(?:\d+|[A-Za-z])[.)])\s+"#, options: .regularExpression) != nil
    }

    private static func joiningItemLines(_ lines: [String]) -> String {
        var result = ""
        for line in lines {
            if result.isEmpty {
                result = line
            } else if startsListItem(line) {
                result += "\n" + line
            } else {
                result = joiningLastLine(result, with: line)
            }
        }
        return result
    }

    /// For an injected/line-based recognizer without geometry: preserve existing blank-line paragraphs and join
    /// wraps within each one. A single line keeps its internal spaces, as in the document path.
    static func joiningParagraphs(_ text: String) -> String {
        var paragraphs: [[String]] = [[]]
        for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                if !paragraphs[paragraphs.count - 1].isEmpty { paragraphs.append([]) }
            } else {
                paragraphs[paragraphs.count - 1].append(String(line))
            }
        }
        return paragraphs.filter { !$0.isEmpty }.map(joiningItemLines).joined(separator: "\n\n")
    }

    private static func median(_ values: [CGFloat]) -> CGFloat {
        guard !values.isEmpty else { return 0 }
        return values.sorted()[(values.count - 1) / 2]
    }

    private static func orderedLines(_ pieces: [RecognizedPiece]) -> [Line] {
        let pieces = pieces.map { RecognizedPiece(text: $0.text.trimmingCharacters(in: .whitespaces), box: $0.box) }
            .filter { !$0.text.isEmpty }
        var lines: [Line] = []
        for piece in pieces.sorted(by: { $0.box.midY > $1.box.midY }) {
            let best = lines.indices
                .map { (index: $0, overlap: lines[$0].overlap(with: piece.box)) }
                .filter { $0.overlap >= sameLineOverlap }
                .max { $0.overlap < $1.overlap }
            if let best { lines[best.index].add(piece) } else { lines.append(Line(piece)) }
        }
        return lines.sorted { $0.midY > $1.midY }
    }

    private struct Line {
        var pieces: [RecognizedPiece]
        var minY: CGFloat
        var maxY: CGFloat

        init(_ piece: RecognizedPiece) {
            pieces = [piece]
            minY = piece.box.minY
            maxY = piece.box.maxY
        }

        var midY: CGFloat { (minY + maxY) / 2 }
        var text: String { pieces.sorted { $0.box.minX < $1.box.minX }.map(\.text).joined(separator: " ") }

        var piece: RecognizedPiece {
            .init(text: text, box: pieces.map(\.box).reduce(CGRect.null) { $0.union($1) })
        }

        /// The vertical overlap between the line's span and `box`, as a share of the shorter of the two.
        func overlap(with box: CGRect) -> CGFloat {
            let shared = min(maxY, box.maxY) - max(minY, box.minY)
            let shorter = min(maxY - minY, box.height)
            guard shared > 0, shorter > 0 else { return 0 }
            return shared / shorter
        }

        mutating func add(_ piece: RecognizedPiece) {
            pieces.append(piece)
            minY = min(minY, piece.box.minY)
            maxY = max(maxY, piece.box.maxY)
        }
    }

    /// Join wraps without guessing word spelling. ASCII hyphens remain part of the word; only an explicit Unicode
    /// soft hyphen is removed. Vision document transcripts supply their own word joining when available.
    public static func joiningLines(_ text: String) -> String {
        let lines = text.split(omittingEmptySubsequences: false) { $0.isNewline }
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        var result = ""
        for line in lines {
            guard let last = result.last else {
                result = line
                continue
            }
            if last == "-" {
                let beforeHyphen = result.dropLast().last
                if beforeHyphen?.isLetter == true || beforeHyphen?.isNumber == true {
                    result += line  // A hard hyphen inside a compound: no space after it.
                } else if Self.joinsOptionPrefix(result, with: line) {
                    result += line  // A wrapped CLI option split after `--` or `-` (e.g. `set --` + `cache-dir=...`).
                } else {
                    result += " " + line  // A dash on its own ("–" typed as "-"): words on both sides.
                }
            } else if last == "\u{00AD}" {
                result.removeLast()
                result += line
            } else if CaptureScript.isUnspaced(last), let first = line.first, CaptureScript.isUnspaced(first) {
                result += line
            } else {
                result += " " + line
            }
        }
        return result.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Prepositions, participles, and option nouns that cannot end an English clause before a prose dash.
    private static let strongOptionIntroducers: Set<String> = [
        "adding", "disabling", "enabling", "flag", "including", "option", "passing", "setting", "specifying",
        "switch", "using", "via", "with", "without",
    ]

    /// English clause starters that are never CLI flag names after `--`, even following an option introducer.
    private static let nonFlagClauseStarters: Set<String> = [
        "a", "an", "and", "are", "as", "be", "but", "can", "has", "have", "if", "is", "it", "its", "may", "must",
        "or", "should", "so", "that", "the", "their", "them", "then", "these", "this", "those", "was", "were",
        "when", "where", "which", "while", "will", "you", "your",
    ]

    /// True when `prefix` ends with a standalone `--` (or `-` before `-name`) that was line-wrapped inside a CLI
    /// option token rather than acting as a spaced prose dash. Uses only syntactic and unambiguous context cues:
    /// option-value syntax (`=`, `_`), strong non-clause-ending introducers (`with --`, `option --`), a command-line
    /// prefix, or a following `flag`/`option` noun. General English verb clauses (`pass --`, `set --`, `use --`)
    /// before plain words are intentionally left spaced rather than guessed by grammar.
    static func joinsOptionPrefix(_ prefix: String, with nextLine: String) -> Bool {
        let trimmedPrefix = prefix.trimmingCharacters(in: .whitespaces)
        let trimmedNext = nextLine.trimmingCharacters(in: .whitespaces)
        let nextTokens = trimmedNext.split(whereSeparator: \.isWhitespace).map(String.init)
        guard let token = nextTokens.first, !token.isEmpty else { return false }
        if trimmedPrefix == "-" || trimmedPrefix.hasSuffix(" -") {
            return token.range(of: #"^-[a-z][A-Za-z0-9_-]*(?:=\S+)?$"#, options: .regularExpression) != nil
        }
        guard trimmedPrefix == "--" || trimmedPrefix.hasSuffix(" --") else { return false }
        let option = token.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?)]}\"'"))
        guard option.range(of: #"^[a-z][A-Za-z0-9_-]*(?:=\S+)?$"#, options: .regularExpression) != nil else {
            return false
        }
        if option.contains("=") || option.contains("_") { return true }
        guard !nonFlagClauseStarters.contains(option) else { return false }
        let beforeDashText = String(trimmedPrefix.dropLast(2)).trimmingCharacters(in: .whitespaces)
        let beforeWord = beforeDashText.split(whereSeparator: \.isWhitespace).last
            .map { String($0).trimmingCharacters(in: CharacterSet.punctuationCharacters).lowercased() }
        if let beforeWord, strongOptionIntroducers.contains(beforeWord) { return true }
        if !beforeDashText.isEmpty && CaptureWrapMeasure.isCommandLine(beforeDashText) { return true }
        guard !CaptureWrapMeasure.proseWords.contains(option) else { return false }
        let following = nextTokens.dropFirst().first?.trimmingCharacters(in: CharacterSet.punctuationCharacters)
            .lowercased()
        return following == "flag" || following == "option"
    }

    /// The toast's one-line preview: `text`'s lines joined by spaces, whitespace collapsed, at most `limit`
    /// characters (the toast truncates it to its width; this only keeps a long capture from being laid out whole).
    public static func preview(_ text: String, limit: Int = 200) -> String {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard line.count > limit else { return line }
        return String(line.prefix(limit)) + "…"
    }
}

/// The toast's clipboard state. Fallback text has no alternate representation. Structured captures offer Markdown
/// for headings, lists and tables even when its string equals clean text, because that mode also carries HTML.
/// Paragraph-only captures copy as text.
public struct CaptureResult: Sendable, Equatable {
    public let original: String
    public let markdown: String?
    public let html: String?
    public private(set) var isMarkdown = false

    public init(text: String) {
        original = text
        markdown = nil
        html = nil
    }

    public init(document: CaptureDocument) {
        original = document.text
        let structured = document.blocks.contains {
            if case .paragraph = $0 { return false }; return true
        }
        markdown = structured ? document.markdown : nil
        html = structured ? document.html : nil
    }

    public var copied: String { isMarkdown ? markdown ?? original : original }
    public var copiedHTML: String? { isMarkdown ? html : nil }
    var offersFormatSwitch = true
    public var canToggle: Bool { offersFormatSwitch && markdown != nil }
    public var actionTitle: String { isMarkdown ? "Copy as Text" : "Copy as Markdown" }

    @discardableResult public mutating func toggle() -> String {
        guard canToggle else { return copied }
        isMarkdown.toggle()
        return copied
    }
}
