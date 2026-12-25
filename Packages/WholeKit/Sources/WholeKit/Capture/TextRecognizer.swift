import CoreGraphics
import Foundation
import Vision

/// Reads the text in an image with Vision (`RecognizeTextRequest`): the accurate level, language correction on, in
/// the user's preferred languages that Vision reads (`recognitionLanguages`), or the language detected automatically
/// when it reads none of them, then put in reading order by `CapturedText.assemble`. Runs off the caller's actor
/// (`@concurrent`), so the app's main actor never waits on it.
///
/// Preferred languages rather than detection: a selection that cuts through a line leaves the bottoms of its glyphs
/// at the edge, and detection read those as another script (`A1١٦ ٥٦T` on an English page, measured); with the
/// user's languages they're dropped, and whole lines read the same. Only a selection that reads as empty, or as a few
/// characters Vision itself doubts, is tried again with detection, since that's what a page in a script outside the
/// user's languages looks like.
public enum TextRecognizer {
    /// Below this in every line, the page may be in another script: Japanese and Chinese read as English stay under
    /// it, and besides them only a code or a path on its own does.
    static let unknownScriptConfidence: Float = 0.3

    /// The margin a second attempt adds, in pixels: Vision can find nothing in one line cropped close to its letters.
    static let retryMargin = 60

    /// The smallest text height read, in the image's pixels. Vision's default (1/32 of the image's height) drops body
    /// text in a tall selection: a 1,000 px tall capture would skip everything under 31 px.
    public static let minimumTextPixels: CGFloat = 8

    /// The pieces of text in `image`, each with its normalized box. Empty when there's no text.
    @concurrent public static func pieces(
        in image: CGImage, preferredLanguages: [String] = Locale.preferredLanguages
    ) async throws -> [RecognizedPiece] {
        let languages = recognitionLanguages(
            preferred: preferredLanguages,
            supported: RecognizeTextRequest().supportedRecognitionLanguages.map(\.maximalIdentifier))
        let (pieces, confidence) = try await pieces(in: image, languages: languages)
        guard pieces.isEmpty || (!languages.isEmpty && confidence < unknownScriptConfidence) else { return pieces }
        let detected = try await self.pieces(in: addingMargin(image), languages: []).pieces
        return pieces.isEmpty || CaptureScript.isMostlyCaseless(detected.map(\.text).joined()) ? detected : pieces
    }

    private static func pieces(
        in image: CGImage, languages: [String]
    ) async throws -> (pieces: [RecognizedPiece], confidence: Float) {
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        if languages.isEmpty {
            request.automaticallyDetectsLanguage = true
        } else {
            request.automaticallyDetectsLanguage = false
            request.recognitionLanguages = languages.map { Locale.Language(identifier: $0) }
        }
        request.minimumTextHeightFraction = minimumTextHeightFraction(imageHeight: CGFloat(image.height))
        let observations = try await request.perform(on: image)
        return (
            observations.compactMap(piece),
            observations.compactMap { $0.topCandidates(1).first?.confidence }.max() ?? 0
        )
    }

    /// `image` with `retryMargin` around it in its corner's color.
    static func addingMargin(_ image: CGImage) -> CGImage {
        let width = image.width + 2 * retryMargin
        let height = image.height + 2 * retryMargin
        guard width <= 16_000_000 / height,
            let corner = image.cropping(to: CGRect(x: 0, y: 0, width: 1, height: 1)),
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return image }
        context.draw(corner, in: CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(image, in: CGRect(x: retryMargin, y: retryMargin, width: image.width, height: image.height))
        return context.makeImage() ?? image
    }

    /// An observation's best reading, with where its words start.
    static func piece(_ observation: RecognizedTextObservation) -> RecognizedPiece? {
        guard let candidate = observation.topCandidates(1).first else { return nil }
        let text = candidate.string
        var piece = RecognizedPiece(text: repairingTilde(text), box: observation.boundingBox.cgRect)
        guard piece.text.count == text.count else { return piece }
        for word in text.split(whereSeparator: \.isWhitespace) {
            // Any word without a position leaves the line to its own text and spaces.
            guard let box = candidate.boundingBox(for: word.startIndex..<word.endIndex) else {
                piece.words = []
                break
            }
            piece.words.append(.init(text: repairingTilde(String(word)), minX: box.boundingBox.cgRect.minX))
        }
        return piece
    }

    /// Vision reads a small `~` as `¿`. Spanish never writes that before a slash or between a letter and a digit.
    static func repairingTilde(_ text: String) -> String {
        guard text.contains("¿") else { return text }
        return text.replacingOccurrences(
            of: #"¿(?=/)|(?<=[A-Za-z0-9])¿(?=\d)"#, with: "~", options: .regularExpression)
    }

    /// The text in `image`, in reading order (`CapturedText.assemble`). Empty when there's none.
    @concurrent public static func text(
        in image: CGImage, preferredLanguages: [String] = Locale.preferredLanguages
    ) async throws -> String {
        CapturedText.assemble(try await pieces(in: image, preferredLanguages: preferredLanguages))
    }

    /// Default fallback copy: soft wraps joined, larger vertical gaps retained as paragraph breaks.
    @concurrent public static func cleanText(
        in image: CGImage, preferredLanguages: [String] = Locale.preferredLanguages
    ) async throws -> String {
        CapturedText.clean(try await pieces(in: image, preferredLanguages: preferredLanguages))
    }

    /// The languages to read, in the user's order: for each preferred language (`en-US`, `it-IT`, `zh-Hans-CN`),
    /// the first supported one with its language code (and its script, when the preference names one), each once.
    /// Empty when Vision reads none of them.
    static func recognitionLanguages(preferred: [String], supported: [String]) -> [String] {
        var result: [String] = []
        for identifier in preferred {
            // Maximalize so region-only tags like `zh-TW` / `zh-HK` resolve their script (`Hant`) before matching.
            let wanted = Locale.Language(identifier: Locale.Language(identifier: identifier).maximalIdentifier)
            let match = supported.first { candidate in
                let language = Locale.Language(identifier: candidate)
                guard language.languageCode == wanted.languageCode else { return false }
                guard let script = wanted.script, let candidateScript = language.script else { return true }
                return script == candidateScript
            }
            if let match, !result.contains(match) { result.append(match) }
        }
        return result
    }

    /// `minimumTextPixels` as a share of the image's height, never above Vision's default of 1/32.
    static func minimumTextHeightFraction(imageHeight: CGFloat) -> Float {
        guard imageHeight > 0 else { return 1 / 32 }
        return Float(min(minimumTextPixels / imageHeight, 1 / 32))
    }
}
