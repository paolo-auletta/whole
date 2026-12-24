import Foundation

/// Asks the open apps whose caches the user picked to quit, before Quick Clean runs. Each goes through `AppQuitter`: one
/// normal quit of that one instance, which the app may answer with its own dialog or decline. Never forced or repeated.
public struct CleanAppQuits: Sendable {
    /// Long enough to answer an app's save dialog. The user can stop waiting sooner.
    public static let defaultWait: Duration = .seconds(60)
    /// For helpers to follow their app: they can still write its caches.
    static let helpersWait: Duration = .seconds(5)
    static let poll: Duration = .milliseconds(250)

    private let sampler: ConsumerSampler
    private let quitter: AppQuitter
    private let wait: Duration
    private let helperPolls: Int

    public init(sampler: ConsumerSampler, quitter: AppQuitter, wait: Duration = defaultWait) {
        self.sampler = sampler
        self.quitter = quitter
        self.wait = wait
        helperPolls = Int(Self.helpersWait / Self.poll)
    }

    /// What `discover` found of the picked open apps.
    public struct Discovery: Sendable, Equatable {
        /// The ones Whole may ask, by name.
        public var targets: [QuitTarget]
        /// Bundle ID and name of each one not seen to have quit that Whole can't ask: several copies open (a quit
        /// couldn't say which it means), not one Whole quits, or not readable. Their caches stay, even if they quit
        /// before the fresh plan.
        public var unasked: [String: String]

        public init(targets: [QuitTarget] = [], unasked: [String: String] = [:]) {
            self.targets = targets
            self.unasked = unasked
        }

        /// The apps whose caches stay: those of `targets` that `quit` returned as staying, then every unasked one.
        public func kept(_ stayed: [QuitTarget]) -> [CleanReviewController.SkippedApp] {
            stayed.map { (bundleID: $0.bundleID, name: $0.name) }
                + unasked.sorted { $0.key < $1.key }.map { (bundleID: $0.key, name: $0.value) }
        }
    }

    /// Looks at the running apps with these bundle IDs, each with the name to show for it. An app counts as gone only
    /// when the list of running apps was read without it, or the kernel says its process is gone; any other app Whole
    /// can't ask is `unasked`.
    public func discover(_ names: [String: String]) async -> Discovery {
        guard !names.isEmpty else { return Discovery() }
        guard let apps = await sampler.apps() else { return Discovery(unasked: names) }
        var found = Discovery()
        for app in apps {
            guard let bundleID = app.bundleID, let name = names[bundleID] else { continue }
            guard QuitRules.copies(of: app, among: apps) == 1 else {
                found.unasked[bundleID] = name
                continue
            }
            switch await sampler.identity(of: app.pid) {
            case .gone: continue
            case .unreadable: found.unasked[bundleID] = name
            case .found(let process):
                guard
                    let target = QuitRules.target(
                        app: app, process: process, uid: sampler.table.uid, ownPID: sampler.table.ownPID,
                        ownBundleID: sampler.table.ownBundleID)
                else {
                    found.unasked[bundleID] = name
                    continue
                }
                found.targets.append(target)
            }
        }
        found.targets.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return found
    }

    /// Asks them all at once and returns the ones that stayed open. `gone` confirms each app seen to quit, its helpers
    /// included; one counts as gone only if the wait wasn't cancelled before `gone` returned true, so a caller that
    /// checks for cancellation as it shows the app leaving decides with its own Skip. Cancelling stops the wait, not a
    /// quit that was already asked for: an app not yet confirmed counts as one that stayed, even if it quits later.
    public func quit(
        _ targets: [QuitTarget], gone: @escaping @Sendable (QuitTarget) async -> Bool
    ) async -> [QuitTarget] {
        await withTaskGroup(of: (QuitTarget, Bool).self) { group in
            for target in targets {
                group.addTask {
                    switch await quitter.quit(target, source: "Quick Clean", wait: wait) {
                    case .terminated:
                        await waitForHelpers(of: target)
                        return (target, !Task.isCancelled)
                    // Nothing was sent. It counts as gone only once a look says it is: a target that's still
                    // there, or can't be read, may yet quit before the fresh plan without having been asked. If it's
                    // open again, the plan made next blocks its caches.
                    case .targetChanged:
                        guard await quitter.isGone(target) else { return (target, false) }
                        await waitForHelpers(of: target)
                        return (target, !Task.isCancelled)
                    default: return (target, false)
                    }
                }
            }
            var departed: [QuitTarget] = []
            for await (target, left) in group where left {
                // Skip is binding: nothing counts as gone after it, even an app that finishes quitting now.
                if !Task.isCancelled, await gone(target) { departed.append(target) }
            }
            return targets.filter { !departed.contains($0) }
        }
    }

    private func waitForHelpers(of target: QuitTarget) async {
        for _ in 0..<helperPolls {
            guard !Task.isCancelled, let snapshot = await sampler.snapshot(gpu: false),
                snapshot.processes.values.contains(where: {
                    $0.path.map { Paths.contains(target.bundlePath, $0) } == true
                })
            else { return }
            await sampler.waitOutWindow(Self.poll)
        }
    }
}
