import CoreGraphics
import Foundation

/// Vision can read neighboring cells as one line (`Frankfurt Available`), and then places its words evenly, so the gap
/// between them is lost. The line's own ends are right, though: letter widths measured in from both of them leave the
/// gap in the middle. QUICK-CAPTURE.md § Cells.
enum CaptureColumns {
    /// `source` with those lines split, apart from the ones inside `code`, whose spacing is its own.
    static func prepare(_ source: CaptureDocumentInput, code: [CGRect]) -> CaptureDocumentInput {
        var input = source
        for index in input.tables.indices { split(&input, table: index) }
        splitLoose(&input, code: code)
        return input
    }

    /// One line measured against the letter widths around it.
    private struct Measure {
        let line: RecognizedPiece
        let words: [String]
        let letters: Letters
        /// An average character.
        let unit: CGFloat

        init?(_ line: RecognizedPiece, letters: Letters) {
            words = line.text.split(whereSeparator: \.isWhitespace).map(String.init)
            guard (2...8).contains(words.count), letters.scale > 0 else { return nil }
            self.line = line
            self.letters = letters
            unit = letters.width(line.text) / CGFloat(max(1, line.text.count))
        }

        func width(_ range: Range<Int>) -> CGFloat {
            letters.width(words[range].joined(separator: " "))
        }
        /// The room the words leave, beyond ordinary spaces.
        var slack: CGFloat { line.box.width - width(0..<words.count) }
        /// Where word `index` starts when everything from it on is one cell.
        func start(_ index: Int) -> CGFloat { line.box.maxX - width(index..<words.count) }

        /// The line cut before each word in `breaks`. `starts` has where every part but the first begins.
        func parts(_ breaks: [Int], starts: [CGFloat]) -> [RecognizedPiece] {
            let bounds = [0] + breaks + [words.count]
            return zip(bounds, bounds.dropFirst()).enumerated().map { part, range in
                let left = part == 0 ? line.box.minX : starts[part - 1]
                let right = part == breaks.count ? line.box.maxX : left + width(range.0..<range.1)
                return RecognizedPiece(
                    text: words[range.0..<range.1].joined(separator: " "),
                    box: CGRect(x: left, y: line.box.minY, width: max(right - left, unit), height: line.box.height))
            }
        }
    }

    /// How wide text is in the font most of `lines` has.
    private struct Letters {
        var scale: CGFloat

        func width(_ text: String) -> CGFloat { scale * CaptureTypography.referenceWidth(text) }
    }

    /// `share` is how much of the text may be narrower: joined lines count as wide, so few lines need a lower one.
    private static func letters(_ lines: [RecognizedPiece], share: CGFloat) -> Letters {
        let values = lines.compactMap { line in
            CaptureTypography.advance(of: line).map { (scale: $0, weight: line.text.count) }
        }.sorted { $0.scale < $1.scale }
        let total = values.reduce(0) { $0 + $1.weight }
        var count = 0
        for value in values {
            count += value.weight
            if CGFloat(count) >= CGFloat(total) * share { return .init(scale: value.scale) }
        }
        return .init(scale: 0)
    }

    private static func replace(
        _ line: RecognizedPiece, with parts: [RecognizedPiece], in input: inout CaptureDocumentInput
    ) {
        input.paragraphs = input.paragraphs.flatMap { paragraph -> [CaptureDocumentInput.Paragraph] in
            guard let index = paragraph.lines.firstIndex(of: line) else { return [paragraph] }
            func rest(_ lines: ArraySlice<RecognizedPiece>) -> [CaptureDocumentInput.Paragraph] {
                if lines.isEmpty { return [] }
                let box = lines.map(\.box).reduce(CGRect.null) { $0.union($1) }
                return [.init(lines: Array(lines), box: box, isTitle: paragraph.isTitle)]
            }
            return rest(paragraph.lines[..<index]) + parts.map { .init(lines: [$0], box: $0.box) }
                + rest(paragraph.lines[(index + 1)...])
        }
    }

    // MARK: Cells of a table Vision found

    private static func split(_ input: inout CaptureDocumentInput, table index: Int) {
        let table = input.tables[index]
        let columns = Set(table.cells.filter { $0.columns.count == 1 }.map(\.columns.lowerBound)).sorted()
        guard columns.count >= 2 else { return }
        // A cell's box reaches out to its text, so a joined line pulls its left edge back.
        let edges = columns.map { column in
            table.cells.filter { $0.columns == column...column }.compactMap(\.box?.minX).max() ?? table.box.minX
        }
        let right = table.cells.compactMap(\.box?.maxX).max() ?? table.box.maxX
        let all = Array(Set(input.paragraphs.flatMap(\.lines)))
        // Joined lines look wide, and a small table can have more of them than others: the page's text says too.
        let own = letters(all.filter { CaptureDocument.covers($0.box, by: table.box) }, share: 1 / 3)
        let page = letters(input.allTypographyLines, share: 1 / 2)
        let letters = page.scale > own.scale * 0.85 && page.scale < own.scale ? page : own

        for row in Set(table.cells.map(\.rows.lowerBound)).sorted() {
            let cells = columns.compactMap { column in
                input.tables[index].cells.firstIndex { $0.rows == row...row && $0.columns == column...column }
            }
            guard cells.count == columns.count else { continue }
            func text(_ column: Int) -> String { input.tables[index].cells[cells[column]].text }
            func isEmpty(_ column: Int) -> Bool { text(column).allSatisfy(\.isWhitespace) }
            // Two of a row's pairs can be joined.
            for holder in columns.indices where !isEmpty(holder) && columns.indices.contains(where: isEmpty) {
                let held = text(holder).split(whereSeparator: \.isWhitespace).map(String.init)
                guard let box = input.tables[index].cells[cells[holder]].box,
                    let line = all.first(where: {
                        $0.box.midY > box.minY && $0.box.midY < box.maxY
                            && $0.box.maxX > box.minX && $0.box.minX < box.maxX
                            && $0.text.split(whereSeparator: \.isWhitespace).map(String.init) == held
                    }),
                    let measure = Measure(line, letters: letters),
                    let left = edges.lastIndex(where: { $0 <= line.box.minX + measure.unit * 1.5 })
                else { continue }
                // The line can also reach back over the column before its own.
                guard
                    let (first, cut) = [left, holder].compactMap({ first in
                        (aligned(measure, from: first, edges: edges) { column, part in
                            // The same kind of value as its column's other cells.
                            isAmount(part)
                                && input.tables[index].cells.contains {
                                    $0.columns == column...column && $0.rows != row...row && isAmount($0.text)
                                }
                        }
                            ?? (measure.slack >= measure.unit * 0.6
                                ? cut(measure, from: first, edges: edges, right: right) : nil))
                            .map { (first, $0) }
                    }).first(where: { first, cut in
                        (first...(first + cut.breaks.count)).allSatisfy { $0 == holder || isEmpty($0) }
                    })
                else { continue }
                let targets = Array(first...(first + cut.breaks.count))
                let parts = measure.parts(cut.breaks, starts: cut.starts)
                input.tables[index].cells[cells[holder]].text = ""
                for (part, column) in zip(parts, targets) {
                    input.tables[index].cells[cells[column]].text = part.text
                }
                // The proposed boxes followed the joined line, so they'd claim their neighbor's text.
                for column in columns.indices {
                    guard let box = input.tables[index].cells[cells[column]].box else { continue }
                    let part = zip(parts, targets).first { $0.1 == column }?.0.box
                    let left = min(edges[column], part?.minX ?? .infinity)
                    let end = column + 1 < edges.count ? max(edges[column + 1], part?.maxX ?? 0) : right
                    input.tables[index].cells[cells[column]].box = CGRect(
                        x: left, y: box.minY, width: max(end - left, .ulpOfOne), height: box.height)
                }
                replace(line, with: parts, in: &input)
            }
        }
    }

    /// Vision's own word positions, when words start at the next columns. One could by chance, so then a part has to
    /// belong (`fits`) where it lands.
    private static func aligned(
        _ measure: Measure, from first: Int, edges: [CGFloat], fits: (Int, String) -> Bool
    ) -> (breaks: [Int], starts: [CGFloat])? {
        let words = measure.line.words
        guard words.map(\.text) == measure.words else { return nil }
        var breaks: [Int] = []
        for column in edges.indices where column > first && edges[column] < measure.line.box.maxX - measure.unit {
            guard
                let word = words.indices.first(where: {
                    $0 > breaks.last ?? 0 && abs(words[$0].minX - edges[column]) <= measure.unit
                })
            else { return nil }
            breaks.append(word)
        }
        guard let split = breaks.first else { return nil }
        guard
            breaks.count >= 2 || fits(first, measure.words[..<split].joined(separator: " "))
                || fits(first + 1, measure.words[split...].joined(separator: " "))
        else { return nil }
        return (breaks, breaks.map { words[$0].minX })
    }

    /// Where to cut a line that starts in column `first` so each part fits its own column and the last one, measured
    /// back from the line's end, starts in the column it reaches.
    private static func cut(
        _ measure: Measure, from first: Int, edges: [CGFloat], right: CGFloat
    ) -> (breaks: [Int], starts: [CGFloat])? {
        let count = measure.words.count
        func end(_ column: Int) -> CGFloat { column + 1 < edges.count ? edges[column + 1] : right }
        var best: (breaks: [Int], starts: [CGFloat], room: CGFloat)?
        func search(_ breaks: [Int], _ column: Int) {
            let from = breaks.last ?? 0
            if !breaks.isEmpty {
                let start = measure.start(from)
                let before = breaks.count == 1 ? measure.line.box.minX + measure.width(0..<from) : edges[column - 1]
                if start >= edges[column] - measure.unit, start < end(column),
                    start - before >= measure.unit * 0.6
                {
                    // Two cuts can both fit: the parts should sit at the start of their columns.
                    let room = abs(start - edges[column])
                    if best.map({ room < $0.room }) ?? true {
                        let middle = breaks.indices.dropLast().map { edges[first + 1 + $0] }
                        best = (breaks, middle + [start], room)
                    }
                }
            }
            guard column + 1 < edges.count else { return }
            for next in (from + 1)..<max(from + 1, count) {
                let left = breaks.isEmpty ? measure.line.box.minX : edges[column]
                guard left + measure.width(from..<next) <= end(column) + measure.unit else { break }
                search(breaks + [next], column + 1)
            }
        }
        search([], first)
        return best.map { ($0.breaks, $0.starts) }
    }

    // MARK: Rows Vision didn't take for a table

    /// A table with no lines around its cells can reach us as loose text, some of its rows in one piece. Three rows in a
    /// run have to agree on where the second cell starts.
    private static func splitLoose(_ input: inout CaptureDocumentInput, code: [CGRect]) {
        let taken = code + input.tables.map(\.box) + input.lists.flatMap(\.items).map(\.box)
        let loose = input.paragraphs.filter { paragraph in
            !paragraph.isTitle && !paragraph.isCode && paragraph.lines.count == 1
                && !taken.contains { CaptureDocument.covers(paragraph.box, by: $0) }
                && CaptureMarker(paragraph.lines[0].text) == nil
        }.compactMap(\.lines.first)
        guard loose.count >= 3 else { return }
        let letters = letters(input.allTypographyLines, share: 1 / 2)
        let rows = CaptureLayout.visualRows(
            loose.enumerated().map {
                .init(box: $1.box, block: .paragraph($1.text), lineCount: 1, paragraphIndex: $0)
            }
        ).map { $0.elements.compactMap(\.paragraphIndex).map { loose[$0] } }

        /// Where this row's second cell can start: a piece of its own, or a word after a gap.
        func starts(_ row: [RecognizedPiece]) -> [(x: CGFloat, word: Int?)] {
            if row.count == 2 { return [(row[1].box.minX, nil)] }
            guard row.count == 1, let measure = Measure(row[0], letters: letters),
                measure.slack >= measure.unit * 1.2
            else { return [] }
            return (1..<measure.words.count).map { (measure.start($0), $0) }
        }
        /// The widest row leaves only an ordinary space before its number.
        func endsInAmount(_ row: [RecognizedPiece], below above: [RecognizedPiece]) -> Bool {
            guard row.count == 1, let end = above.last?.box.maxX, abs(row[0].box.maxX - end) <= row[0].box.height * 0.5
            else { return false }
            let words = row[0].text.split(whereSeparator: \.isWhitespace)
            return words.count > 1 && words.last.map { isAmount(String($0)) } == true
        }
        var index = 0
        while index < rows.count {
            guard !starts(rows[index]).isEmpty else {
                index += 1
                continue
            }
            var end = index + 1
            while end < rows.count, !starts(rows[end]).isEmpty || endsInAmount(rows[end], below: rows[end - 1]) {
                let above = rows[end - 1][0].box
                let below = rows[end][0].box
                guard above.midY - below.midY <= max(above.height, below.height) * CaptureThresholds.gridPitchLines,
                    abs(above.minX - below.minX) <= max(above.height, below.height)
                else { break }
                end += 1
            }
            let run = rows[index..<end].map { (row: $0, starts: starts($0)) }
            index = end
            guard run.count >= 3, run.contains(where: { $0.row.count == 1 }) else { continue }
            if splitAmounts(run.map(\.row), letters: letters, in: &input) { continue }
            let unit = run.flatMap(\.row).map { $0.box.width / CGFloat(max(1, $0.text.count)) }.sorted()[0]
            for candidate in run.flatMap(\.starts).map(\.x).sorted() {
                let picks = run.map { row in
                    row.starts.min { abs($0.x - candidate) < abs($1.x - candidate) }
                        .flatMap { abs($0.x - candidate) <= unit * 2 ? $0 : nil }
                }
                guard picks.allSatisfy({ $0 != nil }) else { continue }
                for (row, pick) in zip(run, picks) {
                    guard let word = pick?.word, let measure = Measure(row.row[0], letters: letters) else { continue }
                    replace(row.row[0], with: measure.parts([word], starts: [measure.start(word)]), in: &input)
                }
                break
            }
        }
    }

    /// Amounts share their right edge instead, which says nothing about where they start: each is cut before its
    /// number. Whether the last column holds amounts is decided by the rows Vision did separate.
    private static func splitAmounts(
        _ rows: [[RecognizedPiece]], letters: Letters, in input: inout CaptureDocumentInput
    ) -> Bool {
        let ends = rows.compactMap(\.last?.box.maxX)
        let height = rows.flatMap { $0 }.map(\.box.height).max() ?? 0
        guard let low = ends.min(), let high = ends.max(), high - low <= height * 0.5,
            rows.dropFirst().filter({ $0.count == 2 }).count >= 2,
            rows.dropFirst().allSatisfy({ $0.count == 1 || isAmount($0[1].text) })
        else { return false }
        var cuts: [(line: RecognizedPiece, parts: [RecognizedPiece])] = []
        for row in rows where row.count == 1 {
            guard let measure = Measure(row[0], letters: letters),
                let word = measure.words.indices.dropFirst().first(where: { isAmount(measure.words[$0...].joined()) })
            else { return false }
            cuts.append((row[0], measure.parts([word], starts: [measure.start(word)])))
        }
        for cut in cuts { replace(cut.line, with: cut.parts, in: &input) }
        return true
    }

    /// A number with its sign, currency or unit, in any script's digits.
    private static func isAmount(_ text: String) -> Bool {
        let characters = text.filter { !$0.isWhitespace }
        let digits = characters.filter(\.isNumber).count
        return digits > 0 && digits * 2 >= characters.filter { $0.isNumber || $0.isLetter }.count
    }
}
