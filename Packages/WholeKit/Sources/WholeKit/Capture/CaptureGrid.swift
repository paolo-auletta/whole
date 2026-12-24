import CoreGraphics
import Foundation

/// Retry a damaged, dense grid by changing only the space between the original glyphs.
/// Coordinates in rows are pixel offsets from the top left of the temporary image.
struct CaptureGrid {
    let rows: [[CGRect]]
    let inkRuns: [[Int]]
    let compact: Bool
    let image: CGImage

    private struct RGB {
        let r: Int
        let g: Int
        let b: Int

        var luma: Int { (r * 77 + g * 150 + b * 29) >> 8 }

        func contrasts(with other: RGB, threshold: Int = 72) -> Bool {
            max(abs(r - other.r), abs(g - other.g), abs(b - other.b)) >= threshold
        }
    }

    init?(_ source: CGImage, cells: [[CGRect]]) {
        guard cells.joined().allSatisfy({ !$0.isEmpty && CGRect(x: 0, y: 0, width: 1, height: 1).contains($0) }),
            let first = cells.first, (3...32).contains(first.count), (2...32).contains(cells.count),
            cells.allSatisfy({ $0.count == first.count })
        else { return nil }
        let columnCount = first.count
        let bounds = cells.flatMap { $0 }.reduce(CGRect.null) { $0.union($1) }
        let w = CGFloat(source.width), h = CGFloat(source.height)
        let unit = bounds.height * h / CGFloat(cells.count)
        let rect = CGRect(
            x: bounds.minX * w, y: (1 - bounds.maxY) * h, width: bounds.width * w, height: bounds.height * h
        )
        .insetBy(dx: -unit * 0.4, dy: -unit * 0.4).integral.intersection(CGRect(x: 0, y: 0, width: w, height: h))
        guard !rect.isEmpty, unit >= 12, rect.width <= 3200, rect.height <= 1800, let crop = source.cropping(to: rect),
            let rgba = CGContext(
                data: nil, width: crop.width, height: crop.height, bitsPerComponent: 8, bytesPerRow: crop.width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
            let data = rgba.data?.assumingMemoryBound(to: UInt8.self)
        else { return nil }
        let width = crop.width, height = crop.height
        rgba.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
        defer { withExtendedLifetime(rgba) {} }

        func pixel(_ x: Int, _ y: Int) -> RGB {
            let offset = (y * width + x) * 4
            return RGB(r: Int(data[offset]), g: Int(data[offset + 1]), b: Int(data[offset + 2]))
        }
        func sampledBackground(xRange: Range<Int>, yRange: Range<Int>) -> RGB {
            let xs = max(0, xRange.lowerBound)..<min(width, xRange.upperBound)
            let ys = max(0, yRange.lowerBound)..<min(height, yRange.upperBound)
            guard !xs.isEmpty, !ys.isEmpty else { return RGB(r: 255, g: 255, b: 255) }
            let xStep = max(1, xs.count / 16)
            let yStep = max(1, ys.count / 16)
            var samples: [RGB] = []
            samples.reserveCapacity(256)
            var y = ys.lowerBound
            while y < ys.upperBound {
                var x = xs.lowerBound
                while x < xs.upperBound {
                    samples.append(pixel(x, y))
                    x += xStep
                }
                y += yStep
            }
            samples.sort { $0.luma < $1.luma }
            return samples[samples.count / 2]
        }

        let pageBackground = sampledBackground(xRange: 0..<width, yRange: 0..<height)

        // Anchor each row's search window to its proposed vertical range so nearby captions
        // or tightly spaced neighbors cannot hijack or shift a row band.
        let proposedRows: [(minY: CGFloat, maxY: CGFloat)] = cells.map { row in
            let rowBounds = row.reduce(CGRect.null) { $0.union($1) }
            return (minY: (1 - rowBounds.maxY) * h - rect.minY, maxY: (1 - rowBounds.minY) * h - rect.minY)
        }
        for r in 1..<proposedRows.count {
            let previousMid = (proposedRows[r - 1].minY + proposedRows[r - 1].maxY) * 0.5
            let currentMid = (proposedRows[r].minY + proposedRows[r].maxY) * 0.5
            guard currentMid > previousMid else { return nil }
        }
        let rowSplitsY: [Int] = (0..<(proposedRows.count - 1)).map { r in
            let midA = (proposedRows[r].minY + proposedRows[r].maxY) * 0.5
            let midB = (proposedRows[r + 1].minY + proposedRows[r + 1].maxY) * 0.5
            let raw = (proposedRows[r].maxY + proposedRows[r + 1].minY) * 0.5
            return min(max(Int(round(min(max(raw, midA), midB))), 0), height)
        }
        let rowWindows: [Range<Int>] = proposedRows.indices.map { r in
            let start = r == 0 ? max(0, Int(floor(proposedRows[0].minY - unit * 0.2))) : rowSplitsY[r - 1]
            let end =
                r == proposedRows.count - 1
                ? min(height, Int(ceil(proposedRows[r].maxY + unit * 0.2)))
                : rowSplitsY[r]
            return start..<end
        }
        guard rowWindows.allSatisfy({ !$0.isEmpty }) else { return nil }

        // Sample each cell's local background so colored headers and tinted cells retain contrast.
        let cellBackground: [[RGB]] = cells.enumerated().map { r, row in
            let yStart = max(0, Int(floor(proposedRows[r].minY)))
            let yEnd = min(height, Int(ceil(proposedRows[r].maxY)))
            return row.map { cell in
                let xStart = max(0, Int(floor(cell.minX * w - rect.minX)))
                let xEnd = min(width, Int(ceil(cell.maxX * w - rect.minX)))
                return sampledBackground(xRange: xStart..<xEnd, yRange: yStart..<yEnd)
            }
        }

        // Constrain gutter searches by both row height and neighboring column widths.
        let boundaryCenters: [Int] = (1..<columnCount).map { c in
            let xs = cells.map { $0[c].minX }.sorted()
            return Int(round(xs[xs.count / 2] * w - rect.minX))
        }
        let boundaryLeftRadii: [Int] = (1..<columnCount).map { c in
            let widths = cells.map { $0[c - 1].width }.sorted()
            let leftWidth = widths[widths.count / 2] * w
            return min(Int(unit * 0.55), max(1, Int(leftWidth * 0.45)))
        }
        let boundaryRightRadii: [Int] = (1..<columnCount).map { c in
            let widths = cells.map { $0[c].width }.sorted()
            let rightWidth = widths[widths.count / 2] * w
            return min(Int(unit * 0.55), max(1, Int(rightWidth * 0.45)))
        }

        let darkPage = pageBackground.luma < 128
        func isContrastingBackground(_ bg: RGB) -> Bool {
            bg.contrasts(with: pageBackground) && (darkPage ? bg.luma >= 128 : bg.luma <= 150)
        }
        let hasContrastingCell = cellBackground.joined().contains(where: isContrastingBackground)

        // When adjacent cells (or an outer cell and the page margin) have contrasting backgrounds,
        // snap the per-row background seam within the constrained window so cell fill edges are not ink.
        func refineSeam(
            around center: Int, leftRadius: Int, rightRadius: Int,
            yRange: Range<Int>, leftBg: RGB, rightBg: RGB
        ) -> Int {
            let low = max(0, center - leftRadius)
            let high = min(width, center + rightRadius)
            guard low < high, !yRange.isEmpty else { return min(max(center, 0), width) }
            let yStep = max(1, yRange.count / 12)
            var leftPrefix = Array(repeating: 0, count: high - low + 1)
            var rightPrefix = Array(repeating: 0, count: high - low + 1)
            for offset in 0..<(high - low) {
                let x = low + offset
                var leftMatches = 0
                var rightMatches = 0
                var y = yRange.lowerBound
                while y < yRange.upperBound {
                    let color = pixel(x, y)
                    if !color.contrasts(with: leftBg) { leftMatches += 1 }
                    if !color.contrasts(with: rightBg) { rightMatches += 1 }
                    y += yStep
                }
                leftPrefix[offset + 1] = leftPrefix[offset] + leftMatches
                rightPrefix[offset + 1] = rightPrefix[offset] + rightMatches
            }
            let totalRight = rightPrefix[high - low]
            var bestSeam = min(max(center, low), high)
            var bestScore = -1
            for offset in 0...(high - low) {
                let seam = low + offset
                let score = leftPrefix[offset] + (totalRight - rightPrefix[offset])
                if score > bestScore || (score == bestScore && abs(seam - center) < abs(bestSeam - center)) {
                    bestScore = score
                    bestSeam = seam
                }
            }
            return bestSeam
        }

        let rowSeamX: [[Int]] =
            hasContrastingCell
            ? cells.enumerated().map { r, row in
                let yStart = max(0, Int(floor(proposedRows[r].minY)))
                let yEnd = min(height, Int(ceil(proposedRows[r].maxY)))
                let yRange = yStart..<yEnd
                var seams = Array(repeating: 0, count: columnCount + 1)
                let rawLeft = min(max(Int(round(row[0].minX * w - rect.minX)), 0), width)
                let firstRadius = min(Int(unit * 0.4), max(1, Int(row[0].width * w * 0.45)))
                seams[0] =
                    cellBackground[r][0].contrasts(with: pageBackground)
                    ? refineSeam(
                        around: rawLeft, leftRadius: firstRadius, rightRadius: firstRadius,
                        yRange: yRange, leftBg: pageBackground, rightBg: cellBackground[r][0])
                    : rawLeft
                for c in 1..<columnCount {
                    let rawCenter = min(max(Int(round(row[c].minX * w - rect.minX)), seams[c - 1]), width)
                    if cellBackground[r][c - 1].contrasts(with: cellBackground[r][c]) {
                        let refined = refineSeam(
                            around: rawCenter, leftRadius: boundaryLeftRadii[c - 1],
                            rightRadius: boundaryRightRadii[c - 1], yRange: yRange,
                            leftBg: cellBackground[r][c - 1], rightBg: cellBackground[r][c])
                        seams[c] = max(seams[c - 1], refined)
                    } else {
                        seams[c] = rawCenter
                    }
                }
                let rawRight = min(
                    max(Int(round(row[columnCount - 1].maxX * w - rect.minX)), seams[columnCount - 1]), width)
                let lastRadius = min(Int(unit * 0.4), max(1, Int(row[columnCount - 1].width * w * 0.45)))
                seams[columnCount] =
                    cellBackground[r][columnCount - 1].contrasts(with: pageBackground)
                    ? max(
                        seams[columnCount - 1],
                        refineSeam(
                            around: rawRight, leftRadius: lastRadius, rightRadius: lastRadius,
                            yRange: yRange, leftBg: cellBackground[r][columnCount - 1], rightBg: pageBackground))
                    : rawRight
                return seams
            } : []

        let grayContextForInk: CGContext?
        let grayData: UnsafeMutablePointer<UInt8>?
        if !hasContrastingCell,
            let gray = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0),
            let ptr = gray.data?.assumingMemoryBound(to: UInt8.self)
        {
            gray.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
            grayContextForInk = gray
            grayData = ptr
        } else {
            grayContextForInk = nil
            grayData = nil
        }
        defer { withExtendedLifetime(grayContextForInk) {} }

        func rowInk(row r: Int, x: Int, y: Int) -> Bool {
            if let grayData {
                let v = grayData[y * width + x]
                return darkPage ? v > 140 : v < 140
            }
            let color = pixel(x, y)
            let seams = rowSeamX[r]
            if x < seams[0] {
                return color.contrasts(with: pageBackground, threshold: 100)
                    && color.contrasts(with: cellBackground[r][0], threshold: 100)
            }
            if x >= seams[columnCount] {
                return color.contrasts(with: pageBackground, threshold: 100)
                    && color.contrasts(with: cellBackground[r][columnCount - 1], threshold: 100)
            }
            var column = columnCount - 1
            for c in 0..<columnCount where x < seams[c + 1] {
                column = c
                break
            }
            return color.contrasts(with: cellBackground[r][column], threshold: 100)
        }

        // Continuous horizontal rules do not count as text. Every proposed row needs
        // one band of ink anchored to its proposed vertical range and a clear vertical gutter.
        func collectBands(in yRange: Range<Int>, row r: Int) -> [Range<Int>] {
            var collected: [Range<Int>] = []
            for y in yRange {
                let count = (0..<width).reduce(0) { $0 + (rowInk(row: r, x: $1, y: y) ? 1 : 0) }
                guard count > 1, count < width * 3 / 4 else { continue }
                if let last = collected.last, y - last.upperBound < Int(unit * 0.16) {
                    collected[collected.count - 1] = last.lowerBound..<(y + 1)
                } else {
                    collected.append(y..<(y + 1))
                }
            }
            return collected.filter { $0.count >= Int(unit * 0.23) }
        }
        func bandMatchesProposedRow(_ band: Range<Int>, row r: Int) -> Bool {
            let midY = CGFloat(band.lowerBound + band.upperBound) * 0.5
            return midY >= proposedRows[r].minY - unit * 0.25
                && midY <= proposedRows[r].maxY + unit * 0.25
        }
        var bands: [Range<Int>] = []
        if !hasContrastingCell {
            let allBands = collectBands(in: 0..<height, row: 0)
            if allBands.count == cells.count,
                allBands.enumerated().allSatisfy({ r, band in bandMatchesProposedRow(band, row: r) })
            {
                bands = allBands
            }
        }
        if bands.isEmpty {
            for r in cells.indices {
                let rowBands = collectBands(in: rowWindows[r], row: r).filter { band in
                    bandMatchesProposedRow(band, row: r)
                }
                guard rowBands.count == 1 else { return nil }
                bands.append(rowBands[0])
            }
        }

        var cuts = [0]
        for c in 1..<columnCount {
            let center = boundaryCenters[c - 1]
            let low = max((cuts.last ?? 0) + 1, center - boundaryLeftRadii[c - 1])
            let high = min(width - 1, center + boundaryRightRadii[c - 1])
            guard center >= 0, center < width, low <= high else { return nil }
            let blankColumns = (low...high).filter { x in
                bands.enumerated().allSatisfy { r, band in
                    band.allSatisfy { !rowInk(row: r, x: x, y: $0) }
                }
            }
            guard let cut = blankColumns.min(by: { abs($0 - center) < abs($1 - center) }),
                cut > (cuts.last ?? 0)
            else { return nil }
            cuts.append(cut)
        }
        cuts.append(width)

        var boxes: [[CGRect]] = []
        var runs: [[Int]] = []
        for (r, band) in bands.enumerated() {
            var row: [CGRect] = []
            var counts: [Int] = []
            for (a, b) in zip(cuts, cuts.dropFirst()) {
                let xs = (a..<b).filter { x in band.contains { rowInk(row: r, x: x, y: $0) } }
                guard let left = xs.first, let right = xs.last else { return nil }
                counts.append(1 + zip(xs, xs.dropFirst()).filter { $1 - $0 > 1 }.count)
                row.append(CGRect(x: left, y: band.lowerBound, width: right - left + 1, height: band.count))
            }
            boxes.append(row)
            runs.append(counts)
        }

        let size = CGFloat(bands.map(\.count).sorted()[bands.count / 2])
        // Vision often drops isolated digits. Group tiny header glyphs for one read
        // and split only when the observed character count matches the occupied cells.
        // Width alone admits narrow multi-glyph cells such as "11"; require one ink run too.
        compact = zip(boxes[0], runs[0]).dropFirst().allSatisfy { $0.width <= size && $1 == 1 }
        let gap = ceil(size * 2.5)
        let compactGap = ceil(size * 0.24)
        var output: [[CGRect]] = []
        var y = gap
        for (i, row) in boxes.enumerated() {
            var x = gap
            var targets: [CGRect] = []
            for (j, box) in row.enumerated() {
                targets.append(CGRect(origin: CGPoint(x: x, y: y), size: box.size))
                x += box.width + (compact && i == 0 && j > 0 ? compactGap : (j == 0 ? 2 * gap : gap))
            }
            output.append(targets)
            y += row[0].height + gap
        }
        let outW = Int((output.compactMap { $0.last?.maxX }.max() ?? 0) + gap), outH = Int(y)
        guard outW <= 4096, outH <= 2400 else { return nil }
        let context: CGContext
        if hasContrastingCell {
            guard
                let rgbContext = CGContext(
                    data: nil, width: outW, height: outH, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return nil }
            func fill(_ color: RGB, in rect: CGRect) {
                rgbContext.setFillColor(
                    red: CGFloat(color.r) / 255, green: CGFloat(color.g) / 255, blue: CGFloat(color.b) / 255, alpha: 1)
                rgbContext.fill(rect)
            }
            fill(pageBackground, in: CGRect(x: 0, y: 0, width: outW, height: outH))
            let backdropPad = ceil(size * 0.3)
            let compactPadX = min(backdropPad, floor(compactGap * 0.5))
            for (r, row) in output.enumerated() {
                var drewSharedCompactBackdrop = false
                if compact && r == 0, isContrastingBackground(cellBackground[0][1]),
                    cellBackground[0].dropFirst().allSatisfy({ !$0.contrasts(with: cellBackground[0][1]) })
                {
                    let span = row.dropFirst().reduce(CGRect.null) { $0.union($1) }
                    let backdrop = CGRect(
                        x: span.minX - backdropPad, y: y - span.maxY - backdropPad,
                        width: span.width + 2 * backdropPad, height: span.height + 2 * backdropPad)
                    fill(cellBackground[0][1], in: backdrop)
                    drewSharedCompactBackdrop = true
                }
                for (c, target) in row.enumerated() {
                    if drewSharedCompactBackdrop && c > 0 { continue }
                    let bg = cellBackground[r][c]
                    guard isContrastingBackground(bg) else { continue }
                    let padX = compact && r == 0 && c > 0 ? compactPadX : backdropPad
                    let backdrop = CGRect(
                        x: target.minX - padX, y: y - target.maxY - backdropPad,
                        width: target.width + 2 * padX, height: target.height + 2 * backdropPad)
                    fill(bg, in: backdrop)
                }
            }
            context = rgbContext
        } else {
            guard
                let grayContext = CGContext(
                    data: nil, width: outW, height: outH, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
            else { return nil }
            grayContext.setFillColor(gray: pageBackground.luma < 128 ? 0 : 1, alpha: 1)
            grayContext.fill(CGRect(x: 0, y: 0, width: outW, height: outH))
            context = grayContext
        }
        for (box, target) in zip(boxes.joined(), output.joined()) {
            guard let clip = crop.cropping(to: box) else { return nil }
            context.draw(
                clip, in: CGRect(x: target.minX, y: y - target.maxY, width: target.width, height: target.height))
        }
        guard let rendered = context.makeImage() else { return nil }
        inkRuns = runs
        image = rendered
        rows = output
    }
}

extension CaptureGrid {
    static func needsRetry(_ table: CaptureDocumentInput.Table, cells: [[CGRect]]) -> Bool {
        guard let columns = cells.first?.count, (3...32).contains(columns),
            cells.count >= 2, cells.allSatisfy({ $0.count == columns }),
            table.cells.count == cells.count * columns,
            table.cells.enumerated().allSatisfy({ i, cell in
                cell.rows == (i / columns)...(i / columns) && cell.columns == (i % columns)...(i % columns)
            })
        else { return false }

        if table.cells.contains(where: { cell in
            guard let box = cell.box else { return false }
            let row = cells[cell.rows.lowerBound]
            return row.filter { box.contains(CGPoint(x: $0.midX, y: $0.midY)) }.count > 1
        }) {
            return true
        }

        let gridText: [[String]] = cells.indices.map { r in
            let start = r * columns
            return table.cells[start..<(start + columns)].map(\.text)
        }
        let bodyRows = 1..<cells.count
        let hasMultipleBodyRows = bodyRows.count >= 2
        let consistentPercentColumns =
            hasMultipleBodyRows
            && (1..<columns).allSatisfy { c in
                let columnCells = bodyRows.map { gridText[$0][c] }
                guard !columnCells.contains(where: \.isEmpty) else { return false }
                let percents = columnCells.filter { isNumber($0) && $0.hasSuffix("%") }.count
                return percents == 0 || percents == columnCells.count
            }
        let consistentUnitColumn: [Bool] = (0..<columns).map { c in
            guard c > 0, hasMultipleBodyRows else { return false }
            return bodyRows.allSatisfy { isUnitNumber(gridText[$0][c]) }
        }

        // The document recognizer can omit a short header or corrupt one value
        // without ever returning a box that crosses a column boundary.
        for r in cells.indices {
            let row = gridText[r]
            let values = row.dropFirst()
            let numbers = values.filter(isNumber)
            if !numbers.isEmpty {
                if row[0].isEmpty || values.contains("") { return true }
                for c in 1..<columns {
                    let value = row[c]
                    guard !value.isEmpty, !isNumber(value), value.contains(where: \.isNumber) else { continue }
                    if r == 0 && isHeaderCode(value) { continue }
                    if isClearUnitNumber(value) || (r >= 1 && consistentUnitColumn[c]) { continue }
                    return true
                }
            }
            if r == 0 {
                let singleDigits = values.filter(isSingleDigit)
                let nonSingleDigits = values.filter { !isSingleDigit($0) }
                if singleDigits.count >= 2, nonSingleDigits.count == 1,
                    isCyrillicDigitLookalike(nonSingleDigits[0])
                {
                    return true
                }
            }
            if hasExtraDecimalPercentDigit(Array(values)) { return true }
            let percents = numbers.filter { $0.hasSuffix("%") }
            let plains = numbers.filter { !$0.hasSuffix("%") }
            if !percents.isEmpty && !plains.isEmpty {
                if consistentPercentColumns { continue }
                if !hasMultipleBodyRows && percents.count < 2 { continue }
                return true
            }
        }
        if bodyRows.count >= 3 {
            for c in 1..<columns {
                if hasExtraDecimalPercentDigit(bodyRows.map { gridText[$0][c] }) { return true }
            }
        }
        return false
    }

    /// Vision's rectangular grid can begin inside a row label. Include observed
    /// text at the two outside edges without moving any interior column boundary.
    static func includingEdges(_ cells: [[CGRect]], of table: CaptureDocumentInput.Table) -> [[CGRect]] {
        var result = cells
        for cell in table.cells {
            guard let box = cell.box, !box.isNull, !box.isEmpty,
                cell.rows.count == 1, cell.columns.count == 1
            else { continue }
            let r = cell.rows.lowerBound, c = cell.columns.lowerBound
            guard cells.indices.contains(r), cells[r].indices.contains(c) else { continue }
            let region = cells[r][c]
            guard !region.isNull, !region.isEmpty, box.intersects(region) else { continue }
            if c == 0 || c == cells[r].count - 1 {
                let left = c == 0 ? min(region.minX, max(0, box.minX)) : region.minX
                let right = c == cells[r].count - 1 ? max(region.maxX, min(1, box.maxX)) : region.maxX
                guard (left < region.minX || right > region.maxX), right > left else { continue }
                result[r][c] = CGRect(x: left, y: region.minY, width: right - left, height: region.height)
            }
        }
        return result
    }

    struct ReadResult: Equatable {
        let rows: [[String]]
        /// 1-based column indices in row 0 read via compact grouped OCR (one glyph per occupied cell).
        let compactHeaderColumns: Set<Int>
    }

    private struct ParsedNumber: Equatable {
        enum Format: Equatable {
            case integerPlain
            case decimalPlain(separator: Character, fractionalDigits: Int)
            case integerPercent
            case decimalPercent(separator: Character, fractionalDigits: Int)
        }

        struct Shape: Equatable {
            let format: Format
            let hasSign: Bool
            let integerDigits: Int
        }

        let sign: String
        let integer: String
        let separator: Character?
        let fractional: String
        let isPercent: Bool

        var format: Format {
            if let separator {
                return isPercent
                    ? .decimalPercent(separator: separator, fractionalDigits: fractional.count)
                    : .decimalPlain(separator: separator, fractionalDigits: fractional.count)
            }
            return isPercent ? .integerPercent : .integerPlain
        }

        var shape: Shape {
            Shape(format: format, hasSign: !sign.isEmpty, integerDigits: integer.count)
        }

        init?(_ value: String) {
            guard !value.isEmpty else { return nil }
            var body = Substring(value)
            if body.last == "%" {
                isPercent = true
                body = body.dropLast()
            } else {
                isPercent = false
            }
            if let first = body.first, "+−-".contains(first) {
                sign = String(first)
                body = body.dropFirst()
            } else {
                sign = ""
            }
            guard !body.isEmpty else { return nil }
            if let sepIndex = body.firstIndex(where: { $0 == "." || $0 == "," }) {
                let intPart = String(body[..<sepIndex])
                let fracPart = String(body[body.index(after: sepIndex)...])
                guard !intPart.isEmpty, !fracPart.isEmpty,
                    intPart.allSatisfy({ $0.isASCII && $0.isNumber }),
                    fracPart.allSatisfy({ $0.isASCII && $0.isNumber })
                else { return nil }
                integer = intPart
                separator = body[sepIndex]
                fractional = fracPart
            } else {
                let intPart = String(body)
                guard intPart.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
                integer = intPart
                separator = nil
                fractional = ""
            }
        }
    }

    private static func isNumber(_ value: String) -> Bool {
        ParsedNumber(value) != nil
    }

    private static func isSingleDigit(_ value: String) -> Bool {
        value.count == 1 && value.first?.isASCII == true && value.first?.isNumber == true
    }

    /// Single Cyrillic letters visually confusable with an ASCII digit in isolated OCR.
    private static let cyrillicDigitLookalikes: [Character: String] = [
        "\u{041E}": "0", "\u{043E}": "0", "\u{04E8}": "0", "\u{04E9}": "0",
        "\u{0406}": "1", "\u{0456}": "1", "\u{04C0}": "1", "\u{04CF}": "1",
        "\u{0417}": "3", "\u{0437}": "3", "\u{042D}": "3", "\u{044D}": "3",
        "\u{0427}": "4", "\u{0447}": "4",
        "\u{0405}": "5", "\u{0455}": "5",
        "\u{0411}": "56", "\u{0431}": "6", "\u{042C}": "6", "\u{044C}": "6",
        "\u{0413}": "7", "\u{0433}": "7",
        "\u{0412}": "8", "\u{0432}": "8",
    ]

    private static func isCyrillicDigitLookalike(_ value: String, for digit: String? = nil) -> Bool {
        guard value.count == 1, let ch = value.first, let digits = cyrillicDigitLookalikes[ch] else {
            return false
        }
        guard let digit else { return true }
        guard isSingleDigit(digit), let d = digit.first else { return false }
        return digits.contains(d)
    }

    private static func hasExtraDecimalPercentDigit(_ items: [String]) -> Bool {
        let parsed = items.compactMap(ParsedNumber.init)
        let decimals = parsed.filter { $0.isPercent && $0.separator != nil }
        guard decimals.count >= 3,
            let sep = decimals.first?.separator,
            decimals.allSatisfy({ $0.separator == sep })
        else { return false }
        let counts = Dictionary(grouping: decimals, by: { $0.fractional.count }).mapValues(\.count)
        return counts.contains { d, peerCount in
            peerCount >= 2 && (counts[d + 1] ?? 0) >= 1
        }
    }

    /// True when every relevant parsed value in a peer group is consistent with `target`'s fixed format:
    /// exact format match for plain/integer values, or identical fixed decimal format across all decimal
    /// percentages in the group (allowing integer percentages or non-percent columns alongside them).
    private static func hasCompatibleFixedFormat(_ parsed: [ParsedNumber], with target: ParsedNumber) -> Bool {
        switch target.format {
        case .decimalPercent(let sep, let fracCount):
            let decimalPercents = parsed.filter { $0.isPercent && $0.separator != nil }
            return decimalPercents.count >= 3
                && decimalPercents.allSatisfy { $0.separator == sep && $0.fractional.count == fracCount }
        default:
            return parsed.allSatisfy { $0.format == target.format }
        }
    }

    private static func hasOneExtraFractionalDigit(_ previous: ParsedNumber, over target: ParsedNumber) -> Bool {
        guard previous.isPercent, target.isPercent,
            let prevSep = previous.separator, let targetSep = target.separator,
            prevSep == targetSep
        else { return false }
        return previous.sign == target.sign
            && previous.integer == target.integer
            && previous.fractional.count == target.fractional.count + 1
            && previous.fractional.hasPrefix(target.fractional)
    }

    private static func isLatinLetter(_ character: Character) -> Bool {
        guard character.isLetter else { return false }
        return String(character).precomposedStringWithCanonicalMapping.range(
            of: #"^\p{Latin}\p{Mn}*$"#, options: .regularExpression) != nil
    }

    private static func isUnitNumber(_ value: String) -> Bool {
        value.range(
            of: #"^[\p{Sc}][+−-]?[0-9]+([.,][0-9]+)?(?:/[A-Za-z]+)?$"#, options: .regularExpression) != nil
            || value.range(
                of: #"^[+−-]?[0-9]+([.,][0-9]+)?(?:\s*(?:[°µμΩ‰℃℉][A-Za-z]?|[A-Za-z]+(?:/[A-Za-z]+)?))$"#,
                options: .regularExpression) != nil
    }

    private static func isClearUnitNumber(_ value: String) -> Bool {
        if value.range(of: #"^[\p{Sc}][+−-]?[0-9]+([.,][0-9]+)?(?:/[A-Za-z]+)?$"#, options: .regularExpression) != nil {
            return true
        }
        if value.range(
            of: #"^[+−-]?[0-9]+([.,][0-9]+)?\s+(?:[°µμΩ‰℃℉][A-Za-z]?|[A-Za-z]+(?:/[A-Za-z]+)?)$"#,
            options: .regularExpression) != nil
        {
            return true
        }
        if value.range(
            of: #"^[+−-]?[0-9]+([.,][0-9]+)?(?:[°µμΩ‰℃℉][A-Za-z]?|[A-Za-z]{2,}(?:/[A-Za-z]+)?|[A-Za-z]/[A-Za-z]+)$"#,
            options: .regularExpression) != nil
        {
            return true
        }
        return value.range(
            of: #"^[+−-]?[0-9]+([.,][0-9]+)?[A-HKMNP-Za-kmnp-z]$"#, options: .regularExpression) != nil
    }

    private static func isHeaderCode(_ value: String) -> Bool {
        guard !value.contains(where: \.isWhitespace), value.contains(where: \.isLetter),
            value.range(of: #"^[0-9]+[IlOo]$"#, options: .regularExpression) == nil
        else { return false }
        return value.range(of: #"^[A-Za-z0-9/_-]+$"#, options: .regularExpression) != nil
    }

    /// Narrow OCR-confusable numeric artifacts safe to repair without external geometry:
    /// spaced numeric formatting (`10. 5%` -> `10.5%`), misread percent slash suffix (`75.8/` -> `75.8%`),
    /// and unambiguous ASCII letter confusables with intact surrounding characters.
    /// Unsupported punctuation-bearing values (e.g. `1,234.50`, `(42)`, `12:30`, `1/2`), units, currency,
    /// and non-Latin scripts are rejected; unclear Latin-diacritic suffixes require measured corroboration.
    private static func isDamagedNumericArtifact(_ value: String, replacement: String) -> Bool {
        let tokens = normalizedNumericTokens(value)
        guard tokens.count == 1, let trimmed = tokens.first, isNumber(replacement) else { return false }
        if trimmed == replacement { return true }
        if replacement.hasSuffix("%"), trimmed == String(replacement.dropLast()) + "/" {
            return true
        }
        guard !isClearUnitNumber(trimmed), trimmed.count == replacement.count else { return false }
        let letters = trimmed.filter(\.isLetter)
        guard !letters.isEmpty, letters.allSatisfy(\.isASCII) else { return false }
        let hasNumericContext =
            trimmed.contains(where: \.isNumber) || trimmed.hasPrefix("-") || trimmed.hasPrefix("−")
            || trimmed.hasPrefix("+") || trimmed.hasSuffix("%")
        guard hasNumericContext else { return false }
        let allowPercentLetters =
            trimmed.hasSuffix("%") && replacement.hasSuffix("%")
            && trimmed.contains(where: \.isNumber) && (1...2).contains(letters.count)
        for (src, dst) in zip(trimmed, replacement) {
            if src == "I" || src == "l" {
                guard dst == "1" else { return false }
            } else if src == "O" || src == "o" {
                guard dst == "0" else { return false }
            } else if src.isLetter {
                guard allowPercentLetters, dst.isASCII && dst.isNumber else { return false }
            } else {
                guard src == dst else { return false }
            }
        }
        return true
    }

    /// Candidate damaged suffix made of either a split percent-slash glyph (`0/0`, `/0`, `0/`, etc. after an
    /// intact numeric prefix) or non-ASCII Latin-script letters (never CJK, Cyrillic, Greek, currency symbols,
    /// or plain ASCII units) where the retry replaces that suffix with `%` or digit(s).
    /// Always requires independent measured corroboration (ink runs, glyph-box width, and peer format).
    private static func isUnclearDamagedSuffix(_ value: String, replacement: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, isNumber(replacement) else { return false }
        guard !trimmed.contains(where: { $0.isCurrencySymbol || "°µμΩ‰‱℃℉′″²³".contains($0) }) else { return false }
        if isClearUnitNumber(trimmed) { return false }
        guard let prefixRange = trimmed.range(of: #"^[+−-]?[0-9]+([.,][0-9]*)?"#, options: .regularExpression) else {
            return false
        }
        let prefix = String(trimmed[prefixRange])
        let tail = trimmed[prefixRange.upperBound...].trimmingCharacters(in: .whitespaces)
        guard !tail.contains(where: \.isWhitespace) else { return false }
        if let target = ParsedNumber(replacement), target.isPercent,
            trimmed.hasPrefix(replacement.dropLast())
        {
            let suffix = trimmed.dropFirst(replacement.count - 1)
            let slashParts = suffix.split(separator: "/", omittingEmptySubsequences: false)
            let circleChars = target.separator != nil ? "0689.%,'\"·•" : "0"
            if slashParts.count == 2, slashParts[0].count <= 1, slashParts[1].count <= 1,
                slashParts.allSatisfy({ $0.allSatisfy(circleChars.contains) })
            {
                return true
            }
        }
        guard !tail.contains(where: \.isNumber) else { return false }
        let tailLetters = tail.filter(\.isLetter)
        guard !tailLetters.isEmpty, (1...6).contains(tailLetters.count),
            tailLetters.allSatisfy(isLatinLetter),
            tailLetters.contains(where: { !$0.isASCII })
        else { return false }
        let normPrefix = prefix.replacingOccurrences(of: ",", with: ".")
        let normReplacement = replacement.replacingOccurrences(of: ",", with: ".")
        if normReplacement == normPrefix { return false }
        if normReplacement.hasPrefix(normPrefix) { return true }
        // Allow a single extra digit immediately before the garbled suffix when replacing with a decimal %.
        if let target = ParsedNumber(replacement), target.isPercent, target.separator != nil,
            normPrefix.count >= 2,
            normReplacement == String(normPrefix.dropLast()) + "%"
        {
            return true
        }
        return false
    }

    private static func matchesTightPeerGeometry(
        targetBox: CGRect, targetText: String, targetInkRuns: Int,
        peerBoxes: [CGRect], peerInkRuns: [Int], requireEqualHeight: Bool
    ) -> Bool {
        let isPercent = targetText.hasSuffix("%")
        let minRuns = max(2, targetText.count - (targetText.contains(".") || targetText.contains(",") ? 1 : 0))
        let maxRuns = targetText.count + (isPercent ? 2 : 0)
        guard peerBoxes.count >= 2, peerBoxes.count == peerInkRuns.count,
            (minRuns...maxRuns).contains(targetInkRuns),
            peerInkRuns.allSatisfy({ $0 == targetInkRuns }),
            targetBox.width > 0, targetBox.height > 0,
            peerBoxes.allSatisfy({ $0.width > 0 && $0.height > 0 })
        else { return false }
        if requireEqualHeight {
            let heightTolerance = max(2.0, targetBox.height * 0.12)
            guard peerBoxes.allSatisfy({ abs($0.height - targetBox.height) <= heightTolerance }) else { return false }
        }
        let sortedWidths = peerBoxes.map(\.width).sorted()
        guard let peerMin = sortedWidths.first, let peerMax = sortedWidths.last else { return false }
        let peerMedian = sortedWidths[sortedWidths.count / 2]
        let charWidth = peerMedian / CGFloat(targetText.count)
        guard charWidth >= 4 else { return false }
        let peerSpread = peerMax - peerMin
        guard peerSpread <= max(3.0, charWidth * 0.35) else { return false }
        let upperTolerance = max(2.0, charWidth * 0.25)
        let lowerTolerance = max(4.0, charWidth * 0.75)
        return targetBox.width <= peerMax + upperTolerance
            && targetBox.width <= peerMedian + max(2.5, charWidth * 0.35)
            && targetBox.width >= peerMin - lowerTolerance
    }

    private static func matchesProportionalPeerGeometry(
        targetBox: CGRect, targetText: String, targetInkRuns: Int,
        peers: [(box: CGRect, text: String, inkRuns: Int)], requireEqualHeight: Bool
    ) -> Bool {
        let isPercent = targetText.hasSuffix("%")
        let minOffset = (targetText.contains(".") || targetText.contains(",")) ? -1 : 0
        let maxOffset = isPercent ? 2 : 0
        let runOffset = targetInkRuns - targetText.count
        guard peers.count >= 2,
            (minOffset...maxOffset).contains(runOffset),
            peers.allSatisfy({ $0.inkRuns - $0.text.count == runOffset }),
            targetBox.width > 0, targetBox.height > 0,
            peers.allSatisfy({ $0.box.width > 0 && $0.box.height > 0 })
        else { return false }
        if requireEqualHeight {
            let heightTolerance = max(2.0, targetBox.height * 0.12)
            guard peers.allSatisfy({ abs($0.box.height - targetBox.height) <= heightTolerance }) else { return false }
        }
        let charWidths = peers.map { $0.box.width / CGFloat($0.text.count) }.sorted()
        guard let minCW = charWidths.first, let maxCW = charWidths.last else { return false }
        let medianCW = charWidths[charWidths.count / 2]
        guard medianCW >= 4, maxCW - minCW <= max(2.0, medianCW * 0.35) else { return false }
        let expectedWidth = medianCW * CGFloat(targetText.count)
        return targetBox.width <= expectedWidth + max(2.5, medianCW * 0.35)
            && targetBox.width >= expectedWidth - max(2.5, medianCW * 0.45)
    }

    private static func isAllowedCyrillicHeaderLookalike(
        column c: Int, source: [String], resolved: [String],
        inkRuns: [[Int]], compactHeaderColumns: Set<Int>
    ) -> Bool {
        guard c > 0,
            compactHeaderColumns.contains(c),
            inkRuns.indices.contains(0), inkRuns[0].count == resolved.count,
            inkRuns[0].dropFirst().allSatisfy({ $0 == 1 }),
            resolved.dropFirst().allSatisfy(isSingleDigit),
            isCyrillicDigitLookalike(source[c], for: resolved[c])
        else { return false }
        var matchingNumericNeighbors = 0
        for k in resolved.indices.dropFirst() where k != c {
            if source[k].isEmpty { continue }
            guard source[k] == resolved[k], isSingleDigit(source[k]) else { return false }
            matchingNumericNeighbors += 1
        }
        return matchingNumericNeighbors >= 2
    }

    private static func corroboratedByMeasuredPeers(
        row r: Int, column c: Int, targetText: String, targetParsed: ParsedNumber,
        sourceRow: [String], resolvedRow: [String], allRows: [[String]],
        table: CaptureDocumentInput.Table, inkRuns: [[Int]], glyphBoxes: [[CGRect]],
        allowProportionalFallback: Bool
    ) -> Bool {
        guard inkRuns.count == allRows.count, glyphBoxes.count == allRows.count,
            inkRuns[r].count == resolvedRow.count, glyphBoxes[r].count == resolvedRow.count
        else { return false }

        let targetShape = targetParsed.shape
        let targetBox = glyphBoxes[r][c]
        let targetRuns = inkRuns[r][c]

        func matches(
            peers: [(box: CGRect, text: String, inkRuns: Int, shape: ParsedNumber.Shape)],
            requireEqualHeight: Bool
        ) -> Bool {
            let sameShape = peers.filter { $0.shape == targetShape }
            if sameShape.count >= 2 {
                return matchesTightPeerGeometry(
                    targetBox: targetBox, targetText: targetText, targetInkRuns: targetRuns,
                    peerBoxes: sameShape.map(\.box), peerInkRuns: sameShape.map(\.inkRuns),
                    requireEqualHeight: requireEqualHeight)
            }
            guard allowProportionalFallback else { return false }
            return matchesProportionalPeerGeometry(
                targetBox: targetBox, targetText: targetText, targetInkRuns: targetRuns,
                peers: peers.map { ($0.box, $0.text, $0.inkRuns) },
                requireEqualHeight: requireEqualHeight)
        }

        // Row peers with matching fixed numeric format.
        let rowParsed = resolvedRow.dropFirst().compactMap(ParsedNumber.init)
        if rowParsed.count == resolvedRow.count - 1,
            hasCompatibleFixedFormat(rowParsed, with: targetParsed)
        {
            var peers: [(box: CGRect, text: String, inkRuns: Int, shape: ParsedNumber.Shape)] = []
            for k in resolvedRow.indices.dropFirst() where k != c {
                guard sourceRow[k] == resolvedRow[k],
                    let parsed = ParsedNumber(resolvedRow[k]), parsed.format == targetParsed.format
                else { continue }
                peers.append((glyphBoxes[r][k], resolvedRow[k], inkRuns[r][k], parsed.shape))
            }
            if matches(peers: peers, requireEqualHeight: false) { return true }
        }

        // Column peers with matching fixed numeric format across body rows.
        guard r >= 1, allRows.count >= 3 else { return false }
        let columnCount = resolvedRow.count
        let bodyIndices = 1..<allRows.count
        if allRows.count >= 4 {
            let colParsed = bodyIndices.compactMap { rr -> ParsedNumber? in
                guard allRows[rr].count == columnCount, inkRuns[rr].count == columnCount,
                    glyphBoxes[rr].count == columnCount
                else { return nil }
                return ParsedNumber(allRows[rr][c])
            }
            if colParsed.count == bodyIndices.count,
                hasCompatibleFixedFormat(colParsed, with: targetParsed)
            {
                var peers: [(box: CGRect, text: String, inkRuns: Int, shape: ParsedNumber.Shape)] = []
                for rr in bodyIndices where rr != r {
                    let srcText = table.cells[rr * columnCount + c].text
                    let resText = allRows[rr][c]
                    guard srcText == resText,
                        let parsed = ParsedNumber(resText), parsed.format == targetParsed.format
                    else { continue }
                    peers.append((glyphBoxes[rr][c], resText, inkRuns[rr][c], parsed.shape))
                }
                if matches(peers: peers, requireEqualHeight: true) { return true }
            }
        }

        // Body-table peers when all body cells share the matching fixed numeric format and font height.
        var bodyParsed: [ParsedNumber] = []
        var peers: [(box: CGRect, text: String, inkRuns: Int, shape: ParsedNumber.Shape)] = []
        for rr in bodyIndices {
            guard allRows[rr].count == columnCount, inkRuns[rr].count == columnCount,
                glyphBoxes[rr].count == columnCount
            else { return false }
            for k in 1..<columnCount {
                let resText = allRows[rr][k]
                guard let parsed = ParsedNumber(resText) else { return false }
                bodyParsed.append(parsed)
                if rr == r && k == c { continue }
                let srcText = table.cells[rr * columnCount + k].text
                guard srcText == resText, parsed.format == targetParsed.format else { continue }
                peers.append((glyphBoxes[rr][k], resText, inkRuns[rr][k], parsed.shape))
            }
        }
        guard hasCompatibleFixedFormat(bodyParsed, with: targetParsed) else { return false }
        return matches(peers: peers, requireEqualHeight: true)
    }

    private static func canDropExtraFractionalDigit(
        row r: Int, column c: Int, previous: String, text: String,
        sourceRow: [String], resolvedRow: [String], allRows: [[String]],
        table: CaptureDocumentInput.Table, inkRuns: [[Int]], glyphBoxes: [[CGRect]]
    ) -> Bool {
        guard let prevParsed = ParsedNumber(previous),
            let targetParsed = ParsedNumber(text),
            hasOneExtraFractionalDigit(prevParsed, over: targetParsed)
        else { return false }
        return corroboratedByMeasuredPeers(
            row: r, column: c, targetText: text, targetParsed: targetParsed,
            sourceRow: sourceRow, resolvedRow: resolvedRow, allRows: allRows,
            table: table, inkRuns: inkRuns, glyphBoxes: glyphBoxes,
            allowProportionalFallback: false)
    }

    private static func isCorroboratedUnclearSuffix(
        token: String, row r: Int, column c: Int,
        sourceRow: [String], resolvedRow: [String], allRows: [[String]],
        table: CaptureDocumentInput.Table, inkRuns: [[Int]], glyphBoxes: [[CGRect]]
    ) -> Bool {
        guard c > 0, c < resolvedRow.count else { return false }
        let text = resolvedRow[c]
        guard isUnclearDamagedSuffix(token, replacement: text),
            let targetParsed = ParsedNumber(text)
        else { return false }
        return corroboratedByMeasuredPeers(
            row: r, column: c, targetText: text, targetParsed: targetParsed,
            sourceRow: sourceRow, resolvedRow: resolvedRow, allRows: allRows,
            table: table, inkRuns: inkRuns, glyphBoxes: glyphBoxes,
            allowProportionalFallback: true)
    }

    private static func labelMatches(_ original: String, _ reread: String) -> Bool {
        original == reread
            || (original.count == reread.count && original.count >= 5
                && zip(original, reread).filter({ $0 != $1 }).count == 1
                && !original.contains(where: \.isNumber))
    }

    private static func headerCellMatches(_ original: String, _ reread: String) -> Bool {
        original == reread
            || (!isNumber(original) && original.count == reread.count && original.count >= 4
                && zip(original, reread).filter({ $0 != $1 }).count == 1
                && !original.contains(where: \.isNumber))
    }

    private static func normalizedNumericTokens(_ text: String) -> [String] {
        text.replacingOccurrences(of: #"([.,+−-])\s+(?=[0-9])"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"([0-9])\s+(?=%)"#, with: "$1", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace).map(String.init)
    }

    private static func strippingRowLabel(_ text: String, labels: [String]) -> (body: String, stripped: Bool) {
        for label in labels where !label.isEmpty {
            if text.hasPrefix(label), text.dropFirst(label.count).first?.isWhitespace == true {
                return (
                    String(text.dropFirst(label.count)).trimmingCharacters(in: .whitespacesAndNewlines),
                    true
                )
            }
        }
        return (text, false)
    }

    /// A complete row observation provides an independent alignment when one of
    /// its shorter observations is unreadable. Never extrapolate missing values.
    static func numericRow(_ text: String, count: Int) -> [String]? {
        let tokens = normalizedNumericTokens(text)
        return tokens.count == count && tokens.allSatisfy(isNumber) ? tokens : nil
    }

    func read(_ pieces: [RecognizedPiece]) -> [[String]]? {
        readResult(pieces)?.rows
    }

    func readResult(_ pieces: [RecognizedPiece]) -> ReadResult? {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let observations = pieces.map { piece in
            RecognizedPiece(
                text: piece.text,
                box: CGRect(
                    x: piece.box.minX * w, y: (1 - piece.box.maxY) * h, width: piece.box.width * w,
                    height: piece.box.height * h))
        }
        func match(
            _ rect: CGRect, excluding: Set<Int> = [],
            where predicate: (CGRect) -> Bool = { _ in true }
        ) -> (index: Int, text: String)? {
            let matches = observations.enumerated().filter { index, piece in
                guard !excluding.contains(index) else { return false }
                let box = piece.box
                return box.midY >= rect.minY && box.midY <= rect.maxY && abs(box.midX - rect.midX) < rect.height * 0.6
                    && abs(box.width - rect.width) <= rect.height && predicate(box)
            }
            return matches.count == 1 ? (matches[0].offset, matches[0].element.text) : nil
        }
        func coversCompactRange(_ box: CGRect, start: Int, end: Int, in cells: [CGRect]) -> Bool {
            guard box.minX <= cells[start].midX, box.maxX >= cells[end].midX else { return false }
            if start > 0, box.minX <= cells[start - 1].midX { return false }
            if end + 1 < cells.count, box.maxX >= cells[end + 1].midX { return false }
            return true
        }
        var result: [[String]] = []
        var compactHeaderColumns: Set<Int> = []
        for (i, row) in rows.enumerated() {
            guard let labelMatch = match(row[0]) else { return nil }
            var values = [labelMatch.text]
            let valueCells = Array(row.dropFirst())
            let count = valueCells.count
            var fragmentValues: [String?] = Array(repeating: nil, count: count)
            var fragmentIsHeader: [Bool] = Array(repeating: false, count: count)
            var usedObservations: Set<Int> = [labelMatch.index]
            for start in 0..<count {
                var span = valueCells[start]
                for end in (start + 1)..<count {
                    span = span.union(valueCells[end])
                    guard
                        let spanMatch = match(
                            span, excluding: usedObservations,
                            where: { box in
                                !(compact && i == 0) || coversCompactRange(box, start: start, end: end, in: valueCells)
                            })
                    else { continue }
                    let spanText = spanMatch.text
                    let spanCount = end - start + 1
                    let tokens: [String]
                    let isHeader: Bool
                    if compact && i == 0 {
                        let glyphs = spanText.filter { !$0.isWhitespace }
                        guard glyphs.count == spanCount,
                            glyphs.allSatisfy({ $0.isNumber || $0.isLetter })
                        else { continue }
                        tokens = glyphs.map(String.init)
                        isHeader = false
                    } else if let numeric = Self.numericRow(spanText, count: spanCount) {
                        tokens = numeric
                        isHeader = false
                    } else if i == 0 {
                        let headerTokens = spanText.split(whereSeparator: \.isWhitespace).map(String.init)
                        guard headerTokens.count == spanCount else { continue }
                        tokens = headerTokens
                        isHeader = true
                    } else {
                        continue
                    }
                    for offset in 0..<spanCount {
                        let col = start + offset
                        if let existing = fragmentValues[col], existing != tokens[offset] {
                            return nil
                        }
                        fragmentValues[col] = tokens[offset]
                        fragmentIsHeader[col] = fragmentIsHeader[col] || isHeader
                        if compact && i == 0 {
                            compactHeaderColumns.insert(col + 1)
                        }
                    }
                    usedObservations.insert(spanMatch.index)
                }
            }
            var singles: [String?] = []
            singles.reserveCapacity(count)
            for (column, rect) in valueCells.enumerated() {
                let singleMatch = match(
                    rect, excluding: usedObservations,
                    where: { box in
                        !(compact && i == 0)
                            || coversCompactRange(box, start: column, end: column, in: valueCells)
                    })
                if let singleMatch {
                    usedObservations.insert(singleMatch.index)
                }
                let single = singleMatch?.text
                singles.append(single)
                guard let text = fragmentValues[column] ?? single else { return nil }
                values.append(text)
            }
            for column in 0..<count {
                guard let single = singles[column], let fragment = fragmentValues[column], fragment != single else {
                    continue
                }
                if (compact && i == 0) || fragmentIsHeader[column] { return nil }
                if Self.isNumber(single) { return nil }
                if Self.isDamagedNumericArtifact(single, replacement: fragment) { continue }
                guard Self.isUnclearDamagedSuffix(single, replacement: fragment),
                    let targetParsed = Self.ParsedNumber(fragment),
                    inkRuns.indices.contains(i), inkRuns[i].count == row.count
                else { return nil }
                let rowParsed = values.dropFirst().compactMap(Self.ParsedNumber.init)
                guard rowParsed.count == count,
                    Self.hasCompatibleFixedFormat(rowParsed, with: targetParsed)
                else { return nil }
                var peers: [(box: CGRect, text: String, inkRuns: Int, shape: Self.ParsedNumber.Shape)] = []
                for k in 0..<count where k != column {
                    if let otherSingle = singles[k], otherSingle != values[k + 1] { continue }
                    guard let parsed = Self.ParsedNumber(values[k + 1]),
                        parsed.format == targetParsed.format
                    else { continue }
                    peers.append((row[k + 1], values[k + 1], inkRuns[i][k + 1], parsed.shape))
                }
                let sameShape = peers.filter { $0.shape == targetParsed.shape }
                let corroborated: Bool
                if sameShape.count >= 2 {
                    corroborated = Self.matchesTightPeerGeometry(
                        targetBox: row[column + 1], targetText: fragment, targetInkRuns: inkRuns[i][column + 1],
                        peerBoxes: sameShape.map(\.box), peerInkRuns: sameShape.map(\.inkRuns),
                        requireEqualHeight: false)
                } else {
                    corroborated = Self.matchesProportionalPeerGeometry(
                        targetBox: row[column + 1], targetText: fragment, targetInkRuns: inkRuns[i][column + 1],
                        peers: peers.map { ($0.box, $0.text, $0.inkRuns) },
                        requireEqualHeight: false)
                }
                guard corroborated else { return nil }
            }
            result.append(values)
        }
        return ReadResult(rows: result, compactHeaderColumns: compactHeaderColumns)
    }

    private static func collapsedValues(
        from cell: CaptureDocumentInput.Cell, column: Int, prefix: String,
        expectedRow: [String], sourceRow: [String], rowRegions: [CGRect]
    ) -> [String]? {
        guard cell.text.hasPrefix(prefix),
            let next = cell.text.dropFirst(prefix.count).first, next.isWhitespace
        else { return nil }
        let tail = cell.text.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
        let expectedValues = Array(expectedRow.dropFirst())
        if let full = numericRow(tail, count: expectedValues.count) {
            guard
                zip(full, expectedValues).allSatisfy({ old, reread in
                    if !isNumber(reread) || old == reread { return true }
                    if let oldParsed = ParsedNumber(old), let rereadParsed = ParsedNumber(reread) {
                        return hasOneExtraFractionalDigit(oldParsed, over: rereadParsed)
                    }
                    return false
                })
            else {
                return nil
            }
            if column > 0 { return full }
            let crosses =
                cell.box.map { box in
                    rowRegions.filter { box.contains(CGPoint(x: $0.midX, y: $0.midY)) }.count > 1
                } ?? false
            let hasDamagedValue = sourceRow.dropFirst().contains { $0.isEmpty || !isNumber($0) }
            return (crosses || hasDamagedValue) ? full : nil
        }
        guard column == 0, let box = cell.box else { return nil }
        let tokens = normalizedNumericTokens(tail)
        guard (1..<expectedValues.count).contains(tokens.count), tokens.allSatisfy(isNumber) else { return nil }
        let absorbed = 1...tokens.count
        guard
            absorbed.allSatisfy({ c in
                sourceRow[c].isEmpty
                    && box.contains(CGPoint(x: rowRegions[c].midX, y: rowRegions[c].midY))
                    && (!isNumber(expectedRow[c]) || expectedRow[c] == tokens[c - 1])
            })
        else { return nil }
        return tokens
    }

    static func apply(
        _ rows: [[String]], cells: [[CGRect]], sourceCells: [[CGRect]]? = nil,
        index: Int, to input: inout CaptureDocumentInput,
        inkRuns: [[Int]] = [], glyphBoxes: [[CGRect]] = [], compactHeaderColumns: Set<Int> = []
    ) {
        guard input.tables.indices.contains(index) else { return }
        let table = input.tables[index]
        let originalCells = sourceCells ?? cells
        guard originalCells.count == cells.count,
            zip(originalCells, cells).allSatisfy({ $0.count == $1.count }),
            needsRetry(table, cells: originalCells),
            rows.count == cells.count,
            zip(rows, cells).allSatisfy({ $0.count == $1.count })
        else { return }
        var repaired = table
        for (r, row) in rows.enumerated() {
            let rowStart = r * row.count
            let sourceEntries = Array(table.cells[rowStart..<(rowStart + row.count)])
            let source = sourceEntries.map(\.text)
            let rowRegions = originalCells[r]
            var resolved = row
            guard !row[0].isEmpty else { return }

            // Preserve intact text headers (e.g. Q1, North, A/B/C) while recovering damaged numeric body rows.
            let rowHasCrossingBox = sourceEntries.contains { entry in
                guard let box = entry.box else { return false }
                return rowRegions.filter { box.contains(CGPoint(x: $0.midX, y: $0.midY)) }.count > 1
            }
            if r == 0, !source.contains(where: \.isEmpty), !rowHasCrossingBox,
                source.dropFirst().contains(where: { !isNumber($0) }),
                row.dropFirst().contains(where: { !isNumber($0) })
            {
                guard labelMatches(source[0], row[0]) else { return }
                for c in row.indices.dropFirst() {
                    guard headerCellMatches(source[c], row[c]) else { return }
                }
                for c in row.indices {
                    let i = rowStart + c
                    repaired.cells[i].text = source[c]
                    repaired.cells[i].box = cells[r][c]
                }
                continue
            }

            let collapsedByColumn: [Int: [String]] = sourceEntries.enumerated().reduce(into: [:]) { map, pair in
                if let tokens = collapsedValues(
                    from: pair.element, column: pair.offset, prefix: row[0],
                    expectedRow: row, sourceRow: source, rowRegions: rowRegions)
                {
                    map[pair.offset] = tokens
                }
            }
            // Keep the original label when the second read disagrees on spelling.
            // Only strip a suffix when it is provably collapsed row values, never label suffixes like Node 1.
            if source[0] == row[0] {
                resolved[0] = row[0]
            } else if source[0].isEmpty {
                let corroborated = source.dropFirst().enumerated().contains { offset, text in
                    text == row[0] || collapsedByColumn[offset + 1] != nil
                }
                guard corroborated || source.dropFirst().contains(where: isNumber) else { return }
            } else if collapsedByColumn[0] != nil {
                resolved[0] = row[0]
            } else if labelMatches(source[0], row[0]) {
                resolved[0] = source[0]
            } else {
                return
            }

            // Keep a well-formed first read if the second pass corrupts its punctuation.
            let wholeRows: [(column: Int, values: [String])] = source.enumerated().compactMap { c, text in
                if let collapsed = collapsedByColumn[c], collapsed.count == row.count - 1 {
                    return (c, collapsed)
                }
                guard
                    let parsed = text.split(whereSeparator: \.isNewline).compactMap({
                        numericRow(String($0), count: row.count - 1)
                    }).first
                else { return nil }
                return (c, parsed)
            }
            // Populate empty source cells with unanimously agreed values from collapsed full rows
            // so peer corroboration still sees first-pass peers when a row collapsed into one cell.
            var effectiveSource = source
            if !wholeRows.isEmpty {
                for c in row.indices.dropFirst() where effectiveSource[c].isEmpty {
                    let readings = Set(wholeRows.map { $0.values[c - 1] })
                    if readings.count == 1, let only = readings.first {
                        effectiveSource[c] = only
                    }
                }
            } else {
                for (c, old) in source.enumerated() where c > 0 && !old.isEmpty && old != resolved[0] {
                    let (body, _) = strippingRowLabel(old, labels: [resolved[0], row[0]])
                    let tokens = normalizedNumericTokens(body)
                    if tokens.count == row.count - 1 {
                        for k in row.indices.dropFirst() where effectiveSource[k].isEmpty && tokens[k - 1] == row[k] {
                            effectiveSource[k] = tokens[k - 1]
                        }
                    }
                }
            }
            var corroboratedColumns: Set<Int> = []
            for c in row.indices.dropFirst() {
                let readings = Set(wholeRows.map { $0.values[c - 1] })
                if let original = readings.first {
                    guard readings.count == 1 else { return }
                    if !isNumber(row[c]) || row[c] == original {
                        resolved[c] = original
                        if row[c] == original && wholeRows.contains(where: { $0.column != c }) {
                            corroboratedColumns.insert(c)
                        }
                    } else if canDropExtraFractionalDigit(
                        row: r, column: c, previous: original, text: row[c],
                        sourceRow: effectiveSource, resolvedRow: row, allRows: rows,
                        table: table, inkRuns: inkRuns, glyphBoxes: glyphBoxes)
                    {
                        resolved[c] = row[c]
                    } else {
                        return
                    }
                } else if isNumber(source[c]) && !isNumber(row[c]) {
                    resolved[c] = source[c]
                }
            }

            let values = resolved.dropFirst()
            guard values.allSatisfy(isNumber) else { return }

            func tokenAgrees(
                _ token: String, with target: String, column col: Int,
                allowWholeRowCorroboration: Bool = false
            ) -> Bool {
                if token == target { return true }
                if isNumber(token) {
                    if allowWholeRowCorroboration && corroboratedColumns.contains(col) { return true }
                    if token.hasSuffix("%") {
                        return canDropExtraFractionalDigit(
                            row: r, column: col, previous: token, text: target,
                            sourceRow: effectiveSource, resolvedRow: resolved, allRows: rows,
                            table: table, inkRuns: inkRuns, glyphBoxes: glyphBoxes)
                    }
                    // A missing % suffix can be misread as trailing digits (e.g. 10% -> 101).
                    // Never overwrite a valid conflicting percentage without strong peer geometry.
                    return inkRuns.indices.contains(r) && inkRuns[r].count == row.count
                        && values.allSatisfy({ $0.hasSuffix("%") })
                        && zip(values, inkRuns[r].dropFirst()).allSatisfy({ $0.count == $1 })
                        && token.hasPrefix(target.dropLast())
                        && (target.count...(target.count + 1)).contains(token.count)
                        && token.dropFirst(target.count - 1).allSatisfy(\.isNumber)
                        && source.dropFirst().contains(where: { $0.hasSuffix("%") && $0 != token })
                }
                if isDamagedNumericArtifact(token, replacement: target) { return true }
                return isCorroboratedUnclearSuffix(
                    token: token, row: r, column: col, sourceRow: effectiveSource,
                    resolvedRow: resolved, allRows: rows, table: table,
                    inkRuns: inkRuns, glyphBoxes: glyphBoxes)
            }

            // Every non-empty value cell (direct, spaced, label-prefixed, or collapsed row/slice)
            // must agree with the resolved numeric values under the same token agreement check.
            for (c, old) in source.enumerated() where !old.isEmpty {
                if let collapsed = collapsedByColumn[c] {
                    if c == 0, collapsed.count < row.count - 1 {
                        guard zip(collapsed, resolved.dropFirst()).allSatisfy(==) else { return }
                    }
                    continue
                }
                if c == 0 {
                    guard old == resolved[0] else { return }
                    continue
                }
                if old == resolved[0] && (!isNumber(old) || source[0].isEmpty) { continue }
                if r == 0,
                    isAllowedCyrillicHeaderLookalike(
                        column: c, source: source, resolved: resolved,
                        inkRuns: inkRuns, compactHeaderColumns: compactHeaderColumns)
                {
                    continue
                }
                func lineMatchesRow(
                    _ line: String, targetRow: [String], labels: [String],
                    matchesToken: (String, String, Int) -> Bool
                ) -> Bool {
                    let (body, _) = strippingRowLabel(line, labels: labels)
                    let tokens = normalizedNumericTokens(body)
                    let targetValues = Array(targetRow.dropFirst())
                    if tokens.count == targetValues.count {
                        return zip(tokens, targetValues).enumerated().allSatisfy { offset, pair in
                            matchesToken(pair.0, pair.1, offset + 1)
                        }
                    }
                    if tokens.count == 1 {
                        return matchesToken(tokens[0], targetRow[c], c)
                    }
                    if (2..<targetValues.count).contains(tokens.count) {
                        return (0...(targetValues.count - tokens.count)).contains { start in
                            zip(tokens, targetValues[start..<(start + tokens.count)]).enumerated().allSatisfy {
                                offset, pair in
                                matchesToken(pair.0, pair.1, start + offset + 1)
                            }
                        }
                    }
                    return false
                }

                let directSingle = !old.contains(where: \.isWhitespace)
                let matchesCurrent: (String, Bool) -> Bool = { line, allowCorroborated in
                    lineMatchesRow(line, targetRow: resolved, labels: [resolved[0], row[0]]) { token, target, col in
                        tokenAgrees(token, with: target, column: col, allowWholeRowCorroboration: allowCorroborated)
                    }
                }
                if matchesCurrent(old, directSingle) { continue }
                if old.contains(where: \.isNewline) {
                    let lines = old.split(whereSeparator: \.isNewline).map {
                        String($0).trimmingCharacters(in: .whitespaces)
                    }.filter { !$0.isEmpty }
                    if lines.count >= 2,
                        lines.allSatisfy({ line in
                            matchesCurrent(line, false)
                                || rows.enumerated().contains { otherR, otherRow in
                                    otherR != r
                                        && (line == otherRow[0]
                                            || lineMatchesRow(line, targetRow: otherRow, labels: [otherRow[0]]) {
                                                token, target, _ in token == target
                                            })
                                }
                        })
                    {
                        continue
                    }
                }
                return
            }

            for (c, text) in resolved.enumerated() {
                let i = rowStart + c
                repaired.cells[i].text = text
                repaired.cells[i].box = cells[r][c]
            }
        }
        let bounds = cells.joined().reduce(CGRect.null) { $0.union($1) }
        let margin = bounds.height / CGFloat(rows.count) * 0.25
        let region = bounds.insetBy(dx: -margin, dy: -margin)
        repaired.box = bounds
        // Remove duplicate row observations that overlap the table itself and fall within
        // its margin, without absorbing disjoint nearby captions or list items.
        var removedLines: [RecognizedPiece] = []
        input.paragraphs = input.paragraphs.compactMap { paragraph in
            var kept: [RecognizedPiece] = []
            for line in paragraph.lines {
                if line.box.intersects(bounds) && CaptureDocument.covers(line.box, by: region) {
                    removedLines.append(line)
                } else {
                    kept.append(line)
                }
            }
            if kept.count == paragraph.lines.count { return paragraph }
            guard !kept.isEmpty else { return nil }
            return .init(
                lines: kept, box: kept.map(\.box).reduce(CGRect.null) { $0.union($1) }, isTitle: paragraph.isTitle)
        }
        input.typographyLines += removedLines
        // The minus signs of a negative row can also produce a spurious bullet list.
        input.lists = input.lists.compactMap { list in
            let kept = list.items.filter { !($0.box.intersects(bounds) && CaptureDocument.covers($0.box, by: region)) }
            if kept.count == list.items.count { return list }
            guard !kept.isEmpty else { return nil }
            return .init(items: kept, box: kept.map(\.box).reduce(CGRect.null) { $0.union($1) })
        }
        input.tables[index] = repaired
    }
}
