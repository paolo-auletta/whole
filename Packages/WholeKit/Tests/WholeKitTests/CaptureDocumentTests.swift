import CoreGraphics
import Foundation
import Synchronization
import Testing

@testable import WholeKit

@Suite struct CaptureDocumentTests {
    private func box(_ top: CGFloat, x: CGFloat = 0.1, height: CGFloat = 0.02) -> CGRect {
        CGRect(x: x, y: top - height, width: 0.7, height: height)
    }

    private func paragraph(_ text: String, top: CGFloat, height: CGFloat = 0.02, title: Bool = false)
        -> CaptureDocumentInput.Paragraph
    {
        var bounds = box(top, height: height)
        bounds.size.width = CaptureTypography.referenceWidth(text) / 16 * height * 0.7
        return .init(lines: [.init(text: text, box: bounds)], box: bounds, isTitle: title)
    }

    @Test func headingsRankDistinctSizesAndTitleAppearsOnce() {
        let title = paragraph("Title", top: 0.95, height: 0.04, title: true)
        let doc = CaptureDocument(
            .init(paragraphs: [
                paragraph("Third", top: 0.6, height: 0.026),
                paragraph("Body text with enough characters to establish the normal size of the document.", top: 0.5),
                title, paragraph("Title", top: 0.95, height: 0.04),
                paragraph("Second", top: 0.8, height: 0.032),
                paragraph("Another second", top: 0.7, height: 0.031),
            ]))
        #expect(
            doc.markdown
                == "# Title\n\n## Second\n\n## Another second\n\n### Third\n\nBody text with enough characters to establish the normal size of the document."
        )
        #expect(doc.text.hasPrefix("Title\n\nSecond\n\nAnother second"))
        #expect(doc.html.contains("<h3>Third</h3>"))
    }

    @Test func headingLevelsAreCappedAtThree() {
        let doc = CaptureDocument(
            .init(paragraphs: [
                paragraph("One", top: 0.95, height: 0.07), paragraph("Two", top: 0.85, height: 0.05),
                paragraph("Three", top: 0.75, height: 0.035), paragraph("Four", top: 0.65, height: 0.025),
                paragraph(String(repeating: "body ", count: 40), top: 0.5),
            ]))
        #expect(doc.markdown.contains("### Four"))
        #expect(!doc.markdown.contains("####"))
    }

    @Test func singleLargeLineIsNotAHeadingAndKeepsInternalSpaces() {
        for value in ["One sentence.", "let  value = 42", "Copy Text", "一行のテキスト"] {
            let doc = CaptureDocument(.init(paragraphs: [paragraph(value, top: 0.9, height: 0.2, title: true)]))
            #expect(doc.blocks == [.paragraph(value)])
            #expect(doc.text == value)
            #expect(!CaptureResult(document: doc).canToggle)
        }
    }

    @Test func longLargeParagraphIsNotAHeading() {
        let long = String(repeating: "large body text ", count: 12)
        let doc = CaptureDocument(
            .init(paragraphs: [
                paragraph(long, top: 0.9, height: 0.04), paragraph(String(repeating: "body ", count: 60), top: 0.7),
            ]))
        #expect(doc.blocks.first == .paragraph(long.trimmingCharacters(in: .whitespaces)))
    }

    @Test func weightedMedianDoesNotLetSeveralShortHeadingsOutvoteBody() {
        let doc = CaptureDocument(
            .init(paragraphs: [
                paragraph("A", top: 0.95, height: 0.04), paragraph("B", top: 0.85, height: 0.04),
                paragraph("C", top: 0.75, height: 0.04), paragraph("D", top: 0.65, height: 0.04),
                paragraph(
                    "A long enough body sentence defines the body size even among several short headings.", top: 0.5),
            ]))
        // Every letter here has the same width, so only their being headings says anything, not their levels.
        #expect(
            doc.blocks.prefix(4).allSatisfy { if case .heading = $0 { true } else { false } })
    }

    @Test func listParagraphsSupplyBodyHeightWithoutBecomingHeadingsOrDuplicates() {
        let item = paragraph(
            "• The list contains enough body text to establish the normal size of the document.", top: 0.8)
        let title = paragraph("Title", top: 0.95, height: 0.04, title: true)
        let doc = CaptureDocument(
            .init(
                paragraphs: [title, item],
                lists: [
                    .init(
                        items: [
                            .init(
                                text: String(item.lines[0].text.dropFirst(2)), marker: "•", kind: .unordered,
                                box: item.box)
                        ],
                        box: item.box)
                ]))
        #expect(
            doc.markdown
                == "# Title\n\n- The list contains enough body text to establish the normal size of the document.")
    }

    @Test func paragraphWrapsReuseSoftAndHardHyphenation() {
        let lines = ["An exam-", "ple by Jean-", "Paul about COVID-", "19."]
        let input = CaptureDocumentInput.Paragraph(
            lines: lines.enumerated().map { .init(text: $0.element, box: box(0.9 - CGFloat($0.offset) * 0.03)) },
            box: CGRect(x: 0.1, y: 0.7, width: 0.7, height: 0.2))
        #expect(CaptureDocument(.init(paragraphs: [input])).text == "An exam-ple by Jean-Paul about COVID-19.")
    }

    @Test func dedupesListAndTableParagraphsByRegionAndOrdersBeforeTrailingText() {
        let listBox = box(0.8)
        let tableBox = CGRect(x: 0.1, y: 0.4, width: 0.7, height: 0.15)
        let doc = CaptureDocument(
            .init(
                paragraphs: [
                    paragraph("After", top: 0.3), paragraph("Cell", top: 0.5), paragraph("• Item", top: 0.8),
                    paragraph("Before", top: 0.95), paragraph("Item", top: 0.9),
                ],
                lists: [.init(items: [.init(text: "Item", marker: "•", kind: .unordered, box: listBox)], box: listBox)],
                tables: [.init(cells: [.init(text: "Cell", rows: 0...0, columns: 0...0)], box: tableBox)]))
        #expect(doc.text == "Before\n\nItem\n\n• Item\n\nCell\n\nAfter")
    }

    @Test func aParagraphPartiallyOverlappingAListKeepsItsOtherLines() {
        let duplicate = RecognizedPiece(text: "- List item", box: box(0.8))
        let own = RecognizedPiece(text: "Separate paragraph", box: box(0.9))
        let doc = CaptureDocument(
            .init(
                paragraphs: [.init(lines: [own, duplicate], box: own.box.union(duplicate.box))],
                lists: [
                    .init(
                        items: [.init(text: "List item", marker: "-", kind: .unordered, box: duplicate.box)],
                        box: duplicate.box)
                ]))
        #expect(doc.text == "Separate paragraph\n\n- List item")
    }

    @Test func nestedListsKeepRecognizedMarkersInTextAndCanonicalMarkersInMarkdown() {
        let items: [CaptureDocumentInput.Item] = [
            .init(text: "Parent", marker: "a)", kind: .ordered, box: box(0.9)),
            .init(text: "Child", marker: "•", kind: .unordered, box: box(0.8, x: 0.15)),
            .init(text: "Grandchild", marker: "-", kind: .unordered, box: box(0.7, x: 0.2)),
            .init(text: "Another child", marker: "•", kind: .unordered, box: box(0.6, x: 0.15)),
            .init(text: "Sibling", marker: "b)", kind: .ordered, box: box(0.5)),
        ]
        let doc = CaptureDocument(.init(lists: [.init(items: items, box: box(0.9))]))
        #expect(doc.text == "a) Parent\n  • Child\n    - Grandchild\n  • Another child\nb) Sibling")
        #expect(doc.markdown == "1. Parent\n   - Child\n     - Grandchild\n   - Another child\n2. Sibling")
        #expect(
            doc.html
                == "<meta charset=\"utf-8\">\n<ol><li>Parent<ul><li>Child<ul><li>Grandchild</li></ul></li><li>Another child</li></ul></li><li>Sibling</li></ol>"
        )
    }

    @Test func explicitContainerDepthWorksWithoutVisibleIndentation() {
        let doc = CaptureDocument(
            .init(lists: [
                .init(
                    items: [
                        .init(text: "Parent", marker: "-", kind: .unordered, box: box(0.9)),
                        .init(text: "Child", marker: "1.", kind: .ordered, box: box(0.8), depth: 1),
                        .init(text: "Sibling", marker: "-", kind: .unordered, box: box(0.7)),
                    ], box: box(0.9))
            ]))
        #expect(doc.markdown == "- Parent\n  1. Child\n- Sibling")
    }

    @Test func tableSpansAreEmptyAndLiteralPipesAndHTMLAreEscaped() {
        let merged = CaptureDocumentInput.Cell(text: "Merged", rows: 1...2, columns: 0...1)
        let doc = CaptureDocument(
            .init(tables: [
                .init(
                    cells: [
                        .init(text: "A | B", rows: 0...0, columns: 0...0),
                        .init(text: "<C>", rows: 0...0, columns: 1...1),
                        merged, merged, merged,
                    ], box: box(0.9))
            ]))
        #expect(doc.text == "A | B\t<C>\nMerged\t")
        #expect(doc.markdown == "| A \\| B | \\<C> |\n| --- | --- |\n| Merged |  |")
        #expect(
            doc.html
                == "<meta charset=\"utf-8\">\n<table><thead><tr><th>A | B</th><th>&lt;C&gt;</th></tr></thead><tbody><tr><td>Merged</td><td></td></tr></tbody></table>"
        )
    }

    @Test(arguments: [
        "# title", "- text", "+ text", "1. text", "2) text", "---", "===", "> quote", "```", "[link](url)", "*em*",
        "~~gone~~", "<script>", "&copy;",
    ])
    func literalSyntaxDoesNotBecomeMarkdown(_ value: String) throws {
        let doc = CaptureDocument(blocks: [.paragraph(value)])
        #expect(doc.text == value)
        #expect(doc.markdown != value)
        #expect(String(try AttributedString(markdown: doc.markdown).characters) == value)
        #expect(!doc.html.contains("<script>"))
    }

    @Test func headingsKeepLiteralClosingHashes() throws {
        let doc = CaptureDocument(blocks: [.heading(level: 2, text: "Title ##")])
        #expect(doc.markdown == "## Title \\#\\#")
        #expect(doc.html == "<meta charset=\"utf-8\">\n<h2>Title ##</h2>")
        #expect(String(try AttributedString(markdown: doc.markdown).characters) == "Title ##")
    }

    @Test func listMarkerWhitespaceIsNormalized() {
        let doc = CaptureDocument(blocks: [.list(.init(ordered: false, items: [.init(text: "Item", marker: "• ")]))])
        #expect(doc.text == "• Item")
    }

    @Test func htmlIsEscapedInEveryBlock() {
        let raw = "<img src=\"x\" onerror='bad'>&"
        let escaped = "&lt;img src=&quot;x&quot; onerror=&#39;bad&#39;&gt;&amp;"
        let doc = CaptureDocument(blocks: [
            .heading(level: 1, text: raw), .paragraph(raw),
            .list(.init(ordered: false, items: [.init(text: raw, marker: "•")])), .table([[raw]]),
        ])
        #expect(!doc.html.contains(raw))
        #expect(doc.html.components(separatedBy: escaped).count == 5)
    }

    @Test func nestedRegionsRejectTheEnclosingListAndSelfReferences() {
        let parent = CGRect(x: 0.1, y: 0.2, width: 0.8, height: 0.6)
        #expect(!CaptureDocumentInput.isNestedRegion(parent, in: parent))
        #expect(!CaptureDocumentInput.isNestedRegion(parent.insetBy(dx: -0.1, dy: -0.1), in: parent))
        #expect(CaptureDocumentInput.isNestedRegion(CGRect(x: 0.2, y: 0.3, width: 0.6, height: 0.2), in: parent))
    }

    @Test func emptyInputHasNoMarkdownButton() {
        let doc = CaptureDocument(CaptureDocumentInput())
        #expect(doc.text.isEmpty)
        #expect(doc.markdown.isEmpty)
        #expect(!CaptureResult(document: doc).canToggle)
    }
}

@Suite struct CaptureRecognizerFallbackTests {
    enum Failure: Error { case expected }

    /// A controllable recognizer/clock suspension. Completion is latched so scheduling order cannot lose a signal.
    actor Gate {
        private var open = false
        private var waiters: [CheckedContinuation<Void, Never>] = []
        func wait() async {
            if open { return }
            await withCheckedContinuation { waiters.append($0) }
        }
        func release() {
            open = true
            let waiting = waiters
            waiters.removeAll()
            for waiter in waiting { waiter.resume() }
        }
    }

    @Test func successfulDocumentDoesNotCallTextRecognizer() async throws {
        let calls = Mutex(0)
        let capture = CaptureRecognizer(
            document: { CaptureDocument(blocks: [.heading(level: 1, text: "Title")]) },
            text: {
                calls.withLock { $0 += 1 }; return CaptureTestLines.pieces("Fallback")
            })
        let result = try await capture.recognize()
        #expect(result.canToggle)
        #expect(result.copied == "Title")
        #expect(calls.withLock { $0 } == 0)
    }

    @Test func failureFallsBackImmediatelyWithoutWaitingForTimeout() async throws {
        let gate = Gate()
        let capture = CaptureRecognizer(
            document: { throw Failure.expected }, text: { CaptureTestLines.pieces("old\ntext") },
            wait: { await gate.wait() })
        let result = try await capture.recognize()
        #expect(result.copied == "old\ntext")
        #expect(!result.canToggle)
        await gate.release()
    }

    @Test(arguments: ["", " \n\t"]) func emptyDocumentFallsBack(_ text: String) async throws {
        let result = try await CaptureRecognizer(
            document: { CaptureDocument(blocks: [.paragraph(text)]) }, text: { CaptureTestLines.pieces("Original") }
        ).recognize()
        #expect(result == CaptureResult(text: "Original"))
    }

    @Test func timeoutReturnsWhileDocumentContinuesAndLateCompletionDoesNotChangeResult() async throws {
        let document = Gate()
        let finished = Gate()
        let result = try await CaptureRecognizer(
            document: {
                await document.wait()
                #expect(!Task.isCancelled)
                await finished.release()
                return CaptureDocument(blocks: [.heading(level: 1, text: "Late")])
            }, text: { CaptureTestLines.pieces("Old\nlines") }, wait: {}
        ).recognize()
        #expect(result == CaptureResult(text: "Old lines"))
        await document.release()
        await finished.wait()
        #expect(result.copied == "Old lines")
        #expect(!result.canToggle)
    }

    @Test func fallbackErrorPropagates() async {
        do {
            _ = try await CaptureRecognizer(
                document: { throw Failure.expected }, text: { throw Failure.expected }
            ).recognize()
            Issue.record("Expected recognition error")
        } catch { #expect(error is Failure) }
    }

    @Test func cancellationReturnsWithoutWaitingForDocumentOrClock() async {
        let document = Gate()
        let clock = Gate()
        let task = Task {
            try await CaptureRecognizer(
                document: {
                    await document.wait(); return CaptureDocument(blocks: [])
                },
                text: {
                    Issue.record("Cancelled capture must not start fallback"); return CaptureTestLines.pieces("")
                },
                wait: { await clock.wait() }
            ).recognize()
        }
        // Cancellation is also valid before registration of the continuation.
        task.cancel()
        do { _ = try await task.value; Issue.record("Expected cancellation") } catch {
            #expect(error is CancellationError)
        }
        await document.release()
        await clock.release()
    }
}
