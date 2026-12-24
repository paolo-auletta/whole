import CoreGraphics

/// Recursive XY-cut shared by paragraph assembly, reflow and table recovery. Reserved grids and accepted
/// tables keep their cell gutters. Coordinates use Vision's bottom-left origin.
enum CaptureReadingOrder {
    static func ordered(_ elements: [CaptureLayout.Element]) -> [CaptureLayout.Element] {
        let lineHeights = elements.filter { $0.lineCount > 0 && $0.box.height > 0 }
            .map { $0.box.height / CGFloat($0.lineCount) }.sorted()
        let lineHeight =
            lineHeights.isEmpty
            ? elements.map(\.box.height).filter { $0 > 0 }.min() ?? 0
            : lineHeights[(lineHeights.count - 1) / 2]
        // The recorded two-column page has 0.001–0.003 projection gaps caused by ragged paragraph ends, versus a
        // 0.016 normal line height and a 0.018 title gap. Half a line rejects those hairline gaps without losing the
        // full-width title/footer bands. Otherwise a tiny horizontal slit would override the genuine page gutter.
        return cut(elements, horizontalGap: lineHeight * CaptureThresholds.horizontalGapLines)
    }

    /// Full-width title/footer bands do not establish the wrap measure of the columns between them.
    static func columnRegions(_ elements: [CaptureLayout.Element]) -> [[CaptureLayout.Element]] {
        guard !elements.isEmpty else { return [] }
        guard let columns = columns(elements) else { return [elements] }
        return [columns.top, columns.left, columns.right, columns.bottom].flatMap { columnRegions($0) }
    }

    private static func cut(_ elements: [CaptureLayout.Element], horizontalGap: CGFloat) -> [CaptureLayout.Element] {
        guard elements.count > 1 else { return elements }
        if let columns = columns(elements) {
            return cut(columns.top, horizontalGap: horizontalGap)
                + cut(columns.left, horizontalGap: horizontalGap)
                + cut(columns.right, horizontalGap: horizontalGap)
                + cut(columns.bottom, horizontalGap: horizontalGap)
        }
        if let position = widestGap(elements.map(\.box), horizontal: true, minimum: horizontalGap) {
            let above = elements.filter { $0.box.minY >= position }
            let below = elements.filter { $0.box.maxY <= position }
            if !above.isEmpty && !below.isEmpty && above.count + below.count == elements.count {
                return cut(above, horizontalGap: horizontalGap) + cut(below, horizontalGap: horizontalGap)
            }
        }
        // No whitespace cut remains. Within a leaf band, overlapping glyph boxes still form left-to-right rows.
        return CaptureLayout.visualRows(elements).flatMap(\.elements)
    }

    /// A page gutter has stacked content on both sides over their shared vertical extent. Full-width blocks
    /// above and below that extent stay in their own bands. Alternating chat bubbles have no shared coverage.
    static func columns(_ elements: [CaptureLayout.Element]) -> (
        top: [CaptureLayout.Element], left: [CaptureLayout.Element], right: [CaptureLayout.Element],
        bottom: [CaptureLayout.Element]
    )? {
        guard elements.count >= 2, !CaptureLayout.isGridRegion(elements) else { return nil }
        let heights = elements.filter { $0.lineCount > 0 }.map { $0.box.height / CGFloat($0.lineCount) }.sorted()
        let lineHeight = heights.isEmpty ? 0 : heights[(heights.count - 1) / 2]
        let dilation = lineHeight * CaptureThresholds.horizontalGapLines
        let edges = Array(Set(elements.flatMap { [$0.box.minX, $0.box.maxX] })).sorted()
        var best: (gap: CGFloat, groups: [[CaptureLayout.Element]])?
        for (a, b) in zip(edges, edges.dropFirst()) {
            let x = (a + b) / 2
            let left = elements.filter { $0.box.maxX <= x }
            let right = elements.filter { $0.box.minX >= x }
            guard !left.isEmpty, !right.isEmpty else { continue }
            func stackedLines(_ side: [CaptureLayout.Element]) -> Int {
                CaptureLayout.visualRows(side).reduce(0) { count, row in
                    count + (row.elements.map { max(1, $0.lineCount) }.max() ?? 0)
                }
            }
            let leftLines = stackedLines(left)
            let rightLines = stackedLines(right)
            let minLines = min(leftLines, rightLines)
            let maxLines = max(leftLines, rightLines)
            guard minLines >= CaptureThresholds.gutterStackLines || (minLines >= 2 && maxLines >= 5) else { continue }
            let leftBox = left.map(\.box).reduce(CGRect.null) { $0.union($1) }
            let rightBox = right.map(\.box).reduce(CGRect.null) { $0.union($1) }
            let gap = rightBox.minX - leftBox.maxX
            let sharedHeight = min(leftBox.maxY, rightBox.maxY) - max(leftBox.minY, rightBox.minY)
            guard gap > 0,
                minLines >= CaptureThresholds.gutterStackLines
                    || gap >= lineHeight * CaptureThresholds.fragmentMaxGapLines,
                sharedHeight >= min(leftBox.height, rightBox.height) * CaptureThresholds.gutterSpan
            else {
                continue
            }
            let common = left + right
            let shared = common.filter {
                $0.box.maxY > max(leftBox.minY, rightBox.minY) && $0.box.minY < min(leftBox.maxY, rightBox.maxY)
            }
            guard !CaptureLayout.isGridRegion(shared) else { continue }
            let crossing = elements.filter { $0.box.minX < x && $0.box.maxX > x }
            // A full-width band must actually span across both columns; a 0.0002 x-jitter on one column's edge
            // must not promote a sidebar heading into a top banner above the main column.
            guard crossing.allSatisfy({ $0.box.minX < leftBox.maxX && $0.box.maxX > rightBox.minX }) else { continue }
            let top = crossing.filter { $0.box.minY >= max(leftBox.maxY, rightBox.maxY) }
            let bottom = crossing.filter { $0.box.maxY <= min(leftBox.minY, rightBox.minY) }
            guard top.count + bottom.count == crossing.count else { continue }
            let smaller = left.count <= right.count ? left : right
            let other = left.count <= right.count ? right : left
            let covered = smaller.filter { element in
                other.contains {
                    min(element.box.maxY, $0.box.maxY) + dilation * 2 > max(element.box.minY, $0.box.minY)
                }
            }.count
            guard covered * 2 >= smaller.count else { continue }
            let leftIntervals = intervals(left.map { $0.box.insetBy(dx: 0, dy: -dilation) })
            let rightIntervals = intervals(right.map { $0.box.insetBy(dx: 0, dy: -dilation) })
            let overlap = leftIntervals.reduce(CGFloat.zero) { total, a in
                total + rightIntervals.reduce(CGFloat.zero) { sum, b in sum + max(0, min(a.1, b.1) - max(a.0, b.0)) }
            }
            let leftHeight = leftIntervals.reduce(CGFloat.zero) { $0 + $1.1 - $1.0 }
            let rightHeight = rightIntervals.reduce(CGFloat.zero) { $0 + $1.1 - $1.0 }
            guard overlap >= min(leftHeight, rightHeight) * CaptureThresholds.sameLineOverlap else { continue }
            if gap > (best?.gap ?? 0) { best = (gap, [top, left, right, bottom]) }
        }
        guard let groups = best?.groups else { return nil }
        return (groups[0], groups[1], groups[2], groups[3])
    }

    private static func intervals(_ boxes: [CGRect]) -> [(CGFloat, CGFloat)] {
        var result: [(CGFloat, CGFloat)] = []
        for box in boxes.sorted(by: { $0.minY < $1.minY }) {
            if let last = result.last, box.minY <= last.1 {
                result[result.count - 1].1 = max(last.1, box.maxY)
            } else {
                result.append((box.minY, box.maxY))
            }
        }
        return result
    }

    /// Empty intervals in the union of the boxes' Y (horizontal band) or X (vertical gutter) projections. A gap in
    /// this union spans the entire opposite axis. Pick the widest, breaking ties by the lower coordinate.
    private static func widestGap(_ boxes: [CGRect], horizontal: Bool, minimum: CGFloat) -> CGFloat? {
        let intervals = boxes.map { horizontal ? ($0.minY, $0.maxY) : ($0.minX, $0.maxX) }
            .sorted { $0.0 < $1.0 }
        guard let first = intervals.first else { return nil }
        var end = first.1
        var best: (width: CGFloat, position: CGFloat)?
        for interval in intervals.dropFirst() {
            let width = interval.0 - end
            if width > 0 && width >= minimum && width > (best?.width ?? 0) {
                best = (width, (end + interval.0) / 2)
            }
            end = max(end, interval.1)
        }
        return best?.position
    }
}
