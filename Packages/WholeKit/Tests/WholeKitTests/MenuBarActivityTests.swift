import Foundation
import Testing

@testable import WholeKit

@Suite struct MenuBarActivityTests {
    @Test func orderingAndAccessibility() {
        var model = MenuBarActivity()
        for kind in MenuBarActivity.Kind.allCases.reversed() {
            model.update(kind, state: .running(kind == .awake ? "∞" : "42%"), now: 0)
        }
        #expect(model.chips.map(\.kind) == [.disk, .speed, .awake])
        #expect(model.chips.map(\.symbol) == ["internaldrive", "network", "cup.and.heat.waves"])
        #expect(model.chips.last?.accessibilityText == "Keep awake, until stopped")
        #expect(
            MenuBarActivity.Chip(kind: .speed, text: "↓ 233 ↑ 41 Mbps").accessibilityText
                == "Speed test, download 233 upload 41 Mbps")
    }

    @Test(arguments: MenuBarActivity.Kind.allCases)
    func naturalFinishAcknowledgedAndReplaced(_ kind: MenuBarActivity.Kind) {
        var model = MenuBarActivity()
        model.update(kind, state: .finished, now: 0)
        #expect(model.chips.isEmpty)  // A saved result is not a new completion.
        model.update(kind, state: .running("42"), now: 1)
        model.update(kind, state: .finished, now: 2)
        #expect(model.chips == [.init(kind: kind, text: "Done")])
        model.update(kind, state: .finished, now: 3)
        #expect(model.chips.count == 1)
        model.update(kind, state: .running("43"), now: 4)
        #expect(model.chips == [.init(kind: kind, text: "43")])
        model.update(kind, state: .inactive, now: 5)
        #expect(model.chips.isEmpty)  // Stopped, failed and cancelled share this state.
    }

    @Test(arguments: MenuBarActivity.Kind.allCases)
    func runningChipRemainsVisibleWithPopoverOpen(_ kind: MenuBarActivity.Kind) {
        var model = MenuBarActivity()
        model.update(kind, state: .running("42"), now: 0)
        model.setVisibility(popoverOpen: true, diskVisible: false)
        #expect(model.chips == [.init(kind: kind, text: "42")])
        model.update(kind, state: .running("43"), now: 1)
        #expect(model.chips == [.init(kind: kind, text: "43")])
        model.update(kind, state: .finished, now: 2)
        #expect(model.chips.isEmpty)
        model.setVisibility(popoverOpen: false, diskVisible: false)
        #expect(model.chips.isEmpty)
    }

    @Test(arguments: MenuBarActivity.Kind.allCases)
    func openingPopoverClearsDoneImmediately(_ kind: MenuBarActivity.Kind) {
        var model = MenuBarActivity()
        model.update(kind, state: .running("42"), now: 0)
        model.update(kind, state: .finished, now: 1)
        let done = model.chips
        #expect(done == [.init(kind: kind, text: "Done")])
        model.setVisibility(popoverOpen: true, diskVisible: false)
        #expect(model.chips.isEmpty)
        model.setVisibility(popoverOpen: false, diskVisible: false)
        model.update(kind, state: .finished, now: 2)
        #expect(model.chips.isEmpty)
    }

    @Test(arguments: MenuBarActivitySettings.Show.allCases)
    func openingPopoverClearsOnlyFinishedActivities(_ show: MenuBarActivitySettings.Show) {
        let settings = MenuBarActivitySettings(show: show)
        var model = MenuBarActivity()
        model.update(.disk, state: .running("42%"), now: 0)
        let disk = model.chips(settings: settings)
        for kind in [MenuBarActivity.Kind.speed, .awake] {
            model.update(kind, state: .running("42"), now: 0)
            model.update(kind, state: .finished, now: 1)
        }
        #expect(model.chips(settings: settings).last?.completed == [.speed, .awake])
        model.setVisibility(popoverOpen: true, diskVisible: false)
        #expect(model.chips(settings: settings) == disk)
        model.setVisibility(popoverOpen: false, diskVisible: false)
        model.update(.disk, state: .finished, now: 2)
        #expect(model.chips(settings: settings).first?.completed == [.disk])
    }

    @Test func diskWindowAcknowledgesOnlyDiskAndOnlyWhenVisible() {
        var model = MenuBarActivity()
        for kind in MenuBarActivity.Kind.allCases { model.update(kind, state: .running("42"), now: 0) }
        model.setVisibility(popoverOpen: false, diskVisible: true)
        #expect(model.chips.count == 3)  // The key Disk window leaves a running chip visible.
        for kind in MenuBarActivity.Kind.allCases { model.update(kind, state: .finished, now: 1) }
        #expect(model.chips.map(\.kind) == [.speed, .awake])
        model.setVisibility(popoverOpen: false, diskVisible: false)
        model.update(.disk, state: .running("43%"), now: 2)
        model.update(.disk, state: .finished, now: 3)
        #expect(model.chips.first?.text == "Done")
        model.setVisibility(popoverOpen: false, diskVisible: true)
        model.setVisibility(popoverOpen: false, diskVisible: false)
        #expect(model.chips.map(\.kind) == [.speed, .awake])
    }

    @Test func speedRateThrottlingAndFinalPendingValue() {
        var model = MenuBarActivity()
        model.update(.speed, state: .running("↓ 1 Mbps"), now: 10)
        model.update(.speed, state: .running("↓ 2 Mbps"), now: 10.1)
        #expect(model.chips.first?.text == "↓ 1 Mbps")
        model.tick(now: 10.9)
        #expect(model.chips.first?.text == "↓ 1 Mbps")
        model.tick(now: 11)
        #expect(model.chips.first?.text == "↓ 2 Mbps")
        model.update(.speed, state: .finished, now: 11.1)
        #expect(model.chips.first?.text == "Done")  // Completion is immediate, outside the rate throttle.
        model.update(.speed, state: .running("↓ 3 Mbps"), now: 11.2)
        #expect(model.chips.first?.text == "↓ 3 Mbps")
    }

    @Test func backgroundDiskRefreshesStayQuiet() {
        var model = MenuBarActivity()
        model.updateDisk(phase: .scanning, fraction: 0.42, background: true, now: 0)
        model.updateDisk(phase: .finished, fraction: nil, background: true, now: 1)
        #expect(model.chips.isEmpty)
        model.updateDisk(phase: .scanning, fraction: 0.42, now: 2)
        model.updateDisk(phase: .finished, fraction: nil, now: 3)
        model.updateDisk(phase: .scanning, fraction: 0.1, background: true, now: 4)
        #expect(model.chips.first?.text == "Done")
    }

    @Test func domainSnapshotsDistinguishStopsFailuresAndNaturalEnds() {
        var model = MenuBarActivity()
        let now = Date(timeIntervalSince1970: 0)
        model.updateDisk(phase: .scanning, fraction: 0.42, now: 0)
        #expect(model.chips.first?.text == "42%")
        model.updateDisk(phase: .cancelled, fraction: 0.42, now: 1)
        #expect(model.chips.isEmpty)
        model.updateDisk(phase: .summarizing, fraction: nil, now: 2)
        model.updateDisk(phase: .finished, fraction: nil, now: 3)
        #expect(model.chips.first?.text == "Done")

        let result = SpeedTestResult(
            testedAt: now, durationMs: 100, downloadBitsPerSecond: 100,
            uploadBitsPerSecond: 200, idleLatencyMs: nil, interface: nil)
        model.updateSpeed(.init(progress: .starting, last: result), now: 0)
        model.updateSpeed(.init(last: result, failure: .stopped, stopping: true), now: 1)
        #expect(model.chips.map(\.kind) == [.disk])
        model.updateSpeed(.init(progress: .starting, last: result), now: 2)
        model.updateSpeed(.init(last: result, finishing: true), now: 3)
        #expect(model.chips.last?.text == "Done")

        let session = KeepAwakeCoordinator.Session(
            startedAt: now, endsAt: now + 60,
            duration: .minutes(1), lidClosed: false)
        model.updateAwake(.init(session: session), at: now, now: 0)
        model.updateAwake(.init(), at: now + 100, now: 1)  // Stopping late is still a stop.
        #expect(model.chips.map(\.kind) == [.disk, .speed])
        model.updateAwake(.init(session: session), at: now, now: 2)
        model.updateAwake(.init(expired: true), at: now, now: 3)  // Natural expiry does not depend on wall time.
        #expect(model.chips.last?.text == "Done")
    }

    @Test(arguments: MenuBarActivitySettings.Position.allCases, MenuBarActivitySettings.Show.allCases)
    func presentation(position: MenuBarActivitySettings.Position, show: MenuBarActivitySettings.Show) {
        let settings = MenuBarActivitySettings(position: position, show: show)
        var model = MenuBarActivity()
        for kind in MenuBarActivity.Kind.allCases {
            model.update(kind, state: .running("42"), now: 0)
        }
        let running = model.chips(settings: settings)
        for kind in MenuBarActivity.Kind.allCases {
            model.update(kind, state: .finished, now: 1)
        }
        let done = model.chips(settings: settings)
        if position == .hidden {
            #expect(running.isEmpty)
            #expect(done.isEmpty)
            return
        }
        let kinds = MenuBarActivity.Kind.allCases
        let symbols = kinds.map { [$0.symbol] }
        #expect(running.map(\.kind) == kinds)
        #expect(running.map(\.text) == Array(repeating: show == .iconOnly ? "" : "42", count: kinds.count))
        #expect(running.map(\.symbols) == (show == .valueOnly ? [[], [], []] : symbols))
        #expect(done.count == 1)
        #expect(done.first?.completed == kinds)
        #expect(done.first?.accessibilityText == "Disk scan, Done, Speed test, Done, Keep awake, Done")
        switch show {
        case .iconAndValue:
            #expect(done.first?.text == "Done")
            #expect(done.first?.symbols == kinds.map(\.symbol))
        case .iconOnly:
            #expect(done.first?.text == "")
            #expect(done.first?.symbols == kinds.map(\.symbol) + ["checkmark"])
        case .valueOnly:
            #expect(done.first?.text == "Done")
            #expect(done.first?.symbols == [])
        }
    }

    @Test func speedFinishesWhileDiskKeepsUpdatingThenBothShareDone() {
        var model = MenuBarActivity()
        model.update(.speed, state: .running("↓ 120 Mbps"), now: 0)
        model.update(.disk, state: .running("42%"), now: 0)
        model.update(.speed, state: .finished, now: 1)
        model.update(.disk, state: .running("62%"), now: 2)
        let mixed = model.chips(settings: .init())
        #expect(mixed.map(\.text) == ["62%", "Done"])
        #expect(mixed.map(\.symbols) == [["internaldrive"], ["network"]])
        #expect(model.chips(settings: .init(show: .valueOnly)).map(\.text) == ["62%", "Done"])
        #expect(
            model.chips(settings: .init(show: .iconOnly)).map(\.symbols) == [
                ["internaldrive"], ["network", "checkmark"],
            ])

        model.update(.disk, state: .finished, now: 3)
        let both = model.chips(settings: .init())
        #expect(both.map(\.text) == ["Done"])
        #expect(both.map(\.symbols) == [["internaldrive", "network"]])
        #expect(both.first?.accessibilityText == "Disk scan, Done, Speed test, Done")
        model.setVisibility(popoverOpen: true, diskVisible: false)
        #expect(model.chips(settings: .init()).isEmpty)
        model.setVisibility(popoverOpen: false, diskVisible: false)
        #expect(model.chips(settings: .init()).isEmpty)
    }

    @Test func restartingOrViewingOneActivityKeepsTheOtherCompletions() {
        var model = MenuBarActivity()
        for kind in MenuBarActivity.Kind.allCases {
            model.update(kind, state: .running("42"), now: 0)
            model.update(kind, state: .finished, now: 1)
        }
        model.update(.speed, state: .running("↓ 20 Mbps"), now: 2)
        let mixed = model.chips(settings: .init())
        #expect(mixed.map(\.text) == ["↓ 20 Mbps", "Done"])
        #expect(mixed.last?.completed == [.disk, .awake])
        #expect(mixed.last?.symbols == ["internaldrive", "cup.and.heat.waves"])
        model.setVisibility(popoverOpen: false, diskVisible: true)
        model.update(.speed, state: .inactive, now: 3)
        let remaining = model.chips(settings: .init(show: .valueOnly))
        #expect(remaining.map(\.text) == ["Done"])
        #expect(remaining.first?.accessibilityText == "Keep awake, Done")
    }

    @Test func valueModeDoneLooksTheSameWhenItsActivitiesChange() {
        var model = MenuBarActivity()
        for kind in [MenuBarActivity.Kind.disk, .speed] {
            model.update(kind, state: .running("42"), now: 0)
            model.update(kind, state: .finished, now: 1)
        }
        let value = MenuBarActivitySettings(show: .valueOnly)
        let both = model.chips(settings: value)
        model.setVisibility(popoverOpen: false, diskVisible: true)
        let speedOnly = model.chips(settings: value)
        #expect(both != speedOnly)
        #expect(speedOnly.first?.accessibilityText == "Speed test, Done")
        #expect(MenuBarActivity.looksSame(both, speedOnly))
        #expect(!MenuBarActivity.looksSame(model.chips(settings: .init()), speedOnly))
        #expect(!MenuBarActivity.looksSame(both, both + speedOnly))
        #expect(!MenuBarActivity.looksSame(both, []))
    }

    @Test func settingsPersistAndInvalidValuesFallBackIndependently() throws {
        let suite = "dev.whole.tests.menuBar.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(MenuBarActivitySettings(defaults: defaults) == .init(position: .right, show: .iconAndValue))
        let preferred = MenuBarActivitySettings(position: .left, show: .valueOnly)
        preferred.save(to: defaults)
        #expect(MenuBarActivitySettings(defaults: defaults) == preferred)
        defaults.set("futurePosition", forKey: MenuBarActivitySettings.positionKey)
        #expect(MenuBarActivitySettings(defaults: defaults) == .init(position: .right, show: .valueOnly))
    }

    @Test func formattingAndMissingValues() {
        #expect(MenuBarActivity.percent(nil) == "—")
        #expect(MenuBarActivity.percent(.nan) == "—")
        #expect(MenuBarActivity.percent(-1) == "0%")
        #expect(MenuBarActivity.percent(2) == "100%")
        #expect(MenuBarActivity.percent(0.4299) == "42%")
        #expect(MenuBarActivity.rates(.starting) == "↓ — Mbps")
        #expect(MenuBarActivity.rates(.init(phase: .download, downloadBitsPerSecond: 233_200_000)) == "↓ 233 Mbps")
        #expect(
            MenuBarActivity.rates(
                .init(phase: .upload, downloadBitsPerSecond: 233_200_000, uploadBitsPerSecond: 40_700_000))
                == "↓ 233 ↑ 41 Mbps")
        #expect(MenuBarActivity.rates(.init(phase: .download, downloadBitsPerSecond: 20)) == "↓ <1 Mbps")
        // Halves round up, never down to 0 Mbps or to even.
        #expect(MenuBarActivity.rates(.init(phase: .download, downloadBitsPerSecond: 500_000)) == "↓ 1 Mbps")
        #expect(MenuBarActivity.rates(.init(phase: .download, downloadBitsPerSecond: 2_500_000)) == "↓ 3 Mbps")
        let now = Date(timeIntervalSince1970: 0)
        #expect(MenuBarActivity.timeLeft(endsAt: nil, now: now) == "∞")
        #expect(MenuBarActivity.timeLeft(endsAt: now + 5040, now: now) == "1h 24m")
        #expect(MenuBarActivity.timeLeft(endsAt: now + 1440, now: now) == "24m")
        #expect(MenuBarActivity.timeLeft(endsAt: now + 59, now: now) == "<1m")
        #expect(MenuBarActivity.timeLeft(endsAt: now - 1, now: now) == "<1m")
    }
}
