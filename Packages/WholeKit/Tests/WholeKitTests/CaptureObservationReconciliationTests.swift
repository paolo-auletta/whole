import CoreGraphics
import Foundation
import Testing

@testable import WholeKit

@Suite struct CaptureObservationReconciliationTests {
    @Test(arguments: [
        "r6-commands", "r6-continuations", "r6-htmlblocks", "r6-hyphens", "r6-listoverlap", "r6-mediumtoc",
        "r6-repeatedheaders", "r6-shortdocs", "r6-steps", "r6-terminal", "r6-hyphenated-article",
        "r6-hyphenated-visible", "r6-long-steps", "r6-short-two-column", "r6-steps-with-prose", "r6-wrapped-options",
        "two-prose-columns-banner", "two-column-excerpt", "git-commands", "toc-wrapped-link",
        "sparse-deployment-table", "server-logs", "grouped-header-table", "list-with-table", "bullet-with-substeps",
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
    ])
    func replaysVisionObservations(_ name: String) throws {
        let document = CaptureDocument(try CaptureCouncilFixtures.load(name))
        #expect(document.markdown == (try CaptureCouncilFixtures.markdown(name)))
    }

    @Test func aShortSnippetHasNoIndependentWrapMeasureInEitherOCRPath() throws {
        let input = try CaptureCouncilFixtures.load("r6-commands")
        let paragraph = try #require(input.paragraphs.first { $0.lines.count == 3 })
        #expect(CaptureWrapMeasure.rightEdge(paragraph.lines) == nil)
        let expected = "npm install -g example-cli\nexample-cli init\nexample-cli start"
        #expect(CaptureDocument(input).text.contains(expected))
        #expect(CapturedText.clean(try CaptureCouncilFixtures.fallbackLines("r6-commands")).contains(expected))
    }

    @Test func completeSentenceProseCanUseItsOwnParagraphEvidence() throws {
        let input = try CaptureCouncilFixtures.load("install-guide")
        let paragraph = try #require(input.paragraphs.first { $0.transcript?.hasPrefix("Follow these steps") == true })
        #expect(paragraph.lines.count == 2)
        #expect(CaptureWrapMeasure.rightEdge(paragraph.lines) != nil)
        #expect(!CapturedText.reflow(paragraph.lines, transcript: paragraph.transcript).contains("\n"))
    }

    @Test(arguments: ["r6-shortdocs", "r6-mediumtoc", "r6-short-two-column"])
    func aColumnDoesNotNeedWrappedAnchors(_ name: String) throws {
        let input = try CaptureCouncilFixtures.load(name)
        #expect(input.paragraphs.allSatisfy { $0.lines.count == 1 })
        #expect(
            !CaptureDocument(input).blocks.contains {
                if case .table = $0 { return true }; return false
            })
    }

    @Test(arguments: ["r6-steps", "r6-steps-with-prose"])
    func indentedContinuationsStayBeforeTheNestedSteps(_ name: String) throws {
        let document = CaptureDocument(try CaptureCouncilFixtures.load(name))
        let list = try #require(
            document.blocks.compactMap { block -> CaptureDocument.CaptureList? in
                if case .list(let list) = block { return list }; return nil
            }.first)
        #expect(list.items.count == 2)
        #expect(list.items.map { $0.children.flatMap(\.items).count } == [2, 2])
        #expect(
            list.items.allSatisfy { item in
                guard item.continuation.count == 2, case .paragraph = item.continuation[0],
                    case .list = item.continuation[1]
                else { return false }; return true
            })
        if name == "r6-steps" {
            #expect(document.html.contains("<p>brew update<br>brew install redis</p><ol>"))
            #expect(document.html.contains("<p>brew services start redis<br>redis-cli ping</p><ol>"))
        }
    }

    @Test func anEmptyHeaderAndSparseVisionRowsAreNotATable() throws {
        let input = try CaptureCouncilFixtures.load("r6-terminal")
        #expect(!input.tables.isEmpty)
        let document = CaptureDocument(input)
        #expect(
            !document.blocks.contains {
                if case .table = $0 { return true }; return false
            })
        #expect(document.text.contains("brew update"))
        #expect(document.text.contains("redis-cli ping"))
        let fallback = CapturedText.clean(try CaptureCouncilFixtures.fallbackLines("r6-terminal"))
        #expect(fallback.contains("brew services start redis\nredis-cli ping"))
    }

    @Test func sparseBodyRowsRejectEvenWithANonemptyHeader() throws {
        var input = try CaptureCouncilFixtures.load("r6-terminal")
        for index in input.tables[0].cells.indices where input.tables[0].cells[index].rows.lowerBound == 0 {
            input.tables[0].cells[index].text = "Header"
        }
        #expect(CaptureTables.prepare(input).tables.isEmpty)
    }

    @Test func anEmptyHeaderRejectsEvenWithFullBodyRows() throws {
        var input = try CaptureCouncilFixtures.load("r6-repeatedheaders")
        for index in input.tables[0].cells.indices where input.tables[0].cells[index].rows.lowerBound == 0 {
            input.tables[0].cells[index].text = ""
        }
        #expect(CaptureTables.prepare(input).tables.isEmpty)
    }

    @Test func rejectedCellOnlyInputKeepsItsText() {
        let document = CaptureDocument(
            .init(tables: [
                .init(
                    cells: [
                        .init(text: "Keep this", rows: 1...1, columns: 0...0)
                    ], box: CGRect(x: 0.1, y: 0.5, width: 0.4, height: 0.02))
            ]))
        #expect(document.text == "Keep this")
        #expect(
            !document.blocks.contains {
                if case .table = $0 { return true }; return false
            })
    }

    @Test func wrappedDescriptionRowsUseTheCenteredNeighborsLineBox() throws {
        let document = CaptureDocument(try CaptureCouncilFixtures.load("r6-wrapped-options"))
        let rows = try #require(
            document.blocks.compactMap { block -> [[String]]? in
                if case .table(let rows) = block { return rows }; return nil
            }.first)
        #expect(rows.count == 4)
        #expect(rows.last == ["mode", "Use the development environment to enable local debugging features."])
    }

    @Test func glyphAscendersDoNotSplitACompoundAcrossParagraphObservations() throws {
        let document = CaptureDocument(try CaptureCouncilFixtures.load("r6-hyphens"))
        #expect(
            document.blocks.contains(.paragraph("Configure the application in the new environ-ment before deployment."))
        )
        #expect(document.blocks.contains(.paragraph("For local development, create a system-wide configuration file.")))
    }

    @Test func justifiedFragmentsAreJoinedBeforeParagraphAssembly() throws {
        let input = try CaptureCouncilFixtures.load("r6-hyphenated-article")
        #expect(input.paragraphs.contains { $0.transcript == "before" })
        let document = CaptureDocument(input)
        #expect(
            document.blocks.contains(
                .paragraph(
                    "Configure the application environment before deploying, then verify the documentation was updated."
                )))
        #expect(document.text.components(separatedBy: "before").count == 2)
    }

    @Test func sameWidthCommandRunsKeepLineBoundariesInBothOCRPaths() throws {
        let input = try CaptureCouncilFixtures.load("git-commands")
        let expected = "git fetch origin\ngit switch main\ngit pull origin"
        #expect(CaptureDocument(input).text == expected)
        #expect(CapturedText.clean(try CaptureCouncilFixtures.fallbackLines("git-commands")) == expected)
    }

    @Test func shellContinuationsPreserveSingleNewlineAcrossVisionParagraphs() throws {
        let input = try CaptureCouncilFixtures.load("r6-continuations")
        let expected = "curl --fail --location \\\n--output example.tar.gz\\\nhttps://example.com/download"
        #expect(CaptureDocument(input).text.contains(expected))
        #expect(CapturedText.clean(try CaptureCouncilFixtures.fallbackLines("r6-continuations")).contains(expected))
    }

    @Test func singleWrappedParagraphPerColumnDoesNotInterleave() throws {
        let document = CaptureDocument(try CaptureCouncilFixtures.load("two-column-excerpt"))
        #expect(
            document.blocks == [
                .paragraph("From the March issue of City News and Community Updates"),
                .paragraph(
                    "The parks department will open its new trail this summer after workers finish installing the final signs and check the route for hazards."
                ),
                .paragraph(
                    "The city council approved longer opening hours at the public library after residents asked for more time to use its services each weekend."
                ),
            ])
    }

    @Test func wrappedTOCLinkDoesNotSwallowFollowingLinks() throws {
        let document = CaptureDocument(try CaptureCouncilFixtures.load("toc-wrapped-link"))
        #expect(document.blocks.contains(.paragraph("Choose an environment")))
        #expect(document.blocks.contains(.paragraph("Configure your profile")))
        #expect(document.blocks.contains(.paragraph("Test the connection")))
    }

    @Test func tableValidationPreservesSparseRowsReanchorsGroupedHeadersAndRejectsCrossColumnMerges() throws {
        let sparse = CaptureDocument(try CaptureCouncilFixtures.load("sparse-deployment-table"))
        let sparseRows = try #require(
            sparse.blocks.compactMap { block -> [[String]]? in
                if case .table(let rows) = block { return rows }; return nil
            }.first)
        #expect(sparseRows.count == 5)
        #expect(sparseRows[2] == ["Staging", "", ""])
        #expect(sparseRows[4] == ["Preview", "", ""])

        let grouped = CaptureDocument(try CaptureCouncilFixtures.load("grouped-header-table"))
        let groupedRows = try #require(
            grouped.blocks.compactMap { block -> [[String]]? in
                if case .table(let rows) = block { return rows }; return nil
            }.first)
        #expect(groupedRows.first == ["Network", "", "Storage", ""])

        let logs = CaptureDocument(try CaptureCouncilFixtures.load("server-logs"))
        #expect(!logs.text.contains("Listening on port WARN"))
        #expect(logs.blocks.contains(.paragraph("WARN Request timed out")))
    }

    @Test func listOwnershipAttachesIndentedTablesAndBulletSubsteps() throws {
        let listTable = CaptureDocument(try CaptureCouncilFixtures.load("list-with-table"))
        let ordered = try #require(
            listTable.blocks.compactMap { block -> CaptureDocument.CaptureList? in
                if case .list(let list) = block { return list }; return nil
            }.first)
        #expect(ordered.ordered)
        #expect(ordered.items.count == 3)
        #expect(ordered.items[0].continuation.count == 1)
        if case .table(let rows) = ordered.items[0].continuation[0] {
            #expect(rows == [["Name", "Value"], ["PORT", "8080"], ["HOST", "localhost"]])
        } else {
            Issue.record("Expected table continuation under step 1")
        }

        let bullets = CaptureDocument(try CaptureCouncilFixtures.load("bullet-with-substeps"))
        let unordered = try #require(
            bullets.blocks.compactMap { block -> CaptureDocument.CaptureList? in
                if case .list(let list) = block { return list }; return nil
            }.first)
        #expect(!unordered.ordered)
        #expect(unordered.items.count == 2)
        #expect(unordered.items[0].continuation.count == 2)
        #expect(unordered.items[0].children.flatMap(\.items).count == 2)
        #expect(unordered.items[1].continuation.count == 1)
    }

    @Test func rejectedInteriorTableRowNeverDisappearsAndSplitsTableSegments() {
        let p0 = CaptureDocumentInput.Paragraph(
            lines: [.init(text: "Level", box: CGRect(x: 0.05, y: 0.80, width: 0.05, height: 0.02))],
            box: CGRect(x: 0.05, y: 0.80, width: 0.05, height: 0.02))
        let p1 = CaptureDocumentInput.Paragraph(
            lines: [.init(text: "Message", box: CGRect(x: 0.14, y: 0.80, width: 0.10, height: 0.02))],
            box: CGRect(x: 0.14, y: 0.80, width: 0.10, height: 0.02))
        let p2 = CaptureDocumentInput.Paragraph(
            lines: [.init(text: "INFO", box: CGRect(x: 0.05, y: 0.74, width: 0.05, height: 0.02))],
            box: CGRect(x: 0.05, y: 0.74, width: 0.05, height: 0.02))
        let p3 = CaptureDocumentInput.Paragraph(
            lines: [.init(text: "Start", box: CGRect(x: 0.14, y: 0.74, width: 0.10, height: 0.02))],
            box: CGRect(x: 0.14, y: 0.74, width: 0.10, height: 0.02))
        let p4 = CaptureDocumentInput.Paragraph(
            lines: [.init(text: "WARN", box: CGRect(x: 0.05, y: 0.68, width: 0.05, height: 0.02))],
            box: CGRect(x: 0.05, y: 0.68, width: 0.05, height: 0.02))
        let p5 = CaptureDocumentInput.Paragraph(
            lines: [.init(text: "WARN timed out", box: CGRect(x: 0.05, y: 0.68, width: 0.20, height: 0.02))],
            box: CGRect(x: 0.05, y: 0.68, width: 0.20, height: 0.02))
        let p6 = CaptureDocumentInput.Paragraph(
            lines: [.init(text: "INFO", box: CGRect(x: 0.05, y: 0.62, width: 0.05, height: 0.02))],
            box: CGRect(x: 0.05, y: 0.62, width: 0.05, height: 0.02))
        let p7 = CaptureDocumentInput.Paragraph(
            lines: [.init(text: "Connect", box: CGRect(x: 0.14, y: 0.62, width: 0.10, height: 0.02))],
            box: CGRect(x: 0.14, y: 0.62, width: 0.10, height: 0.02))
        let p8 = CaptureDocumentInput.Paragraph(
            lines: [.init(text: "INFO", box: CGRect(x: 0.05, y: 0.56, width: 0.05, height: 0.02))],
            box: CGRect(x: 0.05, y: 0.56, width: 0.05, height: 0.02))
        let p9 = CaptureDocumentInput.Paragraph(
            lines: [.init(text: "Listen", box: CGRect(x: 0.14, y: 0.56, width: 0.10, height: 0.02))],
            box: CGRect(x: 0.14, y: 0.56, width: 0.10, height: 0.02))
        let table = CaptureDocumentInput.Table(
            cells: [
                .init(text: "Level", rows: 0...0, columns: 0...0, box: p0.box),
                .init(text: "Message", rows: 0...0, columns: 1...1, box: p1.box),
                .init(text: "INFO", rows: 1...1, columns: 0...0, box: p2.box),
                .init(text: "Start", rows: 1...1, columns: 1...1, box: p3.box),
                .init(text: "WARN", rows: 2...2, columns: 0...0, box: p4.box),
                .init(text: "WARN timed out", rows: 2...2, columns: 1...1, box: p5.box),
                .init(text: "INFO", rows: 3...3, columns: 0...0, box: p6.box),
                .init(text: "Connect", rows: 3...3, columns: 1...1, box: p7.box),
                .init(text: "INFO", rows: 4...4, columns: 0...0, box: p8.box),
                .init(text: "Listen", rows: 4...4, columns: 1...1, box: p9.box),
            ], box: CGRect(x: 0.04, y: 0.55, width: 0.25, height: 0.28))
        let document = CaptureDocument(.init(paragraphs: [p0, p1, p2, p3, p4, p5, p6, p7, p8, p9], tables: [table]))
        #expect(
            document.blocks == [
                .table([["Level", "Message"], ["INFO", "Start"]]),
                .paragraph("WARN timed out"),
                .table([["INFO", "Connect"], ["INFO", "Listen"]]),
            ])
    }

    @Test func insetAndPunctuatedCommandsStaySeparateInBothOCRPaths() throws {
        let inset = try CaptureCouncilFixtures.load("three-lines-separate-inset-command")
        let expectedGit = "git fetch origin\ngit switch main\ngit pull origin"
        #expect(CaptureDocument(inset).text.contains(expectedGit))
        #expect(
            CapturedText.clean(try CaptureCouncilFixtures.fallbackLines("three-lines-separate-inset-command"))
                .contains(expectedGit))

        let punctuated = try CaptureCouncilFixtures.load("commands-final-dot")
        let expectedEcho = "git fetch origin\ngit switch main\necho Done!"
        #expect(CaptureDocument(punctuated).text.contains(expectedEcho))
        #expect(
            CapturedText.clean(try CaptureCouncilFixtures.fallbackLines("commands-final-dot")).contains(expectedEcho))

        let lowercaseProse = try CaptureCouncilFixtures.load("paragraph-wrapped-leading-lowercase")
        let expectedProse =
            "npm uses the profile you selected during setup to decide which registry receives each package"
        #expect(CaptureDocument(lowercaseProse).blocks.contains(.paragraph(expectedProse)))
        #expect(
            CapturedText.clean(try CaptureCouncilFixtures.fallbackLines("paragraph-wrapped-leading-lowercase"))
                .contains(expectedProse))
    }

    @Test func tailTableUnderFinalStepDoesNotDuplicateStepOrHeaders() throws {
        let document = CaptureDocument(try CaptureCouncilFixtures.load("tail-table-belongs-to-step"))
        #expect(document.markdown.components(separatedBy: "Restart the application.").count == 2)
        #expect(document.markdown.components(separatedBy: "Application").count == 2)
        #expect(!document.markdown.contains("<!-- -->"))
    }

    @Test func repeatedLongCommandsStaySeparateWhileProseWithFlagsAndPathsReflows() throws {
        let docker = try CaptureCouncilFixtures.load("docker-npm")
        let expectedDocker =
            "docker compose exec web npm run lint\ndocker compose exec web npm run test\ndocker compose exec web npm run build"
        #expect(CaptureDocument(docker).text.contains(expectedDocker))
        #expect(CapturedText.clean(try CaptureCouncilFixtures.fallbackLines("docker-npm")).contains(expectedDocker))

        let prose = try CaptureCouncilFixtures.load("identifier-prose")
        let npmSentence =
            "npm installs tool binaries into node_modules/.bin and adds the directory to the PATH for package scripts."
        let flagSentence =
            "To turn on verbose output, use the --verbose flag when starting the program through the shell or through your editor."
        let proseDoc = CaptureDocument(prose)
        #expect(proseDoc.blocks.contains(.paragraph(npmSentence)))
        #expect(proseDoc.blocks.contains(.paragraph(flagSentence)))
        let proseFallback = CapturedText.clean(try CaptureCouncilFixtures.fallbackLines("identifier-prose"))
        #expect(proseFallback.contains(npmSentence))
        #expect(proseFallback.contains(flagSentence))
    }

    @Test func checklistsInsideTableCellsAreNotDuplicatedAndSectionHeadersKeepColumns() throws {
        let checklist = CaptureDocument(try CaptureCouncilFixtures.load("steps-table-inner"))
        #expect(checklist.blocks.count == 2)
        #expect(checklist.markdown.components(separatedBy: "Prepare the build.").count == 2)

        let config = CaptureDocument(try CaptureCouncilFixtures.load("repeated-section-header"))
        let tables = config.blocks.compactMap { block -> [[String]]? in
            if case .table(let rows) = block { return rows }; return nil
        }
        #expect(tables.count == 1)
        #expect(tables[0].count == 5)
        #expect(tables[0][3] == ["Hostname", "localhost", "Server address"])
    }

    @Test func numberedListBesideSidebarAndIdentifierDotTOCKeepOrderAndBoundaries() throws {
        let sidebar = CaptureDocument(try CaptureCouncilFixtures.load("lists-sidebar"))
        let text = sidebar.text
        let deployIdx = try #require(text.range(of: "Wait for the deployment to finish.")?.lowerBound)
        let contentsIdx = try #require(text.range(of: "Contents")?.lowerBound)
        let targetIdx = try #require(text.range(of: "Target region")?.lowerBound)
        let deploymentIdx = try #require(text.range(of: "Deployment")?.lowerBound)
        #expect(deployIdx < contentsIdx)
        #expect(contentsIdx < targetIdx)
        #expect(targetIdx < deploymentIdx)

        let toc = CaptureDocument(try CaptureCouncilFixtures.load("toc-node"))
        #expect(toc.blocks.contains(.paragraph("Choose a Node.js environment")))
        #expect(toc.blocks.contains(.paragraph("configure profile")))
        #expect(toc.blocks.contains(.paragraph("Test connection")))
    }

    @Test func mixedInstallAndPunctuatedCommandsStaySeparateInBothOCRPaths() throws {
        let mixed = try CaptureCouncilFixtures.load("mixed-install-commands")
        let expectedBrew = "brew install git python node\ncorepack enable npm yarn pnpm\npython -m pip install requests"
        let expectedClone =
            "git clone --branch main https://example.com/team/service.git\ncd service\nnpm install\nnpm run dev"
        #expect(CaptureDocument(mixed).text.contains(expectedBrew))
        #expect(CaptureDocument(mixed).text.contains("cd service\nnpm install\nnpm run dev"))
        let mixedFallback = CapturedText.clean(try CaptureCouncilFixtures.fallbackLines("mixed-install-commands"))
        #expect(mixedFallback.contains(expectedBrew))
        #expect(mixedFallback.contains(expectedClone))

        let punctuated = try CaptureCouncilFixtures.load("punctuated-repeated-commands")
        let expectedDocker =
            "docker compose exec web echo worker build ready.\ndocker compose exec web echo worker tests ready.\ndocker compose exec web echo worker is healthy."
        #expect(CaptureDocument(punctuated).text.contains(expectedDocker))
        #expect(
            CapturedText.clean(try CaptureCouncilFixtures.fallbackLines("punctuated-repeated-commands"))
                .contains(expectedDocker))
    }

    @Test func wrappedInlinePathsAndNumericComparisonsReflowInBothOCRPaths() throws {
        let wrapped = try CaptureCouncilFixtures.load("wrapped-inline-path-and-comparison")
        let pathSentence =
            "The application reads its configuration from /etc/whole/settings.yaml at startup and creates a new file if one does not exist."
        let angleSentence =
            "If the number of records is < 100, fetch the collection by sending a request to the server and use the cursor from the response to load the next page."
        let flagSentence =
            "To turn on verbose output, run the command with the --verbose flag when starting the program through the shell or through your editor."
        let document = CaptureDocument(wrapped)
        #expect(document.blocks.contains(.paragraph(pathSentence)))
        #expect(document.blocks.contains(.paragraph(angleSentence)))
        #expect(document.blocks.contains(.paragraph(flagSentence)))
        let fallback = CapturedText.clean(
            try CaptureCouncilFixtures.fallbackLines("wrapped-inline-path-and-comparison"))
        #expect(fallback.contains(pathSentence))
        #expect(fallback.contains(angleSentence))
        #expect(fallback.contains(flagSentence))
    }

    @Test func sidebarTableStaysSeparateFromStepsAndCenteredSectionSpanKeepsFirstColumn() throws {
        let side = CaptureDocument(try CaptureCouncilFixtures.load("list-side-table"))
        #expect(side.blocks.count == 3)
        if case .list(let list) = side.blocks[1] {
            #expect(list.items.count == 4)
            #expect(list.items.allSatisfy { $0.continuation.isEmpty })
        } else {
            Issue.record("Expected standalone ordered list before sidebar table")
        }
        #expect(side.blocks[2] == .table([["Mode", "Status"], ["Dev", "Active"], ["Prod", "Ready"]]))

        let centered = CaptureDocument(try CaptureCouncilFixtures.load("centered-table-section-heading"))
        #expect(
            centered.blocks == [
                .heading(level: 1, text: "Application settings"),
                .table([
                    ["Option", "Default", "Description"],
                    ["Port", "8080", "Service listener port"],
                    ["Network and authentication defaults", "", ""],
                    ["Hostname", "localhost", "Server address"],
                    ["TLS", "Enabled", "Require a secure connection"],
                ]),
            ])
    }

    @Test func shortSidebarTablesDecimalComparisonsAndWrappedCLIOptionPrefixesStayIntact() throws {
        let shortSide = CaptureDocument(try CaptureCouncilFixtures.load("short-list-side-table"))
        #expect(shortSide.blocks.count == 3)
        if case .list(let list) = shortSide.blocks[1] {
            #expect(list.items.count == 2)
            #expect(list.items.allSatisfy { $0.continuation.isEmpty })
        } else {
            Issue.record("Expected standalone two-step list before sidebar table")
        }
        #expect(shortSide.blocks[2] == .table([["Mode", "Status"], ["Dev", "Active"], ["Prod", "Ready"]]))

        let versions = try CaptureCouncilFixtures.load("version-comparisons")
        let v42 =
            "If the application version is < 4.2, install the legacy client after confirming the installation is complete and check the output for any errors."
        let gb15 =
            "If the available disk space is > 1.5 GB, download the complete development package for your operating system before running the installer."
        let pipeBullet =
            "When the menu shows Development | Production, choose Development for local testing and Production only for deployment."
        let versionsDoc = CaptureDocument(versions)
        #expect(versionsDoc.blocks.contains(.paragraph(v42)))
        #expect(versionsDoc.blocks.contains(.paragraph(gb15)))
        #expect(versionsDoc.text.contains(pipeBullet))
        let versionsFallback = CapturedText.clean(try CaptureCouncilFixtures.fallbackLines("version-comparisons"))
        #expect(versionsFallback.contains(v42))
        #expect(versionsFallback.contains(gb15))
        #expect(versionsFallback.contains(pipeBullet))

        let optionDoc = CaptureDocument(try CaptureCouncilFixtures.load("wrapped-cli-option-prefix"))
        let expectedOption =
            "To configure the application for local development, set --cache-dir=/tmp/build-cache in your workspace and restart the service after saving your changes."
        #expect(optionDoc.blocks.contains(.paragraph(expectedOption)))
        let optionFallback = CapturedText.clean(try CaptureCouncilFixtures.fallbackLines("wrapped-cli-option-prefix"))
        #expect(optionFallback.contains(expectedOption))
        #expect(!optionFallback.contains("-- cache-dir"))
        #expect(CapturedText.joiningLines("set --\ntimeout=30 now") == "set --timeout=30 now")
        #expect(CapturedText.joiningLines("with -\n-verbose flag") == "with --verbose flag")
        #expect(CapturedText.joiningLines("restarted --\nand checked") == "restarted -- and checked")
    }

    @Test func wideIndentedTablesQuotedPipelinesAndWrappedProseDashesStayIntact() throws {
        let wide = CaptureDocument(try CaptureCouncilFixtures.load("nested-wide-indent-table"))
        if case .list(let list) = wide.blocks[1] {
            #expect(list.items.count == 4)
            #expect(
                list.items[1].continuation.contains(
                    .table([["Platform", "Archive"], ["macOS", "whole.dmg"], ["Linux", "whole.tar.gz"]])))
        } else {
            Issue.record("Expected four-step list owning wide-indented archive table")
        }
        #expect(wide.blocks[2] == .table([["Channel", "Status"], ["Stable", "Ready"], ["Beta", "Testing"]]))

        let pipelines = try CaptureCouncilFixtures.load("quoted-shell-pipelines")
        let expectedMixed =
            "grep 'the server is ready' app.log | tee ready.log\necho 'the server is offline' | tee offline.log"
        #expect(CaptureDocument(pipelines).text.contains(expectedMixed))
        #expect(
            CapturedText.clean(try CaptureCouncilFixtures.fallbackLines("quoted-shell-pipelines"))
                .contains(expectedMixed))

        let dashes = try CaptureCouncilFixtures.load("wrapped-prose-dashes")
        let dashDoc = CaptureDocument(dashes)
        let dashFallback = CapturedText.clean(try CaptureCouncilFixtures.fallbackLines("wrapped-prose-dashes"))
        for expected in [
            "safe -- check the status",
            "workstation -- restart the client",
            "table -- verify the row count",
            "whole team -- send it on Monday",
        ] {
            #expect(dashDoc.text.contains(expected))
            #expect(dashFallback.contains(expected))
        }
    }

    @Test func bareWrappedFlagsCompoundProseDashesAndMidParagraphPipesStayIntact() throws {
        let options = try CaptureCouncilFixtures.load("wrapped-bare-cli-options")
        let optionsDoc = CaptureDocument(options)
        let optionsFallback = CapturedText.clean(try CaptureCouncilFixtures.fallbackLines("wrapped-bare-cli-options"))
        for flag in ["with --dryrun", "with --verbose", "with --force", "with --output results.json"] {
            #expect(optionsDoc.text.contains(flag))
            #expect(optionsFallback.contains(flag))
        }

        let compounds = try CaptureCouncilFixtures.load("wrapped-prose-compound-dashes")
        let compoundsDoc = CaptureDocument(compounds)
        let compoundsFallback = CapturedText.clean(
            try CaptureCouncilFixtures.fallbackLines("wrapped-prose-compound-dashes"))
        for expected in ["safe -- double-check", "workstation -- re-enable", "table -- verify"] {
            #expect(compoundsDoc.text.contains(expected))
            #expect(compoundsFallback.contains(expected))
        }

        let pipes = try CaptureCouncilFixtures.load("wrapped-prose-ui-pipe")
        let pipesDoc = CaptureDocument(pipes)
        let pipesFallback = CapturedText.clean(try CaptureCouncilFixtures.fallbackLines("wrapped-prose-ui-pipe"))
        let lang =
            "To update your account settings, choose the language you want to use from English | Italian in the menu and then confirm your selection."
        let env =
            "Before starting the test, make sure the current profile shows Development | Production in the environment list and that the status is Ready."
        #expect(pipesDoc.blocks.contains(.paragraph(lang)))
        #expect(pipesDoc.blocks.contains(.paragraph(env)))
        #expect(pipesFallback.contains(lang))
        #expect(pipesFallback.contains(env))
    }

    @Test func infinitiveProseDashesCommonWrappedFlagsAndLowercaseUIPipesStayIntact() throws {
        let natural = try CaptureCouncilFixtures.load("wrapped-infinitive-dashes-and-pipes")
        let naturalDoc = CaptureDocument(natural)
        let naturalFallback = CapturedText.clean(
            try CaptureCouncilFixtures.fallbackLines("wrapped-infinitive-dashes-and-pipes"))
        for expected in [
            "ready to run -- verify the download",
            "ready to use -- double-check the checksum",
            "Select the workspace profile dev | staging | prod before running a deployment check.",
            "From the appearance menu, select light | dark | automatic before relaunching the app.",
        ] {
            #expect(naturalDoc.text.contains(expected))
            #expect(naturalFallback.contains(expected))
        }

        let flags = try CaptureCouncilFixtures.load("wrapped-common-cli-flags")
        let flagsDoc = CaptureDocument(flags)
        let flagsFallback = CapturedText.clean(try CaptureCouncilFixtures.fallbackLines("wrapped-common-cli-flags"))
        for expected in ["Use git branch with --all", "Use git log with --all"] {
            #expect(flagsDoc.text.contains(expected))
            #expect(flagsFallback.contains(expected))
        }
        #expect(CapturedText.joiningLines("Use tool with --\nfrom cache") == "Use tool with --from cache")
        #expect(
            CapturedText.joiningLines("safe to disable --\nrestart the app") == "safe to disable -- restart the app")
    }

    @Test func standalonePipelinesAndOpeningLineUIPipesStayIntact() throws {
        let pipeline = try CaptureCouncilFixtures.load("prose-above-pipeline")
        let expectedPipeline = "Find failed login attempts\ncat app.log | grep failed"
        #expect(CaptureDocument(pipeline).text.contains(expectedPipeline))
        #expect(
            CapturedText.clean(try CaptureCouncilFixtures.fallbackLines("prose-above-pipeline"))
                .contains(expectedPipeline))

        let openingPipe = try CaptureCouncilFixtures.load("opening-line-ui-pipe")
        let expectedAppearance = "Select light | dark | automatic before relaunching the app."
        #expect(CaptureDocument(openingPipe).blocks.contains(.paragraph(expectedAppearance)))
        #expect(
            CapturedText.clean(try CaptureCouncilFixtures.fallbackLines("opening-line-ui-pipe"))
                .contains(expectedAppearance))

        let exportLine = "To export a report, select the format json | csv | tsv before saving your copy."
        let naturalDoc = CaptureDocument(try CaptureCouncilFixtures.load("wrapped-infinitive-dashes-and-pipes"))
        let naturalFallback = CapturedText.clean(
            try CaptureCouncilFixtures.fallbackLines("wrapped-infinitive-dashes-and-pipes"))
        #expect(naturalDoc.blocks.contains(.paragraph(exportLine)))
        #expect(naturalFallback.contains(exportLine))
        #expect(naturalDoc.text.contains("option --all to inspect"))
        #expect(naturalFallback.contains("option --all to inspect"))
    }

    @Test func twoChoiceUIPipesMultiStagePipelinesAndPredicateSetDashesStayIntact() throws {
        let uiPairs = try CaptureCouncilFixtures.load("wrapped-ui-pair-pipes")
        let uiPairsDoc = CaptureDocument(uiPairs)
        let uiPairsFallback = CapturedText.clean(try CaptureCouncilFixtures.fallbackLines("wrapped-ui-pair-pipes"))
        for expected in [
            "To export a report, select the format json | csv before saving your copy.",
            "Open the appearance menu, then select light | dark before relaunching the app.",
            "To export a report, select the format json | csv | tsv before saving your copy.",
        ] {
            #expect(uiPairsDoc.blocks.contains(.paragraph(expected)))
            #expect(uiPairsFallback.contains(expected))
        }

        let multiStage = try CaptureCouncilFixtures.load("multi-stage-pipelines")
        let multiStageDoc = CaptureDocument(multiStage)
        let multiStageFallback = CapturedText.clean(try CaptureCouncilFixtures.fallbackLines("multi-stage-pipelines"))
        for expected in [
            "Find unique application events\ncat events sort uniq",
            "Print unique status lines\nprintf hello | sort | uniq",
            "Prepare the account summary\nwho | sort | uniq",
            "Print a sorted list of colors\necho red | sort | uniq",
        ] {
            #expect(multiStageDoc.text.contains(expected))
            #expect(multiStageFallback.contains(expected))
        }
        #expect(!multiStageDoc.text.contains("events cat events"))
        #expect(!multiStageDoc.text.contains("lines printf hello"))
        #expect(!multiStageFallback.contains("uniq Review"))

        let setDashes = try CaptureCouncilFixtures.load("predicate-set-dashes")
        let setDashesDoc = CaptureDocument(setDashes)
        let setDashesFallback = CapturedText.clean(try CaptureCouncilFixtures.fallbackLines("predicate-set-dashes"))
        for expected in [
            "The installer is ready for use -- all you need is the access code from the release page.",
            "Everything is already set -- all you need is the access code from the release page.",
            "Everything is already set -- then restart the app to confirm your new settings.",
            "You can leave these defaults as set -- all settings are inherited from your profile.",
            "Everything is configured and set -- all you need is the access code from the release page.",
        ] {
            #expect(setDashesDoc.blocks.contains(.paragraph(expected)))
            #expect(setDashesFallback.contains(expected))
        }
        // Strong option introducers join; general English verbs before plain words stay spaced without grammar guesses.
        #expect(CapturedText.joiningLines("Run by passing --\nall branches") == "Run by passing --all branches")
        #expect(CapturedText.joiningLines("Use option --\nverbose") == "Use option --verbose")
        #expect(
            CapturedText.joiningLines("All tests should pass --\nall green") == "All tests should pass -- all green")
    }

    @Test func pipelineWithLowercaseFollowupStaysIntact() throws {
        let pipeline = try CaptureCouncilFixtures.load("pipeline-lowercase-followup")
        let pipelineDoc = CaptureDocument(pipeline)
        let pipelineFallback = CapturedText.clean(
            try CaptureCouncilFixtures.fallbackLines("pipeline-lowercase-followup"))
        for expected in [
            "To inspect which entries appear in the report, first run\ncat events | sort uniq",
            "To inspect which entries appear in the report, first run\nprintf hello | sort | uniq",
            "To inspect which entries appear in the report, first run\nwho sort",
            "To show how the command counts words, try this example\necho this is a test | wc -w\nCompare the result with your previous output.",
        ] {
            #expect(pipelineDoc.text.contains(expected))
            #expect(pipelineFallback.contains(expected))
        }
        #expect(!pipelineDoc.text.contains("first run cat events"))
        #expect(!pipelineDoc.text.contains("first run printf hello"))
        #expect(!pipelineDoc.text.contains("first run who"))
        #expect(!pipelineFallback.contains("uniq then"))
        #expect(!pipelineFallback.contains("who sort then"))

        // Geometry regression: a short standalone `who | sort` line followed by a lowercase line stays separate.
        let whoSortLines = [
            RecognizedPiece(
                text: "To inspect which entries appear in the report, first run",
                box: CGRect(x: 0.03, y: 0.80, width: 0.50, height: 0.025)),
            RecognizedPiece(text: "who | sort", box: CGRect(x: 0.03, y: 0.76, width: 0.11, height: 0.025)),
            RecognizedPiece(
                text: "then check your results.", box: CGRect(x: 0.03, y: 0.72, width: 0.22, height: 0.025)),
        ]
        #expect(
            CapturedText.reflow(whoSortLines)
                == "To inspect which entries appear in the report, first run\nwho | sort\nthen check your results.")
    }

    @Test func declarativeCoordinatedDashesAndQuotedUIPipeProseStayIntact() throws {
        let dashes = try CaptureCouncilFixtures.load("declarative-coordinated-dashes")
        let dashesDoc = CaptureDocument(dashes)
        let dashesFallback = CapturedText.clean(
            try CaptureCouncilFixtures.fallbackLines("declarative-coordinated-dashes"))
        for expected in [
            "The tests run and pass -- all remaining checks are green, so the build is ready to ship.",
            "The tests run and pass -- from here we can deploy the new version to production.",
            "Review the rules and use -- all of your permissions are listed on the next page.",
            "Check the configuration and set -- all before starting the next sync operation.",
        ] {
            #expect(dashesDoc.blocks.contains(.paragraph(expected)))
            #expect(dashesFallback.contains(expected))
        }
        #expect(
            CapturedText.joiningLines("The tests run and pass --\ncheck the logs")
                == "The tests run and pass -- check the logs")

        let quoted = try CaptureCouncilFixtures.load("quoted-ui-pipe-prose")
        let quotedDoc = CaptureDocument(quoted)
        let quotedFallback = CapturedText.clean(try CaptureCouncilFixtures.fallbackLines("quoted-ui-pipe-prose"))
        for expected in [
            "To export a report, select \"compact\" | detailed in the settings menu before downloading it.",
            "To export a report, select compact | detailed in the settings menu before downloading it.",
            "To inspect which entries appear in the report, first run\necho this is a test wc\nthen compare the totals.",
            "Run the command once before comparing the totals\nprintf \"%s\\n\" 'this is a line' | sort\nthen inspect the report.",
        ] {
            #expect(quotedDoc.text.contains(expected))
            #expect(quotedFallback.contains(expected))
        }
    }

    @Test func serialCommaDashesQuotedChoicesAndUppercasePipeContinuationsStayIntact() throws {
        let serial = try CaptureCouncilFixtures.load("serial-comma-prose-dashes")
        let serialDoc = CaptureDocument(serial)
        let serialFallback = CapturedText.clean(try CaptureCouncilFixtures.fallbackLines("serial-comma-prose-dashes"))
        for expected in [
            "The tests run, validate, and pass -- all before artifacts are uploaded.",
            "Tests run and pass -- check the logs for details before sharing the release.",
            "These tests run and pass -- check the logs for details before sharing the release.",
            "Build and test the project, then open the menu and pass -- from main to compare with the default branch.",
        ] {
            #expect(serialDoc.blocks.contains(.paragraph(expected)))
            #expect(serialFallback.contains(expected))
        }

        let quoted = try CaptureCouncilFixtures.load("quoted-pipelines-and-choices")
        let quotedDoc = CaptureDocument(quoted)
        let quotedFallback = CapturedText.clean(
            try CaptureCouncilFixtures.fallbackLines("quoted-pipelines-and-choices"))
        for expected in [
            "Choose \"compact\" | detailed in the settings menu before downloading it.",
            "Select \"light\" | dark mode before exporting the preview image.",
            "In the menu, select \"compact\" | detailed in the settings menu before downloading it.",
            "To inspect which entries appear in the report, first run\necho this is \"a test\" | wc\nthen compare the totals.",
            "echo this is \"the report' | tee report.txt\nthen inspect the report.",
        ] {
            #expect(quotedDoc.text.contains(expected))
            #expect(quotedFallback.contains(expected))
        }

        let filenamePipes = try CaptureCouncilFixtures.load("filename-ui-choice-pipes")
        let filenameDoc = CaptureDocument(filenamePipes)
        let filenameFallback = CapturedText.clean(
            try CaptureCouncilFixtures.fallbackLines("filename-ui-choice-pipes"))
        for expected in [
            "In the menu, choose summary | report.pdf before clicking Download.",
            "Choose summary | detailed in settings.json before exporting the diagnostics.",
            "When you see \"compact | see report.pdf\" | detailed in the view picker, choose one of those options.",
            "To inspect which entries appear in the report, first run\necho this is 'a test' | tee \"report.txt\"\nthen compare the totals.",
        ] {
            #expect(filenameDoc.text.contains(expected))
            #expect(filenameFallback.contains(expected))
        }
        #expect(
            filenameDoc.text.contains(
                "To inspect which entries appear in the report, first run\necho this is \"a test\"| wc\nthen compare the totals."
            ))
        #expect(
            filenameFallback.contains(
                "To inspect which entries appear in the report, first run\necho this is \"a test\" | wc\nthen compare the totals."
            ))

        let upper = try CaptureCouncilFixtures.load("uppercase-continuation-pipes")
        let upperDoc = CaptureDocument(upper)
        let upperFallback = CapturedText.clean(
            try CaptureCouncilFixtures.fallbackLines("uppercase-continuation-pipes"))
        for expected in [
            "npm supports the local | remote output format for GitHub Actions runners.",
            "npm supports the local | remote output format for GitLab CI pipelines.",
            "In the settings, you can select the output format as summary | detailed for the current PDF download.",
        ] {
            #expect(upperDoc.blocks.contains(.paragraph(expected)))
            #expect(upperFallback.contains(expected))
        }

        let proportional = try CaptureCouncilFixtures.load("proportional-shell-pipelines")
        let proportionalDoc = CaptureDocument(proportional)
        let proportionalFallback = CapturedText.clean(
            try CaptureCouncilFixtures.fallbackLines("proportional-shell-pipelines"))
        for expected in [
            "To generate the report from all events in the build first run\necho this is \"a test\" | tee report.final.txt\nthen inspect the report.",
            "To generate the report from all events in the build first run\necho this is \"a test\" | tee logs/report.txt\nthen inspect the report.",
            "To generate the report from all events in the build first run\necho this is \"a test\" | tee \"release candidate.txt\"\nthen inspect the report.",
            "To generate the report from all events in the build first run\necho this is \"a test\" | tee \"out|debug.txt\"\nthen inspect the report.",
            "To generate the report from all events in the build first run\necho this is \"a test\" | scripts/sort\nthen inspect the report.",
            "To generate the report from all events in the build first run\necho this is \"a test\" | \"/usr/bin/sort\"\nthen inspect the report.",
            "To generate the report from all events in the build first run\necho this is \"a test\" | \"scripts/sort\" -u\nthen inspect the report.",
        ] {
            #expect(proportionalDoc.text.contains(expected))
            #expect(proportionalFallback.contains(expected))
        }

        let shortChoices = try CaptureCouncilFixtures.load("short-filename-choices")
        let shortChoicesDoc = CaptureDocument(shortChoices)
        let shortChoicesFallback = CapturedText.clean(
            try CaptureCouncilFixtures.fallbackLines("short-filename-choices"))
        for expected in [
            "Choose summary | report.pdf for GitHub Actions runners.",
            "Choose summary | detailed for GitHub Actions runners.",
            "Choose \"detailed\" | \"report/final.pdf\" for GitHub Actions runners.",
            "Choose summary \\| tee report.txt for GitHub Actions runners.",
            "choose summary | detailed for all \"dev | prod\" jobs.",
            "It's possible to choose \"compact | see report.pdf\" | detailed in the view picker.",
            "It's possible to choose 'compact | see report.pdf' | detailed in the view picker.",
        ] {
            #expect(shortChoicesDoc.blocks.contains(.paragraph(expected)))
            #expect(shortChoicesFallback.contains(expected))
        }

        let multiline = CaptureDocument(try CaptureCouncilFixtures.load("multiline-markdown-delimiters"))
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .full)
        for expected in [
            "echo _first line\nsecond line_",
            "echo *first line\nsecond line*",
            "echo [first line in brackets\nsecond line](https://example.com)",
            "[first label for link reference\nsecond line]: https://example.com",
            "note <!-- first line\nwhen 2 < 3 --> done",
        ] {
            #expect(multiline.blocks.contains(.paragraph(expected)))
        }
        let parsed = try AttributedString(markdown: multiline.markdown, options: options)
        #expect(String(parsed.characters).contains("echo _first line\nsecond line_"))
        #expect(String(parsed.characters).contains("echo *first line\nsecond line*"))
        #expect(String(parsed.characters).contains("echo [first line in brackets\nsecond line](https://example.com)"))
        #expect(
            String(parsed.characters).contains("[first label for link reference\nsecond line]: https://example.com"))
        #expect(String(parsed.characters).contains("note <!-- first line\nwhen 2 < 3 --> done"))
        #expect(
            !parsed.runs.contains { run in
                run.link != nil && String(parsed[run.range].characters).contains("first")
            })
        #expect(
            !parsed.runs.contains {
                guard let intent = $0.inlinePresentationIntent else { return false }
                return intent.contains(.emphasized) || intent.contains(.stronglyEmphasized)
            })

        let quotedFlags = try CaptureCouncilFixtures.load("quoted-flag-pipes-and-choices")
        let quotedFlagsDoc = CaptureDocument(quotedFlags)
        let quotedFlagsFallback = CapturedText.clean(
            try CaptureCouncilFixtures.fallbackLines("quoted-flag-pipes-and-choices"))
        for expected in [
            "To generate the report from all events in the build first run\necho this is \"a test\" | tee report.txt\nthen inspect the report.",
            "To generate the report from all events in the build first run\necho this is \"a test\" | \"Scripts/sort\" -u\nthen inspect the report.",
        ] {
            #expect(quotedFlagsDoc.text.contains(expected))
            #expect(quotedFlagsFallback.contains(expected))
        }
        for expected in [
            "Choose summary | report.pdf for each workflow.",
            "choose summary | detailed for all \"dev -u prod\" jobs.",
        ] {
            #expect(quotedFlagsDoc.blocks.contains(.paragraph(expected)))
            #expect(quotedFlagsFallback.contains(expected))
        }

        let attachedRedirects = try CaptureCouncilFixtures.load("attached-redirect-and-key-flags")
        let attachedRedirectsDoc = CaptureDocument(attachedRedirects)
        let attachedRedirectsFallback = CapturedText.clean(
            try CaptureCouncilFixtures.fallbackLines("attached-redirect-and-key-flags"))
        for expected in [
            "To generate the report from all events in the build first run\necho this is \"a test\" >>\"report.txt\"\nthen inspect the report.",
            "To generate the report from all events in the build first run\necho this is \"a test\" | \"My Tool/sort\" report.txt\nthen inspect the report.",
            "To generate the report from all events in the build first run\necho this is \"a test\" | sort --key=2\nthen inspect the report.",
            "git status --short --branch --untracked-files\nthen inspect the report.",
        ] {
            #expect(attachedRedirectsDoc.text.contains(expected))
            #expect(attachedRedirectsFallback.contains(expected))
        }

        let emptyFlags = try CaptureCouncilFixtures.load("empty-flag-and-quoted-redirect")
        let emptyFlagsDoc = CaptureDocument(emptyFlags)
        let emptyFlagsFallback = CapturedText.clean(
            try CaptureCouncilFixtures.fallbackLines("empty-flag-and-quoted-redirect"))
        for expected in [
            "To generate the report from all events in the build first run\necho this is \"a test\" > \"report\"\nthen inspect the report.",
            "To generate the report from all events in the build first run\necho this is \"a test\" | grep --regexp=\"\"\nthen inspect the report.",
        ] {
            #expect(emptyFlagsDoc.text.contains(expected))
            #expect(emptyFlagsFallback.contains(expected))
        }
        for expected in [
            "npm accepts --color=auto | --color=never for plain output.",
            "select --all | --none before running the check again.",
            "This is enabled when the expression is 2>3.5 in the preferences.",
        ] {
            #expect(emptyFlagsDoc.blocks.contains(.paragraph(expected)))
            #expect(emptyFlagsFallback.contains(expected))
        }
    }
}
