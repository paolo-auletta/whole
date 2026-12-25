import CoreGraphics
import Foundation

/// Reconcile overlapping observations before removing any paragraph text. Vision's structural observations are
/// evidence, not permission to change tokens (a command's first hyphen is not necessarily a bullet).
enum CaptureReconciliation {
    static func prepare(_ source: CaptureDocumentInput) -> CaptureDocumentInput {
        let source = CaptureTables.prepare(source)
        var input = source
        let lines = source.paragraphs.flatMap(\.lines)
        let tableBoxes = source.tables.flatMap { table in
            let cells = table.cells.compactMap(\.box)
            return cells.isEmpty ? [table.box] : cells
        }
        let nonTableLines = lines.filter { line in
            !tableBoxes.contains { CaptureDocument.covers(line.box, by: $0) }
        }
        input.lists = source.lists.compactMap { list in
            let kept = list.items.compactMap { item -> CaptureDocumentInput.Item? in
                let covered = nonTableLines.filter { CaptureDocument.covers($0.box, by: item.box) }
                    .sorted { $0.box.midY > $1.box.midY }
                // Suppress native items whose region (or lead line when no non-table lines remain) is already
                // represented inside an accepted table cell, while preserving partial overlap for steps owning tables.
                if tableBoxes.contains(where: { CaptureDocument.covers(item.box, by: $0) }) { return nil }
                if covered.isEmpty, let lead = item.line,
                    tableBoxes.contains(where: { CaptureDocument.covers(lead.box, by: $0) })
                {
                    return nil
                }
                let overlapsTable = tableBoxes.contains {
                    let overlap = $0.intersection(item.box)
                    return !overlap.isNull && overlap.width > 0 && overlap.height > 0
                }
                guard let line = covered.first ?? item.line else { return item }
                let nearby = source.paragraphs.first { paragraph in
                    paragraph.lines.count == covered.count
                        && paragraph.lines.allSatisfy { line in covered.contains { sameLine($0, line) } }
                }
                let transcript =
                    overlapsTable
                    ? nil
                    : item.transcript ?? nearby.map(paragraphText)
                        ?? (covered.count > 1 ? CaptureDocument.join(covered.map(\.text)) : nil)
                guard validMarker(item.marker, text: item.text, line: line.text, transcript: transcript) else {
                    if covered.isEmpty && !lines.contains(where: { sameLine($0, line) }) {
                        input.paragraphs.append(
                            .init(lines: [line], box: item.box, transcript: transcript ?? line.text))
                    }
                    return nil
                }
                var item = item
                item.text = itemText(item, covered: covered, paragraphs: source.paragraphs)
                if overlapsTable, !covered.isEmpty {
                    item.box = covered.map(\.box).reduce(CGRect.null) { $0.union($1) }
                    item.transcript = nil
                }
                return item
            }
            return kept.isEmpty ? nil : .init(items: kept, box: listBounds(kept))
        }

        // A title observation can contain only the first line of a same-sized, wrapped heading, or a false title
        // duplicating the first line of a body/command paragraph. Only real headings may split a paragraph.
        let typography = CaptureTypography(lines: source.allTypographyLines)
        let titles = input.paragraphs.filter {
            $0.isTitle && CaptureDocument.headingSize($0, body: typography) != nil
        }
        let coveredFalseTitles = input.paragraphs.filter { title in
            title.isTitle && CaptureDocument.headingSize(title, body: typography) == nil
                && input.paragraphs.contains { paragraph in
                    !paragraph.isTitle
                        && title.lines.allSatisfy { a in paragraph.lines.contains { sameLine(a, $0) } }
                }
        }
        let promoted = input.paragraphs.filter { paragraph in
            guard !paragraph.isTitle,
                titles.contains(where: { title in
                    title.lines.contains { a in paragraph.lines.contains { sameLine(a, $0) } }
                })
            else { return false }
            let sizes = paragraph.lines.map { typography.ratios([$0]).combined }
            return (sizes.max() ?? 1) / (sizes.min() ?? 1) <= CaptureThresholds.headingLevelRatio
        }
        let titleLines = titles.flatMap(\.lines)
        input.paragraphs = input.paragraphs.compactMap { paragraph in
            if paragraph.isCode { return paragraph }
            if paragraph.isTitle {
                if coveredFalseTitles.contains(where: { $0.box == paragraph.box && $0.lines == paragraph.lines }) {
                    return nil
                }
                return promoted.contains { p in paragraph.lines.allSatisfy { a in p.lines.contains { sameLine(a, $0) } }
                }
                    ? nil : paragraph
            }
            if promoted.contains(where: { $0.box == paragraph.box }) {
                var heading = paragraph
                heading.isTitle = true
                return heading
            }
            let kept = paragraph.lines.filter { line in !titleLines.contains { sameLine($0, line) } }
            guard !kept.isEmpty else { return nil }
            return .init(
                lines: kept, box: kept.map(\.box).reduce(CGRect.null) { $0.union($1) },
                transcript: kept.count == paragraph.lines.count ? paragraph.transcript : nil)
        }
        return CaptureListOwnership.prepare(
            mergingContinuations(mergingParagraphs(CaptureParagraphAssembly.mergeFragments(input))))
    }

    private static func mergingParagraphs(_ source: CaptureDocumentInput) -> CaptureDocumentInput {
        var input = source
        var paragraphs = source.paragraphs
        var removed: Set<Int> = []
        for index in paragraphs.indices.sorted(by: { paragraphs[$0].box.maxY > paragraphs[$1].box.maxY }) {
            guard !removed.contains(index), !paragraphs[index].isTitle, !paragraphs[index].isCode else {
                continue
            }
            while let last = paragraphs[index].lines.last, !CapturedText.startsListItem(last.text),
                !last.text.trimmingCharacters(in: .whitespaces).hasSuffix("\\")
            {
                let glyph = last.box.width / CGFloat(max(1, last.text.count))
                let candidates = paragraphs.indices.filter {
                    $0 != index && !removed.contains($0) && !paragraphs[$0].isTitle && !paragraphs[$0].isCode
                        && paragraphs[$0].box.maxY <= last.box.minY
                        && abs(paragraphs[$0].box.minX - paragraphs[index].box.minX) <= glyph
                }
                guard let next = candidates.max(by: { paragraphs[$0].box.maxY < paragraphs[$1].box.maxY }),
                    let first = paragraphs[next].lines.first, !CapturedText.startsListItem(first.text)
                else { break }
                let lines = paragraphs[index].lines
                // Vision can report every wrapped line as its own paragraph. A single line has no pitch of its own.
                let pitch =
                    lines.count > 1
                    ? lines[lines.count - 2].box.midY - last.box.midY
                    : max(last.box.height, first.box.height) * CaptureThresholds.singleLinePitch
                let step = last.box.midY - first.box.midY
                func hasProsePunctuation(_ text: String) -> Bool {
                    text.range(of: #"(?:[!?。、，！？]|\.(?:\s|$)|,\s)"#, options: .regularExpression) != nil
                }
                let hasSentenceEvidence =
                    last.text.hasSuffix("-")
                    || hasProsePunctuation(paragraphs[next].lines.last?.text ?? "")
                    || lines.contains { hasProsePunctuation($0.text) }
                    || paragraphs[next].lines.contains { hasProsePunctuation($0.text) }
                // The lines above it, or every line of its column when it's alone, say how far a full line reaches.
                let column = paragraphs.filter {
                    !$0.isCode && abs($0.box.minX - paragraphs[index].box.minX) <= glyph
                }
                let previousRight = column.map(\.box.maxX).max() ?? last.box.maxX
                let wrappedAtBoundary =
                    last.text.hasSuffix("-")
                    || CapturedText.looksWrapped(
                        last, next: first, left: paragraphs[index].box.minX, right: previousRight)
                guard pitch > 0, step <= pitch * CaptureThresholds.paragraphMergePitchRatio,
                    last.box.minY - first.box.maxY <= pitch,
                    hasSentenceEvidence, wrappedAtBoundary
                else { break }
                // A capital or a number can open the next paragraph instead, and so can anything after a full stop.
                // There the lines have to be as close as the paragraph's own, with enough words to show the wrap.
                let continues =
                    !endsSentence(last.text)
                    && first.text.first.map({ $0.isLowercase || CaptureScript.isUnspaced($0) }) == true
                guard
                    continues
                        || (lines.count > 1
                            ? step <= pitch * CaptureThresholds.paragraphSamePitchRatio
                            : step <= pitch && !endsSentence(last.text))
                            && last.text.split(whereSeparator: \.isWhitespace).count >= 5
                else { break }
                guard isSameSize(lines, paragraphs[next].lines) else { break }
                let text = CapturedText.joiningLastLine(
                    paragraphText(paragraphs[index]), with: paragraphText(paragraphs[next]))
                paragraphs[index].joinedLineBreaks.insert(lines.count - 1)
                paragraphs[index].joinedLineBreaks.formUnion(paragraphs[next].joinedLineBreaks.map { $0 + lines.count })
                paragraphs[index].lines += paragraphs[next].lines
                paragraphs[index].box = paragraphs[index].box.union(paragraphs[next].box)
                paragraphs[index].transcript = text
                removed.insert(next)
            }
        }
        input.paragraphs = paragraphs.indices.filter { !removed.contains($0) }.map { paragraphs[$0] }
        return input
    }

    /// A slightly tilted line has a taller box, so lines whose letters are as wide are the same size too.
    private static func isSameSize(_ lines: [RecognizedPiece], _ others: [RecognizedPiece]) -> Bool {
        func ratio(_ value: (RecognizedPiece) -> CGFloat?) -> CGFloat {
            let sizes = [lines, others].map { lines -> CGFloat in
                let values = lines.compactMap(value).sorted()
                return values.isEmpty ? 0 : values[(values.count - 1) / 2]
            }
            return sizes.min().map { $0 > 0 ? (sizes.max() ?? 0) / $0 : .infinity } ?? .infinity
        }
        return ratio(\.box.height) <= CaptureThresholds.distinctTextHeightRatio
            || ratio(CaptureTypography.advance(of:)) <= CaptureThresholds.sameSizeAdvance
    }

    private static func endsSentence(_ text: String) -> Bool {
        text.last.map { ".?!。？！".contains($0) } ?? false
    }

    /// Vision can split a backslash-continued shell command into separate paragraphs. Rejoin them into one
    /// paragraph without inserting into `joinedLineBreaks`, so both text and Markdown preserve a single newline.
    private static func mergingContinuations(_ source: CaptureDocumentInput) -> CaptureDocumentInput {
        var input = source
        var paragraphs = source.paragraphs
        var removed: Set<Int> = []
        for index in paragraphs.indices.sorted(by: { paragraphs[$0].box.maxY > paragraphs[$1].box.maxY }) {
            guard !removed.contains(index), !paragraphs[index].isTitle, !paragraphs[index].isCode else { continue }
            while let last = paragraphs[index].lines.last,
                last.text.trimmingCharacters(in: .whitespaces).hasSuffix("\\")
            {
                let glyph = last.box.width / CGFloat(max(1, last.text.count))
                let candidates = paragraphs.indices.filter {
                    $0 != index && !removed.contains($0) && !paragraphs[$0].isTitle && !paragraphs[$0].isCode
                        && paragraphs[$0].box.maxY <= last.box.minY
                        && paragraphs[$0].box.minX >= paragraphs[index].box.minX - glyph
                        && paragraphs[$0].box.minX < paragraphs[index].box.maxX
                }
                guard let next = candidates.max(by: { paragraphs[$0].box.maxY < paragraphs[$1].box.maxY }),
                    let first = paragraphs[next].lines.first, !CapturedText.startsListItem(first.text)
                else { break }
                let height = max(last.box.height, first.box.height)
                guard
                    paragraphs[next].box.minX <= paragraphs[index].box.minX + height
                        * CaptureThresholds.contextInsetLines,
                    last.box.minY - first.box.maxY <= height * CaptureThresholds.paragraphGapRatio
                else { break }
                let lines = paragraphs[index].lines
                let a = lines.map(\.box.height).sorted()[(lines.count - 1) / 2]
                let nextHeights = paragraphs[next].lines.map(\.box.height).sorted()
                let b = nextHeights[(nextHeights.count - 1) / 2]
                guard max(a, b) / min(a, b) <= CaptureThresholds.distinctTextHeightRatio else { break }
                paragraphs[index].joinedLineBreaks.formUnion(paragraphs[next].joinedLineBreaks.map { $0 + lines.count })
                paragraphs[index].lines += paragraphs[next].lines
                paragraphs[index].box = paragraphs[index].box.union(paragraphs[next].box)
                paragraphs[index].transcript = nil
                removed.insert(next)
            }
        }
        input.paragraphs = paragraphs.indices.filter { !removed.contains($0) }.map { paragraphs[$0] }
        return input
    }

    /// Reflow each Vision paragraph from the item's own lines. The joined item transcript can hide command
    /// boundaries, and its segment count need not match the page's lines. Keep explicit paragraph boundaries,
    /// apart from a tight continuation of the marker's first line (the measured split-bullet OCR case).
    private static func itemText(
        _ item: CaptureDocumentInput.Item, covered: [RecognizedPiece],
        paragraphs: [CaptureDocumentInput.Paragraph]
    ) -> String {
        guard !covered.isEmpty else { return item.text }
        let groups = paragraphs.filter {
            !$0.isTitle && $0.lines.contains { a in covered.contains { sameLine(a, $0) } }
        }.sorted { $0.box.maxY > $1.box.maxY }
        var used: [RecognizedPiece] = []
        var result = ""
        let bounds = covered.map(\.box).reduce(CGRect.null) { $0.union($1) }
        for paragraph in groups {
            let lines = paragraph.lines.filter { a in
                covered.contains { sameLine(a, $0) } && !used.contains { sameLine(a, $0) }
            }
            guard let first = lines.first else { continue }
            var value = CapturedText.reflow(
                lines, transcript: lines.count == paragraph.lines.count ? paragraph.transcript : nil)
            if used.isEmpty {
                value = CaptureDocumentInput.strippingMarker(item.marker, from: value)
                result = value
            } else if let previous = used.last,
                used.count == 1, CapturedText.startsListItem(previous.text),
                ![".", "!", "?", ":"].contains(previous.text.last), first.text.first?.isLowercase == true,
                previous.box.minY - first.box.maxY <= max(previous.box.height, first.box.height),
                CapturedText.looksWrapped(previous, next: first, left: bounds.minX, right: bounds.maxX)
            {
                result = CapturedText.joiningLastLine(result, with: value)
            } else {
                result += "\n\n" + value
            }
            used += lines
        }
        return used.count == covered.count ? result : item.text
    }

    static func validMarker(_ marker: String, text: String, line: String, transcript: String? = nil) -> Bool {
        let marker = marker.trimmingCharacters(in: .whitespacesAndNewlines)
        let line = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !marker.isEmpty, line.hasPrefix(marker), line.dropFirst(marker.count).first?.isWhitespace == true
        else { return false }
        let joined = transcript ?? line
        guard joined.hasPrefix(marker), joined.dropFirst(marker.count).first?.isWhitespace == true else { return false }
        let recognized = joined.dropFirst(marker.count).split(whereSeparator: \.isWhitespace)
        let content = text.split(whereSeparator: \.isWhitespace)
        if transcript != nil { return !content.isEmpty && recognized.elementsEqual(content) }
        return !recognized.isEmpty && content.starts(with: recognized)
    }

    private static func paragraphText(_ paragraph: CaptureDocumentInput.Paragraph) -> String {
        paragraph.transcript
            ?? CaptureDocument.join(
                paragraph.lines.sorted { $0.box.maxY > $1.box.maxY }.map(\.text))
    }

    private static func sameLine(_ a: RecognizedPiece, _ b: RecognizedPiece) -> Bool {
        guard
            a.text.trimmingCharacters(in: .whitespacesAndNewlines)
                == b.text.trimmingCharacters(in: .whitespacesAndNewlines)
        else { return false }
        let shared = a.box.intersection(b.box)
        return !shared.isNull
            && shared.width * shared.height >= min(a.box.width * a.box.height, b.box.width * b.box.height)
                * CaptureThresholds.coveredArea
    }

    private static func listBounds(_ items: [CaptureDocumentInput.Item]) -> CGRect {
        items.map(\.box).reduce(CGRect.null) { $0.union($1) }
    }
}
