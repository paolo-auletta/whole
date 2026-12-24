import AppKit
import CoreGraphics
import CoreText
import Foundation
import Testing

@testable import WholeKit

@Suite struct CaptureShortcutTests {
    @Test func theDefaultIsControlShiftCommandO() {
        #expect(CaptureShortcut.default.keys() == ["⌃", "⇧", "⌘", "O"])
        #expect(CaptureShortcut.default.display() == "⌃⇧⌘O")
        #expect(CaptureShortcut.default.problem() == nil)
    }

    @Test func modifiersPrintInMacOSOrder() {
        let all = CaptureShortcut(keyCode: KeyCode.a, modifiers: [.command, .shift, .option, .control])
        #expect(all.keys() == ["⌃", "⌥", "⇧", "⌘", "A"])
    }

    @Test func specialKeysHaveTheirOwnNames() {
        #expect(CaptureShortcut.keyName(KeyCode.space) == "Space")
        #expect(CaptureShortcut.keyName(0x7A) == "F1")
        #expect(CaptureShortcut.keyName(0x7E) == "↑")
        #expect(CaptureShortcut.keyName(KeyCode.return) == "↩")
        // The layout doesn't rename them.
        #expect(CaptureShortcut.keyName(KeyCode.space) { _ in " " } == "Space")
    }

    @Test func theLayoutNamesTheKeyAndTheUSLayoutIsTheFallback() {
        // On an AZERTY layout the US layout's A key types Q.
        #expect(CaptureShortcut.keyName(KeyCode.a) { _ in "q" } == "Q")
        #expect(CaptureShortcut.keyName(KeyCode.a) { _ in nil } == "A")
        #expect(CaptureShortcut.keyName(KeyCode.a) { _ in "\u{10}" } == "A")
        #expect(CaptureShortcut.keyName(KeyCode.a) { _ in "" } == "A")
        #expect(CaptureShortcut.keyName(0xFF) == "#255")
    }

    @Test func convertsAppKitAndCarbonModifiers() {
        let cocoa: UInt = (1 << 17) | (1 << 18) | (1 << 20) | (1 << 16)  // ⇧ ⌃ ⌘, and Caps Lock (ignored)
        #expect(CaptureShortcut.Modifiers(cocoaFlags: cocoa) == [.shift, .control, .command])
        #expect(CaptureShortcut.Modifiers(cocoaFlags: 1 << 19) == [.option])
        let modifiers: CaptureShortcut.Modifiers = [.control, .shift, .command]
        #expect(modifiers.carbonFlags == 0x100 | 0x200 | 0x1000)
        #expect(CaptureShortcut.Modifiers(carbonFlags: modifiers.carbonFlags) == modifiers)
        #expect(CaptureShortcut.Modifiers(carbonFlags: 0x800) == [.option])
    }

    @Test func needsControlOrOptionOrCommandWithAnotherModifier() {
        func problem(_ modifiers: CaptureShortcut.Modifiers, _ key: UInt16 = KeyCode.o) -> CaptureShortcut.Problem? {
            CaptureShortcut(keyCode: key, modifiers: modifiers).problem()
        }
        #expect(problem([]) == .needsModifier)
        #expect(problem([.shift]) == .needsModifier)
        // ⌘ alone would take ⌘O from every app.
        #expect(problem([.command]) == .needsModifier)
        #expect(problem([.command, .shift]) == nil)
        #expect(problem([.control]) == nil)
        #expect(problem([.option]) == nil)
        #expect(problem([.option, .shift]) == nil)
    }

    @Test func functionKeysMayStandAlone() {
        #expect(CaptureShortcut(keyCode: 0x69, modifiers: []).problem() == nil)  // F13
        #expect(CaptureShortcut(keyCode: 0x7A, modifiers: [.shift]).problem() == nil)
    }

    @Test func aModifierKeyIsNoKey() {
        #expect(CaptureShortcut(keyCode: 0x37, modifiers: [.command]).problem() == .noKey)  // ⌘ itself
        #expect(CaptureShortcut(keyCode: 0x3B, modifiers: [.control, .shift]).problem() == .noKey)  // ⌃ itself
    }

    @Test func reservedAndSystemShortcutsAreRefused() {
        #expect(CaptureShortcut(keyCode: KeyCode.q, modifiers: [.control, .command]).problem() == .reserved)
        #expect(CaptureShortcut(keyCode: KeyCode.four, modifiers: [.command, .shift]).problem() == .reserved)
        #expect(CaptureShortcut(keyCode: KeyCode.space, modifiers: [.control]).problem() == .reserved)
        // One the Mac has on in System Settings.
        let mission = CaptureShortcut(keyCode: 0x7E, modifiers: [.control])
        #expect(mission.problem() == nil)
        #expect(mission.problem(systemShortcuts: [mission]) == .reserved)
        #expect(CaptureShortcut.default.problem(systemShortcuts: [mission]) == nil)
    }

    @Test func roundTripsThroughJSON() throws {
        let shortcut = CaptureShortcut(keyCode: 0x7A, modifiers: [.option, .command])
        let data = try JSONEncoder().encode(shortcut)
        #expect(try JSONDecoder().decode(CaptureShortcut.self, from: data) == shortcut)
    }
}

@Suite struct QuickCaptureSettingsTests {
    private func withScratch(_ body: (UserDefaults) throws -> Void) rethrows {
        let name = "dev.whole.tests.capture.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        defer { defaults.removePersistentDomain(forName: name) }
        try body(defaults)
    }

    @Test func onWithTheDefaultShortcutWhenNothingIsStored() {
        withScratch { defaults in
            let settings = QuickCaptureSettings(defaults: defaults)
            #expect(settings.enabled)
            #expect(settings.shortcut == .default)
        }
    }

    @Test func savesAndLoads() {
        withScratch { defaults in
            let saved = QuickCaptureSettings(
                enabled: false, shortcut: CaptureShortcut(keyCode: KeyCode.a, modifiers: [.control, .option]))
            saved.save(to: defaults)
            #expect(QuickCaptureSettings(defaults: defaults) == saved)
        }
    }

    @Test func formatPreferenceSurvivesDisablingAndPlainCaptures() {
        withScratch { defaults in
            var prefs = QuickCaptureSettings(defaults: defaults)
            let heading = CaptureResult(document: .init(blocks: [.heading(level: 1, text: "Title")]))
            #expect(prefs.formatted(heading).canToggle)
            #expect(!prefs.formatted(heading).isMarkdown)
            prefs.prefersMarkdown = true
            prefs.save(to: defaults)
            var copied = QuickCaptureSettings(defaults: defaults).formatted(heading)
            #expect(copied.copied == "# Title")
            #expect(copied.copiedHTML != nil)
            copied.toggle()
            #expect(prefs.formatted(heading).isMarkdown)
            #expect(!prefs.formatted(.init(text: "plain")).isMarkdown)
            prefs.offersFormatSwitch = false
            prefs.save(to: defaults)
            let restored = QuickCaptureSettings(defaults: defaults)
            var fixed = restored.formatted(heading)
            #expect(fixed.isMarkdown)
            #expect(fixed.copiedHTML != nil)
            #expect(!fixed.canToggle)
            #expect(fixed.toggle() == "# Title")
            #expect(!restored.formatted(.init(text: "plain")).isMarkdown)
            prefs.prefersMarkdown = false
            prefs.save(to: defaults)
            #expect(
                QuickCaptureSettings(defaults: defaults).formatted(heading) == CaptureResult(text: heading.original))
        }
    }

    @Test func legacyTextOnlyDoesNotReviveAnOldMarkdownDefault() {
        withScratch { defaults in
            defaults.set(false, forKey: "WholeCaptureAllowsMarkdown")
            defaults.set(true, forKey: "WholeCapturePrefersMarkdown")
            let prefs = QuickCaptureSettings(defaults: defaults)
            #expect(!prefs.prefersMarkdown)
            #expect(!prefs.offersFormatSwitch)
            prefs.save(to: defaults)
            #expect(QuickCaptureSettings(defaults: defaults) == prefs)
        }
    }

    @Test func anUnreadableOrInvalidShortcutReadsAsTheDefault() throws {
        try withScratch { defaults in
            defaults.set(Data("nope".utf8), forKey: QuickCaptureSettings.shortcutKey)
            #expect(QuickCaptureSettings(defaults: defaults).shortcut == .default)
            let bare = CaptureShortcut(keyCode: KeyCode.a, modifiers: [])
            defaults.set(try JSONEncoder().encode(bare), forKey: QuickCaptureSettings.shortcutKey)
            #expect(QuickCaptureSettings(defaults: defaults).shortcut == .default)
        }
    }
}

@Suite struct CapturedTextAssemblyTests {
    /// A piece at `x`, on a line whose top is `top` (both in a 0–1 image, y up), one line high.
    private func piece(_ text: String, x: CGFloat, top: CGFloat, width: CGFloat = 0.2, height: CGFloat = 0.05)
        -> RecognizedPiece
    {
        RecognizedPiece(text: text, box: CGRect(x: x, y: top - height, width: width, height: height))
    }

    @Test func linesTopToBottomAndWordsLeftToRight() {
        let pieces = [
            piece("world", x: 0.4, top: 0.9),
            piece("second", x: 0.1, top: 0.8),
            piece("Hello", x: 0.1, top: 0.9),
            piece("line", x: 0.4, top: 0.8),
        ]
        #expect(CapturedText.assemble(pieces) == "Hello world\nsecond line")
    }

    @Test func aSlightlyOffsetOrTallerPieceStaysOnItsLine() {
        let pieces = [
            piece("Total", x: 0.1, top: 0.9),
            // A bit lower, as a baseline drifts on a slanted photo, and taller (a bigger font).
            piece("42 €", x: 0.6, top: 0.885, height: 0.07),
            piece("Next", x: 0.1, top: 0.8),
        ]
        #expect(CapturedText.assemble(pieces) == "Total 42 €\nNext")
    }

    @Test func linesThatOnlyTouchStayApart() {
        let pieces = [
            piece("upper", x: 0.1, top: 0.9),
            // Overlaps the line above by a fifth of its height: another line.
            piece("lower", x: 0.3, top: 0.86),
        ]
        #expect(CapturedText.assemble(pieces) == "upper\nlower")
    }

    @Test func dropsEmptyPiecesAndTrimsThem() {
        let pieces = [piece("  padded ", x: 0.1, top: 0.9), piece("   ", x: 0.5, top: 0.9)]
        #expect(CapturedText.assemble(pieces) == "padded")
        #expect(CapturedText.assemble([]) == "")
    }

    @Test func columnsOnOneLineReadLeftToRight() {
        let pieces = [
            piece("Name", x: 0.05, top: 0.5), piece("Size", x: 0.7, top: 0.5), piece("Kind", x: 0.4, top: 0.5),
        ]
        #expect(CapturedText.assemble(pieces) == "Name Kind Size")
    }
}

@Suite struct JoiningLinesTests {
    @Test func lineBreaksBecomeSpaces() {
        #expect(CapturedText.joiningLines("one\ntwo\r\nthree") == "one two three")
    }

    @Test func anAmbiguousASCIIHyphenStaysInTheWord() {
        #expect(CapturedText.joiningLines("an exam-\nple of it") == "an exam-ple of it")
    }

    @Test func aHyphenBeforeACapitalOrADigitStays() {
        #expect(CapturedText.joiningLines("Jean-\nPaul") == "Jean-Paul")
        #expect(CapturedText.joiningLines("COVID-\n19") == "COVID-19")
    }

    @Test func aDashOnItsOwnKeepsTheSpaces() {
        #expect(CapturedText.joiningLines("before -\nafter") == "before - after")
    }

    @Test func collapsesWhitespaceAndBlankLinesAndTrims() {
        #expect(CapturedText.joiningLines("  first   line \n\n\n  second\tline  ") == "first line second line")
        #expect(CapturedText.joiningLines("\n\n") == "")
    }

    @Test func oneLineStaysAsItIs() {
        #expect(CapturedText.joiningLines("just one line") == "just one line")
    }

    @Test func thePreviewIsOneLineAndBounded() {
        #expect(CapturedText.preview("Hello\n  world") == "Hello world")
        let long = String(repeating: "word ", count: 100)
        let preview = CapturedText.preview(long, limit: 20)
        #expect(preview.count == 21)
        #expect(preview.hasSuffix("…"))
    }
}

@Suite struct CaptureResultTests {
    @Test func togglesTextAndMarkdownWithHTMLOnlyInMarkdownMode() {
        var result = CaptureResult(document: CaptureDocument(blocks: [.heading(level: 1, text: "Title")]))
        #expect(result.canToggle)
        #expect(result.copied == "Title")
        #expect(result.copiedHTML == nil)
        #expect(result.actionTitle == "Copy as Markdown")
        #expect(result.toggle() == "# Title")
        #expect(result.copiedHTML == "<meta charset=\"utf-8\">\n<h1>Title</h1>")
        #expect(result.actionTitle == "Copy as Text")
        #expect(result.toggle() == "Title")
        #expect(result.copiedHTML == nil)
    }

    @Test func fallbackAndIdenticalRepresentationsHaveNoButton() {
        var fallback = CaptureResult(text: "an exam-\nple")
        #expect(!fallback.canToggle)
        #expect(fallback.toggle() == "an exam-\nple")
        #expect(!fallback.isMarkdown)
        var plain = CaptureResult(document: CaptureDocument(blocks: [.paragraph("One sentence.")]))
        #expect(!plain.canToggle)
        #expect(plain.toggle() == "One sentence.")
    }
}

@Suite struct CaptureGeometryTests {
    let screen = CGRect(x: 1440, y: -200, width: 1920, height: 1080)

    @Test func theSelectionRunsEitherWayAndSnapsToWholePoints() {
        let down = CaptureGeometry.selection(
            from: CGPoint(x: 1500.4, y: 300.6), to: CGPoint(x: 1700.2, y: 100.5), in: screen)
        let up = CaptureGeometry.selection(
            from: CGPoint(x: 1700.2, y: 100.5), to: CGPoint(x: 1500.4, y: 300.6), in: screen)
        #expect(down == CGRect(x: 1500, y: 100, width: 201, height: 201))
        #expect(down == up)
    }

    @Test func aDragPastTheScreensEdgeStopsThere() {
        let selection = CaptureGeometry.selection(
            from: CGPoint(x: 3000, y: 500), to: CGPoint(x: 4000, y: 2000), in: screen)
        #expect(selection == CGRect(x: 3000, y: 500, width: 360, height: 380))
    }

    @Test func aTinyDragIsAClick() {
        #expect(!CaptureGeometry.isCapturable(CGRect(x: 0, y: 0, width: 3, height: 100)))
        #expect(!CaptureGeometry.isCapturable(.zero))
        #expect(CaptureGeometry.isCapturable(CGRect(x: 0, y: 0, width: 4, height: 4)))
    }

    @Test func theSourceRectIsFromTheDisplaysTopLeft() {
        // 100 pt in from the screen's left edge, its top 80 pt under the screen's top (which is at y 880).
        let selection = CGRect(x: 1540, y: 700, width: 300, height: 100)
        #expect(
            CaptureGeometry.sourceRect(of: selection, on: screen) == CGRect(x: 100, y: 80, width: 300, height: 100))
    }

    @Test func pixelsFollowTheScale() {
        let size = CaptureGeometry.pixelSize(of: CGRect(x: 0, y: 0, width: 301, height: 100), scale: 2)
        #expect(size.width == 602)
        #expect(size.height == 200)
    }
}

@Suite struct CaptureToastPlacementTests {
    let size = CGSize(width: 400, height: 44)

    @Test func centeredUnderTheMenuBar() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let visible = CGRect(x: 0, y: 0, width: 1512, height: 945)
        let origin = CaptureToastPlacement.origin(for: size, screen: screen, visible: visible, safeTop: 37)
        #expect(origin.x == 556)
        #expect(origin.y + size.height == 945 - CaptureToastPlacement.gap)
    }

    @Test func underTheNotchWhenTheMenuBarIsHidden() {
        // A full-screen space: the visible frame reaches the top, and the notch is 37 pt.
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let origin = CaptureToastPlacement.origin(for: size, screen: screen, visible: screen, safeTop: 37)
        #expect(origin.y + size.height == 982 - 37 - CaptureToastPlacement.gap)
    }

    @Test func onASecondScreen() {
        let screen = CGRect(x: -1920, y: 200, width: 1920, height: 1080)
        let visible = CGRect(x: -1920, y: 200, width: 1920, height: 1055)
        let origin = CaptureToastPlacement.origin(for: size, screen: screen, visible: visible, safeTop: 0)
        #expect(origin.x == CGFloat(-1920 + 760))
        #expect(origin.y + size.height == 1255 - CaptureToastPlacement.gap)
    }
}

@Suite struct QuickCaptureStatusBoxTests {
    @Test func reportsWhatTheAppWroteAndReadsThePermissionOnDemand() {
        let box = QuickCaptureStatusBox { .denied }
        #expect(box.current == .init(enabled: true, shortcut: "⌃⇧⌘O", active: false))
        box.update(settings: QuickCaptureSettings(enabled: true), shortcut: "⌃⇧⌘O", active: true)
        #expect(box.current.active)
        #expect(box.screenRecordingAccess == .denied)
    }

    @Test func statusIncludesQuickCapture() async {
        let box = QuickCaptureStatusBox { .granted }
        box.update(settings: QuickCaptureSettings(enabled: false), shortcut: "⌃⇧⌘O", active: false)
        let service = StatusService(
            flavor: .debug, cpu: CPUSampleBox(), stats: SystemStatsSampler(calls: .live()),
            probe: ProtectedRootsAccessProbe(roots: []), loginItem: FakeLoginItem(), quickCapture: box)
        let snapshot = await service.snapshot()
        #expect(snapshot.quickCapture == .init(enabled: false, shortcut: "⌃⇧⌘O", active: false))
        #expect(snapshot.permissions.screenRecording == .granted)
    }

    @Test func unknownScreenRecordingAccessDecodesAsUnknown() throws {
        #expect(try JSONDecoder().decode(ScreenRecordingAccess.self, from: Data(#""future""#.utf8)) == .unknown)
    }

    private struct FakeLoginItem: LoginItemService {
        var state: LaunchAtLoginState { .disabled }
        func register() throws {}
    }
}

/// Vision on an image with text drawn into it: the real recognizer, end to end, without a screen or a permission.
@Suite struct TextRecognizerTests {
    /// `lines` drawn in black on white, 28 pt Helvetica at 2× (as a Retina capture), one under the other.
    private func image(_ lines: [String], width: Int = 900) throws -> CGImage {
        let lineHeight = 80
        let height = lineHeight * lines.count + 40
        let context = try #require(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let font = CTFontCreateWithName("Helvetica" as CFString, 56, nil)
        for (index, line) in lines.enumerated() {
            let string = NSAttributedString(
                string: line,
                attributes: [.font: font, .foregroundColor: CGColor(gray: 0, alpha: 1)])
            let ctLine = CTLineCreateWithAttributedString(string)
            context.textPosition = CGPoint(x: 30, y: height - 20 - lineHeight * (index + 1) + 20)
            CTLineDraw(ctLine, context)
        }
        return try #require(context.makeImage())
    }

    /// GitHub's hosted Macs can't compile Vision's text model, so that one error is a known issue there. Everywhere
    /// else, and for any other failure, the tests stay strict.
    private func allowingNoTextModelOnGitHub(_ body: () async throws -> Void) async throws {
        try await withKnownIssue("Vision's text model can't compile on this runner", isIntermittent: true) {
            try await body()
        } when: {
            ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true"
        } matching: { issue in
            issue.error.map { String(describing: $0).contains("e5rt_e5_compiler_compile") } ?? false
        }
    }

    @Test func readsLinesInOrder() async throws {
        try await allowingNoTextModelOnGitHub {
            let text = try await TextRecognizer.text(
                in: image(["Quick capture works", "on two lines"]), preferredLanguages: ["en-US"])
            #expect(text == "Quick capture works\non two lines")
        }
    }

    @Test func anImageWithoutTextReadsAsEmpty() async throws {
        try await allowingNoTextModelOnGitHub {
            let text = try await TextRecognizer.text(in: image([]))
            #expect(text == "")
        }
    }

    @Test func readsInThePreferredLanguagesVisionSupports() {
        let supported = ["en-US", "fr-FR", "it-IT", "zh-Hans", "zh-Hant", "pt-BR"]
        #expect(
            TextRecognizer.recognitionLanguages(preferred: ["it-IT", "en-GB", "it-CH"], supported: supported)
                == ["it-IT", "en-US"])
        #expect(TextRecognizer.recognitionLanguages(preferred: ["zh-Hant-TW"], supported: supported) == ["zh-Hant"])
        // None supported: empty, so the recognizer detects the language instead.
        #expect(TextRecognizer.recognitionLanguages(preferred: ["el-GR"], supported: supported).isEmpty)
    }

    @Test func theMinimumTextHeightNeverExceedsVisionsDefault() {
        let visionDefault: Float = 1 / 32
        #expect(TextRecognizer.minimumTextHeightFraction(imageHeight: 100) == visionDefault)
        #expect(TextRecognizer.minimumTextHeightFraction(imageHeight: 1000) == Float(0.008))
        #expect(TextRecognizer.minimumTextHeightFraction(imageHeight: 0) == visionDefault)
    }
}

@Suite struct ShortcutRecordingTests {
    @Test func escCancelsAndDeleteResets() {
        #expect(ShortcutRecording.outcome(keyCode: KeyCode.escape, modifiers: []) == .cancel)
        #expect(ShortcutRecording.outcome(keyCode: KeyCode.delete, modifiers: []) == .reset)
        #expect(ShortcutRecording.outcome(keyCode: KeyCode.forwardDelete, modifiers: []) == .reset)
    }

    @Test func aGoodCombinationIsAccepted() {
        #expect(
            ShortcutRecording.outcome(keyCode: KeyCode.a, modifiers: [.control, .option])
                == .accept(CaptureShortcut(keyCode: KeyCode.a, modifiers: [.control, .option])))
        // With modifiers, esc and delete are combinations like any other.
        #expect(
            ShortcutRecording.outcome(keyCode: KeyCode.delete, modifiers: [.control, .option])
                == .accept(CaptureShortcut(keyCode: KeyCode.delete, modifiers: [.control, .option])))
    }

    @Test func aWeakOrReservedOneIsRejectedWithItsReason() {
        #expect(ShortcutRecording.outcome(keyCode: KeyCode.a, modifiers: [.shift]) == .reject(.needsModifier))
        #expect(ShortcutRecording.outcome(keyCode: KeyCode.a, modifiers: []) == .reject(.needsModifier))
        #expect(ShortcutRecording.outcome(keyCode: KeyCode.a, modifiers: [.command]) == .reject(.needsModifier))
        #expect(ShortcutRecording.outcome(keyCode: KeyCode.q, modifiers: [.command]) == .reject(.reserved))
        #expect(
            ShortcutRecording.outcome(keyCode: KeyCode.escape, modifiers: [.command, .option]) == .reject(.reserved))
    }

    @Test func regionOnlyTraditionalChineseMatchesHantNotHans() {
        let supported = ["en-Latn-US", "zh-Hans-CN", "zh-Hant-TW"]
        #expect(TextRecognizer.recognitionLanguages(preferred: ["zh-TW"], supported: supported) == ["zh-Hant-TW"])
        #expect(TextRecognizer.recognitionLanguages(preferred: ["zh-HK"], supported: supported) == ["zh-Hant-TW"])
        #expect(TextRecognizer.recognitionLanguages(preferred: ["zh-CN"], supported: supported) == ["zh-Hans-CN"])
    }
}
