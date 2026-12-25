import CoreGraphics
import Foundation

/// Code, terminal output and other monospaced text, copied as it's laid out: every row on its own line, with its
/// indentation, inner spacing and blank lines.
///
/// It's recognized by its geometry alone, so it needs no keywords and works for any programming or human language: in
/// a monospaced font a line's width follows its number of characters, in any other font it follows which characters
/// they are. The font alone doesn't make it code, though: `CaptureCodeSections` leaves out notes and letters set in one.
/// QUICK-CAPTURE.md § Monospaced text has the measurements.
enum CaptureCode {
    struct Block {
        /// The rows from top to bottom, each with its indentation. Blank rows have no piece.
        var rows: [RecognizedPiece]
        var text: String
        var box: CGRect
        /// The lines as they were read, and the grid they sit on: the first column, a column and a row.
        var lines: [RecognizedPiece]
        var left: CGFloat
        var width: CGFloat
        var pitch: CGFloat
    }

    /// Replaces the monospaced lines of `source` with one verbatim paragraph per block, and drops the lists and tables
    /// Vision made out of them (a YAML dash, a column of file sizes).
    static func prepare(_ source: CaptureDocumentInput) -> CaptureDocumentInput {
        let blocks = blocks(in: source.paragraphs.flatMap(\.lines))
        guard !blocks.isEmpty else { return source }
        func isCode(_ box: CGRect) -> Bool { blocks.contains { CaptureDocument.covers(box, by: $0.box) } }
        // Vision's cells and items reach beyond their text.
        func isInCode(_ box: CGRect) -> Bool { blocks.contains { $0.box.contains(CGPoint(x: box.midX, y: box.midY)) } }
        var input = source
        input.paragraphs = source.paragraphs.compactMap { paragraph in
            let kept = paragraph.lines.filter { !isCode($0.box) }
            if kept.count == paragraph.lines.count { return paragraph }
            guard !kept.isEmpty else { return nil }
            return .init(
                lines: kept, box: kept.map(\.box).reduce(CGRect.null) { $0.union($1) }, isTitle: paragraph.isTitle)
        }
        input.lists = source.lists.compactMap { list in
            let kept = list.items.filter { !isCode($0.line?.box ?? $0.box) && !isInCode($0.box) }
            return kept.isEmpty ? nil : .init(items: kept, box: list.box)
        }
        input.tables = source.tables.compactMap { table in
            var kept = table
            kept.cells.removeAll { $0.box.map(isInCode) == true }
            return kept.cells.count * 2 > table.cells.count ? kept : nil
        }
        // These lines still count towards the page's body size.
        input.typographyLines += source.paragraphs.flatMap(\.lines).filter { isCode($0.box) }
        input.paragraphs += blocks.map { .init(lines: $0.rows, box: $0.box, transcript: $0.text, isCode: true) }
        return input
    }

    /// The code among `pieces`, block by block. Monospaced prose isn't: `CaptureCodeSections` tells them apart.
    static func blocks(in pieces: [RecognizedPiece]) -> [Block] {
        var lines: [RecognizedPiece] = []
        for piece in pieces where piece.box.width > 0 && piece.box.height > 0 && !piece.text.isEmpty {
            // Vision can report a title both on its own and inside a paragraph.
            if !lines.contains(where: {
                CaptureDocument.covers(piece.box, by: $0.box) && CaptureDocument.covers($0.box, by: piece.box)
            }) {
                lines.append(piece)
            }
        }
        var result: [Block] = []
        while let block = largest(in: lines) {
            let isInset = lines.contains {
                !CaptureDocument.covers($0.box, by: block.box) && $0.words.count > 3
                    && misfit($0, width: block.width) > max(2, CGFloat(CaptureScript.columns($0.text)) * 0.1)
            }
            let code = CaptureCodeSections.code(in: block, isInset: isInset)
            result += code.map { $0.count == block.rows.count ? block : slice(block, $0) }
            lines.removeAll { CaptureDocument.covers($0.box, by: block.box) }
        }
        return result
    }

    private static func slice(_ block: Block, _ rows: Range<Int>) -> Block {
        let kept = block.rows[rows].map(\.box)
        let lines = block.lines.filter { line in kept.contains { CaptureDocument.covers(line.box, by: $0) } }
        return laidOut(lines, width: block.width) ?? block
    }

    private static func advance(_ line: RecognizedPiece) -> CGFloat {
        line.box.width / CGFloat(CaptureScript.columns(line.text))
    }

    /// The block with the most lines that share one character width, or nil when nothing is monospaced.
    private static func largest(in lines: [RecognizedPiece]) -> Block? {
        let long = lines.filter {
            CaptureScript.columns($0.text) >= CaptureThresholds.monospaceColumns
                && !CaptureScript.isMostlyWide($0.text)  // Those characters are evenly spaced in every font.
                && CaptureMarker($0.text)?.isBullet != true  // Short items can come out even by chance.
        }
        guard long.count >= CaptureThresholds.monospaceLines else { return nil }
        var tried: [CGFloat] = []
        var best: Block?
        for pivot in long.map(advance).sorted() {
            guard tried.last.map({ pivot / $0 > 1 + CaptureThresholds.monospaceSpread / 2 }) ?? true else { continue }
            tried.append(pivot)
            let same = long.filter { abs(advance($0) / pivot - 1) <= CaptureThresholds.monospaceTolerance }
            for run in runs(same, among: long, width: pivot)
            where run.count >= max(CaptureThresholds.monospaceLines, (best?.rows.count ?? 0) / 2) {
                if let block = block(run, in: lines), block.rows.count > best?.rows.count ?? 0 { best = block }
            }
        }
        return best
    }

    /// Lines close enough vertically to be one block, allowing for blank and short rows between them but not for a
    /// line of `others` set in another font.
    private static func runs(
        _ lines: [RecognizedPiece], among others: [RecognizedPiece], width: CGFloat
    ) -> [[RecognizedPiece]] {
        let breaks = others.filter {
            misfit($0, width: width) > max(2, CGFloat(CaptureScript.columns($0.text)) * 0.15)
        }
        var runs: [[RecognizedPiece]] = []
        for line in lines.sorted(by: { $0.box.midY > $1.box.midY }) {
            if let last = runs.last?.last,
                last.box.midY - line.box.midY <= max(last.box.height, line.box.height)
                    * CaptureThresholds.monospaceGapLines,
                !breaks.contains(where: {
                    $0.box.maxY < last.box.midY && $0.box.minY > line.box.midY
                        && $0.box.minX < max(last.box.maxX, line.box.maxX)
                        && $0.box.maxX > min(last.box.minX, line.box.minX)
                })
            {
                runs[runs.count - 1].append(line)
            } else {
                runs.append([line])
            }
        }
        return runs
    }

    /// The columns between each word's end and the next word's start.
    private static func gaps(_ line: RecognizedPiece, width: CGFloat) -> [CGFloat] {
        zip(line.words, line.words.dropFirst()).map {
            ($1.minX - $0.minX) / width - CGFloat(CaptureScript.columns($0.text))
        }
    }

    /// How many columns `line`'s text is off the width it was read from. A dropped or misread character shows here.
    static func misfit(_ line: RecognizedPiece, width: CGFloat) -> CGFloat {
        let columns = CGFloat(CaptureScript.columns(render([line], left: line.box.minX, width: width)))
        return abs(line.box.width / width - columns)
    }

    /// Vision reads `"` as `''` in some fonts. Two characters in one column can only be that.
    static func fittingQuotes(_ line: RecognizedPiece, width: CGFloat) -> RecognizedPiece {
        guard line.text.contains("''") else { return line }
        var fixed = line
        fixed.text = line.text.replacingOccurrences(of: "''", with: "\"")
        fixed.words = line.words.map {
            .init(text: $0.text.replacingOccurrences(of: "''", with: "\""), minX: $0.minX)
        }
        return misfit(fixed, width: width) < misfit(line, width: width) ? fixed : line
    }

    /// Vision reads a closing `"` as `'` (`"name': "whole"`). It's one when nothing else closes the string: the `'` is
    /// the only one in it, sits where a string ends, and the next `"`, if any, opens another.
    static func closingQuotes(_ line: RecognizedPiece) -> RecognizedPiece {
        guard line.text.contains("'"), line.text.contains("\"") else { return line }
        var text = Array(line.text)
        func ends(at index: Int) -> Bool {
            index + 1 == text.count || text[index + 1].isWhitespace || ":,;)]}=".contains(text[index + 1])
        }
        var isOpen = false
        var single: Int?
        for index in text.indices {
            if text[index] == "'", isOpen {
                if single != nil {
                    isOpen = false  // A quoted word inside the string.
                } else {
                    single = index
                }
            }
            guard text[index] == "\"", index == 0 || text[index - 1] != "\\" else { continue }
            if isOpen, let last = single, ends(at: last), !ends(at: index) {
                text[last] = "\""
            } else {
                isOpen.toggle()
            }
            single = nil
        }
        if isOpen, let last = single, ends(at: last) { text[last] = "\"" }
        var fixed = line
        fixed.text = String(text)
        let words = fixed.text.split(whereSeparator: \.isWhitespace)
        guard words.count == line.words.count else { return line.words.isEmpty ? fixed : line }
        fixed.words = zip(words, line.words).map { .init(text: String($0), minX: $1.minX) }
        return fixed
    }

    /// How far lines are from one width per character, and from one width per letter shape.
    private static func fit(_ lines: [RecognizedPiece], width: CGFloat) -> (even: CGFloat, uneven: CGFloat)? {
        let shapes = lines.compactMap(CaptureTypography.advance(of:))
        let shape = median(shapes)
        guard shape > 0 else { return nil }
        return (median(lines.map { abs(advance($0) / width - 1) }), median(shapes.map { abs($0 / shape - 1) }))
    }

    private static func block(_ run: [RecognizedPiece], in lines: [RecognizedPiece]) -> Block? {
        let width = median(run.map(advance))
        // Rows that say much the same (a log, a short YAML file) fit both. Then it takes symbols too.
        let isCode = run.filter { CaptureCodeSections.isCode($0.text) }.count * 3 >= run.count * 2
        guard let fit = fit(run, width: width), fit.even <= CaptureThresholds.monospaceSpread,
            isCode || fit.uneven >= CaptureThresholds.monospaceShapes && fit.even * 2 < fit.uneven
        else { return nil }
        // Words are one column apart. In other fonts they drift with the letters before them.
        guard run.allSatisfy({ !$0.words.isEmpty }) else { return nil }
        let between = run.flatMap { gaps($0, width: width) }
        guard between.filter({ abs($0 - 1) <= 0.5 }).count * 10 >= between.count * 7 else { return nil }

        // Every line starts on a whole column of the same grid.
        let origin = run.map(\.box.minX).min() ?? 0
        func offset(_ x: CGFloat) -> CGFloat { (x - origin) / width }
        func onGrid(_ line: RecognizedPiece) -> Bool {
            let column = offset(line.box.minX)
            return abs(column - column.rounded()) <= CaptureThresholds.monospaceGrid
        }
        guard run.filter(onGrid).count * 5 >= run.count * 4 else { return nil }

        // Short rows, and rows OCR misread, still belong when they sit on the grid between or next to the others.
        var members = run
        var box = run.map(\.box).reduce(CGRect.null) { $0.union($1) }
        let height = median(run.map(\.box.height))
        var remaining = lines.filter { !run.contains($0) }.sorted { $0.box.midY > $1.box.midY }
        func fits(_ line: RecognizedPiece) -> Bool {
            let columns = CGFloat(CaptureScript.columns(line.text))
            let inside = line.box.midY < box.maxY && line.box.midY > box.minY
            let between = gaps(line, width: width)
            // A line that fills its columns can be a few rows away; a short one could be anything.
            let exact = Int(columns) >= CaptureThresholds.monospaceColumns && misfit(line, width: width) <= 0.5
            let away = height * (exact || between.count >= 3 ? 3.5 : 1.2)
            let near = line.box.minY < box.maxY + away && line.box.maxY > box.minY - away
            // Outside the block a line has to match exactly; inside it a misread character may be off.
            let slack = inside ? max(2, columns * 0.15) : 0.8
            guard inside || between.filter({ $0 > -0.5 && $0 < 1.5 }).count * 10 >= between.count * 9 else {
                return false
            }
            return near && line.box.minX < box.maxX + width * 4 && line.box.minX > box.minX - width * 40
                && onGrid(line) && misfit(line, width: width) <= slack
                && line.box.height <= height * CaptureThresholds.distinctTextHeightRatio * 1.2
        }
        while let index = remaining.firstIndex(where: fits) {
            let line = remaining.remove(at: index)
            members.append(line)
            box = box.union(line.box)
        }
        let strangers = remaining.filter { CaptureDocument.covers($0.box, by: box) }
        guard strangers.count * 5 <= members.count else { return nil }
        members += strangers  // Never lose text that sits inside the block.
        members = members.map { closingQuotes(fittingQuotes($0, width: width)) }
        // A few lines of any font can agree by chance. The whole block has to, with spaces to tell by.
        let whole = members.filter { CaptureScript.columns($0.text) >= CaptureThresholds.monospaceColumns }
        guard let fit = self.fit(whole, width: width), isCode || fit.even * 1.5 < fit.uneven,
            members.reduce(0, { $0 + max(0, $1.words.count - 1) }) * 2 >= members.count
        else { return nil }

        guard let block = laidOut(members, width: width), block.rows.count >= CaptureThresholds.monospaceLines else {
            return nil
        }
        return block
    }

    /// `members` in rows, each on its column.
    private static func laidOut(_ members: [RecognizedPiece], width: CGFloat) -> Block? {
        let box = members.map(\.box).reduce(CGRect.null) { $0.union($1) }
        let rows = CaptureLayout.visualRows(
            members.enumerated().map { index, line in
                .init(box: line.box, block: .paragraph(line.text), lineCount: 1, paragraphIndex: index)
            }
        ).map { row in
            row.elements.compactMap(\.paragraphIndex).map { members[$0] }.sorted { $0.box.minX < $1.box.minX }
        }
        guard rows.count > 1 else { return nil }
        let left = rows.compactMap(\.first?.box.minX).min() ?? box.minX
        let middles = rows.map { $0.map(\.box.midY).reduce(0, +) / CGFloat($0.count) }
        let steps = zip(middles, middles.dropFirst()).map { $0 - $1 }
        let pitch = steps.sorted()[(steps.count - 1) / 4]  // Most rows follow each other directly.
        var text = ""
        var pieces: [RecognizedPiece] = []
        for (index, row) in rows.enumerated() {
            let line = render(row, left: left, width: width)
            if index > 0 {
                let blank = pitch > 0 ? Int((steps[index - 1] / pitch).rounded()) - 1 : 0
                text += String(repeating: "\n", count: 1 + min(max(blank, 0), 2))
            }
            text += line
            pieces.append(.init(text: line, box: row.map(\.box).reduce(CGRect.null) { $0.union($1) }))
        }
        return Block(rows: pieces, text: text, box: box, lines: members, left: left, width: width, pitch: pitch)
    }

    /// Puts each piece on its column and each word after the one before it. The grid settles the spaces OCR got wrong:
    /// it adds one inside `load (path)` and drops the extra ones that align a terminal's columns.
    private static func render(_ row: [RecognizedPiece], left: CGFloat, width: CGFloat) -> String {
        var line = ""
        var end = 0
        for piece in row {
            let column = max(0, Int(((piece.box.minX - left) / width).rounded()))
            let spaces = line.isEmpty ? column : max(1, column - end)
            line += String(repeating: " ", count: spaces)
            end += spaces
            guard let first = piece.words.first else {
                line += piece.text
                end += CaptureScript.columns(piece.text)
                continue
            }
            line += first.text
            end += CaptureScript.columns(first.text)
            for (gap, pair) in zip(gaps(piece, width: width), zip(piece.words, piece.words.dropFirst())) {
                let spaces = gap < 0.5 && canTouch(pair.0.text, pair.1.text) ? 0 : max(1, Int((gap - 0.2).rounded()))
                line += String(repeating: " ", count: spaces) + pair.1.text
                end += spaces + CaptureScript.columns(pair.1.text)
            }
        }
        return line
    }

    /// OCR only invents spaces around punctuation.
    private static func canTouch(_ word: String, _ next: String) -> Bool {
        word.last.map { ".([{".contains($0) } == true || next.first.map { "()[].,:;".contains($0) } == true
    }

    private static func median(_ values: [CGFloat]) -> CGFloat {
        values.isEmpty ? 0 : values.sorted()[(values.count - 1) / 2]
    }
}
