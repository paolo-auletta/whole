import AppKit
import WholeKit
import os

/// Entry point of the menu bar app. `LSUIElement` keeps it out of the Dock.
///
/// Owns the one shared sampling clock: a `DispatchSourceTimer` whose schedule comes from `SamplingPolicy`, fed by
/// popovers, their trends and `SystemEvents`: every 3 s, every second while a trend is open. Each tick reads only the
/// metrics due (`MonitorState.beginTick`): the open trend's every tick, the others every 3 s. When the CPU is due it
/// reads its load here and stores it in `cpuSamples`, where `whole status` reads it, then hands the Monitor's blocking
/// reads (temperatures, GPU, memory and the network's throughput, as due; the disk while the popover is open, per-core
/// load while the CPU trend is, the apps using the network while a Network chart's drawer is) to `MonitorSampler` on
/// `monitorQueue` and applies the result back on the main thread. There is no second timer. The speed test runs only
/// when asked (`SpeedTestCoordinator`), never on the clock.
@main
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model: MonitorModel
    private let monitor = MonitorSampler()
    /// Serial, so Monitor reads never overlap and their results arrive in order.
    private let monitorQueue = DispatchQueue(label: "dev.whole.monitor", qos: .utility)
    private var statusItem: StatusItemController?
    /// The quit under way is System Settings', for a permission: open again after it.
    private var reopensAfterQuit = false
    private var updateDestination: URL?
    /// The onboarding's Reopen Whole was clicked.
    private var reopening = false
    private var cpu = CPULoadSensor()
    /// Read from the system in `applicationDidFinishLaunching`, after `SystemEvents` subscribes.
    private var policy = SamplingPolicy()
    private var systemEvents: SystemEvents?
    private let timer = DispatchSource.makeTimerSource(queue: .main)
    private let flavor: Flavor?
    /// The single-instance lock and the CLI socket. Nil if IPC couldn't start; the menu bar runs without it.
    private let host: IPCHost?
    private let cpuSamples = CPUSampleBox()
    /// The one Full Disk Access probe: `whole status` and the windows share it, and concurrent checks share one read.
    private let accessProbe: ProtectedRootsAccessProbe
    private let access: FullDiskAccessController
    /// The disk analyzer's scan and result, the app's: shared by the window and the popover's drawer, and kept while
    /// either closes (`DiskAnalyzerModel`).
    private let disk: DiskAnalyzerModel
    /// The one speed test, shared by the popover's Network section and `whole net speedtest`.
    private let speedTest: SpeedTestCoordinator
    private let network: NetworkModel
    /// Quick capture (copy text from the screen): its shortcut, set in Settings, is registered once the app has
    /// launched; everything else is built for a capture and released after it.
    private let capture: QuickCapture
    /// The one Keep awake, shared by the popover's Awake section and `whole awake`.
    private let keepAwake: KeepAwakeCoordinator
    private let awake: AwakeModel
    /// One plan service for IPC, cleanup runs and both Disk summaries.
    private let cleanPlans: CleanPlanService?
    /// The one that runs those plans. Always dry while its gates are off (#43, #118).
    private let cleanEngine: CleanEngine?
    private let clean: CleanSummaryModel
    /// The windows, built on open and released on close, and the Dock icon that comes and goes with them.
    private let mainWindow: MainWindowController
    private let onboarding: OnboardingWindowController
    private var dockIcon: DockIconController?
    /// What's showing the popover's detail: the popover, and the onboarding's preview of it. The detail reads start
    /// with the first and stop with the last.
    private var detailViewers = 0

    private static let log = Logger(subsystem: "dev.whole", category: "app")

    init(flavor: Flavor?, host: IPCHost?) {
        self.flavor = flavor
        self.host = host
        let probe =
            userHomeDirectory().map(ProtectedRootsAccessProbe.init(home:)) ?? ProtectedRootsAccessProbe(roots: [])
        accessProbe = probe
        let model = MonitorModel()
        self.model = model
        let access = FullDiskAccessController(probe: probe)
        self.access = access
        let diskStore: DiskScanStore? =
            flavor.flatMap { flavor in
                IPCPaths.userSupportDirectory().map {
                    DiskScanStore(paths: IPCPaths(supportDirectory: $0, flavor: flavor))
                }
            }
        let disk = DiskAnalyzerModel(store: diskStore)
        disk.hasFullAccess = { [probe] in await probe.check().fullDiskAccess == .granted }
        self.disk = disk
        let speedTest = SpeedTestCoordinator(store: .defaults(.standard))
        self.speedTest = speedTest
        network = NetworkModel(coordinator: speedTest)
        let lidHelper = Bundle.main.bundleIdentifier.flatMap { LidHelper(appBundleID: $0) }
        let keepAwake = KeepAwakeCoordinator(lidHolder: lidHelper)
        lidHelper?.setOnHoldLost { [weak keepAwake] in Task { await keepAwake?.lidHoldLost() } }
        if let lidHelper { Task { await lidHelper.refreshAfterUpdate() } }
        self.keepAwake = keepAwake
        #if DEBUG
            awake = Self.debugAwake() ?? AwakeModel(coordinator: keepAwake, hasLidHelper: lidHelper != nil)
        #else
            awake = AwakeModel(coordinator: keepAwake, hasLidHelper: lidHelper != nil)
        #endif
        let cleanPlans: CleanPlanService? = flavor.map { flavor in
            CleanPlanService(
                flavor: flavor, resources: Bundle.main.resourceURL, summaries: .defaults(.standard),
                apps: { .init(RunningApps.list()) },
                access: { [probe] in await probe.check().fullDiskAccess })
        }
        self.cleanPlans = cleanPlans
        let cleanEngine = flavor.map(CleanEngine.init(flavor:))
        self.cleanEngine = cleanEngine
        let quits = CleanAppQuits(sampler: RunningApps.sampler, quitter: RunningApps.quitter)
        #if DEBUG
            clean =
                Self.debugClean(service: cleanPlans, engine: cleanEngine)
                ?? CleanSummaryModel(service: cleanPlans, engine: cleanEngine, quits: quits)
        #else
            clean = CleanSummaryModel(service: cleanPlans, engine: cleanEngine, quits: quits)
        #endif
        disk.quickClean = clean
        clean.onDeleted = { [weak disk] in disk?.cleanRunEnded($0) }
        clean.onClean = { [weak disk] in
            disk?.loadVolume(refresh: true)
            UsageModel.shared.recorder.used(.quickClean)
        }
        let capture = QuickCapture()
        self.capture = capture
        mainWindow = MainWindowController(
            access: access, disk: disk, clean: clean, capture: capture, network: network, awake: awake, monitor: model)
        #if DEBUG
            // `-WholeDebugOnboardingStep` opens the onboarding at launch with a throwaway record.
            let defaults = Self.debugOnboardingStep == nil ? UserDefaults.standard : Self.scratchDefaults()
        #else
            let defaults = UserDefaults.standard
        #endif
        onboarding = OnboardingWindowController(
            access: access, capture: capture, awake: awake, record: OnboardingRecord(defaults: defaults))
    }

    /// Takes the single-instance lock before any UI exists: a second copy exits here, before it can add a status item.
    static func main() {
        #if DEBUG
            // The gallery runs on its own, without the lock, the socket or the status item, so it opens while a dev
            // copy of the app is running.
            if Gallery.isRequested { return Gallery.run() }
        #endif
        var flavor = Flavor(appBundleIdentifier: Bundle.main.bundleIdentifier)
        // A hidden run opens next to a running copy: no lock, socket, stores, cleaning or shortcut of its own.
        if StatusItemController.hidden { flavor = nil }
        var host: IPCHost?
        if let flavor, let support = IPCPaths.userSupportDirectory() {
            switch IPCHost.acquire(paths: IPCPaths(supportDirectory: support, flavor: flavor)) {
            case .acquired(let acquired):
                host = acquired
            case .heldByAnotherInstance:
                log.notice(
                    "Single-instance lock is held by another instance of \(flavor.displayName, privacy: .public); pid \(getpid()) exits"
                )
                exit(0)
            case .failed(let failure):
                log.error("Running without the CLI socket: \(failure.description, privacy: .public)")
            }
        } else {
            log.error(
                "Running without the CLI socket: unrecognized bundle ID \(Bundle.main.bundleIdentifier ?? "nil", privacy: .public) or no home directory"
            )
        }

        let app = NSApplication.shared
        let delegate = AppDelegate(flavor: flavor, host: host)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    /// An app a Safe rule guards opened or quit: the caches' measurement no longer says which of them are open.
    @objc private func watchedApplicationChanged(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
            let id = app.bundleIdentifier, cleanPlans?.watchesApplication(id) == true
        else { return }
        clean.applicationOpenedOrQuit()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(
                self, selector: #selector(watchedApplicationChanged(_:)), name: name, object: nil)
        }
        // Light, dark or the system's, as chosen in Settings, before anything shows.
        WholeAppearance.shared.apply()
        // Subscribe, then read the current state, both before the clock or the socket starts: a change in between
        // arrives as an event, so none is missed.
        systemEvents = SystemEvents { [weak self] in self?.handle($0) }
        policy = SystemEvents.currentPolicy()
        cpuSamples.update(from: policy)
        if policy.schedule == .paused { model.state.paused() }

        let statusItem = StatusItemController(
            model: model, disk: disk, network: network, awake: awake, clean: clean)
        statusItem.onOpen = { [weak self] in self?.popoverOpened() }
        statusItem.onClose = { [weak self] in self?.popoverClosed() }
        statusItem.onTrend = { [weak self] metric in self?.trendChanged(to: metric) }
        statusItem.onApps = { [weak self] open in self?.appsChanged(open) }
        statusItem.capture = capture
        statusItem.onCapture = { [weak self] in self?.capture.start(fromMenu: true) }
        statusItem.onOpenWindow = { [weak self] section in self?.mainWindow.show(section) }
        NSApp.mainMenu = MainMenu.make()
        let dockIcon = DockIconController()
        mainWindow.onShow = {
            dockIcon.update()
            UsageModel.shared.recorder.opened()
            UpdateNotice.shared.checkIfDue()
        }
        UpdateNotice.shared.showWindow = { [weak self] in
            self?.statusItem?.closePanel()
            self?.mainWindow.show()
        }
        UpdateNotice.shared.restart = { [weak self] destination in
            self?.updateDestination = destination
            self?.quitToReopen()
        }
        // Until the onboarding is done it's the only thing Whole shows: the menu bar icon appears as it closes, and its
        // last Continue opens the panel under it.
        onboarding.onShow = { [weak statusItem] in
            statusItem?.isShown = false
            dockIcon.update()
        }
        onboarding.onClose = { [weak statusItem] in statusItem?.isShown = true }
        onboarding.onFinish = { [weak statusItem] in statusItem?.open() }
        onboarding.onReopen = { [weak self] in self?.quitToReopen() }
        awake.onLidAllowed = { [weak self] in self?.onboarding.lidAllowed() }
        self.dockIcon = dockIcon
        mainWindow.onDiskVisibility = { [weak statusItem] visible in statusItem?.diskVisible = visible }
        self.statusItem = statusItem
        openOnboardingIfDue()
        if !onboarding.isOpen { statusItem.isShown = true }
        // Queued before the socket opens, on the queue status reads use, so the first `whole status` waits for it
        // (up to its 1 s read timeout).
        registerLaunchAtLoginOnce()
        if !StatusItemController.hidden { capture.activate() }
        // While the gates are off it only looks after the stored receipts. A live run that gets in first restores
        // what's in staging itself.
        if let cleanEngine { Task { await cleanEngine.startLaunchRecovery() } }
        if let cleanPlans { Task(priority: .utility) { await cleanPlans.pruneSessions() } }
        startIPC()

        _ = cpu.sample()  // Prime, so the first tick has a previous reading.
        timer.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.tick() } }
        schedule()
        timer.resume()
        if !(policy.pauseReasons + policy.slowReasons).isEmpty { logSchedule() }
        #if DEBUG
            // `-WholeDebugDiskScan`: a scan made by hand (or a real one, `live`) for the drawer and the window.
            if let mode = DiskDebugScan.mode {
                DiskDebugScan.start(in: disk, mode: mode)
            } else {
                disk.loadSaved()
            }
            if UserDefaults.standard.bool(forKey: "WholeDebugShowDisk") { mainWindow.show(.disk) }
            statusItem.openForDebugging()
            debugCapture()
        #else
            disk.loadSaved()
        #endif
    }

    /// Whole ▸ Settings… (⌘,) when the main window isn't the one in front (the onboarding is): the window opens on its
    /// Settings page. With the main window in front, its controller takes the item first.
    @objc func showSettings(_ sender: Any?) {
        mainWindow.show(.settings)
    }

    /// Whole opened again while it runs, from Spotlight, a launcher, Finder, `open` or its Dock icon: the window comes
    /// forward, as the menu bar icon alone would look as if nothing happened. The onboarding first until it's completed.
    /// Login and the `whole` command don't come through here (`WorkspaceLauncher` leaves a running app alone).
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        statusItem?.closePanel()
        if !onboarding.showIfDue() { mainWindow.show() }
        return false
    }

    private func quitToReopen() {
        reopening = true
        // AppKit ignores a quit while a sheet is open, and the update's own sheet still is.
        for window in NSApp.windows { window.attachedSheet?.preventsApplicationTerminationWhenModal = false }
        // From the run loop, never inside a block of the main queue: the quit waits for work that needs that queue.
        NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
    }

    /// A quit waits for a running speed test to stop: its process gone, reaped and its report's folder removed
    /// (`SpeedTestCoordinator.shutdown(timeout:)`, bounded by `defaultShutdownTimeout` so a process stuck past SIGKILL
    /// never hangs ⌘Q or logout). With no test it answers at once. A cleanup finishes its current item and its summary,
    /// without a limit, since an item is never left halfway (`CleanEngine.quit()`). Then its result reaches the disk
    /// scan, which is saved once it's reconciled with what the run deleted, bounded by `DiskSaveHold.defaultShutdownTimeout`
    /// (`applicationWillTerminate` waits for that save).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Read now: the event and the frontmost app are gone once the cleanup below is done.
        reopensAfterQuit = reopening || Self.quitIsForPermission()
        let speedTest = speedTest
        let keepAwake = keepAwake
        let cleanEngine = cleanEngine
        let disk = disk
        Task {
            // Asked first, so no other item starts while the rest lets go.
            async let cleaned: Void? = cleanEngine?.quit()
            // Keep awake lets go at once: its assertions, and the lid helper's hold, bounded so a wedged helper never
            // hangs ⌘Q or logout (the kernel releases assertions and closes the XPC connection on process exit anyway).
            await keepAwake.shutdown(timeout: KeepAwakeCoordinator.defaultShutdownTimeout)
            await speedTest.shutdown(timeout: SpeedTestCoordinator.defaultShutdownTimeout)
            _ = await cleaned
            await disk.settle(timeout: DiskSaveHold.defaultShutdownTimeout)
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        capture.shutdown()
        disk.flushPendingSaves()
        systemEvents?.stop()
        host?.stop()
        if reopensAfterQuit { Self.reopenOnceQuit(at: updateDestination ?? AppIdentity.bundleURL) }
    }

    /// Settings' "Quit & Reopen" after a grant doesn't bring a menu bar app back, so Whole does it (`PermissionReopen`).
    private static func quitIsForPermission() -> Bool {
        let event = NSAppleEventManager.shared().currentAppleEvent
        let quit = event.flatMap { $0.eventID == AEEventID(kAEQuitApplication) ? $0 : nil }
        let sender = quit?.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))
            .flatMap { executablePath(of: $0.int32Value) }
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let reopens = PermissionReopen.reopens(
            quitSender: sender, fromOutside: quit != nil,
            sessionEnding: quit?.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason)) != nil,
            askedInSettings: PermissionGuide.askedForReopening && front == SettingsWindows.bundleIdentifier)
        if quit != nil {
            Logger(subsystem: "dev.whole", category: "quit").notice(
                "Asked to quit by \(sender ?? "unknown", privacy: .public); reopens: \(reopens)")
        }
        return reopens
    }

    private static func executablePath(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard pid > 0, proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    }

    /// Leaves a shell that waits for this process to end (30 s at most), then opens the app through LaunchServices. If
    /// Settings has reopened it already, that only brings its window forward.
    private static func reopenOnceQuit(at destination: URL) {
        let waiter = Process()
        waiter.executableURL = URL(filePath: "/bin/sh")
        waiter.arguments = [
            "-c",
            "n=0; while /bin/kill -0 \"$1\" 2>/dev/null; do n=$((n+1)); [ $n -gt 300 ] && exit; /bin/sleep 0.1; done; "
                + "exec /usr/bin/open \"$2\"",
            "sh", String(getpid()), destination.path,
        ]
        try? waiter.run()
    }

    /// Serves status (including quick capture), system, network, Awake, disk and clean requests. A failure is
    /// logged by `IPCHost`; the lock stays held, so a second copy still exits.
    private func startIPC() {
        guard let host, let flavor else { return }
        let home = userHomeDirectory()
        let stats = SystemStatsSampler(calls: .live())
        let status = StatusService(
            flavor: flavor, cpu: cpuSamples, stats: stats, probe: accessProbe, loginItem: MainAppLoginItem(),
            quickCapture: capture.status, menuBarActivity: MenuBarSettingsModel.shared.status,
            availableUpdate: {
                guard let version = UserDefaults.standard.string(forKey: "LatestRelease"), ReleaseCheck.newer(version)
                else { return nil }
                return version
            })
        let quit = QuitService(sampler: RunningApps.sampler, quitter: RunningApps.quitter, plans: QuitPlans())
        var routes: [(method: String, handler: any IPCHandler)] = [
            (StatusService.method, status), (SystemStatsService.method, SystemStatsService(sampler: stats)),
            (ConsumersService.method, ConsumersService(sampler: RunningApps.sampler)),
            (QuitService.planMethod, quit), (QuitService.applyMethod, quit),
        ]
        let netSampler = NetworkStatsSampler()
        let net = NetworkService(sampler: netSampler, speedTest: speedTest)
        routes += [(NetworkService.statusMethod, net), (NetworkService.speedTestMethod, net)]
        let awake = AwakeService(coordinator: keepAwake)
        routes += [
            (AwakeService.statusMethod, awake), (AwakeService.startMethod, awake), (AwakeService.stopMethod, awake),
        ]
        let diagnose = NetworkDiagnoseService(
            diagnoser: NetworkDiagnoser(), sampler: netSampler, speedTest: speedTest)
        routes.append((NetworkDiagnoseService.method, diagnose))
        // Without the home folder there are no protected roots to keep out of replies, so no disk analysis.
        if let home {
            let refresh = DiskRescanService { [weak disk] in disk?.requestRescan() ?? .unavailable }
            routes.append((DiskRescanService.method, refresh))
            let analyzer = DiskAnalyzeService(home: home, flavor: flavor)
            routes.append((DiskAnalyzeService.method, analyzer))
            routes.append((DiskAnalyzeService.reuseMethod, analyzer))
            routes.append(
                (
                    DiskStatusService.method,
                    DiskStatusService(state: disk.status, store: disk.storeForStatus, home: home)
                ))
        }
        routes.append((CleanLogService.method, CleanLogService(flavor: flavor)))
        let receipts = CleanReceiptService(flavor: flavor)
        routes += CleanReceiptService.methods.map { ($0, receipts) }
        routes.append((CleanRulesService.method, CleanRulesService(resources: Bundle.main.resourceURL)))
        if let cleanPlans {
            routes += CleanPlanService.methods.map { ($0, cleanPlans) }
            let sessions = CleanSessionService(plans: cleanPlans)
            routes += CleanSessionService.methods.map { ($0, sessions) }
            // Release enforces the shipped gates in the engine. A live Debug override stays UI-only.
            if let cleanEngine, flavor == .release || !cleanEngine.allowsSafeDeletion {
                let runs = CleanRunService(plans: cleanPlans, engine: cleanEngine)
                routes += CleanRunService.methods.map { ($0, runs) }
            }
        }
        let usage = UsageModel.shared.recorder
        let router = IPCRouter(routes, onRequest: { usage.ran($0) })
        try? host.start(handler: router, configuration: IPCServerConfiguration(flavor: flavor))
    }

    /// Launch at login is on by default for the pilot, set once on the installed Release app's first run. Runs on
    /// `LaunchAtLogin.queue`, not the main thread: `SMAppService` calls are blocking XPC.
    private func registerLaunchAtLoginOnce() {
        guard let flavor else { return }
        let bundlePath = Bundle.main.bundlePath
        let home = userHomeDirectory()
        let log = Self.log
        LaunchAtLogin.queue.async {
            let outcome = LaunchAtLogin.runOnce(
                flavor: flavor, bundlePath: bundlePath, home: home, defaults: .standard, service: MainAppLoginItem())
            if case .failed(let reason) = outcome {
                log.error("Launch at login: couldn't register: \(reason, privacy: .public)")
            } else {
                log.notice("Launch at login: \(String(describing: outcome), privacy: .public)")
            }
        }
    }

    private func tick() {
        // A firing already queued when the clock paused still runs once; it doesn't count.
        guard let cadence = policy.cadence else { return }
        // The consumers drawer, while it's open, reads on the clock's ticks: no timer of its own.
        disk.tick(
            allowAutomatic: !policy.lowPowerMode
                && policy.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue)
        statusItem?.tick()
        UsageModel.shared.tick()
        model.consumers?.tick()
        if let ticket = model.state.beginTick(cadence: cadence, readCPU: sampleCPU) {
            readMonitor(ticket)
        }
    }

    /// Reads the aggregate CPU load, for a tick the CPU is due on, and keeps it for `whole status`.
    private func sampleCPU() -> Double? {
        let load = cpu.sample()
        if let load { cpuSamples.record(CPUSample(sampledAt: Date(), load: load)) }
        return load
    }

    /// Runs one Monitor read on `monitorQueue`, then applies it here. `MonitorState` lets one read run at a time and builds its request
    /// when it starts, from the current popover state, so reads never pile up behind a slow one.
    private func readMonitor(_ ticket: MonitorTicket) {
        let request = ticket.request
        let monitor = monitor
        monitorQueue.async { [weak self] in
            let readings = monitor.sample(request)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let usage = readings.disk { self.disk.receiveVolume(usage) }
                    if let next = self.model.state.finish(ticket, readings: readings) { self.readMonitor(next) }
                }
            }
        }
    }

    /// A fresh install opens the onboarding (Whole is a menu bar app, so nothing else would say it started), and so
    /// does each launch until it's completed, on the page it reached: System Settings' "Quit & Reopen" after a grant.
    private func openOnboardingIfDue() {
        #if DEBUG
            if let step = Self.debugOnboardingStep {
                onboarding.show(at: step)
                // `-WholeDebugOnboardingAdvance 2`: Continue after 2 s, to see the last one open the panel.
                let after = UserDefaults.standard.double(forKey: "WholeDebugOnboardingAdvance")
                if after > 0 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + after) { [weak self] in
                        self?.onboarding.pressPrimaryForDebugging()
                    }
                }
                return
            }
        #endif
        // A launch the CLI started in the background never opens it over the user's work: it's left for the next
        // launch, or for when the user opens Whole (`applicationShouldHandleReopen`).
        guard !StatusItemController.hidden, !UserDefaults.standard.bool(forKey: OnboardingRecord.backgroundLaunchKey)
        else { return }
        onboarding.showIfDue()
    }

    #if DEBUG
        /// `-WholeDebugCapture YES` starts a capture a moment after launch; `-WholeDebugCaptureToast "text"` shows the
        /// toast as after a capture of that text (`\n` for a new line, `-WholeDebugCaptureToastMarkdown YES` for Markdown;
        /// `notext`, `permission`, `failed`), with `-WholeDebugCaptureToastHint YES` as if started from the popover.
        private func debugCapture() {
            let defaults = UserDefaults.standard
            if defaults.bool(forKey: "WholeDebugCapture") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.capture.start() }
            }
            if let text = defaults.string(forKey: "WholeDebugCaptureToast") {
                let markdown = defaults.bool(forKey: "WholeDebugCaptureToastMarkdown")
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                    self?.capture.showToastForDebugging(
                        text, markdown: markdown, fromMenu: defaults.bool(forKey: "WholeDebugCaptureToastHint"))
                }
            }
        }

        static var debugOnboardingStep: OnboardingStep? {
            UserDefaults.standard.string(forKey: "WholeDebugOnboardingStep").flatMap(OnboardingStep.init(rawValue:))
        }

        /// `-WholeDebugAwake off|timed|forever|lid|approval|lowbattery`: the Awake section pinned to that state, for
        /// screenshots. Nothing is held: Start and Stop change only the picture.
        static func debugAwake() -> AwakeModel? {
            UserDefaults.standard.string(forKey: "WholeDebugAwake").map(AwakeModel.debug)
        }

        /// `-WholeDebugClean fresh|unknown|stale|checking|missing|partial|permission|failed|empty|fixture`:
        /// pins the Clean summary for screenshots, or (with `fixture`) runs passive refresh against `CleanPlanFixture`.
        /// `-WholeDebugQuickClean ready|partial|empty|expired|waiting|running|finished|loading|failed` pins Quick Clean to that
        /// step in both places, over a fresh summary; `demo` plays every step over made-up apps.
        static func debugClean(service: CleanPlanService?, engine: CleanEngine?) -> CleanSummaryModel? {
            if let step = UserDefaults.standard.string(forKey: "WholeDebugQuickClean") {
                return .debugQuickClean(step)
            }
            return UserDefaults.standard.string(forKey: "WholeDebugClean").map {
                CleanSummaryModel.debug(
                    $0, service: service, engine: engine)
            }
        }

        static func scratchDefaults(name: String = "dev.whole.debug.onboarding") -> UserDefaults {
            UserDefaults().removePersistentDomain(forName: name)
            return UserDefaults(suiteName: name) ?? .standard
        }
    #endif

    private func popoverOpened() {
        detailOpened()
        UpdateNotice.shared.checkIfDue()
    }

    /// The panel closed: its consumers drawer, if one was open, stops being the open one now, though it still draws
    /// while the panel fades (it neither reads on the ticks nor announces a quit's outcome after this).
    private func popoverClosed() {
        model.consumers = nil
        clean.popoverClosed()
        detailClosed()
    }

    /// The popover opened, or the onboarding's preview of it showed: the detail reads start with the first.
    private func detailOpened() {
        detailViewers += 1
        if detailViewers == 1 { model.state.beginDetail() }
        handle(.popoverOpened)
        // Fill the popover now rather than on the next tick (or as soon as a running read finishes). Starts over, so
        // the per-core baseline is fresh.
        guard policy.schedule != .paused else { return }
        if let ticket = model.state.beginRead() { readMonitor(ticket) }
    }

    /// The popover closed, or the preview went: the detail reads stop with the last.
    private func detailClosed() {
        guard detailViewers > 0 else { return }
        detailViewers -= 1
        if detailViewers == 0 { model.state.endDetail() }
        handle(.popoverClosed)
    }

    /// A trend opened, switched or closed. Opening speeds the clock up (switching leaves it alone), and the new
    /// metric's first read runs now, so its chart gets a fresh value and the CPU's per-core load its baseline without
    /// waiting for the next tick (or as soon as a running read finishes).
    private func trendChanged(to metric: MonitorMetric?) {
        let wasOpen = model.state.showsTrend
        guard let metric else {
            guard wasOpen else { return }
            model.state.endTrend()
            handle(.trendClosed)
            return
        }
        model.state.beginTrend(metric)
        if !wasOpen { handle(.trendOpened) }
        guard policy.schedule != .paused else { return }
        if let ticket = model.state.beginRead() { readMonitor(ticket) }
    }

    /// The Network's apps showed or hid: the apps using the network, ranked by their traffic both ways, are read from
    /// its first read, now, until they hide.
    private func appsChanged(_ open: Bool) {
        guard open else { return model.state.endApps() }
        model.state.beginApps()
        guard policy.schedule != .paused else { return }
        if let ticket = model.state.beginRead() { readMonitor(ticket) }
    }

    private func handle(_ event: SamplingEvent) {
        let transition = policy.handle(event)
        cpuSamples.update(from: policy)
        switch transition {
        case .unchanged:
            return
        case .resumed:
            // Re-prime from scratch, or the first value would average the whole pause (even if this read fails).
            cpu.reset()
            _ = cpu.sample()
            model.state.resumed()
        case .paused:
            model.state.paused()  // A read still running is dropped when it lands.
        case .rescheduled:
            break
        }
        // A new interval starts from when the next value falls due, not from now: closing a trend a second after the
        // CPU's last read brings its next one 2 s later, not 3. On resume, a whole interval, after the re-prime.
        schedule(firstIn: transition == .rescheduled ? untilNextDue() : nil)
        logSchedule(quietly: [.popoverOpened, .popoverClosed, .trendOpened, .trendClosed].contains(event))
    }

    /// A paused clock keeps its timer, scheduled never to fire: no suspend/resume balance to get wrong.
    /// The first tick comes after `firstIn`, at most an interval away; then one every interval.
    private func schedule(firstIn: Duration? = nil) {
        switch policy.schedule {
        case .paused:
            timer.schedule(deadline: .distantFuture, repeating: .never)
        case .every(let interval):
            let leeway = (policy.leeway ?? .zero).dispatchInterval
            let first = min(firstIn ?? interval, interval)
            timer.schedule(
                deadline: .now() + first.dispatchInterval, repeating: interval.dispatchInterval, leeway: leeway)
        }
    }

    /// How long until the next value that rides the base cadence is due (`MonitorState.nextDue(cadence:)`), from
    /// zero up. Nil before the first tick or while paused.
    private func untilNextDue() -> Duration? {
        guard let cadence = policy.cadence, let due = model.state.nextDue(cadence: cadence) else { return nil }
        return max(due - .now, .zero)
    }

    /// `quietly` for changes the user makes by clicking (a trend opening or closing), logged at the debug level, which
    /// isn't kept: they'd be noise in the log, but `log stream --level debug` shows them.
    private func logSchedule(quietly: Bool = false) {
        let reasons = (policy.pauseReasons + policy.slowReasons).map(\.rawValue).joined(separator: ", ")
        let level: OSLogType = quietly ? .debug : .default
        switch policy.schedule {
        case .paused:
            Self.log.log(level: level, "Sampling paused (\(reasons, privacy: .public))")
        case .every(let interval):
            let seconds = interval.components.seconds
            let why = reasons.isEmpty ? "normal" : reasons
            let trends = policy.openTrends > 0 ? ", trend open" : ""
            Self.log.log(
                level: level,
                "Sampling every \(seconds, privacy: .public) s (\(why, privacy: .public)\(trends, privacy: .public))")
        }
    }
}

extension Duration {
    fileprivate var dispatchInterval: DispatchTimeInterval {
        let (seconds, attoseconds) = components
        return .milliseconds(Int(seconds) * 1000 + Int(attoseconds / 1_000_000_000_000_000))
    }
}
