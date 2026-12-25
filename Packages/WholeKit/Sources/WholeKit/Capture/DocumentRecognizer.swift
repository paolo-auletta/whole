import CoreGraphics
import Foundation
import Vision

/// The only Vision-specific structure adapter. Recognition and conversion run off the app's main actor.
public enum DocumentRecognizer {
    @concurrent public static func document(
        in image: CGImage, preferredLanguages: [String] = Locale.preferredLanguages
    ) async throws -> CaptureDocument {
        CaptureDocument(try await input(in: image, preferredLanguages: preferredLanguages))
    }

    @concurrent static func input(
        in image: CGImage, preferredLanguages: [String]
    ) async throws -> CaptureDocumentInput {
        let languages = TextRecognizer.recognitionLanguages(
            preferred: preferredLanguages,
            supported: RecognizeDocumentsRequest().supportedRecognitionLanguages.map(\.maximalIdentifier))
        let read = try await input(in: image, languages: languages)
        let input = read.document
        let isEmpty = input.paragraphs.allSatisfy(\.lines.isEmpty) && input.lists.isEmpty && input.tables.isEmpty
        guard isEmpty || (!languages.isEmpty && read.confidence < TextRecognizer.unknownScriptConfidence) else {
            return input
        }
        let detected = try await self.input(in: TextRecognizer.addingMargin(image), languages: []).document
        let text = detected.paragraphs.flatMap(\.lines).map(\.text).joined()
        return isEmpty || CaptureScript.isMostlyCaseless(text) ? detected : input
    }

    private static func input(
        in source: CGImage, languages: [String]
    ) async throws -> (document: CaptureDocumentInput, confidence: Float) {
        let image = normalizedBackground(source)
        var request = RecognizeDocumentsRequest()
        request.textRecognitionOptions.useLanguageCorrection = true
        request.textRecognitionOptions.automaticallyDetectLanguage = languages.isEmpty
        request.textRecognitionOptions.recognitionLanguages = languages.map { Locale.Language(identifier: $0) }
        request.textRecognitionOptions.minimumTextHeightFraction = TextRecognizer.minimumTextHeightFraction(
            imageHeight: CGFloat(image.height))
        request.barcodeDetectionOptions.enabled = false
        let observations = try await request.perform(on: image)
        let confidence =
            observations.flatMap(\.document.text.lines).compactMap { $0.topCandidates(1).first?.confidence }.max() ?? 0
        var input = CaptureDocumentInput()
        for observation in observations { append(observation.document, to: &input) }
        // Keep the unexpanded grid separate from the union of recognized line boxes.
        // A single observation can span a whole row while being assigned to one cell.
        let tables = observations.flatMap { $0.document.tables }
        for (index, table) in tables.enumerated().prefix(8) {
            let original = input.tables[index]
            guard original.cells.count <= 256, table.rows.count <= 32 else { continue }
            let regions = table.rows.map { $0.map { $0.content.boundingRegion.boundingBox.cgRect } }
            guard CaptureGrid.needsRetry(original, cells: regions) else { continue }
            let cells = CaptureGrid.includingEdges(regions, of: original)
            guard let grid = CaptureGrid(image, cells: cells) else { continue }
            if let read = await recognizeGridResult(
                grid, languages: request.textRecognitionOptions.recognitionLanguages)
            {
                CaptureGrid.apply(
                    read.rows, cells: cells, sourceCells: regions, index: index, to: &input,
                    inkRuns: grid.inkRuns, glyphBoxes: grid.rows, compactHeaderColumns: read.compactHeaderColumns)
            }
            break  // At most one extra OCR request per selection, under the existing deadline.
        }
        // Rows of code the first request left out or misread. Reading several at once can miss one, so what a round
        // recovered earns a second.
        for _ in 1...2 {
            let before = input.paragraphs
            for block in CaptureCode.blocks(in: before.flatMap(\.lines)).prefix(2) {
                guard let repair = CaptureCodeRepair(block, in: source) else { continue }
                let request = retryTextRequest(
                    imageHeight: CGFloat(repair.image.height),
                    languages: request.textRecognitionOptions.recognitionLanguages)
                guard let read = try? await request.perform(on: repair.image) else { continue }
                input.paragraphs = repair.apply(read.compactMap(TextRecognizer.piece), to: input.paragraphs)
            }
            if input.paragraphs == before { break }
        }
        input = CaptureColumns.prepare(
            input, code: CaptureCode.blocks(in: input.paragraphs.flatMap(\.lines)).map(\.box))
        if let repair = CaptureCellRepair(input, in: image) {
            let request = retryTextRequest(
                imageHeight: CGFloat(repair.image.height),
                languages: request.textRecognitionOptions.recognitionLanguages)
            if let read = try? await request.perform(on: repair.image) {
                repair.apply(read.compactMap(TextRecognizer.piece), to: &input)
            }
        }
        return (CaptureMarker.restoringFirstNumber(CaptureCellRepair.restoringDigits(input)), confidence)
    }

    static func retryTextRequest(
        imageHeight: CGFloat, minimumBandHeight: CGFloat? = nil, languages: [Locale.Language]
    ) -> RecognizeTextRequest {
        var retry = RecognizeTextRequest()
        retry.recognitionLevel = .accurate
        retry.usesLanguageCorrection = false
        retry.recognitionLanguages = languages
        retry.automaticallyDetectsLanguage = languages.isEmpty
        if let minimumBandHeight, imageHeight > 0 {
            let bandFraction = Float(minimumBandHeight / imageHeight)
            if bandFraction < 1 / 32 {
                retry.minimumTextHeightFraction = TextRecognizer.minimumTextHeightFraction(imageHeight: imageHeight)
            }
        } else {
            retry.minimumTextHeightFraction = TextRecognizer.minimumTextHeightFraction(imageHeight: imageHeight)
        }
        return retry
    }

    @concurrent static func recognizeGrid(_ grid: CaptureGrid, languages: [Locale.Language]) async -> [[String]]? {
        await recognizeGridResult(grid, languages: languages)?.rows
    }

    @concurrent static func recognizeGridResult(
        _ grid: CaptureGrid, languages: [Locale.Language]
    ) async -> CaptureGrid.ReadResult? {
        let minimumBandHeight = grid.rows.compactMap { $0.first?.height }.min()
        let retry = retryTextRequest(
            imageHeight: CGFloat(grid.image.height), minimumBandHeight: minimumBandHeight, languages: languages)
        guard let observations = try? await retry.perform(on: grid.image) else { return nil }
        let pieces = observations.compactMap { observation -> RecognizedPiece? in
            guard let text = observation.topCandidates(1).first?.string else { return nil }
            return RecognizedPiece(text: text, box: observation.boundingBox.cgRect)
        }
        return grid.readResult(pieces)
    }

    /// Vision can merge neighboring columns on a dark document. Invert only
    /// predominantly dark pages, keeping pixel positions and source resolution.
    static func normalizedBackground(_ image: CGImage) -> CGImage {
        guard image.width <= 16_000_000 / max(1, image.height),
            let sample = CGContext(
                data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 16,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0),
            let pixels = sample.data?.assumingMemoryBound(to: UInt8.self)
        else { return image }
        sample.draw(image, in: CGRect(x: 0, y: 0, width: 16, height: 16))
        let dark = withExtendedLifetime(sample) { (0..<256).filter { pixels[$0] < 96 }.count }
        guard dark >= 230,
            let context = CGContext(
                data: nil, width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return image }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.draw(image, in: rect)
        context.setBlendMode(.difference)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(rect)
        return context.makeImage() ?? image
    }

    private static func paragraph(_ text: DocumentObservation.Container.Text, isTitle: Bool = false)
        -> CaptureDocumentInput.Paragraph
    {
        var lines = text.lines.compactMap(TextRecognizer.piece)
        if lines.isEmpty, !text.transcript.isEmpty {
            lines = [.init(text: text.transcript, box: text.boundingRegion.boundingBox.cgRect)]
        }
        return .init(
            lines: lines, box: text.boundingRegion.boundingBox.cgRect, isTitle: isTitle, transcript: text.transcript)
    }

    private static func append(_ container: DocumentObservation.Container, to input: inout CaptureDocumentInput) {
        input.paragraphs += container.paragraphs.map { paragraph($0) }
        if let title = container.title { input.paragraphs.append(paragraph(title, isTitle: true)) }
        if container.paragraphs.isEmpty, container.title == nil, container.lists.isEmpty, container.tables.isEmpty {
            input.paragraphs.append(paragraph(container.text))
        }
        input.lists += container.lists.map { list in
            .init(items: items(list, depth: 0), box: list.boundingRegion.boundingBox.cgRect)
        }
        input.tables += container.tables.map { table in
            .init(
                cells: table.rows.flatMap { row in
                    row.map { cell in
                        .init(
                            text: cell.content.text.transcript, rows: cell.rowRange, columns: cell.columnRange,
                            box: cell.content.text.lines.map { $0.boundingBox.cgRect }
                                .reduce(cell.content.boundingRegion.boundingBox.cgRect) { $0.union($1) })
                    }
                }, box: table.boundingRegion.boundingBox.cgRect)
        }
    }

    private static func items(_ list: DocumentObservation.Container.List, depth: Int) -> [CaptureDocumentInput.Item] {
        list.items.flatMap { item -> [CaptureDocumentInput.Item] in
            let kind: CaptureDocumentInput.Item.Marker
            switch item.markerType {
            case .decimal, .decorativeDecimal, .compositeDecimal, .lowercaseLatin, .uppercaseLatin: kind = .ordered
            default: kind = .unordered
            }
            // Vision can return the enclosing list again from an item's content. Only descend into
            // strictly smaller regions; otherwise that self-reference recurses indefinitely.
            let parent = item.content.boundingRegion.boundingBox.cgRect
            let nested =
                depth < 16
                ? item.content.lists.filter {
                    CaptureDocumentInput.isNestedRegion($0.boundingRegion.boundingBox.cgRect, in: parent)
                } : []
            // A parent transcript can include its nested items. Select only its own lines in that case.
            let own = item.content.paragraphs.flatMap(\.lines).filter { line in
                !nested.contains { $0.boundingRegion.boundingBox.cgRect.contains(line.boundingBox.cgRect.center) }
            }
            let text =
                nested.isEmpty
                ? item.itemString
                : CaptureDocumentInput.strippingMarker(
                    item.markerString,
                    from: CaptureDocument.join(own.compactMap { $0.topCandidates(1).first?.string }))
            let box =
                own.isEmpty
                ? item.content.boundingRegion.boundingBox.cgRect
                : own.map { $0.boundingBox.cgRect }.reduce(CGRect.null) { $0.union($1) }
            return [
                .init(
                    text: text, marker: item.markerString, kind: kind, box: box, depth: depth,
                    line: own.first.flatMap { line in
                        line.topCandidates(1).first.map {
                            RecognizedPiece(text: $0.string, box: line.boundingBox.cgRect)
                        }
                    } ?? RecognizedPiece(text: item.content.text.transcript, box: parent),
                    transcript: nested.isEmpty ? item.content.text.transcript : nil)
            ]
                + nested.flatMap { items($0, depth: depth + 1) }
        }
    }
}

extension CGRect {
    fileprivate var center: CGPoint { CGPoint(x: midX, y: midY) }
}
