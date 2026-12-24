import Darwin
import Foundation
import Synchronization
import Testing
import WholeTestSupport

@testable import WholeKit

@Suite struct LaunchAtLoginTests {
    private let installed = "/Applications/Whole.app"

    private func run(
        flavor: Flavor = .release, bundlePath: String? = nil, handled: Bool = false, _ service: FakeLoginItem
    ) -> LaunchAtLogin.Outcome {
        LaunchAtLogin.registerOnFirstLaunch(
            flavor: flavor, bundlePath: bundlePath ?? installed, home: "/Users/u", handled: handled,
            service: service)
    }

    @Test func firstLaunchOfTheInstalledAppRegisters() {
        let service = FakeLoginItem(state: .disabled)
        let outcome = run(service)
        #expect(outcome == .registered(.enabled))
        #expect(outcome.marksHandled)
        #expect(service.registerCount == 1)
    }

    @Test func registeringCanEndUpAwaitingApproval() {
        let service = FakeLoginItem(state: .disabled, stateAfterRegister: .requiresApproval)
        #expect(run(service) == .registered(.requiresApproval))
    }

    @Test func anUnknownStateStillRegisters() {
        let service = FakeLoginItem(state: .unknown)
        #expect(run(service) == .registered(.enabled))
        #expect(service.registerCount == 1)
    }

    @Test func debugNeverRegisters() {
        let service = FakeLoginItem(state: .disabled)
        let outcome = run(flavor: .debug, service)
        #expect(outcome == .skippedDebug)
        #expect(!outcome.marksHandled)
        #expect(service.registerCount == 0)
    }

    /// The user turned it off in System Settings after Whole turned it on: that choice sticks.
    @Test func aHandledLaunchNeverRegistersAgain() {
        let service = FakeLoginItem(state: .disabled)
        #expect(run(handled: true, service) == .skippedAlreadyHandled)
        #expect(service.registerCount == 0)
    }

    @Test func alreadyEnabledIsMarkedWithoutRegistering() {
        let service = FakeLoginItem(state: .enabled)
        let outcome = run(service)
        #expect(outcome == .alreadyEnabled)
        #expect(outcome.marksHandled)
        #expect(service.registerCount == 0)
    }

    @Test func awaitingApprovalIsMarkedWithoutRegistering() {
        let service = FakeLoginItem(state: .requiresApproval)
        let outcome = run(service)
        #expect(outcome == .awaitingApproval)
        #expect(outcome.marksHandled)
        #expect(service.registerCount == 0)
    }

    @Test func aFailureIsNotMarked() {
        let service = FakeLoginItem(state: .disabled, stateAfterRegister: .disabled, registerThrows: true)
        let outcome = run(service)
        guard case .failed = outcome else {
            Issue.record("expected a failure, got \(outcome)")
            return
        }
        #expect(!outcome.marksHandled)
    }

    /// `register()` returned, but the item is still off: try again on a later launch.
    @Test func aRegistrationWithoutEffectIsAFailure() {
        let service = FakeLoginItem(state: .disabled, stateAfterRegister: .disabled)
        guard case .failed = run(service) else {
            Issue.record("expected a failure")
            return
        }
    }

    /// `SMAppService` throws for an item that is registered but not approved. That counts as registered, so a later
    /// launch can't re-register over the user's choice.
    @Test func aThrowingRegisterThatRegisteredCounts() {
        let pending = FakeLoginItem(state: .disabled, stateAfterRegister: .requiresApproval, registerThrows: true)
        #expect(run(pending) == .registered(.requiresApproval))
        let enabled = FakeLoginItem(state: .disabled, stateAfterRegister: .enabled, registerThrows: true)
        #expect(run(enabled) == .registered(.enabled))
        #expect(LaunchAtLogin.Outcome.registered(.requiresApproval).marksHandled)
    }

    @Test func aCopyOutsideTheApplicationsFoldersIsLeftAlone() {
        let service = FakeLoginItem(state: .disabled)
        for path in [
            "/Users/u/dev/whole/.build/xcode/Build/Products/Release/Whole.app",
            "/Applications/Utilities/Whole.app",
            "/Volumes/Whole/Whole.app",
            "/Users/other/Applications/Whole.app",
        ] {
            #expect(run(bundlePath: path, service) == .skippedNotInstalled, "\(path)")
        }
        #expect(service.registerCount == 0)
        #expect(!LaunchAtLogin.Outcome.skippedNotInstalled.marksHandled)
        #expect(!LaunchAtLogin.Outcome.skippedAlreadyHandled.marksHandled)
    }

    @Test func bothApplicationsFoldersCount() {
        #expect(LaunchAtLogin.isInApplicationsFolder("/Applications/Whole.app", home: "/Users/u"))
        #expect(LaunchAtLogin.isInApplicationsFolder("/Applications/Whole.app/", home: nil))
        #expect(LaunchAtLogin.isInApplicationsFolder("/Users/u/Applications/Whole.app", home: "/Users/u"))
        #expect(LaunchAtLogin.isInApplicationsFolder("/Users/u/Applications/Whole.app", home: "/Users/u/"))
        #expect(LaunchAtLogin.isInApplicationsFolder("/Users/u/Applications/Whole.app", home: "/Users/./u"))
        #expect(!LaunchAtLogin.isInApplicationsFolder("/Applications/../tmp/Whole.app", home: "/Users/u"))
        #expect(!LaunchAtLogin.isInApplicationsFolder("/Users/u/Applications/Whole.app", home: nil))
        #expect(!LaunchAtLogin.isInApplicationsFolder("", home: "/Users/u"))
        #expect(!LaunchAtLogin.isInApplicationsFolder("Whole.app", home: "/Users/u"))
        #expect(!LaunchAtLogin.isInApplicationsFolder("Applications/Whole.app", home: ""))
    }
}

/// `runOnce` keeps the "handled" flag. Each test uses its own throwaway defaults domain.
@Suite struct LaunchAtLoginRunOnceTests {
    private func withDefaults(_ body: (UserDefaults) -> Void) {
        let suite = "dev.whole.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        body(defaults)
    }

    private func launch(_ defaults: UserDefaults, _ service: FakeLoginItem) -> LaunchAtLogin.Outcome {
        LaunchAtLogin.runOnce(
            flavor: .release, bundlePath: "/Applications/Whole.app", home: "/Users/u", defaults: defaults,
            service: service)
    }

    @Test func registersOnceThenNeverAgain() {
        withDefaults { defaults in
            let service = FakeLoginItem(state: .disabled)
            #expect(launch(defaults, service) == .registered(.enabled))
            #expect(defaults.bool(forKey: LaunchAtLogin.handledDefaultsKey))
            // The user turns it off in System Settings; the next launch leaves it off.
            let turnedOff = FakeLoginItem(state: .disabled)
            #expect(launch(defaults, turnedOff) == .skippedAlreadyHandled)
            #expect(turnedOff.registerCount == 0)
        }
    }

    @Test func aFailureIsRetriedOnTheNextLaunch() {
        withDefaults { defaults in
            let failing = FakeLoginItem(state: .disabled, stateAfterRegister: .disabled, registerThrows: true)
            guard case .failed = launch(defaults, failing) else {
                Issue.record("expected a failure")
                return
            }
            #expect(!defaults.bool(forKey: LaunchAtLogin.handledDefaultsKey))
            let working = FakeLoginItem(state: .disabled)
            #expect(launch(defaults, working) == .registered(.enabled))
            #expect(working.registerCount == 1)
            #expect(defaults.bool(forKey: LaunchAtLogin.handledDefaultsKey))
        }
    }

    @Test func debugNeverTouchesTheFlag() {
        withDefaults { defaults in
            let outcome = LaunchAtLogin.runOnce(
                flavor: .debug, bundlePath: "/Applications/Whole.app", home: "/Users/u", defaults: defaults,
                service: FakeLoginItem(state: .disabled))
            #expect(outcome == .skippedDebug)
            #expect(defaults.object(forKey: LaunchAtLogin.handledDefaultsKey) == nil)
        }
    }
}

/// A login item whose `state` blocks until released: a stalled background task manager. Gives up after 5 s on its
/// own, so a regression fails the test instead of hanging it.
private final class StalledLoginItem: LoginItemService, @unchecked Sendable {
    let released = Mutex(false)
    let reads = Mutex(0)
    var state: LaunchAtLoginState {
        reads.withLock { $0 += 1 }
        let giveUp = ContinuousClock.now + .seconds(5)
        while !released.withLock({ $0 }), ContinuousClock.now < giveUp { usleep(1000) }
        return .enabled
    }
    func register() throws {}
}

/// Returns once everything queued on `queue` so far has run.
private func drain(_ queue: DispatchQueue) async {
    await withCheckedContinuation { continuation in queue.async { continuation.resume() } }
}

@Suite struct LaunchAtLoginStatusTests {
    private func stalledService(_ item: StalledLoginItem, _ queue: DispatchQueue) -> StatusService {
        StatusService(
            flavor: .release, cpu: CPUSampleBox(), stats: fakeStatsSampler(),
            probe: ProtectedRootsAccessProbe(roots: []), loginItem: item,
            loginItemQueue: queue, loginItemTimeout: .milliseconds(50))
    }

    @Test func aStalledReadReportsUnknownAndTheRestOfTheReply() async {
        let stalled = StalledLoginItem()
        let queue = DispatchQueue(label: "test.stalled")
        let started = ContinuousClock.now
        let snapshot = await stalledService(stalled, queue).snapshot()
        #expect(ContinuousClock.now - started < .seconds(2))
        // The late result arrives after the timeout and is dropped.
        stalled.released.withLock { $0 = true }
        await drain(queue)
        #expect(snapshot.app.launchAtLogin == .unknown)
        #expect(snapshot.permissions.fullDiskAccess == .unknown)
    }

    /// Two requests time out while the queue is busy (a stalled registration, say); once it frees up, neither of
    /// their reads runs. The queue is blocked before the requests, so this doesn't depend on scheduling.
    @Test func readsForTimedOutRequestsAreSkipped() async {
        let item = StalledLoginItem()
        let queue = DispatchQueue(label: "test.expired")
        let busy = StalledLoginItem()
        queue.async { _ = busy.state }
        let service = stalledService(item, queue)
        async let first = service.snapshot()
        async let second = service.snapshot()
        let results = await [first, second]
        busy.released.withLock { $0 = true }
        item.released.withLock { $0 = true }
        await drain(queue)
        #expect(results.map(\.app.launchAtLogin) == [.unknown, .unknown])
        #expect(item.reads.withLock { $0 } == 0)
    }

    /// The app queues registration on the same queue before the socket opens: a read waits behind it.
    @Test func aReadWaitsForARegistrationAheadOfIt() async {
        let queue = DispatchQueue(label: "test.order")
        let item = FakeLoginItem(state: .disabled)
        queue.async {
            usleep(20_000)
            try? item.register()
        }
        let service = StatusService(
            flavor: .release, cpu: CPUSampleBox(), stats: fakeStatsSampler(),
            probe: ProtectedRootsAccessProbe(roots: []), loginItem: item,
            loginItemQueue: queue, loginItemTimeout: .seconds(10))
        #expect(await service.snapshot().app.launchAtLogin == .enabled)
    }

    @Test func statusReportsTheLoginItemState() async {
        let service = StatusService(
            flavor: .release, cpu: CPUSampleBox(), stats: fakeStatsSampler(),
            probe: ProtectedRootsAccessProbe(roots: []), loginItem: FakeLoginItem(state: .requiresApproval))
        #expect(await service.snapshot().app.launchAtLogin == .requiresApproval)
    }

    @Test func theFieldIsAlwaysEncoded() throws {
        let app = StatusSnapshot.App(flavor: .release, version: "0.1.0", launchAtLogin: .enabled)
        let text = String(decoding: try WholeJSON.makeEncoder().encode(app), as: UTF8.self)
        #expect(text.contains(#""launchAtLogin":"enabled""#))
    }

    @Test func aMissingOrNewValueDecodesAsUnknown() throws {
        let decoder = WholeJSON.makeDecoder()
        let old = try decoder.decode(
            StatusSnapshot.App.self, from: Data(#"{"flavor":"release","version":"0.1.0"}"#.utf8))
        #expect(old.launchAtLogin == .unknown)
        let newer = try decoder.decode(
            StatusSnapshot.App.self,
            from: Data(#"{"flavor":"release","version":"0.1.0","launchAtLogin":"managedByProfile"}"#.utf8))
        #expect(newer.launchAtLogin == .unknown)
    }
}
