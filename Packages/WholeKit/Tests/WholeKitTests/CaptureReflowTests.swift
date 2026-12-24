import CoreGraphics
import Foundation
import Testing

@testable import WholeKit

@Suite struct CaptureReflowTests {
    @Test(arguments: [
        "redis-commands", "newsletter", "newsletter-tight", "article-sidebar", "install-sidebar", "checklist",
        "split-bullet", "list-split", "assignments", "command-lines-wide",
    ])
    func rendersCapturedVisionBoxes(_ name: String) throws {
        let document = CaptureDocument(try CaptureCouncilFixtures.load(name))
        let expected = try CaptureCouncilFixtures.markdown(name)
        #expect(document.markdown == expected)
    }

    @Test func redisCommandsKeepTheirLinesInBothOCRPaths() throws {
        let document = CaptureDocument(try CaptureCouncilFixtures.load("redis-commands"))
        let fallback = CapturedText.clean(try CaptureCouncilFixtures.fallbackLines("redis-commands"))
        let commands = "brew install redis\nbrew services start redis\nredis-cli ping"
        #expect(document.blocks.contains(.paragraph(commands)))
        #expect(fallback == document.text)
        #expect(document.html.contains("brew install redis<br>brew services start redis<br>redis-cli ping"))
    }

    @Test func aTranscriptNewlineDoesNotOverrideAMeasuredProseWrap() throws {
        let input = try CaptureCouncilFixtures.load("left-docs-nav")
        let paragraph = try #require(
            input.paragraphs.first { $0.transcript?.hasPrefix("To enable screen capture") == true })
        let transcript = try #require(paragraph.transcript)
        #expect(transcript.contains("\n"))
        #expect(paragraph.lines.count == 2)
        let first = paragraph.lines[0]
        let next = paragraph.lines[1]
        #expect(CapturedText.looksWrapped(first, next: next, left: paragraph.box.minX, right: paragraph.box.maxX))
        let expected =
            "To enable screen capture, open System Settings and grant Screen Recording access to the application."
        #expect(CapturedText.reflow(paragraph.lines, transcript: transcript) == expected)
        #expect(CaptureDocument(input).blocks.contains(.paragraph(expected)))
        #expect(!CaptureDocument(input).html.contains("grant<br>Screen"))
    }

    @Test func hardBreakRetainsALiteralTerminalBackslash() {
        let document = CaptureDocument(blocks: [.paragraph("first \\\nsecond")])
        #expect(document.markdown == "first \\\\\\\nsecond")
    }

    @Test func rejectedItemDoesNotExtendTheRemainingListBounds() throws {
        var input = try CaptureCouncilFixtures.load("split-bullet")
        let flagSource = try CaptureCouncilFixtures.load("word-preservation")
        let flag = try #require(flagSource.paragraphs.first { $0.transcript?.hasPrefix("--timeout") == true })
        let list = try #require(input.lists.first)
        input.paragraphs.append(flag)
        input.lists[0].items.insert(
            .init(text: String((flag.transcript ?? "").dropFirst()), marker: "-", kind: .unordered, box: flag.box),
            at: 0)
        input.lists[0].box = list.box.union(flag.box)

        let reconciled = CaptureReconciliation.prepare(input)
        let surviving = try #require(reconciled.lists.first)
        #expect(surviving.items.map(\.marker) == list.items.map(\.marker))
        #expect(surviving.box == list.items.map(\.box).reduce(CGRect.null) { $0.union($1) })
    }

    @Test func adversarialProportionalPipelinesAndWrappedProseChoicesStayConsistent() {
        func piece(_ text: String, top: CGFloat) -> RecognizedPiece {
            let width = max(0.12, min(0.88, CaptureTypography.referenceWidth(text) / 680))
            return RecognizedPiece(text: text, box: CGRect(x: 0.04, y: top - 0.02, width: width, height: 0.02))
        }

        let proportionalPipelines = [
            "echo this is \"a test\" | tee report.txt",
            "echo this is \"a test\" | tee report.final.txt",
            "echo this is \"a test\" | tee archive.tar.gz",
            "echo this is \"a test\" | tee logs/report.txt",
            "echo this is \"a test\" | tee \"release candidate.txt\"",
            "echo this is \"a test\" | tee \"out|debug.txt\"",
            "echo this is \"a test\" | tee my\\ report.txt",
            "echo this is \"a test\" | scripts/sort",
            "echo this is \"a test\" | Scripts/sort",
            "echo this is \"a test\" | /usr/bin/sort",
            "echo this is \"a test\" | \"/usr/bin/sort\"",
            "echo this is \"a test\" | \"./scripts/sort\"",
            "echo this is \"a test\" | \"~/bin/sort\"",
            "echo this is \"a test\" | \"scripts/sort\" -u",
            "echo this is \"a test\" | \"Scripts/sort\" -u",
            "echo this is \"a test\" | \"My Tool/sort\" -u",
            "echo this is \"a test\" | \"Scripts/sort\" report.txt",
            "echo this is \"a test\" | \"My Tool/sort\" report.txt",
            "echo this is \"a test\" | sort --key=2",
            "echo this is \"a test\" | sort --key=\"2\"",
            "echo this is \"a test\" | grep --regexp=\"\"",
            "echo this is \"a test\" | gzip -9n",
            "echo this is \"a test\" | gzip -n9",
            "echo this is \"a test\" > \"report\"",
            "MyTool export > \"report\"",
            "echo this is \"a test\" | MyTool --sort",
            "echo this is \"a test\" | wc -l",
            "echo \"say \\\"hi\\\"\" | tee report.txt",
            "echo foo\\\\| wc",
            "echo this is \"a test\" >>\"report.txt\"",
            "echo this is \"a test\" >\"report.txt\"",
            "echo this is \"a test\" >\"report\"",
            "echo this is \"a test\" 2>\"err.log\"",
            "echo this is \"a test\" > report.final.txt",
            "echo this is \"a test\" > logs/report.txt",
            "echo this is \"a test\" > \"release candidate.txt\"",
        ]
        for command in proportionalPipelines {
            let lines = [
                piece("To generate the report from all events in the build first run", top: 0.90),
                piece(command, top: 0.87),
                piece("then inspect the report.", top: 0.84),
            ]
            let expected =
                "To generate the report from all events in the build first run\n\(command)\nthen inspect the report."
            #expect(CapturedText.reflow(lines) == expected, "pipeline merged: \(command)")
            #expect(CapturedText.clean(lines) == expected, "fallback pipeline merged: \(command)")
        }

        for command in [
            "git status --short --branch --untracked-files",
            #"Write-Output "Hello" > "out.txt""#,
            #"Write-Output "Hello" > "out.txt'"#,
            #"cd "src"; echo "hi" > "out.txt""#,
            #"for f in *.txt; do cat "$f" > "$f.bak"; done"#,
        ] {
            let lines = [piece(command, top: 0.90), piece("then inspect the report.", top: 0.87)]
            let expected = "\(command)\nthen inspect the report."
            #expect(CapturedText.reflow(lines) == expected)
            #expect(CapturedText.clean(lines) == expected)
        }

        let wrappedChoices: [(String, String)] = [
            ("Choose summary | report.pdf for", "GitHub Actions runners."),
            ("Choose summary | report.pdf for", "each workflow."),
            ("Choose summary | detailed for", "GitHub Actions runners."),
            ("Choose \"detailed\" | \"report/final.pdf\" for", "GitHub Actions runners."),
            ("Choose summary \\| tee report.txt for", "GitHub Actions runners."),
            ("Choose --verbose | quiet before", "saving your settings."),
            ("Select --all | --none before", "running the check."),
            ("npm accepts --color=auto | --color=never", "for plain output."),
            ("npm accepts --color=auto | --color=never | auto", "for plain output."),
            ("select --all | --none before running", "the check again."),
            ("This is enabled when the expression is 2>3.5", "in the preferences."),
            ("This is enabled when the expression is 2>3.5,", "as shown in the example."),
            ("The expression \"beta.txt\" > \"alpha.txt\" evaluates to true", "in lexicographic order."),
            ("When comparing file names, \"report\" > \"draft\" is true", "in the comparator."),
            ("Choose \"on\" | \"yes/no\" before", "saving the preference."),
            ("Choose a \\> report.txt or", "keep the default."),
            ("choose summary | detailed for", "all \"dev | prod\" jobs."),
            ("choose summary | detailed for", "all \"dev -u prod\" jobs."),
            ("choose summary | detailed for", "all dev \\| prod jobs."),
            ("choose summary | detailed for", "all \"dev > report.txt\" jobs."),
            ("choose \"detailed\" | \"report/final.pdf\" for", "all workflows."),
            ("It's possible to choose \"compact | see report.pdf\" | detailed", "in the view picker."),
            ("It's possible to choose 'compact | see report.pdf' | detailed", "in the view picker."),
        ]
        for (first, second) in wrappedChoices {
            let lines = [piece(first, top: 0.90), piece(second, top: 0.87)]
            let expected = "\(first) \(second)"
            #expect(CapturedText.reflow(lines) == expected, "prose stayed split: \(first) / \(second)")
            #expect(CapturedText.clean(lines) == expected, "fallback prose stayed split: \(first) / \(second)")
        }
    }
}
