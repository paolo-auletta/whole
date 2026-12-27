import CoreGraphics
import Foundation
import Testing

@testable import WholeKit

@Suite struct OnboardingFlowTests {
    static let roots = [
        ProtectedRootAccess(name: "Mail", path: "/Users/u/Library/Mail", access: .denied),
        ProtectedRootAccess(name: "Messages", path: "/Users/u/Library/Messages", access: .readable),
        ProtectedRootAccess(name: "Safari", path: "/Users/u/Library/Safari", access: .unknown),
    ]

    static func report(_ access: FullDiskAccess, roots: [ProtectedRootAccess] = []) -> FullDiskAccessReport {
        FullDiskAccessReport(fullDiskAccess: access, roots: roots)
    }

    @Test func statusFollowsTheReport() {
        #expect(FullDiskAccessStatus(nil) == .checking)
        #expect(FullDiskAccessStatus(Self.report(.granted)) == .granted)
        #expect(FullDiskAccessStatus(Self.report(.denied)) == .denied)
        #expect(FullDiskAccessStatus(Self.report(.unknown)) == .unknown)
    }

    @Test func partialNamesTheRootsWholeStillCantRead() {
        // Only a denied root is one to switch on, as `whole status` says: neither the readable one nor the unknown one
        // is named.
        let status = FullDiskAccessStatus(Self.report(.partial, roots: Self.roots))
        #expect(status == .partial(missing: ["Mail"]))
        #expect(status.needsAccess)
        #expect(FullDiskAccessStatus(Self.report(.partial)) == .partial(missing: []))
    }

    @Test func onlyAKnownGapAsksForAccess() {
        #expect(FullDiskAccessStatus.denied.needsAccess)
        #expect(!FullDiskAccessStatus.granted.needsAccess)
        #expect(!FullDiskAccessStatus.checking.needsAccess)
        #expect(!FullDiskAccessStatus.unknown.needsAccess)
    }

    /// A flow on `step`, reached from the welcome with both permissions missing.
    static func flow(on step: OnboardingStep) -> OnboardingFlow {
        var flow = OnboardingFlow()
        flow.update(report(.denied))
        while flow.step != step { if flow.advance() { break } }
        return flow
    }

    @Test func startsOnTheWelcomeWithEveryPage() {
        let flow = OnboardingFlow()
        #expect(
            flow.steps == [.welcome, .tools, .quickCapture, .keepAwake, .fullDiskAccess, .appearance, .usage, .done])
        #expect(flow.step == .welcome)
        #expect(flow.canContinue)
        #expect(!flow.canGoBack)
        #expect(!flow.canSkip)
        #expect(!flow.isLastStep)
    }

    @Test func goesThroughEveryPageToTheEnd() {
        var flow = OnboardingFlow()
        var seen = [flow.step]
        while !flow.advance() { seen.append(flow.step) }
        #expect(seen == OnboardingStep.allCases)
        #expect(flow.isLastStep)
    }

    @Test func keepAwakesPageFollowsItsTool() {
        var flow = Self.flow(on: .tools)
        flow.holdsLid = false
        #expect(!flow.steps.contains(.keepAwake))
        flow.holdsLid = true
        // After Screen Recording, so the guide can ring Whole's switch.
        _ = flow.advance()
        #expect(flow.step == .quickCapture)
        _ = flow.advance()
        #expect(flow.step == .keepAwake)
    }

    @Test func theLidsPageWaitsForItsHelper() {
        var flow = Self.flow(on: .keepAwake)
        #expect(flow.canSkip)
        #expect(flow.update(LidAccess.needsApproval) == false)
        #expect(flow.canSkip)
        #expect(flow.update(LidAccess.allowed) == true)
        #expect(flow.update(LidAccess.allowed) == false)
        #expect(flow.canContinue)
        #expect(flow.advanceAfterGrant(on: .keepAwake) == true)
        #expect(flow.step == .fullDiskAccess)

        // Allowed, but the helper doesn't answer: the page says so and never holds the user.
        var broken = Self.flow(on: .keepAwake)
        broken.update(LidAccess.unavailable)
        #expect(broken.canContinue)
        #expect(!broken.canSkip)
    }

    @Test func aLidAlreadyAllowedNeedsNoPage() {
        var flow = OnboardingFlow()
        flow.update(LidAccess.allowed)
        #expect(!flow.steps.contains(.keepAwake))
        // Allowed later, or known only after the welcome: the page stays.
        var later = OnboardingFlow()
        later.update(LidAccess.needsApproval)
        later.update(LidAccess.allowed)
        #expect(later.steps.contains(.keepAwake))
        var left = OnboardingFlow()
        _ = left.advance()
        left.update(LidAccess.allowed)
        #expect(left.steps.contains(.keepAwake))
    }

    @Test func quickCapturesPageFollowsItsTool() {
        var flow = Self.flow(on: .tools)
        flow.holdsLid = false
        flow.capturesText = false
        #expect(!flow.steps.contains(.quickCapture))
        #expect(flow.advance() == false)
        #expect(flow.step == .fullDiskAccess)
        flow.back()
        #expect(flow.step == .tools)
        flow.capturesText = true
        #expect(flow.advance() == false)
        #expect(flow.step == .quickCapture)
        // Turned off elsewhere (Settings) while its page shows: the page stays until the user leaves it.
        flow.capturesText = false
        #expect(flow.index == 2)
        flow.skip()
        #expect(flow.step == .fullDiskAccess)
        #expect(!flow.steps.contains(.quickCapture))
    }

    @Test func aPermissionsPageWaitsForItsGrant() {
        var capture = Self.flow(on: .quickCapture)
        #expect(!capture.canContinue)
        #expect(capture.canSkip)
        #expect(capture.update(.granted) == true)
        #expect(capture.update(.granted) == false)
        #expect(capture.canContinue)
        #expect(!capture.canSkip)

        var disk = Self.flow(on: .fullDiskAccess)
        #expect(!disk.canContinue)
        disk.update(Self.report(.partial, roots: Self.roots))
        #expect(disk.canSkip)
        #expect(disk.update(Self.report(.unknown)) == false)
        #expect(disk.update(Self.report(.granted)) == true)
        #expect(disk.update(Self.report(.granted)) == false)
        #expect(disk.canContinue)
        #expect(!disk.canSkip)
        #expect(!disk.asksToReopen)
    }

    /// Granted in front of the user: Settings is asking to quit and reopen Whole, so nothing moves on until it has.
    @Test func fullDiskAccessWaitsForTheReopen() {
        var flow = Self.flow(on: .fullDiskAccess)
        flow.update(Self.report(.denied))
        #expect(flow.update(Self.report(.granted)) == false)
        #expect(flow.update(Self.report(.granted)) == false)
        #expect(flow.asksToReopen)
        #expect(flow.canContinue)
        #expect(!flow.canSkip)
        flow.update(Self.report(.denied))
        #expect(!flow.asksToReopen)

        // Reopened on the same page: the first report has it, and the page moves on by itself.
        var reopened = OnboardingFlow(startingAt: .fullDiskAccess)
        #expect(reopened.update(Self.report(.granted)) == true)
        #expect(!reopened.asksToReopen)
        #expect(reopened.advanceAfterGrant(on: .fullDiskAccess) == true)
    }

    @Test func aStateWholeCantTellNeverHoldsTheUser() {
        var disk = Self.flow(on: .fullDiskAccess)
        disk.update(Self.report(.unknown))
        #expect(disk.canContinue)
        #expect(!disk.canSkip)
        var capture = Self.flow(on: .quickCapture)
        capture.update(.unknown)
        #expect(capture.canContinue)
        #expect(!capture.canSkip)
    }

    @Test func skippingGoesOnToTheNextPage() {
        var flow = Self.flow(on: .tools)
        flow.skip()
        // Nothing to skip there.
        #expect(flow.step == .tools)
        _ = flow.advance()
        flow.skip()
        #expect(flow.step == .keepAwake)
        flow.skip()
        #expect(flow.step == .fullDiskAccess)
        flow.skip()
        #expect(flow.step == .appearance)
        #expect(flow.direction == 1)
    }

    @Test func aGrantMovesOnAfterItsBeat() {
        var flow = Self.flow(on: .quickCapture)
        flow.update(.granted)
        // Still there, showing "Allowed", until the beat ends.
        #expect(flow.step == .quickCapture)
        #expect(flow.advanceAfterGrant(on: .quickCapture) == true)
        #expect(flow.step == .keepAwake)
        // A second call does nothing.
        #expect(flow.advanceAfterGrant(on: .quickCapture) == false)
        flow.update(LidAccess.allowed)
        #expect(flow.advanceAfterGrant(on: .keepAwake) == true)
        #expect(flow.step == .fullDiskAccess)
        flow.update(Self.report(.granted))
        #expect(flow.advanceAfterGrant(on: .fullDiskAccess) == true)
        #expect(flow.step == .appearance)
    }

    @Test func theBeatDoesNothingIfTheUserMovedOrAccessWentAway() {
        var back = Self.flow(on: .fullDiskAccess)
        back.update(Self.report(.granted))
        back.back()
        #expect(back.advanceAfterGrant(on: .fullDiskAccess) == false)
        #expect(back.step == .keepAwake)

        var revoked = Self.flow(on: .fullDiskAccess)
        revoked.update(Self.report(.granted))
        revoked.update(Self.report(.denied))
        #expect(revoked.advanceAfterGrant(on: .fullDiskAccess) == false)
        #expect(revoked.step == .fullDiskAccess)
    }

    @Test func aPermissionThatWasAlreadyThereNeedsNoPage() {
        var flow = OnboardingFlow(screenRecording: .granted)
        flow.update(Self.report(.granted))
        flow.update(LidAccess.allowed)
        #expect(flow.steps == [.welcome, .tools, .appearance, .usage, .done])
    }

    @Test func thePagesDontChangeOnceSettled() {
        // Granted after the first report, or after the user left the welcome: the page stays, so the dots don't jump.
        var flow = OnboardingFlow()
        flow.update(Self.report(.denied))
        flow.update(Self.report(.granted))
        flow.update(.granted)
        #expect(flow.steps == OnboardingStep.allCases)

        var moved = OnboardingFlow()
        _ = moved.advance()
        moved.update(Self.report(.granted))
        #expect(moved.steps == OnboardingStep.allCases)
    }

    @Test func noReportYetKeepsEveryPage() {
        var flow = OnboardingFlow()
        flow.update(nil)
        #expect(flow.steps == OnboardingStep.allCases)
        flow.update(Self.report(.granted))
        #expect(!flow.steps.contains(.fullDiskAccess))
    }

    @Test func backStopsAtTheWelcomeAndTurnsTheTransitionAround() {
        var flow = OnboardingFlow()
        _ = flow.advance()
        flow.back()
        #expect(flow.direction == -1)
        flow.back()
        #expect(flow.step == .welcome)
    }

    @Test func aResumeStartsOnItsPageAndKeepsTheOthers() {
        // Back from Screen Recording's "Quit & Reopen": the page shows the grant.
        var flow = OnboardingFlow(startingAt: .quickCapture, screenRecording: .granted)
        flow.update(Self.report(.granted))
        #expect(flow.step == .quickCapture)
        #expect(flow.steps == OnboardingStep.allCases)
        #expect(flow.canContinue)
    }
}

@Suite struct OnboardingRecordTests {
    /// A fresh, private defaults domain, removed after the test.
    static func withDefaults(_ body: (UserDefaults) -> Void) {
        let name = "dev.whole.tests.onboarding.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        body(defaults)
    }

    @Test func aFreshInstallOpensOnTheWelcome() {
        Self.withDefaults { defaults in
            #expect(OnboardingRecord(defaults: defaults).dueStep == .welcome)
        }
    }

    @Test func aRelaunchComesBackToThePageReached() {
        // Settings' "Quit & Reopen" after a grant, a quit or an update in the middle.
        Self.withDefaults { defaults in
            let record = OnboardingRecord(defaults: defaults)
            record.markShown(on: .welcome)
            #expect(record.dueStep == .welcome)
            for step in OnboardingStep.allCases {
                record.markReached(step)
                #expect(OnboardingRecord(defaults: defaults).dueStep == step)
            }
        }
    }

    @Test func onceCompletedItNeverOpensAgainByItself() {
        Self.withDefaults { defaults in
            let record = OnboardingRecord(defaults: defaults)
            record.markShown(on: .welcome)
            record.markReached(.done)
            record.markCompleted()
            #expect(record.isCompleted)
            #expect(record.step == nil)
            #expect(record.dueStep == nil)
        }
    }

    @Test func aRecordFromAnEarlierVersionStillCounts() {
        Self.withDefaults { defaults in
            defaults.set(true, forKey: OnboardingRecord.shownKey)
            defaults.set("fullDiskAccess", forKey: OnboardingRecord.stepKey)
            #expect(OnboardingRecord(defaults: defaults).dueStep == .fullDiskAccess)
            defaults.set("a page that's gone", forKey: OnboardingRecord.stepKey)
            #expect(OnboardingRecord(defaults: defaults).dueStep == .welcome)
            defaults.set(true, forKey: OnboardingRecord.completedKey)
            #expect(OnboardingRecord(defaults: defaults).dueStep == nil)
        }
    }

    @Test func theInstallersResetIsAFreshInstall() {
        // install.sh deletes these keys when there was no copy of Whole to update.
        Self.withDefaults { defaults in
            let record = OnboardingRecord(defaults: defaults)
            record.markShown(on: .welcome)
            record.markCompleted()
            for key in ["OnboardingShown", "OnboardingCompleted", "OnboardingStep"] {
                defaults.removeObject(forKey: key)
            }
            #expect(record.dueStep == .welcome)
        }
    }
}

/// Window lists front to back, in the window server's coordinates, as `CGWindowListCopyWindowInfo` gives them.
@Suite struct SettingsWindowsTests {
    let settingsPID: Int32 = 500
    let selfPID: Int32 = 42
    let modalLayer = 8
    let main = CGRect(x: 400, y: 200, width: 715, height: 640)

    func settings(_ bounds: CGRect, layer: Int = 0, alpha: Double = 1) -> SettingsWindows.Entry {
        .init(ownerPID: settingsPID, ownerName: "System Settings", layer: layer, alpha: alpha, bounds: bounds)
    }

    func analyze(_ windows: [SettingsWindows.Entry], pid: Int32? = 500) -> SettingsWindows.Analysis {
        SettingsWindows.analyze(windows, settingsPID: pid, selfPID: selfPID, modalLayer: modalLayer)
    }

    @Test func findsTheMainWindow() {
        let menuBar = SettingsWindows.Entry(
            ownerPID: 1, ownerName: "Window Server", layer: 25, bounds: CGRect(x: 0, y: 0, width: 1512, height: 33))
        let result = analyze([menuBar, settings(main)])
        #expect(result == .init(settingsFrame: main, isCovered: false))
    }

    @Test func picksTheBiggestNormalWindowAndIgnoresHiddenOnes() {
        let small = CGRect(x: 0, y: 0, width: 320, height: 220)
        let hidden = CGRect(x: 0, y: 0, width: 1200, height: 900)
        let result = analyze([settings(small), settings(hidden, alpha: 0), settings(main)])
        #expect(result.settingsFrame == main)
    }

    @Test func noMainWindowWhenSettingsHasNone() {
        let tooltip = settings(CGRect(x: 0, y: 0, width: 120, height: 30))
        #expect(analyze([tooltip]).settingsFrame == nil)
        #expect(analyze([]).settingsFrame == nil)
    }

    @Test func findsSettingsByNameBeforeItsPIDIsKnown() {
        let other = SettingsWindows.Entry(ownerPID: 7, ownerName: "Finder", layer: 0, bounds: main)
        let result = analyze([other, settings(main)], pid: nil)
        #expect(result.settingsFrame == main)
    }

    @Test func aSheetCoversIt() {
        let sheet = settings(CGRect(x: 550, y: 230, width: 400, height: 260))
        #expect(analyze([sheet, settings(main)]).isCovered)
        // Settings' own panel above the normal level.
        let panel = settings(CGRect(x: 550, y: 230, width: 400, height: 260), layer: 3)
        #expect(analyze([panel, settings(main)]).isCovered)
    }

    @Test func aSystemPromptCoversIt() {
        let touchID = SettingsWindows.Entry(
            ownerPID: 90, ownerName: "LocalAuthenticationUIAgent", layer: 8,
            bounds: CGRect(x: 640, y: 380, width: 260, height: 280))
        #expect(analyze([touchID, settings(main)]).isCovered)
        let password = SettingsWindows.Entry(
            ownerPID: 91, ownerName: "SecurityAgent", layer: 0, bounds: CGRect(x: 0, y: 0, width: 400, height: 300))
        #expect(analyze([password, settings(main)]).isCovered)
    }

    @Test func anotherAppsWindowInFrontOfSettingsCoversIt() {
        let front = SettingsWindows.Entry(
            ownerPID: 7, ownerName: "Finder", layer: 0, bounds: CGRect(x: 500, y: 300, width: 400, height: 300))
        #expect(analyze([front, settings(main)]).isCovered)
        // Behind it, or beside it, it doesn't.
        #expect(!analyze([settings(main), front]).isCovered)
        let beside = SettingsWindows.Entry(
            ownerPID: 7, ownerName: "Finder", layer: 0, bounds: CGRect(x: 1200, y: 0, width: 300, height: 300))
        #expect(!analyze([beside, settings(main)]).isCovered)
    }

    @Test func wholesOwnWindowsAndSystemChromeDontCoverIt() {
        let guide = SettingsWindows.Entry(
            ownerPID: selfPID, ownerName: "Whole", layer: 3, bounds: CGRect(x: 600, y: 700, width: 480, height: 116))
        let dock = SettingsWindows.Entry(
            ownerPID: 3, ownerName: "Dock", layer: 0, bounds: CGRect(x: 0, y: 0, width: 1512, height: 982))
        #expect(!analyze([guide, dock, settings(main)]).isCovered)
    }

    @Test func smallWindowsDontCoverIt() {
        let tooltip = SettingsWindows.Entry(
            ownerPID: 7, ownerName: "Finder", layer: 0, bounds: CGRect(x: 500, y: 300, width: 80, height: 20))
        #expect(!analyze([tooltip, settings(main)]).isCovered)
    }

    @Test func aMinimizedOrOffSpaceWindowStillCountsAsOpen() {
        #expect(SettingsWindows.hasMainWindow([settings(main, alpha: 0)], settingsPID: settingsPID))
        #expect(
            !SettingsWindows.hasMainWindow([settings(CGRect(x: 0, y: 0, width: 200, height: 100))], settingsPID: 500))
        #expect(!SettingsWindows.hasMainWindow([], settingsPID: settingsPID))
    }

    @Test func readsAWindowListEntry() {
        let info: [String: Any] = [
            kCGWindowOwnerPID as String: NSNumber(value: 500),
            kCGWindowOwnerName as String: "System Settings",
            kCGWindowLayer as String: NSNumber(value: 0),
            kCGWindowAlpha as String: NSNumber(value: 1.0),
            kCGWindowBounds as String: main.dictionaryRepresentation,
        ]
        #expect(SettingsWindows.Entry(info) == settings(main))
        #expect(SettingsWindows.Entry([kCGWindowOwnerPID as String: NSNumber(value: 1)]) == nil)
    }
}

/// AppKit coordinates: a 1512 × 982 screen with a 33 pt menu bar and no Dock in the way.
@Suite struct GuidePlacementTests {
    let visible = CGRect(x: 0, y: 0, width: 1512, height: 949)
    let size = CGSize(width: 480, height: 116)

    func frame(_ settings: CGRect, visible: CGRect? = nil) -> CGRect {
        GuidePlacement.frame(size: size, minimumWidth: 320, settings: settings, visible: visible ?? self.visible)
    }

    @Test func sitsOnTheBottomOfSettingsRightPane() {
        let settings = CGRect(x: 400, y: 150, width: 715, height: 640)
        let guide = frame(settings)
        #expect(guide == CGRect(x: 1115 - 16 - 480, y: 166, width: 480, height: 116))
    }

    @Test func narrowsToFitANarrowSettingsWindow() {
        let settings = CGRect(x: 400, y: 150, width: 420, height: 640)
        let guide = frame(settings)
        #expect(guide.width == CGFloat(420 - 32))
        #expect(guide.maxX == settings.maxX - 16)
    }

    @Test func hangsUnderASettingsWindowTooSmallToHoldIt() {
        let settings = CGRect(x: 400, y: 400, width: 330, height: 280)
        let guide = frame(settings)
        #expect(guide.maxY == 400 - GuidePlacement.gap)
        #expect(guide.maxX == settings.maxX)
        #expect(guide.width == 480)
    }

    @Test func goesAboveWhenThereIsNoRoomUnder() {
        let settings = CGRect(x: 400, y: 20, width: 330, height: 280)
        let guide = frame(settings)
        #expect(guide.minY == 300 + GuidePlacement.gap)
    }

    @Test func staysOnScreen() {
        // Settings hanging off the bottom-right corner: the card comes back in, 8 pt from the edges.
        let settings = CGRect(x: 1100, y: -300, width: 715, height: 640)
        let guide = frame(settings)
        #expect(guide.maxX == visible.maxX - GuidePlacement.screenMargin)
        #expect(guide.minY == visible.minY + GuidePlacement.screenMargin)
    }

    @Test func convertsWindowServerRects() {
        // 100 pt from the top of a 982 pt primary screen, 640 tall: its bottom is 242 pt up.
        let rect = GuidePlacement.appKitRect(
            fromWindowServer: CGRect(x: 400, y: 100, width: 715, height: 640), primaryScreenHeight: 982)
        #expect(rect == CGRect(x: 400, y: 242, width: 715, height: 640))
    }
}

@Suite struct GuideFlightTests {
    let origin = CGPoint(x: 300, y: 400)
    let target = CGPoint(x: 1000, y: 200)

    @Test func liftsOutOfTheRowAndFadesIn() {
        let start = GuideFlight.lifting(from: origin, elapsed: 0)
        #expect(start.center == origin)
        #expect(start.opacity == 0)
        let lifted = GuideFlight.lifting(from: origin, elapsed: 10)
        #expect(lifted.center == CGPoint(x: 300, y: 400 + GuideFlight.lift))
        #expect(lifted.opacity == 1)
        #expect(lifted.blur == 0)
        #expect(lifted.guideOpacity == 0)
    }

    @Test func arcsOverToTheGuideAndLandsExactly() {
        let start = GuideFlight.flying(from: origin, to: target, elapsed: 0)
        #expect(start.center == CGPoint(x: 300, y: 400 + GuideFlight.lift))
        #expect(start.guideOpacity == 0)
        let middle = GuideFlight.flying(from: origin, to: target, elapsed: GuideFlight.flightDuration / 2)
        // Above both ends on the way.
        #expect(middle.center.y > 400 + GuideFlight.lift)
        #expect(middle.blur > 0)
        let end = GuideFlight.flying(from: origin, to: target, elapsed: GuideFlight.flightDuration)
        #expect(end.center == target)
        #expect(end.scale == 1)
        #expect(end.blur.magnitude < 1e-9)
        #expect(end.guideOpacity == 1)
        #expect(GuideFlight.isFinished(flyingFor: GuideFlight.flightDuration))
    }

    @Test func theArcIsCapped() {
        let far = GuideFlight.control(from: .zero, to: CGPoint(x: 4000, y: 0))
        #expect(far.y == 160)
        let near = GuideFlight.control(from: .zero, to: CGPoint(x: 400, y: 0))
        #expect(near.y == 100)
    }
}

@Suite struct PermissionReopenTests {
    private static let settings = PermissionReopen.settingsPage + "Contents/MacOS/SecurityPrivacyExtension"

    private func reopens(
        _ sender: String?, outside: Bool = true, ending: Bool = false, asked: Bool = false
    ) -> Bool {
        PermissionReopen.reopens(
            quitSender: sender, fromOutside: outside, sessionEnding: ending, askedInSettings: asked)
    }

    @Test func reopensAfterSettingsQuitsIt() {
        #expect(reopens(Self.settings))
        // Its quit carries a reason, as a logout's does.
        #expect(reopens(Self.settings, ending: true))
        #expect(reopens(nil, asked: true))
    }

    @Test func staysQuitOtherwise() {
        #expect(!reopens("/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock", asked: true))
        #expect(!reopens("/tmp" + Self.settings))
        #expect(!reopens(nil))
        #expect(!reopens(nil, outside: false, asked: true))
        #expect(!reopens(nil, ending: true, asked: true))
    }
}

// MARK: Whole's switch in System Settings

@Suite struct SettingsRowsTests {
    static let size = CGSize(width: 740, height: 585)

    /// A piece of text from the window's top-left corner, as Vision gives it.
    static func piece(_ text: String, x: CGFloat, y: CGFloat, width: CGFloat = 65, height: CGFloat = 16)
        -> RecognizedPiece
    {
        .init(
            text: text,
            box: CGRect(
                x: x / size.width, y: 1 - (y + height) / size.height, width: width / size.width,
                height: height / size.height))
    }

    @Test func findsTheSwitchOnWholesRow() throws {
        let pieces = [
            Self.piece("Visual Studio Code.app", x: 304, y: 231, width: 150), Self.piece("Whole.app", x: 304, y: 283),
            Self.piece("Not running in background", x: 304, y: 301, width: 150),
        ]
        let frame = try #require(SettingsRows.switchFrame(of: "Whole", in: pieces, size: Self.size))
        // Measured in System Settings: 673…711 across, middle on the name's.
        #expect(abs(frame.minX - 673) < 1)
        #expect(abs(frame.midY - 291) < 1)
    }

    @Test func openAtLoginHasNoSwitch() {
        let pieces = [Self.piece("Whole.app", x: 304, y: 200), Self.piece("Application", x: 480, y: 200)]
        #expect(SettingsRows.switchFrame(of: "Whole", in: pieces, size: Self.size) == nil)
        let both = pieces + [Self.piece("Whole", x: 304, y: 400)]
        #expect(SettingsRows.switchFrame(of: "Whole", in: both, size: Self.size)?.midY == 408)
    }

    @Test func aRowOutOfViewOrInTheSidebarHasNone() {
        #expect(SettingsRows.switchFrame(of: "Whole", in: [], size: Self.size) == nil)
        #expect(
            SettingsRows.switchFrame(of: "Whole", in: [Self.piece("Whole", x: 304, y: 20)], size: Self.size) == nil)
        #expect(
            SettingsRows.switchFrame(of: "Whole", in: [Self.piece("Whole", x: 60, y: 300)], size: Self.size) == nil)
        #expect(
            SettingsRows.switchFrame(of: "Whole", in: [Self.piece("Wholesale", x: 304, y: 300)], size: Self.size)
                == nil)
    }
}
