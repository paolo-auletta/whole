import CoreGraphics
import Foundation

/// Tells code from a document that's merely set in a monospaced font: notes, a letter, a README in an editor. The
/// font says where the characters are, not what they are, so each section is judged by what it says.
///
/// Nothing here knows a programming or human language. Code has symbols where prose has words; prose wraps at an edge,
/// ends its sentences and lists things with bullets. QUICK-CAPTURE.md § Monospaced text.
enum CaptureCodeSections {
    private enum Kind { case code, prose, unclear }

    private struct Section {
        var rows: Range<Int>
        var kind: Kind
        var indent: CGFloat
    }

    /// The rows of `block` that are code, one range per run. Everything else goes back to the page as it was read.
    /// `isInset` says the text around it is in another font, which makes it code unless it reads as prose.
    static func code(in block: CaptureCode.Block, isInset: Bool) -> [Range<Int>] {
        let rows = block.rows
        guard block.pitch > 0 else { return [0..<rows.count] }
        let steps = zip(rows, rows.dropFirst()).map { ($0.box.midY - $1.box.midY) / block.pitch }
        var starts = [0]
        for (index, step) in steps.enumerated() where step > CaptureThresholds.sectionStep { starts.append(index + 1) }
        var sections = zip(starts, starts.dropFirst() + [rows.count]).map { start, end in
            Section(
                rows: start..<end, kind: kind(Array(rows[start..<end])),
                indent: rows[start..<end].map(\.box.minX).min() ?? 0)
        }
        // A whole sentence on its own is the page talking, unless a prompt says it's a terminal.
        if !rows.contains(where: {
            ["$ ", "% ", "# ", "> "].contains($0.text.trimmingCharacters(in: .whitespaces).prefix(2))
        }) {
            for index in sections.indices where sections[index].kind == .unclear && sections[index].rows.count == 1 {
                if isSentence(rows[sections[index].rows.lowerBound].text, words: 6) { sections[index].kind = .prose }
            }
        }
        guard let last = sections.lastIndex(where: { $0.kind == .code }) else {
            // Plain commands (`git fetch origin`) have no symbols to go by.
            let texts = sections.map { rows[$0.rows].map(\.text).joined(separator: " ") }
            let isPlain =
                sections.allSatisfy { $0.kind == .unclear } && texts.filter { isSentence($0) }.count * 2 < texts.count
            let isCommands = rows.allSatisfy { CaptureScript.startsLowercase($0.text) && !isSentence($0.text) }
            return isPlain && (isInset || isCommands) ? [0..<rows.count] : []
        }

        // A docstring wraps like prose, but it's indented under the code above it and more code follows.
        for index in sections.indices.dropFirst() where index < last && sections[index - 1].kind == .code {
            if sections[index].kind != .code, sections[index].indent > sections[index - 1].indent + block.width {
                sections[index].kind = .code
            }
        }
        let isDocument = sections.contains { $0.kind == .prose }
        // A blank row is one more row. The space between two paragraphs is whatever the page chose.
        func isSpaced(_ index: Int) -> Bool {
            let step = steps[sections[index].rows.lowerBound - 1]
            return abs(step - step.rounded()) <= CaptureThresholds.blankRowTolerance
        }
        func belongs(_ index: Int) -> Bool {
            sections[index].kind == .unclear
                && !(isDocument && isSentence(rows[sections[index].rows].map(\.text).joined(separator: " ")))
        }
        for index in sections.indices.dropFirst() where sections[index - 1].kind == .code {
            if belongs(index), isSpaced(index) { sections[index].kind = .code }
        }
        for index in sections.indices.dropLast().reversed() where sections[index + 1].kind == .code {
            if belongs(index), isSpaced(index + 1) { sections[index].kind = .code }
        }

        var result: [Range<Int>] = []
        for index in sections.indices where sections[index].kind == .code {
            if index > 0, sections[index - 1].kind == .code, let run = result.last {
                result[result.count - 1] = run.lowerBound..<sections[index].rows.upperBound
            } else {
                result.append(sections[index].rows)
            }
        }
        return result.filter { $0.count > 1 }
    }

    private static func kind(_ rows: [RecognizedPiece]) -> Kind {
        // `INFO Listening`, `FROM customers`, but not a paragraph all in capitals.
        let named = rows.filter { row in
            let words = row.text.split(separator: " ").prefix(2).map { $0.count > 2 && $0.allSatisfy(\.isUppercase) }
            return words == [true, false]
        }.count
        if named > 1, named * 2 >= rows.count { return .code }
        let words = rows.reduce(0) { $0 + $1.text.split(separator: " ").count }
        let breaks = CapturedText.reflow(rows).filter(\.isNewline).count
        let isWrapped = rows.count > 1 && breaks * 2 < rows.count - 1 && words >= rows.count * 4
        // A paragraph can mention `load()`; only its layout would make it code.
        let code = rows.filter { isWrapped ? hasCodeLayout($0.text) : isCode($0.text) }.count
        if code * 3 >= rows.count { return .code }
        if isWrapped || rows.contains(where: { CaptureMarker($0.text) != nil }) { return .prose }
        return .unclear
    }

    /// Whether a row has the symbols of code, a command, a log or a table drawn with spaces.
    static func isCode(_ row: String) -> Bool {
        let marker = CaptureMarker(row)
        if marker?.isBullet == true || marker?.number != nil { return isMostlySymbols(marker?.content ?? "") }
        let text = marker?.content ?? row.trimmingCharacters(in: .whitespaces)
        if hasCodeLayout(text) { return true }
        if ["==", "=>", "::", "&&", "||", "!=", "+=", "</", "/>", "()"].contains(where: text.contains) { return true }
        let words = text.split(separator: " ")
        // `total = 0`, not `the total = what everyone paid that month`.
        if let equals = words.firstIndex(of: "="), equals <= 4, words.count - equals <= 6 { return true }
        // `runs-on: macos-latest`, as in YAML. A note's `Seats: 12` starts with a capital.
        if words.count <= 4, let key = words.first, key.count > 1, key.last == ":",
            CaptureScript.startsLowercase(String(key))
        {
            return true
        }
        return isMostlySymbols(text)
    }

    /// Whether a row opens, closes or lines up like code.
    private static func hasCodeLayout(_ row: String) -> Bool {
        let text = row.trimmingCharacters(in: .whitespaces)
        guard let first = text.first, let last = text.last, CaptureMarker(text)?.isBullet != true else { return false }
        return "{};\\=".contains(last) || text.hasSuffix("(") || text.hasSuffix("[")
            || "{}[]<@$%/#|\\├└│".contains(first) || text.hasPrefix("--") || text.hasPrefix("```")
            || text.hasPrefix("\"\"\"")
            || text.contains("  ")  // Columns lined up with spaces.
    }

    /// Whether at least two fifths of `text` is in words no sentence has: `readFile(path`, `2026-03-14`, `--force`.
    private static func isMostlySymbols(_ text: String) -> Bool {
        let words = text.split(separator: " ")
        let symbols = words.filter(isSymbol).reduce(0) { $0 + $1.count }
        return symbols * 5 >= words.reduce(0) { $0 + $1.count } * 2 && symbols > 0
    }

    private static func isSymbol(_ word: Substring) -> Bool {
        let core = word.trimmingCharacters(in: CharacterSet(charactersIn: ".,:;!?\"'“”‘’«»„()¿¡…*"))
        guard core.contains(where: { $0.isLetter || $0.isNumber }) else { return false }
        if core.contains(where: "_/\\=<>{}[]()$@#|~^+:".contains) || core.hasPrefix("-") { return true }
        if core.filter({ $0 == "-" }).count > 1, core.contains(where: \.isNumber) { return true }  // A date or an id.
        if zip(core, core.dropFirst()).contains(where: { $0.isLowercase && $1.isUppercase }) { return true }
        // `np.array`, not `1.Open`, where Vision missed the space.
        return zip(core, core.dropFirst()).contains { $0 == "." && $1.isLetter } && core.first?.isLetter == true
    }

    /// Enough words, ending the way a sentence does.
    private static func isSentence(_ row: String, words: Int = 4) -> Bool {
        let text = row.trimmingCharacters(in: .whitespaces)
        return text.split(separator: " ").count >= words && text.last.map { ".!?:…。؟".contains($0) } == true
    }
}
