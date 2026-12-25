import CoreGraphics
import Foundation

/// Reads again the rows of a code block that its grid shows are wrong: ink with no text, usually a brace on its own,
/// and lines whose characters don't fill their width. They're laid out so Vision reads them, the short ones beside a word
/// of the same block it already read. QUICK-CAPTURE.md § Rows Vision leaves out.
struct CaptureCodeRepair {
    /// One request reads them all.
    let image: CGImage
    private let rows: [Row]
    private let block: CaptureCode.Block

    private struct Row {
        /// The ink, in the page's pixels from the top left.
        var ink: CGRect
        /// Where the row sits in the composed image, normalized from the bottom.
        var band: ClosedRange<CGFloat>
        /// The word before it, for a row too short to be read alone.
        var anchor: String?
    }

    init?(_ block: CaptureCode.Block, in page: CGImage) {
        guard let ink = Ink(page) else { return nil }
        let size = CGSize(width: page.width, height: page.height)
        let column = block.width * size.width
        let pitch = block.pitch * size.height
        guard column >= 3, pitch >= 6, pitch < size.height else { return nil }

        let far = CGFloat(CaptureThresholds.monospaceColumns)
        let doubtful = block.lines.filter {
            CaptureCode.misfit($0, width: block.width) >= CaptureThresholds.monospaceMisfit
        }
        // Rows between two read ones, then above the first and below the last while there's ink.
        let middles = block.rows.map { (1 - $0.box.midY) * size.height }
        var found: [CGRect] = []
        func look(at middle: CGFloat) -> Bool {
            let band = CGRect(
                x: block.box.minX * size.width - column / 2, y: middle - pitch * 0.45,
                width: block.box.width * size.width + column, height: pitch * 0.9)
            // A closing brace can sit left of every line that was read.
            let outdent = CGRect(x: band.minX - column * far, y: band.minY, width: column * far, height: band.height)
            let brace = ink.bounds(in: outdent).flatMap { $0.width <= column * 2 && $0.minX > outdent.minX ? $0 : nil }
            // A row cut by the selection's edge isn't a row.
            guard let box = ink.bounds(in: band, reach: column * far) ?? brace, box.minY > 0, box.maxY < size.height
            else { return false }
            found.append(box)
            return true
        }
        for line in doubtful { _ = look(at: (1 - line.box.midY) * size.height) }
        for (above, below) in zip(middles, middles.dropFirst()) {
            let steps = Int(((below - above) / pitch).rounded())
            guard steps > 1, steps <= 5 else { continue }
            for step in 1..<steps { _ = look(at: above + (below - above) * CGFloat(step) / CGFloat(steps)) }
        }
        for direction in [CGFloat(-1), 1] {
            let start = direction < 0 ? middles.first! : middles.last!
            for step in 1...3 where !look(at: start + direction * pitch * CGFloat(step)) { break }
        }
        found = Array(found.filter { $0.width >= 1 && $0.height >= 3 }.prefix(24))
        guard !found.isEmpty else { return nil }

        // A plain word of the block, in the same font and size.
        let anchor = block.lines.lazy.filter { !doubtful.contains($0) }.flatMap { line in line.words.map { (line, $0) }
        }
        .compactMap { line, word -> (text: String, box: CGRect)? in
            // Leave out what surrounds it, such as the quotes of a JSON key.
            guard let start = word.text.firstIndex(where: \.isLetter) else { return nil }
            let letters = word.text[start...].prefix { $0.isASCII && $0.isLetter }
            guard (4...10).contains(letters.count) else { return nil }
            let before = CGFloat(word.text.distance(from: word.text.startIndex, to: start))
            return (
                String(letters),
                CGRect(
                    x: word.minX * size.width + before * column - 1,
                    y: (1 - line.box.midY) * size.height - pitch * 0.45,
                    width: CGFloat(letters.count) * column + 2, height: pitch * 0.9)
            )
        }.first
        let height = (pitch * 1.6).rounded(.up)
        let margin = (pitch * 2).rounded(.up)
        let lead = (anchor?.box.width ?? 0) + column * 2
        let width = (lead + (found.map(\.width).max() ?? 0) + margin * 2).rounded(.up)
        let total = height * CGFloat(found.count) + margin * 2
        guard
            let context = CGContext(
                data: nil, width: Int(width), height: Int(total), bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.setFillColor(gray: CGFloat(ink.background) / 255, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: total))
        func paste(_ box: CGRect, x: CGFloat, middle: CGFloat, center: CGFloat) {
            let box = box.integral
            guard let crop = page.cropping(to: box) else { return }
            // Keep the baseline: `center` is the source row's middle.
            context.draw(
                crop,
                in: CGRect(
                    x: x, y: middle - (box.maxY - center), width: CGFloat(crop.width), height: CGFloat(crop.height)))
        }
        var rows: [Row] = []
        for (index, box) in found.enumerated() {
            let middle = total - margin - height * (CGFloat(index) + 0.5)
            let short = box.width < column * CGFloat(CaptureThresholds.monospaceColumns)
            if short {
                guard let anchor else { continue }
                paste(anchor.box, x: margin, middle: middle, center: anchor.box.midY)
            }
            // Its own row's middle, not the ink's, so a comma stays low.
            let nearest = middles.min { abs($0 - box.midY) < abs($1 - box.midY) } ?? box.midY
            let center = nearest + ((box.midY - nearest) / pitch).rounded() * pitch
            paste(box.insetBy(dx: -1, dy: -1), x: short ? margin + lead : margin, middle: middle, center: center)
            rows.append(
                .init(
                    ink: box, band: (middle - height / 2) / total...(middle + height / 2) / total,
                    anchor: short ? anchor?.text : nil))
        }
        guard !rows.isEmpty, let composed = context.makeImage() else { return nil }
        image = composed
        self.rows = rows
        self.block = block
        pageSize = size
    }

    private let pageSize: CGSize

    /// `paragraphs` with the rows Vision read this time.
    func apply(_ pieces: [RecognizedPiece], to paragraphs: [CaptureDocumentInput.Paragraph])
        -> [CaptureDocumentInput.Paragraph]
    {
        // A piece of a line that was read whole adds nothing.
        let read = lines(pieces).filter { new in
            !paragraphs.contains { paragraph in
                paragraph.lines.contains {
                    CaptureDocument.covers(new.box, by: $0.box) && !CaptureDocument.covers($0.box, by: new.box)
                }
            }
        }
        return paragraphs.compactMap { paragraph in
            var paragraph = paragraph
            let count = paragraph.lines.count
            paragraph.lines.removeAll { old in read.contains { CaptureDocument.covers(old.box, by: $0.box) } }
            if paragraph.lines.count == count { return paragraph }
            paragraph.transcript = nil
            paragraph.box = paragraph.lines.map(\.box).reduce(CGRect.null) { $0.union($1) }
            return paragraph.lines.isEmpty ? nil : paragraph
        } + read.map { .init(lines: [$0], box: $0.box) }
    }

    /// The rows Vision read this time, placed on the page. A reading counts only when the word before it came back
    /// unchanged and its characters fill the ink they stand for, so nothing is guessed.
    func lines(_ pieces: [RecognizedPiece]) -> [RecognizedPiece] {
        rows.compactMap { row in
            let read = pieces.filter { row.band.contains($0.box.midY) }.sorted { $0.box.minX < $1.box.minX }
            var text = read.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            if let anchor = row.anchor {
                // A quote before the word can show at its edge.
                guard let range = text.range(of: anchor),
                    text.distance(from: text.startIndex, to: range.lowerBound) <= 1
                else { return nil }
                text = text[range.upperBound...].filter { !$0.isWhitespace }
            }
            // On its own, a letter is more likely a misread brace.
            guard !text.isEmpty, text.count > 2 || !text.contains(where: { $0.isLetter || $0.isNumber }) else {
                return nil
            }
            let columns = row.ink.width / (block.width * pageSize.width)
            if CGFloat(text.count) > columns + 1 { text = text.replacingOccurrences(of: "''", with: "\"") }
            let count = CGFloat(CaptureScript.columns(text))
            let drift = row.anchor == nil ? count * CaptureThresholds.monospaceSpread : 0
            guard (count - CaptureThresholds.monospaceMisfit - drift...count + 0.1 + drift).contains(columns)
            else { return nil }
            // The ink starts after the character's own margin, so round down to its column.
            let left = block.left * pageSize.width
            let width = block.width * pageSize.width
            let column = ((row.ink.midX - left) / width - count / 2).rounded()
            let x = left + column * width
            var piece = RecognizedPiece(
                text: text,
                box: CGRect(
                    x: x / pageSize.width, y: 1 - row.ink.maxY / pageSize.height, width: count * width / pageSize.width,
                    height: row.ink.height / pageSize.height))
            if row.anchor == nil, let first = read.first?.words.first {
                let scale = CGFloat(image.width) / pageSize.width
                piece.words = read.flatMap(\.words).map {
                    .init(text: $0.text, minX: piece.box.minX + ($0.minX - first.minX) * scale)
                }
            }
            return CaptureCode.fittingQuotes(piece, width: block.width)
        }
    }

    /// The page in gray, to tell ink from background.
    private struct Ink {
        let pixels: [UInt8]
        let width: Int
        let height: Int
        let background: UInt8

        init?(_ image: CGImage) {
            let width = image.width
            let height = image.height
            guard width > 0, height > 0, width <= 32_000_000 / height else { return nil }
            var pixels = [UInt8](repeating: 0, count: width * height)
            let drawn = pixels.withUnsafeMutableBytes { bytes in
                guard
                    let context = CGContext(
                        data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
                else { return false }
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            guard drawn else { return nil }
            var counts = [Int](repeating: 0, count: 256)
            for index in stride(from: 0, to: pixels.count, by: 7) { counts[Int(pixels[index])] += 1 }
            background = UInt8(counts.indices.max { counts[$0] < counts[$1] } ?? 255)
            self.pixels = pixels
            self.width = width
            self.height = height
        }

        /// The ink in `rect`, followed to the right until `reach` empty pixels: a line can be longer than the block.
        func bounds(in rect: CGRect, reach: CGFloat) -> CGRect? {
            guard var box = bounds(in: rect) else { return nil }
            while box.maxX + reach > rect.maxX,
                let more = bounds(in: CGRect(x: box.maxX, y: rect.minY, width: reach, height: rect.height))
            {
                box = box.union(more)
            }
            return box
        }

        func bounds(in rect: CGRect) -> CGRect? {
            let area = rect.integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
            guard !area.isNull, area.width > 0, area.height > 0 else { return nil }
            var low = (x: Int.max, y: Int.max)
            var high = (x: -1, y: -1)
            for y in Int(area.minY)..<Int(area.maxY) {
                for x in Int(area.minX)..<Int(area.maxX)
                where abs(Int(pixels[y * width + x]) - Int(background)) > 48 {
                    low = (min(low.x, x), min(low.y, y))
                    high = (max(high.x, x), max(high.y, y))
                }
            }
            guard high.x >= 0 else { return nil }
            return CGRect(x: low.x, y: low.y, width: high.x - low.x + 1, height: high.y - low.y + 1)
        }
    }
}
