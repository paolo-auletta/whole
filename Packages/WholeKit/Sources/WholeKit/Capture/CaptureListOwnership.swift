import CoreGraphics
import Foundation

/// Own every indented block until the next peer, section boundary or outdented block.
enum CaptureListOwnership {
    private static func firstLine(_ paragraph: CaptureDocumentInput.Paragraph) -> RecognizedPiece? {
        paragraph.lines.max { $0.box.maxY < $1.box.maxY }
    }

    private static func paragraphText(_ paragraph: CaptureDocumentInput.Paragraph) -> String {
        paragraph.transcript
            ?? CaptureDocument.join(
                paragraph.lines.sorted { $0.box.maxY > $1.box.maxY }.map(\.text))
    }

    private static func overlapsFirstLine(_ line: RecognizedPiece, item: CaptureDocumentInput.Item) -> Bool {
        let overlap = line.box.intersection(item.box)
        return !overlap.isNull && overlap.width > 0
            && overlap.height >= min(line.box.height, item.box.height) * CaptureThresholds.sameLineOverlap
    }

    private struct Parent {
        var paragraph: Int
        var number: Int?
        var item: CaptureDocumentInput.Item
    }

    private static func isNextPeer(_ previous: Parent, _ candidate: Parent, anchor: Parent) -> Bool {
        guard previous.item.kind == candidate.item.kind,
            abs(candidate.item.box.minX - anchor.item.box.minX) <= CaptureThresholds.parentIndentTolerance
        else { return false }
        switch (previous.number, candidate.number) {
        case (let a?, let b?): return b == a + 1
        case (nil, nil): return candidate.item.marker == anchor.item.marker
        default: return false
        }
    }

    /// Rebuild runs of consecutive ordered or bullet parents around their recognized children, continuations,
    /// and indented tables. Vision can also return some parents as list items, so match those before assigning.
    static func prepare(_ source: CaptureDocumentInput) -> CaptureDocumentInput {
        var items = source.lists.flatMap(\.items)
        let native = items.count
        var parents = source.paragraphs.enumerated().compactMap { index, paragraph -> Parent? in
            guard !paragraph.isTitle, !paragraph.isCode, let line = firstLine(paragraph),
                !source.tables.contains(where: { CaptureDocument.covers(paragraph.box, by: $0.box) })
            else { return nil }
            let transcript = paragraphText(paragraph)
            guard let marker = CaptureMarker(line.text), let whole = CaptureMarker(transcript),
                whole.text == marker.text,
                !whole.content.isEmpty
            else { return nil }
            let item = CaptureDocumentInput.Item(
                text: whole.content, marker: marker.text, kind: marker.number == nil ? .unordered : .ordered,
                box: paragraph.box, line: line)
            guard
                marker.number != nil || marker.isBullet || items.contains(where: { overlapsFirstLine(line, item: $0) })
                    || !CaptureTypography.looksLikeCommand(whole.content)
            else { return nil }
            return Parent(paragraph: index, number: marker.number, item: item)
        }
        guard !parents.isEmpty else { return source }
        // Validate sequences among peers before looking for descendants. Native OCR can recognize only the
        // indented items; synthesize the missing parent items without changing their recognized markers.
        for parent in parents {
            guard let line = parent.item.line else { continue }
            if !items.contains(where: { overlapsFirstLine(line, item: $0) }) { items.append(parent.item) }
        }
        var levels: [[Parent]] = []
        for parent in parents.sorted(by: { $0.item.box.minX < $1.item.box.minX }) {
            if let level = levels.indices.first(where: {
                abs(levels[$0][0].item.box.minX - parent.item.box.minX) <= CaptureThresholds.parentIndentTolerance
            }) {
                levels[level].append(parent)
            } else {
                levels.append([parent])
            }
        }
        let ordered = levels.flatMap { $0.sorted { $0.item.box.maxY > $1.item.box.maxY } }
        parents = ordered

        let typography = CaptureTypography(lines: source.allTypographyLines)
        let tableBoxes = source.tables.flatMap { table in
            let cells = table.cells.compactMap(\.box)
            return cells.isEmpty ? [table.box] : cells
        }
        let elements: [CaptureLayout.Element] =
            source.paragraphs.enumerated().compactMap { index, paragraph in
                guard !tableBoxes.contains(where: { CaptureDocument.covers(paragraph.box, by: $0) }) else { return nil }
                return .init(
                    box: paragraph.box, block: paragraph.isCode ? .code("") : .paragraph(paragraphText(paragraph)),
                    lineCount: paragraph.lines.count,
                    headingSize: CaptureDocument.headingSize(paragraph, body: typography), paragraphIndex: index)
            }
            + source.tables.enumerated().map { index, table in
                let rowCount = max(1, Set(table.cells.map(\.rows.lowerBound)).count)
                return .init(box: table.box, block: .table([]), lineCount: rowCount, tableIndex: index)
            }
        let sections = Set(elements.filter { $0.headingSize != nil }.compactMap(\.paragraphIndex))
        let regions = CaptureReadingOrder.columnRegions(elements)
        let hasResolvedGutter = regions.count > 1
        var columns: [Int: CGRect] = [:]
        var paragraphRegions: [Int: Int] = [:]
        var tableRegions: [Int: Int] = [:]
        for (regionIndex, region) in regions.enumerated() {
            let box = region.map(\.box).reduce(CGRect.null) { $0.union($1) }
            for element in region {
                if let index = element.paragraphIndex {
                    columns[index] = box
                    paragraphRegions[index] = regionIndex
                }
                if let index = element.tableIndex { tableRegions[index] = regionIndex }
            }
        }

        let matchingItems = source.paragraphs.map { paragraph -> [Int] in
            guard !paragraph.isCode, let line = firstLine(paragraph) else { return [] }
            return items.indices.filter {
                let item = items[$0]
                return overlapsFirstLine(line, item: item)
                    && CaptureReconciliation.validMarker(item.marker, text: item.text, line: line.text)
            }
        }
        let parentParagraphs = Set(parents.map(\.paragraph))
        let proseParagraphs: [(box: CGRect, section: Bool)] = source.paragraphs.indices.filter { index in
            !parentParagraphs.contains(index) && matchingItems[index].isEmpty
                && !source.tables.contains { CaptureDocument.covers(source.paragraphs[index].box, by: $0.box) }
        }.map { (box: source.paragraphs[$0].box, section: sections.contains($0)) }
        let proseTables: [(box: CGRect, section: Bool)] = source.tables.map { (box: $0.box, section: false) }
        let prose = proseParagraphs + proseTables
        let barriers = parents.map { parent in
            let box = parent.item.box
            return prose.filter {
                $0.box.midY < box.minY && $0.box.minX < box.maxX && $0.box.maxX > box.minX
                    && ($0.section || $0.box.minX <= box.minX + CaptureThresholds.parentIndentTolerance)
            }.map(\.box.maxY).max() ?? -.infinity
        }

        var input = source
        var consumedParents: Set<Int> = []
        var consumedItems: Set<Int> = []
        var consumedTables: Set<Int> = []
        var recovered: [CaptureDocumentInput.List] = []
        var loose: [CaptureDocumentInput.List] = []
        var index = 0
        while index < parents.count {
            if consumedParents.contains(parents[index].paragraph) { index += 1; continue }
            var end = index + 1
            while end < parents.count && isNextPeer(parents[end - 1], parents[end], anchor: parents[index])
                && parents[end].item.box.maxY > barriers[end - 1]
            { end += 1 }

            let group = parents[index..<end]
            let parentItems = Set(group.flatMap { matchingItems[$0.paragraph] })
            let column = columns[parents[index].paragraph] ?? group.map(\.item.box).reduce(CGRect.null) { $0.union($1) }
            let columnRegion = paragraphRegions[parents[index].paragraph]
            let listMaxX = group.map(\.item.box.maxX).max() ?? column.maxX
            var assembled: [CaptureDocumentInput.Item] = []
            var children: Set<Int> = []
            var continuationParagraphs: Set<Int> = []
            var continuationTables: Set<Int> = []
            for offset in index..<end {
                let parent = parents[offset]
                let box = parent.item.box
                let nextParent =
                    parents.dropFirst(offset + 1).first {
                        abs($0.item.box.minX - box.minX) <= CaptureThresholds.parentIndentTolerance
                            && $0.item.box.maxY < box.minY
                    }?.item.box.maxY ?? -.infinity
                let lower = max(nextParent, barriers[offset])
                let candidates = items.indices.filter {
                    let child = items[$0].box
                    return !parentItems.contains($0) && !consumedItems.contains($0)
                        && child.midY < box.minY && child.midY > lower
                        && child.minX < column.maxX && child.maxX > column.minX
                        && child.minX > box.minX + CaptureThresholds.childIndent
                }.sorted { items[$0].box.maxY > items[$1].box.maxY }
                let start = assembled.count
                assembled.append(parent.item)
                for candidate in candidates {
                    var child = items[candidate]
                    child.depth = max(1, child.depth)
                    assembled.append(child)
                    children.insert(candidate)
                }
                for paragraph in source.paragraphs.indices {
                    let content = source.paragraphs[paragraph]
                    guard !content.isTitle, !sections.contains(paragraph), !parentParagraphs.contains(paragraph),
                        matchingItems[paragraph].isEmpty,
                        content.box.midY < box.minY && content.box.midY > lower,
                        content.box.minX > box.minX + CaptureThresholds.childIndent,
                        content.box.minX < column.maxX,
                        !source.tables.contains(where: { CaptureDocument.covers(content.box, by: $0.box) }),
                        !items.contains(where: { CaptureDocument.covers(content.box, by: $0.box) })
                    else { continue }
                    let owners = (start..<assembled.count).filter {
                        assembled[$0].box.minY > content.box.midY
                            && assembled[$0].box.minX + CaptureThresholds.childIndent < content.box.minX
                    }
                    guard let owner = owners.min(by: { assembled[$0].box.minY < assembled[$1].box.minY }) else {
                        continue
                    }
                    assembled[owner].continuations.append(content)
                    continuationParagraphs.insert(paragraph)
                }
                for tableIndex in source.tables.indices where !consumedTables.contains(tableIndex) {
                    let table = source.tables[tableIndex]
                    let sharesColumn =
                        hasResolvedGutter
                        ? (columnRegion != nil && tableRegions[tableIndex] == columnRegion)
                        : (table.box.minX < listMaxX)
                    guard sharesColumn,
                        table.box.maxY <= box.minY + CaptureThresholds.coordinateTolerance,
                        table.box.midY < box.minY && table.box.midY > lower,
                        table.box.minX > box.minX + CaptureThresholds.childIndent,
                        table.box.minX < column.maxX
                    else { continue }
                    let owners = (start..<assembled.count).filter {
                        let owner = assembled[$0]
                        return owner.box.minY + CaptureThresholds.coordinateTolerance >= table.box.maxY
                            && owner.box.minX + CaptureThresholds.childIndent < table.box.minX
                    }
                    guard let owner = owners.min(by: { assembled[$0].box.minY < assembled[$1].box.minY }) else {
                        continue
                    }
                    assembled[owner].tables.append(table)
                    continuationTables.insert(tableIndex)
                }
            }

            // Indented items, continuations, or tables supply the evidence to rebuild. An intervening parent may be empty.
            if !children.isEmpty || !continuationParagraphs.isEmpty || !continuationTables.isEmpty {
                consumedParents.formUnion(group.map(\.paragraph))
                consumedParents.formUnion(continuationParagraphs)
                consumedParents.formUnion(
                    parents.filter { parent in matchingItems[parent.paragraph].contains { children.contains($0) } }.map(
                        \.paragraph))
                consumedItems.formUnion(group.flatMap { matchingItems[$0.paragraph] })
                consumedItems.formUnion(children)
                consumedTables.formUnion(continuationTables)
                recovered.append(.init(items: assembled, box: listBounds(assembled)))
            } else if group.count > 1 || parents[index].number == nil {
                // Vision only makes a list of several items, and can leave one out.
                let missing = group.filter { parent in
                    guard let line = parent.item.line else { return false }
                    return !items[..<native].contains { overlapsFirstLine(line, item: $0) }
                        && isAlone(parent, in: source, sections: sections)
                }
                if !missing.isEmpty {
                    consumedParents.formUnion(missing.map(\.paragraph))
                    loose.append(.init(items: missing.map(\.item), box: listBounds(missing.map(\.item))))
                }
            }
            index = end
        }
        input.paragraphs = source.paragraphs.indices.filter { !consumedParents.contains($0) }.map {
            source.paragraphs[$0]
        }
        input.tables = source.tables.indices.filter { !consumedTables.contains($0) }.map { source.tables[$0] }
        var offset = 0
        input.lists =
            source.lists.compactMap { list in
                defer { offset += list.items.count }
                let kept = list.items.indices.filter { !consumedItems.contains(offset + $0) }.map { list.items[$0] }
                return kept.isEmpty ? nil : .init(items: kept, box: listBounds(kept))
            } + recovered
        for list in loose {
            if let index = input.lists.firstIndex(where: { isContinued($0, by: list) }) {
                input.lists[index].items += list.items
                input.lists[index].box = input.lists[index].box.union(list.box)
            } else {
                input.lists.append(list)
            }
        }
        return input
    }

    /// One item and nothing else in its paragraph, not a numbered heading.
    private static func isAlone(_ parent: Parent, in source: CaptureDocumentInput, sections: Set<Int>) -> Bool {
        !sections.contains(parent.paragraph)
            && source.paragraphs[parent.paragraph].lines.filter { CaptureMarker($0.text) != nil }.count == 1
    }

    /// Whether `other` sits right above or below an item of `list`, at the same indent and with the same markers.
    private static func isContinued(_ list: CaptureDocumentInput.List, by other: CaptureDocumentInput.List) -> Bool {
        list.items.contains { item in
            other.items.contains {
                let gap = max(item.box.minY - $0.box.maxY, $0.box.minY - item.box.maxY)
                return item.kind == $0.kind
                    && abs(item.box.minX - $0.box.minX) <= CaptureThresholds.parentIndentTolerance
                    && gap <= max(item.line?.box.height ?? 0, $0.line?.box.height ?? 0) * 1.5
            }
        }
    }

    private static func listBounds(_ items: [CaptureDocumentInput.Item]) -> CGRect {
        items.flatMap { [$0.box] + $0.continuations.map(\.box) + $0.tables.map(\.box) }.reduce(CGRect.null) {
            $0.union($1)
        }
    }
}
