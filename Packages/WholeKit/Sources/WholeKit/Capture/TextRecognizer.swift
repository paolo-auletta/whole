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
/// user's languages they're dropped, and whole lines read the same.
public enum TextRecognizer {
    /// The smallest text height read, in the image's pixels. Vision's default (1/32 of the image's height) drops body
    /// text in a tall selection: a 1,000 px tall capture would skip everything under 31 px.
    public static let minimumTextPixels: CGFloat = 8

    /// The pieces of text in `image`, each with its normalized box. Empty when there's no text.
    @concurrent public static func pieces(
        in image: CGImage, preferredLanguages: [String] = Locale.preferredLanguages
    ) async throws -> [RecognizedPiece] {
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        let languages = recognitionLanguages(
            preferred: preferredLanguages, supported: request.supportedRecognitionLanguages.map(\.maximalIdentifier))
        if languages.isEmpty {
            request.automaticallyDetectsLanguage = true
        } else {
            request.automaticallyDetectsLanguage = false
            request.recognitionLanguages = languages.map { Locale.Language(identifier: $0) }
        }
        request.minimumTextHeightFraction = minimumTextHeightFraction(imageHeight: CGFloat(image.height))
        let observations = try await request.perform(on: image)
        return observations.compactMap { observation in
            guard let text = observation.topCandidates(1).first?.string else { return nil }
            return RecognizedPiece(text: text, box: observation.boundingBox.cgRect)
        }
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
