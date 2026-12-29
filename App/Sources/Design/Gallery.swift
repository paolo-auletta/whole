#if DEBUG
    import AppKit
    import SwiftUI
    import WholeKit

    /// The design system's catalog, Debug only: every primitive on the surface it sits on, in one appearance. Open it
    /// with `open -n Whole.app --args -WholeDebugGallery dark` (or `light`), and `-WholeDebugGalleryPage Lists` for a page.
    /// It's where primitives are reviewed before a view uses them, and it stays as their living reference
    /// (docs/design/README.md, "Design system").
    enum Gallery {
        private static var window: NSWindow?

        /// Whether the app was launched for the gallery (`-WholeDebugGallery light|dark`), for the main window alone
        /// (`-WholeDebugWindow light|dark`, with `-WholeDebugWindowSection agents|tools|settings` for another
        /// page, `-WholeDebugWindowSize 900x700` for a size that isn't saved), or for the onboarding window alone (`-WholeDebugOnboarding light|dark`,
        /// with `-WholeDebugOnboardingStep tools|keepAwake|quickCapture|fullDiskAccess|appearance|usage|done` for a later page, `-WholeDebugAccess denied` to pin
        /// the access it shows, `-WholeDebugGrantIn 3` to grant it later, `-WholeDebugGuide YES` to press Allow at
        /// once and `-WholeDebugOnboardingAdvance 2` to press the primary button every 2 s). Alone, the onboarding has
        /// no status item: `-WholeDebugOnboardingStep done` without `-WholeDebugOnboarding` opens it in the full app,
        /// where its last Continue opens the panel.
        static var isRequested: Bool {
            let defaults = UserDefaults.standard
            return defaults.string(forKey: "WholeDebugGallery") != nil || windowMode != nil
                || defaults.string(forKey: "WholeDebugPopoverSwitch") != nil || capturesAlone || menuBarAlone
        }

        /// `-WholeDebugMenuBarAlone YES` shows the real status item without opening the socket or starting sampling.
        private static var menuBarAlone: Bool { UserDefaults.standard.bool(forKey: "WholeDebugMenuBarAlone") }

        /// `-WholeDebugCaptureAlone YES` registers just the shortcut with throwaway preferences.
        private static var capturesAlone: Bool { UserDefaults.standard.bool(forKey: "WholeDebugCaptureAlone") }

        /// The appearance asked for the window alone, or its onboarding.
        private static var windowMode: String? {
            let defaults = UserDefaults.standard
            return defaults.string(forKey: "WholeDebugWindow") ?? defaults.string(forKey: "WholeDebugOnboarding")
        }

        /// Runs the app as the gallery, or the main window, alone: no lock, no socket, no status item, so it opens next
        /// to a running dev copy. The window gets the real main menu and Dock icon controller. Quits when the window
        /// closes, a moment later, so the Dock icon can be seen going first.
        static func run() {
            let app = NSApplication.shared
            let delegate = Delegate()
            app.delegate = delegate
            withExtendedLifetime(delegate) { app.run() }
        }

        private final class Delegate: NSObject, NSApplicationDelegate {
            /// The real probe, and a throwaway record: the debug onboarding never marks the real one as shown.
            private let access = FullDiskAccessController(
                probe: userHomeDirectory().map(ProtectedRootsAccessProbe.init(home:))
                    ?? ProtectedRootsAccessProbe(roots: []))
            private let disk = DiskAnalyzerModel()
            /// Quick capture on a throwaway record: registered only with `-WholeDebugCaptureAlone`; otherwise the Settings
            /// page shows it and the shortcut stays the dev copy's.
            private let capture = QuickCapture(defaults: AppDelegate.scratchDefaults(name: "dev.whole.debug.capture"))
            private lazy var mainWindow = MainWindowController(
                access: access, disk: disk,
                clean: AppDelegate.debugClean(service: nil, engine: nil) ?? CleanSummaryModel.debug("fresh"),
                capture: capture, network: NetworkModel(pinned: .init()), awake: AwakeModel.debug("off"),
                monitor: monitor)
            private let monitor = MonitorModel()
            private lazy var onboarding = OnboardingWindowController(
                access: access, capture: capture, awake: AwakeModel.debug("off"),
                record: OnboardingRecord(defaults: AppDelegate.scratchDefaults()))
            private var dockIcon: DockIconController?
            private var menuBar: StatusItemController?

            func applicationDidFinishLaunching(_ notification: Notification) {
                if UserDefaults.standard.bool(forKey: "WholeDebugCaptureOff") { capture.setEnabled(false) }
                if Gallery.menuBarAlone {
                    menuBar = StatusItemController(
                        model: monitor, disk: disk, network: NetworkModel(pinned: .init()),
                        awake: AwakeModel.debug("off"), clean: CleanSummaryModel.debug("fresh"))
                    menuBar?.capture = capture
                    // Exercise the bar-to-window handoff without starting the app's services.
                    if let mode = DiskDebugScan.mode, mode != "live" {
                        Gallery.sample(monitor)
                        DiskDebugScan.start(in: disk, mode: mode)
                        menuBar?.onOpenWindow = { [weak self] section in self?.mainWindow.show(section) }
                    }
                    menuBar?.openForDebugging()
                    return
                }
                if let mode = UserDefaults.standard.string(forKey: "WholeDebugPopoverSwitch") {
                    return Gallery.openSwitchingPanel(mode: mode)
                }
                if Gallery.capturesAlone {
                    capture.activate()
                    let defaults = UserDefaults.standard
                    if let text = defaults.string(forKey: "WholeDebugCaptureToast") {
                        capture.showToastForDebugging(
                            text, markdown: defaults.bool(forKey: "WholeDebugCaptureToastMarkdown"))
                    }
                    return
                }
                guard let mode = Gallery.windowMode else { return Gallery.open() }
                NSApp.appearance = NSAppearance(named: mode == "dark" ? .darkAqua : .aqua)
                NSApp.mainMenu = MainMenu.make()
                let dockIcon = DockIconController()
                // A moment after the Dock icon goes, so it can be seen going first.
                let quit = { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { NSApp.terminate(nil) } }
                self.dockIcon = dockIcon
                let defaults = UserDefaults.standard
                guard defaults.string(forKey: "WholeDebugOnboarding") != nil else {
                    Gallery.sample(monitor)
                    mainWindow.onShow = { dockIcon.update() }
                    mainWindow.onClose = quit
                    let section = defaults.string(forKey: "WholeDebugWindowSection").flatMap(WindowSection.init)
                    mainWindow.show(section ?? .disk)
                    if let mode = DiskDebugScan.mode { DiskDebugScan.start(in: disk, mode: mode) }
                    return
                }
                // The preview on "You're set" gets one real read, as the gallery's popover does.
                Gallery.sample(monitor)
                onboarding.onShow = { dockIcon.update() }
                onboarding.onClose = quit
                onboarding.show(at: AppDelegate.debugOnboardingStep ?? .welcome)
                if defaults.bool(forKey: "WholeDebugGuide") { onboarding.pressAllowForDebugging() }
                let every = defaults.double(forKey: "WholeDebugOnboardingAdvance")
                if every > 0 {
                    Timer.scheduledTimer(withTimeInterval: every, repeats: true) { [weak self] _ in
                        MainActor.assumeIsolated { self?.onboarding.pressPrimaryForDebugging() }
                    }
                }
            }

            func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
                Gallery.windowMode == nil && !Gallery.capturesAlone && !Gallery.menuBarAlone
            }
        }

        private static func open() {
            let defaults = UserDefaults.standard
            let page = defaults.string(forKey: "WholeDebugGalleryPage").flatMap(GalleryPage.init(rawValue:)) ?? .popover
            let model = MonitorModel()
            sample(model)
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 1040, height: 760),
                styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                backing: .buffered, defer: false)
            window.title = "Whole Gallery"
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(
                named: defaults.string(forKey: "WholeDebugGallery") == "dark" ? .darkAqua : .aqua)
            window.contentView = NSHostingView(
                rootView: GalleryView(model: model, page: page).focusEffectDisabled().observeWholeAppearance())
            window.center()
            self.window = window
            if StatusItemController.hidden {
                window.level = NSWindow.Level(Int(CGWindowLevelForKey(.desktopWindow)) - 1)
            } else {
                NSApp.activate()
            }
            window.makeKeyAndOrderFront(nil)
            DebugPointer.shared.run(in: window)
        }

        /// `-WholeDebugPopoverSwitch light|dark`: the popover in a real `MenuBarPanel` near the top left of the screen,
        /// following its content's height as the status item's does (top edge fixed, `WholeMotion.drawer`), switching
        /// between Monitor and Network every `-WholeDebugPopoverSwitchEvery` seconds (2 by default), its frame written to
        /// `-WholeDebugPanelFrameFile` for `screencapture -R`. For frame captures of the switch, next to a dev copy.
        private static func openSwitchingPanel(mode: String) {
            let defaults = UserDefaults.standard
            NSApp.appearance = NSAppearance(named: mode == "dark" ? .darkAqua : .aqua)
            let model = MonitorModel()
            // `-WholeDebugPanelSection network`: still on that section, read live (`GalleryClock`), with
            // `-WholeDebugNetworkApps YES` showing its apps and `-WholeDebugSpeedTest` pinning the test.
            let still = defaults.string(forKey: "WholeDebugPanelSection").flatMap(PopoverSection.init)
            let clock = GalleryClock(model: model)
            if still == nil { sample(model) }
            var resize: (CGSize) -> Void = { _ in }
            let view = PopoverView(
                model: model, network: GalleryNetwork.model,
                awake: AwakeModel.debug(defaults.string(forKey: "WholeDebugAwake") ?? "timed"),
                clean: CleanSummaryModel.debug(defaults.string(forKey: "WholeDebugClean") ?? "fresh"),
                disk: DiskDebugScan.mode.map(GalleryDisk.model), section: still ?? .monitor,
                initialDrawer: defaults.string(forKey: "WholeDebugPanelDrawer").flatMap(PanelDrawer.init(name:)),
                initialApps: defaults.bool(forKey: "WholeDebugNetworkApps"),
                onResize: { resize($0) }, onApps: { clock.apps($0) })
            let panel = MenuBarPanel(
                content: NSHostingView(rootView: view.focusEffectDisabled().observeWholeAppearance()))
            let screen = NSScreen.main?.visibleFrame ?? .zero
            let top = screen.maxY - 40
            panel.setFrameOrigin(NSPoint(x: screen.minX + 80, y: top - panel.frame.height))
            resize = { [weak panel] size in
                guard let panel else { return }
                let size = NSSize(width: ceil(size.width), height: ceil(size.height))
                guard size != panel.frame.size else { return }
                let frame = NSRect(x: panel.frame.minX, y: top - size.height, width: size.width, height: size.height)
                ReduceMotion.run(WholeMotion.drawer, timing: .easeInEaseOut) {
                    panel.animator().setFrame(frame, display: true)
                }
            }
            panel.orderFrontRegardless()
            panel.makeKey()
            switchingPanel = panel
            if still != nil {
                clock.start()
                galleryClock = clock
            } else {
                let every = defaults.double(forKey: "WholeDebugPopoverSwitchEvery")
                Timer.scheduledTimer(withTimeInterval: every > 0 ? every : 2, repeats: true) { _ in
                    NotificationCenter.default.post(name: PopoverView.debugToggle, object: nil)
                }
            }
            if let path = defaults.string(forKey: "WholeDebugPanelFrameFile") {
                Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in
                    MainActor.assumeIsolated {
                        guard let panel = switchingPanel, let screen = panel.screen ?? NSScreen.main else { return }
                        let frame = panel.frame
                        let top = screen.frame.maxY - frame.maxY
                        let text = "\(Int(frame.minX)),\(Int(top)),\(Int(frame.width)),\(Int(frame.height))\n"
                        try? text.write(toFile: path, atomically: true, encoding: .utf8)
                    }
                }
            }
        }

        private static var galleryClock: GalleryClock?

        private static var switchingPanel: NSPanel?

        /// One real read, so the popover specimen shows live values once it arrives. The blocking reads run on a utility
        /// queue, as the app's own do (`MonitorSampler`), so the window opens at once.
        static func sample(_ model: MonitorModel) {
            let queue = DispatchQueue(label: "dev.whole.gallery.sample", qos: .utility)
            queue.async {
                var cpu = CPULoadSensor()
                _ = cpu.sample()
                usleep(200_000)
                let load = cpu.sample()
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        model.state.beginDetail()
                        let cadence = SamplingCadence(focused: .seconds(3), base: .seconds(3))
                        guard let ticket = model.state.beginTick(cadence: cadence, readCPU: { load }) else { return }
                        queue.async {
                            let readings = MonitorSampler().sample(ticket.request)
                            DispatchQueue.main.async {
                                MainActor.assumeIsolated { _ = model.state.finish(ticket, readings: readings) }
                            }
                        }
                    }
                }
            }
        }
    }

    private enum GalleryPage: String, CaseIterable, Identifiable {
        case popover = "Popover"
        case type = "Type"
        case color = "Color"
        case controls = "Controls"
        case sections = "Sections"
        case lists = "Lists"
        case free = "Free"
        case states = "States"
        case agent = "Agent"
        case sunburst = "Sunburst"
        case onboarding = "Onboarding"
        case capture = "Capture"
        case menuBar = "Menu bar"

        var id: Self { self }

        /// Include component names and the words people see in the app.
        var keywords: String {
            switch self {
            case .popover: "monitor network awake gauge trend disk drawer quick clean chart speed test"
            case .type: "font typography ink text Geist Mono SF Rounded WholeType"
            case .color: "palette swatch heat download upload awake ramp WholeColors WholeFill gauge"
            case .controls: "button capsule pill switch keycap focus choice segmented slider AwakeGauge"
            case .sections: "header footer tooltip tip SegmentBar DiskSection detail quietBox"
            case .lists: "breadcrumbs folder SizeRow ShareSegments disk detail selection"
            case .free: "apps consumers quit CPU GPU memory"
            case .states: "WindowBar PageBar navigation ToolCard SettingsCard banner toast error surfaces"
            case .agent:
                "agent access permissions disk cleanup AgentPromptCards FullAccessDialog AgentAccessRow lock warning supervised full access"
            case .sunburst: "disk chart arc view switch"
            case .onboarding: "full disk access permissions guide page dots tile banner"
            case .capture: "OCR shortcut overlay recorder quick capture toast tool guides"
            case .menuBar: "activity chips preview settings"
            }
        }

        var symbol: String {
            switch self {
            case .popover: "menubar.rectangle"
            case .type: "textformat"
            case .color: "paintpalette"
            case .controls: "button.horizontal"
            case .sections: "rectangle.split.1x2"
            case .lists: "list.bullet"
            case .free: "gauge.with.dots.needle.33percent"
            case .states: "square.dashed"
            case .agent: "lock.open"
            case .sunburst: "chart.pie"
            case .onboarding: "hand.wave"
            case .capture: "text.viewfinder"
            case .menuBar: "menubar.rectangle"
            }
        }
    }

    private struct GalleryView: View {
        @State private var menuBarPreferences = MenuBarSettingsModel(
            defaults: AppDelegate.scratchDefaults(name: "dev.whole.gallery.menuBar"))
        @State private var search = ""
        @State private var surface = SurfaceStyle.glass
        @State private var agent = AgentAccessModel(
            defaults: AppDelegate.scratchDefaults(name: "dev.whole.gallery.agent"))
        private var matches: [GalleryPage] {
            GalleryPage.allCases.filter { page in
                search.split(whereSeparator: \.isWhitespace).allSatisfy {
                    (page.rawValue + " " + page.keywords).localizedCaseInsensitiveContains(String($0))
                }
            }
        }
        let model: MonitorModel
        @State var page: GalleryPage?
        @State private var cornerStyle = CornerStyle.squircle
        @State private var customMinutes = 90
        @State private var customDraft: String?
        @State private var customRuler = AwakeRulerScroll()
        /// The theme the specimens show: the corners picked here, on the selected surface. The specimens' own panel
        /// shapes use it too, not only the views inside them.
        private var theme: WholeTheme { WholeTheme(cornerStyle: cornerStyle, surfaceStyle: surface) }

        init(model: MonitorModel, page: GalleryPage) {
            self.model = model
            self._page = State(initialValue: page)
        }

        var body: some View {
            NavigationSplitView {
                List(matches, selection: $page) { page in
                    Label(page.rawValue, systemImage: page.symbol).font(WholeType.body)
                }
                .navigationSplitViewColumnWidth(min: 186, ideal: 210, max: 260)
                .searchable(text: $search, placement: .sidebar, prompt: "Search")
                .onChange(of: search) {
                    if !matches.contains(where: { $0 == page }) { page = matches.first }
                }
            } detail: {
                if let page {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 28) {
                            HStack(spacing: WholeMetrics.groupGap) {
                                SegmentedControl(
                                    items: CornerStyle.allCases.map { .init(value: $0, title: $0.title) },
                                    selection: $cornerStyle, label: "Corners")
                                SegmentedControl(
                                    items: SurfaceStyle.allCases.map { .init(value: $0, title: $0.title) },
                                    selection: $surface, label: "Surface")
                            }
                            .fixedSize()
                            switch page {
                            case .popover: popover
                            case .type: type
                            case .color: color
                            case .controls: controls
                            case .sections: sections
                            case .lists: lists
                            case .free: free
                            case .states: states
                            case .agent: agentAccess
                            case .sunburst: sunburst
                            case .onboarding: onboarding
                            case .capture: capture
                            case .menuBar: menuBar
                            }
                        }
                        .environment(\.wholeTheme, theme)
                        .padding(32)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .id(page)
                    .tipBounds()
                    .navigationTitle(page.rawValue)
                } else {
                    ContentUnavailableView.search(text: search)
                }
            }
        }

        // MARK: Pages

        private var agentAccess: some View {
            VStack(alignment: .leading, spacing: WholeMetrics.groupGap) {
                Text("Agents").font(WholeType.headline)
                Text("Choose Full access to try the warning. Changes stay in this gallery.")
                    .font(WholeType.body).foregroundStyle(.secondary)
                AgentPromptCards(state: GalleryWindow.state, model: agent)
                Text("Settings → Permissions").font(WholeType.headline)
                SettingsCard { AgentAccessRow(model: agent) }
                Button("Reset to Supervised") { agent.settings = AgentAccessSettings() }
                    .buttonStyle(.capsule(.secondary))
                    .disabled(agent.settings == AgentAccessSettings())
            }
            .frame(width: WindowGrid.maxColumn, alignment: .leading)
        }

        private var menuBar: some View {
            VStack(alignment: .leading, spacing: 16) {
                ForEach([ColorScheme.light, .dark], id: \.self) { scheme in
                    MenuBarSettingsCard(preferences: menuBarPreferences, capture: GalleryWindow.state.capture)
                        .padding(16)
                        .background(AppearanceGrid.windowFill(dark: scheme == .dark))
                        .environment(\.colorScheme, scheme)
                }
                HStack(alignment: .top, spacing: 12) {
                    ForEach([ColorScheme.light, .dark], id: \.self) { scheme in
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(MenuBarActivitySettings.Position.allCases) { position in
                                ForEach(MenuBarActivitySettings.Show.allCases) { show in
                                    let settings = MenuBarActivitySettings(position: position, show: show)
                                    Specimen("\(position.title) · \(show.title)") {
                                        VStack(alignment: .leading, spacing: MenuBarMetrics.chipGap) {
                                            MenuBarItemIllustration(
                                                chips: MenuBarActivityDebug.chips("all"), settings: settings,
                                                selected: true)
                                            MenuBarItemIllustration(
                                                chips: MenuBarActivityDebug.chips("mixed"), settings: settings)
                                            MenuBarItemIllustration(
                                                chips: MenuBarActivityDebug.chips("done"), settings: settings)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }
                            }
                            ForEach(MenuBarActivityDebug.states, id: \.self) { name in
                                Specimen(name.capitalized) {
                                    MenuBarItemIllustration(chips: MenuBarActivityDebug.chips(name))
                                }
                            }
                        }
                        .padding(16)
                        .background(AppearanceGrid.windowFill(dark: scheme == .dark))
                        .environment(\.colorScheme, scheme)
                    }
                }
            }
        }

        private var popover: some View {
            VStack(alignment: .leading, spacing: 28) {
                VStack(alignment: .leading, spacing: 28) {
                    Specimen("StatusPanelView, on the panel's glass") {
                        StatusPanelView(model: model)
                            .wholeSurface(.panel, in: theme.shape(.panel))
                    }
                    Specimen(
                        "PopoverView on the Network section: never tested, starting, downloading, uploading (the "
                            + "download's figure in its row), the last test (the Apps view's list has its own specimen, "
                            + "NetworkAppsList)"
                    ) {
                        ScrollView(.horizontal) {
                            HStack(alignment: .top, spacing: 20) {
                                ForEach(GalleryNetwork.states, id: \.self) { state in
                                    PopoverView(
                                        model: model, network: GalleryNetwork.model(state), awake: GalleryAwake.off,
                                        clean: CleanSummaryModel.debug("fresh"), section: .network
                                    )
                                    .fixedSize()
                                    .wholeSurface(.panel, in: theme.shape(.panel))
                                }
                            }
                        }
                    }
                    Specimen(
                        "PopoverView on the Awake section: off, 2 h with 1 h 24 min left, until stopped, the lid held, "
                            + "the helper to allow, the lid let go on a low battery"
                    ) {
                        ScrollView(.horizontal) {
                            HStack(alignment: .top, spacing: 20) {
                                ForEach(AwakeModel.debugStates, id: \.self) { state in
                                    PopoverView(
                                        model: model, network: GalleryNetwork.model("done"),
                                        awake: AwakeModel.debug(state), clean: CleanSummaryModel.debug("fresh"),
                                        section: .awake
                                    )
                                    .fixedSize()
                                    .wholeSurface(.panel, in: theme.shape(.panel))
                                }
                            }
                        }
                    }
                    Specimen("After a scan of the startup disk: the disk bar by category, and its drawer") {
                        StatusPanelView(
                            model: model, disk: GalleryDisk.model("disk"), clean: CleanSummaryModel.debug("fresh"),
                            initialDrawer: .disk
                        )
                        .wholeSurface(.panel, in: theme.shape(.panel))
                    }
                }
                Specimen("GaugeView: rest, hovered, selected (its trend open)") {
                    HStack(spacing: PanelGrid.cardGap) {
                        GaugeView(
                            title: "CPU", share: 0.22, temperature: 48, showsTemperature: true, selected: false,
                            hovered: false)
                        GaugeView(
                            title: "RAM", share: 0.64, temperature: nil, showsTemperature: false, selected: false,
                            hovered: true)
                        GaugeView(
                            title: "GPU", share: 0.91, temperature: 71, showsTemperature: true, selected: true,
                            hovered: false)
                    }
                    .padding(PanelGrid.surface)
                    .frame(width: PanelGrid.width)
                    .wholeSurface(.panel, in: theme.shape(.panel))
                }
                Specimen(
                    "Quick Clean in the popover, disk closed: at rest (click through it), checking, picking, out of date, waiting for an app, running, "
                        + "finished, nothing left, failed"
                ) {
                    ScrollView(.horizontal) {
                        HStack(alignment: .top, spacing: 20) {
                            ForEach(
                                [
                                    "closed", "loading", "ready", "expired", "waiting", "running", "finished", "empty",
                                    "failed",
                                ],
                                id: \.self
                            ) { step in
                                StatusPanelView(
                                    model: model, disk: GalleryDisk.model("disk"),
                                    clean: CleanSummaryModel.debugQuickClean(step)
                                )
                                .wholeSurface(.panel, in: theme.shape(.panel))
                            }
                        }
                    }
                }
                Specimen(
                    "Quick Clean with the disk open, before a scan: fresh, skipped while running, unknown sizes (“at least”), stale, "
                        + "initial checking, missing, needs permission, partial, failed, nothing to clean"
                ) {
                    ScrollView(.horizontal) {
                        HStack(alignment: .top, spacing: 20) {
                            ForEach(CleanSummaryModel.debugStates, id: \.self) { state in
                                StatusPanelView(
                                    model: model, disk: GalleryDisk.model("none"),
                                    clean: CleanSummaryModel.debug(state),
                                    initialDrawer: .disk
                                )
                                .wholeSurface(.panel, in: theme.shape(.panel))
                            }
                        }
                    }
                }
                Specimen("Quick Clean on the Disk page: every step (click through them), then every state at rest") {
                    VStack(alignment: .leading, spacing: 32) {
                        ForEach(
                            ["demo", "ready", "partial", "waiting", "running", "expired", "finished", "failed"],
                            id: \.self
                        ) {
                            GalleryDiskPage(clean: .debugQuickClean($0))
                        }
                        ForEach(CleanSummaryModel.debugStates, id: \.self) { GalleryDiskPage(clean: .debug($0)) }
                    }
                }
                Specimen("DiskDrawer, on the panel's glass: the last scan, no scan yet, scanning, scanning again") {
                    VStack(alignment: .leading, spacing: 20) {
                        ForEach(GalleryDisk.modes, id: \.self) { mode in
                            DiskDrawer(disk: GalleryDisk.model(mode)) { _ in }
                                .frame(width: PanelGrid.width)
                                .wholeSurface(.panel, in: theme.shape(.panel))
                        }
                    }
                }
            }
        }

        /// The gauges' Free: the consumers drawer, live, and its rows' states.
        private var free: some View {
            VStack(alignment: .leading, spacing: 28) {
                Specimen("ConsumersDrawer, standalone header: memory, CPU and GPU, read once here (no clock)") {
                    HStack(alignment: .top, spacing: 20) {
                        ForEach([ConsumerResource.memory, .cpu, .gpu], id: \.self) { resource in
                            ConsumersDrawer(monitor: model, resource: resource, selected: true)
                                .frame(width: PanelGrid.width)
                                .wholeSurface(.panel, in: theme.shape(.panel))
                        }
                    }
                }
                Specimen(
                    "ConsumerRow: the consumers drawer's rows; an icon-only Quit at the row's end under the pointer (pinned on the first), outcomes as notes, two copies and a process without one"
                ) {
                    VStack(spacing: WholeMetrics.rowGap) {
                        let app = RowIcon.file(URL(filePath: "/System/Applications/TextEdit.app"))
                        // A made-up launch, so Quit shows under the pointer here too.
                        let launch = QuitLaunch(pid: 1, start: ProcessStart(seconds: 0, microseconds: 0))
                        ConsumerRow(
                            icon: app, name: "TextEdit", share: 1, value: "1.2 GB", launch: launch, quit: { _ in },
                            pointedAt: true)
                        ConsumerRow(
                            icon: app, name: "TextEdit", share: 0.7, value: "820.4 MB", launch: launch,
                            quit: { _ in })
                        ConsumerRow(icon: app, name: "TextEdit", note: "quitting…", share: 0.5, value: "612.0 MB")
                        ConsumerRow(
                            icon: app, name: "TextEdit", note: "still running", share: 0.3, value: "380.2 MB",
                            launch: launch, quit: { _ in })
                        ConsumerRow(
                            icon: app, name: "TextEdit", note: "asked to quit", share: 0.28, value: "340.9 MB",
                            launch: launch, quit: { _ in })
                        ConsumerRow(icon: app, name: "TextEdit", note: "2 copies", share: 0.25, value: "300.6 MB")
                        ConsumerRow(icon: .symbol("gearshape"), name: "WindowServer", share: 0.2, value: "240.0 MB")
                    }
                    .padding(WholeMetrics.edgeInset)
                    .frame(width: PanelGrid.width)
                    .wholeSurface(.panel, in: theme.shape(.panel))
                }
            }
        }

        private var type: some View {
            VStack(alignment: .leading, spacing: 28) {
                Specimen("WholeType, SF Pro Rounded (WholeType.catalog)") {
                    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 24, verticalSpacing: 14) {
                        ForEach(WholeType.catalog.indices, id: \.self) { index in
                            let style = WholeType.catalog[index]
                            GridRow {
                                specimenLabel(style.name)
                                Text(style.sample).font(style.font)
                            }
                        }
                    }
                }
                Specimen("WholeType.Mono, Geist Mono through Text(mono:_:) (WholeType.Mono.catalog)") {
                    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 24, verticalSpacing: 14) {
                        ForEach(WholeType.Mono.catalog.indices, id: \.self) { index in
                            let style = WholeType.Mono.catalog[index]
                            GridRow {
                                specimenLabel(style.name)
                                Text(mono: style.sample, style.style)
                            }
                        }
                    }
                }
                Specimen("Inks: primary, secondary (names, notes, transient states, disabled), tertiary (glyphs only)")
                {
                    HStack(spacing: 16) {
                        Text("primary")
                        Text("secondary").foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(WholeType.chevron).foregroundStyle(.tertiary)
                        Image(systemName: "info.circle").foregroundStyle(.tertiary)
                        Text("warning").foregroundStyle(WholeColors.warningText)
                        Text("critical").foregroundStyle(WholeColors.criticalText)
                        Text("2.8 GB purgeable").foregroundStyle(WholeColors.purgeableText)
                    }
                    .font(WholeType.body)
                }
            }
        }

        private func specimenLabel(_ text: String) -> some View {
            Text(mono: text, WholeType.Mono.caption).foregroundStyle(.secondary)
        }

        private var color: some View {
            let categories: [(String, Color)] =
                WholeColors.Disk.categorySequence.enumerated().map { ("step \($0.offset + 1)", $0.element) } + [
                    ("System", WholeColors.category(.system, .standard)), ("uncovered", WholeColors.uncovered),
                ]
            return VStack(alignment: .leading, spacing: 28) {
                Specimen("WholeColors (WholeColors.catalog)") { swatchGrid(WholeColors.catalog) }
                Specimen("WholeColors.category(_:_:): by size, at the system's strength, System and .uncovered") {
                    swatchGrid(categories)
                }
                Specimen("WholeFill (WholeFill.catalog): the text color at an opacity, on this surface") {
                    swatchGrid(WholeFill.catalog)
                }
                Specimen("WholeColors.gauge(at:)") { GaugeArc() }
                Specimen("WholeColors.downloadSpeed(at:): the speed test's gauge downloading (Ramp.download)") {
                    GaugeArc(ramp: .download)
                }
                Specimen("WholeColors.uploadSpeed(at:): the speed test's gauge uploading (Ramp.upload)") {
                    GaugeArc(ramp: .upload)
                }
                Specimen("WholeColors.awake(at:): Keep awake's gauge (Ramp.awake)") { GaugeArc(ramp: .awake) }
            }
        }

        private func swatchGrid(_ swatches: [(String, Color)]) -> some View {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), alignment: .topLeading)], spacing: 14) {
                ForEach(swatches.indices, id: \.self) { index in
                    VStack(alignment: .leading, spacing: WholeMetrics.chartGap) {
                        theme.shape(.row)
                            .fill(swatches[index].1)
                            .overlay(
                                theme.shape(.row)
                                    .strokeBorder(WholeColors.hairline, lineWidth: WholeMetrics.hairlineWidth)
                            )
                            .frame(width: 96, height: 44)
                        specimenLabel(swatches[index].0)
                    }
                }
            }
            .frame(maxWidth: 680, alignment: .leading)
        }

        private var controls: some View {
            VStack(alignment: .leading, spacing: 28) {
                Specimen("SectionSwitcher · one sliding capsule, a quiet fill on hover") {
                    GallerySwitcher()
                        .frame(width: PanelGrid.width, alignment: .leading)
                        .wholeSurface(.panel, in: theme.shape(.panel))
                }
                Specimen("Quiet segmented controls · regular and compact") {
                    QuietSegmentsSpecimen()
                        .frame(width: PanelGrid.width, alignment: .leading)
                }
                Specimen(
                    "SpeedGauge: at rest a start button (hover and press it), at rest while a stopped test's "
                        + "process exits (disabled), then a display: starting, downloading 27.6 Mbps and 350 Mbps, "
                        + "uploading 75 Mbps, 1 Gbps and up"
                ) {
                    HStack(spacing: PanelGrid.cardGap) {
                        SpeedGauge(rate: nil, direction: nil, start: {})
                        SpeedGauge(rate: nil, direction: nil)
                        SpeedGauge(rate: nil, direction: .download)
                        SpeedGauge(rate: 27_600_000, direction: .download)
                        SpeedGauge(rate: 350_412_000, direction: .download)
                        SpeedGauge(rate: 75_000_000, direction: .upload)
                        SpeedGauge(rate: 1_250_000_000, direction: .upload)
                    }
                    // Each in the CPU gauge's place and size, as in the popover.
                    .frame(width: 7 * PanelGrid.cardWidth + 6 * PanelGrid.cardGap)
                    .padding(PanelGrid.surface)
                    .wholeSurface(.panel, in: theme.shape(.panel))
                }
                Specimen("AwakeGauge, click Start when off: off, 1 h 24 min of 2 h left, 42 min, 40 s, until stopped") {
                    HStack(spacing: PanelGrid.cardGap) {
                        ForEach(GalleryAwake.gauges.indices, id: \.self) { index in
                            AwakeGauge(session: GalleryAwake.gauges[index], start: index == 0 ? {} : nil)
                        }
                    }
                    .padding(PanelGrid.surface)
                    .frame(width: PanelGrid.width + 2 * PanelGrid.cardWidth)
                    .wholeSurface(.panel, in: theme.shape(.panel))
                }
                Specimen("ChoiceGrid: Keep awake's lengths, 1 h selected; and disabled") {
                    HStack(alignment: .top, spacing: 28) {
                        ForEach([true, false], id: \.self) { enabled in
                            GalleryChoices()
                                .frame(width: 200)
                                .disabled(!enabled)
                                .padding(WholeMetrics.inset)
                                .wholeSurface(.panel, in: theme.shape(.panel))
                        }
                    }
                }
                Specimen("SwitchRow: off, on, and with an inline action in its line") {
                    GallerySwitchRows()
                        .frame(width: PanelGrid.width)
                        .wholeSurface(.panel, in: theme.shape(.panel))
                }
                Specimen("Keycap") {
                    HStack(spacing: ShortcutButton.keyGap) {
                        ForEach(["⌘", "⇧", "Q", "esc", "↩"], id: \.self) { Keycap($0) }
                    }
                }
                Specimen(
                    "ShortcutButton: enabled, disabled; the Network test line's Test speed (⌘R) and Stop (⌘.), "
                        + "disabled while stopping (shortcutEnabled: false, no keycaps)"
                ) {
                    HStack(spacing: 28) {
                        ShortcutButton("Open Whole", shortcut: KeyboardShortcut(.return, modifiers: .command)) {}
                        ShortcutButton("Rescan", shortcut: KeyboardShortcut("d")) {}
                        ShortcutButton("Rescan", shortcut: KeyboardShortcut("d")) {}.disabled(true)
                        ShortcutButton("Test speed", shortcut: KeyboardShortcut("r")) {}
                        ShortcutButton("Stop", shortcut: KeyboardShortcut(".", modifiers: .command)) {}
                        ShortcutButton(
                            "Stop", shortcut: KeyboardShortcut(".", modifiers: .command), shortcutEnabled: false
                        ) {}
                        ShortcutButton(
                            "Stop", shortcut: KeyboardShortcut(".", modifiers: .command), shortcutEnabled: false
                        ) {}
                        .disabled(true)
                    }
                }
                Specimen("PillButtonStyle (.pill), popover only: enabled, disabled") {
                    HStack(spacing: 12) {
                        Button("Free CPU") {}.buttonStyle(.pill)
                        Button("Free GPU") {}.buttonStyle(.pill).disabled(true)
                    }
                }
                Specimen("StillButtonStyle (.still): no dim while pressed; the label draws its own press (a row here)")
                {
                    Button {
                    } label: {
                        SizeRow(icon: .symbol("folder"), name: "Press me", share: 0.4, size: "12.0 GB", opens: true)
                    }
                    .buttonStyle(.still)
                    .frame(width: 420)
                }
                Specimen(
                    "CapsuleButtonStyle (.capsule), Liquid Glass, every window's actions, each kind enabled and disabled"
                ) {
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 12) {
                        GridRow {
                            specimenLabel("primary")
                            Button("Scan Macintosh HD") {}.buttonStyle(.capsule(.primary)).shimmer(active: true)
                            Button("Get Started") {}.buttonStyle(.capsule(.primary, leadsOn: true))
                            Button("Continue") {}.buttonStyle(.capsule(.primary, leadsOn: true)).disabled(true)
                        }
                        GridRow {
                            specimenLabel("secondary")
                            Button("Rescan") {}.buttonStyle(.capsule(.secondary))
                            Button("Allow…") {}.buttonStyle(.capsule(.secondary))
                            Button("Reveal in Finder") {}.buttonStyle(.capsule(.secondary)).disabled(true)
                        }
                        GridRow {
                            specimenLabel("quiet")
                            Button("Skip for Now") {}.buttonStyle(.capsule(.quiet))
                            Button {
                            } label: {
                                Image(systemName: "xmark").font(WholeType.strong)
                            }
                            .buttonStyle(.capsule(.quiet, iconOnly: true))
                            Button("Skip for Now") {}.buttonStyle(.capsule(.quiet)).disabled(true)
                        }
                        GridRow {
                            specimenLabel("destructive")
                            Button("Give Access") {}.buttonStyle(.capsule(.destructive))
                            Button("Give Access") {}.buttonStyle(.capsule(.destructive)).disabled(true)
                        }
                    }
                }
                Specimen("The capsule family on the popover's glass: glass on glass, enabled and disabled") {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 12) {
                            Button("Continue") {}.buttonStyle(.capsule(.primary, leadsOn: true))
                            Button("Allow…") {}.buttonStyle(.capsule(.secondary))
                            Button("Skip for Now") {}.buttonStyle(.capsule(.quiet))
                            Button("Stop") {}.buttonStyle(.capsule(.secondary)).disabled(true)
                        }
                        HStack(spacing: 12) {
                            Button("Free CPU") {}.buttonStyle(.pill)
                            Button("Free GPU") {}.buttonStyle(.pill).disabled(true)
                            Spacer()
                            ShortcutButton("Open Whole", shortcut: KeyboardShortcut(.return, modifiers: .command)) {}
                        }
                    }
                    .padding(WholeMetrics.inset)
                    .frame(width: 460)
                    .wholeSurface(.panel, in: theme.shape(.panel))
                }
                Specimen(
                    "InlineButtonStyle (.inline, .inlineQuiet, .inlineQuietCircle): inside a line of text, enabled and disabled"
                ) {
                    HStack(spacing: WholeMetrics.rowGap) {
                        Button {
                        } label: {
                            Image(systemName: "chevron.left").font(WholeType.chevron)
                                .frame(width: Breadcrumbs.backSize.width, height: Breadcrumbs.backSize.height)
                        }
                        .buttonStyle(.inline)
                        Button {
                        } label: {
                            Image(systemName: "chevron.left").font(WholeType.chevron)
                                .frame(width: Breadcrumbs.backSize.width, height: Breadcrumbs.backSize.height)
                        }
                        .buttonStyle(.inline)
                        .disabled(true)
                        Button("Library") {}.buttonStyle(.inlineQuiet)
                        Button {
                        } label: {
                            Image(systemName: "chevron.right").font(WholeType.chevron)
                        }
                        .buttonStyle(.inlineQuietCircle)
                    }
                    .font(WholeType.body)
                }
                Specimen(
                    "Keyboard focus (focusRing): WholeColors.focus 3 pt outside each control, never the accent; one has the focus at a time (Tab, with Keyboard navigation on; -WholeDebugGalleryFocus 0…4 picks which)"
                ) {
                    FocusRingSpecimen()
                }
                Specimen(
                    "HighlightFill on the clear ladder (WholeFill.highlight): rest, hover, pressed, selected, live"
                ) {
                    HStack(spacing: 12) {
                        ForEach(
                            [
                                (false, false, false, "rest"), (false, true, false, "hover"),
                                (false, false, true, "pressed"), (true, false, false, "selected"),
                            ], id: \.3
                        ) {
                            Text($0.3)
                                .font(WholeType.label)
                                .frame(width: 96, height: 64)
                                .background(
                                    HighlightFill(
                                        theme.shape(.card),
                                        fill: WholeFill.highlight(selected: $0.0, hovered: $0.1, pressed: $0.2)))
                        }
                        HoverDemo()
                    }
                }
            }
        }

        private var sections: some View {
            VStack(alignment: .leading, spacing: 28) {
                Specimen("PanelHeader · Divider · PanelFooter (its status a Rounded label line)") {
                    VStack(spacing: 0) {
                        PanelHeader(symbol: "internaldrive", title: "Macintosh HD")
                        Divider()
                        Color.clear.frame(height: 60)
                        Divider()
                        PanelFooter {
                            Text("Scanned 2 min ago").font(WholeType.label).monospacedDigit()
                        } action: {
                            ShortcutButton("Rescan", shortcut: KeyboardShortcut("d")) {}
                        }
                    }
                    .frame(width: PanelGrid.width)
                    .wholeSurface(.panel, in: theme.shape(.panel))
                }
                Specimen("Window destinations · Settings, Quick Capture and Disk") {
                    PopoverFooter { _ in }.frame(width: PanelGrid.width)
                }
                Specimen("Available release in the footer") {
                    PopoverFooter(update: "0.1.1") { _ in }.frame(width: PanelGrid.width)
                }
                Specimen("Footer after Not Now · The update keeps its icon") {
                    PopoverFooter(update: "0.1.1", quietUpdate: true) { _ in }.frame(width: PanelGrid.width)
                }
                Specimen("Window bar · Check for updates, a new release, and after Not Now") {
                    HStack(spacing: WholeMetrics.barGap) {
                        UpdateBarAction(version: nil) {}
                        UpdateBarAction(version: "0.1.1") {}
                        UpdateBarAction(version: "0.1.1", compact: true) {}
                    }
                }
                Specimen("Update confirmation") {
                    UpdateSummary(
                        release: .init(
                            version: "0.1.1", changes: ["Quieter Trash cleanup.", "Better aligned corners."],
                            authors: ["paolo-auletta"])
                    )
                    .frame(width: PanelGrid.width)
                }
                Specimen("DetailHeader · Three-minute averages and shared crosshair") {
                    DetailHeaderSpecimen()
                        .frame(width: PanelGrid.width)
                        .wholeSurface(.panel, in: theme.shape(.panel))
                }
                Specimen(
                    "RowHeader: values, a label before a value, a warning, loading (PendingDots), measuring (a still —)"
                ) {
                    VStack(spacing: 10) {
                        RowHeader(title: "Cores", stats: [.init("busiest", "46%")])
                        RowHeader(
                            title: "Memory", stats: [.init("pressure", "warning", color: WholeColors.warningText)])
                        RowHeader(title: "Quick Clean", stats: [.init("1.2 GB")])
                        RowHeader(title: "Size", stats: [.loading])
                        RowHeader(title: "Upload", stats: [.measuring])
                    }
                    .frame(width: 308)
                }
                Specimen("TipPanel alone: one line, and wrapping (wholeTip's), on glass") {
                    HStack(alignment: .top, spacing: 16) {
                        TipPanel { Text(mono: "~/Library/Developer/CoreSimulator", WholeType.Mono.caption) }
                        TipPanel(wraps: true) {
                            Text(
                                "Estimated caches in this folder and its subfolders. Some apps may need to quit first."
                            ).font(WholeType.caption)
                        }
                        Text("Hover me for a wholeTip")
                            .font(WholeType.body)
                            .wholeTip(
                                "Estimated caches in this folder and its subfolders. Some apps may need to quit first.")
                    }
                }
                Specimen("Swatch") {
                    HStack(spacing: WholeMetrics.dotGap) {
                        Swatch(WholeColors.load)
                        Text("App").font(WholeType.caption).foregroundStyle(.secondary)
                    }
                }
                Specimen("BarTip: a hovered part of the disk bar (a category, Not scanned, Free), on glass") {
                    VStack(alignment: .leading, spacing: 12) {
                        BarTip(
                            color: WholeColors.category(.developer, .standard), name: DiskCategory.developer.name,
                            value: "85.9 GB")
                        BarTip(
                            color: WholeColors.uncovered, name: DiskUsedBreakdown.Uncovered.notScanned.name,
                            value: "166 GB")
                        BarTip(color: WholeColors.track, name: "Free", value: "87.3 GB")
                    }
                }
                Specimen("FactsTip: the footer's status explained, on glass") {
                    FactsTip(
                        lines: ["541 folders couldn’t be read", "12.3 GB and 2 folders in iCloud only"],
                        footnote: "Scanned at 14:32 in 41 s")
                }
                Specimen("SegmentBar (the disk bar's 56 segments)") {
                    SegmentBar(
                        colors: (0..<56).map {
                            $0 < 42 ? WholeColors.used : $0 < 45 ? WholeColors.purgeable : WholeColors.track
                        }
                    )
                    .frame(width: 308, height: 18)
                }
                Specimen("quietBox(): the surface fill and a hairline, in the cards' corners") {
                    Text("Anything in a quiet box").font(WholeType.body).quietBox().frame(
                        width: 420, alignment: .leading)
                }
                Specimen("DiskSection, and with a scan running (DiskSection.Scan: its bar is the progress)") {
                    VStack(alignment: .leading, spacing: 20) {
                        DiskSection(disk: model.state.disk).frame(width: 308)
                        let disk = GalleryDisk.model("disk")
                        DiskSection(
                            disk: disk.volume, segments: 82, breakdown: disk.breakdown(disk.volume),
                            compact: true, selectedCategory: .developer
                        )
                        .frame(width: 574)
                        DiskSection(
                            disk: model.state.disk,
                            scan: .init(
                                found: 48_200_000_000, share: 0.24)
                        )
                        .frame(width: 308)
                    }
                }
            }
        }

        private var lists: some View {
            let home = FileManager.default.homeDirectoryForCurrentUser
            let rows: [(RowIcon, String, String?, Bool, Double, String, Bool)] = [
                (.file(home.appending(path: "Library")), "Library", nil, false, 1, "92.4 GB", true),
                (.file(home.appending(path: "Pictures")), "Pictures", nil, false, 0.41, "38.1 GB", true),
                (.file(home.appending(path: "Documents")), "Documents", nil, false, 0.23, "21.7 GB", true),
                (.symbol("eye.slash"), "Hidden space", nil, false, 0.2, "18.4 GB", false),
                (.file(home.appending(path: "Downloads")), "Downloads", "protected", false, 0.11, "9.8 GB", false),
                (.file(home.appending(path: "Library/Mail")), "Mail", "couldn’t be read", true, 0, "—", false),
                (.file(URL(filePath: "/Applications/Safari.app")), "Safari.app", nil, false, 0.02, "1.8 GB", false),
                (.symbol("trash"), ".Trash", nil, false, 0.013, "1.2 GB", true),
                // Shortened in the row: its full name shows in a tip (`truncationTip`), the others have none.
                (
                    .symbol("folder"), "Photos Library Backup from the old MacBook, March 2026", nil, false, 0.008,
                    "640 MB", true
                ),
            ]
            return VStack(alignment: .leading, spacing: 28) {
                Specimen("Breadcrumbs: at the root (Back disabled), and three folders down") {
                    VStack(alignment: .leading, spacing: 8) {
                        Breadcrumbs(crumbs: [.init(id: 0, name: "paolo")]) { _ in }
                        Breadcrumbs(
                            crumbs: [
                                .init(id: 0, name: "paolo"), .init(id: 1, name: "Library"),
                                .init(id: 2, name: "Developer"), .init(id: 3, name: "CoreSimulator"),
                            ]
                        ) { _ in }
                    }
                    .frame(width: 480, alignment: .leading)
                }
                Specimen("Text(mono:_:): structured data and technical readouts, all Geist Mono, spaces narrowed") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(mono: "avg 22% · 38.1 GB · Whole 0.1.0", WholeType.Mono.label)
                        Text(mono: "541 folders couldn’t be read · 12.3 GB in iCloud only", WholeType.Mono.caption)
                        Text(mono: "of 401.0 GB used · 412,880 items", WholeType.Mono.caption)
                    }
                    .foregroundStyle(.secondary)
                }
                Specimen("ShareSegments with a mix: Library (Apps, Developer, System), one category, the used blue") {
                    HStack(spacing: 24) {
                        ShareSegments(share: 1, mix: GalleryDisk.libraryMix).equatable()
                        ShareSegments(share: 0.4, mix: DiskCategoryTotals(.media, 1)).equatable()
                        ShareSegments(share: 0.4).equatable()
                    }
                }
                Specimen("SizeRow, .compact: the popover's disk drawer, on the panel's glass (every row opens)") {
                    VStack(spacing: WholeMetrics.rowGap) {
                        ForEach(rows.prefix(5).indices, id: \.self) { index in
                            let row = rows[index]
                            SizeRow(
                                icon: row.0, name: row.1, note: row.2, noteIsError: row.3, share: row.4, size: row.5,
                                density: .compact, reservesSlot: false)
                        }
                    }
                    .padding(WholeMetrics.edgeInset)
                    .frame(width: PanelGrid.width)
                    .wholeSurface(.panel, in: theme.shape(.panel))
                }
                Specimen(
                    "NetworkAppsList, the Network's Apps view, its five rows' place always held: by traffic both ways "
                        + "(download blue, upload purple in each bar), finding (PendingDots), none, unreadable"
                ) {
                    HStack(alignment: .top, spacing: 20) {
                        VStack(spacing: 20) {
                            NetworkAppsList(apps: GalleryNetwork.apps)
                            NetworkAppsList(apps: .baseline)
                        }
                        VStack(spacing: 20) {
                            NetworkAppsList(apps: .apps([]))
                            NetworkAppsList(apps: .unavailable)
                        }
                    }
                    .frame(width: 2 * PanelGrid.width + 20)
                    .padding(.vertical, WholeMetrics.edgeInset)
                    .wholeSurface(.panel, in: theme.shape(.panel))
                }
            }
        }

        private func sizeRows(_ rows: [(RowIcon, String, String?, Bool, Double, String, Bool)]) -> some View {
            HStack(alignment: .top, spacing: 0) {
                Specimen("SizeRow · ShareSegments (blue selection, no outline; error note in errorText)") {
                    VStack(spacing: WholeMetrics.rowGap) {
                        ForEach(rows.indices, id: \.self) { index in
                            let row = rows[index]
                            SizeRow(
                                icon: row.0, name: row.1, note: row.2, noteIsError: row.3, share: row.4, size: row.5,
                                opens: row.6, selected: index == 1, focused: index == 1)
                        }
                    }
                    .frame(width: 480)
                }
                Spacer(minLength: 24)
                diskDetails
            }
        }

        /// The live detail layout with debug scan data. Copy the browser to show each state without changing the scan shown by the other specimens.
        @ViewBuilder private var diskDetails: some View {
            let disk = GalleryDisk.model("disk")
            if let root = disk.browser, let users = root.rows.first(where: { $0.name == "Users" }) {
                let (selected, opened) = {
                    var selected = root
                    selected.select(users.id)
                    var opened = root
                    opened.open(users.id)
                    return (selected, opened)
                }()
                Specimen("Disk detail: selection, startup disk and opened folder") {
                    VStack(alignment: .leading, spacing: WholeMetrics.blockGap) {
                        DiskDetail(disk: disk, browser: selected, state: GalleryWindow.state)
                        DiskDetail(disk: disk, browser: root, state: GalleryWindow.state)
                        DiskDetail(disk: disk, browser: opened, state: GalleryWindow.state)
                    }
                    .frame(width: 260)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }

        private var states: some View {
            VStack(alignment: .leading, spacing: 28) {
                Specimen("Banner: warning with its action, error, info; wrapping text reflows without glyph animation")
                {
                    VStack(spacing: 8) {
                        Banner(
                            kind: .warning, message: "Whole can’t read Mail and Safari.",
                            detail: "They’re left out until they’re on in Full Disk Access."
                        ) {
                            Button("Allow…") {}.buttonStyle(.capsule(.secondary))
                        }
                        Banner(
                            kind: .error, message: "The last scan couldn’t finish.",
                            detail: "Whole couldn’t read the folder. This is the scan from before.")
                        Banner(kind: .info, message: "12 GB is in iCloud only and isn’t downloaded to scan it.")
                    }
                    .frame(width: 600)
                }
                Specimen(
                    "WindowSectionHeader: title and status on the left, actions centered on the right (done, scanning)"
                ) {
                    VStack(spacing: 0) {
                        WindowSectionHeader(title: WindowSection.disk.title) {
                            Text("Scanned at 14:32").monospacedDigit()
                        } actions: {
                            Button {
                            } label: {
                                Image(systemName: DiskView.sunburst.symbol)
                            }
                            .buttonStyle(.capsule(.secondary, iconOnly: true))
                            Button("Rescan") {}.buttonStyle(.capsule(.secondary))
                        }
                        WindowSectionHeader(title: WindowSection.disk.title) {
                            Text("Scanning…")
                        } actions: {
                            Button("Stop") {}.buttonStyle(.capsule(.secondary))
                        }
                    }
                    .environment(\.windowColumn, WindowColumn(width: 600))
                    .frame(width: 600)
                    .specimenFrame()
                }
                Specimen("WindowBar with Quick Clean and the compact primary agent button") {
                    PageBar(state: GalleryWindow.demo)
                        .environment(\.windowColumn, WindowColumn(width: 760))
                        .frame(width: 760, height: 90, alignment: .bottom)
                        .specimenFrame()
                }
                Specimen("ToolCard: at rest, with a fact, and failed") {
                    HStack(spacing: AppearanceGrid.gap) {
                        ToolCard(
                            symbol: QuickCapture.symbol, title: "Quick Capture", detail: "Copy text from the screen"
                        ) {
                            CardShortcut(keys: CaptureShortcut.default.keys())
                        } action: {
                            Button("Try") {}
                        }
                        ToolCard(
                            symbol: "gauge.with.dots.needle.50percent", title: "Speed Test", detail: "Offline",
                            failed: true
                        ) {
                            EmptyView()
                        } action: {
                            Button("Test") {}
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: 440)
                }
                Specimen(
                    "SettingRow: a setting in a quiet box (Settings' Open at Login), and PermissionRow built on it"
                ) {
                    VStack(spacing: 8) {
                        SettingRow(symbol: "power", title: "Open at Login") {
                            Text("Set in System Settings, under General › Login Items & Extensions.")
                                .foregroundStyle(.secondary)
                        } action: {
                            Button("Open Login Items…") {}.buttonStyle(.capsule(.secondary)).fixedSize()
                        }
                        FullDiskAccessRow(status: .granted) {}
                    }
                    .frame(width: WindowGrid(width: 640).column)
                }
                Specimen("SettingsCard: Settings' rows in one box, split by hairlines, without their symbols") {
                    SettingsCard {
                        SettingRow(symbol: "power", title: "Open at Login") {
                            Text("Set in System Settings, under General › Login Items & Extensions.")
                                .foregroundStyle(.secondary)
                        } action: {
                            Button("Open Login Items…") {}.buttonStyle(.capsule(.secondary)).fixedSize()
                        }
                        FullDiskAccessRow(status: .granted) {}
                    }
                    .frame(width: WindowGrid.maxColumn)
                }
                Specimen(
                    "AppearanceModePicker on the window on its wallpaper; CornerAppearancePicker (one card) and "
                        + "SurfaceAppearancePicker (one disc)"
                ) {
                    VStack(alignment: .leading, spacing: 20) {
                        AppearanceModePicker()
                        CornerAppearancePicker()
                        SurfaceAppearancePicker()
                    }
                    .frame(width: WindowGrid(width: 640).column)
                }
                Specimen("SurfaceStyle: Liquid Glass and Classic side by side (capsule, segmented control, window bar)")
                {
                    SurfaceStyleSpecimen()
                }
                HStack(alignment: .top, spacing: 24) {
                    Specimen("ContentUnavailableView (SwiftUI’s own)") {
                        ContentUnavailableView {
                            Label {
                                Text("No Scan Yet").font(WholeType.headline)
                            } icon: {
                                Image(systemName: "internaldrive")
                            }
                        } description: {
                            Text("See what takes the most space on Macintosh HD, folder by folder.").font(
                                WholeType.body)
                        } actions: {
                            Button("Scan Macintosh HD") {}.buttonStyle(.capsule(.primary))
                        }
                        .frame(width: 320, height: 260)
                        .specimenFrame()
                    }
                    Specimen("ContentUnavailableView, a failed scan") {
                        ContentUnavailableView {
                            Label {
                                Text("Couldn’t Scan").font(WholeType.headline)
                            } icon: {
                                Image(systemName: "exclamationmark.circle")
                            }
                        } description: {
                            Text("Whole couldn’t read the folder.").font(WholeType.body)
                        } actions: {
                            Button("Scan Macintosh HD") {}.buttonStyle(.capsule(.primary))
                        }
                        .frame(width: 320, height: 260)
                        .specimenFrame()
                    }
                    Specimen(
                        "Reduce Motion (Settings > Appearance): off is Full, on is Reduced. Compare pending dots, controls, list selection, charts and toast"
                    ) {
                        AppearanceCard("Color Scheme") { AppearanceModePicker() }
                        SettingsCard { ReduceMotionRow() }
                        RowHeader(title: "Pending", stats: [.loading])
                    }
                    Specimen("Toast") {
                        ToastDemo()
                            .frame(width: 320, height: 260)
                            .specimenFrame()
                    }
                }
            }
        }
    }

    extension GalleryView {
        private var sunburst: some View {
            VStack(alignment: .leading, spacing: 28) {
                Specimen(
                    "Sunburst: the startup disk with a selected first-ring arc (hover, click, double-click)"
                ) {
                    SunburstSpecimen()
                }
                Specimen("Sunburst: Users with a selected outer arc (click the middle to go back)") {
                    SunburstSpecimen(center: 1)
                }
                Specimen("The Disk header's view switch: an icon-only secondary capsule, the other view's symbol") {
                    HStack(spacing: WholeMetrics.boxGap) {
                        Button {
                        } label: {
                            Image(systemName: DiskView.sunburst.symbol)
                        }
                        .buttonStyle(.capsule(.secondary, iconOnly: true))
                        Button {
                        } label: {
                            Image(systemName: DiskView.list.symbol)
                        }
                        .buttonStyle(.capsule(.secondary, iconOnly: true))
                        Button("Rescan") {}.buttonStyle(.capsule(.secondary))
                    }
                }
            }
        }

        fileprivate var onboarding: some View {
            let statuses: [(String, FullDiskAccessStatus)] = [
                ("checking", .checking), ("denied", .denied), ("partial", .partial(missing: ["Mail", "Safari"])),
                ("unknown", .unknown), ("granted", .granted),
            ]
            return VStack(alignment: .leading, spacing: 28) {
                Specimen("AppIconTile") {
                    AppIconTile(icon: NSApp.applicationIconImage)
                }
                Specimen("PageDots: six pages and four, the pill on the current one") {
                    HStack(spacing: 40) {
                        PageDots(count: 6, current: 0)
                        PageDots(count: 6, current: 3)
                        PageDots(count: 4, current: 1)
                    }
                }
                Specimen("ToolChoices · AppearanceChoices, in OnboardingCards") {
                    VStack(spacing: 12) {
                        OnboardingCards {
                            ToolChoices(
                                preferences: GalleryOnboarding.tools, model: GalleryOnboarding.model(.tools))
                        }
                        OnboardingCards { AppearanceChoices() }
                    }
                    .frame(width: WholeMetrics.onboardingColumn)
                }
                Specimen("ProtectedFoldersPicture: locked, measured") {
                    HStack(spacing: 8) {
                        ProtectedFoldersPicture(measured: false)
                        ProtectedFoldersPicture(measured: true)
                    }
                    .frame(width: 2 * WholeMetrics.onboardingPicture, height: 260)
                }
                Specimen("Permission grant: hint and action fade together, click again to interrupt") {
                    PermissionGrantSpecimen()
                }
                Specimen("PermissionRow, as FullDiskAccessRow: checking, denied, partial, unknown, granted") {
                    VStack(spacing: 8) {
                        ForEach(statuses.indices, id: \.self) { index in
                            FullDiskAccessRow(status: statuses[index].1) {}
                        }
                    }
                    .frame(width: WholeMetrics.onboardingColumn)
                }
                Specimen("FullDiskAccessBanner (the Disk section): denied, partial") {
                    VStack(spacing: 8) {
                        FullDiskAccessBanner(status: .denied) {}
                        FullDiskAccessBanner(status: .partial(missing: ["Mail", "Safari"])) {}
                    }
                    .frame(width: 600)
                }
                Specimen("AppTile · GuideCard on glass, as it sits over System Settings") {
                    GuideCard(instruction: "Drag \(AppIdentity.name) into the Full Disk Access list above") {
                    } tile: {
                        AppTile(icon: AppIdentity.icon, name: AppIdentity.name)
                    }
                    .frame(width: GuideCard<EmptyView>.width)
                    .wholeSurface(.panel, in: .rect(cornerRadius: GuideCard<EmptyView>.radius))
                    GuideCard(
                        instruction: PermissionGuide.Pane.lidHelper.instruction,
                        detail: PermissionGuide.Pane.lidHelper.detail
                    ) {
                    } tile: {
                        AppTile(icon: AppIdentity.icon, name: AppIdentity.name, hint: .turnOn)
                    }
                    .frame(width: GuideCard<EmptyView>.width)
                    .wholeSurface(.panel, in: .rect(cornerRadius: GuideCard<EmptyView>.radius))
                    // Around an off switch, as in Settings' list.
                    SwitchRing()
                        .background {
                            Capsule().fill(WholeColors.track)
                                .frame(width: SettingsRows.switchSize.width, height: SettingsRows.switchSize.height)
                        }
                        .frame(
                            width: SettingsRows.switchSize.width + 2 * SwitchRing.margin,
                            height: SettingsRows.switchSize.height + 2 * SwitchRing.margin)
                }
                Specimen("OnboardingView, live: its buttons move between the pages (onboardingPage)") {
                    OnboardingView(model: GalleryOnboarding.live)
                        .frame(
                            width: WholeMetrics.onboardingWindow.width, height: WholeMetrics.onboardingWindow.height
                        )
                        .specimenFrame()
                }
                Specimen("OnboardingView, each page at the window's size (still)") {
                    VStack(alignment: .leading, spacing: 20) {
                        ForEach(OnboardingStep.allCases, id: \.self) { step in
                            OnboardingView(model: GalleryOnboarding.model(step))
                                .frame(
                                    width: WholeMetrics.onboardingWindow.width,
                                    height: WholeMetrics.onboardingWindow.height
                                )
                                .specimenFrame()
                        }
                    }
                }
            }
        }
    }

    /// Disk analyzers for the drawer's specimens, made once: a finished scan by hand, none, one that never moves, and
    /// one that never moves over a finished one.
    private struct GalleryDiskPage: View {
        let clean: CleanSummaryModel
        @State private var state: WindowState?

        var body: some View {
            Group {
                if let state {
                    DiskWindowSection(state: state)
                        .overlay(alignment: .bottom) { PageBar(state: state) }
                } else {
                    Color.clear
                }
            }
            .environment(\.windowColumn, WindowColumn(width: 760))
            .frame(width: 760, height: 520)
            .onAppear {
                state = state ?? GalleryWindow.make(clean, disk: GalleryDisk.model("disk"))
            }
        }
    }

    private enum GalleryDisk {
        static let modes = ["disk", "none", "scanning", "rescanning"]

        /// `~/Library`'s mix: mostly apps' data, then Developer, and some System.
        static let libraryMix: DiskCategoryTotals = {
            var mix = DiskCategoryTotals()
            mix[.apps] = 50
            mix[.developer] = 35
            mix[.system] = 15
            return mix
        }()

        private static var models: [String: DiskAnalyzerModel] = [:]

        static func model(_ mode: String) -> DiskAnalyzerModel {
            if let model = models[mode] { return model }
            let model = DiskAnalyzerModel()
            if mode != "none" { DiskDebugScan.start(in: model, mode: mode) }
            models[mode] = model
            return model
        }
    }

    /// Reversible without changing any real permission or opening System Settings.
    private struct PermissionGrantSpecimen: View {
        @State private var granted = false

        var body: some View {
            VStack(alignment: .leading, spacing: WholeMetrics.boxGap) {
                Button(granted ? "Reset grant" : "Simulate grant") { granted.toggle() }
                    .buttonStyle(.capsule(.secondary))
                FullDiskAccessRow(status: granted ? .granted : .denied) { granted = true }
            }
            .frame(width: WholeMetrics.onboardingColumn)
        }
    }

    /// Onboarding models on each page, with access denied (granted on "You're set").
    private enum GalleryOnboarding {
        static func model(_ step: OnboardingStep) -> OnboardingModel {
            var flow = OnboardingFlow(startingAt: step)
            flow.update(FullDiskAccessReport(fullDiskAccess: step == .done ? .granted : .denied, roots: []))
            flow.update(step == .done ? LidAccess.allowed : .needsApproval)
            return OnboardingModel(flow: flow, capture: capture)
        }

        /// Throwaway preferences: the shortcut is never registered.
        static let capture = QuickCapture(defaults: AppDelegate.scratchDefaults(name: "dev.whole.debug.capture"))
        static let tools = MenuBarSettingsModel(defaults: AppDelegate.scratchDefaults(name: "dev.whole.debug.tools"))

        private static var liveModel: OnboardingModel?

        /// One model whose buttons move it, made once: Get Started, Back, Skip for Now and Continue go between the pages
        /// (Allow does nothing here), and the last Continue goes back to the start.
        static var live: OnboardingModel {
            if let liveModel { return liveModel }
            let model = model(.welcome)
            model.primary = { [weak model] in
                guard let model else { return }
                if model.flow.isLastStep {
                    model.flow = self.model(.welcome).flow
                } else {
                    _ = model.flow.advance()
                }
            }
            model.back = { [weak model] in model?.flow.back() }
            model.skip = { [weak model] in model?.flow.skip() }
            liveModel = model
            return model
        }
    }

    extension GalleryView {
        /// Quick capture: the overlay mid-drag, the toast in each state on the panel's glass, the shortcut recorder and
        /// the Settings group.
        fileprivate var capture: some View {
            let copied = CaptureResult(
                document: CaptureDocument(blocks: [
                    .heading(level: 1, text: "Quick capture"),
                    .paragraph("Quick capture reads the text you select and copies it, keeping its structure."),
                ]))
            var markdown = copied
            markdown.toggle()
            let list = CaptureResult(
                document: CaptureDocument(blocks: [
                    .list(.init(ordered: false, items: [.init(text: "Copy the selection", marker: "-")]))
                ]))
            let toasts: [(String, CaptureToastContent)] = [
                ("copied as text, structure available", .copied(copied)), ("copied as Markdown", .copied(markdown)),
                ("list, same text and Markdown", .copied(list)),
                ("fallback text, no button", .copied(CaptureResult(text: "Two lines\nwithout structure"))),
                ("copied, one line", .copied(CaptureResult(text: "One line, no button"))),
                ("from the menu bar's popover, with the shortcut", .copied(copied)),
                ("reading, when it takes a moment", .reading), ("no text", .noText),
                ("Screen Recording not allowed", .needsPermission), ("failed", .failed),
            ]
            return VStack(alignment: .leading, spacing: 28) {
                Specimen("CaptureOverlayView: the dim, and a selection cut out of it mid-drag") {
                    ZStack {
                        VStack(alignment: .leading, spacing: WholeMetrics.lineGap) {
                            Text("Whole: Design").font(WholeType.headline)
                            Text("Quick capture reads the text you select and copies it.").font(WholeType.body)
                            Text("~/Documents/whole/docs/design/README.md").font(WholeType.caption)
                        }
                        .padding(WholeMetrics.inset)
                        .frame(width: 520, height: 160, alignment: .topLeading)
                        .background(.background)
                        GalleryOverlay(selection: CGRect(x: 8, y: 84, width: 400, height: 40))
                    }
                    .frame(width: 520, height: 160)
                    .clipShape(theme.shape(.card))
                }
                Specimen(
                    "CaptureToastView, on its surface (the panel draws it: one line is a capsule with capsule controls, otherwise the panel's corners)"
                ) {
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(toasts, id: \.0) { name, content in
                            HStack(spacing: 16) {
                                let model = CaptureToastModel(
                                    content,
                                    hint: name.hasPrefix("from the menu") ? CaptureShortcut.default.keys() : nil)
                                CaptureToastView(model: model)
                                    .wholeSurface(
                                        .panel,
                                        // The panel's shape, as `CaptureToastController` sets it for this theme.
                                        in: WholeShape(
                                            radius: theme.corners.panel,
                                            capsule: !model.hasDetail && theme.corners.isCapsuleControls))
                                Text(mono: name, WholeType.Mono.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Specimen("ShortcutRecorder: the shortcut, recording with nothing held, recording with ⌃⇧ held") {
                    HStack(spacing: 20) {
                        ShortcutRecorder(keys: CaptureShortcut.default.keys(), recording: false, held: []) {}
                        ShortcutRecorder(keys: CaptureShortcut.default.keys(), recording: true, held: []) {}
                        ShortcutRecorder(keys: CaptureShortcut.default.keys(), recording: true, held: ["⌃", "⇧"]) {}
                    }
                }
                Specimen("Tool guides, time presets and custom duration") {
                    VStack(spacing: AppearanceGrid.gap) {
                        ToolGuide(network: true)
                        ToolGuide(network: false)
                        AwakePresetEditor(awake: GalleryWindow.state.awake)
                        AwakeCustomDuration(
                            minutes: customMinutes, draft: $customDraft, ruler: customRuler,
                            change: { customMinutes = $0 },
                            cancel: { customMinutes = 90 }
                        ).frame(
                            width: PanelGrid.width - PanelGrid.cardWidth - PanelGrid.cardGap - 2 * PanelGrid.surface - 2
                                * PanelGrid.surfacePadding)
                        AwakeTimePicker(minutes: customMinutes) { customMinutes = $0 }.frame(width: 240)
                    }.frame(width: WindowGrid(width: 720).column)
                }
                Specimen("QuickCaptureSteps and QuickCaptureSettingsGroup, its add-on page (never registered here)") {
                    VStack(alignment: .leading, spacing: 20) {
                        QuickCaptureSteps(capture: GalleryWindow.state.capture)
                        QuickCaptureSettingsGroup(capture: GalleryWindow.state.capture)
                    }
                    .frame(width: WindowGrid(width: 640).column)
                }
            }
        }
    }

    /// The capture overlay's view with a selection, as it looks mid-drag.
    private struct GalleryOverlay: NSViewRepresentable {
        let selection: CGRect

        func makeNSView(context: Context) -> CaptureOverlayView {
            CaptureOverlayView(frame: NSRect(x: 0, y: 0, width: 520, height: 160))
        }

        func updateNSView(_ view: CaptureOverlayView, context: Context) {
            view.show(selection: selection)
        }
    }

    /// Window states over made-up data.
    private enum GalleryWindow {
        static let state = make(CleanSummaryModel.debug("fresh"))
        static let demo = make(CleanSummaryModel.debugQuickClean("demo6"))

        static func make(_ clean: CleanSummaryModel, disk: DiskAnalyzerModel = DiskAnalyzerModel()) -> WindowState {
            WindowState(
                disk: disk, clean: clean,
                capture: QuickCapture(defaults: AppDelegate.scratchDefaults(name: "dev.whole.debug.capture")),
                network: NetworkModel(pinned: .init()), awake: AwakeModel.debug("off"))
        }
    }

    /// The disk's sunburst on the debug scan of the startup disk (`DiskDebugScan`), live: hover an arc, click to select,
    /// double-click to open, click the middle to go up.
    private struct SunburstSpecimen: View {
        let browser: DiskBrowser
        @State private var center = 0
        @State private var selection: Int?

        init(center: Int = 0) {
            let browser = DiskBrowser(result: DiskDebugScan.result("disk"), home: userHomeDirectory())
            self.browser = browser
            let layout = DiskSunburst(tree: browser.result.tree, categories: browser.categories, center: center)
            _center = State(initialValue: center)
            _selection = State(initialValue: layout.ring(center == 0 ? 1 : 2).compactMap(\.folder).first)
        }

        var body: some View {
            let tree = browser.result.tree
            let layout = DiskSunburst(tree: tree, categories: browser.categories, center: center)
            Sunburst(
                layout: layout, name: center == 0 ? "Macintosh HD" : tree.folders[center].name, selection: selection,
                canGoUp: center != 0, select: { selection = $0 },
                open: {
                    center = $0
                    selection = nil
                },
                up: {
                    center = tree.folders[center].parent ?? 0
                    selection = nil
                }
            )
            .environment(\.diskCategoryRanking, DiskCategoryRanking(browser.categories.rootTotals))
            .frame(width: 420, height: 420)
        }
    }

    /// A card to hover, to see the one hover motion (`HighlightFill`, `WholeMotion.hover`).
    private struct HoverDemo: View {
        @Environment(\.wholeTheme) private var theme
        @State private var hovered = false

        var body: some View {
            Text("hover me")
                .font(WholeType.label)
                .frame(width: 96, height: 64)
                .background(
                    HighlightFill(
                        theme.shape(.card),
                        fill: WholeFill.highlight(selected: false, hovered: hovered))
                )
                .pointerOver { hovered = $0 }
        }
    }

    /// A toast shown on appear and on each click, to see it come and go.
    private struct ToastDemo: View {
        @State private var toast: Toast?

        var body: some View {
            Button("Copy Path") { toast = Toast(symbol: "checkmark.circle", message: "Path copied") }
                .buttonStyle(.capsule(.secondary))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .toast($toast)
                .onAppear { toast = Toast(symbol: "checkmark.circle", message: "Path copied") }
        }
    }

    /// A primitive with its name above it.
    private struct Specimen<Content: View>: View {
        let name: String
        @ViewBuilder let content: Content

        init(_ name: String, @ViewBuilder content: () -> Content) {
            self.name = name
            self.content = content()
        }

        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                Text(mono: name, WholeType.Mono.caption).foregroundStyle(.secondary)
                content
            }
        }
    }

    extension View {
        /// The outline around a specimen that has no surface of its own (a window's content): a hairline in the cards'
        /// corners.
        fileprivate func specimenFrame() -> some View {
            modifier(SpecimenFrame())
        }
    }

    private struct SpecimenFrame: ViewModifier {
        @Environment(\.wholeTheme) private var theme
        func body(content: Content) -> some View {
            content.overlay(
                theme.shape(.card).strokeBorder(WholeColors.hairline, lineWidth: WholeMetrics.hairlineWidth))
        }
    }

    /// The gauge's colors along its arc, from 0 to 1.
    private struct GaugeArc: View {
        var ramp = WholeColors.Ramp.heat

        var body: some View {
            HStack(spacing: 2) {
                ForEach(0..<40, id: \.self) { index in
                    Capsule()
                        .fill(ramp.color(at: Double(index) / 39))
                        .frame(width: 8, height: 24)
                }
            }
        }
    }

    /// Every kind of control with Whole's focus ring, the one picked (`-WholeDebugGalleryFocus`, 0 by default) focused
    /// as the page opens: a primary and a secondary capsule, an inline Back, a quiet crumb.
    private struct FocusRingSpecimen: View {
        @FocusState private var focus: Int?

        var body: some View {
            HStack(spacing: 16) {
                Button("Scan Macintosh HD") {}.buttonStyle(.capsule(.primary)).focused($focus, equals: 0)
                Button("Rescan") {}.buttonStyle(.capsule(.secondary)).focused($focus, equals: 1)
                Button {
                } label: {
                    Image(systemName: "chevron.left").font(WholeType.chevron)
                        .frame(width: Breadcrumbs.backSize.width, height: Breadcrumbs.backSize.height)
                }
                .buttonStyle(.inline)
                .focused($focus, equals: 2)
                Button("Library") {}.buttonStyle(.inlineQuiet).font(WholeType.body).focused($focus, equals: 3)
            }
            .onAppear {
                focus = UserDefaults.standard.integer(forKey: "WholeDebugGalleryFocus")
            }
        }
    }

    /// The Gallery's switcher, with a selection of its own.
    private struct GallerySwitcher: View {
        @State private var section = PopoverSection.network

        var body: some View { PopoverHeader(section: $section) }
    }

    private struct QuietSegmentsSpecimen: View {
        @State private var fixed = DetailMode.trend

        var body: some View {
            VStack(alignment: .leading, spacing: WholeMetrics.sectionGap) {
                SegmentedControl(
                    items: [.init(value: .trend, title: "Trend"), .init(value: .apps, title: "Apps")],
                    selection: $fixed, label: "Fixed view", equalWidths: true
                )
                .frame(width: PanelGrid.width / 2)
                DetailHeaderSpecimen()
            }
        }
    }

    /// Inspect the synchronized readings and both modes without a running sampler.
    private struct DetailHeaderSpecimen: View {
        @State private var mode = DetailMode.trend

        var body: some View {
            VStack(spacing: 0) {
                Divider()
                DetailHeader(
                    title: mode == .apps ? "Using the most CPU" : "CPU activity",
                    tip: mode == .apps ? ConsumerResource.cpu.drawerTip : nil,
                    mode: $mode
                )
                // A fixed three minutes of readings, or an app row.
                Group {
                    if mode == .apps {
                        RowHeader(title: "Safari", stats: [.init("38%")])
                    } else {
                        TrendPlots(
                            series: [
                                TrendSeries(title: "Load", unit: .percent, history: MonitorHistory()),
                                TrendSeries(title: "Temperature", unit: .celsius, history: MonitorHistory()),
                            ], example: true)
                    }
                }
                .padding(.horizontal, PanelGrid.content)
                .padding(.bottom, PanelGrid.sectionPadding)
            }
        }
    }

    /// Sample data for the Gallery and the hidden panel, available only in Debug.
    enum ChartSample {
        static let enabled = UserDefaults.standard.bool(forKey: "WholeDebugChartSample")
    }

    extension TrendSeries {
        func sampled(at now: ContinuousClock.Instant) -> TrendSeries {
            let count = 61
            func noise(_ index: Int) -> Double {
                let x = sin(Double(index) * 12.9898 + Double(title.count)) * 43758.5453
                return x - x.rounded(.down)
            }
            let bursts: [Int: Double]
            let quiet: (Double, Double)
            switch title {
            case "Download":
                bursts = [4: 320e3, 26: 380e3, 36: 1.02e6, 37: 0.5e6, 41: 1.2e6, 53: 1.1e6, 52: 480e3, 60: 84e3]
                quiet = (40e3, 130e3)
            case "Upload":
                bursts = [26: 20e6, 27: 6e6, 36: 0.9e6, 60: 41e3]
                quiet = (15e3, 60e3)
            case "Temperature":
                bursts = [:]
                quiet = (50, 52)
            case "Used":
                bursts = [:]
                quiet = (0.66, 0.68)
            default:
                bursts = [14: 0.46, 15: 0.62, 16: 0.4, 38: 0.55, 39: 0.83, 40: 0.71, 41: 0.44]
                quiet = (0.1, 0.24)
            }
            var history = MonitorHistory(capacity: count)
            for index in 0..<count {
                var value = bursts[index] ?? quiet.0 + noise(index) * (quiet.1 - quiet.0)
                if title == "Temperature" {
                    for (start, rise) in [(14, 8.0), (38, 13.0)] where index >= start {
                        let age = Double(index - start)
                        value += rise * (1 - exp(-age / 1.5)) * exp(-age / 9)
                    }
                }
                history.append(value, at: now - .seconds(3) * (count - 1 - index))
            }
            return TrendSeries(title: title, unit: unit, history: history, tint: tint)
        }
    }

    /// The still debug panel's reads (`-WholeDebugPopoverSwitch` with `-WholeDebugPanelSection`), Debug only: that
    /// harness runs without the app, so without its clock (`AppDelegate`), and reads as the app does with the Network
    /// section showing: every second for the network, every 3 s for the rest, the apps while a chart is open, through
    /// the same `MonitorState` gate and `MonitorSampler`, on a utility queue.
    @MainActor final class GalleryClock {
        private let model: MonitorModel
        private let sampler = MonitorSampler()
        private let queue = DispatchQueue(label: "dev.whole.gallery.clock", qos: .utility)
        private var cpu = CPULoadSensor()
        private var timer: Timer?

        init(model: MonitorModel) { self.model = model }

        func start() {
            model.state.beginDetail()
            model.state.beginTrend(.network)
            tick()
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
        }

        func apps(_ open: Bool) {
            guard open else { return model.state.endApps() }
            model.state.beginApps()
            if let ticket = model.state.beginRead() { read(ticket) }
        }

        private func tick() {
            let cadence = SamplingCadence(focused: .seconds(1), base: .seconds(3))
            guard let ticket = model.state.beginTick(cadence: cadence, readCPU: { cpu.sample() }) else { return }
            read(ticket)
        }

        /// `-WholeDebugNetworkApps pinned`: a chart's drawer lists the Gallery's apps (`GalleryNetwork.apps`) instead of
        /// this Mac's, for screenshots that show no one's own apps.
        private static let pinsApps = UserDefaults.standard.string(forKey: "WholeDebugNetworkApps") == "pinned"

        private func read(_ ticket: MonitorTicket) {
            let sampler = sampler
            queue.async {
                var readings = sampler.sample(ticket.request)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        if Self.pinsApps, readings.apps != nil {
                            readings.apps = GalleryNetwork.apps(rankedBy: ticket.request.appsRanking)
                        }
                        guard let next = self.model.state.finish(ticket, readings: readings) else { return }
                        self.read(next)
                    }
                }
            }
        }
    }

    @MainActor enum GalleryAwake {
        static let off = AwakeModel.debug("off")

        /// Off, 1 h 24 min of 2 h left, 42 min of 1 h, 40 s of 15 min, until stopped.
        static let gauges: [KeepAwakeCoordinator.Session?] = {
            let now = Date.now
            func left(_ seconds: TimeInterval, of minutes: Int) -> KeepAwakeCoordinator.Session {
                let end = now + seconds
                return .init(
                    startedAt: end - TimeInterval(minutes * 60), endsAt: end, duration: .minutes(minutes),
                    lidClosed: false)
            }
            return [
                nil, left(84 * 60, of: 120), left(42 * 60, of: 60), left(40, of: 15),
                .init(startedAt: now - 600, endsAt: nil, duration: .indefinitely, lidClosed: false),
            ]
        }()
    }

    /// A `ChoiceGrid` that keeps its own selection (5 presets + Custom in a 3×2 grid).
    private struct GalleryChoices: View {
        private enum Choice: Hashable {
            case preset(AwakeDuration)
            case custom
        }
        @State private var selection = Choice.preset(.standard)

        var body: some View {
            ChoiceGrid(
                items: AwakeDuration.presets.map {
                    .init(value: Choice.preset($0), title: $0.title, symbol: $0 == .indefinitely ? "infinity" : nil)
                } + [.init(value: .custom, title: "Custom", symbol: nil)],
                columns: 3, selection: selection, label: "Keep awake for", onSelect: { selection = $0 })
        }
    }

    /// `SwitchRow`s that switch.
    private struct GallerySwitchRows: View {
        @State private var first = false
        @State private var second = true
        @State private var third = true

        var body: some View {
            VStack(spacing: 0) {
                SwitchRow(symbol: "laptopcomputer", title: "Stay awake with the lid closed", isOn: $first) {
                    Text("Closing the lid sleeps the Mac.")
                }
                Divider()
                SwitchRow(symbol: "laptopcomputer", title: "Stay awake with the lid closed", isOn: $second) {
                    Text("Lid hold on. Display idle sleep blocked.")
                }
                Divider()
                SwitchRow(symbol: "laptopcomputer", title: "Stay awake with the lid closed", isOn: $third) {
                    VStack(alignment: .leading, spacing: WholeMetrics.lineGap) {
                        Text("Allow Whole in Login Items.")
                            .foregroundStyle(WholeColors.warningText)
                        Button("Open Settings…") {}
                            .buttonStyle(.inline)
                            .padding(.horizontal, -InlineButtonStyle.padding.width)
                            .padding(.vertical, -InlineButtonStyle.padding.height)
                    }
                }
            }
        }
    }

    /// Speed test models for the Gallery, each pinned to one state (`NetworkModel(pinned:)`): no real test runs behind
    /// them. `model` is the one the Gallery's popover and `-WholeDebugPopoverSwitch` show: a last result, or the state
    /// `-WholeDebugSpeedTest none|starting|running|uploading|stopping|stopped|failed|finishing|done` names, or
    /// `simulate`, a made-up test played over and over (download, then upload, then its result) to watch the gauge.
    @MainActor enum GalleryNetwork {
        static let result = SpeedTestResult(
            testedAt: Date().addingTimeInterval(-120), durationMs: 15_812, downloadBitsPerSecond: 350_412_000,
            uploadBitsPerSecond: 196_240_000, idleLatencyMs: 26.4, interface: "en0")

        static let states = ["none", "starting", "running", "uploading", "done"]

        static let model = model(UserDefaults.standard.string(forKey: "WholeDebugSpeedTest") ?? "done")

        static func model(_ state: String) -> NetworkModel {
            let model = NetworkModel(pinned: snapshot(state))
            if state == "simulate" { simulate(model) }
            return model
        }

        /// Plays a made-up test on `model`, every 0.25 s: starting for a second, the download climbing to 350 Mbps
        /// over 6 s, the upload to 196 Mbps over 6 s, then 4 s at rest with its result.
        private static func simulate(_ model: NetworkModel) {
            var step = 0
            Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in
                MainActor.assumeIsolated {
                    step = (step + 1) % 68
                    let rise = { (to: Double, at: Int) in Int64(to * (1 - pow(0.8, Double(at)))) }
                    let snapshot: SpeedTestCoordinator.Snapshot =
                        switch step {
                        case 0..<4: .init(progress: .starting, last: result)
                        case 4..<28:
                            .init(
                                progress: .init(phase: .download, downloadBitsPerSecond: rise(350e6, step - 3)),
                                last: result)
                        case 28..<52:
                            .init(
                                progress: .init(
                                    phase: .upload, downloadBitsPerSecond: rise(350e6, 24),
                                    uploadBitsPerSecond: rise(196e6, step - 27)),
                                last: result)
                        default:
                            .init(
                                last: .init(
                                    testedAt: Date(), durationMs: 15_812, downloadBitsPerSecond: rise(350e6, 24),
                                    uploadBitsPerSecond: rise(196e6, 24), idleLatencyMs: 26.4, interface: "en0"))
                        }
                    model.show(snapshot)
                }
            }
        }

        static func snapshot(_ state: String) -> SpeedTestCoordinator.Snapshot {
            switch state {
            case "none": .init()
            case "starting": .init(progress: .starting, last: result)
            case "running":
                .init(progress: SpeedTestProgress(phase: .download, downloadBitsPerSecond: 512_300_000), last: result)
            case "uploading":
                .init(
                    progress: SpeedTestProgress(
                        phase: .upload, downloadBitsPerSecond: 512_300_000, uploadBitsPerSecond: 74_600_000),
                    last: result)
            case "stopping": .init(last: result, failure: .stopped, stopping: true)
            case "stopped": .init(last: result, failure: .stopped)
            case "failed": .init(last: result, failure: .failed(.noResult))
            case "finishing":
                .init(last: result, failure: .failed(.timedOut(seconds: 25)), finishing: true)
            default: .init(last: result)
            }
        }

        /// `apps`, busiest first in `direction`, as the sensor ranks them.
        static func apps(rankedBy direction: NetworkDirection?) -> NetworkAppsReading {
            guard case .apps(let apps) = apps else { return apps }
            return .apps(apps.sorted { $0.rate(direction) > $1.rate(direction) })
        }

        /// Apps as a chart's drawer lists them.
        static let apps = NetworkAppsReading.apps([
            NetworkAppUsage(path: "/Applications/Safari.app", name: "Safari", download: 38_200_000, upload: 1_900_000),
            NetworkAppUsage(path: "/Applications/Xcode.app", name: "Xcode", download: 21_000_000, upload: 400_000),
            NetworkAppUsage(
                path: "/System/Applications/Mail.app", name: "Mail", download: 4_100_000, upload: 3_200_000),
            NetworkAppUsage(
                path: "/System/Applications/Music.app", name: "Music", download: 1_200_000, upload: 60_000),
            NetworkAppUsage(path: "/usr/bin/ssh", name: "ssh", download: 300_000, upload: 900_000),
        ])
    }

    /// Side-by-side comparison of Liquid Glass and Classic surfaces on a capsule button, a segmented control and the
    /// window's bar, each pinned through `.wholeTheme(...)`.
    private struct SurfaceStyleSpecimen: View {
        @Environment(\.wholeTheme) private var theme
        @State private var selection = 0

        var body: some View {
            HStack(alignment: .top, spacing: 24) {
                ForEach(SurfaceStyle.allCases) { style in
                    VStack(alignment: .leading, spacing: 14) {
                        Text(style.title).font(WholeType.label).foregroundStyle(.secondary)
                        HStack(spacing: 10) {
                            Button("Continue") {}.buttonStyle(.capsule(.primary, leadsOn: true))
                            Button("Rescan") {}.buttonStyle(.capsule(.secondary))
                        }
                        SegmentedControl(
                            items: [.init(value: 0, title: "Trend"), .init(value: 1, title: "Apps")],
                            selection: $selection, label: "View")
                        PageBar(state: GalleryWindow.state)
                            .environment(\.windowColumn, WindowColumn(width: WindowGrid.maxColumn))
                            .frame(width: WindowGrid.maxColumn)
                    }
                    .wholeTheme(WholeTheme(cornerStyle: theme.cornerStyle, surfaceStyle: style))
                }
            }
        }
    }
#endif
