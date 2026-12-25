import CoreGraphics
import Foundation

/// Vision-independent input. Coordinates have Vision's bottom-left origin. Keeping the adapter this small lets
/// layout rules be exercised without OCR, permissions, or an installed document model.
struct CaptureDocumentInput: Sendable {
    struct Paragraph: Sendable, Equatable {
        var lines: [RecognizedPiece]
        var box: CGRect
        var isTitle = false
        var transcript: String? = nil
        // Boundaries rejoined after Vision split one prose paragraph into separate observations.
        var joinedLineBreaks: Set<Int> = []
        /// Monospaced text (`CaptureCode`): `transcript` is copied as it is.
        var isCode = false
    }

    struct Item: Sendable {
        enum Marker: Sendable { case unordered, ordered }
        var text: String
        var marker: String
        var kind: Marker
        var box: CGRect
        var depth = 0
        var line: RecognizedPiece? = nil
        var transcript: String? = nil
        var continuations: [Paragraph] = []
        var tables: [Table] = []
    }

    struct List: Sendable {
        var items: [Item]
        var box: CGRect
    }

    struct Cell: Sendable {
        var text: String
        var rows: ClosedRange<Int>
        var columns: ClosedRange<Int>
        var box: CGRect? = nil
    }

    struct Table: Sendable {
        var cells: [Cell]
        var box: CGRect
    }

    /// Vision's item containers can include their enclosing list again. A real nested region must shrink.
    static func isNestedRegion(_ child: CGRect, in parent: CGRect) -> Bool {
        guard child.width > 0, child.height > 0, parent.width > 0, parent.height > 0 else { return false }
        let overlap = child.intersection(parent)
        return !overlap.isNull
            && overlap.width * overlap.height >= child.width * child.height * CaptureThresholds.nestedRegionArea
            && child.width * child.height < parent.width * parent.height * CaptureThresholds.nestedRegionArea
    }

    /// An item's own text without its marker. A parent item that holds a nested list is rebuilt from its own
    /// lines, which start with the marker; `itemString` (used otherwise) already leaves it out.
    static func strippingMarker(_ marker: String, from text: String) -> String {
        let marker = marker.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !marker.isEmpty, text.hasPrefix(marker), CaptureMarker.separates(text.dropFirst(marker.count))
        else { return text }
        return text.dropFirst(marker.count).trimmingCharacters(in: .whitespaces)
    }

    var paragraphs: [Paragraph] = []
    var lists: [List] = []
    var tables: [Table] = []
    /// Lines retained for body-size estimation after structural dedup removes duplicate observations.
    var typographyLines: [RecognizedPiece] = []

    var allTypographyLines: [RecognizedPiece] {
        paragraphs.flatMap(\.lines) + typographyLines
    }
}

/// The structure used by both clipboard representations. No formatting step rewrites recognized words.
public struct CaptureDocument: Sendable, Equatable {
    public enum Block: Sendable, Equatable {
        case heading(level: Int, text: String)
        case paragraph(String)
        case list(CaptureList)
        case table([[String]])
        case code(String)
    }

    public struct CaptureList: Sendable, Equatable {
        public struct Item: Sendable, Equatable {
            public var text: String
            public var marker: String
            public var children: [CaptureList]
            /// Ordered blocks after the item's lead text. Empty keeps the ordinary text-plus-children form.
            public var continuation: [Block]

            public init(text: String, marker: String, children: [CaptureList] = [], continuation: [Block] = []) {
                self.text = text
                self.marker = marker
                self.children = children
                self.continuation = continuation
            }
        }

        public var ordered: Bool
        public var items: [Item]

        public init(ordered: Bool, items: [Item]) {
            self.ordered = ordered
            self.items = items
        }
    }

    public var blocks: [Block]

    public init(blocks: [Block]) { self.blocks = blocks }

    init(_ source: CaptureDocumentInput) {
        let source = CaptureCode.prepare(source)
        let input = CaptureReconciliation.prepare(source)
        // Dedupe against each item's region, not the whole list rectangle: unrelated text between list items stays.
        func tableRegions(_ table: CaptureDocumentInput.Table) -> [CGRect] {
            let cells = table.cells.compactMap(\.box)
            return cells.isEmpty ? [table.box] : cells
        }
        let occupied =
            input.lists.flatMap { list in
                list.items.flatMap { item in
                    [item.box] + item.tables.flatMap(tableRegions)
                }
            } + input.tables.flatMap(tableRegions)
        var paragraphs: [CaptureDocumentInput.Paragraph] = []
        for paragraph in input.paragraphs {
            let lines = paragraph.lines.filter { line in
                !line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && !occupied.contains { Self.covers(line.box, by: $0) }
            }
            guard !lines.isEmpty else { continue }
            let box = lines.map(\.box).reduce(CGRect.null) { $0.union($1) }
            // Vision can expose its title both separately and as a paragraph.
            if let index = paragraphs.firstIndex(where: { Self.covers(box, by: $0.box) && Self.covers($0.box, by: box) }
            ) {
                paragraphs[index].isTitle = paragraphs[index].isTitle || paragraph.isTitle
            } else {
                paragraphs.append(
                    .init(
                        lines: lines, box: box, isTitle: paragraph.isTitle,
                        transcript: lines.count == paragraph.lines.count ? paragraph.transcript : nil,
                        joinedLineBreaks: lines.count == paragraph.lines.count ? paragraph.joinedLineBreaks : [],
                        isCode: paragraph.isCode))
            }
        }
        // List/table lines still describe body size even though their duplicate paragraphs aren't emitted.
        let bodyLines = source.allTypographyLines.reduce(into: [RecognizedPiece]()) { lines, line in
            if !lines.contains(where: {
                $0.text == line.text && Self.covers(line.box, by: $0.box) && Self.covers($0.box, by: line.box)
            }) {
                lines.append(line)
            }
        }
        let body = CaptureTypography(lines: bodyLines)
        var positioned: [CaptureLayout.Element] = paragraphs.enumerated().map { index, paragraph in
            .init(
                box: paragraph.box,
                block: Self.block(paragraph),
                lineCount: paragraph.lines.count,
                headingSize: Self.headingSize(paragraph, body: body)
                    .map { CaptureTypography.headingScale(paragraph.lines) ?? $0 },
                paragraphIndex: index)
        }
        for list in input.lists {
            let observedLines = list.items.reduce(0) { count, item in
                let ownLines = max(
                    1,
                    source.paragraphs.flatMap(\.lines).filter { Self.covers($0.box, by: item.box) }.count)
                let continuationLines = item.continuations.reduce(0) { $0 + max(1, $1.lines.count) }
                let tableLines = item.tables.reduce(0) { $0 + Self.rows($1).count }
                return count + ownLines + continuationLines + tableLines
            }
            positioned += Self.lists(list).map {
                .init(box: list.box, block: .list($0), lineCount: max(observedLines, $0.items.count))
            }
        }
        for table in input.tables {
            let rows = Self.rows(table)
            if !rows.isEmpty { positioned.append(.init(box: table.box, block: .table(rows), lineCount: rows.count)) }
        }
        positioned = CaptureLayout.recoveringTables(positioned)
        // One the size of the page's smallest heading is one too, even if its own letters say a little less.
        if let smallest = positioned.compactMap(\.headingSize).min() {
            for index in positioned.indices where positioned[index].headingSize == nil {
                guard let paragraph = positioned[index].paragraphIndex.map({ paragraphs[$0] }),
                    case .paragraph = positioned[index].block,
                    Self.headingSize(paragraph, body: body, advance: CaptureThresholds.headingPeerAdvance) != nil,
                    let size = CaptureTypography.headingScale(paragraph.lines),
                    smallest / size <= CaptureThresholds.headingLevelGap
                else { continue }
                positioned[index].headingSize = size
            }
        }
        // Rank headings after recovery so that narrow cells cannot shift the heading levels.
        // Each level starts at a gap between sizes: one level's own sizes run into each other.
        var levels: [CGFloat: Int] = [:]
        var previous: CGFloat?
        var rank = 0
        for size in positioned.compactMap(\.headingSize).sorted(by: >) {
            if let previous, previous / size > CaptureThresholds.headingLevelGap { rank += 1 }
            levels[size] = rank
            previous = size
        }
        for index in positioned.indices {
            guard let size = positioned[index].headingSize, case .paragraph(let text) = positioned[index].block
            else { continue }
            positioned[index].block = .heading(
                level: min(3, levels[size, default: 2] + 1), text: Self.join(text.components(separatedBy: .newlines)))
        }
        blocks = CaptureLayout.blocks(positioned, inferTables: false)
    }

    private static func block(_ paragraph: CaptureDocumentInput.Paragraph) -> Block {
        if paragraph.isCode {
            return .code(paragraph.transcript ?? paragraph.lines.map(\.text).joined(separator: "\n"))
        }
        return .paragraph(
            CapturedText.reflow(
                paragraph.lines, transcript: paragraph.transcript, joining: paragraph.joinedLineBreaks))
    }

    /// Most of the line's area must be inside the structural region; matching text elsewhere isn't a duplicate.
    static func covers(_ line: CGRect, by region: CGRect) -> Bool {
        guard line.width > 0, line.height > 0 else { return false }
        let overlap = line.intersection(region)
        return !overlap.isNull
            && overlap.width * overlap.height >= line.width * line.height * CaptureThresholds.coveredArea
    }

    /// `advance` is how much wider than the page's text its letters have to be.
    static func headingSize(
        _ paragraph: CaptureDocumentInput.Paragraph, body: CaptureTypography,
        advance: CGFloat = CaptureThresholds.headingAdvance
    ) -> CGFloat? {
        if paragraph.isCode { return nil }
        let count = paragraph.lines.reduce(0) { $0 + $1.text.count }
        let size = body.ratios(paragraph.lines)
        // A word with no tall letters has a low box: that alone doesn't rule out a heading. One or two characters are
        // too few to go by their width, and a long line's is exact.
        guard size.advance >= advance,
            max(size.combined, min(size.advance, size.combined * 1.05))
                >= CaptureThresholds.headingSize * advance / CaptureThresholds.headingAdvance,
            count > 2 || size.height >= 1, count <= 40 || size.advance >= 1.2,
            (paragraph.lines.count <= CaptureThresholds.headingLines || paragraph.isTitle),
            count <= CaptureThresholds.headingCharacters
        else {
            return nil
        }
        return CaptureTypography.looksLikeCommand(Self.join(paragraph.lines.map(\.text))) ? nil : size.combined
    }

    /// Keep a single line's internal whitespace intact and use the conservative fallback for wrapped lines.
    static func join(_ lines: [String]) -> String {
        lines.count == 1
            ? lines[0].trimmingCharacters(in: .whitespacesAndNewlines)
            : CapturedText.joiningLines(lines.joined(separator: "\n"))
    }

    private static func lists(_ list: CaptureDocumentInput.List) -> [CaptureList] {
        let items = list.items.filter { !$0.text.isEmpty }.sorted { $0.box.maxY > $1.box.maxY }
        guard !items.isEmpty else { return [] }
        // Vision sometimes flattens nested lists. Indentation forms a stack so a return to a parent also dedents.
        var indents: [CGFloat] = []
        var depths: [Int] = []
        for item in items {
            let tolerance = max(
                CaptureThresholds.coordinateTolerance, item.box.height * CaptureThresholds.listIndentHeight)
            while let last = indents.last, item.box.minX < last - tolerance { indents.removeLast() }
            if indents.last.map({ item.box.minX > $0 + tolerance }) ?? true { indents.append(item.box.minX) }
            depths.append(max(item.depth, indents.count - 1))
        }
        var index = 0
        func read(_ depth: Int) -> [(list: CaptureList, box: CGRect)] {
            var groups: [(list: CaptureList, box: CGRect)] = []
            while index < items.count && depths[index] >= depth {
                let item = items[index]
                let ownDepth = depths[index]
                index += 1
                let children = index < items.count && depths[index] > ownDepth ? read(depths[index]) : []
                var output = CaptureList.Item(text: item.text, marker: item.marker, children: children.map(\.list))
                if !item.continuations.isEmpty || !item.tables.isEmpty {
                    var continuationElements: [CaptureLayout.Element] = item.continuations.map {
                        .init(
                            box: $0.box,
                            block: Self.block($0),
                            lineCount: $0.lines.count)
                    }
                    for table in item.tables {
                        let rows = Self.rows(table)
                        if !rows.isEmpty { continuationElements.append(.init(box: table.box, block: .table(rows))) }
                    }
                    continuationElements = CaptureLayout.recoveringTables(continuationElements)
                    let nested: [CaptureLayout.Element] = children.map { .init(box: $0.box, block: .list($0.list)) }
                    output.continuation = (continuationElements + nested).sorted { $0.box.maxY > $1.box.maxY }
                        .map(\.block)
                }
                let box = (item.continuations.map(\.box) + item.tables.map(\.box) + children.map(\.box))
                    .reduce(item.box) { $0.union($1) }
                let ordered = item.kind == .ordered
                if groups.last?.list.ordered != ordered { groups.append((.init(ordered: ordered, items: []), box)) }
                let last = groups.count - 1
                groups[last].list.items.append(output)
                groups[last].box = groups[last].box.union(box)
            }
            return groups
        }
        return read(depths.min() ?? 0).map(\.list)
    }

    private static func rows(_ table: CaptureDocumentInput.Table) -> [[String]] {
        guard let lastRow = table.cells.map(\.rows.upperBound).max(),
            let lastColumn = table.cells.map(\.columns.upperBound).max(),
            lastRow >= 0, lastColumn >= 0, lastRow < 1000, lastColumn < 1000,
            (lastRow + 1) * (lastColumn + 1) <= 100_000
        else { return [] }
        var rows = Array(repeating: Array(repeating: "", count: lastColumn + 1), count: lastRow + 1)
        // Vision repeats spanning cells in rows/columns. Emit only the upper-left anchor; covered cells stay empty.
        for cell in table.cells where cell.rows.lowerBound >= 0 && cell.columns.lowerBound >= 0 {
            let value = join(cell.text.components(separatedBy: .newlines))
            if !value.isEmpty || rows[cell.rows.lowerBound][cell.columns.lowerBound].isEmpty {
                rows[cell.rows.lowerBound][cell.columns.lowerBound] = value
            }
        }
        while rows.last?.allSatisfy({ $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) == true {
            rows.removeLast()
        }
        return rows
    }
}
