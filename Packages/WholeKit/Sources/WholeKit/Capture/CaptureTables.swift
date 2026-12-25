import CoreGraphics
import Foundation

/// Treat Vision's table model as a proposal. Text line geometry validates its rows and repairs a description
/// split around a vertically centered cell. Rejected proposals leave the original paragraph observations intact.
enum CaptureTables {
    static func prepare(_ source: CaptureDocumentInput) -> CaptureDocumentInput {
        var input = source
        input.tables = []
        let lines = source.paragraphs.flatMap(\.lines)
        for table in source.tables {
            let validated = repaired(table, lines: lines)
            if !validated.isEmpty {
                input.tables += validated
                continue
            }
            // Live Vision supplies the source paragraphs. An injected observation may have only cells;
            // preserve that text too when rejecting its structural proposal.
            for cell in table.cells where !cell.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let box = cell.box ?? table.box
                let words = cell.text.split(whereSeparator: \.isWhitespace)
                // A proposed cell can hold several paragraphs, or part of one: its lines already carry the text.
                var seen: [Substring: Int] = [:]
                for line in lines where CaptureDocument.covers(line.box, by: box) {
                    for word in line.text.split(whereSeparator: \.isWhitespace) { seen[word, default: 0] += 1 }
                }
                let inLines = words.allSatisfy { word in
                    seen[word, default: 0] -= 1
                    return seen[word]! >= 0
                }
                let represented =
                    inLines
                    || input.paragraphs.contains { paragraph in
                        let text = paragraph.transcript ?? CaptureDocument.join(paragraph.lines.map(\.text))
                        return CaptureDocument.covers(paragraph.box, by: box)
                            && text.split(whereSeparator: \.isWhitespace).elementsEqual(words)
                    }
                if !represented {
                    input.paragraphs.append(
                        .init(lines: [.init(text: cell.text, box: box)], box: box, transcript: cell.text))
                }
            }
        }
        return input
    }

    private static func repaired(_ table: CaptureDocumentInput.Table, lines: [RecognizedPiece])
        -> [CaptureDocumentInput.Table]
    {
        var cells = table.cells.reduce(into: [CaptureDocumentInput.Cell]()) { result, cell in
            if !result.contains(where: { $0.rows == cell.rows && $0.columns == cell.columns && $0.text == cell.text }) {
                result.append(cell)
            }
        }
        func isNonEmpty(_ cell: CaptureDocumentInput.Cell) -> Bool {
            !cell.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        func nonempty(_ row: Int) -> [Int] {
            cells.indices.filter { cells[$0].rows.lowerBound == row && isNonEmpty(cells[$0]) }
        }
        func lineBox(_ cell: CaptureDocumentInput.Cell) -> CGRect? {
            guard let box = cell.box else { return nil }
            let covered = lines.filter { CaptureDocument.covers($0.box, by: box) }
            return covered.isEmpty ? nil : covered.map(\.box).reduce(CGRect.null) { $0.union($1) }
        }
        func textBox(_ cell: CaptureDocumentInput.Cell) -> CGRect? {
            lineBox(cell) ?? cell.box
        }
        func median(_ values: [CGFloat]) -> CGFloat {
            values.isEmpty ? 0 : values.sorted()[(values.count - 1) / 2]
        }
        func overlapFraction(_ box: CGRect, with span: (minX: CGFloat, maxX: CGFloat)) -> CGFloat {
            let shared = min(box.maxX, span.maxX) - max(box.minX, span.minX)
            let width = span.maxX - span.minX
            return shared > 0 && width > 0 ? shared / width : 0
        }

        let initialRows = Set(cells.map(\.rows.lowerBound)).sorted()
        guard !initialRows.isEmpty else { return [] }

        // Establish column X-spans from single-column cells in rows that populate at least two columns.
        var columnSamples: [Int: [CGRect]] = [:]
        let populatedRows = initialRows.filter { nonempty($0).count >= 2 }
        for row in populatedRows {
            for index in nonempty(row) where cells[index].columns.count == 1 {
                if let box = lineBox(cells[index]) {
                    columnSamples[cells[index].columns.lowerBound, default: []].append(box)
                }
            }
        }
        let columnSpans: [Int: (minX: CGFloat, maxX: CGFloat)] = columnSamples.mapValues { boxes in
            (minX: median(boxes.map(\.minX)), maxX: median(boxes.map(\.maxX)))
        }
        func crossesColumns(_ box: CGRect, assigned: Int) -> Bool {
            guard let own = columnSpans[assigned],
                overlapFraction(box, with: own) >= CaptureThresholds.sameLineOverlap
            else { return false }
            return columnSpans.contains { column, span in
                column != assigned && overlapFraction(box, with: span) >= CaptureThresholds.sameLineOverlap
            }
        }

        // Validate cell placement against line boxes and established columns before joining rows or
        // suppressing source text. Split proposed spanning cells whose same-baseline observations map
        // unambiguously to distinct columns; re-anchor misplaced cells; promote interior spanning rows;
        // drop other cross-column rows and split the table around them.
        var misassignedRows: Set<Int> = []
        let firstPopulated = populatedRows.first
        let lastPopulated = populatedRows.last
        if columnSpans.count >= 2 {
            let orderedColumns = columnSpans.keys.sorted()
            var splitCells: [CaptureDocumentInput.Cell] = []
            for cell in cells {
                guard isNonEmpty(cell), cell.columns.count > 1, let cellBox = cell.box else {
                    splitCells.append(cell)
                    continue
                }
                let covered = lines.filter { CaptureDocument.covers($0.box, by: cellBox) }
                let mapped: [(column: Int, piece: RecognizedPiece)] = covered.compactMap { piece in
                    let matches = orderedColumns.filter { column in
                        guard cell.columns.contains(column), let span = columnSpans[column] else { return false }
                        return overlapFraction(piece.box, with: span) >= CaptureThresholds.sameLineOverlap
                            || abs(piece.box.minX - span.minX) <= CaptureThresholds.coordinateTolerance
                    }
                    guard matches.count == 1, let column = matches.first else { return nil }
                    return (column, piece)
                }
                let distinctColumns = Set(mapped.map(\.column))
                let hasSameBaselinePair = mapped.indices.contains { i in
                    mapped.indices.contains { j in
                        guard i < j, mapped[i].column != mapped[j].column else { return false }
                        let a = mapped[i].piece.box
                        let b = mapped[j].piece.box
                        let shared = min(a.maxY, b.maxY) - max(a.minY, b.minY)
                        let shorter = min(a.height, b.height)
                        return shorter > 0 && shared / shorter >= CaptureThresholds.sameLineOverlap
                    }
                }
                if mapped.count == covered.count && distinctColumns.count >= 2 && hasSameBaselinePair {
                    for column in distinctColumns.sorted() {
                        let pieces = mapped.filter { $0.column == column }.map(\.piece)
                            .sorted { $0.box.midY > $1.box.midY }
                        let box = pieces.map(\.box).reduce(CGRect.null) { $0.union($1) }
                        splitCells.append(
                            .init(
                                text: CaptureDocument.join(pieces.map(\.text)), rows: cell.rows,
                                columns: column...column, box: box))
                    }
                } else {
                    splitCells.append(cell)
                }
            }
            cells = splitCells
            let tableMinX = min(
                table.box.minX, orderedColumns.compactMap { columnSpans[$0]?.minX }.min() ?? table.box.minX)
            let tableMaxX = max(
                table.box.maxX, orderedColumns.compactMap { columnSpans[$0]?.maxX }.max() ?? table.box.maxX)
            for index in cells.indices where isNonEmpty(cells[index]) {
                guard let box = lineBox(cells[index]) else { continue }
                let row = cells[index].rows.lowerBound
                let anchor = cells[index].columns.lowerBound
                if cells[index].columns.count > 1 {
                    let isolatedCenteredInteriorSpan =
                        firstPopulated.map { row > $0 } == true
                        && lastPopulated.map { row < $0 } == true
                        && nonempty(row).count == 1
                        && cells[index].columns.lowerBound == orderedColumns.first
                        && cells[index].columns.upperBound == orderedColumns.last
                    guard !isolatedCenteredInteriorSpan,
                        let anchorSpan = columnSpans[anchor], overlapFraction(box, with: anchorSpan) == 0
                    else {
                        continue
                    }
                    let matched = orderedColumns.filter { column in
                        guard let span = columnSpans[column] else { return false }
                        let occupied = cells.indices.contains {
                            $0 != index && cells[$0].rows.lowerBound == row && isNonEmpty(cells[$0])
                                && cells[$0].columns.contains(column)
                        }
                        return !occupied
                            && (overlapFraction(box, with: span) >= CaptureThresholds.sameLineOverlap
                                || abs(box.minX - span.minX) <= CaptureThresholds.coordinateTolerance)
                    }
                    if let target = matched.first {
                        cells[index].columns = target...max(target, cells[index].columns.upperBound)
                    }
                } else if crossesColumns(box, assigned: anchor) {
                    let overlapped = orderedColumns.filter {
                        overlapFraction(box, with: columnSpans[$0]!) >= CaptureThresholds.sameLineOverlap
                    }
                    let margin = max(CaptureThresholds.coordinateTolerance, box.height)
                    if let low = firstPopulated, let high = lastPopulated, row > low, row < high,
                        nonempty(row).count == 1, let firstCol = orderedColumns.first,
                        let lastCol = orderedColumns.last, overlapped.count >= 2,
                        box.minX >= tableMinX - margin, box.maxX <= tableMaxX + margin
                    {
                        let targetFirst =
                            abs(box.minX - columnSpans[overlapped[0]]!.minX) <= margin ? overlapped[0] : firstCol
                        cells[index].columns = targetFirst...max(overlapped.last!, lastCol)
                    } else {
                        misassignedRows.insert(row)
                    }
                } else if let ownSpan = columnSpans[anchor], overlapFraction(box, with: ownSpan) == 0 {
                    let matched = orderedColumns.filter { column in
                        guard let span = columnSpans[column] else { return false }
                        let occupied = cells.indices.contains {
                            $0 != index && cells[$0].rows.lowerBound == row && isNonEmpty(cells[$0])
                                && cells[$0].columns.contains(column)
                        }
                        return !occupied && !crossesColumns(box, assigned: column)
                            && overlapFraction(box, with: span) >= CaptureThresholds.sameLineOverlap
                    }
                    if matched.count == 1, let target = matched.first {
                        cells[index].columns = target...target
                    }
                }
            }
        }

        // Partition rows into contiguous segments separated by any rejected row so an interior drop
        // never merges across the gap or suppresses the released row's paragraph text.
        var segments: [[Int]] = []
        for row in initialRows {
            if misassignedRows.contains(row) {
                if segments.last?.isEmpty == false { segments.append([]) }
            } else {
                if segments.isEmpty { segments.append([]) }
                segments[segments.count - 1].append(row)
            }
        }
        segments.removeAll(where: \.isEmpty)

        var output: [CaptureDocumentInput.Table] = []
        for segmentRows in segments {
            let segmentSet = Set(segmentRows)
            var segmentCells = cells.filter { segmentSet.contains($0.rows.lowerBound) }
            func segNonempty(_ row: Int) -> [Int] {
                segmentCells.indices.filter { segmentCells[$0].rows.lowerBound == row && isNonEmpty(segmentCells[$0]) }
            }
            guard let header = segmentRows.first else { continue }
            var removed: Set<Int> = []
            for (offset, row) in segmentRows.enumerated() where row != header {
                let source = segNonempty(row)
                guard source.count == 1, let donor = source.first, segmentCells[donor].columns.count == 1,
                    let donorBox = textBox(segmentCells[donor])
                else { continue }
                let donorColumn = segmentCells[donor].columns.lowerBound
                guard !crossesColumns(donorBox, assigned: donorColumn),
                    !columnSpans.contains(where: { column, span in
                        column != donorColumn
                            && overlapFraction(donorBox, with: span) >= CaptureThresholds.sameLineOverlap
                    })
                else { continue }
                let neighbors = [offset - 1, offset + 1].filter { segmentRows.indices.contains($0) }
                let candidates = neighbors.compactMap { neighbor -> (row: Int, cell: Int, gap: CGFloat)? in
                    let targetRow = segmentRows[neighbor]
                    guard targetRow != header, !removed.contains(targetRow), segNonempty(targetRow).count >= 2,
                        let target = segNonempty(targetRow).first(where: {
                            segmentCells[$0].columns == segmentCells[donor].columns
                        }),
                        let targetBox = textBox(segmentCells[target])
                    else { return nil }
                    let span = donorBox.union(targetBox)
                    let labels = segNonempty(targetRow).filter { $0 != target }.compactMap { textBox(segmentCells[$0]) }
                    guard labels.contains(where: { $0.midY >= span.minY && $0.midY <= span.maxY }) else { return nil }
                    let gap = max(0, max(donorBox.minY, targetBox.minY) - min(donorBox.maxY, targetBox.maxY))
                    let height = lines.filter { CaptureDocument.covers($0.box, by: span) }.map(\.box.height).sorted()
                    guard let lineHeight = height.first, gap <= lineHeight,
                        abs(donorBox.minX - targetBox.minX) <= max(CaptureThresholds.coordinateTolerance, lineHeight)
                    else { return nil }
                    return (targetRow, target, gap)
                }
                guard let target = candidates.min(by: { $0.gap < $1.gap }) else { continue }
                let targetBox = textBox(segmentCells[target.cell])!
                let texts =
                    donorBox.midY > targetBox.midY
                    ? [segmentCells[donor].text, segmentCells[target.cell].text]
                    : [segmentCells[target.cell].text, segmentCells[donor].text]
                segmentCells[target.cell].text = CaptureDocument.join(texts)
                segmentCells[target.cell].box = donorBox.union(targetBox)
                removed.insert(row)
            }
            segmentCells.removeAll { removed.contains($0.rows.lowerBound) }
            let kept = Set(segmentCells.map(\.rows.lowerBound)).sorted()
            guard !kept.isEmpty else { continue }
            if !removed.isEmpty || !misassignedRows.isEmpty || segments.count > 1 {
                segmentCells = segmentCells.map { cell in
                    var cell = cell
                    let low = kept.filter { $0 < cell.rows.lowerBound }.count
                    let high = kept.filter { $0 <= cell.rows.upperBound }.count - 1
                    cell.rows = low...max(low, high)
                    return cell
                }
            }
            let rows = Set(segmentCells.map(\.rows.lowerBound)).sorted()
            guard let first = rows.first,
                segmentCells.contains(where: { $0.rows.lowerBound == first && isNonEmpty($0) })
            else { continue }
            let occupied = rows.map { row in
                segmentCells.filter { $0.rows.lowerBound == row && isNonEmpty($0) }
                    .reduce(into: Set<Int>()) { columns, cell in columns.formUnion(cell.columns) }.count
            }.filter { $0 > 0 }
            // At least two populated rows must establish the grid; sparse rows remain intact once established.
            guard occupied.filter({ $0 >= 2 }).count >= 2 else { continue }
            let box: CGRect
            if !misassignedRows.isEmpty || segments.count > 1 {
                let keptBox = segmentCells.compactMap(\.box).reduce(CGRect.null) { $0.union($1) }
                box = keptBox.isNull ? table.box : keptBox
            } else {
                box = table.box
            }
            output.append(.init(cells: segmentCells, box: box))
        }
        return output
    }
}
