import Observation
import SwiftUI
import WholeKit

/// The drawer a gauge's Apps mode opens, under the gauges (docs/design/README.md, "Consumers drawer"): the apps using
/// the most of that resource, and Quit for the ones Whole offers to quit. macOS gives an app no honest way to free
/// memory, CPU or GPU on another's behalf (docs/research/FREE-RESOURCES.md), so Free shows who's using it and lets the
/// user ask one to quit.
///
/// - **The top line:** what the list is, in one short `WholeType.label` line (primary ink, matching `DetailHeader`):
///   `Using the most CPU`. What its values mean (one full core is 100 %, GPU time is approximate) and what Quit does
///   is its tip.
/// - **The rows:** up to `Consumers.rowLimit` `ConsumerRow`s, largest first, helpers counted with their app, each with
///   its share of the top row. Before the first reading, the rows' place is held and shows `PendingDots`.
/// - **Quit:** an icon-only button at the end of a row, under the pointer. Its outcome is the row's note: `quitting…`,
///   then `quit`, `still running` (it may be asking to save), `asked to quit` (the request went out, and Whole couldn't
///   tell what came of it), `refused` or `not quit` (it wasn't the same app any more). The list is read again right
///   after. A row adding up more than one copy of an app has no Quit (a Quit couldn't say which copy it means); its
///   note says `2 copies`. Quit and its outcome belong to one launch of the app (`ConsumerQuits`, `QuitHover`): when
///   the row's app is relaunched, an outcome of the last launch doesn't show on it, and a Quit under the pointer hides
///   until the pointer comes back.
///
/// It reads only while it's shown, through `ConsumersModel`, on the sampling clock's ticks.
struct ConsumersDrawer: View {
    let monitor: MonitorModel
    let resource: ConsumerResource
    /// Whether its gauge's Apps mode is selected. A drawer that's closing still draws, unselected; selected
    /// again before it has shut, it's the same view (no new `onAppear`), so it becomes the open one again here.
    let selected: Bool
    var showsHeader = true
    @State private var model: ConsumersModel

    init(monitor: MonitorModel, resource: ConsumerResource, selected: Bool, showsHeader: Bool = true) {
        self.showsHeader = showsHeader
        self.monitor = monitor
        self.selected = selected
        self.resource = resource
        _model = State(initialValue: ConsumersModel(monitor: monitor, resource: resource))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsHeader {
                Text(resource.drawerLine).font(WholeType.label)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                    .wholeTip(resource.drawerTip)
                    .padding(.horizontal, PanelGrid.content)
                    .padding(.top, PanelGrid.headerTop)
                    .padding(.bottom, PanelGrid.headerBottom)
            }
            rows
                .padding(.horizontal, PanelGrid.surface)
                .padding(.bottom, PanelGrid.surface)
        }
        .onAppear {
            if selected { monitor.consumers = model }
            model.start()
        }
        .onChange(of: selected) {
            // Deselecting is `StatusPanelView`'s (it clears `monitor.consumers` as the gauge changes).
            if selected { monitor.consumers = model }
        }
        .onDisappear {
            if monitor.consumers === model { monitor.consumers = nil }
            model.stop()
        }
    }

    @ViewBuilder private var rows: some View {
        if let rows = model.rows, !rows.isEmpty {
            // Use the max displayed value rather than row 0: while hover freezes order, row 0 can drop below others.
            let top = rows.map(\.value).max() ?? 0
            VStack(spacing: WholeMetrics.rowGap) {
                ForEach(rows) { row in
                    ConsumerRow(
                        icon: row.bundlePath.map { .file(URL(filePath: $0)) } ?? .symbol("gearshape"),
                        name: row.name, note: model.quits.state(of: row)?.note ?? row.copiesNote,
                        share: top > 0 ? row.value / top : 0,
                        value: resource.format(row.value), launch: row.launch, quit: quitAction(row))
                }
            }
            // While the pointer is over the list, the rows keep their order (`ConsumersModel.holdsOrder`), so a row
            // never moves under it between a hover and a click.
            .pointerOver { model.holdsOrder = $0 }
        } else {
            // The rows' place, held until they come, so the panel doesn't grow when they do.
            VStack(spacing: WholeMetrics.rowGap) {
                ForEach(0..<Consumers.rowLimit, id: \.self) { _ in
                    SizeRow(icon: .symbol("gearshape"), name: " ", share: 0, size: " ", density: .compact, tiled: true)
                }
            }
            .hidden()
            .overlay {
                if model.failed {
                    Text(resource.unreadable)
                        .font(WholeType.label)
                        .foregroundStyle(resource == .gpu ? Color.secondary : WholeColors.errorText)
                } else if model.rows == nil {
                    PendingDots()
                } else {
                    Text("Nothing to show").font(WholeType.label).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func quitAction(_ row: Consumer) -> ((QuitLaunch) -> Void)? {
        guard model.quits.offersQuit(row) else { return nil }
        let id = row.id
        return { model.quit(rowID: id, launch: $0) }
    }
}

/// What the consumers drawer shows, read while it's open: on the sampling clock's ticks (`AppDelegate` calls `tick()`
/// on the open drawer's model, through `MonitorModel.consumers`), so it follows the clock's 3 s, its back-off and its
/// pauses, and adds no timer. The first rows are read as it opens (CPU and GPU over `ConsumerSampler.defaultWindow`);
/// after that each tick's snapshot is measured against the last one. One read at a time: a tick during a read is
/// skipped. The reads run on `ConsumerSampler`'s queue, never the main actor.
@Observable final class ConsumersModel {
    let resource: ConsumerResource
    /// Nil until the first reading.
    private(set) var rows: [Consumer]?
    /// The first reading failed (the process table, or a Mac whose GPU reports no clients).
    private(set) var failed = false
    /// The quits' outcomes, each bound to the launch it was asked of.
    private(set) var quits = ConsumerQuits()
    /// While set (the pointer is over the list), a new reading updates the rows' values in place, in their order, and
    /// the new order comes when it's cleared.
    var holdsOrder = false {
        didSet {
            if !holdsOrder, let waiting { show(waiting) }
        }
    }

    @ObservationIgnored private var previous: ProcessSnapshot?
    @ObservationIgnored private var waiting: [Consumer]?
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var stopped = false
    @ObservationIgnored private let sampler = RunningApps.sampler
    @ObservationIgnored private let quitter = RunningApps.quitter
    @ObservationIgnored private weak var monitor: MonitorModel?

    init(monitor: MonitorModel, resource: ConsumerResource) {
        self.monitor = monitor
        self.resource = resource
    }

    /// Whether this is the drawer that's selected and shown: the panel's open drawer (`MonitorModel.consumers`, cleared
    /// as soon as the drawer starts closing, another one is selected, or the panel closes) and not stopped. Only it may
    /// speak: a drawer fading out after a switch, or being covered as it closes, never announces.
    private var isActive: Bool { !stopped && monitor?.consumers === self }

    /// The first reading, as the drawer opens.
    func start() {
        stopped = false
        guard reading == nil, rows == nil else { return }
        reading = Task { [weak self] in
            guard let self else { return }
            if resource.needsWindow {
                previous = await sampler.snapshot(gpu: resource == .gpu)
                await sampler.waitOutWindow()
            }
            await read()
        }
    }

    /// A clock tick: the next reading, unless one is running.
    func tick() {
        guard !stopped, reading == nil, rows != nil || failed else { return }
        reading = Task { [weak self] in await self?.read() }
    }

    /// The drawer closed: a running read is cancelled, and nothing else starts.
    func stop() {
        stopped = true
        reading?.cancel()
        reading = nil
    }

    /// The user's Quit on the row `rowID`, shown for `launch`: nothing when the row, as it is now, names another launch.
    func quit(rowID: String, launch: QuitLaunch) {
        guard let row = rows?.first(where: { $0.id == rowID }), let target = quits.begin(row, launch: launch) else {
            return
        }
        if isActive { AccessibilityNotification.Announcement("Quitting \(row.name)").post() }
        Task { [weak self, quitter] in
            let outcome = await quitter.quit(target, source: "the panel")
            guard let self else { return }
            // Kept, and announced only if this drawer is still the one shown and its row there still names that
            // launch.
            let shown = isActive ? rows ?? [] : []
            if let announcement = quits.finish(rowID, launch: launch, outcome: outcome, shown: shown) {
                AccessibilityNotification.Announcement(announcement).post()
            }
            // The list after it, now rather than on the next tick, only while this drawer is still active.
            if isActive, reading == nil { reading = Task { [weak self] in await self?.read() } }
        }
    }

    private func read() async {
        defer { reading = nil }
        let current = await sampler.snapshot(gpu: resource == .gpu)
        guard !Task.isCancelled, !stopped else { return }
        guard let current else {
            if rows == nil { failed = true }
            return
        }
        // Rank all consumers so hovered rows that fall outside the top six still refresh their values and launches.
        let ranked = sampler.rank(resource, previous: previous, current: current, limit: .max)
        previous = current
        guard let ranked else {
            if rows == nil { failed = true }
            return
        }
        failed = false
        show(ranked)
    }

    private func show(_ ranked: [Consumer]) {
        guard holdsOrder, let rows else {
            let top = Array(ranked.prefix(Consumers.rowLimit))
            waiting = nil
            rows = top
            quits.keep(top)
            return
        }
        let refreshed = Consumers.refreshHovered(shown: rows, ranked: ranked)
        self.rows = refreshed.shown
        quits.keep(refreshed.shown)
        waiting = refreshed.waiting
    }
}

extension Consumer {
    /// Why a row has no Quit when more than one copy of its app runs.
    var copiesNote: String? { copies > 1 ? "\(copies) copies" : nil }
}

extension ConsumerResource {
    /// The drawer's top line: what the list is, short.
    var drawerLine: String {
        switch self {
        case .memory: "Using the most RAM"
        case .cpu: "Using the most CPU"
        case .gpu: "Using the most GPU"
        }
    }

    /// The top line's tip: what the values mean, and what Quit does. No promise of a faster Mac.
    var drawerTip: String {
        switch self {
        case .memory: "Quitting an app frees what it uses. macOS reclaims cached memory on its own."
        case .cpu:
            "Recent CPU use: one full core is 100 %, so an app busy on several goes past it. Quitting an app ends its work."
        case .gpu: "Approximate GPU time, by app, from the driver's counters. Quitting an app ends its work."
        }
    }

    /// When the first reading failed.
    var unreadable: String {
        self == .gpu ? "This Mac doesn’t report GPU time by app" : "Couldn’t read the apps"
    }
}
