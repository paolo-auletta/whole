import AppKit
import Testing

@testable import WholeKit

/// Opt in on a Mac with Vision. These render from source values, so the oracle is
/// independent of both OCR and formatting. No screenshots or vault data are used.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["WHOLE_TEST_VISION"] == "1"))
struct CaptureLiveGridTests {
    private static let pages = [
        [
            ["Station", "8", "3", "6", "2"], ["Wind speed", "12.5", "34.8", "23.7", "18.2"],
            ["Air temperature", "-7.5", "-3.1", "-2.8", "-4.9"],
        ],
        [
            ["Region", "North", "South", "East"], ["Orders", "120", "245", "380"], ["Returns", "18", "12", "24"],
            ["Pending", "34", "22", "15"],
        ],
        [
            ["Week", "14", "27", "33", "46", "52"], ["Coverage", "34%", "58%", "77%", "82%", "95%"],
            ["Downtime", "18", "24", "36", "12", "15"],
        ],
        [["Route", "From", "To"], ["Morning", "London", "Paris"], ["Evening", "Rome", "Milan"]],
    ]
    @MainActor private static func render(_ rows: [[String]], dark: Bool, margin: Int) throws -> CGImage {
        let w = 580 + (rows[0].count - 1) * 205 + margin * 2
        let h = rows.count * 76 + margin * 2 + 280
        let context = try #require(
            CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: dark ? 0.1 : 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        func draw(_ text: String, _ x: Int, _ top: Int, _ font: NSFont, right: Bool = false) {
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font, .foregroundColor: dark ? NSColor.white : NSColor.black,
            ]
            let s = NSAttributedString(string: text, attributes: attributes)
            s.draw(at: CGPoint(x: CGFloat(x) - (right ? s.size().width : 0), y: CGFloat(h - top) - s.size().height))
        }
        draw("Weekly report", margin, margin, .boldSystemFont(ofSize: 48))
        draw("Results for the current period.", margin, margin + 70, .systemFont(ofSize: 30))
        for (r, row) in rows.enumerated() {
            let top = margin + 148 + 76 * r
            context.setFillColor(gray: dark ? 0.35 : 0.8, alpha: 1)
            context.fill(CGRect(x: margin, y: h - top, width: w - 2 * margin, height: 2))
            for (c, value) in row.enumerated() {
                draw(
                    value, margin + (c == 0 ? 10 : 550 + 205 * c), top + 16,
                    .monospacedSystemFont(ofSize: 32, weight: r == 0 ? .bold : .regular), right: c > 0)
            }
        }
        draw("Report complete.", margin, h - margin - 65, .systemFont(ofSize: 30))
        return try #require(context.makeImage())
    }

    @Test(arguments: pages, [false, true])
    @MainActor func readsGrid(_ rows: [[String]], dark: Bool) async throws {
        for margin in [28, 75] {
            let image = try Self.render(rows, dark: dark, margin: margin)
            let doc = try await DocumentRecognizer.document(in: image, preferredLanguages: ["en-US"])
            let tables = doc.blocks.compactMap { block -> [[String]]? in
                if case .table(let grid) = block { return grid }
                return nil
            }
            #expect(tables == [rows], "Margin \(margin)")
            let tsv = rows.map { $0.joined(separator: "\t") }.joined(separator: "\n")
            #expect(doc.text.contains(tsv))
            var result = CaptureResult(document: doc)
            let markdown = result.toggle()
            for row in rows {
                let expected = "| " + row.joined(separator: " | ") + " |"
                #expect(markdown.components(separatedBy: expected).count == 2)
            }
            #expect(result.copiedHTML?.components(separatedBy: "<tr>").count == rows.count + 1)
            #expect(result.toggle() == doc.text)
        }
    }

    @Test
    @MainActor func retriesTwelveRowTableOnActualVisionRetryPath() async throws {
        let rows: [[String]] = [
            ["Month", "Q1", "Q2", "Q3"],
            ["Station 01", "112", "224", "336"],
            ["Station 02", "118", "231", "342"],
            ["Station 03", "125", "248", "355"],
            ["Station 04", "131", "256", "368"],
            ["Station 05", "144", "262", "379"],
            ["Station 06", "152", "274", "384"],
            ["Station 07", "163", "285", "391"],
            ["Station 08", "171", "293", "405"],
            ["Station 09", "184", "302", "418"],
            ["Station 10", "192", "314", "429"],
            ["Station 11", "205", "326", "441"],
        ]
        let margin = 40
        let image = try Self.render(rows, dark: false, margin: margin)
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let colXs: [CGFloat] = [
            CGFloat(margin),
            CGFloat(margin + 550),
            CGFloat(margin + 550 + 205),
            CGFloat(margin + 550 + 410),
            CGFloat(margin + 550 + 615),
        ]
        let gridCells: [[CGRect]] = rows.indices.map { r in
            let top = CGFloat(margin + 148 + 76 * r)
            let bottom = top + 76
            return (0..<4).map { c in
                CGRect(
                    x: colXs[c] / w, y: 1 - bottom / h,
                    width: (colXs[c + 1] - colXs[c]) / w, height: 76 / h)
            }
        }
        let grid = try #require(CaptureGrid(image, cells: gridCells))
        // Confirm the rendered retry grid actually exceeds Vision's default 1/32 text-height cutoff.
        let medianBandHeight = grid.rows.map { $0[0].height }.sorted()[grid.rows.count / 2]
        #expect(medianBandHeight / CGFloat(grid.image.height) < 1.0 / 32.0)

        let reread = try #require(
            await DocumentRecognizer.recognizeGrid(grid, languages: [Locale.Language(identifier: "en-US")]))
        #expect(reread == rows)

        // Apply retry to a damaged 12-row table with intact text headers ("Q1", "Q2", "Q3") and a collapsed final row.
        var flat: [CaptureDocumentInput.Cell] = []
        for (r, row) in rows.enumerated() {
            for (c, text) in row.enumerated() {
                if r == rows.count - 1 && c > 0 {
                    let damaged = c == 2 ? row.dropFirst().joined(separator: " ") : ""
                    let box = c == 2 ? gridCells[r][1].union(gridCells[r][3]) : gridCells[r][c]
                    flat.append(.init(text: damaged, rows: r...r, columns: c...c, box: box))
                } else {
                    flat.append(.init(text: text, rows: r...r, columns: c...c, box: gridCells[r][c]))
                }
            }
        }
        var input = CaptureDocumentInput(tables: [
            .init(cells: flat, box: gridCells[0][0].union(gridCells[rows.count - 1][3]))
        ])
        #expect(CaptureGrid.needsRetry(input.tables[0], cells: gridCells))
        CaptureGrid.apply(reread, cells: gridCells, index: 0, to: &input, inkRuns: grid.inkRuns)
        #expect(CaptureDocument(input).blocks == [.table(rows)])
        #expect(!CaptureGrid.needsRetry(input.tables[0], cells: gridCells))
        let doc = try await DocumentRecognizer.document(in: image, preferredLanguages: ["en-US"])
        let docTables = doc.blocks.compactMap { block -> [[String]]? in
            if case .table(let table) = block { return table }
            return nil
        }
        #expect(docTables.count == 1)
        #expect(Array((docTables.first ?? []).prefix(rows.count)) == rows)
    }

    @Test
    @MainActor func retriesColoredHeaderWithIntactTextHeadersOnLiveVision() async throws {
        let rows: [[String]] = [
            ["Metric", "Q1", "Q2", "Q3"],
            ["Orders", "120", "245", "380"],
            ["Returns", "18", "12", "24"],
            ["Delta", "-3", "-1", "-2"],
        ]
        let margin = 40
        let w = 580 + 3 * 205 + margin * 2
        let h = rows.count * 76 + margin * 2 + 280
        let context = try #require(
            CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        // Navy header bar behind row 0 and a green-tinted cell behind (1, 2).
        let tableTop = margin + 96
        context.setFillColor(red: 30 / 255.0, green: 58 / 255.0, blue: 95 / 255.0, alpha: 1)
        context.fill(CGRect(x: margin, y: h - tableTop - 76, width: w - 2 * margin, height: 76))
        context.setFillColor(red: 34 / 255.0, green: 139 / 255.0, blue: 34 / 255.0, alpha: 1)
        context.fill(CGRect(x: margin + 550 + 205, y: h - (tableTop + 76) - 76, width: 205, height: 76))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        func draw(_ text: String, _ x: Int, _ top: Int, _ font: NSFont, color: NSColor, right: Bool = false) {
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            let s = NSAttributedString(string: text, attributes: attributes)
            s.draw(at: CGPoint(x: CGFloat(x) - (right ? s.size().width : 0), y: CGFloat(h - top) - s.size().height))
        }
        draw("Quarterly Summary", margin, margin, .boldSystemFont(ofSize: 48), color: .black)
        for (r, row) in rows.enumerated() {
            let top = tableTop + 76 * r
            for (c, value) in row.enumerated() {
                let lightText = r == 0 || (r == 1 && c == 2)
                draw(
                    value, margin + (c == 0 ? 10 : 550 + 205 * c), top + 16,
                    .monospacedSystemFont(ofSize: 32, weight: r == 0 ? .bold : .regular),
                    color: lightText ? .white : .black, right: c > 0)
            }
        }
        draw(
            "Source: internal telemetry.", margin, tableTop + rows.count * 76 + 90,
            .systemFont(ofSize: 28), color: .black)
        let image = try #require(context.makeImage())

        let wf = CGFloat(w), hf = CGFloat(h)
        let colXs: [CGFloat] = [
            CGFloat(margin),
            CGFloat(margin + 550),
            CGFloat(margin + 550 + 205),
            CGFloat(margin + 550 + 410),
            CGFloat(margin + 550 + 615),
        ]
        let gridCells: [[CGRect]] = rows.indices.map { r in
            let top = CGFloat(tableTop + 76 * r)
            return (0..<4).map { c in
                CGRect(
                    x: colXs[c] / wf, y: 1 - (top + 76) / hf,
                    width: (colXs[c + 1] - colXs[c]) / wf, height: 76 / hf)
            }
        }
        let grid = try #require(CaptureGrid(image, cells: gridCells))
        let reread = try #require(
            await DocumentRecognizer.recognizeGrid(grid, languages: [Locale.Language(identifier: "en-US")]))
        #expect(reread == rows)

        let doc = try await DocumentRecognizer.document(in: image, preferredLanguages: ["en-US"])
        #expect(doc.blocks.contains(.heading(level: 1, text: "Quarterly Summary")))
        #expect(doc.blocks.contains(.table(rows)))
        #expect(doc.blocks.contains(.paragraph("Source: internal telemetry.")))
    }
}
