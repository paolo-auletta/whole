import CoreGraphics
import Foundation

/// Reads the cells a table shows ink in but Vision left empty: a digit alone in its cell is too little for it to find.
/// Each is laid out between two copies of a word of the same table, so one more request can read them all.
/// QUICK-CAPTURE.md § Cells.
struct CaptureCellRepair {
    let image: CGImage
    private let cells: [Cell]
    private let anchor: String
    private let pageSize: CGSize

    private struct Cell {
        var table: Int
        var index: Int
        /// The ink, in the page's pixels from the top left.
        var ink: CGRect
        /// Where it sits in the composed image, normalized from the bottom.
        var band: ClosedRange<CGFloat>
    }

    init?(_ input: CaptureDocumentInput, in page: CGImage) {
        func needsReading(_ cell: CaptureDocumentInput.Cell) -> Bool {
            cell.text.allSatisfy(\.isWhitespace) || Self.isGarbled(cell.text)
        }
        guard input.tables.contains(where: { $0.cells.contains(where: needsReading) }), let ink = CaptureInk(page)
        else {
            return nil
        }
        let size = CGSize(width: page.width, height: page.height)
        func pixels(_ box: CGRect) -> CGRect {
            CGRect(
                x: box.minX * size.width, y: (1 - box.maxY) * size.height, width: box.width * size.width,
                height: box.height * size.height)
        }
        let lines = input.paragraphs.flatMap(\.lines)
        var found: [(table: Int, index: Int, ink: CGRect)] = []
        var word: (text: String, box: CGRect)?
        var height: CGFloat = 0
        for (number, table) in input.tables.enumerated() {
            let inside = lines.filter { CaptureDocument.covers($0.box, by: table.box) }
            let heights = inside.map { $0.box.height * size.height }.sorted()
            guard !heights.isEmpty else { continue }
            let line = heights[(heights.count - 1) / 2]
            // A plain word on its own, in the same font and size.
            guard
                let anchor = inside.filter({ (3...10).contains($0.text.count) && $0.text.allSatisfy(\.isLetter) })
                    .min(by: { abs($0.box.height * size.height - line) < abs($1.box.height * size.height - line) })
            else { continue }
            for (index, cell) in table.cells.enumerated() where needsReading(cell) && found.count < 24 {
                guard let box = cell.box.map(pixels) else { continue }
                // Inside the cell's own lines.
                let inner = box.insetBy(dx: min(box.width * 0.04, line * 0.3), dy: box.height * 0.1)
                guard inner.width > 4, inner.height > 4,
                    let bounds = ink.bounds(in: inner, background: ink.background(in: inner)),
                    bounds.height >= line * 0.3, bounds.height <= line * 1.5, bounds.width >= line * 0.08,
                    bounds.width <= line * 6, bounds.width < inner.width * 0.98 || bounds.height < inner.height * 0.98,
                    // A neighbor's text can reach into it.
                    !lines.contains(where: {
                        $0.text != cell.text && pixels($0.box).insetBy(dx: 0, dy: line * 0.2).intersects(bounds)
                    })
                else { continue }
                found.append((number, index, bounds))
            }
            if word == nil, !found.isEmpty { (word, height) = ((anchor.text, pixels(anchor.box)), line) }
        }
        guard let word, !found.isEmpty else { return nil }

        let margin = (height * 1.5).rounded(.up)
        let step = (height * 2.2).rounded(.up)
        let space = height * 0.45
        let lead = word.box.width + space
        let width = (lead * 2 + (found.map(\.ink.width).max() ?? 0) + margin * 2).rounded(.up)
        let total = step * CGFloat(found.count) + margin * 2
        guard
            let context = CGContext(
                data: nil, width: Int(width), height: Int(total), bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.setFillColor(gray: CGFloat(ink.background) / 255, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: total))
        func paste(_ box: CGRect, x: CGFloat, middle: CGFloat) {
            let box = box.insetBy(dx: -2, dy: -2).integral
            guard let crop = page.cropping(to: box) else { return }
            context.draw(
                crop,
                in: CGRect(
                    x: x - 2, y: middle - CGFloat(crop.height) / 2, width: CGFloat(crop.width),
                    height: CGFloat(crop.height)))
        }
        var cells: [Cell] = []
        for (row, cell) in found.enumerated() {
            let middle = total - margin - step * (CGFloat(row) + 0.5)
            paste(word.box, x: margin, middle: middle)
            paste(cell.ink, x: margin + lead, middle: middle)
            paste(word.box, x: margin + lead + cell.ink.width + space, middle: middle)
            cells.append(
                .init(
                    table: cell.table, index: cell.index, ink: cell.ink,
                    band: (middle - step / 2) / total...(middle + step / 2) / total))
        }
        guard let composed = context.makeImage() else { return nil }
        image = composed
        self.cells = cells
        anchor = word.text
        pageSize = size
    }

    /// `input` with the cells this request read. One counts only when the word around it came back unchanged.
    func apply(_ pieces: [RecognizedPiece], to input: inout CaptureDocumentInput) {
        for cell in cells {
            let read = pieces.filter { cell.band.contains($0.box.midY) }.sorted { $0.box.minX < $1.box.minX }
                .map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            // The word's own box can cut its end off, the same way on both sides.
            let words = read.split(separator: " ")
            guard words.count >= 3, let word = words.first, word == words.last, word.count >= 3, anchor.hasPrefix(word)
            else { continue }
            let old = input.tables[cell.table].cells[cell.index].text
            let isEmpty = old.allSatisfy(\.isWhitespace)
            let region = input.tables[cell.table].cells[cell.index].box ?? .null
            let text = words.dropFirst().dropLast().joined(separator: " ")
            guard !text.isEmpty, text.count <= 24, isEmpty || !text.contains(where: \.isLetter) else { continue }
            let box = CGRect(
                x: cell.ink.minX / pageSize.width, y: 1 - cell.ink.maxY / pageSize.height,
                width: cell.ink.width / pageSize.width, height: cell.ink.height / pageSize.height)
            input.tables[cell.table].cells[cell.index].text = text
            if !isEmpty {
                Self.replace(old, with: text, inside: region, of: &input)
            } else {
                input.paragraphs.append(.init(lines: [.init(text: text, box: box)], box: box))
            }
        }
    }

    /// A number with accented or Cyrillic letters in it (`1:32:0ąśł`, `з60`): what Vision makes of a digit it can't read.
    private static func isGarbled(_ text: String) -> Bool {
        text.contains(where: \.isNumber)
            && text.contains { $0.isLetter && !$0.isASCII && !CaptureScript.isCaseless($0) }
            && !text.contains { $0.isWhitespace || ($0.isLetter && $0.isASCII) }
    }

    private static func replace(
        _ text: String, with fixed: String, inside region: CGRect, of input: inout CaptureDocumentInput
    ) {
        for paragraph in input.paragraphs.indices {
            for line in input.paragraphs[paragraph].lines.indices
            where input.paragraphs[paragraph].lines[line].text == text
                && CaptureDocument.covers(input.paragraphs[paragraph].lines[line].box, by: region)
            {
                input.paragraphs[paragraph].lines[line].text = fixed
                input.paragraphs[paragraph].transcript = nil
            }
        }
    }

    /// Letters a digit with nothing beside it is taken for, Latin and Cyrillic.
    private static let digits: [Character: Character] = [
        "O": "0", "o": "0", "О": "0", "о": "0", "l": "1", "I": "1", "|": "1", "З": "3", "з": "3",
    ]

    /// `source` with those letters turned back into digits in columns of numbers: a cell that has only them, after any
    /// currency or sign.
    static func restoringDigits(_ source: CaptureDocumentInput) -> CaptureDocumentInput {
        var input = source
        for (number, table) in input.tables.enumerated() {
            for (index, cell) in table.cells.enumerated() {
                let text = cell.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let start = text.firstIndex(where: \.isLetter) ?? text.firstIndex(of: "|") ?? text.endIndex
                let letters = text[start...].compactMap { digits[$0] }
                guard !letters.isEmpty, letters.count == text[start...].count,
                    text[..<start].allSatisfy({ $0.isCurrencySymbol || "+-−–".contains($0) })
                else { continue }
                let peers = table.cells.filter {
                    $0.columns == cell.columns && $0.rows.lowerBound > 0 && $0.rows != cell.rows && !$0.text.isEmpty
                }
                guard cell.rows.lowerBound > 0, !peers.isEmpty,
                    peers.filter({ $0.text.contains(where: \.isNumber) }).count * 2 >= peers.count
                else { continue }
                let fixed = String(text[..<start]) + String(letters)
                input.tables[number].cells[index].text = fixed
                replace(text, with: fixed, inside: cell.box ?? .null, of: &input)
            }
        }
        return input
    }
}
