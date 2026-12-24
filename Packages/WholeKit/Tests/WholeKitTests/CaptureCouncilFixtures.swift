import CoreGraphics
import Foundation
import Testing

@testable import WholeKit

/// Actual Vision adapter output from the synthetic council pages, replayed without Vision or model warmup.
enum CaptureCouncilFixtures {
    private struct Piece: Decodable {
        var text: String
        var box: [CGFloat]
        var value: RecognizedPiece { .init(text: text, box: bounds(box)) }
    }
    private struct Paragraph: Decodable {
        var lines: [Piece]
        var box: [CGFloat]
        var title: Bool
        var transcript: String?
    }
    private struct Item: Decodable {
        var text: String
        var marker: String
        var kind: String
        var box: [CGFloat]
        var depth: Int
        var line: Piece?
        var transcript: String?
    }
    private struct List: Decodable { var box: [CGFloat]; var items: [Item] }
    private struct Cell: Decodable {
        var text: String
        var rows: [Int]
        var columns: [Int]
        var box: [CGFloat]?
    }
    private struct Table: Decodable { var box: [CGFloat]; var cells: [Cell] }
    private struct Snapshot: Decodable {
        var paragraphs: [Paragraph]
        var lists: [List]
        var tables: [Table]
        var fallback: [Piece]?
    }

    static func load(_ name: String) throws -> CaptureDocumentInput {
        let snapshot = try JSONDecoder().decode(
            Snapshot.self, from: Data(contentsOf: url(name + ".input", extension: "json")))
        return .init(
            paragraphs: snapshot.paragraphs.map {
                .init(lines: $0.lines.map(\.value), box: bounds($0.box), isTitle: $0.title, transcript: $0.transcript)
            },
            lists: snapshot.lists.map {
                .init(
                    items: $0.items.map { item in
                        .init(
                            text: item.text, marker: item.marker, kind: item.kind == "ordered" ? .ordered : .unordered,
                            box: bounds(item.box), depth: item.depth, line: item.line?.value,
                            transcript: item.transcript)
                    }, box: bounds($0.box))
            },
            tables: snapshot.tables.map {
                .init(
                    cells: $0.cells.map { cell in
                        .init(
                            text: cell.text, rows: cell.rows[0]...cell.rows[1],
                            columns: cell.columns[0]...cell.columns[1], box: cell.box.map(bounds))
                    }, box: bounds($0.box))
            })
    }

    static func fallbackLines(_ name: String) throws -> [RecognizedPiece] {
        let snapshot = try JSONDecoder().decode(
            Snapshot.self, from: Data(contentsOf: url(name + ".input", extension: "json")))
        return try #require(snapshot.fallback).map(\.value)
    }

    static func markdown(_ name: String) throws -> String {
        try String(contentsOf: url(name, extension: "md"), encoding: .utf8).trimmingCharacters(in: .newlines)
    }

    private static func url(_ name: String, extension suffix: String) throws -> URL {
        try #require(
            Bundle.module.url(forResource: name, withExtension: suffix, subdirectory: "Fixtures/CaptureCouncil"))
    }

    private static func bounds(_ value: [CGFloat]) -> CGRect {
        CGRect(x: value[0], y: value[1], width: value[2], height: value[3])
    }
}

/// Synthetic geometry for tests concerned with the recognition race rather than layout.
enum CaptureTestLines {
    static func pieces(_ text: String) -> [RecognizedPiece] {
        text.components(separatedBy: "\n").enumerated().map { index, text in
            .init(text: text, box: CGRect(x: 0.1, y: 0.9 - CGFloat(index) * 0.025, width: 0.6, height: 0.02))
        }
    }
}
