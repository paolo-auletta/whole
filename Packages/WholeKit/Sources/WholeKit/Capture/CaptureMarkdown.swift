import Foundation

extension CaptureDocument {
    /// Escape only syntax that would consume literal OCR characters. In particular arithmetic, intraword
    /// underscores, ordinary ampersands, Windows paths and comparison operators stay readable in chat inputs.
    static func escapeMarkdown(_ text: String, tableCell: Bool = false, listItem: Bool = false) -> String {
        if tableCell {
            return escapeMarkdownParagraph(text, tableCell: true, listItem: listItem).joined(separator: "\n")
        }
        return text.components(separatedBy: "\n\n").enumerated().map { index, paragraph in
            escapeMarkdownParagraph(paragraph, listItem: listItem && index == 0).joined(separator: "\n")
        }.joined(separator: "\n\n")
    }

    /// Escapes every line in a single Markdown paragraph (or table cell) while pairing inline delimiters (`*`, `_`,
    /// `~`, and link syntax) across preserved line breaks so delimiters on separate lines never form emphasis or links.
    static func escapeMarkdownParagraph(
        _ paragraph: String, tableCell: Bool = false, listItem: Bool = false, hardBreaks: Bool = false
    ) -> [String] {
        let rawLines = paragraph.components(separatedBy: "\n")
        let lines = rawLines.enumerated().map { index, line in
            hardBreaks && index < rawLines.count - 1
                ? line.replacingOccurrences(of: #"[ \t]+$"#, with: "", options: .regularExpression)
                : line
        }
        var flat: [Character] = []
        var positions: [(line: Int, offset: Int)?] = []
        for (lineIndex, line) in lines.enumerated() {
            for (offset, character) in line.enumerated() {
                flat.append(character)
                positions.append((lineIndex, offset))
            }
            if lineIndex < lines.count - 1 {
                let separator: [Character] = hardBreaks ? ["\\", "\n"] : tableCell ? ["<", "b", "r", ">"] : ["\n"]
                flat.append(contentsOf: separator)
                positions.append(contentsOf: Array(repeating: nil, count: separator.count))
            }
        }
        var emphasisByLine = Array(repeating: Set<Int>(), count: lines.count)
        for index in emphasisDelimiters(flat) {
            if let position = positions[index] {
                emphasisByLine[position.line].insert(position.offset)
            }
        }
        let joined = lines.joined(separator: "\n")
        let link =
            joined.contains("](") || joined.contains("][")
            || joined.range(of: #"(?m)^ {0,3}\[[^\]]+\]:"#, options: .regularExpression) != nil
        let lineSeparator = hardBreaks ? "\\\n" : tableCell ? "<br>" : "\n"
        var tailByLine: [String] = []
        var tail = ""
        for line in lines.reversed() {
            tailByLine.append(tail)
            tail = lineSeparator + line + tail
        }
        tailByLine.reverse()
        return lines.enumerated().map { index, line in
            escapeLine(
                line,
                paragraphTail: tailByLine[index],
                escapedEmphasis: emphasisByLine[index],
                link: link,
                tableCell: tableCell,
                listItem: listItem && index == 0,
                continuationLine: index > 0)
        }
    }

    /// Renders a single paragraph with `\` hard line breaks and verifies it through Foundation's CommonMark parser
    /// whenever Markdown metacharacters are present, falling back to conservative ASCII punctuation escaping if any
    /// syntax would still consume text, leak backslashes, or introduce unintended formatting/HTML.
    static func renderMarkdownParagraph(_ paragraph: String, indent: String = "", listItem: Bool = false) -> String {
        let minimalLines = escapeMarkdownParagraph(paragraph, listItem: listItem, hardBreaks: true)
        let minimal = joinHardBreakLines(minimalLines, indent: indent)
        guard containsMarkdownMeta(paragraph) else { return minimal }
        let expected = normalizedHardBreakText(paragraph)
        let probeLines = joinHardBreakLines(minimalLines, indent: "")
        let probe = listItem ? "- " + probeLines : probeLines
        if isLiteralCommonMark(probe, expected: expected, allowListItem: listItem) {
            return minimal
        }
        let conservativeLines = escapeMarkdownParagraphConservatively(paragraph, tableCell: false, hardBreaks: true)
        return joinHardBreakLines(conservativeLines, indent: indent)
    }

    /// Renders a single GFM table cell with `<br>` line breaks and verifies it through Foundation's CommonMark parser.
    static func renderMarkdownTableCell(_ cell: String) -> String {
        let minimal = escapeMarkdownParagraph(cell, tableCell: true).joined(separator: "<br>")
        guard containsMarkdownMeta(cell) else { return minimal }
        let expected = "H" + cell.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\n", with: "<br>")
        let probe = "| H |\n| --- |\n| \(minimal) |"
        if isLiteralCommonMark(probe, expected: expected, allowTable: true) {
            return minimal
        }
        return escapeMarkdownParagraphConservatively(cell, tableCell: true, hardBreaks: false).joined(separator: "<br>")
    }

    /// Renders an ATX heading line and verifies that its inline text stays literal in CommonMark.
    static func renderMarkdownHeading(_ text: String, level: Int) -> String {
        let singleLine = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        var title = escapeMarkdown(singleLine)
        if let closing = title.range(of: #"(?<= )#+$"#, options: .regularExpression) {
            title.replaceSubrange(closing, with: title[closing].map { "\\" + String($0) }.joined())
        }
        let prefix = String(repeating: "#", count: max(1, min(3, level))) + " "
        let rendered = prefix + title
        guard containsMarkdownMeta(singleLine) else { return rendered }
        if isLiteralCommonMark(rendered, expected: singleLine, allowHeading: true) {
            return rendered
        }
        let fallback = escapeLineConservatively(singleLine)
        return prefix + fallback
    }

    private static func joinHardBreakLines(_ lines: [String], indent: String) -> String {
        lines.enumerated().map { index, escaped in
            guard index < lines.count - 1 else { return escaped }
            // An odd run of trailing backslashes means the final backslash is literal and unescaped; pair it before
            // appending the Markdown hard-break backslash.
            let trailingBackslashes = escaped.reversed().prefix { $0 == "\\" }.count
            return escaped + (trailingBackslashes.isMultiple(of: 2) ? "\\" : "\\\\")
        }.joined(separator: "\n" + indent)
    }

    private static func normalizedHardBreakText(_ paragraph: String) -> String {
        let rawLines = paragraph.components(separatedBy: "\n")
        return rawLines.enumerated().map { index, line in
            let trimmedRight =
                index < rawLines.count - 1
                ? line.replacingOccurrences(of: #"[ \t]+$"#, with: "", options: .regularExpression)
                : line
            return trimmedRight.replacingOccurrences(of: #"^[ \t]+"#, with: "", options: .regularExpression)
        }.joined(separator: "\n").replacingOccurrences(of: #"[ \t]+$"#, with: "", options: .regularExpression)
    }

    private static func containsMarkdownMeta(_ text: String) -> Bool {
        text.utf8.contains { byte in
            switch byte {
            case 33, 35, 38, 40, 41, 42, 43, 45, 46, 60, 61, 62, 91, 92, 93, 95, 96, 124, 126:
                return true
            default:
                return false
            }
        }
    }

    private static func isLiteralCommonMark(
        _ markdown: String,
        expected: String,
        allowListItem: Bool = false,
        allowHeading: Bool = false,
        allowTable: Bool = false
    ) -> Bool {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .full)
        guard let parsed = try? AttributedString(markdown: markdown, options: options) else { return false }
        let actual = String(parsed.characters)
        if allowTable {
            let trimmedActual = actual.replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
            let trimmedExpected = expected.replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
            guard actual == expected || trimmedActual == trimmedExpected else { return false }
        } else {
            guard actual == expected else { return false }
        }
        let forbiddenInline: InlinePresentationIntent = [
            .emphasized, .stronglyEmphasized, .strikethrough, .code, .blockHTML,
        ]
        for run in parsed.runs {
            if let inline = run.inlinePresentationIntent {
                if !inline.intersection(forbiddenInline).isEmpty { return false }
                if inline.contains(.inlineHTML) {
                    let runText = String(parsed[run.range].characters)
                    if !(allowTable && runText.replacingOccurrences(of: "<br>", with: "").isEmpty) { return false }
                }
            }
            if let presentation = run.presentationIntent {
                for component in presentation.components {
                    switch component.kind {
                    case .paragraph:
                        break
                    case .header:
                        if !allowHeading { return false }
                    case .unorderedList, .listItem:
                        if !allowListItem { return false }
                    case .table, .tableHeaderRow, .tableRow, .tableCell:
                        if !allowTable { return false }
                    default:
                        return false
                    }
                }
            }
        }
        return true
    }

    private static func escapeMarkdownParagraphConservatively(
        _ paragraph: String, tableCell: Bool, hardBreaks: Bool
    ) -> [String] {
        let rawLines = paragraph.components(separatedBy: "\n")
        return rawLines.enumerated().map { index, line in
            let normalized =
                hardBreaks && index < rawLines.count - 1
                ? line.replacingOccurrences(of: #"[ \t]+$"#, with: "", options: .regularExpression)
                : line
            return escapeLineConservatively(normalized, tableCell: tableCell)
        }
    }

    private static func escapeLineConservatively(_ text: String, tableCell: Bool = false) -> String {
        let scalars = Array(text.unicodeScalars)
        var result = ""
        for index in scalars.indices {
            let scalar = scalars[index]
            if scalar == "&" {
                let suffix = String(String.UnicodeScalarView(scalars[index...]))
                if suffix.range(
                    of: #"^&(?:[A-Za-z][A-Za-z0-9]*|#[0-9]+|#[xX][0-9A-Fa-f]+);"#,
                    options: .regularExpression) != nil
                {
                    result += "&amp;"
                    continue
                }
            }
            if isASCIIPunctuationScalar(scalar) && (tableCell || (scalar.value != 34 && scalar.value != 39)) {
                result += "\\"
            }
            result.unicodeScalars.append(scalar)
        }
        return result
    }

    private static func isASCIIPunctuationScalar(_ scalar: UnicodeScalar) -> Bool {
        let value = scalar.value
        return (33...47).contains(value) || (58...64).contains(value) || (91...96).contains(value)
            || (123...126).contains(value)
    }

    private static func escapeLine(
        _ text: String,
        paragraphTail: String,
        escapedEmphasis: Set<Int>,
        link: Bool,
        tableCell: Bool,
        listItem: Bool,
        continuationLine: Bool
    ) -> String {
        let characters = Array(text)
        var escaped = escapedEmphasis
        if listItem, text.range(of: #"^\[[ xX]\](?=\s|$)"#, options: .regularExpression) != nil { escaped.insert(0) }
        var result = ""
        let firstContent = characters.firstIndex { !$0.isWhitespace }
        // Block punctuation is escaped at its actual offset, after up to three leading spaces.
        if let block = text.range(
            of: #"^ {0,3}(?:#{1,6}(?=\s|$)|>|[-+*](?=\s|$)|(?:[-*_][ \t]*){3,}$|=+[ \t]*$|~{3,})"#,
            options: .regularExpression)
        {
            let prefix = text[..<block.upperBound]
            if let first = prefix.firstIndex(where: { !$0.isWhitespace }) {
                escaped.insert(text.distance(from: text.startIndex, to: first))
            }
        } else if continuationLine, let setext = text.range(of: #"^ {0,3}-+[ \t]*$"#, options: .regularExpression) {
            let prefix = text[..<setext.upperBound]
            if let first = prefix.firstIndex(where: { !$0.isWhitespace }) {
                escaped.insert(text.distance(from: text.startIndex, to: first))
            }
        }
        if let number = text.range(of: #"^ {0,3}\d{1,9}[.)](?=\s|$)"#, options: .regularExpression) {
            escaped.insert(text.distance(from: text.startIndex, to: number.upperBound) - 1)
        }
        for index in characters.indices {
            let character = characters[index]
            let next = index + 1 < characters.count ? characters[index + 1] : nil
            if character == "&",
                textSuffix(characters, from: index).range(
                    of: #"^&(?:[A-Za-z][A-Za-z0-9]*|#[0-9]+|#[xX][0-9A-Fa-f]+);"#,
                    options: .regularExpression) != nil
            {
                result += "&amp;"
                continue
            }
            if character == "`"
                || (character == "\\" && (next.map(isASCIIPunctuation) == true || (tableCell && next == nil)))
                || (character == "<"
                    && htmlOrAutolink(
                        textSuffix(characters, from: index) + paragraphTail,
                        blockStart: index == firstContent && index <= 3))
                || (character == "[" && link)
                || (character == "|" && tableCell)
                || escaped.contains(index)
            {
                result += "\\"
            }
            result.append(character)
        }
        return result
    }

    private static func textSuffix(_ characters: [Character], from index: Int) -> String {
        String(characters[index...])
    }

    private static func htmlOrAutolink(_ suffix: String, blockStart: Bool) -> Bool {
        if blockStart,
            suffix.range(
                of: #"^<(?:[?]|![A-Z]|!--|!\[CDATA\[|(?i:script|pre|style|textarea)(?=[\s>]|$))"#,
                options: .regularExpression) != nil
        {
            return true
        }
        if suffix.range(
            of:
                #"^<(?:[A-Za-z][A-Za-z0-9+.-]{1,31}:[^<>\s]*|[A-Za-z0-9.!#$%&'*+/=?^_`{|}~-]+@[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?)*)>"#,
            options: .regularExpression) != nil
        {
            return true
        }
        return suffix.range(
            of:
                #"^<(?:!--(?:[\s\S]*?-->|->|>)|\?[\s\S]*?\?>|!\[CDATA\[[\s\S]*?\]\]>|![A-Z][^>]*>|/[A-Za-z][A-Za-z0-9-]*\s*>|[A-Za-z][A-Za-z0-9-]*(?:\s+[A-Za-z_:][A-Za-z0-9_.:-]*(?:\s*=\s*(?:[^\s"'=<>`]+|'[^']*'|"[^"]*"))?)*\s*/?>)"#,
            options: .regularExpression) != nil
    }

    private static func isASCIIPunctuation(_ character: Character) -> Bool {
        guard character.unicodeScalars.count == 1, let scalar = character.unicodeScalars.first else {
            return false
        }
        return isASCIIPunctuationScalar(scalar)
    }

    private static func punctuation(_ character: Character?) -> Bool {
        guard let character else { return false }
        return character.unicodeScalars.allSatisfy {
            CharacterSet.punctuationCharacters.contains($0) || CharacterSet.symbols.contains($0)
        }
    }

    /// Pair possible flanking runs. Unmatched delimiters remain literal without adding a format button.
    private static func emphasisDelimiters(_ characters: [Character]) -> Set<Int> {
        var openers: [Character: [Range<Int>]] = [:]
        var strikeOpeners: [Int: [Range<Int>]] = [:]
        var escaped: Set<Int> = []
        var index = 0
        while index < characters.count {
            let marker = characters[index]
            guard marker == "*" || marker == "_" || marker == "~" else { index += 1; continue }
            let start = index
            while index < characters.count && characters[index] == marker { index += 1 }
            let before = start > 0 ? characters[start - 1] : nil
            let after = index < characters.count ? characters[index] : nil
            let beforeSpace = before?.isWhitespace ?? true
            let afterSpace = after?.isWhitespace ?? true
            let left = !afterSpace && (!punctuation(after) || beforeSpace || punctuation(before))
            let right = !beforeSpace && (!punctuation(before) || afterSpace || punctuation(after))
            let canOpen = left && (marker != "_" || !right || punctuation(before))
            let canClose = right && (marker != "_" || !left || punctuation(after))
            if marker == "~" {
                let length = index - start
                guard length <= 2 else { continue }
                if canClose, let opener = strikeOpeners[length]?.popLast() {
                    escaped.formUnion(opener)
                    escaped.formUnion(start..<index)
                } else if canOpen {
                    strikeOpeners[length, default: []].append(start..<index)
                }
                continue
            }
            if canClose, let opener = openers[marker]?.popLast() {
                escaped.formUnion(opener)
                escaped.formUnion(start..<index)
            } else if canOpen {
                openers[marker, default: []].append(start..<index)
            }
        }
        return escaped
    }
}
