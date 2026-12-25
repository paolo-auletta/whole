import CoreGraphics
import Foundation

/// Positioning and conservative grid recovery after Vision's explicit lists and tables.
/// Source line counts distinguish a short cell from a wrapped paragraph in a two-column article.
enum CaptureLayout {
    struct Element {
        var box: CGRect
        var block: CaptureDocument.Block
        var lineCount = 0
        var headingSize: CGFloat? = nil
        var paragraphIndex: Int? = nil
        var tableIndex: Int? = nil
    }

    struct Row {
        var elements: [Element]
        var box: CGRect { elements.map(\.box).reduce(CGRect.null) { $0.union($1) } }
    }

    static func blocks(_ elements: [Element], inferTables: Bool) -> [CaptureDocument.Block] {
        CaptureReadingOrder.ordered(inferTables ? recoveringTables(elements) : elements).map(\.block)
    }

    static func recoveringTables(_ elements: [Element]) -> [Element] {
        if let columns = CaptureReadingOrder.columns(elements) {
            return [columns.top, columns.left, columns.right, columns.bottom].flatMap { recoveringTables($0) }
        }
        let tables = elements.filter {
            if case .table = $0.block { return true }; return false
        }
        let others = elements.filter {
            if case .table = $0.block { return false }; return true
        }
        return recoveringTables(visualRows(others), obstacles: tables.map(\.box)) + tables
    }

    /// Reserve a regular cell grid while looking for page gutters. This does not recover or emit a table.
    static func isGridRegion(_ elements: [Element]) -> Bool {
        let rows = visualRows(elements)
        return rows.allSatisfy(isCellRow) && grid(rows, obstacles: []) != nil
    }

    private static func recoveringTables(_ rows: [Row], obstacles: [CGRect]) -> [Element] {
        var result: [Element] = []
        var index = 0
        while index < rows.count {
            var end = index
            var best: (end: Int, cells: [[String]])?
            while end < rows.count && isCellRow(rows[end]) {
                if end > index {
                    let pitch = rows[end - 1].box.midY - rows[end].box.midY
                    let height = max(rows[end - 1].box.height, rows[end].box.height)
                    guard pitch <= height * CaptureThresholds.gridPitchLines else { break }
                }
                if let cells = grid(Array(rows[index...end]), obstacles: obstacles) { best = (end, cells) }
                end += 1
            }
            if let best {
                let box = rows[index...best.end].map(\.box).reduce(CGRect.null) { $0.union($1) }
                result.append(.init(box: box, block: .table(best.cells)))
                index = best.end + 1
            } else {
                result += rows[index].elements
                index += 1
            }
        }
        return result
    }

    /// Group before sorting horizontally: glyph ascenders/descenders must not put a right-hand cell first.
    /// A piece joins the visual row it overlaps most, using the same threshold as legacy OCR line assembly.
    static func visualRows(_ elements: [Element]) -> [Row] {
        var rows: [Row] = []
        for element in elements.sorted(by: { $0.box.midY > $1.box.midY }) {
            let best = rows.indices.map { (index: $0, overlap: overlap(rows[$0].box, element.box)) }
                .filter { $0.overlap >= CapturedText.sameLineOverlap }
                .max { $0.overlap < $1.overlap }
            if let best { rows[best.index].elements.append(element) } else { rows.append(Row(elements: [element])) }
        }
        return rows.sorted { $0.box.maxY > $1.box.maxY }.map { row in
            Row(elements: horizontalOrder(row.elements))
        }
    }

    /// Slight OCR x jitter must not reverse two stacked paragraphs in the same column when a taller paragraph
    /// alongside them spans the visual row. Distinct horizontal columns still read strictly left to right.
    private static func horizontalOrder(_ elements: [Element]) -> [Element] {
        var columns: [[Element]] = []
        for element in elements.sorted(by: { $0.box.minX < $1.box.minX }) {
            let best = columns.indices.first { index in
                columns[index].contains { member in
                    let shared = min(member.box.maxX, element.box.maxX) - max(member.box.minX, element.box.minX)
                    let width = min(member.box.width, element.box.width)
                    return width > 0 && shared / width >= CapturedText.sameLineOverlap
                }
            }
            if let best { columns[best].append(element) } else { columns.append([element]) }
        }
        return columns.flatMap { $0.sorted { $0.box.maxY > $1.box.maxY } }
    }

    private static func overlap(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let shared = min(a.maxY, b.maxY) - max(a.minY, b.minY)
        let height = min(a.height, b.height)
        return shared > 0 && height > 0 ? shared / height : 0
    }

    private static func isCellRow(_ row: Row) -> Bool {
        !row.elements.isEmpty
            && row.elements.allSatisfy { element in
                guard (1...CaptureThresholds.gridCellLines).contains(element.lineCount),
                    case .paragraph(let text) = element.block
                else {
                    return false
                }
                // A lone heading is a section boundary. Within a multi-cell row, alignment can
                // outweigh the apparent size of a narrow label or value.
                if row.elements.count == 1 && element.headingSize != nil { return false }
                let words = text.split(whereSeparator: \.isWhitespace)
                if element.lineCount == 1 {
                    return !words.isEmpty && text.count <= CaptureThresholds.gridLabelCharacters
                        && words.count <= CaptureThresholds.gridLabelWords
                }
                return !words.isEmpty && text.count <= CaptureThresholds.gridCellCharacters
                    && words.count <= CaptureThresholds.gridCellWords
            }
    }

    private struct Column {
        var left: CGFloat
        var center: CGFloat
        var right: CGFloat
    }

    private static func grid(_ rows: [Row], obstacles: [CGRect]) -> [[String]]? {
        guard let count = rows.map({ $0.elements.count }).max(), count >= 2,
            rows.count >= (count == 2 ? 3 : 2),
            rows.filter({ $0.elements.count >= 2 }).count >= 2,
            rows.allSatisfy({ $0.elements.count == count || $0.elements.count == count - 1 })
        else { return nil }
        let region = rows.map(\.box).reduce(CGRect.null) { $0.union($1) }
        guard
            !obstacles.contains(where: {
                let overlap = $0.intersection(region); return !overlap.isNull && overlap.width > 0 && overlap.height > 0
            })
        else { return nil }
        // A lone wrapped paragraph above a grid is context, not a row with an inferred empty cell.
        guard rows.allSatisfy({ row in row.elements.count >= 2 || row.elements.allSatisfy { $0.lineCount == 1 } })
        else { return nil }
        let anchors = rows.filter { $0.elements.count >= 2 && $0.elements.allSatisfy { $0.lineCount == 1 } }
        guard anchors.count >= 2 else { return nil }
        let full = anchors.filter { $0.elements.count == count }
        guard !full.isEmpty else { return nil }
        let columns = (0..<count).map { column in
            Column(
                left: median(full.map { $0.elements[column].box.minX }),
                center: median(full.map { $0.elements[column].box.midX }),
                right: median(full.map { $0.elements[column].box.maxX }))
        }
        let spacing = zip(columns, columns.dropFirst()).map { $1.left - $0.left }
        guard let separation = spacing.min(), separation > 0 else { return nil }
        let advances = rows.flatMap(\.elements).compactMap { element -> CGFloat? in
            guard case .paragraph(let text) = element.block, !text.isEmpty else { return nil }
            return element.box.width / CGFloat(text.count)
        }
        // Four glyph advances allow centered headers in the recorded README grid. Never reach half a column's
        // separation, so a cell cannot drift into the neighboring column solely through the tolerance.
        let tolerance = min(
            separation * CaptureThresholds.gridSeparationTolerance,
            max(CaptureThresholds.coordinateTolerance, median(advances) * CaptureThresholds.gridGlyphTolerance))
        let pitches = zip(rows, rows.dropFirst()).map { $0.box.midY - $1.box.midY }
        // Wrapped descriptions can occupy one column. Wrapped prose on both sides is page layout.
        guard
            (0..<count).filter({ column in
                rows.contains { $0.elements.count == count && $0.elements[column].lineCount > 1 }
            }).count <= 1
        else { return nil }
        // Bold makes a header row look a little larger than its cells. Headings further down are a page's columns.
        let hasBoldHeader =
            rows[0].elements.allSatisfy { ($0.headingSize ?? 1) < CaptureThresholds.boldHeaderSize }
            && rows.dropFirst().allSatisfy { $0.elements.allSatisfy { $0.headingSize == nil } }
        let lineHeights = rows.flatMap(\.elements).map { $0.box.height / CGFloat($0.lineCount) }
        guard
            hasBoldHeader
                || !rows.flatMap(\.elements).contains(where: {
                    $0.headingSize != nil
                        && $0.box.height / CGFloat($0.lineCount) > median(lineHeights)
                            * CaptureThresholds.distinctTextHeightRatio
                })
        else { return nil }
        let wrapped = rows.flatMap(\.elements).contains { $0.lineCount > 1 }
        if !wrapped, let shortest = pitches.min(), let longest = pitches.max(),
            longest > shortest * CaptureThresholds.gridPitchRatio
        {
            return nil
        }
        var cells: [[String]] = []
        for row in rows {
            // OCR boxes can slightly overhang a neighboring cell (as in the README price column).
            // Substantially overlapping paragraphs are not separate cells.
            guard
                zip(row.elements, row.elements.dropFirst()).allSatisfy({
                    $0.box.maxX - $1.box.minX <= min($0.box.width, $1.box.width) * CaptureThresholds.gridCellOverlap
                })
            else { return nil }
            let holes: [Int?] = row.elements.count == count ? [nil] : (0..<count).map { $0 }
            let matches = holes.compactMap { hole -> [String]? in
                var strings = Array(repeating: "", count: count)
                for (offset, element) in row.elements.enumerated() {
                    let column = hole.map { offset >= $0 ? offset + 1 : offset } ?? offset
                    let anchor = columns[column]
                    let distance = min(
                        abs(element.box.minX - anchor.left), abs(element.box.midX - anchor.center),
                        abs(element.box.maxX - anchor.right))
                    guard distance <= tolerance, case .paragraph(let text) = element.block else { return nil }
                    strings[column] = text
                }
                return strings
            }
            // Missing cells must have one unambiguous placement. Don't guess which column was empty.
            guard matches.count == 1, let match = matches.first else { return nil }
            cells.append(match)
        }
        let columnsOfText = (0..<count).map { column in cells.map { $0[column] }.filter { !$0.isEmpty } }
        func endsSentence(_ text: String) -> Bool {
            [".", "?", "!"].contains(text.last) && text.contains(where: \.isLetter)
        }
        let hasSentenceColumn = columnsOfText.contains { values in
            values.filter(endsSentence).count * 2 > values.count
        }
        let hasLabelColumn = columnsOfText.contains { values in
            values.count >= 2
                && values.allSatisfy {
                    !endsSentence($0) && $0.count <= CaptureThresholds.gridLabelCharacters
                        && $0.split(whereSeparator: \.isWhitespace).count <= CaptureThresholds.gridLabelWords
                }
        }
        if hasSentenceColumn && !hasLabelColumn { return nil }
        return cells
    }

    private static func median(_ values: [CGFloat]) -> CGFloat {
        values.isEmpty ? 0 : values.sorted()[(values.count - 1) / 2]
    }
}
