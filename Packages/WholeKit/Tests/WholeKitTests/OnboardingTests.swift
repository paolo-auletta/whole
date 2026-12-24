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

    @Test func startsOnTheWelcomeWithThreePages() {
        let flow = OnboardingFlow()
        #expect(flow.steps == [.welcome, .fullDiskAccess, .done])
        #expect(flow.step == .welcome)
        #expect(flow.canContinue)
        #expect(!flow.canGoBack)
        #expect(!flow.canSkip)
        #expect(!flow.isLastStep)
    }

    @Test func continueOnTheAccessPageWaitsForAGrant() {
        var flow = OnboardingFlow()
        flow.update(Self.report(.denied))
        #expect(flow.advance() == false)
        #expect(flow.step == .fullDiskAccess)
        #expect(flow.canGoBack)
        #expect(!flow.canContinue)
        #expect(flow.canSkip)

        flow.update(Self.report(.partial, roots: Self.roots))
        #expect(!flow.canContinue)
        #expect(flow.canSkip)
        // Whole can't tell: it doesn't hold the user on the page.
        flow.update(Self.report(.unknown))
        #expect(flow.canContinue)
        #expect(!flow.canSkip)
        flow.update(Self.report(.denied))
        #expect(!flow.canContinue)

        #expect(flow.update(Self.report(.granted)) == true)
        #expect(flow.canContinue)
        #expect(!flow.canSkip)
        #expect(flow.advance() == false)
        #expect(flow.step == .done)
        #expect(flow.isLastStep)
        #expect(flow.canContinue)
        // The last page's Continue finishes it.
        #expect(flow.advance() == true)
    }

    @Test func aGrantMovesOnToYoureSetAfterItsBeat() {
        var flow = OnboardingFlow()
        flow.update(Self.report(.denied))
        _ = flow.advance()
        #expect(flow.update(Self.report(.granted)) == true)
        // Still on the access page, showing "Allowed", until the beat ends.
        #expect(flow.step == .fullDiskAccess)
        let moved = flow.advanceAfterGrant()
        #expect(moved)
        #expect(flow.step == .done)
        #expect(flow.direction == 1)
        // A second call does nothing.
        let again = flow.advanceAfterGrant()
        #expect(!again)
        #expect(flow.step == .done)
    }

    @Test func theBeatDoesNothingIfTheUserMovedOrAccessWentAway() {
        var back = OnboardingFlow()
        back.update(Self.report(.denied))
        _ = back.advance()
        back.update(Self.report(.granted))
        back.back()
        let movedBack = back.advanceAfterGrant()
        #expect(!movedBack)
        #expect(back.step == .welcome)

        var revoked = OnboardingFlow()
        revoked.update(Self.report(.denied))
        _ = revoked.advance()
        revoked.update(Self.report(.granted))
        revoked.update(Self.report(.denied))
        let movedRevoked = revoked.advanceAfterGrant()
        #expect(!movedRevoked)
        #expect(revoked.step == .fullDiskAccess)
    }

    @Test func notNowGoesOnToYoureSet() {
        var flow = OnboardingFlow()
        flow.update(Self.report(.denied))
        flow.skip()
        // Not from the welcome: there's nothing to skip there.
        #expect(flow.step == .welcome)
        _ = flow.advance()
        flow.skip()
        #expect(flow.step == .done)
        #expect(flow.direction == 1)
        #expect(!flow.canSkip)
    }

    @Test func reportsTheGrantOnlyWhenItHappens() {
        var flow = OnboardingFlow()
        #expect(flow.update(Self.report(.denied)) == false)
        #expect(flow.update(Self.report(.granted)) == true)
        #expect(flow.update(Self.report(.granted)) == false)
        #expect(flow.update(Self.report(.partial)) == false)
        #expect(flow.update(Self.report(.granted)) == true)
    }

    @Test func aMacThatAlreadyGrantedAccessSkipsTheAccessPage() {
        var flow = OnboardingFlow()
        flow.update(Self.report(.granted))
        #expect(flow.steps == [.welcome, .done])
        #expect(flow.advance() == false)
        #expect(flow.step == .done)
        #expect(flow.advance() == true)
    }

    @Test func thePagesDontChangeOnceSettled() {
        // Denied first, then granted while on the welcome: the access page stays, so the dots don't jump.
        var flow = OnboardingFlow()
        flow.update(Self.report(.denied))
        flow.update(Self.report(.granted))
        #expect(flow.steps == [.welcome, .fullDiskAccess, .done])

        // Granted only after the user left the welcome: the page stays, showing the grant.
        var moved = OnboardingFlow()
        _ = moved.advance()
        moved.update(Self.report(.granted))
        #expect(moved.steps == [.welcome, .fullDiskAccess, .done])
        #expect(moved.step == .fullDiskAccess)
    }

    @Test func noReportYetKeepsEveryPage() {
        var flow = OnboardingFlow()
        flow.update(nil)
        #expect(flow.steps.count == 3)
        flow.update(Self.report(.granted))
        #expect(flow.steps == [.welcome, .done])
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
        var access = OnboardingFlow(startingAt: .fullDiskAccess)
        #expect(access.step == .fullDiskAccess)
        access.update(Self.report(.granted))
        #expect(access.steps == [.welcome, .fullDiskAccess, .done])
        #expect(access.canContinue)

        var done = OnboardingFlow(startingAt: .done)
        done.update(Self.report(.granted))
        #expect(done.step == .done)
        #expect(done.canGoBack)
    }
}

@Suite struct OnboardingRecordTests {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    /// A fresh, private defaults domain, removed after the test.
    static func withDefaults(_ body: (UserDefaults) -> Void) {
        let name = "dev.whole.tests.onboarding.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        body(defaults)
    }

    @Test func opensOnTheWelcomeAtTheFirstLaunchOnly() {
        Self.withDefaults { defaults in
            let record = OnboardingRecord(defaults: defaults)
            #expect(record.launchStep(access: nil, now: now) == .welcome)
            record.markShown()
            #expect(record.launchStep(access: .denied, now: now) == nil)
            #expect(!record.mayResume(now: now))
        }
    }

    @Test func quitAndReopenAfterAGrantResumesOnYoureSet() {
        // Allow, the grant in Settings, then "Quit & Reopen" before Whole saw it.
        Self.withDefaults { defaults in
            let record = OnboardingRecord(defaults: defaults)
            record.markShown()
            record.markAllowRequested(at: now)
            let later = now.addingTimeInterval(40)
            #expect(record.mayResume(now: later))
            #expect(record.launchStep(access: .granted, now: later) == .done)
        }
    }

    @Test func quitAndReopenFromYoureSetComesBackThere() {
        // Whole saw the grant and moved on to "You're set", then Settings relaunched it.
        Self.withDefaults { defaults in
            let record = OnboardingRecord(defaults: defaults)
            record.markShown()
            record.markAllowRequested(at: now)
            record.markReached(.done, at: now.addingTimeInterval(20))
            #expect(record.step == .done)
            #expect(!record.isCompleted)
            #expect(record.launchStep(access: .granted, now: now.addingTimeInterval(30)) == .done)
        }
    }

    @Test func aRelaunchWithAccessStillMissingGoesBackToTheAccessPage() {
        Self.withDefaults { defaults in
            let record = OnboardingRecord(defaults: defaults)
            record.markShown()
            record.markAllowRequested(at: now)
            #expect(record.launchStep(access: .denied, now: now.addingTimeInterval(30)) == .fullDiskAccess)
            #expect(record.launchStep(access: .partial, now: now.addingTimeInterval(30)) == .fullDiskAccess)
            #expect(record.launchStep(access: .unknown, now: now.addingTimeInterval(30)) == .fullDiskAccess)
        }
    }

    @Test func laterInSettingsLeavesItOnYoureSetWithNothingToResumeOnceFinished() {
        // "Later": no relaunch, the user stays on "You're set" and presses Continue.
        Self.withDefaults { defaults in
            let record = OnboardingRecord(defaults: defaults)
            record.markShown()
            record.markAllowRequested(at: now)
            record.markReached(.done, at: now)
            record.markCompleted()
            #expect(record.isCompleted)
            #expect(record.step == nil)
            #expect(record.activityAt == nil)
            #expect(record.launchStep(access: .granted, now: now.addingTimeInterval(5)) == nil)
        }
    }

    @Test func tooLateOrABackwardClockDoesntResume() {
        Self.withDefaults { defaults in
            let record = OnboardingRecord(defaults: defaults)
            record.markShown()
            record.markAllowRequested(at: now)
            let late = now.addingTimeInterval(OnboardingRecord.resumeWindow + 1)
            #expect(!record.mayResume(now: late))
            #expect(record.launchStep(access: .granted, now: late) == nil)
            #expect(record.launchStep(access: .granted, now: now.addingTimeInterval(-60)) == nil)
        }
    }

    @Test func reachingAnEarlierPageIsntActivity() {
        // Only Allow and "You're set" can lead to a relaunch.
        Self.withDefaults { defaults in
            let record = OnboardingRecord(defaults: defaults)
            record.markShown()
            record.markReached(.fullDiskAccess, at: now)
            #expect(record.step == .fullDiskAccess)
            #expect(record.launchStep(access: .denied, now: now) == nil)
        }
    }

    @Test func theFirstBuildsPendingAllowStillResumes() {
        // The first build wrote only `OnboardingAllowedAt` on a click on Allow. A relaunch into this build within the
        // window picks the onboarding up; reaching a page here replaces the old date.
        Self.withDefaults { defaults in
            defaults.set(true, forKey: OnboardingRecord.shownKey)
            defaults.set(now.addingTimeInterval(-60), forKey: "OnboardingAllowedAt")
            let record = OnboardingRecord(defaults: defaults)
            #expect(record.mayResume(now: now))
            #expect(record.launchStep(access: .granted, now: now) == .done)
            #expect(record.launchStep(access: .denied, now: now) == .fullDiskAccess)
            record.markShown()
            #expect(record.mayResume(now: now))
            record.markReached(.done, at: now)
            #expect(defaults.object(forKey: "OnboardingAllowedAt") == nil)
            #expect(record.activityAt == now)
        }
    }

    @Test func goingBackKeepsTheFirstBuildsAllow() {
        // Resumed on Full Disk Access from the first build's Allow, Back then Get Started reaches that page again:
        // not new activity, so the old date still counts for a later "Quit & Reopen".
        Self.withDefaults { defaults in
            defaults.set(true, forKey: OnboardingRecord.shownKey)
            defaults.set(now.addingTimeInterval(-60), forKey: "OnboardingAllowedAt")
            let record = OnboardingRecord(defaults: defaults)
            record.markReached(.welcome, at: now)
            record.markReached(.fullDiskAccess, at: now)
            #expect(record.activityAt == now.addingTimeInterval(-60))
            #expect(record.launchStep(access: .granted, now: now) == .done)
        }
    }

    @Test func theFirstBuildsStaleAllowDoesntResume() {
        Self.withDefaults { defaults in
            defaults.set(true, forKey: OnboardingRecord.shownKey)
            defaults.set(now.addingTimeInterval(-OnboardingRecord.resumeWindow - 1), forKey: "OnboardingAllowedAt")
            #expect(OnboardingRecord(defaults: defaults).launchStep(access: .granted, now: now) == nil)
        }
    }

    @Test func allowAfterNotNowReopensTheOnboarding() {
        // Not Now completes it; Back and Allow on "You're set" reopen it, so "Quit & Reopen" resumes on "You're set".
        Self.withDefaults { defaults in
            let record = OnboardingRecord(defaults: defaults)
            record.markShown()
            record.markCompleted()
            #expect(!record.mayResume(now: now))
            record.markAllowRequested(at: now)
            #expect(!record.isCompleted)
            #expect(record.launchStep(access: .granted, now: now.addingTimeInterval(60)) == .done)
        }
    }

    @Test func theFirstBuildsCompletedFlagStillCounts() {
        // The first build marked it completed on a grant: that user isn't onboarded again.
        Self.withDefaults { defaults in
            defaults.set(true, forKey: OnboardingRecord.shownKey)
            defaults.set(true, forKey: OnboardingRecord.completedKey)
            defaults.set(now, forKey: "OnboardingAllowedAt")
            let record = OnboardingRecord(defaults: defaults)
            #expect(record.launchStep(access: .granted, now: now) == nil)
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
