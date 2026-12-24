import CoreGraphics
import Foundation
import Synchronization
import Testing

@testable import WholeKit

@Suite struct CaptureMeasuredHeadingTests {
    struct Page: Decodable {
        var name: String
        var paragraphs: [Paragraph]
    }
    struct Paragraph: Decodable {
        var text: String
        var level: Int
        var structure: Bool
        var lines: [Line]
    }
    struct Line: Decodable {
        var text: String
        var x: CGFloat
        var y: CGFloat
        var width: CGFloat
        var height: CGFloat
        var piece: RecognizedPiece { .init(text: text, box: .init(x: x, y: y, width: width, height: height)) }
    }

    @Test func proportionalHeadingsSurviveShortGlyphBoxes() throws {
        let url = try #require(
            Bundle.module.url(forResource: "CaptureHeadingGeometry", withExtension: "json", subdirectory: "Fixtures"))
        let pages = try JSONDecoder().decode([Page].self, from: Data(contentsOf: url))
        #expect(pages.map(\.name) == ["original", "georgia", "readme", "supplied"])
        for page in pages {
            // Preserve Vision's structural regions as well as its duplicate paragraphs.
            var input = CaptureDocumentInput(
                paragraphs: page.paragraphs.map {
                    let lines = $0.lines.map(\.piece)
                    return .init(
                        lines: lines, box: lines.map(\.box).reduce(CGRect.null) { $0.union($1) }, isTitle: $0.level == 1
                    )
                })
            input.lists = page.paragraphs.filter(\.structure).map {
                let lines = $0.lines.map(\.piece)
                let box = lines.map(\.box).reduce(CGRect.null) { $0.union($1) }
                return .init(items: [.init(text: $0.text, marker: "", kind: .unordered, box: box)], box: box)
            }
            let document = CaptureDocument(input)
            let headings = document.blocks.compactMap { block -> String? in
                guard case .heading(let level, let text) = block else { return nil }
                return "\(level):\(text)"
            }
            #expect(
                headings == ["1:Getting Started with Whole", "2:Installation", "3:Requirements", "2:Comparison"],
                "\(page.name)")
        }
    }
}

@Suite struct CaptureMinimalMarkdownTests {
    @Test(arguments: [
        "Q&A", "snake_case", "a < b", "x > 3", "5 * 3", #"C:\Users"#, "https://x.com/a_b_c", "a | b", "[label]", "a*b",
        "cost ~ 3", "#include",
    ])
    func ordinaryTextIsUnchangedAndHasNoButton(_ value: String) throws {
        let document = CaptureDocument(blocks: [.paragraph(value)])
        #expect(document.markdown == value)
        #expect(String(try AttributedString(markdown: document.markdown).characters) == value)
        #expect(!CaptureResult(document: document).canToggle)
    }

    @Test(arguments: [
        "&copy;", "&#123;", "&#x1F;", "<b>hi</b>", "<https://example.com>", "<!DOCTYPE html>", "<?xml>", "*word*",
        "a**word**b", "_word_", "[word](url)", "[word][ref]", #"\*"#, #"\_word_"#, "`code`", "> quote", "* item", "***",
        "~~gone~~", "[reference]: url",
    ])
    func activeSyntaxStillRendersLiterally(_ value: String) throws {
        let document = CaptureDocument(blocks: [.paragraph(value)])
        #expect(document.markdown != value)
        // Foundation's CommonMark parser doesn't enable GFM strikethrough, but still verifies its escaped text.
        #expect(String(try AttributedString(markdown: document.markdown).characters) == value)
    }

    @Test(arguments: [
        "echo \"_first line\nsecond line_\"",
        "echo \"*first line\nsecond line*\"",
        "echo \"**first line\nsecond line**\"",
        "a *\nb*",
        "a _\nb_",
        "see [first line\nsecond line](url)",
        "![alt\ntext](url)",
        "[first\nsecond]: https://example.com",
        "foo <!-- first\n2 < 3 --> bar",
        "foo <?first\n2 < 3 ?> bar",
        "foo <![CDATA[ 2 < 3\n4 > 1 ]]> bar",
        "foo <span title=\"2 < 3\"\n>hi</span>",
        "foo <span title=\nclass=\"unit\">hello</span>",
        "foo <span title=\"a\nb\">hello</span>",
        "first line\n--",
    ])
    func multilineActiveSyntaxStaysLiteralAcrossHardBreaks(_ value: String) throws {
        let document = CaptureDocument(blocks: [.paragraph(value)])
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .full)
        let parsed = try AttributedString(markdown: document.markdown, options: options)
        #expect(String(parsed.characters) == value)
        #expect(
            !parsed.runs.contains { run in
                guard run.link != nil else { return false }
                let text = String(parsed[run.range].characters)
                return text.contains("first") || text.contains("alt")
            })
        #expect(
            !parsed.runs.contains {
                guard let intent = $0.inlinePresentationIntent else { return false }
                return intent.contains(.emphasized) || intent.contains(.stronglyEmphasized)
                    || intent.contains(.strikethrough)
            })
        #expect(
            !parsed.runs.contains {
                $0.presentationIntent?.components.contains {
                    if case .header = $0.kind { return true }
                    return false
                } == true
            })
    }

    @Test func multilineStrikethroughAndTableCellEmphasisAreEscaped() throws {
        let strike = CaptureDocument(blocks: [.paragraph("echo \"~~first line\nsecond line~~\"")])
        #expect(strike.markdown == "echo \"\\~\\~first line\\\nsecond line\\~\\~\"")
        let table = CaptureDocument(blocks: [
            .table([["Header"], ["_first line\nsecond line_"], ["foo <!-- first\n2 < 3 --> bar"]])
        ])
        #expect(
            table.markdown
                == "| Header |\n| --- |\n| \\_first line<br>second line\\_ |\n| foo \\<!-- first<br>2 < 3 --> bar |")
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .full)
        let parsed = try AttributedString(markdown: table.markdown, options: options)
        #expect(String(parsed.characters).contains("_first line<br>second line_"))
        #expect(String(parsed.characters).contains("foo <!-- first<br>2 < 3 --> bar"))
        #expect(
            !parsed.runs.contains {
                guard let intent = $0.inlinePresentationIntent else { return false }
                return intent.contains(.emphasized) || intent.contains(.stronglyEmphasized)
            })
    }

    @Test func adversarialMultilineMarkdownRoundTripsLiterallyAcrossBlocks() throws {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .full)
        let paragraphCases = [
            "echo \"***a**b\nc*\"",
            "echo \"_a*b\nc_d*\"",
            "a_\n_b",
            "foo\\\nbar",
            "foo\\\\\nbar",
            "foo\\\\\\\nbar",
            "[a]: https://a.example\n[b\nc]: https://b.example",
            "   [first\nsecond]:\nhttps://example.com",
            "foo <!--> bar\nbaz",
            "foo <!---> bar\nbaz",
            "foo <a href=\n\"https://example.com\">link</a>",
            "first line\n===",
            "first line\n - - -",
            "foo\n> quote\n1. item\n# heading\n~~~",
            "foo &copy; &amp; &#123;\nbar &lt;",
            "keep *️⃣start*️⃣ in view",
            "#️⃣ heading",
            "keep _\u{0300}a_\u{0300} here",
        ]
        for value in paragraphCases {
            let document = CaptureDocument(blocks: [.paragraph(value)])
            let parsed = try AttributedString(markdown: document.markdown, options: options)
            let expected = value.components(separatedBy: "\n").map {
                $0.replacingOccurrences(of: #"^[ \t]+"#, with: "", options: .regularExpression)
            }.joined(separator: "\n")
            #expect(String(parsed.characters) == expected, "paragraph mismatch for \(value.debugDescription)")
            #expect(
                !parsed.runs.contains { run in
                    guard let inline = run.inlinePresentationIntent else { return false }
                    return !inline.intersection([
                        .emphasized, .stronglyEmphasized, .strikethrough, .code, .inlineHTML, .blockHTML,
                    ]).isEmpty
                },
                "unexpected inline intent for \(value.debugDescription)")
        }

        let listCases = [
            "[ ] todo item",
            "[x] done item",
            "foo <span title=\nclass=\"unit\">hello</span>",
            "_first\nsecond_",
            "first\n--",
        ]
        for value in listCases {
            let document = CaptureDocument(blocks: [
                .list(.init(ordered: false, items: [.init(text: value, marker: "-")]))
            ])
            let parsed = try AttributedString(markdown: document.markdown, options: options)
            #expect(String(parsed.characters) == value, "list mismatch for \(value.debugDescription)")
            #expect(
                !parsed.runs.contains { run in
                    guard let inline = run.inlinePresentationIntent else { return false }
                    return !inline.intersection([
                        .emphasized, .stronglyEmphasized, .strikethrough, .code, .inlineHTML, .blockHTML,
                    ]).isEmpty
                },
                "unexpected list inline intent for \(value.debugDescription)")
        }

        let headingCases = [
            "Title ###", "###", "Title *em* _u_", "Title <span title=\"2 < 3\">hi</span>", "Title <!-- c -->",
        ]
        for value in headingCases {
            let document = CaptureDocument(blocks: [.heading(level: 2, text: value)])
            let parsed = try AttributedString(markdown: document.markdown, options: options)
            #expect(String(parsed.characters) == value, "heading mismatch for \(value.debugDescription)")
            #expect(
                !parsed.runs.contains { run in
                    guard let inline = run.inlinePresentationIntent else { return false }
                    return !inline.intersection([
                        .emphasized, .stronglyEmphasized, .strikethrough, .code, .inlineHTML, .blockHTML,
                    ]).isEmpty
                },
                "unexpected heading inline intent for \(value.debugDescription)")
        }

        let tableCases = [
            "foo\\",
            "a <br> b",
            "foo <span title=\nclass=\"unit\">hi</span>",
            "foo <!-- first\n2 < 3 --> bar",
            "[first\nsecond](url)",
            "keep *️⃣start*️⃣ in view",
        ]
        for value in tableCases {
            let document = CaptureDocument(blocks: [.table([["Header"], [value]])])
            let parsed = try AttributedString(markdown: document.markdown, options: options)
            let expected = "Header" + value.replacingOccurrences(of: "\n", with: "<br>")
            #expect(String(parsed.characters) == expected, "table mismatch for \(value.debugDescription)")
            #expect(
                !parsed.runs.contains { run in
                    guard let inline = run.inlinePresentationIntent else { return false }
                    if !inline.intersection([.emphasized, .stronglyEmphasized, .strikethrough, .code, .blockHTML])
                        .isEmpty
                    {
                        return true
                    }
                    return inline.contains(.inlineHTML)
                        && !String(parsed[run.range].characters).replacingOccurrences(of: "<br>", with: "").isEmpty
                },
                "unexpected table inline intent for \(value.debugDescription)")
        }

        let plainMultilineCell = CaptureDocument(blocks: [.table([["Header"], ["snake_case\n\nQ&A"]])])
        #expect(plainMultilineCell.markdown == "| Header |\n| --- |\n| snake_case<br><br>Q&A |")
    }

    @Test func cellRegionsDedupeRowsOutsideVisionsTableOutline() {
        let cellBox = CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.02)
        let document = CaptureDocument(
            .init(
                paragraphs: [
                    .init(lines: [.init(text: "Last row", box: cellBox)], box: cellBox)
                ],
                tables: [
                    .init(
                        cells: [
                            .init(text: "Key", rows: 0...0, columns: 0...0),
                            .init(text: "Value", rows: 0...0, columns: 1...1),
                            .init(text: "Last row", rows: 1...1, columns: 0...0, box: cellBox),
                            .init(text: "Present", rows: 1...1, columns: 1...1),
                        ],
                        box: CGRect(x: 0.1, y: 0.3, width: 0.3, height: 0.2))
                ]))
        #expect(document.blocks == [.table([["Key", "Value"], ["Last row", "Present"]])])
    }

    @Test func pipesAreEscapedOnlyInsideTableCells() {
        let document = CaptureDocument(blocks: [
            .paragraph("Q&A | snake_case"), .table([["A | B", "x > 3"], ["a < b", "Q&A"]]),
        ])
        #expect(document.markdown == "Q&A | snake_case\n\n| A \\| B | x > 3 |\n| --- | --- |\n| a < b | Q&A |")
    }

    @Test func orderedListsKeepTheirFirstRecognizedNumberInBothFormats() throws {
        let child = CaptureDocument.CaptureList(ordered: true, items: [.init(text: "Nested", marker: "7)")])
        let document = CaptureDocument(blocks: [
            .list(
                .init(
                    ordered: true,
                    items: [
                        .init(text: "Third", marker: "3.", children: [child]), .init(text: "Fourth", marker: "4."),
                    ]))
        ])
        #expect(document.markdown == "3. Third\n\n   7. Nested\n4. Fourth")
        #expect(document.html.contains("<ol start=\"3\"><li>Third<ol start=\"7\">"))
        let parsed = try AttributedString(markdown: document.markdown)
        #expect(String(parsed.characters) == "ThirdNestedFourth")
    }

    @Test func htmlDeclaresUTF8BeforeNonASCIIContent() throws {
        let document = CaptureDocument(blocks: [.heading(level: 1, text: "L’été — café"), .paragraph("’ é — 中文")])
        #expect(document.html == "<meta charset=\"utf-8\">\n<h1>L’été — café</h1>\n<p>’ é — 中文</p>")
        var result = CaptureResult(document: document)
        result.toggle()
        let data = try #require(result.copiedHTML?.data(using: .utf8))
        #expect(String(data: data, encoding: .utf8) == document.html)
    }
}

@Suite struct CaptureFallbackParagraphTests {
    private func piece(_ text: String, top: CGFloat, x: CGFloat = 0.1) -> RecognizedPiece {
        .init(text: text, box: .init(x: x, y: top - 0.02, width: 0.3, height: 0.02))
    }

    @Test func joinsSoftWrapsAndPreservesOnlyClearlyLargerGaps() {
        let pieces = [
            piece("Second para-", top: 0.7), piece("An exam-", top: 0.9),
            piece("graph.", top: 0.67), piece("ple with words.", top: 0.87),
        ]
        #expect(CapturedText.clean(pieces) == "An exam-ple with words.\n\nSecond para-graph.")
        #expect(CapturedText.assemble(pieces) == "An exam-\nple with words.\nSecond para-\ngraph.")
    }

    @Test func groupsFragmentsOnOneLineBeforeJoiningWraps() {
        #expect(
            CapturedText.clean([piece("Hello", top: 0.9), piece("world", top: 0.9, x: 0.5), piece("again", top: 0.87)])
                == "Hello world\nagain")
        #expect(CapturedText.clean([piece("let  value = 42", top: 0.9)]) == "let  value = 42")
        #expect(CapturedText.clean([]).isEmpty)
    }

    @Test func aLineOnlyRecognizerKeepsExistingParagraphsAndHandlesCRLF() {
        #expect(CapturedText.joiningParagraphs("an exam-\r\nple\r\n\r\nJean-\r\nPaul") == "an exam-ple\n\nJean-Paul")
        #expect(CapturedText.joiningParagraphs("one\ntwo") == "one two")
        #expect(CapturedText.joiningParagraphs("let  value = 42") == "let  value = 42")
    }
}

@Suite struct CaptureSharedWarmupTests {
    typealias Gate = CaptureRecognizerFallbackTests.Gate

    @Test func aLaterCaptureSkipsBothDocumentRequestAndTimeoutUntilWarmupFinishes() async throws {
        let warmup = CaptureDocumentWarmup()
        let started = Gate()
        let finish = Gate()
        let deadline = Gate()
        let documentCalls = Mutex(0)
        let clockCalls = Mutex(0)
        let recognizer = CaptureRecognizer(
            document: {
                documentCalls.withLock { $0 += 1 }
                await started.release()
                await finish.wait()
                return CaptureDocument(blocks: [.heading(level: 1, text: "Document")])
            }, text: { CaptureTestLines.pieces("soft\nwraps") }, warmup: warmup,
            wait: {
                clockCalls.withLock { $0 += 1 }
                await deadline.wait()
            })
        let first = Task { try await recognizer.recognize() }
        await started.wait()
        await deadline.release()
        #expect(try await first.value == CaptureResult(text: "soft\nwraps"))
        #expect(warmup.isRunning)
        let next = CaptureRecognizer(
            document: {
                documentCalls.withLock { $0 += 1 }
                return CaptureDocument(blocks: [.heading(level: 1, text: "Later")])
            }, text: { CaptureTestLines.pieces("next\ncapture") }, warmup: warmup,
            wait: {
                clockCalls.withLock { $0 += 1 }
            })
        #expect(try await next.recognize() == CaptureResult(text: "next\ncapture"))
        #expect(documentCalls.withLock { $0 } == 1)
        #expect(clockCalls.withLock { $0 } == 1)
        await finish.release()
        #expect(await eventually { !warmup.isRunning })
        let third = try await CaptureRecognizer(
            document: {
                documentCalls.withLock { $0 += 1 }
                return CaptureDocument(blocks: [.heading(level: 1, text: "Warm")])
            }, text: { CaptureTestLines.pieces("Fallback") }, warmup: warmup
        ).recognize()
        #expect(third.original == "Warm")
        #expect(third.canToggle)
        #expect(documentCalls.withLock { $0 } == 2)
    }

    @Test func failureReleasesOwnershipForTheNextCapture() async throws {
        let warmup = CaptureDocumentWarmup()
        let first = CaptureRecognizer(
            document: { throw CaptureRecognizerFallbackTests.Failure.expected },
            text: { CaptureTestLines.pieces("first") }, warmup: warmup)
        _ = try await first.recognize()
        #expect(!warmup.isRunning)
        let next = try await CaptureRecognizer(
            document: { CaptureDocument(blocks: [.heading(level: 1, text: "Next")]) },
            text: { CaptureTestLines.pieces("fallback") }, warmup: warmup
        ).recognize()
        #expect(next.original == "Next")
    }

    @Test func cancellationAfterRecognitionStartsStillKeepsOneWarmupOwner() async {
        let warmup = CaptureDocumentWarmup()
        let started = Gate()
        let finish = Gate()
        let task = Task {
            try await CaptureRecognizer(
                document: {
                    await started.release()
                    await finish.wait()
                    return CaptureDocument(blocks: [])
                }, text: { CaptureTestLines.pieces("fallback") }, warmup: warmup
            ).recognize()
        }
        await started.wait()
        task.cancel()
        do { _ = try await task.value; Issue.record("Expected cancellation") } catch {
            #expect(error is CancellationError)
        }
        #expect(warmup.isRunning)
        await finish.release()
        #expect(await eventually { !warmup.isRunning })
    }
}
