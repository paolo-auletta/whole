import CoreGraphics
import Foundation
import Testing

@testable import WholeKit

@Suite struct CaptureGridTests {
    private let expected = [["Period", "7", "2", "6"], ["Rate", "10%", "20%", "30%"], ["Delta", "-3", "-1", "-2"]]
    private var cells: [[CGRect]] {
        (0..<3).map { r in
            (0..<4).map { c in
                CGRect(x: 0.1 + CGFloat(c) * 0.2, y: 0.7 - CGFloat(r) * 0.2, width: 0.2, height: 0.2)
            }
        }
    }

    private func sample() -> CaptureDocumentInput {
        let grid = cells
        let box = grid[0][0].union(grid[2][3])
        let combined = grid[2][1].union(grid[2][3])
        let rows = [["Period", "7", "", "6"], ["Rate", "10%", "20%", "30%"], ["Delta", "", "-3 -1 -2", ""]]
        var source = CaptureDocumentInput()
        var values: [CaptureDocumentInput.Cell] = []
        for (r, row) in rows.enumerated() {
            for (c, text) in row.enumerated() {
                values.append(
                    .init(text: text, rows: r...r, columns: c...c, box: r == 2 && c == 2 ? combined : grid[r][c]))
            }
        }
        source.tables = [.init(cells: values, box: box)]
        let outside = CGRect(x: 0.1, y: 0.05, width: 0.6, height: 0.08)
        source.paragraphs = [
            .init(
                lines: [.init(text: "-3 -1 -2", box: combined), .init(text: "End of report.", box: outside)],
                box: combined.union(outside))
        ]
        source.lists = [
            .init(items: [.init(text: "3 -1 -2", marker: "-", kind: .unordered, box: combined)], box: combined)
        ]
        return source
    }

    @Test func repairsOnceAcrossAllFormats() {
        var source = sample()
        CaptureGrid.apply(expected, cells: cells, index: 0, to: &source)
        let document = CaptureDocument(source)
        #expect(document.blocks == [.table(expected), .paragraph("End of report.")])
        #expect(document.text == "Period\t7\t2\t6\nRate\t10%\t20%\t30%\nDelta\t-3\t-1\t-2\n\nEnd of report.")
        #expect(document.markdown.contains("| Delta | -3 | -1 | -2 |"))
        #expect(document.html.contains("<td>-3</td>"))
        #expect(!CaptureGrid.needsRetry(source.tables[0], cells: cells))
    }

    @Test func conflictingDigitsIncompleteReadsAndDifferentLabelsLeaveInputAlone() {
        for replacement in ["25%", "", "20 units"] {
            var source = sample()
            var retry = expected
            retry[1][2] = replacement
            if replacement == "20 units" { retry[1][0] = "Changed label" }
            if replacement == "" { retry[1].removeLast() }
            CaptureGrid.apply(retry, cells: cells, index: 0, to: &source)
            #expect(source.tables[0].cells[2].text.isEmpty)
            #expect(source.lists.count == 1)
        }
    }

    @Test func rejectsMergedCells() {
        var table = sample().tables[0]
        table.cells[0].columns = 0...1
        #expect(!CaptureGrid.needsRetry(table, cells: cells))
    }

    @Test(arguments: [false, true]) func readsOccupiedHeaderGlyphsWithoutGuessingTheirSequence(dark: Bool) throws {
        let context = try #require(
            CGContext(
                data: nil, width: 600, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        context.setFillColor(gray: dark ? 0 : 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 600, height: 300))
        context.setFillColor(gray: dark ? 1 : 0, alpha: 1)
        for (r, row) in cells.enumerated() {
            for (c, box) in row.enumerated() {
                context.fill(
                    CGRect(x: box.midX * 600 - 5, y: box.midY * 300 - 12, width: r == 0 && c > 0 ? 10 : 40, height: 24))
            }
        }
        let image = try #require(context.makeImage())
        let grid = try #require(CaptureGrid(image, cells: cells))
        func piece(_ value: String, _ box: CGRect) -> RecognizedPiece {
            let w = CGFloat(grid.image.width), h = CGFloat(grid.image.height)
            return .init(
                text: value,
                box: CGRect(x: box.minX / w, y: 1 - box.maxY / h, width: box.width / w, height: box.height / h))
        }
        var pieces = [piece("Period", grid.rows[0][0]), piece("726", grid.rows[0][1].union(grid.rows[0][3]))]
        for r in 1...2 {
            for c in 0...3 { pieces.append(piece(expected[r][c], grid.rows[r][c])) }
        }
        #expect(grid.read(pieces) == expected)
        pieces[1].text = "76"
        #expect(grid.read(pieces) == nil)
        #expect(grid.read(pieces + [piece("6", grid.rows[0][3])]) == nil)
        pieces[1].text = "77"
        #expect(grid.read(pieces) == nil)

        var partialSpanPieces = pieces
        partialSpanPieces[1] = piece("72", grid.rows[0][1].union(grid.rows[0][2]))
        partialSpanPieces.append(piece("6", grid.rows[0][3]))
        #expect(grid.read(partialSpanPieces) == expected)

        let empty = cells[0][2]
        context.setFillColor(gray: dark ? 0 : 1, alpha: 1)
        context.fill(
            CGRect(x: empty.minX * 600, y: empty.minY * 300, width: empty.width * 600, height: empty.height * 300))
        let blank = try #require(context.makeImage())
        #expect(CaptureGrid(blank, cells: cells) == nil)
    }

    @Test(arguments: [3, 4, 6, 9]) func missingHeadersTriggerRetryWithoutAnyCrossingBox(columns: Int) {
        let geometry = (0..<3).map { r in
            (0..<columns).map { c in
                CGRect(
                    x: CGFloat(c) / CGFloat(columns), y: 0.6 - CGFloat(r) * 0.2, width: 1 / CGFloat(columns),
                    height: 0.2)
            }
        }
        let labels = ["Sensor", "Minimum", "Maximum"]
        let rows = labels.enumerated().map { r, name in
            [name] + (1..<columns).map { String(100 * r + columns - $0) }
        }
        var values: [CaptureDocumentInput.Cell] = []
        for (r, row) in rows.enumerated() {
            for (c, value) in row.enumerated() {
                values.append(
                    .init(text: r == 0 && c == 1 ? "" : value, rows: r...r, columns: c...c, box: geometry[r][c]))
            }
        }
        var input = CaptureDocumentInput(tables: [
            .init(cells: values, box: geometry[0][0].union(geometry[2][columns - 1]))
        ])
        #expect(CaptureGrid.needsRetry(input.tables[0], cells: geometry))
        CaptureGrid.apply(rows, cells: geometry, index: 0, to: &input)
        #expect(CaptureDocument(input).blocks == [.table(rows)])
        #expect(!CaptureGrid.needsRetry(input.tables[0], cells: geometry))
    }

    @Test func wholeRowCanCorroborateDamagedCellButNotConflictingDigits() {
        var input = sample()
        var retry = expected
        retry[2][2] = "-I"
        CaptureGrid.apply(retry, cells: cells, index: 0, to: &input)
        #expect(CaptureDocument(input).blocks.first == .table(expected))
        input = sample()
        retry[2][2] = "-9"
        CaptureGrid.apply(retry, cells: cells, index: 0, to: &input)
        #expect(input.tables[0].cells[2].text.isEmpty)
        #expect(input.lists.count == 1)
    }

    @Test func refusesIncompleteAndMixedRows() {
        #expect(CaptureGrid.numericRow("- 8.25 + 9.5 0. 22", count: 3) == ["-8.25", "+9.5", "0.22"])
        #expect(CaptureGrid.numericRow("20% 30%", count: 3) == nil)
        #expect(CaptureGrid.numericRow("20% 30% 40% 50%", count: 3) == nil)
        #expect(CaptureGrid.numericRow("20 kg 30", count: 3) == nil)
        var input = sample()
        input.tables[0].cells[5].text = "open"
        CaptureGrid.apply(expected, cells: cells, index: 0, to: &input)
        #expect(input.tables[0].cells[5].text == "open")
        #expect(input.lists.count == 1)
    }

    @Test func suffixRepairRequiresMatchingInkAndProtectsConflictingPercentages() {
        var ink = [[6, 1, 1, 1], [4, 3, 3, 3], [5, 2, 2, 2]]
        // True damaged suffix: % misread as extra digit ("101" -> "10%") with matching ink runs.
        var input = sample()
        input.tables[0].cells[5].text = "101"
        let damagedSuffix = input
        CaptureGrid.apply(expected, cells: cells, index: 0, to: &input, inkRuns: ink)
        #expect(input.tables[0].cells[5].text == "10%")

        // Mismatched ink run count rejects suffix repair.
        input = damagedSuffix
        ink[1][1] = 4
        CaptureGrid.apply(expected, cells: cells, index: 0, to: &input, inkRuns: ink)
        #expect(input.tables[0].cells[5].text == "101")

        // Valid conflicting percentages must NEVER be overwritten via ink runs alone.
        ink[1][1] = 3
        for validConflict in ["100%", "101%", "12%"] {
            input = sample()
            input.tables[0].cells[5].text = validConflict
            CaptureGrid.apply(expected, cells: cells, index: 0, to: &input, inkRuns: ink)
            #expect(input.tables[0].cells[5].text == validConflict)
            #expect(input.lists.count == 1)
        }

        // Decimal non-digit tail ("10.5" -> "10%") and digit swap ("129" -> "10%") are rejected.
        for badSource in ["10.5", "129"] {
            input = sample()
            input.tables[0].cells[5].text = badSource
            CaptureGrid.apply(expected, cells: cells, index: 0, to: &input, inkRuns: ink)
            #expect(input.tables[0].cells[5].text == badSource)
        }

        // 75.81% vs 75.8% conflict: rejected without independent corroboration, accepted for true missing-suffix 75.89.
        var decimalExpected = expected
        decimalExpected[1] = ["Rate", "75.8%", "20.0%", "30.0%"]
        let decimalInk = [[6, 1, 1, 1], [4, 5, 5, 5], [5, 2, 2, 2]]
        input = sample()
        input.tables[0].cells[5].text = "75.81%"
        input.tables[0].cells[6].text = "20.0%"
        input.tables[0].cells[7].text = "30.0%"
        CaptureGrid.apply(decimalExpected, cells: cells, index: 0, to: &input, inkRuns: decimalInk)
        #expect(input.tables[0].cells[5].text == "75.81%")

        input = sample()
        input.tables[0].cells[5].text = "75.89"
        input.tables[0].cells[6].text = "20.0%"
        input.tables[0].cells[7].text = "30.0%"
        CaptureGrid.apply(decimalExpected, cells: cells, index: 0, to: &input, inkRuns: decimalInk)
        #expect(input.tables[0].cells[5].text == "75.8%")

        // Independent whole-row corroboration in another cell + retry agreement can resolve a single-cell conflict.
        input = sample()
        input.tables[0].cells[5].text = "75.81%"
        input.tables[0].cells[6].text = "75.8% 20.0% 30.0%"
        input.tables[0].cells[7].text = ""
        CaptureGrid.apply(decimalExpected, cells: cells, index: 0, to: &input, inkRuns: decimalInk)
        #expect(input.tables[0].cells[5].text == "75.8%")
    }

    @Test func restoresClippedOuterLabelWithoutMovingInternalGutters() {
        var clipped = cells
        clipped[1][0].origin.x += 0.06
        clipped[1][0].size.width -= 0.06
        let restored = CaptureGrid.includingEdges(clipped, of: sample().tables[0])
        #expect(restored[1][0].minX == cells[1][0].minX)
        #expect(restored[1][1...] == cells[1][1...])
    }

    @Test func preservesLabelsWithTrailingTokensAndStripsOnlyProvableCollapsedRows() {
        for (originalLabel, truncatedLabel) in [
            ("Node 1", "Node"), ("Station A", "Station"), ("Sensor A2", "Sensor"), ("Temp (°C)", "Temp"),
        ] {
            var input = sample()
            input.tables[0].cells[4].text = originalLabel
            var retry = expected
            retry[1][0] = truncatedLabel
            CaptureGrid.apply(retry, cells: cells, index: 0, to: &input)
            #expect(input.tables[0].cells[4].text == originalLabel)
            #expect(input.tables[0].cells[2].text.isEmpty)
        }

        // A label ending in numbers matching the row values must stay intact when cell 0 does not cross columns.
        let threeCol = (0..<3).map { r in
            (0..<3).map { c in
                CGRect(x: 0.1 + CGFloat(c) * 0.25, y: 0.7 - CGFloat(r) * 0.2, width: 0.25, height: 0.2)
            }
        }
        let nonCollapsedRows = [["Period", "", "2"], ["Node 1 2", "1", "2"], ["Delta", "-3", "-1"]]
        var nonCollapsed = CaptureDocumentInput(tables: [
            .init(
                cells: nonCollapsedRows.enumerated().flatMap { r, row in
                    row.enumerated().map { c, text in
                        CaptureDocumentInput.Cell(text: text, rows: r...r, columns: c...c, box: threeCol[r][c])
                    }
                }, box: threeCol[0][0].union(threeCol[2][2]))
        ])
        CaptureGrid.apply(
            [["Period", "7", "2"], ["Node", "1", "2"], ["Delta", "-3", "-1"]],
            cells: threeCol, index: 0, to: &nonCollapsed)
        #expect(nonCollapsed.tables[0].cells[3].text == "Node 1 2")

        // Provable full collapsed row in column 0 strips only the collapsed numeric values.
        var collapsedCol0 = sample()
        collapsedCol0.tables[0].cells[8].text = "Delta -3 -1 -2"
        collapsedCol0.tables[0].cells[8].box = cells[2][0].union(cells[2][3])
        collapsedCol0.tables[0].cells[9].text = ""
        collapsedCol0.tables[0].cells[10].text = ""
        collapsedCol0.tables[0].cells[11].text = ""
        CaptureGrid.apply(expected, cells: cells, index: 0, to: &collapsedCol0)
        #expect(CaptureDocument(collapsedCol0).blocks.first == .table(expected))

        // Provable partial collapsed value in column 0 with crossing box + empty column 1.
        var partialCollapsed = sample()
        partialCollapsed.tables[0].cells[0].text = "Period 7"
        partialCollapsed.tables[0].cells[0].box = cells[0][0].union(cells[0][1])
        partialCollapsed.tables[0].cells[1].text = ""
        partialCollapsed.tables[0].cells[2].text = "2"
        CaptureGrid.apply(expected, cells: cells, index: 0, to: &partialCollapsed)
        #expect(CaptureDocument(partialCollapsed).blocks.first == .table(expected))
    }

    @Test func guardsAgainstLosingUnitsAndCurrencyInValueColumns() {
        for unitValue in ["10 m", "10m", "10 ms", "10ms", "20 °C", "20°C", "$10", "10 m/s", "10‰"] {
            var input = sample()
            input.tables[0].cells[5].text = unitValue
            var retry = expected
            retry[1] = ["Rate", "10", "20", "30"]
            CaptureGrid.apply(retry, cells: cells, index: 0, to: &input)
            #expect(input.tables[0].cells[5].text == unitValue)
            #expect(input.lists.count == 1)
        }
    }

    @Test func preservesIntactTextHeadersDuringDamagedNumericBodyRecovery() {
        for header in [["Metric", "Q1", "Q2", "Q3"], ["Region", "North", "South", "East"], ["Group", "A", "B", "C"]] {
            var input = sample()
            for (c, text) in header.enumerated() {
                input.tables[0].cells[c].text = text
                input.tables[0].cells[c].box = cells[0][c]
            }
            var retry = expected
            retry[0] = header
            #expect(CaptureGrid.needsRetry(input.tables[0], cells: cells))
            CaptureGrid.apply(retry, cells: cells, index: 0, to: &input)
            #expect(CaptureDocument(input).blocks == [.table(retry), .paragraph("End of report.")])
            #expect(!CaptureGrid.needsRetry(input.tables[0], cells: cells))
        }
    }

    @Test func avoidsNeedlessRetriesForHealthyMixedColumnsAndRetainsLegitimateRetries() {
        func makeTable(_ rows: [[String]]) -> (CaptureDocumentInput.Table, [[CGRect]]) {
            let cols = rows[0].count
            let grid = rows.indices.map { r in
                (0..<cols).map { c in
                    CGRect(
                        x: CGFloat(c) / CGFloat(cols), y: 0.8 - CGFloat(r) * 0.2,
                        width: 1 / CGFloat(cols), height: 0.2)
                }
            }
            let flat = rows.enumerated().flatMap { r, row in
                row.enumerated().map { c, text in
                    CaptureDocumentInput.Cell(text: text, rows: r...r, columns: c...c, box: grid[r][c])
                }
            }
            return (.init(cells: flat, box: grid[0][0].union(grid[rows.count - 1][cols - 1])), grid)
        }

        // Healthy consistent count + % columns.
        let (countPercent, cpGrid) = makeTable([
            ["Status", "Count", "Share"],
            ["Passed", "250", "84%"],
            ["Alerts", "38", "12%"],
            ["Errors", "12", "4%"],
        ])
        #expect(!CaptureGrid.needsRetry(countPercent, cells: cpGrid))

        // Healthy consistent unit + count + % columns.
        let (mixedUnits, muGrid) = makeTable([
            ["Service", "Latency", "Requests", "Error rate"],
            ["API", "12 ms", "420", "0.5%"],
            ["Worker", "48 ms", "180", "1.2%"],
            ["Cache", "3 ms", "910", "0.1%"],
        ])
        #expect(!CaptureGrid.needsRetry(mixedUnits, cells: muGrid))

        // Healthy consistent currency + count + % columns.
        let (currency, curGrid) = makeTable([
            ["Plan", "Price", "Seats", "Discount"],
            ["Pro", "$40", "5", "10%"],
            ["Team", "$99", "15", "20%"],
        ])
        #expect(!CaptureGrid.needsRetry(currency, cells: curGrid))

        // Healthy 2-row count + % table.
        let (twoRowMixed, trGrid) = makeTable([["Metric", "Count", "Share"], ["Errors", "12", "4%"]])
        #expect(!CaptureGrid.needsRetry(twoRowMixed, cells: trGrid))

        // Legitimate retry: corrupted % in a consistent % column.
        let (brokenColPercent, bcpGrid) = makeTable([
            ["Status", "Count", "Share"],
            ["Passed", "250", "84%"],
            ["Alerts", "38", "125"],
            ["Errors", "12", "4%"],
        ])
        #expect(CaptureGrid.needsRetry(brokenColPercent, cells: bcpGrid))

        // Legitimate retry: corrupted % in a row-oriented % row.
        let (brokenRowPercent, brpGrid) = makeTable([
            ["Period", "7", "2", "6"],
            ["Rate", "10%", "20%", "305"],
            ["Delta", "-3", "-1", "-2"],
        ])
        #expect(CaptureGrid.needsRetry(brokenRowPercent, cells: brpGrid))

        // Legitimate retry: damaged numeric tokens.
        for bad in ["10. 5", "75.8/", "10O", "10 %"] {
            let (damaged, dGrid) = makeTable([["Period", "7", "2", "6"], ["Value", bad, "20", "30"]])
            #expect(CaptureGrid.needsRetry(damaged, cells: dGrid), "Expected retry for \(bad)")
        }
    }

    @Test func preservesNearbyCaptionAndListItemAndRetainsTitleTypography() {
        var input = sample()
        let tableBounds = cells.joined().reduce(CGRect.null) { $0.union($1) }
        let titleBox = CGRect(x: 0.1, y: 0.91, width: 0.52, height: 0.065)
        let row0Box = CGRect(x: 0.1, y: 0.78, width: 0.24, height: 0.03)
        let row1Box = CGRect(x: 0.1, y: 0.58, width: 0.30, height: 0.03)
        let row2Box = CGRect(x: 0.3, y: 0.38, width: 0.20, height: 0.03)
        // Tight caption and list item sit 0.008 below the table (inside the old 0.05 expanded margin).
        let tightCaptionBox = CGRect(x: 0.1, y: tableBounds.minY - 0.038, width: 0.36, height: 0.03)
        let tightListBox = CGRect(x: 0.1, y: tableBounds.minY - 0.08, width: 0.32, height: 0.03)

        input.paragraphs = [
            .init(lines: [.init(text: "Weekly report", box: titleBox)], box: titleBox, isTitle: true),
            .init(lines: [.init(text: "Period 7 2 6", box: row0Box)], box: row0Box),
            .init(lines: [.init(text: "Rate 10% 20% 30%", box: row1Box)], box: row1Box),
            .init(
                lines: [
                    .init(text: "-3 -1 -2", box: row2Box), .init(text: "Note: preliminary.", box: tightCaptionBox),
                ],
                box: row2Box.union(tightCaptionBox)),
        ]
        input.lists = [
            .init(items: [.init(text: "3 -1 -2", marker: "-", kind: .unordered, box: row2Box)], box: row2Box),
            .init(
                items: [.init(text: "Check sensor", marker: "-", kind: .unordered, box: tightListBox)],
                box: tightListBox),
        ]
        // Also ensure a pure Title + Table input (no body paragraphs at all) keeps heading size evidence.
        var titleOnly = input
        titleOnly.paragraphs = Array(input.paragraphs.prefix(3))
        titleOnly.lists = [input.lists[0]]

        CaptureGrid.apply(expected, cells: cells, index: 0, to: &input)
        let doc = CaptureDocument(input)
        #expect(doc.blocks.contains(.heading(level: 1, text: "Weekly report")))
        #expect(doc.blocks.contains(.table(expected)))
        #expect(doc.blocks.contains(.paragraph("Note: preliminary.")))
        #expect(doc.text.contains("Check sensor"))
        #expect(!doc.text.contains("3 -1 -2"))

        CaptureGrid.apply(expected, cells: cells, index: 0, to: &titleOnly)
        let titleOnlyDoc = CaptureDocument(titleOnly)
        #expect(titleOnlyDoc.blocks == [.heading(level: 1, text: "Weekly report"), .table(expected)])
    }

    @Test func readHandlesLineAndSingleConflictsAndCompactLetters() throws {
        let context = try #require(
            CGContext(
                data: nil, width: 600, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 600, height: 300))
        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        for (r, row) in cells.enumerated() {
            for (c, box) in row.enumerated() {
                context.fill(
                    CGRect(x: box.midX * 600 - 5, y: box.midY * 300 - 12, width: r == 0 && c > 0 ? 10 : 40, height: 24))
            }
        }
        let image = try #require(context.makeImage())
        let grid = try #require(CaptureGrid(image, cells: cells))
        func piece(_ value: String, _ box: CGRect) -> RecognizedPiece {
            let w = CGFloat(grid.image.width), h = CGFloat(grid.image.height)
            return .init(
                text: value,
                box: CGRect(x: box.minX / w, y: 1 - box.maxY / h, width: box.width / w, height: box.height / h))
        }
        let base: [RecognizedPiece] = [
            piece("Group", grid.rows[0][0]),
            piece("ABC", grid.rows[0][1].union(grid.rows[0][3])),
            piece("Rate", grid.rows[1][0]),
            piece("10% 20% 30%", grid.rows[1][1].union(grid.rows[1][3])),
            piece("Delta", grid.rows[2][0]),
            piece("-3 -1 -2", grid.rows[2][1].union(grid.rows[2][3])),
        ]
        // Compact single-letter header + whole-row lines with missing singles succeeds.
        #expect(
            grid.read(base) == [
                ["Group", "A", "B", "C"],
                ["Rate", "10%", "20%", "30%"],
                ["Delta", "-3", "-1", "-2"],
            ])
        // Agreeing single + line succeeds.
        #expect(grid.read(base + [piece("20%", grid.rows[1][2])]) != nil)
        // Damaged non-numeric single ("-I") corroborated by whole-row line succeeds.
        #expect(grid.read(base + [piece("-I", grid.rows[2][2])])?[2][2] == "-1")
        // Conflicting numeric single vs line rejects.
        #expect(grid.read(base + [piece("25%", grid.rows[1][2])]) == nil)
        // Conflicting unit/word single vs line rejects.
        #expect(grid.read(base + [piece("20 ms", grid.rows[1][2])]) == nil)
    }

    @Test func robustBackgroundColoredCellsAnchoredBandsAndConstrainedGutters() throws {
        // 1. One-pixel dark speck at (0, 0) on a light image + colored navy header + green body cell + stray caption.
        let w = 600, h = 360
        let gridCells = (0..<3).map { r in
            (0..<4).map { c in
                CGRect(x: 0.1 + CGFloat(c) * 0.2, y: 0.65 - CGFloat(r) * 0.2, width: 0.2, height: 0.2)
            }
        }
        let context = try #require(
            CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        // Dark speck right at the crop's top-left corner.
        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: h - 60, width: 60, height: 60))
        // Navy header row across row 0.
        context.setFillColor(red: 30 / 255.0, green: 58 / 255.0, blue: 95 / 255.0, alpha: 1)
        context.fill(
            CGRect(
                x: gridCells[0][0].minX * CGFloat(w), y: gridCells[0][0].minY * CGFloat(h),
                width: 0.8 * CGFloat(w), height: 0.2 * CGFloat(h)))
        // Green highlight cell at (1, 2).
        context.setFillColor(red: 34 / 255.0, green: 139 / 255.0, blue: 34 / 255.0, alpha: 1)
        context.fill(
            CGRect(
                x: gridCells[1][2].minX * CGFloat(w), y: gridCells[1][2].minY * CGFloat(h),
                width: gridCells[1][2].width * CGFloat(w), height: gridCells[1][2].height * CGFloat(h)))
        // Draw glyphs: white on navy/green, black on white.
        for (r, row) in gridCells.enumerated() {
            for (c, box) in row.enumerated() {
                if r == 0 || (r == 1 && c == 2) {
                    context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
                } else {
                    context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
                }
                context.fill(
                    CGRect(
                        x: box.midX * CGFloat(w) - 18, y: box.midY * CGFloat(h) - 12,
                        width: 36, height: 24))
            }
        }
        // Stray caption inside the 0.4 * unit crop margin immediately below the last row.
        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 80, y: gridCells[2][0].minY * CGFloat(h) - 24, width: 120, height: 18))
        let coloredImage = try #require(context.makeImage())
        let grid = try #require(CaptureGrid(coloredImage, cells: gridCells))
        #expect(grid.rows.count == 3)
        #expect(grid.rows.allSatisfy { $0.count == 4 })

        // 2. Narrow columns: gutter search must be constrained by neighboring widths and never steal an adjacent gutter.
        let narrowW = 400, narrowH = 240
        let narrowCells = (0..<3).map { r in
            [
                CGRect(x: 0.1, y: 0.65 - CGFloat(r) * 0.25, width: 0.4, height: 0.25),
                CGRect(x: 0.5, y: 0.65 - CGFloat(r) * 0.25, width: 0.06, height: 0.25),
                CGRect(x: 0.56, y: 0.65 - CGFloat(r) * 0.25, width: 0.06, height: 0.25),
                CGRect(x: 0.62, y: 0.65 - CGFloat(r) * 0.25, width: 0.2, height: 0.25),
            ]
        }
        let narrowCtx = try #require(
            CGContext(
                data: nil, width: narrowW, height: narrowH, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        narrowCtx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        narrowCtx.fill(CGRect(x: 0, y: 0, width: narrowW, height: narrowH))
        narrowCtx.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        for row in narrowCells {
            for (c, box) in row.enumerated() {
                let gw: CGFloat = (c == 1 || c == 2) ? 10 : 30
                narrowCtx.fill(
                    CGRect(
                        x: box.midX * CGFloat(narrowW) - gw / 2, y: box.midY * CGFloat(narrowH) - 10,
                        width: gw, height: 20))
            }
        }
        // Open narrow gutters succeed.
        #expect(CaptureGrid(try #require(narrowCtx.makeImage()), cells: narrowCells) != nil)
        // Bridge the gutter between col 1 and col 2 with ink across the entire narrow span:
        // unit * 0.55 (33 px) exceeds column width (24 px), so an unconstrained search would steal col 0|1 or col 2|3.
        let bridgeStart = narrowCells[0][1].midX * CGFloat(narrowW)
        let bridgeEnd = narrowCells[0][2].midX * CGFloat(narrowW)
        narrowCtx.fill(
            CGRect(
                x: bridgeStart, y: narrowCells[0][1].midY * CGFloat(narrowH) - 10,
                width: bridgeEnd - bridgeStart, height: 20))
        #expect(CaptureGrid(try #require(narrowCtx.makeImage()), cells: narrowCells) == nil)
    }

    @Test func includingEdgesGuardsBoundsAndRetryPredicateUsesOriginalGeometry() {
        // Out-of-bounds, merged, empty, and disjoint boxes must not crash or expand edges.
        let malformed = CaptureDocumentInput.Table(
            cells: [
                .init(text: "OOB", rows: 9...9, columns: 0...0, box: CGRect(x: 0, y: 0, width: 0.5, height: 0.2)),
                .init(
                    text: "Merged", rows: 0...0, columns: 0...1, box: CGRect(x: 0.02, y: 0.7, width: 0.4, height: 0.2)),
                .init(text: "Empty", rows: 0...0, columns: 0...0, box: .zero),
                .init(
                    text: "Disjoint", rows: 1...1, columns: 0...0,
                    box: CGRect(x: 0.01, y: 0.5, width: 0.04, height: 0.2)),
            ],
            box: cells[0][0].union(cells[2][3]))
        #expect(CaptureGrid.includingEdges(cells, of: malformed) == cells)

        // Crossing box triggers retry on original regions, but expanding edge 0 shifts midX outside that crossing box.
        var regions = cells
        regions[1][0] = CGRect(x: 0.20, y: 0.5, width: 0.10, height: 0.2)  // midX = 0.25
        let rows = [["Period", "7", "2", "6"], ["Rate", "10%", "20%", "30%"], ["Delta", "-3", "-1", "-2"]]
        var flat: [CaptureDocumentInput.Cell] = []
        for (r, row) in rows.enumerated() {
            for (c, text) in row.enumerated() {
                var box = regions[r][c]
                if r == 1 && c == 0 {
                    // Clipped label extends left to 0.02, shifting expanded midX to 0.16.
                    box = CGRect(x: 0.02, y: 0.5, width: 0.28, height: 0.2)
                } else if r == 1 && c == 1 {
                    // Crossing box covers original col 0 midX (0.25) and col 1 midX (0.40), but NOT expanded 0.16.
                    box = CGRect(x: 0.22, y: 0.5, width: 0.28, height: 0.2)
                }
                flat.append(.init(text: text, rows: r...r, columns: c...c, box: box))
            }
        }
        var input = CaptureDocumentInput(tables: [.init(cells: flat, box: regions[0][0].union(regions[2][3]))])
        let expanded = CaptureGrid.includingEdges(regions, of: input.tables[0])
        #expect(CaptureGrid.needsRetry(input.tables[0], cells: regions))
        #expect(!CaptureGrid.needsRetry(input.tables[0], cells: expanded))
        CaptureGrid.apply(expected, cells: expanded, sourceCells: regions, index: 0, to: &input)
        #expect(input.tables[0].cells[4].box == expanded[1][0])
        #expect(input.tables[0].cells[5].box == expanded[1][1])
    }

    @Test func retryRequestConfiguresAccurateMinimumTextHeightFraction() {
        let request = DocumentRecognizer.retryTextRequest(
            imageHeight: 1200, languages: [Locale.Language(identifier: "en-US")])
        #expect(request.recognitionLevel == .accurate)
        #expect(!request.usesLanguageCorrection)
        #expect(!request.automaticallyDetectsLanguage)
        #expect(request.minimumTextHeightFraction == TextRecognizer.minimumTextHeightFraction(imageHeight: 1200))
        #expect(request.minimumTextHeightFraction < 1.0 / 32.0)

        let compactRequest = DocumentRecognizer.retryTextRequest(
            imageHeight: 400, minimumBandHeight: 24, languages: [Locale.Language(identifier: "en-US")])
        #expect(compactRequest.minimumTextHeightFraction >= 1.0 / 32.0)

        let tallRequest = DocumentRecognizer.retryTextRequest(
            imageHeight: 1200, minimumBandHeight: 24, languages: [Locale.Language(identifier: "en-US")])
        #expect(tallRequest.minimumTextHeightFraction == TextRecognizer.minimumTextHeightFraction(imageHeight: 1200))
        #expect(tallRequest.minimumTextHeightFraction < 1.0 / 32.0)

        let autoRequest = DocumentRecognizer.retryTextRequest(imageHeight: 1200, languages: [])
        #expect(autoRequest.automaticallyDetectsLanguage)
    }

    @Test func readRecoversContiguousRowFragmentsAndRejectsFragmentConflicts() throws {
        let context = try #require(
            CGContext(
                data: nil, width: 600, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 600, height: 300))
        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        for (r, row) in cells.enumerated() {
            for (c, box) in row.enumerated() {
                context.fill(
                    CGRect(x: box.midX * 600 - 5, y: box.midY * 300 - 12, width: r == 0 && c > 0 ? 10 : 40, height: 24))
            }
        }
        let image = try #require(context.makeImage())
        let grid = try #require(CaptureGrid(image, cells: cells))
        // Untinted table renders to grayscale matching HEAD.
        #expect(grid.image.colorSpace?.model == .monochrome)

        func piece(_ value: String, _ box: CGRect) -> RecognizedPiece {
            let w = CGFloat(grid.image.width), h = CGFloat(grid.image.height)
            return .init(
                text: value,
                box: CGRect(x: box.minX / w, y: 1 - box.maxY / h, width: box.width / w, height: box.height / h))
        }
        // Row 1 split into a 2-cell fragment (cols 1...2) + 1 single cell (col 3).
        let fragmented: [RecognizedPiece] = [
            piece("Period", grid.rows[0][0]),
            piece("726", grid.rows[0][1].union(grid.rows[0][3])),
            piece("Rate", grid.rows[1][0]),
            piece("10% 20%", grid.rows[1][1].union(grid.rows[1][2])),
            piece("30%", grid.rows[1][3]),
            piece("Delta", grid.rows[2][0]),
            piece("-3", grid.rows[2][1]),
            piece("-1 -2", grid.rows[2][2].union(grid.rows[2][3])),
        ]
        #expect(grid.read(fragmented) == expected)

        // Uncorroborated single-block grid rejects unclear accented suffix in single cell.
        #expect(grid.read(fragmented + [piece("20.0äö", grid.rows[1][2])]) == nil)
        let decimalFragmented: [RecognizedPiece] = [
            piece("Period", grid.rows[0][0]),
            piece("726", grid.rows[0][1].union(grid.rows[0][3])),
            piece("Rate", grid.rows[1][0]),
            piece("10.0% 20.0%", grid.rows[1][1].union(grid.rows[1][2])),
            piece("30.0%", grid.rows[1][3]),
            piece("20.0äö", grid.rows[1][2]),
            piece("Delta", grid.rows[2][0]),
            piece("-3 -1 -2", grid.rows[2][1].union(grid.rows[2][3])),
        ]
        #expect(grid.read(decimalFragmented) == nil)

        // With measured 5-run glyph geometry across same-shaped peers, unclear accented Latin suffix is superseded,
        // while real non-Latin units (Cyrillic см, CJK 円) remain protected even with matching geometry.
        let barCtx = try #require(
            CGContext(
                data: nil, width: 800, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        barCtx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        barCtx.fill(CGRect(x: 0, y: 0, width: 800, height: 300))
        barCtx.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        for (r, row) in cells.enumerated() {
            for (c, box) in row.enumerated() {
                if r == 1 && c > 0 {
                    // Five separated vertical strokes spanning 75px (~15px per glyph).
                    let startX = box.midX * 800 - 37.5
                    for k in 0..<5 {
                        barCtx.fill(CGRect(x: startX + CGFloat(k) * 16, y: box.midY * 300 - 12, width: 11, height: 24))
                    }
                } else {
                    barCtx.fill(
                        CGRect(
                            x: box.midX * 800 - 5, y: box.midY * 300 - 12,
                            width: r == 0 && c > 0 ? 10 : 40, height: 24))
                }
            }
        }
        let barImage = try #require(barCtx.makeImage())
        let barGrid = try #require(CaptureGrid(barImage, cells: cells))
        func barPiece(_ value: String, _ box: CGRect) -> RecognizedPiece {
            let w = CGFloat(barGrid.image.width), h = CGFloat(barGrid.image.height)
            return .init(
                text: value,
                box: CGRect(x: box.minX / w, y: 1 - box.maxY / h, width: box.width / w, height: box.height / h))
        }
        let barBase: [RecognizedPiece] = [
            barPiece("Period", barGrid.rows[0][0]),
            barPiece("726", barGrid.rows[0][1].union(barGrid.rows[0][3])),
            barPiece("Rate", barGrid.rows[1][0]),
            barPiece("10.0% 20.0%", barGrid.rows[1][1].union(barGrid.rows[1][2])),
            barPiece("30.0%", barGrid.rows[1][3]),
            barPiece("Delta", barGrid.rows[2][0]),
            barPiece("-3 -1 -2", barGrid.rows[2][1].union(barGrid.rows[2][3])),
        ]
        #expect(
            barGrid.read(barBase + [barPiece("20.0äö", barGrid.rows[1][2])])?[1] == [
                "Rate", "10.0%", "20.0%", "30.0%",
            ])
        #expect(barGrid.read(barBase + [barPiece("20.0см", barGrid.rows[1][2])]) == nil)
        #expect(barGrid.read(barBase + [barPiece("20円", barGrid.rows[1][2])]) == nil)

        // Conflicting overlapping fragments reject.
        let conflicting = fragmented + [piece("25% 30%", grid.rows[1][2].union(grid.rows[1][3]))]
        #expect(grid.read(conflicting) == nil)
    }

    @Test func repairsDamagedNumericArtifactsWhileProtectingRealUnitsAndNonAsciiUnits() {
        // Unambiguous ASCII OCR-confusable letters recover without extra geometry.
        for (damaged, expectedValue) in [
            ("1O%", "10%"),
            ("10O", "100"),
            ("7S.8%", "75.8%"),
        ] {
            var input = sample()
            input.tables[0].cells[5].text = damaged
            var retry = expected
            retry[1][1] = expectedValue
            CaptureGrid.apply(retry, cells: cells, index: 0, to: &input)
            #expect(input.tables[0].cells[5].text == expectedValue, "Expected \(damaged) -> \(expectedValue)")
        }

        // Unclear accented Latin suffixes (including 4 spurious accented letters) require measured corroboration.
        let decimalBoxes: [[CGRect]] = [
            [
                CGRect(x: 0, y: 0, width: 80, height: 24), CGRect(x: 0, y: 0, width: 14, height: 24),
                CGRect(x: 0, y: 0, width: 14, height: 24), CGRect(x: 0, y: 0, width: 14, height: 24),
            ],
            [
                CGRect(x: 0, y: 0, width: 60, height: 24), CGRect(x: 0, y: 0, width: 75, height: 24),
                CGRect(x: 0, y: 0, width: 75, height: 24), CGRect(x: 0, y: 0, width: 76, height: 24),
            ],
            [
                CGRect(x: 0, y: 0, width: 70, height: 24), CGRect(x: 0, y: 0, width: 30, height: 24),
                CGRect(x: 0, y: 0, width: 30, height: 24), CGRect(x: 0, y: 0, width: 30, height: 24),
            ],
        ]
        let decimalInk = [[6, 1, 1, 1], [4, 5, 5, 5], [5, 2, 2, 2]]
        for (damaged, peerRow, targetValue, ink, boxes) in [
            ("75.8äö", ["Rate", "75.8%", "20.0%", "30.0%"], "75.8%", decimalInk, decimalBoxes),
            ("75.8äöüé", ["Rate", "75.8%", "20.0%", "30.0%"], "75.8%", decimalInk, decimalBoxes),
            ("75.8øå", ["Rate", "75.82", "20.15", "30.40"], "75.82", decimalInk, decimalBoxes),
            (
                "10äö", ["Rate", "10%", "20%", "30%"], "10%",
                [[6, 1, 1, 1], [4, 3, 3, 3], [5, 2, 2, 2]],
                [
                    decimalBoxes[0],
                    [
                        CGRect(x: 0, y: 0, width: 60, height: 24), CGRect(x: 0, y: 0, width: 45, height: 24),
                        CGRect(x: 0, y: 0, width: 45, height: 24), CGRect(x: 0, y: 0, width: 46, height: 24),
                    ],
                    decimalBoxes[2],
                ]
            ),
        ] {
            var base = sample()
            base.tables[0].cells[5].text = damaged
            base.tables[0].cells[6].text = peerRow[2]
            base.tables[0].cells[7].text = peerRow[3]
            var retry = expected
            retry[1] = peerRow

            // Rejected without measured pixel evidence.
            var uncorroborated = base
            CaptureGrid.apply(retry, cells: cells, index: 0, to: &uncorroborated)
            #expect(uncorroborated.tables[0].cells[5].text == damaged)

            // Rejected when glyph box is clearly wider than peers.
            var wideBoxes = boxes
            wideBoxes[1][1].size.width += 20
            var wideInput = base
            CaptureGrid.apply(retry, cells: cells, index: 0, to: &wideInput, inkRuns: ink, glyphBoxes: wideBoxes)
            #expect(wideInput.tables[0].cells[5].text == damaged)

            // Accepted when ink runs, glyph-box widths, and peer format all corroborate.
            var corroborated = base
            CaptureGrid.apply(retry, cells: cells, index: 0, to: &corroborated, inkRuns: ink, glyphBoxes: boxes)
            #expect(corroborated.tables[0].cells[5].text == targetValue, "Expected \(damaged) -> \(targetValue)")
        }

        // Safety: real non-Latin units, currency, and ASCII units must NEVER be overwritten even when
        // all sibling cells agree and measured geometry matches (regression for partial-row nil-replacement bypass).
        let intBoxes: [[CGRect]] = [
            decimalBoxes[0],
            [
                CGRect(x: 0, y: 0, width: 60, height: 24), CGRect(x: 0, y: 0, width: 45, height: 24),
                CGRect(x: 0, y: 0, width: 45, height: 24), CGRect(x: 0, y: 0, width: 46, height: 24),
            ],
            decimalBoxes[2],
        ]
        let intInk = [[6, 1, 1, 1], [4, 3, 3, 3], [5, 2, 2, 2]]
        for (unitText, replacement, peer2, peer3, ink, boxes) in [
            ("10円", "100", "200", "300", intInk, intBoxes),
            ("10円", "10", "20", "30", [[6, 1, 1, 1], [4, 2, 2, 2], [5, 2, 2, 2]], intBoxes),
            ("10円", "10%", "20%", "30%", intInk, intBoxes),
            ("10см", "10%", "20%", "30%", intInk, intBoxes),
            ("10см", "100", "200", "300", intInk, intBoxes),
            ("10.5см", "10.5", "20.5", "30.5", [[6, 1, 1, 1], [4, 4, 4, 4], [5, 2, 2, 2]], decimalBoxes),
            ("10μm", "100", "200", "300", intInk, intBoxes),
            ("10€", "100", "200", "300", intInk, intBoxes),
            ("10m", "100", "200", "300", intInk, intBoxes),
            ("10 m", "10", "20", "30", [[6, 1, 1, 1], [4, 2, 2, 2], [5, 2, 2, 2]], intBoxes),
            ("10l", "10", "20", "30", [[6, 1, 1, 1], [4, 2, 2, 2], [5, 2, 2, 2]], intBoxes),
            ("10äö", "10", "20", "30", [[6, 1, 1, 1], [4, 2, 2, 2], [5, 2, 2, 2]], intBoxes),
        ] {
            var input = sample()
            input.tables[0].cells[5].text = unitText
            input.tables[0].cells[6].text = peer2
            input.tables[0].cells[7].text = peer3
            var retry = expected
            retry[1] = ["Rate", replacement, peer2, peer3]
            CaptureGrid.apply(retry, cells: cells, index: 0, to: &input, inkRuns: ink, glyphBoxes: boxes)
            #expect(input.tables[0].cells[5].text == unitText, "Must protect \(unitText) from \(replacement)")
            #expect(input.lists.count == 1)
        }

        // Partial-row fallback rejects collapsed unit cells ("10см 20см") while allowing valid partial numeric rows.
        var collapsedUnits = sample()
        collapsedUnits.tables[0].cells[5].text = "10см 20см"
        collapsedUnits.tables[0].cells[6].text = ""
        collapsedUnits.tables[0].cells[7].text = "30%"
        CaptureGrid.apply(expected, cells: cells, index: 0, to: &collapsedUnits, inkRuns: intInk, glyphBoxes: intBoxes)
        #expect(collapsedUnits.tables[0].cells[5].text == "10см 20см")

        var partialNumeric = sample()
        partialNumeric.tables[0].cells[5].text = "10% 20%"
        partialNumeric.tables[0].cells[6].text = ""
        partialNumeric.tables[0].cells[7].text = "30%"
        CaptureGrid.apply(expected, cells: cells, index: 0, to: &partialNumeric)
        #expect(CaptureDocument(partialNumeric).blocks.first == .table(expected))

        // Damaged numeric header cell ("2O") is repaired instead of misclassified as an intact text header.
        var damagedHeader = sample()
        damagedHeader.tables[0].cells[2].text = "2O"
        var repairedHeader = expected
        repairedHeader[0][2] = "20"
        CaptureGrid.apply(repairedHeader, cells: cells, index: 0, to: &damagedHeader)
        #expect(damagedHeader.tables[0].cells[2].text == "20")
    }

    @Test func repairsSingleCyrillicHeaderLookalikeOnlyWithCompactGroupedOCRAndNeighbors() {
        let fiveCol = (0..<3).map { r in
            (0..<5).map { c in
                CGRect(x: CGFloat(c) * 0.2, y: 0.7 - CGFloat(r) * 0.2, width: 0.2, height: 0.2)
            }
        }
        let targetRows = [
            ["Period", "1", "2", "3", "4"],
            ["Rate", "10%", "20%", "30%", "40%"],
            ["Delta", "-3", "-1", "-2", "-4"],
        ]
        func makeInput(header: [String]) -> CaptureDocumentInput {
            let rows = [header, targetRows[1], targetRows[2]]
            let flat = rows.enumerated().flatMap { r, row in
                row.enumerated().map { c, text in
                    CaptureDocumentInput.Cell(text: text, rows: r...r, columns: c...c, box: fiveCol[r][c])
                }
            }
            return CaptureDocumentInput(tables: [
                .init(cells: flat, box: fiveCol[0][0].union(fiveCol[2][4]))
            ])
        }
        let validInk = [[6, 1, 1, 1, 1], [4, 3, 3, 3, 3], [5, 2, 2, 2, 2]]
        let compactCols: Set<Int> = [1, 2, 3, 4]

        // Positive: single Cyrillic Ze (U+0417) with compact grouped OCR, 1 glyph/cell, >=2 matching neighbors.
        var valid = makeInput(header: ["Period", "1", "2", "\u{0417}", "4"])
        #expect(CaptureGrid.needsRetry(valid.tables[0], cells: fiveCol))
        CaptureGrid.apply(
            targetRows, cells: fiveCol, index: 0, to: &valid,
            inkRuns: validInk, compactHeaderColumns: compactCols)
        #expect(CaptureDocument(valid).blocks == [.table(targetRows)])
        #expect(!CaptureGrid.needsRetry(valid.tables[0], cells: fiveCol))

        // Positive: omitted neighbor + single Cyrillic lookalike still has 2 matching numeric neighbors.
        var withOmitted = makeInput(header: ["Period", "", "2", "\u{0417}", "4"])
        CaptureGrid.apply(
            targetRows, cells: fiveCol, index: 0, to: &withOmitted,
            inkRuns: validInk, compactHeaderColumns: compactCols)
        #expect(CaptureDocument(withOmitted).blocks == [.table(targetRows)])

        // Negative: without compact grouped OCR, repair is refused.
        var noCompact = makeInput(header: ["Period", "1", "2", "\u{0417}", "4"])
        CaptureGrid.apply(targetRows, cells: fiveCol, index: 0, to: &noCompact, inkRuns: validInk)
        #expect(noCompact.tables[0].cells[3].text == "\u{0417}")

        // Negative: more than one ink run per header cell refuses repair.
        var badInk = validInk
        badInk[0][3] = 2
        var multiGlyph = makeInput(header: ["Period", "1", "2", "\u{0417}", "4"])
        CaptureGrid.apply(
            targetRows, cells: fiveCol, index: 0, to: &multiGlyph,
            inkRuns: badInk, compactHeaderColumns: compactCols)
        #expect(multiGlyph.tables[0].cells[3].text == "\u{0417}")

        // Negative: another disagreement, two Cyrillic letters, non-lookalike Cyrillic, or Latin letter refuse repair.
        for badHeader in [
            ["Period", "1", "2", "\u{0417}", "5"],
            ["Period", "1", "\u{0417}", "\u{0412}", "4"],
            ["Period", "1", "2", "\u{0410}", "4"],
            ["Period", "1", "2", "A", "4"],
        ] {
            var input = makeInput(header: badHeader)
            var retry = targetRows
            if badHeader[3] == "\u{0412}" { retry[0] = ["Period", "1", "3", "8", "4"] }
            CaptureGrid.apply(
                retry, cells: fiveCol, index: 0, to: &input,
                inkRuns: validInk, compactHeaderColumns: compactCols)
            #expect(input.tables[0].cells[3].text == badHeader[3])
        }

        // Negative: lookalike mapped to non-matching digit (Cyrillic Ze -> "8") refuses repair.
        var wrongDigit = makeInput(header: ["Period", "1", "2", "\u{0417}", "4"])
        var wrongRetry = targetRows
        wrongRetry[0][3] = "8"
        CaptureGrid.apply(
            wrongRetry, cells: fiveCol, index: 0, to: &wrongDigit,
            inkRuns: validInk, compactHeaderColumns: compactCols)
        #expect(wrongDigit.tables[0].cells[3].text == "\u{0417}")

        // Negative: fewer than two matching numeric neighbors refuses repair.
        let threeCol = (0..<3).map { r in
            (0..<3).map { c in
                CGRect(x: CGFloat(c) * 0.3, y: 0.7 - CGFloat(r) * 0.2, width: 0.3, height: 0.2)
            }
        }
        let smallRows = [["Period", "1", "\u{0417}"], ["Rate", "10%", "20%"], ["Delta", "-3", "-1"]]
        var smallInput = CaptureDocumentInput(tables: [
            .init(
                cells: smallRows.enumerated().flatMap { r, row in
                    row.enumerated().map { c, text in
                        CaptureDocumentInput.Cell(text: text, rows: r...r, columns: c...c, box: threeCol[r][c])
                    }
                }, box: threeCol[0][0].union(threeCol[2][2]))
        ])
        #expect(!CaptureGrid.needsRetry(smallInput.tables[0], cells: threeCol))
        CaptureGrid.apply(
            [["Period", "1", "3"], ["Rate", "10%", "20%"], ["Delta", "-3", "-1"]],
            cells: threeCol, index: 0, to: &smallInput,
            inkRuns: [[6, 1, 1], [4, 3, 3], [5, 2, 2]], compactHeaderColumns: [1, 2])
        #expect(smallInput.tables[0].cells[2].text == "\u{0417}")
    }

    @Test func dropsSingleExtraFractionalPercentDigitOnlyWithStrongPeerGeometry() {
        let fiveCol = (0..<3).map { r in
            (0..<5).map { c in
                CGRect(x: CGFloat(c) * 0.2, y: 0.7 - CGFloat(r) * 0.2, width: 0.2, height: 0.2)
            }
        }
        let targetRows = [
            ["Period", "7", "2", "6", "4"],
            ["Rate", "75.8%", "62.4%", "20.0%", "30.0%"],
            ["Delta", "-3", "-1", "-2", "-4"],
        ]
        func makeInput(rateRow: [String]) -> CaptureDocumentInput {
            let rows = [targetRows[0], rateRow, targetRows[2]]
            let flat = rows.enumerated().flatMap { r, row in
                row.enumerated().map { c, text in
                    CaptureDocumentInput.Cell(text: text, rows: r...r, columns: c...c, box: fiveCol[r][c])
                }
            }
            return CaptureDocumentInput(tables: [
                .init(cells: flat, box: fiveCol[0][0].union(fiveCol[2][4]))
            ])
        }
        let tightBoxes: [[CGRect]] = [
            [
                CGRect(x: 0, y: 0, width: 80, height: 24), CGRect(x: 0, y: 0, width: 14, height: 24),
                CGRect(x: 0, y: 0, width: 14, height: 24), CGRect(x: 0, y: 0, width: 14, height: 24),
                CGRect(x: 0, y: 0, width: 14, height: 24),
            ],
            [
                CGRect(x: 0, y: 0, width: 60, height: 24), CGRect(x: 0, y: 0, width: 75, height: 24),
                CGRect(x: 0, y: 0, width: 74, height: 24), CGRect(x: 0, y: 0, width: 75, height: 24),
                CGRect(x: 0, y: 0, width: 76, height: 24),
            ],
            [
                CGRect(x: 0, y: 0, width: 70, height: 24), CGRect(x: 0, y: 0, width: 30, height: 24),
                CGRect(x: 0, y: 0, width: 30, height: 24), CGRect(x: 0, y: 0, width: 30, height: 24),
                CGRect(x: 0, y: 0, width: 30, height: 24),
            ],
        ]
        let equalInk = [[6, 1, 1, 1, 1], [4, 5, 5, 5, 5], [5, 2, 2, 2, 2]]

        // Positive: tight peer widths (74-76px vs ~15px digit width) + equal ink runs + fixed decimal format.
        var valid = makeInput(rateRow: ["Rate", "75.81%", "62.4%", "20.0%", "30.0%"])
        #expect(CaptureGrid.needsRetry(valid.tables[0], cells: fiveCol))
        CaptureGrid.apply(targetRows, cells: fiveCol, index: 0, to: &valid, inkRuns: equalInk, glyphBoxes: tightBoxes)
        #expect(CaptureDocument(valid).blocks == [.table(targetRows)])
        #expect(!CaptureGrid.needsRetry(valid.tables[0], cells: fiveCol))

        // Positive: combined extra trailing digit + 4 spurious accented letters in same row with agreeing peers.
        var combined = makeInput(rateRow: ["Rate", "75.81%", "62.4äöüé", "20.0%", "30.0%"])
        CaptureGrid.apply(
            targetRows, cells: fiveCol, index: 0, to: &combined, inkRuns: equalInk, glyphBoxes: tightBoxes)
        #expect(CaptureDocument(combined).blocks == [.table(targetRows)])

        // Negative: genuinely wider target box (89px vs 75px peers) proves the extra digit is real.
        var wideBoxes = tightBoxes
        wideBoxes[1][1].size.width = 89
        var wideTarget = makeInput(rateRow: ["Rate", "75.81%", "62.4%", "20.0%", "30.0%"])
        CaptureGrid.apply(
            targetRows, cells: fiveCol, index: 0, to: &wideTarget, inkRuns: equalInk, glyphBoxes: wideBoxes)
        #expect(wideTarget.tables[0].cells[6].text == "75.81%")

        // Negative: mismatched ink runs reject even with tight widths.
        var badInk = equalInk
        badInk[1][1] = 6
        var mismatchInk = makeInput(rateRow: ["Rate", "75.81%", "62.4%", "20.0%", "30.0%"])
        CaptureGrid.apply(
            targetRows, cells: fiveCol, index: 0, to: &mismatchInk, inkRuns: badInk, glyphBoxes: tightBoxes)
        #expect(mismatchInk.tables[0].cells[6].text == "75.81%")

        // Negative: wide peer spread (proportional widths) rejects.
        var spreadBoxes = tightBoxes
        spreadBoxes[1][2].size.width = 58
        spreadBoxes[1][4].size.width = 78
        var wideSpread = makeInput(rateRow: ["Rate", "75.81%", "62.4%", "20.0%", "30.0%"])
        CaptureGrid.apply(
            targetRows, cells: fiveCol, index: 0, to: &wideSpread, inkRuns: equalInk, glyphBoxes: spreadBoxes)
        #expect(wideSpread.tables[0].cells[6].text == "75.81%")

        // Negative: integer percentages must NEVER be shortened even with identical widths and ink runs.
        var intTarget = targetRows
        intTarget[1] = ["Rate", "10%", "20%", "30%", "40%"]
        var intInput = makeInput(rateRow: ["Rate", "100%", "20%", "30%", "40%"])
        let intBoxes: [[CGRect]] = [
            tightBoxes[0],
            [
                CGRect(x: 0, y: 0, width: 60, height: 24), CGRect(x: 0, y: 0, width: 45, height: 24),
                CGRect(x: 0, y: 0, width: 45, height: 24), CGRect(x: 0, y: 0, width: 45, height: 24),
                CGRect(x: 0, y: 0, width: 46, height: 24),
            ],
            tightBoxes[2],
        ]
        CaptureGrid.apply(
            intTarget, cells: fiveCol, index: 0, to: &intInput,
            inkRuns: [[6, 1, 1, 1, 1], [4, 3, 3, 3, 3], [5, 2, 2, 2, 2]], glyphBoxes: intBoxes)
        #expect(intInput.tables[0].cells[6].text == "100%")

        // Negative: two extra digits, non-prefix digit swap, or mixed decimal peers all reject.
        for badRate in [
            ["Rate", "75.812%", "62.4%", "20.0%", "30.0%"],
            ["Rate", "75.91%", "62.4%", "20.0%", "30.0%"],
            ["Rate", "75.81%", "62.40%", "20.0%", "30.0%"],
        ] {
            var input = makeInput(rateRow: badRate)
            var retry = targetRows
            if badRate[2] == "62.40%" { retry[1][2] = "62.40%" }
            CaptureGrid.apply(retry, cells: fiveCol, index: 0, to: &input, inkRuns: equalInk, glyphBoxes: tightBoxes)
            #expect(input.tables[0].cells[6].text == badRate[1])
        }

        // Negative: fewer than 2 same-shaped peers (only 1 two-digit peer) rejects.
        var mixedShape = makeInput(rateRow: ["Rate", "75.81%", "6.4%", "2.0%", "30.0%"])
        var mixedRetry = targetRows
        mixedRetry[1] = ["Rate", "75.8%", "6.4%", "2.0%", "30.0%"]
        CaptureGrid.apply(
            mixedRetry, cells: fiveCol, index: 0, to: &mixedShape, inkRuns: equalInk, glyphBoxes: tightBoxes)
        #expect(mixedShape.tables[0].cells[6].text == "75.81%")
    }

    @Test func dedupRemovesSlightlyOverlappingTableRowWithoutAbsorbingDisjointCaption() {
        var input = sample()
        let tableBounds = cells.joined().reduce(CGRect.null) { $0.union($1) }
        // A duplicate bottom row line protruding slightly below tableBounds still intersects tableBounds.
        let protrudingRow = CGRect(x: 0.25, y: tableBounds.minY - 0.02, width: 0.4, height: 0.04)
        // A disjoint caption just below tableBounds does not intersect tableBounds.
        let disjointCaption = CGRect(x: 0.1, y: tableBounds.minY - 0.038, width: 0.36, height: 0.03)
        input.paragraphs = [
            .init(
                lines: [
                    .init(text: "-3 -1 -2", box: protrudingRow),
                    .init(text: "Caption stays.", box: disjointCaption),
                ],
                box: protrudingRow.union(disjointCaption))
        ]
        input.lists = [
            .init(
                items: [.init(text: "3 -1 -2", marker: "-", kind: .unordered, box: protrudingRow)],
                box: protrudingRow)
        ]
        CaptureGrid.apply(expected, cells: cells, index: 0, to: &input)
        let doc = CaptureDocument(input)
        #expect(doc.blocks == [.table(expected), .paragraph("Caption stays.")])
        #expect(!doc.text.contains("3 -1 -2"))
    }

    @Test func rejectsConflictingSpacedGroupedAndLabelPrefixedNumericCells() {
        // Damaged full row containing intact conflicting numbers must reject even if the damaged token matches.
        for retryRate in [["Rate", "10%", "20%", "30%"], ["Rate", "10%", "20%", "75%"]] {
            var input = sample()
            input.tables[0].cells[5].text = ""
            input.tables[0].cells[6].text = "99% 88% 7S%"
            input.tables[0].cells[7].text = ""
            var retry = expected
            retry[1] = retryRate
            CaptureGrid.apply(retry, cells: cells, index: 0, to: &input)
            #expect(input.tables[0].cells[6].text == "99% 88% 7S%")
            #expect(input.lists.count == 1)
        }

        // Positive control: damaged full row whose intact tokens agree repairs cleanly.
        var matchingDamagedRow = sample()
        matchingDamagedRow.tables[0].cells[5].text = ""
        matchingDamagedRow.tables[0].cells[6].text = "10% 20% 7S%"
        matchingDamagedRow.tables[0].cells[7].text = ""
        var retry75 = expected
        retry75[1] = ["Rate", "10%", "20%", "75%"]
        CaptureGrid.apply(retry75, cells: cells, index: 0, to: &matchingDamagedRow)
        #expect(CaptureDocument(matchingDamagedRow).blocks.first == .table(retry75))

        // Label-prefixed single cell conflict ("Rate 99%" vs "10%") rejects; agreeing ("Rate 10%") accepts.
        var labelPrefixedConflict = sample()
        labelPrefixedConflict.tables[0].cells[5].text = "Rate 99%"
        CaptureGrid.apply(expected, cells: cells, index: 0, to: &labelPrefixedConflict)
        #expect(labelPrefixedConflict.tables[0].cells[5].text == "Rate 99%")

        var labelPrefixedAgree = sample()
        labelPrefixedAgree.tables[0].cells[5].text = "Rate 10%"
        CaptureGrid.apply(expected, cells: cells, index: 0, to: &labelPrefixedAgree)
        #expect(CaptureDocument(labelPrefixedAgree).blocks.first == .table(expected))

        // Spaced numeric cell conflicts ("99. 5%" vs "10.5%", "99 %" vs "10%") reject; agreeing spaced cells accept.
        var decimalRetry = expected
        decimalRetry[1] = ["Rate", "10.5%", "20.0%", "30.0%"]
        var spacedConflict = sample()
        spacedConflict.tables[0].cells[5].text = "99. 5%"
        spacedConflict.tables[0].cells[6].text = "20.0%"
        spacedConflict.tables[0].cells[7].text = "30.0%"
        CaptureGrid.apply(decimalRetry, cells: cells, index: 0, to: &spacedConflict)
        #expect(spacedConflict.tables[0].cells[5].text == "99. 5%")

        var spacedAgree = sample()
        spacedAgree.tables[0].cells[5].text = "10. 5%"
        spacedAgree.tables[0].cells[6].text = "20.0%"
        spacedAgree.tables[0].cells[7].text = "30.0%"
        CaptureGrid.apply(decimalRetry, cells: cells, index: 0, to: &spacedAgree)
        #expect(CaptureDocument(spacedAgree).blocks.first == .table(decimalRetry))

        var spacedPercentConflict = sample()
        spacedPercentConflict.tables[0].cells[5].text = "99 %"
        CaptureGrid.apply(expected, cells: cells, index: 0, to: &spacedPercentConflict)
        #expect(spacedPercentConflict.tables[0].cells[5].text == "99 %")

        var spacedPercentAgree = sample()
        spacedPercentAgree.tables[0].cells[5].text = "10 %"
        CaptureGrid.apply(expected, cells: cells, index: 0, to: &spacedPercentAgree)
        #expect(CaptureDocument(spacedPercentAgree).blocks.first == .table(expected))

        // Pure partial numeric conflicts must reject.
        for partial in ["99% 88%", "10% 99%", "99% 20%"] {
            var input = sample()
            input.tables[0].cells[5].text = partial
            input.tables[0].cells[6].text = ""
            input.tables[0].cells[7].text = "30%"
            CaptureGrid.apply(expected, cells: cells, index: 0, to: &input)
            #expect(input.tables[0].cells[5].text == partial)
        }

        // Damaged or conflicting label-prefixed rows in value cells or column 0 cannot bypass.
        for badLabelPrefixed in ["Rate 99% 88% 7S%", "Rate 99% 20% 30%", "Rate 99% 88%"] {
            var inValueCol = sample()
            inValueCol.tables[0].cells[5].text = ""
            inValueCol.tables[0].cells[6].text = badLabelPrefixed
            inValueCol.tables[0].cells[7].text = ""
            CaptureGrid.apply(retry75, cells: cells, index: 0, to: &inValueCol)
            #expect(inValueCol.tables[0].cells[6].text == badLabelPrefixed)

            var inLabelCol = sample()
            inLabelCol.tables[0].cells[4].text = badLabelPrefixed
            inLabelCol.tables[0].cells[4].box = cells[1][0].union(cells[1][3])
            inLabelCol.tables[0].cells[5].text = ""
            inLabelCol.tables[0].cells[6].text = ""
            inLabelCol.tables[0].cells[7].text = ""
            CaptureGrid.apply(retry75, cells: cells, index: 0, to: &inLabelCol)
            #expect(inLabelCol.tables[0].cells[4].text == badLabelPrefixed)
        }

        // Positive control: damaged label-prefixed row whose intact tokens agree repairs cleanly.
        var validLabelPrefixedDamaged = sample()
        validLabelPrefixedDamaged.tables[0].cells[5].text = ""
        validLabelPrefixedDamaged.tables[0].cells[6].text = "Rate 10% 20% 7S%"
        validLabelPrefixedDamaged.tables[0].cells[7].text = ""
        CaptureGrid.apply(retry75, cells: cells, index: 0, to: &validLabelPrefixedDamaged)
        #expect(CaptureDocument(validLabelPrefixedDamaged).blocks.first == .table(retry75))

        // Multiline cell combining adjacent table rows repairs cleanly, while a conflicting line rejects.
        var stackedRows = sample()
        stackedRows.tables[0].cells[5].text = ""
        stackedRows.tables[0].cells[6].text = "10% 20% 30%\n-3 -1 -2"
        stackedRows.tables[0].cells[7].text = ""
        CaptureGrid.apply(expected, cells: cells, index: 0, to: &stackedRows)
        #expect(CaptureDocument(stackedRows).blocks.first == .table(expected))

        var conflictingMultiline = sample()
        conflictingMultiline.tables[0].cells[5].text = ""
        conflictingMultiline.tables[0].cells[6].text = "10% 20% 30%\n99% 88% 77%"
        conflictingMultiline.tables[0].cells[7].text = ""
        CaptureGrid.apply(expected, cells: cells, index: 0, to: &conflictingMultiline)
        #expect(conflictingMultiline.tables[0].cells[6].text == "10% 20% 30%\n99% 88% 77%")
    }

    @Test func rejectsMismatchedDamagedNumericArtifactsAndLooseUnclearSuffixes() {
        // Every intact character must agree, I/l only map to 1, O/o only map to 0 (even with %),
        // and other ASCII percent letters only map to ASCII digits.
        for (damaged, badReplacement) in [
            ("1O%", "99%"),
            ("1O%", "19%"),
            ("1I%", "17%"),
            ("1l%", "17%"),
            ("-I", "+9"),
            ("-I", "-9"),
            ("7S.8%", "12.3%"),
            ("7S.8%", "75.9%"),
            ("7S.O%", "75.9%"),
            ("7S8%", "7.8%"),
        ] {
            var input = sample()
            input.tables[0].cells[5].text = damaged
            var retry = expected
            retry[1][1] = badReplacement
            CaptureGrid.apply(retry, cells: cells, index: 0, to: &input)
            #expect(input.tables[0].cells[5].text == damaged, "Must reject \(damaged) -> \(badReplacement)")
            #expect(input.lists.count == 1)
        }

        // Positive controls: exact agreement with I/l->1, O/o->0, and ASCII digit substitution in %.
        for (damaged, goodReplacement) in [("-I", "-1"), ("7S.O%", "75.0%")] {
            var input = sample()
            input.tables[0].cells[5].text = damaged
            var retry = expected
            retry[1][1] = goodReplacement
            CaptureGrid.apply(retry, cells: cells, index: 0, to: &input)
            #expect(input.tables[0].cells[5].text == goodReplacement)
        }

        // Unclear damaged suffix extra-digit rule requires a decimal % and exact normPrefix.dropLast() + "%".
        let decimalBoxes: [[CGRect]] = [
            [
                CGRect(x: 0, y: 0, width: 80, height: 24), CGRect(x: 0, y: 0, width: 14, height: 24),
                CGRect(x: 0, y: 0, width: 14, height: 24), CGRect(x: 0, y: 0, width: 14, height: 24),
            ],
            [
                CGRect(x: 0, y: 0, width: 60, height: 24), CGRect(x: 0, y: 0, width: 75, height: 24),
                CGRect(x: 0, y: 0, width: 75, height: 24), CGRect(x: 0, y: 0, width: 76, height: 24),
            ],
            [
                CGRect(x: 0, y: 0, width: 70, height: 24), CGRect(x: 0, y: 0, width: 30, height: 24),
                CGRect(x: 0, y: 0, width: 30, height: 24), CGRect(x: 0, y: 0, width: 30, height: 24),
            ],
        ]
        let decimalInk = [[6, 1, 1, 1], [4, 5, 5, 5], [5, 2, 2, 2]]
        for (damaged, replacement, peers, ink, boxes) in [
            ("75äö", "79.8%", ["20.0%", "30.0%"], decimalInk, decimalBoxes),
            ("75.81äö", "75.89%", ["20.00%", "30.00%"], [[6, 1, 1, 1], [4, 6, 6, 6], [5, 2, 2, 2]], decimalBoxes),
            (
                "751äö", "75%", ["20%", "30%"],
                [[6, 1, 1, 1], [4, 3, 3, 3], [5, 2, 2, 2]],
                [
                    decimalBoxes[0],
                    [
                        CGRect(x: 0, y: 0, width: 60, height: 24), CGRect(x: 0, y: 0, width: 45, height: 24),
                        CGRect(x: 0, y: 0, width: 45, height: 24), CGRect(x: 0, y: 0, width: 46, height: 24),
                    ],
                    decimalBoxes[2],
                ]
            ),
        ] {
            var input = sample()
            input.tables[0].cells[5].text = damaged
            input.tables[0].cells[6].text = peers[0]
            input.tables[0].cells[7].text = peers[1]
            var retry = expected
            retry[1] = ["Rate", replacement, peers[0], peers[1]]
            CaptureGrid.apply(retry, cells: cells, index: 0, to: &input, inkRuns: ink, glyphBoxes: boxes)
            #expect(input.tables[0].cells[5].text == damaged, "Must reject \(damaged) -> \(replacement)")
        }

        // Positive control: exact single extra digit before garbled suffix on decimal % with corroborated geometry.
        var validExtraDigitSuffix = sample()
        validExtraDigitSuffix.tables[0].cells[5].text = "75.81äö"
        validExtraDigitSuffix.tables[0].cells[6].text = "20.0%"
        validExtraDigitSuffix.tables[0].cells[7].text = "30.0%"
        var decimalTarget = expected
        decimalTarget[1] = ["Rate", "75.8%", "20.0%", "30.0%"]
        CaptureGrid.apply(
            decimalTarget, cells: cells, index: 0, to: &validExtraDigitSuffix,
            inkRuns: decimalInk, glyphBoxes: decimalBoxes)
        #expect(validExtraDigitSuffix.tables[0].cells[5].text == "75.8%")
    }

    @Test func readResultHandlesThreeColumnCompactGroupedHeaderWithoutSelfConflict() throws {
        let threeColCells = (0..<3).map { r in
            (0..<3).map { c in
                CGRect(x: 0.1 + CGFloat(c) * 0.25, y: 0.7 - CGFloat(r) * 0.2, width: 0.25, height: 0.2)
            }
        }
        let context = try #require(
            CGContext(
                data: nil, width: 600, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 600, height: 300))
        context.setFillColor(gray: 0, alpha: 1)
        for (r, row) in threeColCells.enumerated() {
            for (c, box) in row.enumerated() {
                let gw: CGFloat = (r == 0 && c > 0) ? 10 : 40
                context.fill(CGRect(x: box.midX * 600 - gw / 2, y: box.midY * 300 - 12, width: gw, height: 24))
            }
        }
        let image = try #require(context.makeImage())
        let grid = try #require(CaptureGrid(image, cells: threeColCells))
        #expect(grid.compact)
        func piece(_ value: String, _ box: CGRect) -> RecognizedPiece {
            let w = CGFloat(grid.image.width), h = CGFloat(grid.image.height)
            return .init(
                text: value,
                box: CGRect(x: box.minX / w, y: 1 - box.maxY / h, width: box.width / w, height: box.height / h))
        }
        let headerSpan = grid.rows[0][1].union(grid.rows[0][2])
        let body: [RecognizedPiece] = [
            piece("Rate", grid.rows[1][0]),
            piece("10%", grid.rows[1][1]),
            piece("20%", grid.rows[1][2]),
            piece("Delta", grid.rows[2][0]),
            piece("-3", grid.rows[2][1]),
            piece("-1", grid.rows[2][2]),
        ]
        // Grouped observation "72" and "AB" (width 10, height 24 glyphs) must not conflict with itself as a single.
        let numericResult = grid.readResult([piece("Period", grid.rows[0][0]), piece("72", headerSpan)] + body)
        #expect(
            numericResult
                == .init(
                    rows: [["Period", "7", "2"], ["Rate", "10%", "20%"], ["Delta", "-3", "-1"]],
                    compactHeaderColumns: [1, 2]))
        let letterResult = grid.readResult([piece("Group", grid.rows[0][0]), piece("AB", headerSpan)] + body)
        #expect(
            letterResult
                == .init(
                    rows: [["Group", "A", "B"], ["Rate", "10%", "20%"], ["Delta", "-3", "-1"]],
                    compactHeaderColumns: [1, 2]))

        // Genuine conflicting single alongside the grouped observation must still reject.
        #expect(
            grid.readResult(
                [piece("Period", grid.rows[0][0]), piece("72", headerSpan), piece("9", grid.rows[0][1])] + body) == nil
        )

        // A single observation must never be reused across multiple compact single cells.
        let narrowCtx = try #require(
            CGContext(
                data: nil, width: 600, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        narrowCtx.setFillColor(gray: 1, alpha: 1)
        narrowCtx.fill(CGRect(x: 0, y: 0, width: 600, height: 300))
        narrowCtx.setFillColor(gray: 0, alpha: 1)
        for (r, row) in threeColCells.enumerated() {
            for (c, box) in row.enumerated() {
                let gw: CGFloat = (r == 0 && c > 0) ? 6 : 40
                narrowCtx.fill(CGRect(x: box.midX * 600 - gw / 2, y: box.midY * 300 - 12, width: gw, height: 24))
            }
        }
        let narrowImage = try #require(narrowCtx.makeImage())
        let narrowGrid = try #require(CaptureGrid(narrowImage, cells: threeColCells))
        #expect(narrowGrid.compact)
        func narrowPiece(_ value: String, _ box: CGRect) -> RecognizedPiece {
            let w = CGFloat(narrowGrid.image.width), h = CGFloat(narrowGrid.image.height)
            return .init(
                text: value,
                box: CGRect(x: box.minX / w, y: 1 - box.maxY / h, width: box.width / w, height: box.height / h))
        }
        let narrowBody: [RecognizedPiece] = [
            narrowPiece("Rate", narrowGrid.rows[1][0]),
            narrowPiece("10%", narrowGrid.rows[1][1]),
            narrowPiece("20%", narrowGrid.rows[1][2]),
            narrowPiece("Delta", narrowGrid.rows[2][0]),
            narrowPiece("-3", narrowGrid.rows[2][1]),
            narrowPiece("-1", narrowGrid.rows[2][2]),
        ]
        #expect(
            narrowGrid.readResult(
                [narrowPiece("Period", narrowGrid.rows[0][0]), narrowPiece("7", narrowGrid.rows[0][1])] + narrowBody)
                == nil)
        #expect(
            narrowGrid.readResult(
                [
                    narrowPiece("Period", narrowGrid.rows[0][0]),
                    narrowPiece("7", narrowGrid.rows[0][1]),
                    narrowPiece("2", narrowGrid.rows[0][2]),
                ] + narrowBody)?.rows == [["Period", "7", "2"], ["Rate", "10%", "20%"], ["Delta", "-3", "-1"]])
    }

    @Test func narrowTwoBarHeaderCellIsNotCompactSoGroupedReadCannotDropGlyph() throws {
        let gridCells = (0..<3).map { r in
            (0..<4).map { c in
                CGRect(x: 0.1 + CGFloat(c) * 0.2, y: 0.7 - CGFloat(r) * 0.2, width: 0.2, height: 0.2)
            }
        }
        let context = try #require(
            CGContext(
                data: nil, width: 600, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 600, height: 300))
        context.setFillColor(gray: 0, alpha: 1)
        for (r, row) in gridCells.enumerated() {
            for (c, box) in row.enumerated() {
                let x = box.midX * 600, y = box.midY * 300 - 12
                if r == 0 && c == 1 {
                    // "11": two 3px bars with a 3px gap, 9px total — narrower than the 24px band.
                    context.fill(CGRect(x: x - 4.5, y: y, width: 3, height: 24))
                    context.fill(CGRect(x: x + 1.5, y: y, width: 3, height: 24))
                } else {
                    let gw: CGFloat = r == 0 && c > 0 ? 6 : 40
                    context.fill(CGRect(x: x - gw / 2, y: y, width: gw, height: 24))
                }
            }
        }
        let image = try #require(context.makeImage())
        let grid = try #require(CaptureGrid(image, cells: gridCells))
        #expect(Array(grid.inkRuns[0].dropFirst()) == [2, 1, 1])
        #expect(grid.rows[0][1].width <= grid.rows[0][0].height)
        #expect(!grid.compact)
        func piece(_ value: String, _ box: CGRect) -> RecognizedPiece {
            let w = CGFloat(grid.image.width), h = CGFloat(grid.image.height)
            return .init(
                text: value,
                box: CGRect(x: box.minX / w, y: 1 - box.maxY / h, width: box.width / w, height: box.height / h))
        }
        let body: [RecognizedPiece] = [
            piece("Rate", grid.rows[1][0]), piece("10%", grid.rows[1][1]),
            piece("20%", grid.rows[1][2]), piece("30%", grid.rows[1][3]),
            piece("Delta", grid.rows[2][0]), piece("-3", grid.rows[2][1]),
            piece("-1", grid.rows[2][2]), piece("-2", grid.rows[2][3]),
        ]
        let headerSpan = grid.rows[0][1].union(grid.rows[0][3])
        // Grouped "126" (one glyph of "11" dropped) must not be split as 1|2|6.
        #expect(grid.readResult([piece("Period", grid.rows[0][0]), piece("126", headerSpan)] + body) == nil)
        #expect(
            grid.readResult(
                [
                    piece("Period", grid.rows[0][0]), piece("11", grid.rows[0][1]),
                    piece("2", grid.rows[0][2]), piece("6", grid.rows[0][3]),
                ] + body)?.rows == [
                    ["Period", "11", "2", "6"], ["Rate", "10%", "20%", "30%"], ["Delta", "-3", "-1", "-2"],
                ])
    }

    @Test func untintedAllBandsRejectsStrayCaptionReplacingMissedRow() throws {
        let w = 600, h = 400
        let gridCells = (0..<3).map { r in
            (0..<4).map { c in
                CGRect(x: 0.1 + CGFloat(c) * 0.2, y: 0.6 - CGFloat(r) * 0.2, width: 0.2, height: 0.2)
            }
        }
        func render(drawnRows: Set<Int>, captionY: CGFloat?) throws -> CGImage {
            let ctx = try #require(
                CGContext(
                    data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.setFillColor(gray: 0, alpha: 1)
            for r in drawnRows {
                for box in gridCells[r] {
                    ctx.fill(
                        CGRect(x: box.midX * CGFloat(w) - 18, y: box.midY * CGFloat(h) - 12, width: 36, height: 24))
                }
            }
            if let captionY {
                // Draw caption ink aligned with the 4 columns so gutters would be clear if allBands accepted it.
                for box in gridCells[0] {
                    ctx.fill(CGRect(x: box.midX * CGFloat(w) - 15, y: captionY, width: 30, height: 20))
                }
            }
            return try #require(ctx.makeImage())
        }

        // Crop spans top-down y = 48..<352 (CGContext bottom-up y = 48..<352), unit = 80 px.
        // Stray caption at top crop margin (bottom-up y = 332..<352, top-down crop midY = 10 < 12) + missed row 2:
        // allBands finds 3 bands, but midpoint validation must reject it and fallback must fail on missed row 2.
        let topCaptionMissedRow = try render(drawnRows: [0, 1], captionY: 332)
        #expect(CaptureGrid(topCaptionMissedRow, cells: gridCells) == nil)

        // Stray caption at bottom crop margin (bottom-up y = 48..<68, top-down crop midY = 294 > 292) + missed row 0.
        let bottomCaptionMissedRow = try render(drawnRows: [1, 2], captionY: 48)
        #expect(CaptureGrid(bottomCaptionMissedRow, cells: gridCells) == nil)

        // Positive control: all 3 rows present + stray caption still succeeds via anchored rowWindows fallback.
        let allRowsWithCaption = try render(drawnRows: [0, 1, 2], captionY: 332)
        let validGrid = try #require(CaptureGrid(allRowsWithCaption, cells: gridCells))
        #expect(validGrid.rows.count == 3)
        #expect(validGrid.rows.allSatisfy { $0.count == 4 })
    }

    @Test func rejectsUnsupportedPunctuationAndPreservesConflictingDigitsInApplyAndRead() throws {
        // 1. CaptureGrid.apply (tokenAgrees): reject unsupported punctuation-bearing tokens and conflicting digits
        // even when another cell in the table (missing header / collapsed row in sample()) triggers retry.
        let decimalBoxes: [[CGRect]] = [
            [
                CGRect(x: 0, y: 0, width: 80, height: 24), CGRect(x: 0, y: 0, width: 14, height: 24),
                CGRect(x: 0, y: 0, width: 14, height: 24), CGRect(x: 0, y: 0, width: 14, height: 24),
            ],
            [
                CGRect(x: 0, y: 0, width: 60, height: 24), CGRect(x: 0, y: 0, width: 75, height: 24),
                CGRect(x: 0, y: 0, width: 75, height: 24), CGRect(x: 0, y: 0, width: 76, height: 24),
            ],
            [
                CGRect(x: 0, y: 0, width: 70, height: 24), CGRect(x: 0, y: 0, width: 30, height: 24),
                CGRect(x: 0, y: 0, width: 30, height: 24), CGRect(x: 0, y: 0, width: 30, height: 24),
            ],
        ]
        let decimalInk = [[6, 1, 1, 1], [4, 5, 5, 5], [5, 2, 2, 2]]
        let intBoxes: [[CGRect]] = [
            decimalBoxes[0],
            [
                CGRect(x: 0, y: 0, width: 60, height: 24), CGRect(x: 0, y: 0, width: 45, height: 24),
                CGRect(x: 0, y: 0, width: 45, height: 24), CGRect(x: 0, y: 0, width: 46, height: 24),
            ],
            decimalBoxes[2],
        ]
        let intInk = [[6, 1, 1, 1], [4, 3, 3, 3], [5, 2, 2, 2]]

        for (sourceValue, badReplacement, peers, ink, boxes) in [
            ("1,234.50", "19.5", ["20.0", "30.0"], decimalInk, decimalBoxes),
            ("1,234.50", "1234.50", ["2000.00", "3000.00"], decimalInk, decimalBoxes),
            ("(42)", "42", ["20", "30"], intInk, intBoxes),
            ("12:30", "1230", ["2000", "3000"], intInk, intBoxes),
            ("1/2", "12", ["20", "30"], intInk, intBoxes),
            ("1/2", "1%", ["2%", "3%"], [[6, 1, 1, 1], [4, 2, 2, 2], [5, 2, 2, 2]], intBoxes),
            ("10/6", "10%", ["20%", "30%"], intInk, intBoxes),
            ("75.8/2", "75.8%", ["20.0%", "30.0%"], decimalInk, decimalBoxes),
            ("75.8/100", "75.8%", ["20.0%", "30.0%"], decimalInk, decimalBoxes),
            ("75.8/", "19.5%", ["20.0%", "30.0%"], decimalInk, decimalBoxes),
            ("75.8/", "75.9%", ["20.0%", "30.0%"], decimalInk, decimalBoxes),
            ("75.8/", "75.8", ["20.0", "30.0"], decimalInk, decimalBoxes),
            ("75.80/0", "19.5%", ["20.0%", "30.0%"], decimalInk, decimalBoxes),
            ("75.80/0", "75.8", ["20.0", "30.0"], decimalInk, decimalBoxes),
            ("1,234.50äö", "1,234%", ["2,000%", "3,000%"], decimalInk, decimalBoxes),
        ] {
            var input = sample()
            input.tables[0].cells[5].text = sourceValue
            input.tables[0].cells[6].text = peers[0]
            input.tables[0].cells[7].text = peers[1]
            var retry = expected
            retry[1] = ["Rate", badReplacement, peers[0], peers[1]]
            CaptureGrid.apply(retry, cells: cells, index: 0, to: &input, inkRuns: ink, glyphBoxes: boxes)
            #expect(input.tables[0].cells[5].text == sourceValue, "Must reject \(sourceValue) -> \(badReplacement)")
            #expect(input.lists.count == 1)
        }

        // Positive controls in apply: misread percent slash suffix with intact prefix repairs cleanly.
        for (damaged, target, peers) in [
            ("75.8/", "75.8%", ["20.0%", "30.0%"]),
            ("10/", "10%", ["20%", "30%"]),
        ] {
            var input = sample()
            input.tables[0].cells[5].text = damaged
            input.tables[0].cells[6].text = peers[0]
            input.tables[0].cells[7].text = peers[1]
            var retry = expected
            retry[1] = ["Rate", target, peers[0], peers[1]]
            CaptureGrid.apply(retry, cells: cells, index: 0, to: &input)
            #expect(input.tables[0].cells[5].text == target, "Expected \(damaged) -> \(target)")
        }

        // Split percent-slash suffix (e.g. 75.80/0, 75.8/0) requires measured peer corroboration.
        for damaged in ["75.80/0", "75.8/0"] {
            var base = sample()
            base.tables[0].cells[5].text = damaged
            base.tables[0].cells[6].text = "20.0%"
            base.tables[0].cells[7].text = "30.0%"
            var retry = expected
            retry[1] = ["Rate", "75.8%", "20.0%", "30.0%"]

            var uncorroborated = base
            CaptureGrid.apply(retry, cells: cells, index: 0, to: &uncorroborated)
            #expect(uncorroborated.tables[0].cells[5].text == damaged)

            var corroborated = base
            CaptureGrid.apply(
                retry, cells: cells, index: 0, to: &corroborated, inkRuns: decimalInk, glyphBoxes: decimalBoxes)
            #expect(corroborated.tables[0].cells[5].text == "75.8%")
        }

        // 2. CaptureGrid.readResult: reject unsupported punctuation-bearing single-cell values and conflicting digits.
        let barCtx = try #require(
            CGContext(
                data: nil, width: 800, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        barCtx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        barCtx.fill(CGRect(x: 0, y: 0, width: 800, height: 300))
        barCtx.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        for (r, row) in cells.enumerated() {
            for (c, box) in row.enumerated() {
                if r == 1 && c > 0 {
                    let startX = box.midX * 800 - 37.5
                    for k in 0..<5 {
                        barCtx.fill(CGRect(x: startX + CGFloat(k) * 16, y: box.midY * 300 - 12, width: 11, height: 24))
                    }
                } else {
                    barCtx.fill(
                        CGRect(
                            x: box.midX * 800 - 5, y: box.midY * 300 - 12,
                            width: r == 0 && c > 0 ? 10 : 40, height: 24))
                }
            }
        }
        let barImage = try #require(barCtx.makeImage())
        let grid = try #require(CaptureGrid(barImage, cells: cells))
        func piece(_ value: String, _ box: CGRect) -> RecognizedPiece {
            let w = CGFloat(grid.image.width), h = CGFloat(grid.image.height)
            return .init(
                text: value,
                box: CGRect(x: box.minX / w, y: 1 - box.maxY / h, width: box.width / w, height: box.height / h))
        }
        func makePieces(rateLine: String, singleCol1: String) -> [RecognizedPiece] {
            [
                piece("Period", grid.rows[0][0]),
                piece("726", grid.rows[0][1].union(grid.rows[0][3])),
                piece("Rate", grid.rows[1][0]),
                piece(rateLine, grid.rows[1][1].union(grid.rows[1][3])),
                piece(singleCol1, grid.rows[1][1]),
                piece("Delta", grid.rows[2][0]),
                piece("-3 -1 -2", grid.rows[2][1].union(grid.rows[2][3])),
            ]
        }

        for (rateLine, conflictingSingle) in [
            ("19.5 20.0 30.0", "1,234.50"),
            ("42 20 30", "(42)"),
            ("1230 2000 3000", "12:30"),
            ("12 20 30", "1/2"),
            ("1% 2% 3%", "1/2"),
            ("19.5% 20.0% 30.0%", "75.8/"),
            ("75.8 20.0 30.0", "75.8/"),
            ("75.8% 20.0% 30.0%", "75.8/2"),
            ("10.5% 20.0% 30.0%", "99. 5%"),
        ] {
            #expect(
                grid.readResult(makePieces(rateLine: rateLine, singleCol1: conflictingSingle)) == nil,
                "Expected readResult to reject single \(conflictingSingle) against \(rateLine)")
        }

        // Positive controls in readResult: intact-prefix percent slash, spaced numeric match, and corroborated 0/0.
        #expect(
            grid.readResult(makePieces(rateLine: "75.8% 20.0% 30.0%", singleCol1: "75.8/"))?.rows[1]
                == ["Rate", "75.8%", "20.0%", "30.0%"])
        #expect(
            grid.readResult(makePieces(rateLine: "10.5% 20.0% 30.0%", singleCol1: "10. 5%"))?.rows[1]
                == ["Rate", "10.5%", "20.0%", "30.0%"])
        #expect(
            grid.readResult(makePieces(rateLine: "75.8% 20.0% 30.0%", singleCol1: "75.80/0"))?.rows[1]
                == ["Rate", "75.8%", "20.0%", "30.0%"])
    }

    @Test func verifiesPartiallyCollapsedColumnZeroPrefixAgainstResolvedRow() {
        var retry = expected
        retry[1] = ["Rate", "1O%", "20%", "30%"]

        // Conflicting partially collapsed column-0 token ("Rate 99%") must reject even when col 2 resolves "10%".
        var conflicting = sample()
        conflicting.tables[0].cells[4].text = "Rate 99%"
        conflicting.tables[0].cells[4].box = cells[1][0].union(cells[1][1])
        conflicting.tables[0].cells[5].text = ""
        conflicting.tables[0].cells[6].text = "10% 20% 30%"
        conflicting.tables[0].cells[7].text = ""
        CaptureGrid.apply(retry, cells: cells, index: 0, to: &conflicting)
        #expect(conflicting.tables[0].cells[4].text == "Rate 99%")
        #expect(conflicting.lists.count == 1)

        // Agreeing partially collapsed column-0 token ("Rate 10%") repairs cleanly.
        var agreeing = sample()
        agreeing.tables[0].cells[4].text = "Rate 10%"
        agreeing.tables[0].cells[4].box = cells[1][0].union(cells[1][1])
        agreeing.tables[0].cells[5].text = ""
        agreeing.tables[0].cells[6].text = "10% 20% 30%"
        agreeing.tables[0].cells[7].text = ""
        CaptureGrid.apply(retry, cells: cells, index: 0, to: &agreeing)
        #expect(CaptureDocument(agreeing).blocks.first == .table(expected))
    }

    @Test func rendersIndividualMixedCompactHeaderBackdropWithoutBleedingIntoPeers() throws {
        let w = 600, h = 300
        func renderImage(highlightedColumns: Set<Int>) throws -> CGImage {
            let ctx = try #require(
                CGContext(
                    data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            for c in highlightedColumns {
                let box = cells[0][c]
                ctx.setFillColor(red: 30 / 255.0, green: 58 / 255.0, blue: 95 / 255.0, alpha: 1)
                ctx.fill(
                    CGRect(
                        x: box.minX * CGFloat(w), y: box.minY * CGFloat(h),
                        width: box.width * CGFloat(w), height: box.height * CGFloat(h)))
            }
            for (r, row) in cells.enumerated() {
                for (c, box) in row.enumerated() {
                    let isLightInk = r == 0 && highlightedColumns.contains(c)
                    ctx.setFillColor(
                        red: isLightInk ? 1 : 0, green: isLightInk ? 1 : 0, blue: isLightInk ? 1 : 0, alpha: 1)
                    let gw: CGFloat = (r == 0 && c > 0) ? 10 : 40
                    ctx.fill(
                        CGRect(
                            x: box.midX * CGFloat(w) - gw / 2, y: box.midY * CGFloat(h) - 12,
                            width: gw, height: 24))
                }
            }
            return try #require(ctx.makeImage())
        }
        func readRGB(_ image: CGImage) throws -> (Int, Int) -> (r: Int, g: Int, b: Int) {
            let iw = image.width, ih = image.height
            let ctx = try #require(
                CGContext(
                    data: nil, width: iw, height: ih, bitsPerComponent: 8, bytesPerRow: iw * 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: iw, height: ih))
            let ptr = try #require(ctx.data?.assumingMemoryBound(to: UInt8.self))
            let bytes = withExtendedLifetime(ctx) { Array(UnsafeBufferPointer(start: ptr, count: iw * ih * 4)) }
            return { x, y in
                let offset = (y * iw + x) * 4
                return (Int(bytes[offset]), Int(bytes[offset + 1]), Int(bytes[offset + 2]))
            }
        }
        func isNavy(_ p: (r: Int, g: Int, b: Int)) -> Bool {
            abs(p.r - 30) <= 5 && abs(p.g - 58) <= 5 && abs(p.b - 95) <= 5
        }
        func isWhite(_ p: (r: Int, g: Int, b: Int)) -> Bool {
            p.r >= 250 && p.g >= 250 && p.b >= 250
        }
        func isBlack(_ p: (r: Int, g: Int, b: Int)) -> Bool {
            p.r <= 5 && p.g <= 5 && p.b <= 5
        }

        // Single highlighted white-on-dark compact header (col 2) between dark-on-white peers (cols 1 and 3).
        let mixedGrid = try #require(CaptureGrid(try renderImage(highlightedColumns: [2]), cells: cells))
        #expect(mixedGrid.compact)
        let mixedPixel = try readRGB(mixedGrid.image)
        let left = mixedGrid.rows[0][1]
        let mid = mixedGrid.rows[0][2]
        let right = mixedGrid.rows[0][3]
        let midY = Int(mid.midY)

        // Individual navy backdrop surrounds highlighted col 2 vertically and within half-gap horizontally.
        #expect(isNavy(mixedPixel(Int(mid.midX), Int(mid.minY) - 4)))
        #expect(isNavy(mixedPixel(Int(mid.midX), Int(mid.maxY) + 3)))
        #expect(isNavy(mixedPixel(Int(mid.minX) - 1, midY)))
        #expect(isNavy(mixedPixel(Int(mid.maxX), midY)))

        // Peer halves of both gaps and vertical margins around peers remain white page background.
        #expect(isWhite(mixedPixel(Int(left.maxX), midY)))
        #expect(isWhite(mixedPixel(Int(right.minX) - 1, midY)))
        #expect(isWhite(mixedPixel(Int(left.midX), Int(left.minY) - 4)))
        #expect(isWhite(mixedPixel(Int(right.midX), Int(right.minY) - 4)))

        // Glyph inks remain intact.
        #expect(isWhite(mixedPixel(Int(mid.midX), midY)))
        #expect(isBlack(mixedPixel(Int(left.midX), midY)))
        #expect(isBlack(mixedPixel(Int(right.midX), midY)))

        // Positive control: uniform dark compact header still draws a continuous shared backdrop across gaps.
        let sharedGrid = try #require(CaptureGrid(try renderImage(highlightedColumns: [1, 2, 3]), cells: cells))
        #expect(sharedGrid.compact)
        let sharedPixel = try readRGB(sharedGrid.image)
        let sharedLeft = sharedGrid.rows[0][1]
        let sharedRight = sharedGrid.rows[0][3]
        let sharedY = Int(sharedLeft.midY)
        #expect(isNavy(sharedPixel(Int(sharedLeft.maxX), sharedY)))
        #expect(isNavy(sharedPixel(Int(sharedRight.minX) - 1, sharedY)))
    }
}
