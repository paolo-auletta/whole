import AppKit
import OSLog
import Observation
import ServiceManagement
import WholeKit

/// Keep awake as the popover shows it: the app's one `KeepAwakeCoordinator` (shared with `whole awake`), its changes
/// copied here on the main actor, and the two choices the section remembers in the defaults: the length (`AwakeDuration`,
/// an hour at first) and whether to keep the Mac awake with the lid closed. Nothing here reads on its own: the
/// coordinator sends a change when Keep awake starts, stops, ends or the lid's state changes.
@Observable final class AwakeModel {
    private(set) var snapshot = KeepAwakeCoordinator.Snapshot() { didSet { onActivityChange() } }
    @ObservationIgnored var onActivityChange: () -> Void = {}
    /// The length a start uses, and the selected choice.
    private(set) var duration: AwakeDuration
    /// Whether a start keeps the Mac awake with the lid closed too.
    private(set) var lidClosed: Bool

    /// Whether this build ships a lid helper it can trust. Without one the lid choice is off and can't be turned on.
    let hasLidHelper: Bool

    @ObservationIgnored let coordinator: KeepAwakeCoordinator
    @ObservationIgnored private var listening: Task<Void, Never>?
    @ObservationIgnored private let defaults: UserDefaults
    /// A picture of one state (the onboarding's; Debug: the Gallery, `-WholeDebugAwake`): it never follows the coordinator, and its
    /// actions change only the picture.
    @ObservationIgnored private var pinned = false
    /// The user just asked for the lid here (its switch, or Start with it on): if it needs allowing, Settings opens.
    /// A start from the command line never does.
    @ObservationIgnored private var askedForLid = false
    /// Looks for the approval while the guide over Settings is open.
    @ObservationIgnored private var approvalPoll: Timer?
    /// The user allowed the helper while the guide was open.
    @ObservationIgnored var onLidAllowed: () -> Void = {}

    private static let presetsKey = "WholeAwakePresets"
    private(set) var presets = AwakePresets()

    func update(_ group: AwakePresets.Group, choices: [AwakePresets.Choice]) {
        let selected = AwakePresets.Choice.preset(duration)
        let index = presets[.start].firstIndex(of: selected)
        guard presets.replace(group, with: choices) else { return }
        // Keep the selected button through an edit. A reorder follows the value, not its old position.
        if group == .start, let index, !choices.contains(selected), case .preset(let replacement) = choices[index] {
            select(replacement)
        }
        guard !pinned else { return }
        defaults.set(presets.saved, forKey: Self.presetsKey)
    }

    private static let durationKey = "WholeAwakeDuration"
    private static let lidKey = "WholeAwakeLidClosed"

    init(coordinator: KeepAwakeCoordinator, hasLidHelper: Bool, defaults: UserDefaults = .standard) {
        self.coordinator = coordinator
        self.hasLidHelper = hasLidHelper
        self.defaults = defaults
        presets = AwakePresets(saved: defaults.dictionary(forKey: Self.presetsKey) as? [String: [String]] ?? [:])
        duration = defaults.string(forKey: Self.durationKey).flatMap(AwakeDuration.init(token:)) ?? .standard
        lidClosed = hasLidHelper && defaults.bool(forKey: Self.lidKey)
        listening = Task { [weak self] in
            for await snapshot in await coordinator.updates() {
                guard let self else { return }
                if snapshot != self.snapshot { self.snapshot = snapshot }
                self.guideIfAsked()
            }
        }
    }

    /// Shows `snapshot` and nothing else (`pinned`).
    init(pinned snapshot: KeepAwakeCoordinator.Snapshot, duration: AwakeDuration, lidClosed: Bool) {
        coordinator = KeepAwakeCoordinator(lidHolder: nil)
        hasLidHelper = true
        defaults = UserDefaults(suiteName: "WholeDebugAwake") ?? .standard
        self.snapshot = snapshot
        self.duration = duration
        self.lidClosed = lidClosed
        pinned = true
    }

    #if DEBUG
        /// The states the Gallery and `-WholeDebugAwake` show.
        static let debugStates = ["off", "timed", "forever", "lid", "approval", "lowbattery"]

        /// A pinned model in a named state: `off`, `timed` (2 h, 36 min in), `forever`, `lid` (5 h, the lid held),
        /// `approval` (the helper needs allowing) or `lowbattery`.
        static func debug(_ name: String) -> AwakeModel {
            let now = Date.now
            func session(_ duration: AwakeDuration, lid: Bool, elapsed: TimeInterval) -> KeepAwakeCoordinator.Session {
                let start = now - elapsed
                return .init(
                    startedAt: start, endsAt: duration.length.map { start + TimeInterval($0.components.seconds) },
                    duration: duration, lidClosed: lid)
            }
            let snapshot: KeepAwakeCoordinator.Snapshot
            var lid = false
            switch name {
            case "timed": snapshot = .init(session: session(.minutes(120), lid: false, elapsed: 36 * 60))
            case "forever": snapshot = .init(session: session(.indefinitely, lid: false, elapsed: 600))
            case "lid":
                lid = true
                snapshot = .init(session: session(.minutes(300), lid: true, elapsed: 3600), lid: .holding)
            case "approval":
                lid = true
                snapshot = .init(session: session(.indefinitely, lid: true, elapsed: 60), lid: .needsApproval)
            case "lowbattery":
                lid = true
                snapshot = .init(session: session(.minutes(60), lid: true, elapsed: 3000), lid: .lowBattery)
            default: snapshot = .init()
            }
            return AwakeModel(pinned: snapshot, duration: snapshot.session?.duration ?? .standard, lidClosed: lid)
        }
    #endif

    deinit { listening?.cancel() }

    var isOn: Bool { snapshot.isOn }
    /// The lid choice currently in effect: the running session's (so CLI-started runs stay in sync), or the remembered
    /// default while off.
    var activeLidClosed: Bool { snapshot.session?.lidClosed ?? lidClosed }

    /// Starts Keep awake with the chosen length and lid choice.
    func start() {
        guard !pinned else { return pin(on: true) }
        let (duration, lidClosed) = (duration, lidClosed)
        askedForLid = lidClosed
        UsageModel.shared.recorder.used(.keepAwake)
        Task { await coordinator.start(duration, lidClosed: lidClosed) }
    }

    func stop() {
        guard !pinned else { return pin(on: false) }
        Task { await coordinator.stop() }
    }

    /// Chooses a length for the next start.
    func select(_ duration: AwakeDuration) {
        guard duration != self.duration else { return }
        self.duration = duration
        if !pinned { defaults.set(duration.token, forKey: Self.durationKey) }
    }

    /// Adds minutes to the running timed session, leaving its assertions and lid hold alone.
    func extend(by minutes: Int) {
        guard !pinned else { return pinExtend(by: minutes) }
        Task { await coordinator.extend(by: minutes) }
    }

    /// Turns the lid choice on or off, for the running Keep awake too.
    func setLidClosed(_ lidClosed: Bool) {
        guard hasLidHelper || !lidClosed else { return }
        guard lidClosed != activeLidClosed || lidClosed != self.lidClosed else { return }
        self.lidClosed = lidClosed
        defaults.set(lidClosed, forKey: Self.lidKey)
        guard !pinned else { return }
        askedForLid = lidClosed && isOn
        Task { await coordinator.setLidClosed(lidClosed) }
    }

    /// Asks the lid helper again (the popover opening, or the app coming back from System Settings): after the user
    /// allowed it, the lid is held without another click.
    func retryLid() {
        guard !pinned else { return }
        Task { await coordinator.retryLid() }
    }

    /// System Settings on Login Items & Extensions, where the lid helper is allowed. While the guide is open it looks
    /// for the approval, then closes the guide and holds the lid.
    func openLoginItems() {
        approvalPoll?.invalidate()
        PermissionGuide.show(.lidHelper) { [weak self] in
            self?.approvalPoll?.invalidate()
            self?.approvalPoll = nil
        }
        let poll = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkApproval() }
        }
        poll.tolerance = 0.1
        RunLoop.main.add(poll, forMode: .common)
        approvalPoll = poll
    }

    /// Whether the lid can be held, asking the helper itself. Unless `asking`, a helper the user hasn't allowed yet is
    /// left alone: only registering it makes macOS ask.
    func lidAccess(asking: Bool) async -> LidAccess {
        // A picture grants it when asked, so the Gallery can show the page both ways.
        guard !pinned else { return asking ? .allowed : .needsApproval }
        guard hasLidHelper else { return .unavailable }
        if !asking, !(await LidHelper.isAllowed()) { return .needsApproval }
        return LidAccess(await coordinator.tryLid())
    }

    private func checkApproval() {
        Task { [weak self] in
            guard await LidHelper.isAllowed(), let self, self.approvalPoll != nil else { return }
            PermissionGuide.closeCurrent()
            self.retryLid()
            self.onLidAllowed()
        }
    }

    private func guideIfAsked() {
        guard askedForLid else { return }
        switch snapshot.lid {
        case .needsApproval:
            askedForLid = false
            openLoginItems()
        case .off, .starting: break
        default: askedForLid = false
        }
    }

    #if DEBUG
        private func pinExtend(by minutes: Int) {
            guard minutes > 0, var session = snapshot.session, let endsAt = session.endsAt else { return }
            let end = min(
                endsAt.addingTimeInterval(TimeInterval(minutes * 60)),
                Date.now.addingTimeInterval(TimeInterval(AwakeDuration.maximum * 60)))
            session.endsAt = end
            session.duration = .minutes(
                min(Int((end.timeIntervalSince(session.startedAt) / 60).rounded()), AwakeDuration.maximum))
            snapshot.session = session
        }

        private func pin(on: Bool) {
            guard on else {
                snapshot = .init()
                return
            }
            let now = Date.now
            snapshot = .init(
                session: .init(
                    startedAt: now, endsAt: duration.length.map { now + TimeInterval($0.components.seconds) },
                    duration: duration, lidClosed: lidClosed),
                lid: lidClosed ? .holding : .off)
        }
    #else
        private func pinExtend(by minutes: Int) {}
        private func pin(on: Bool) {}
    #endif
}

/// The lid helper as the coordinator sees it (`LidSleepHolding`): the launch daemon `whole-awake-helper`, registered
/// with `SMAppService.daemon` on the first hold, then reached over XPC. Registering, and the status reads, are blocking
/// XPC to the background task manager, so they run on `LaunchAtLogin.queue` (the app's one queue for `SMAppService`),
/// never on the main actor or the cooperative pool.
///
/// The hold lives as long as the XPC connection: the helper lets go when it closes (a release, a quit, a crash). If the
/// helper itself goes away while held (`interruptionHandler`), the hold is sent again on the same connection.
nonisolated final class LidHelper: LidSleepHolding, @unchecked Sendable {
    private static let log = Logger(subsystem: "dev.whole", category: "awake-helper")
    private static let retryDelay: Duration = .milliseconds(150)
    /// Bound on each XPC call so a wedged daemon never blocks `KeepAwakeCoordinator.lidCalls` indefinitely.
    private static let callTimeout: Duration = .seconds(5)

    /// Bound on macOS removing the helper's registration.
    private static let unregisterTimeout: TimeInterval = 5
    private static let registerAttempts = 5
    private static let registerPause: TimeInterval = 0.5
    /// The build of the helper last registered (`LidHelperTrust.pinnedBuild`).
    private static let buildKey = "WholeLidHelperBuild"

    private let label: String
    private let plistName: String
    private let helper = Bundle.main.bundleURL.appending(path: "Contents/MacOS/whole-awake-helper")
    private let lock = NSLock()
    private var connection: NSXPCConnection?
    private var holding = false
    /// Bumped on every `hold()` / `release()` so a stale post-interruption re-hold cannot race with a release.
    private var epoch = 0
    /// Whether this launch already registered the helper again after it didn't answer (`hold()`).
    private var reregistered = false
    private var onHoldLost: (@Sendable () -> Void)?

    /// Nil when this build has no helper, or no signature the app and the helper could check each other by (an unsigned
    /// or ad hoc build): macOS would ask the user to allow a helper that can never answer.
    init?(appBundleID: String) {
        label = LidHelperIdentity.label(appBundleID: appBundleID)
        plistName = LidHelperIdentity.plistName(appBundleID: appBundleID)
        let plist = Bundle.main.bundleURL.appending(path: "Contents/Library/LaunchDaemons").appending(path: plistName)
        guard FileManager.default.fileExists(atPath: plist.path), Self.helperRequirement(label: label) != nil else {
            return nil
        }
    }

    /// Whether the user allows the helper in Login Items now.
    static func isAllowed() async -> Bool {
        guard let id = Bundle.main.bundleIdentifier else { return false }
        let plistName = LidHelperIdentity.plistName(appBundleID: id)
        return await withCheckedContinuation { continuation in
            LaunchAtLogin.queue.async {
                continuation.resume(returning: SMAppService.daemon(plistName: plistName).status == .enabled)
            }
        }
    }

    func setOnHoldLost(_ handler: @escaping @Sendable () -> Void) {
        lock.withLock { onHoldLost = handler }
    }

    func hold() async -> LidHoldOutcome {
        switch await registered() {
        case .enabled: break
        case .requiresApproval: return .needsApproval
        default: return .unavailable
        }
        if await tryHold() { return .held }
        // Another build of Whole (one from source, signed by a team, then the download, or the other way round) can
        // leave a record that says enabled while launchd has no helper of this build's to answer. Registering again
        // loads this build's, once per launch.
        guard
            lock.withLock({ () -> Bool in
                defer { reregistered = true }
                return !reregistered
            })
        else { return .unavailable }
        Self.log.notice("Lid helper didn't answer; registering it again")
        switch await registered(again: true) {
        case .enabled: break
        // Refused: Whole is off in Login Items, where the user can turn it back on.
        case .requiresApproval, .notRegistered: return .needsApproval
        default: return .unavailable
        }
        return await tryHold() ? .held : .unavailable
    }

    /// Asks the registered helper to hold, with one reconnect. False if it never answers.
    private func tryHold() async -> Bool {
        guard var connection = connect() else { return false }
        var held = await acquire(connection)
        if !held {
            // Registration may return enabled just before launchd can answer. Drop a stale first connection and try
            // once more; any further failure is reported to the coordinator as unavailable.
            Self.log.notice("First lid hold failed; reconnecting for one retry")
            invalidate(connection)
            try? await Task.sleep(for: Self.retryDelay)
            guard let retried = connect() else { return false }
            connection = retried
            held = await acquire(connection)
        }
        if !held {
            invalidate(connection)
        }
        return held
    }

    func release() async {
        let connection = lock.withLock {
            holding = false
            epoch += 1
            return self.connection
        }
        guard let connection else { return }
        _ = await send(connection, hold: false)
        lock.withLock {
            if self.connection === connection, !holding {
                self.connection = nil
                connection.invalidate()
            }
        }
    }

    /// The daemon's state, registering it first when it isn't: the first registration asks the user to allow it in
    /// System Settings, so it's `requiresApproval` until they do. `again` registers even when it says it is.
    ///
    /// The public download's approval holds for one build of the helper (`LidHelperTrust.pinnedBuild`). macOS refuses
    /// another build once, then makes a new record for it that the user has to allow, and leaves the refused job in
    /// launchd, where it blocks the new one even once allowed. So a record from another build, or one still to be
    /// allowed, is removed first, and the job with it.
    private func registered(again: Bool = false) async -> SMAppService.Status {
        let (plistName, helper) = (plistName, helper)
        return await withCheckedContinuation { continuation in
            LaunchAtLogin.queue.async {
                let service = SMAppService.daemon(plistName: plistName)
                let before = service.status
                let build = LidHelperTrust.pinnedBuild(at: helper)
                let stale = LidHelperTrust.needsFreshRegistration(
                    registered: UserDefaults.standard.string(forKey: Self.buildKey), current: build)
                Self.log.info(
                    "Lid helper status before registration: \(Self.status(before), privacy: .public), another build's: \(stale)"
                )
                // macOS BTM reports `.notFound` (record not found, -95) for a LaunchDaemon that has never been
                // registered before, not `.notRegistered`. Register in both cases.
                let missing = before == .notRegistered || before == .notFound
                let refused = before == .requiresApproval && build != nil
                if again || missing || stale || refused {
                    if !missing, build != nil { Self.unregister(service) }
                    // Right after a removal macOS can refuse the registration and leave none: again, a moment later.
                    for attempt in 1...Self.registerAttempts {
                        Self.register(service)
                        let status = service.status
                        guard status == .notRegistered || status == .notFound, attempt < Self.registerAttempts else {
                            break
                        }
                        Thread.sleep(forTimeInterval: Self.registerPause)
                    }
                }
                // A first registration can throw EPERM while its status becomes requiresApproval: read it again.
                let after = service.status
                if after == .enabled || after == .requiresApproval {
                    UserDefaults.standard.set(build, forKey: Self.buildKey)
                }
                Self.log.info("Lid helper status after registration: \(Self.status(after), privacy: .public)")
                continuation.resume(returning: after)
            }
        }
    }

    private static func register(_ service: SMAppService) {
        do {
            try service.register()
        } catch {
            let nsError = error as NSError
            log.error(
                "Lid helper registration failed (\(nsError.domain, privacy: .public) \(nsError.code)): \(nsError.localizedDescription, privacy: .public)"
            )
        }
    }

    /// Removes the registration and its launchd job, waiting (on `LaunchAtLogin.queue`, bounded) until both are gone.
    private static func unregister(_ service: SMAppService) {
        let done = DispatchSemaphore(value: 0)
        service.unregister { error in
            if let error {
                log.error("Lid helper unregistration failed: \(error.localizedDescription, privacy: .public)")
            }
            done.signal()
        }
        if done.wait(timeout: .now() + unregisterTimeout) == .timedOut {
            log.error("Lid helper unregistration timed out")
        }
    }

    /// After an update: registers this build's helper if the user had allowed the last one's, before launchd tries to
    /// start it under the old approval.
    func refreshAfterUpdate() async {
        guard await Self.isAllowed() else { return }
        _ = await registered()
    }

    private static func status(_ status: SMAppService.Status) -> String {
        switch status {
        case .notRegistered: "notRegistered"
        case .enabled: "enabled"
        case .requiresApproval: "requiresApproval"
        case .notFound: "notFound"
        @unknown default: "unknown(\(status.rawValue))"
        }
    }

    private func invalidate(_ connection: NSXPCConnection) {
        lock.withLock {
            if self.connection === connection { self.connection = nil }
        }
        connection.invalidate()
    }

    private func connect() -> NSXPCConnection? {
        lock.withLock {
            if let connection { return connection }
            // Fail closed on unsigned builds (matching the helper's own code-signing check).
            guard let requirement = Self.helperRequirement(label: label) else {
                Self.log.error("Refusing to connect to lid helper without a code-signing requirement")
                return nil
            }
            let connection = NSXPCConnection(machServiceName: label, options: .privileged)
            connection.remoteObjectInterface = NSXPCInterface(with: LidHelperXPC.self)
            connection.setCodeSigningRequirement(requirement)
            connection.interruptionHandler = { [weak self, weak connection] in
                guard let connection else { return }
                self?.helperRestarted(connection)
            }
            connection.invalidationHandler = { [weak self, weak connection] in
                guard let self, let connection else { return }
                let lost = self.lock.withLock { () -> (@Sendable () -> Void)? in
                    guard self.connection === connection else { return nil }
                    self.connection = nil
                    self.epoch += 1
                    let wasHolding = self.holding
                    self.holding = false
                    return wasHolding ? self.onHoldLost : nil
                }
                lost?()
            }
            connection.resume()
            self.connection = connection
            return connection
        }
    }

    /// The helper went away while connected: it let go of the hold, so it's taken again. If re-holding fails, drops the
    /// connection and notifies the coordinator so the UI never claims the lid is still held.
    // NSXPCConnection supports concurrent messaging; the epoch and holding state stay behind the lock.
    private struct Rehold: @unchecked Sendable {
        let connection: NSXPCConnection
        let epoch: Int
    }

    private func helperRestarted(_ interrupted: NSXPCConnection) {
        let state: Rehold? = lock.withLock {
            guard connection === interrupted else { return nil }
            epoch += 1
            guard holding, let connection else { return nil }
            return Rehold(connection: connection, epoch: epoch)
        }
        guard let state else { return }
        Task {
            let held = await self.send(state.connection, hold: true)
            let lost: (@Sendable () -> Void)? = self.lock.withLock {
                // If `release()` or a fresh `hold()` ran while we were re-holding, leave its state alone.
                guard self.epoch == state.epoch, self.holding else { return nil }
                guard !held else { return nil }
                self.holding = false
                if self.connection === state.connection { self.connection = nil }
                return self.onHoldLost
            }
            if !held { state.connection.invalidate() }
            lost?()
        }
    }

    /// Accept a reply only if this connection survived without interruption while the call was in flight.
    private func acquire(_ connection: NSXPCConnection) async -> Bool {
        let requestEpoch = lock.withLock { epoch }
        let held = await send(connection, hold: true)
        return lock.withLock {
            guard self.connection === connection, epoch == requestEpoch else { return false }
            holding = held
            epoch += 1
            return held
        }
    }

    private func send(_ connection: NSXPCConnection, hold: Bool) async -> Bool {
        let timedOut = await withCheckedContinuation { (continuation: CheckedContinuation<(Bool, Bool), Never>) in
            let once = Once(continuation)
            let timeout = Task {
                try? await Task.sleep(for: Self.callTimeout, clock: .continuous)
                guard !Task.isCancelled, once.resume((false, true)) else { return }
                Self.log.error("Lid helper XPC timed out (hold: \(hold)); invalidating connection")
            }
            let finish: @Sendable (Bool) -> Void = { ok in
                timeout.cancel()
                _ = once.resume((ok, false))
            }
            let proxy = connection.remoteObjectProxyWithErrorHandler { error in
                let nsError = error as NSError
                Self.log.error(
                    "Lid helper XPC failed (hold: \(hold)): \(nsError.domain, privacy: .public) \(nsError.code): \(nsError.localizedDescription, privacy: .public)"
                )
                finish(false)
            }
            guard let helper = proxy as? LidHelperXPC else {
                Self.log.error("Lid helper XPC returned an unexpected proxy")
                return finish(false)
            }
            if hold {
                helper.hold { finish($0) }
            } else {
                helper.release { finish(true) }
            }
        }
        if timedOut.1 { invalidate(connection) }
        return timedOut.0
    }

    /// The helper this app trusts: its identifier, signed like the app (`LidHelperTrust`). Nil for an unsigned build.
    private static func helperRequirement(label: String) -> String? {
        LidHelperTrust.requirement(identifier: label)
    }

    /// Resumes a continuation once: XPC may call both the reply and the error handler.
    private final class Once<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Value, Never>?

        init(_ continuation: CheckedContinuation<Value, Never>) { self.continuation = continuation }

        @discardableResult
        func resume(_ value: Value) -> Bool {
            let continuation = lock.withLock {
                defer { self.continuation = nil }
                return self.continuation
            }
            continuation?.resume(returning: value)
            return continuation != nil
        }
    }
}

extension KeepAwakeCoordinator.Session {
    /// `Until 15:45` (with its day once it's not today), or `Since 14:10` with no timer.
    var span: String {
        guard let endsAt else { return "Since \(startedAt.formatted(date: .omitted, time: .shortened))" }
        let time = endsAt.formatted(date: .omitted, time: .shortened)
        return Calendar.current.isDateInToday(endsAt)
            ? "Until \(time)" : "Until \(endsAt.formatted(.dateTime.weekday(.abbreviated))) \(time)"
    }
}
