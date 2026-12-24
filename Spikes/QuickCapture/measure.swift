import AppKit
import CoreText
import Vision
import WebKit

let round7Names = [
    "two-prose-columns-banner", "two-column-excerpt", "git-commands", "toc-wrapped-link",
    "sparse-deployment-table", "server-logs", "grouped-header-table", "list-with-table", "bullet-with-substeps",
]
let round8To20Names = [
    "middle-spanning-log", "sparse-table-right-aligned", "two-column-compact-sidebar",
    "three-lines-separate-inset-command", "commands-final-dot", "paragraph-wrapped-leading-lowercase",
    "toc-link-gap-2", "toc-link-gap-4", "tail-table-belongs-to-step", "nested-lists-with-continuations",
    "docker-npm", "identifier-prose", "steps-table-inner", "repeated-section-header", "lists-sidebar", "toc-node",
    "mixed-install-commands", "punctuated-repeated-commands", "list-side-table",
    "wrapped-inline-path-and-comparison", "centered-table-section-heading",
    "short-list-side-table", "right-sidebar-steps-and-table", "version-comparisons", "wrapped-cli-option-prefix",
    "nested-wide-indent-table", "quoted-shell-pipelines", "wrapped-prose-dashes",
    "wrapped-bare-cli-options", "wrapped-prose-compound-dashes", "wrapped-prose-ui-pipe",
    "wrapped-infinitive-dashes-and-pipes", "wrapped-common-cli-flags",
    "prose-above-pipeline", "opening-line-ui-pipe",
    "wrapped-ui-pair-pipes", "multi-stage-pipelines", "predicate-set-dashes",
    "pipeline-lowercase-followup", "declarative-coordinated-dashes", "quoted-ui-pipe-prose",
    "serial-comma-prose-dashes", "quoted-pipelines-and-choices",
    "filename-ui-choice-pipes", "uppercase-continuation-pipes",
    "proportional-shell-pipelines", "short-filename-choices", "multiline-markdown-delimiters",
    "quoted-flag-pipes-and-choices", "attached-redirect-and-key-flags", "empty-flag-and-quoted-redirect",
]

@MainActor func render(_ url: URL, name: String, wide: Bool, output: URL) async throws -> CGImage {
    let navigation = ["docs-nav", "toc-right", "install"].contains(name)
    let width: CGFloat =
        round7Names.contains(name)
        ? 820
        : round8To20Names.contains(name) ? 840 : navigation ? 1100 : wide ? 900 : 760
    let height: CGFloat =
        round7Names.contains(name)
        ? 440
        : round8To20Names.contains(name) || name.hasPrefix("r6-")
            ? 600 : navigation ? 900 : wide ? 825 : name == "original" ? 1100 : 1400
    let web = WKWebView(frame: NSRect(x: 0, y: 0, width: width, height: height))
    web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    while web.isLoading { try await Task.sleep(for: .milliseconds(50)) }
    try await Task.sleep(for: .milliseconds(400))
    let config = WKSnapshotConfiguration()
    config.snapshotWidth = NSNumber(value: Double(width * 2))
    let image = try await web.takeSnapshot(configuration: config)
    var rect = NSRect(origin: .zero, size: image.size)
    let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil)!
    try NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])!.write(
        to: output.appendingPathComponent(name + ".png"))
    return cg
}

@main struct Run {
    static func main() async throws {
        guard CommandLine.arguments.count == 3 else {
            fatalError("Usage: measure <HTML directory> <output directory>")
        }
        let input = URL(fileURLWithPath: CommandLine.arguments[1])
        let output = URL(fileURLWithPath: CommandLine.arguments[2])
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        var pages: [[String: Any]] = []
        let names = [
            "original", "georgia", "readme", "two-column", "aligned-columns",
            "install-guide", "wrapped-table", "mixed-font", "word-preservation",
            "short-parents", "variable-indent", "childless-step", "lettered-substeps",
            "install-heading-break", "wrapped-bullets", "chat-six-messages", "short-columns",
            "argument-table", "command-lines", "proportional-headings",
        ]
        let wideNames = [
            "redis-commands", "newsletter", "newsletter-tight", "article-sidebar", "install-sidebar", "checklist",
            "split-bullet", "list-split", "assignments", "command-lines-wide",
            "newsletter-sections", "left-docs-nav", "numbered-substeps", "wrapped-heading", "wrapped-heading-wide",
            "inset-commands", "inset-commands-zero", "inset-commands-eight", "inset-commands-twenty-four",
            "docs-nav", "toc-right", "install",
            "r6-commands", "r6-continuations", "r6-htmlblocks", "r6-hyphens", "r6-listoverlap", "r6-mediumtoc",
            "r6-repeatedheaders", "r6-shortdocs", "r6-steps", "r6-terminal", "r6-hyphenated-article",
            "r6-hyphenated-visible", "r6-long-steps", "r6-short-two-column", "r6-steps-with-prose", "r6-wrapped-options",
        ]
        for name in names + wideNames + round7Names + round8To20Names {
            let source = name == "command-lines-wide" ? "command-lines" : name
            let url = input.appendingPathComponent(source + ".html")
            let image = try await render(url, name: name, wide: wideNames.contains(name), output: output)
            var request = RecognizeDocumentsRequest()
            request.textRecognitionOptions.useLanguageCorrection = true
            request.textRecognitionOptions.automaticallyDetectLanguage = false
            request.textRecognitionOptions.recognitionLanguages = [Locale.Language(identifier: "en-Latn-US")]
            request.textRecognitionOptions.minimumTextHeightFraction = Float(
                min(8.0 / Double(image.height), 1.0 / 32.0))
            request.barcodeDetectionOptions.enabled = false
            let docs = try await request.perform(on: image)
            var paragraphs: [[String: Any]] = []
            for doc in docs {
                let container = doc.document
                let regions =
                    container.lists.map { $0.boundingRegion.boundingBox.cgRect }
                    + container.tables.map { $0.boundingRegion.boundingBox.cgRect }
                for paragraph in container.paragraphs {
                    let lines: [[String: Any]] = paragraph.lines.compactMap { line in
                        guard let text = line.topCandidates(1).first?.string else { return nil }
                        let b = line.boundingBox.cgRect
                        let normalized = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                        let font = CTFontCreateWithName("Helvetica" as CFString, 16, nil)
                        let reference = CTLineCreateWithAttributedString(
                            NSAttributedString(
                                string: normalized,
                                attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]))
                        let referenceWidth = CTLineGetTypographicBounds(reference, nil, nil, nil)
                        return [
                            "referenceWidth": referenceWidth, "text": text, "x": b.minX, "y": b.minY, "width": b.width,
                            "height": b.height,
                        ]
                    }
                    let isStructure = regions.contains {
                        $0.contains(
                            CGPoint(
                                x: paragraph.boundingRegion.boundingBox.cgRect.midX,
                                y: paragraph.boundingRegion.boundingBox.cgRect.midY))
                    }
                    paragraphs.append(["text": paragraph.transcript, "lines": lines, "structure": isStructure])
                }
            }
            pages.append(["name": name, "paragraphs": paragraphs])
        }
        try JSONSerialization.data(withJSONObject: pages, options: [.prettyPrinted, .sortedKeys]).write(
            to: output.appendingPathComponent("measurements.json"))
    }
}
