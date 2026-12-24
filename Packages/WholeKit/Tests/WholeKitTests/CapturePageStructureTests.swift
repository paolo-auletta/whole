import CoreGraphics
import Foundation
import Synchronization
import Testing

@testable import WholeKit

@Suite struct CapturePageStructureTests {
    @Test(arguments: [
        "newsletter-sections", "left-docs-nav", "numbered-substeps", "wrapped-heading", "inset-commands",
        "docs-nav", "toc-right", "install", "inset-commands-zero", "inset-commands-eight",
        "inset-commands-twenty-four", "wrapped-heading-wide", "aligned-columns",
    ])
    func rendersCapturedVisionBoxes(_ name: String) throws {
        let document = CaptureDocument(try CaptureCouncilFixtures.load(name))
        #expect(document.markdown == (try CaptureCouncilFixtures.markdown(name)))
    }

    @Test(arguments: ["newsletter-sections", "left-docs-nav", "docs-nav", "toc-right"])
    func pageColumnsAreNotRecoveredAsTables(_ name: String) throws {
        let document = CaptureDocument(try CaptureCouncilFixtures.load(name))
        #expect(
            !document.blocks.contains {
                if case .table = $0 { return true }; return false
            })
    }

    @Test func numberedSubstepsStayInsideTheirOwnParent() throws {
        let document = CaptureDocument(try CaptureCouncilFixtures.load("numbered-substeps"))
        let list = try #require(
            document.blocks.compactMap { block -> CaptureDocument.CaptureList? in
                if case .list(let list) = block { return list }; return nil
            }.first)
        #expect(list.items.map { $0.marker.trimmingCharacters(in: .whitespaces) } == ["1.", "2.", "3."])
        #expect(
            list.items.map { $0.children.flatMap(\.items).map { $0.marker.trimmingCharacters(in: .whitespaces) } } == [
                ["1.", "2."], ["1.", "2."], [],
            ])
    }

    @Test func wrappedTitleUsesTheWholeParagraph() throws {
        let input = try CaptureCouncilFixtures.load("wrapped-heading")
        #expect(input.paragraphs.contains { !$0.isTitle && $0.lines.count > 1 })
        let document = CaptureDocument(input)
        #expect(document.blocks.first == .heading(level: 1, text: "Getting started with the desktop app"))
    }

    @Test func commandsInNumberedStepsKeepHardBreaks() throws {
        let document = CaptureDocument(try CaptureCouncilFixtures.load("install"))
        #expect(document.text.contains("whole start\n  whole status --json"))
        #expect(document.html.contains("whole start<br>whole status --json"))
        #expect(!document.text.contains("whole start whole status"))
    }

    @Test func emptyTrailingTableRowsAreDroppedButInteriorHolesRemain() {
        let document = CaptureDocument(
            .init(tables: [
                .init(
                    cells: [
                        .init(text: "Option", rows: 0...0, columns: 0...0),
                        .init(text: "Description", rows: 0...0, columns: 1...1),
                        .init(text: "port", rows: 2...2, columns: 0...0),
                        .init(text: "8080", rows: 2...2, columns: 1...1),
                        .init(text: " \n", rows: 3...3, columns: 1...1),
                    ], box: CGRect(x: 0.1, y: 0.4, width: 0.8, height: 0.3))
            ]))
        #expect(document.blocks == [.table([["Option", "Description"], ["", ""], ["port", "8080"]])])
    }

    @Test func warmupExpiresAndOldCompletionCannotReleaseItsSuccessor() throws {
        let start = ContinuousClock.now
        let clock = Mutex(start)
        let warmup = CaptureDocumentWarmup(now: { clock.withLock { $0 } })
        let first = try #require(warmup.acquire())
        clock.withLock { $0 = start.advanced(by: .seconds(59)) }
        #expect(warmup.acquire() == nil)
        clock.withLock { $0 = start.advanced(by: .seconds(61)) }
        #expect(!warmup.isRunning)
        let second = try #require(warmup.acquire())
        warmup.release(first)
        #expect(warmup.isRunning)
        #expect(warmup.acquire() == nil)
        warmup.release(second)
        #expect(!warmup.isRunning)
    }

    @Test func injectedFallbackUsesTheProductionGeometryTransform() async throws {
        let pieces = try CaptureCouncilFixtures.fallbackLines("redis-commands")
        let result = try await CaptureRecognizer(
            document: { throw CancellationError() }, text: { pieces }
        ).recognize()
        #expect(result.original == CapturedText.clean(pieces))
        #expect(result.original.contains("brew services start redis\nredis-cli ping"))
    }
}
