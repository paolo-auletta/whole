import CoreGraphics

/// Vision can report one justified line as fragments in different paragraphs. Resolve the page columns first,
/// reserve structural cells, then merge shared-baseline observations before assembling vertical paragraphs.
enum CaptureParagraphAssembly {
    static func mergeFragments(_ source: CaptureDocumentInput) -> CaptureDocumentInput {
        let paragraphs = source.paragraphs
        let typography = CaptureTypography(lines: source.allTypographyLines)
        let elements: [CaptureLayout.Element] = paragraphs.enumerated().map { index, paragraph in
            .init(
                box: paragraph.box,
                block: paragraph.isCode
                    ? .code("") : .paragraph(paragraph.transcript ?? CaptureDocument.join(paragraph.lines.map(\.text))),
                lineCount: paragraph.lines.count, headingSize: CaptureDocument.headingSize(paragraph, body: typography),
                paragraphIndex: index)
        }
        var roots = Array(paragraphs.indices)
        func root(_ index: Int) -> Int {
            var index = index; while roots[index] != index { index = roots[index] }; return index
        }
        var rebuilt: [(owner: Int, line: RecognizedPiece)] = []
        let occupied = source.tables.map(\.box) + source.lists.flatMap { $0.items.map(\.box) }
        for region in CaptureReadingOrder.columnRegions(elements) {
            let grids = CaptureLayout.recoveringTables(region).compactMap { element -> CGRect? in
                if case .table = element.block { return element.box }; return nil
            }
            var fragments: [CaptureLayout.Element] = []
            for element in region {
                guard let index = element.paragraphIndex else { continue }
                for line in paragraphs[index].lines {
                    if paragraphs[index].isTitle || paragraphs[index].isCode
                        || (occupied + grids).contains(where: { CaptureDocument.covers(line.box, by: $0) })
                    {
                        rebuilt.append((index, line))
                    } else {
                        fragments.append(
                            .init(box: line.box, block: .paragraph(line.text), lineCount: 1, paragraphIndex: index))
                    }
                }
            }
            func glyph(_ element: CaptureLayout.Element) -> CGFloat {
                guard case .paragraph(let text) = element.block else { return 0 }
                return element.box.width / CGFloat(max(1, text.count))
            }
            func canMerge(_ a: CaptureLayout.Element, _ b: CaptureLayout.Element) -> Bool {
                guard let prev = a.paragraphIndex, let curr = b.paragraphIndex else { return true }
                if prev == curr { return true }
                let paraA = paragraphs[prev]
                let paraB = paragraphs[curr]
                if paraA.lines.count > 1 && paraB.lines.count > 1 && paraA.box.maxX < paraB.box.minX {
                    return false
                }
                let hA = a.box.height
                let hB = b.box.height
                guard hA > 0, hB > 0 else { return false }
                // Inline code is set smaller, in a box of its own: a word apart, it's still the same line.
                let glyph = max(glyph(a), glyph(b))
                let isWordApart = b.box.minX - a.box.maxX <= glyph * CaptureThresholds.inlineGapGlyphs
                // A bullet read on its own, away from the code its item starts with.
                if isWordApart, case .paragraph(let text) = a.block, text.count == 1, CaptureMarker(text + " x") != nil
                {
                    return true
                }
                guard
                    max(hA, hB) / min(hA, hB)
                        <= (isWordApart
                            ? CaptureThresholds.inlineHeightRatio : CaptureThresholds.distinctTextHeightRatio)
                else { return false }
                if b.box.minX - a.box.maxX <= glyph { return true }  // No two columns are this close.
                let lineHeight = max(hA, hB)
                // Positive same-line evidence: either one fragment sits inside the other paragraph's horizontal span
                // (a justified line split), or the horizontal gap is word-like and not entering a separate column stack.
                let insideA = b.box.minX < paraA.box.maxX && b.box.maxX <= paraA.box.maxX + lineHeight
                let insideB = a.box.maxX > paraB.box.minX && a.box.minX >= paraB.box.minX - lineHeight
                if insideA || insideB { return true }
                let gap = b.box.minX - a.box.maxX
                let paraGap = b.box.minX - paraA.box.maxX
                guard gap <= lineHeight * CaptureThresholds.fragmentMaxGapLines,
                    paraGap <= lineHeight * CaptureThresholds.fragmentMaxGapLines
                else { return false }
                let stackedAtB = region.contains { other in
                    guard let idx = other.paragraphIndex, idx != curr, idx != prev else { return false }
                    let box = paragraphs[idx].box
                    return abs(box.minX - paraB.box.minX) <= CaptureThresholds.coordinateTolerance
                        && (box.maxY <= paraB.box.minY || box.minY >= paraB.box.maxY)
                }
                return !stackedAtB
            }
            for row in CaptureLayout.visualRows(fragments) {
                var groups: [[CaptureLayout.Element]] = []
                for element in row.elements {
                    if let last = groups.last?.last, !canMerge(last, element) {
                        groups.append([element])
                    } else if groups.isEmpty {
                        groups.append([element])
                    } else {
                        groups[groups.count - 1].append(element)
                    }
                }
                for group in groups {
                    guard let first = group.first?.paragraphIndex else { continue }
                    let owners = group.compactMap(\.paragraphIndex)
                    for owner in owners { roots[root(owner)] = root(first) }
                    func textOf(_ element: CaptureLayout.Element) -> String? {
                        if case .paragraph(let text) = element.block { return text }; return nil
                    }
                    func wordsContained(_ shorter: String, in longer: String) -> Bool {
                        let a = shorter.split(whereSeparator: \.isWhitespace)
                        let b = longer.split(whereSeparator: \.isWhitespace)
                        guard !a.isEmpty, a.count <= b.count else { return false }
                        for start in 0...(b.count - a.count) where b[start..<(start + a.count)].elementsEqual(a) {
                            return true
                        }
                        return false
                    }
                    let pieces = group.enumerated().compactMap { index, element -> CaptureLayout.Element? in
                        guard let text = textOf(element) else { return nil }
                        let shadowed = group.enumerated().contains { otherIndex, other in
                            guard otherIndex != index, let otherText = textOf(other),
                                CaptureDocument.covers(element.box, by: other.box)
                            else { return false }
                            if element.block == other.block { return otherIndex < index }
                            return wordsContained(text, in: otherText)
                        }
                        return shadowed ? nil : element
                    }
                    let text = pieces.compactMap(textOf).joined(separator: " ")
                    let box = group.map(\.box).reduce(CGRect.null) { $0.union($1) }
                    rebuilt.append((first, .init(text: text, box: box)))
                }
            }
        }
        var input = source
        input.paragraphs = paragraphs.indices.filter { root($0) == $0 }.map { owner in
            let lines = rebuilt.filter { root($0.owner) == owner }.map(\.line).sorted { $0.box.midY > $1.box.midY }
            if lines == paragraphs[owner].lines { return paragraphs[owner] }
            return .init(
                lines: lines, box: lines.map(\.box).reduce(CGRect.null) { $0.union($1) },
                isTitle: paragraphs[owner].isTitle)
        }
        return input
    }
}
