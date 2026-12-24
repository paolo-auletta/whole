import SwiftUI
import WholeKit

/// The popover's Network section (docs/design/README.md, "Network popover"), under `PopoverView`'s header: the speed
/// test in the gauges' row, then the network's detail, its trend or the apps using it, switched as the Monitor's
/// gauge drawer is (`DetailHeader`: Trend | Apps). The header, the divider under the speed test and the footer are
/// `PopoverView`'s, shared with the Monitor.
///
/// - **The speed test** runs only when asked: **Test speed ⌘ R** on the last line of its figures, or a click on its
///   gauge at rest (`Start` in the ring under the pointer, as Awake's); **Stop ⌘ .** there while it runs. It's the app's one `SpeedTestCoordinator`, shared with `whole net speedtest`: closing the popover
///   doesn't stop it. It measures the download, then the upload (`SpeedTestProgress.Phase`), on one gauge
///   (`SpeedGauge`): live while each runs, the phase under the ring, back to empty between them and when the test
///   ends, then the start button again. Beside it each phase's figure keeps its own row: Download, Upload and the
///   idle Latency, each `—` until there's a value, and a still, secondary `—` (`RowHeader.Stat.measuring`) while the
///   running test hasn't measured it. Nothing on the row moves on its own through a test; only its progress changes
///   it.
/// - **Trend** (`NetworkCharts`): the download and upload charts, read on the clock all the time, so they open with
///   their history, and every second while this section shows.
/// - **Apps** (`NetworkAppsList`): the apps moving the most data both ways, read only while it shows (`onApps`), its
///   rows' place held from the start. Esc goes back to the trend. The two cross-fade in place while the panel's frame
///   follows the new height, as the Monitor's drawer does.
///
/// The content reports the height it needs (`onResize`), the speed test and the shown detail measured apart.
struct NetworkPanelView: View {
    let model: MonitorModel
    var frozenState: MonitorState?
    let network: NetworkModel
    /// Whether the apps show as the section appears (Debug: `-WholeDebugNetworkApps`).
    var initialApps = false
    var onResize: (CGSize) -> Void = { _ in }
    /// The speed test row's height, where `PopoverView` draws the divider under it (the Monitor's under its gauges).
    var onFirstRow: (CGFloat) -> Void = { _ in }
    /// Whether the apps show: the apps using the network are read only while they do.
    var onApps: (Bool) -> Void = { _ in }

    /// When the last line's age was worked out: as the section appears, and when a test ends (with a result or a
    /// failure, whose tip gives the kept figures' age). No timer.
    @State private var now = Date.now
    @State private var mode = DetailMode.trend
    @State private var topHeight: CGFloat = 0
    @State private var headerHeight: CGFloat = 0
    /// Each detail's body height, measured apart, so a switch reports the new one at once.
    @State private var bodyHeights: [DetailMode: CGFloat] = [:]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let run = KeyboardShortcut("r", modifiers: .command)
    /// Uses ⌘. (matching the disk drawer's Stop and File ▸ Stop Scan) so Escape stays free for leaving the apps.
    private static let stop = KeyboardShortcut(".", modifiers: .command)
    private static let closeApps = KeyboardShortcut(.escape, modifiers: [])

    var body: some View {
        let state = frozenState ?? model.state
        let test = network.speedTest
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                VStack(spacing: 0) {
                    speedTest(test)
                    if test.progress == nil, test.failure != nil || test.stopping, let last = test.last {
                        Text(
                            "Showing previous result from \(last.testedAt.formatted(date: .abbreviated, time: .shortened))"
                        )
                        .font(WholeType.label)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, PanelGrid.content)
                        .padding(.bottom, PanelGrid.surface)
                    }
                }
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { onFirstRow($0) }
                // `PopoverView` draws this divider for both sections, so it stays through a switch: it keeps its place.
                Divider().hidden()
            }
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { topHeight = $0 }
            detail(state)
        }
        .frame(width: PanelGrid.width)
        .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
        .background {
            if mode == .apps {
                Button("Trend") { mode = .trend }
                    .keyboardShortcut(Self.closeApps)
                    .hidden()
            }
        }
        .onChange(of: neededHeight, initial: true) { _, height in
            if let height { onResize(CGSize(width: PanelGrid.width, height: height)) }
        }
        .onChange(of: mode) { _, mode in onApps(mode == .apps) }
        .onChange(of: test.last?.testedAt) { now = .now }
        .onChange(of: test.failure) { now = .now }
        .onAppear {
            if initialApps { mode = .apps }
        }
    }

    /// The height the content needs: the speed test, the detail's header and the shown body. Nil until that body has
    /// been measured, so a switch never reports the other body's height first.
    private var neededHeight: CGFloat? {
        guard topHeight > 0, headerHeight > 0, let body = bodyHeights[mode] else { return nil }
        return topHeight + headerHeight + body
    }

    // MARK: Detail

    /// The detail's line (`DetailHeader`), still through a switch, and under it the trend or the apps, top aligned:
    /// the old one fades out and the new one in while the panel's frame (the one thing that moves) follows.
    private func detail(_ state: MonitorState) -> some View {
        VStack(spacing: 0) {
            DetailHeader(
                title: mode == .apps ? "Using the most network" : "Network activity",
                tip: mode == .apps
                    ? "Each app’s download and upload rates, measured over the last few seconds: download in blue, upload in purple."
                    : nil,
                mode: $mode
            )
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { headerHeight = $0 }
            ZStack(alignment: .top) {
                switch mode {
                case .trend:
                    NetworkCharts(state: state)
                        .padding(.horizontal, PanelGrid.content)
                        .padding(.bottom, PanelGrid.sectionPadding)
                        .fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { bodyHeights[.trend] = $0 }
                        .transition(fade)
                case .apps:
                    NetworkAppsList(apps: state.apps)
                        .fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { bodyHeights[.apps] = $0 }
                        .transition(fade)
                }
            }
        }
    }

    private var fade: AnyTransition {
        reduceMotion ? .identity : .opacity.animation(.easeInOut(duration: WholeMotion.drawer))
    }

    // MARK: Speed test

    /// The gauge in the CPU gauge's place and size (the first of three cards), and the test's figures in the room the
    /// other two take. The gauge shows only the phase that runs; at rest a click on it starts one too. The
    /// results are in their rows.
    private func speedTest(_ test: SpeedTestCoordinator.Snapshot) -> some View {
        HStack(spacing: PanelGrid.cardGap) {
            SpeedGauge(
                rate: test.progress?.currentBitsPerSecond.map(Double.init),
                direction: test.progress.map { $0.phase == .upload ? .upload : .download },
                // While a stopped test's process exits, a new one would start once it's gone: the ring waits too.
                start: test.isRunning || test.stopping ? nil : { network.start() }
            )
            .frame(width: PanelGrid.cardWidth)
            // The figures beside the ring, the test's line level with the gauge's label, as Awake's action line is.
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                figures(test)
                Spacer(minLength: PanelGrid.actionGap)
                testLine(test)
            }
            .padding(.horizontal, PanelGrid.surfacePadding)
            .padding(.top, GaugeView.topPadding)
            .padding(.bottom, GaugeView.bottomPadding - WholeMetrics.lineGap)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(PanelGrid.surface)
    }

    /// Download, upload and the idle latency: the last test's, or, while one runs, the figure each phase has finished
    /// (the download's once the upload starts) and `Stat.measuring` for the rest.
    private func figures(_ test: SpeedTestCoordinator.Snapshot) -> some View {
        let progress = test.progress
        let last = test.last
        let download: RowHeader.Stat =
            if let progress {
                progress.phase == .upload
                    ? .init(NetworkFormat.rate(progress.downloadBitsPerSecond.map(Double.init))) : .measuring
            } else {
                .init(NetworkFormat.rate(last?.downloadBitsPerSecond.map(Double.init)))
            }
        return VStack(alignment: .leading, spacing: PanelGrid.figureGap) {
            RowHeader(title: "Download", stats: [download])
            RowHeader(
                title: "Upload",
                stats: [
                    progress != nil ? .measuring : .init(NetworkFormat.rate(last?.uploadBitsPerSecond.map(Double.init)))
                ])
            RowHeader(
                title: "Latency",
                stats: [progress != nil ? .measuring : .init(NetworkFormat.milliseconds(last?.idleLatencyMs))]
            )
            .wholeTip("The delay with the network idle.")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The test's line, set as the footer's (`PanelFooter`): on the left, its age (`2 min ago`, the time in its tip) or
    /// its state (`Downloading…`), a Rounded label line, secondary (a failure is `errorText`); on the right,
    /// **Test speed ⌘ R**, or **Stop ⌘ .** while one runs (disabled while a stopped test's process exits), a
    /// `ShortcutButton` like Open Whole’s, its keycaps on the footer's right edge.
    private func testLine(_ test: SpeedTestCoordinator.Snapshot) -> some View {
        HStack(spacing: WholeMetrics.boxGap) {
            Group {
                if let tip = ageTip(test) {
                    Text(test.words(now: now)).wholeTip(tip)
                } else {
                    Text(test.words(now: now))
                }
            }
            .font(WholeType.label)
            .monospacedDigit()
            .foregroundStyle(test.isFailure ? WholeColors.errorText : Color.secondary)
            .lineLimit(1)
            .contentTransition(.opacity)
            Spacer(minLength: 0)
            Group {
                if test.isRunning {
                    ShortcutButton("Stop", shortcut: Self.stop) {
                        network.stop()
                    }
                } else if test.stopping {
                    // The stopped test's process is still exiting: a new one would start once it's gone.
                    ShortcutButton("Stop", shortcut: Self.stop, shortcutEnabled: false) {}
                        .disabled(true)
                } else {
                    // `PopoverView` binds ⌘R globally across all sections so pressing it from any tab switches here and
                    // starts the test; this button still shows the keycaps and handles clicks.
                    ShortcutButton("Test speed", shortcut: Self.run, bindsShortcut: false) { network.start() }
                }
            }
            .fixedSize()
        }
        // The keycaps end on the content edge (`PanelGrid`), as the footer's do.
        // Keeps the speed-test row height constant across Test speed / Stop / Stopping states.
        .frame(minHeight: Keycap.size)
    }

    /// The age's tip, absolute: `Tested at 14:32 in 16 s`, or `on 25 Nov 2026 at 14:32`. A failure's says it, that
    /// the figures shown are the test's before (a failed test has none), and when its process is still exiting
    /// (`finishing`: it timed out and outlived SIGKILL), that a new test waits for it.
    private func ageTip(_ test: SpeedTestCoordinator.Snapshot) -> String? {
        guard test.progress == nil, !test.stopping else { return nil }
        if case .failed(let reason)? = test.failure {
            var tip = reason.message
            if test.finishing { tip += " Its process is still exiting: a new test starts once it’s gone." }
            if let last = test.last {
                tip += " Previous result (\(DiskFormat.age(of: last.testedAt, now: now)))."
            }
            return tip
        }
        guard test.failure == nil, let last = test.last else { return nil }
        let date = last.testedAt
        let time = date.formatted(date: .omitted, time: .shortened)
        let when =
            Calendar.current.isDateInToday(date)
            ? "at \(time)" : "on \(date.formatted(date: .abbreviated, time: .omitted)) at \(time)"
        return "Tested \(when) in \(DiskFormat.duration(.milliseconds(last.durationMs)))"
    }
}

/// The speed test's gauge: the CPU gauge's ring (`GaugeTicks`), sizes and paddings, showing the phase that runs, the
/// download and then the upload, each in its chart's hue brightening along the arc (`WholeColors.Ramp.download`,
/// `.upload`). Lit on speedtest.net's scale (`NetworkFormat.gaugeShare`: 0, 5, 10, 50, 100, 250, 500, 750 Mbps and a
/// gigabit equally spaced). Inside, the number in the value style (rolling as it changes); in the arc's open bottom,
/// its unit (`Mbps`), where the CPU's temperature goes; under the ring, the phase (`Download`, `Upload`). Between the
/// phases the ticks ease back down and climb again, and at the end they go out (`liveAnimation`, never under Reduce
/// Motion).
///
/// At rest it also starts a test, as speedtest.net's GO (the test line's **Test speed ⌘ R** is the other way, and
/// holds the shortcut): an unlit ring with a quiet gauge symbol inside, `Start` under the pointer as Awake's gauge says
/// (`Speed test` under it), the whole card a `.still` button on
/// the gauge cards' ladder (`HighlightFill` in the card's shape: hover, press). A test starting fades `Test` out as the
/// live gauge takes over; at its end the ticks go out and it fades back in (`WholeMotion.swap`). While a test runs
/// it's a display: no hover, no click. `start` nil (a test running, or a stopped one's process still exiting)
/// disables it.
struct SpeedGauge: View {
    /// The running phase's rate, nil before it has one or at rest.
    let rate: Double?
    /// The phase's direction, nil at rest.
    let direction: NetworkDirection?
    /// Starts a test: nil while one runs or can't start yet.
    var start: (() -> Void)?

    var body: some View {
        let resting = direction == nil
        Button {
            start?()
        } label: {
            Face(rate: rate, direction: direction, enabled: start != nil)
        }
        .buttonStyle(.still)
        .disabled(start == nil)
        .accessibilityRemoveTraits(resting ? [] : .isButton)
        .accessibilityLabel(resting ? "Test speed" : direction == .upload ? "Upload" : "Download")
        .accessibilityValue(resting ? "" : rate.map { NetworkFormat.rate($0) } ?? "Starting")
    }

    /// The guide can show Start without creating a live button or waiting for the pointer.
    static func illustration(rate: Double? = nil, direction: NetworkDirection? = nil) -> some View {
        Face(rate: rate, direction: direction, enabled: false, showsStart: true)
    }

    /// The card the button draws: the ring, what's inside it, the name under it, and the highlight while it's a
    /// button.
    private struct Face: View {
        @Environment(\.wholeTheme) private var theme
        let rate: Double?
        let direction: NetworkDirection?
        let enabled: Bool
        var showsStart = false

        /// The ticks' hue: the running phase's, kept at rest so the upload's ticks go out in its purple.
        @State private var hue = NetworkDirection.download
        /// Debug: `-WholeDebugSpeedGaugeHover YES` shows it hovered, for screenshots.
        @State private var hovered = Self.debugHover
        @Environment(\.controlPressed) private var pressed

        #if DEBUG
            private static var debugHover: Bool { UserDefaults.standard.bool(forKey: "WholeDebugSpeedGaugeHover") }
        #else
            private static let debugHover = false
        #endif

        private var card: WholeShape { theme.shape(.card) }

        var body: some View {
            let parts = NetworkFormat.rateParts(rate)
            let resting = direction == nil
            let title = direction.map { $0 == .download ? "Download" : "Upload" } ?? "Speed test"
            VStack(spacing: GaugeView.titleGap) {
                ZStack {
                    // Never nil, so the ring eases down to empty at the end of a test and between its phases.
                    GaugeTicks(
                        share: NetworkFormat.gaugeShare(rate) ?? 0,
                        ramp: (direction ?? hue) == .upload ? .upload : .download)
                    ZStack {
                        Text(parts?.value ?? MonitorFormat.missing)
                            .font(WholeType.value)
                            .monospacedDigit()
                            .gaugeCenterFit()
                            .contentTransition(.numericText(value: rate ?? 0))
                            .liveAnimation(showsStart ? nil : parts?.value)
                        if let unit = parts?.unit {
                            Text(mono: unit, WholeType.Mono.caption)
                                .foregroundStyle(.secondary)
                                .offset(y: GaugeView.size * 0.37)
                        }
                    }
                    .opacity(resting ? 0 : 1)
                    .wholeAnimation(WholeMotion.swap, value: resting)
                    // At rest, a quiet gauge symbol, as Awake's cup; under the pointer, `Start`, as Awake's says.
                    Group {
                        if showsStart || (hovered && enabled) {
                            Text("Start").font(WholeType.title).foregroundStyle(.primary)
                        } else {
                            Image(systemName: "gauge.with.needle").font(WholeType.value).foregroundStyle(.secondary)
                        }
                    }
                    .opacity(resting ? 1 : 0)
                    .wholeAnimation(WholeMotion.swap, value: resting)
                    .wholeAnimation(WholeMotion.swap, value: hovered)
                }
                .frame(width: GaugeView.size, height: GaugeView.size)
                Text(title)
                    .font(WholeType.label)
                    .foregroundStyle(.secondary)
                    .contentTransition(.opacity)
                    .wholeAnimation(WholeMotion.swap, value: title)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, GaugeView.topPadding)
            .padding(.bottom, GaugeView.bottomPadding)
            .background(
                HighlightFill(
                    card,
                    fill: WholeFill.clear(WholeFill.State(hovered: hovered, pressed: pressed, enabled: enabled)))
            )
            .focusRing(card)
            .contentShape(card)
            .pointerOver { hovered = $0 || Self.debugHover }
            .onChange(of: direction) { _, direction in if let direction { hue = direction } }
        }
    }
}

/// The Network's Apps view: the apps moving the most data, both ways together, busiest first, as compact `SizeRow`s
/// (the Monitor's apps' and the disk drawer's list, on the same columns, `PanelGrid`): the app's Finder icon, its name,
/// its share of the busiest as `ShareSegments` split into its download (blue) and upload (purple), as the charts are,
/// and its total rate in mono; each way's own rate is the row's tip. Rows show, they don't open: no hover and no
/// chevron slot, so the rates end on the content edge. The place of its five rows (`NetworkAppsSensor.limit`) is held
/// whatever it shows, so it never changes the panel's height. Until the second read (a second after it shows)
/// `PendingDots` sit in its middle; with no traffic seen, a line says none was measured (not that none happened:
/// `nettop` misses a socket that opened and closed between two reads); when `nettop` couldn't be read, that (never an
/// old ranking, nor an empty one), in `errorText`. Its title is the detail's header (`DetailHeader`).
struct NetworkAppsList: View {
    let reading: NetworkAppsReading?

    init(apps: NetworkAppsReading?) {
        reading = apps
    }

    var body: some View {
        // The rows' place, held whatever it shows (`NetworkAppsSensor.limit` rows), so the panel grows once, to its
        // height, and never moves as the apps come, go or number fewer.
        VStack(spacing: WholeMetrics.rowGap) {
            ForEach(0..<NetworkAppsSensor.limit, id: \.self) { _ in
                SizeRow(icon: .symbol("network"), name: " ", share: 0, size: " ", density: .compact, tiled: true)
            }
        }
        .hidden()
        .overlay(alignment: .top) {
            if case .apps(let apps)? = reading, !apps.isEmpty {
                let busiest = apps.map(\.total).max() ?? 0
                VStack(spacing: WholeMetrics.rowGap) {
                    ForEach(apps.prefix(NetworkAppsSensor.limit)) { app in
                        row(app, busiest: busiest)
                    }
                }
            }
        }
        .overlay {
            switch reading {
            case .apps(let apps)? where !apps.isEmpty: EmptyView()
            // Until the second read, the dots, as the Monitor's drawers before their first reading.
            case .baseline?, nil: PendingDots().accessibilityLabel("Finding the apps")
            default:
                Text(message)
                    .font(WholeType.label)
                    .foregroundStyle(isUnavailable ? WholeColors.errorText : Color.secondary)
            }
        }
        .padding(.horizontal, PanelGrid.surface)
        .padding(.bottom, PanelGrid.surface)
    }

    private func row(_ app: NetworkAppUsage, busiest: Double) -> some View {
        let down = NetworkFormat.rate(app.download)
        let up = NetworkFormat.rate(app.upload)
        return SizeRow(
            // A tool outside any app has no icon of its own: the gear, as in the Monitor's lists.
            icon: app.path.hasSuffix(".app") ? .file(URL(filePath: app.path)) : .symbol("gearshape"), name: app.name,
            share: busiest > 0 ? app.total / busiest : 0,
            size: NetworkFormat.rate(app.total),
            split: [(WholeColors.download, app.download), (WholeColors.upload, app.upload)], density: .compact,
            tiled: true,
            reservesSlot: false,
            tipsName: false,
            hoverable: false
        )
        // One tip for the row: its full name and both rates.
        .wholeTip("\(app.name)\n↓ \(down)   ↑ \(up)")
        // Outside `SizeRow`, so it raises itself while the tip shows.
        .raisesOpenTip()
        .accessibilityLabel("\(app.name), \(down) download, \(up) upload")
    }

    private var isUnavailable: Bool {
        if case .unavailable? = reading { return true }
        return false
    }

    private var message: String {
        switch reading {
        case .unavailable?: "Couldn’t read the apps using the network"
        // `nettop` counts open sockets only: one that opened and closed between two reads isn't seen.
        default: "No network activity measured"
        }
    }
}

extension NetworkDirection {
    /// Its chart's line and its part of an app's share.
    var color: Color {
        switch self {
        case .download: WholeColors.download
        case .upload: WholeColors.upload
        }
    }
}
