import Observation
import SwiftUI
import WholeKit

/// What the Monitor shows, updated by the sampling clock on the main thread.
@Observable final class MonitorModel {
    var state = MonitorState()
    /// The open consumers drawer's model, which the clock's ticks refresh (`ConsumersModel.tick`); nil while none is
    /// open.
    @ObservationIgnored weak var consumers: ConsumersModel?
}

/// A drawer the panel opens, one at a time: a gauge's trend or the apps using the most of it in Apps mode, under
/// the gauges, or the disk's largest folders, under the disk.
nonisolated enum PanelDrawer: Hashable, Sendable {
    case trend(MonitorMetric)
    case consumers(ConsumerResource)
    case disk
    /// Quick Clean's list alone, in the disk's drawer.
    case quickClean

    /// For `-WholeDebugPanelDrawer`: `cpu`, `ram` (or `memory`), `gpu`, `disk`, and `free-cpu`, `free-ram`,
    /// `free-gpu` for the apps using the most of one.
    init?(name: String) {
        let name = name.lowercased()
        if name.hasPrefix("free-") {
            guard case .trend(let metric)? = PanelDrawer(name: String(name.dropFirst(5))),
                let resource = ConsumerResource(metric)
            else { return nil }
            self = .consumers(resource)
            return
        }
        switch name {
        case "cpu": self = .trend(.cpu)
        case "ram", "memory": self = .trend(.memory)
        case "gpu": self = .trend(.gpu)
        case "disk": self = .disk
        default: return nil
        }
    }

    /// The drawer under the gauges this is, if it's one.
    var gaugeDrawer: GaugeDrawer? {
        switch self {
        case .trend(let metric): .trend(metric)
        case .consumers(let resource): .consumers(resource)
        case .disk, .quickClean: nil
        }
    }
}

/// What the drawer under the gauges holds: a gauge's trend (a click on the card), or the apps using the most of its
/// resource in Apps mode (`ConsumersDrawer`).
nonisolated enum GaugeDrawer: Hashable, Sendable {
    case trend(MonitorMetric)
    case consumers(ConsumerResource)

    var panelDrawer: PanelDrawer {
        switch self {
        case .trend(let metric): .trend(metric)
        case .consumers(let resource): .consumers(resource)
        }
    }

    /// The trend's metric, for the sampling clock; nil for the consumers.
    var trend: MonitorMetric? {
        if case .trend(let metric) = self { metric } else { nil }
    }

    var metric: MonitorMetric {
        switch self {
        case .trend(let metric): metric
        case .consumers(let resource): resource.monitorMetric
        }
    }
}

/// The Monitor popover: a header with the sections' switcher (`PopoverHeader`, drawn by `PopoverView` in the popover),
/// CPU, RAM and GPU gauges (click one for its Trend / Apps drawer), the disk
/// (click it for its largest folders), and a footer. The panel's background is the one glass element, so everything
/// inside stays plain (no glass on glass). The one exception is a small, floating, transient overlay: the disk bar's
/// hover tip (`TipPanel`), which is gone as soon as the pointer leaves.
///
/// Every value is laid out from the start, with `—` until it arrives, so the panel keeps its size while it fills.
///
/// Opening or closing a drawer changes the height, and the panel's frame is the only thing that animates. The view
/// fills the panel, a column of fixed parts (the header and gauges, the disk, the footer) with a drawer after the
/// gauges (a trend, or the apps using the most of a gauge's resource) and one after the disk (the largest folders).
/// Only the drawer that's open, or closing, takes the height the fixed parts leave, top aligned and clipped; the other
/// has none. So with a trend, the disk and footer ride
/// the bottom edge and the trend is uncovered from the top; with the disk's drawer, the disk stays put with the gauges
/// and only the footer rides the bottom edge. Nothing can overlap or leave empty glass. (Animating the layout in
/// SwiftUI and the frame in AppKit at the same duration still drifted: the footer floated away from the panel's bottom
/// edge.) `onResize` gets the height the content needs, measured part by part.
///
/// Switching between the two drawers is a close, then an open: the open one shuts (the frame's usual close), and the
/// other opens from there (its usual open). The disk sits in a different place with each one, so done at once it
/// would jump; in two steps everything moves only with the panel's edge. A switch within the drawer under the gauges
/// (between trends, or a trend and the apps) cross-fades in place.
struct StatusPanelView: View {
    let model: MonitorModel
    /// Last readings held during the window's closing fade, after its live detail session has ended.
    var frozenState: MonitorState?
    /// The app's disk analyzer, for the disk's drawer; nil where the panel is only a picture (the onboarding's
    /// preview), and the disk then opens nothing.
    var disk: DiskAnalyzerModel?
    /// What can be cleaned, right under the disk; nil in a picture of the panel.
    var clean: CleanSummaryModel?
    /// The popover's section, switched from the header (`PopoverView`); a picture of the panel (the onboarding's
    /// preview) shows the Monitor selected.
    var section: Binding<PopoverSection> = .constant(.monitor)
    /// Visible tabs for an embedded picture of the panel.
    var headerItems = PopoverSection.allCases
    /// Whether it draws the chrome the popover's sections share itself: the header, the divider under the gauges and
    /// the footer. A picture of the panel does; in the popover, `PopoverView` draws them once for both sections, so
    /// they stay still while the sections switch (and the footer rides the panel's bottom edge).
    var showsChrome = true
    /// A drawer to open as the panel appears (Debug: `-WholeDebugPanelDrawer`).
    var initialDrawer: PanelDrawer?
    /// Incremented by `PopoverView` when the user triggers global ⌘D while Monitor is already visible.
    var openDiskTrigger = 0
    /// Called with the size the content needs whenever it changes.
    var onResize: (CGSize) -> Void = { _ in }
    /// Called with the open trend's metric when a trend opens, switches or closes (nil), for the sampling clock: that
    /// metric is read every tick, the others every 3 s.
    var onTrend: (MonitorMetric?) -> Void = { _ in }
    /// Called to open the window on a section: from the footer, and a row of the disk's drawer.
    var onOpenWindow: (WindowSection) -> Void = { _ in }
    /// Without the chrome: the gauges' height, where `PopoverView` draws the divider under them.
    var onFirstRow: (CGFloat) -> Void = { _ in }

    var onDrawer: (PanelDrawer?) -> Void = { _ in }

    /// What's selected under the gauges: a trend, or the apps using the most of a gauge's resource.
    @State private var gauge: GaugeDrawer?
    /// What the drawer under the gauges holds. It stays after `gauge` is cleared, so it's still there while the drawer
    /// closes, and goes once the drawer is shut.
    @State private var drawer: GaugeDrawer?
    /// Whether the drawer under the gauges has no height left (the panel's frame has finished closing it).
    @State private var drawerShut = true
    /// Whether the disk's drawer is selected.
    @State private var diskOpen = false
    @State private var pointedCategory: DiskCategory?
    /// Whether the disk's drawer has content: like `drawer`, it stays while the drawer closes. While it does, that
    /// drawer is the one that takes the height.
    @State private var diskShown = false
    @State private var diskShut = true
    /// Whether that drawer holds only Quick Clean's list, opened from its line while the disk was closed.
    @State private var onlyCaches = false
    /// The list's last rows, kept while that drawer closes over them.
    @State private var heldCaches: [CleanContributor] = []
    @State private var cleanViewer = CleanSummaryViewer(.popover)
    /// The drawer to open once the other one is shut: a switch.
    @State private var pending: PanelDrawer?
    @State private var topHeight: CGFloat = 0
    @State private var middleHeight: CGFloat = 0
    @State private var bottomHeight: CGFloat = 0
    /// The height of each thing the drawer under the gauges holds, divider included.
    @State private var trendHeights: [GaugeDrawer: CGFloat] = [:]
    /// The disk drawer's height, divider included; 0 until it's measured.
    @State private var diskHeight: CGFloat = 0
    /// Whether the panel's frame is moving to a new height.
    @State private var resizing = false
    /// The gauge under the pointer, which highlights its card.
    @State private var hovered: MonitorMetric?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let state = frozenState ?? model.state
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                if showsChrome {
                    header
                    Divider()
                }
                gauges(state)
            }
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { topHeight = $0 }
            .onChange(of: topHeight, initial: true) { _, height in if !showsChrome, height > 0 { onFirstRow(height) } }

            trendDrawer(state)

            VStack(spacing: 0) {
                // Right under the gauges (no trend open) it's the shared divider, which `PopoverView` draws when
                // the chrome is its own: this one keeps its place, unseen, and shows only below a trend.
                Divider()
                    .opacity(showsChrome || !drawerShut ? 1 : 0)
                diskButton(state.disk)
                if disk != nil { cleanLine }
            }
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { middleHeight = $0 }

            diskDrawer

            if showsChrome {
                VStack(spacing: 0) {
                    Divider()
                    footer
                }
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { bottomHeight = $0 }
            }
        }
        .frame(width: PanelGrid.width)
        .environment(\.diskCategoryRanking, disk?.categoryRanking ?? .standard)
        .tipBounds()
        .onChange(of: neededHeight, initial: true) { _, height in
            resizing = true
            if let height { onResize(CGSize(width: PanelGrid.width, height: height)) }
        }
        .task(id: neededHeight) {
            // A little longer than the frame: its last step reports the pointer too.
            guard (try? await Task.sleep(for: .seconds(WholeMotion.drawer + 0.08))) != nil else { return }
            resizing = false
        }
        .onChange(of: selection) { _, target in onDrawer(target) }
        .onChange(of: gauge?.trend) { _, metric in onTrend(metric) }
        .onChange(of: canExpandDisk) { if !canExpandDisk { diskOpen = false } }
        .onChange(of: openDiskTrigger) { if disk != nil, Self.showsFolders { open(.disk) } }
        .onAppear {
            if let initialDrawer { open(initialDrawer) }
            clean?.open(cleanViewer)
        }
        .onDisappear { clean?.close(cleanViewer) }

        .onChange(of: clean?.popover.rows, initial: true) { _, choices in
            if let choices {
                heldCaches = choices
                if !diskOpen { open(.quickClean) }
            } else if onlyCaches {
                diskOpen = false
            }
        }
    }

    /// The height the content needs: nil until the open drawer has been measured, so a drawer opening never reports
    /// the closed height first.
    private var neededHeight: CGFloat? {
        guard topHeight > 0, middleHeight > 0, bottomHeight > 0 || !showsChrome else { return nil }
        let closed = topHeight + middleHeight + bottomHeight
        if let gauge { return trendHeights[gauge].map { closed + $0 } }
        if diskOpen { return diskHeight > 0 ? closed + diskHeight : nil }
        return closed
    }

    // MARK: Opening and closing

    /// What's selected: the open drawer, or the one waiting for the other to shut. The gauge or the disk shows it at
    /// once, so a switch answers the click while the first drawer closes.
    private var selection: PanelDrawer? {
        if let pending { return pending }
        if let gauge { return gauge.panelDrawer }
        return diskOpen ? (onlyCaches ? .quickClean : .disk) : nil
    }

    /// A click on a gauge or the disk: its drawer opens, or closes when it's the one selected.
    private func toggle(_ target: PanelDrawer) {
        // No `withAnimation`: it also animated a trend's first layout, which then grew or shrank sideways into place.
        // Only the trend's fade animates (its transition carries its own animation), and the panel's frame.
        if selection == target {
            pending = nil
            gauge = nil
            // Folding the folders away leaves a list the user is still picking from.
            if target == .disk, clean?.popover.rows != nil { onlyCaches = true } else { diskOpen = false }
        } else {
            open(target)
        }
    }

    /// Opens `target`, or, while the other drawer still has content, closes that one and leaves `target` pending, to
    /// open once it's shut (`openPending`).
    private func open(_ target: PanelDrawer) {
        if let upper = target.gaugeDrawer {
            if diskShown {
                if clean?.popover.rows != nil { clean?.closePopoverFlow() }
                diskOpen = false
                pending = target
            } else {
                pending = nil
                gauge = upper
                drawer = upper
            }
            return
        }
        switch target {
        case .trend, .consumers:
            break
        case .disk, .quickClean:
            // The list may be gone by the time its turn comes, or the popover comes back to it.
            if target == .quickClean, clean?.popover.rows == nil { return pending = nil }
            if drawer != nil {
                gauge = nil
                pending = target
            } else {
                pending = nil
                onlyCaches = target == .quickClean
                diskOpen = true
                diskShown = true
            }
        }
    }

    private func openPending() {
        if let pending { open(pending) }
    }

    /// Empties the drawer under the gauges once it's shut, so it stops drawing (and the apps stop being read), and
    /// opens the drawer waiting for it.
    private func emptyShutDrawer() {
        guard drawerShut, gauge == nil, drawer != nil else { return }
        drawer = nil
        openPending()
    }

    /// Drops the disk's closed drawer once it's shut, and opens the drawer waiting for it.
    private func emptyShutDisk() {
        guard diskShut, !diskOpen, diskShown else { return }
        diskShown = false
        diskHeight = 0
        openPending()
    }

    // MARK: Drawers

    /// The trend, or the apps using the most of a gauge's resource (`ConsumersDrawer`), at its own height, in whatever
    /// space the panel leaves between the gauges and the disk, top aligned and clipped, so the panel's frame uncovers it
    /// as it opens and covers it as it closes. It fades in as it opens, and a switch (another metric, or a trend and
    /// the apps) cross-fades. It has no height while the disk's drawer holds content.
    ///
    /// The divider under the gauges doesn't fade: it's drawn at the drawer's top for as long as the drawer holds a
    /// trend, outside the fading content, so it shows as soon as the frame uncovers it and stays through a switch and
    /// a close (the disk's divider slides down below it). The trend keeps an invisible divider in its place, so it
    /// sits under the real one and its measured height includes it.
    private func trendDrawer(_ state: MonitorState) -> some View {
        ZStack(alignment: .top) {
            if let drawer {
                VStack(spacing: 0) {
                    Divider().hidden()
                    // Its explanation's tip may open downward over the rows: drawn above them meanwhile.
                    drawerHeader(drawer).raisesOpenTip()
                    ZStack(alignment: .top) {
                        switch drawer {
                        case .trend(let metric):
                            TrendSection(metric: metric, state: state)
                                .padding(.horizontal, PanelGrid.content)
                                .padding(.bottom, PanelGrid.sectionPadding)
                        case .consumers(let resource):
                            ConsumersDrawer(
                                monitor: model, resource: resource, selected: gauge == .consumers(resource),
                                showsHeader: false)
                        }
                    }
                    // A new identity per drawer content: switching cross-fades the body cleanly while keeping the
                    // header and [Trend | Apps] control anchored in place.
                    .id(drawer)
                    .transition(WholeMotion.detailTransition(reduceMotion: reduceMotion))
                }
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: DrawerMeasurement.self) {
                    DrawerMeasurement(drawer: drawer, height: $0.size.height)
                } action: {
                    trendHeights[$0.drawer] = $0.height
                }
            }
        }
        // Only while it holds a trend (open, or closing until it's shut): empty, it took the room a taller panel had
        // during a section switch, so the disk sat low and slid up with the frame.
        .frame(minHeight: 0, maxHeight: diskShown || drawer == nil ? 0 : .infinity, alignment: .top)
        .overlay(alignment: .top) {
            // Without the chrome, `PopoverView` draws this one: it stays through a section switch.
            if drawer != nil, showsChrome { Divider() }
        }
        // A row's tip stays inside the drawer that clips it.
        .tipBounds()
        .clipped()
        .onGeometryChange(for: Bool.self, of: { $0.size.height < 1 }) { shut in
            drawerShut = shut
            emptyShutDrawer()
        }
        .onChange(of: gauge) {
            // A consumers drawer that's no longer selected (closing, or switched away from) stops being the open one
            // at once, though it still draws while it fades or the frame covers it: it no longer reads on the clock's
            // ticks or announces a quit's outcome (`ConsumersModel.isActive`).
            if let consumers = model.consumers, gauge != .consumers(consumers.resource) { model.consumers = nil }
            emptyShutDrawer()
        }
    }

    /// The caches Quick Clean would clear and the disk's largest folders (`DiskDrawer`), the same way: top aligned and
    /// clipped between the disk and the footer, so the frame uncovers it while the disk stays put. It holds the height
    /// only while it has content. No fade: it opens in place and the frame alone uncovers it. The caches continue
    /// their line, so the divider on top shows only without them; it's drawn outside the content, which keeps an
    /// invisible one in its place.
    @ViewBuilder private var diskDrawer: some View {
        ZStack(alignment: .top) {
            if diskShown, let disk {
                VStack(spacing: 0) {
                    if cachesOnTop { caches } else { Divider().hidden() }
                    if !onlyCaches, Self.showsFolders {
                        if cachesOnTop { Divider() }
                        DiskDrawer(disk: disk, bindsScanShortcut: showsChrome) { index in
                            disk.reveal(index)
                            clean?.page.close()  // It takes the folders' place on the page.
                            onOpenWindow(.disk)
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                // What was cleared goes, and the folders move up into its place with the panel's edge.
                .wholeAnimation(
                    WholeMotion.drawerContent,
                    value: cacheRows.map(\.id) + (choosingCaches ? ["choosing"] : [])
                )
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { diskHeight = $0 }
            }
        }
        .frame(minHeight: 0, maxHeight: diskShown ? .infinity : 0, alignment: .top)
        .overlay(alignment: .top) {
            if diskShown, !cachesOnTop, Self.showsFolders { Divider() }
        }
        .tipBounds()
        .clipped()
        .onGeometryChange(for: Bool.self, of: { $0.size.height < 1 }) { shut in
            diskShut = shut
            emptyShutDisk()
        }
        .onChange(of: diskOpen) { emptyShutDisk() }
    }

    // MARK: Quick Clean

    private var cachesOnTop: Bool { !cacheRows.isEmpty }

    private var canExpandDisk: Bool { disk != nil && (Self.showsFolders || cachesOnTop) }

    private var choosingCaches: Bool { onlyCaches || clean?.popover.rows != nil }

    /// The same rows while a check or a run is on: only what it clears goes, when it's done.
    private var cacheRows: [CleanContributor] {
        // A scan checks them again: the last ones are the old disk's.
        guard let clean, disk?.rechecksCaches != true || clean.popover.state != .closed else { return [] }
        let rows = clean.popover.rows ?? (onlyCaches ? heldCaches : clean.presentation.contributors)
        return CleanContributor.fitting(rows, limit: Self.cacheRowLimit)
    }

    /// The last scan's time, Rescan and the largest folders (`DiskDrawer`): hidden for now, at the maintainer's request.
    /// ⌘D still scans, the disk section shows its progress, and the folders are in the window.
    static let showsFolders = false

    /// However many apps there are: the last row stands for the rest, and opens them in the window.
    private static let cacheRowLimit = 6

    @ViewBuilder private var cleanLine: some View {
        if let clean {
            let scanning = disk?.rechecksCaches == true
            // With the disk open a scan's rows come back under the line, so the stack never shows in between.
            QuickCleanLine(
                clean: clean, flow: clean.popover, expanded: diskOpen && (scanning || !cacheRows.isEmpty),
                scanning: scanning,
                // Not while any scan runs, an automatic one included.
                rescan: clean.isRunning || disk?.isRunning == true
                    ? nil : disk.map { disk in { if !clean.isRunning, !clean.isAsking { disk.start() } } }
            )
            .padding(.horizontal, PanelGrid.content)
            .padding(.bottom, PanelGrid.sectionPadding)
            if !choosingCaches, !scanning, clean.presentation.safeAvailability == .incomplete {
                QuickCleanGap(presentation: clean.presentation) { onOpenWindow(.settings) }
                    .padding(.horizontal, PanelGrid.content)
                    .padding(.bottom, PanelGrid.sectionPadding)
            }
        }
    }

    @ViewBuilder private var caches: some View {
        if let clean {
            VStack(alignment: .leading, spacing: 0) {
                if !cacheRows.isEmpty {
                    QuickCleanList(flow: clean.popover, rows: cacheRows, choosing: choosingCaches, shown: diskOpen) {
                        clean.page.open()
                        onOpenWindow(.disk)
                    }
                    .padding(.bottom, PanelGrid.surface)
                }

            }
        }
    }

    /// The disk section, which opens and closes the disk's drawer. No hover highlight (it competed with the cards),
    /// and no selected fill: the open drawer under it says it.
    private func diskButton(_ usage: DiskUsage?) -> some View {
        // Purgeable space counts as used: macOS frees it on its own, and nothing here can.
        // Popover disk readings are live MonitorSampler values, never fixtures, so demo bytes never adjust them.
        let usage = usage.map { $0.freeing(0) }
        let canFilter =
            disk?.hasScan == true && disk?.isRunning == false && !choosingCaches && clean?.page.rows == nil
            && HeaderIdeas.shared.idea.isLayout
        let acts = canExpandDisk || canFilter
        return Button {
            if canFilter, let pointedCategory, let disk {
                disk.requestedCategory = pointedCategory
                onOpenWindow(.disk)
            } else if canExpandDisk {
                toggle(.disk)
            }
        } label: {
            // A running scan (started here or in the window) is the section's own bar meanwhile, drawer open or not,
            // so the popover has one bar.
            DiskSection(
                disk: usage, scan: disk?.blocksBrowsing == true ? disk?.scanProgress : nil,
                breakdown: disk?.breakdown(usage), compact: true,
                holdsHover: resizing, pointedCategory: { pointedCategory = $0 }
            )
            .padding(.horizontal, PanelGrid.content)
            .padding(.vertical, PanelGrid.sectionPadding)
            .contentShape(Rectangle())
        }
        // Always hit-tested, so the bar's hover and tips work whatever a click does; inert, the same view, when nothing.
        .buttonStyle(.still(acts: acts))
        .accessibilityRemoveTraits(acts ? [] : .isButton)
        .accessibilityAddTraits(selection == .disk ? .isSelected : [])
        .accessibilityHint(
            !canExpandDisk ? "" : selection == .disk ? "Hides the app caches" : "Shows the app caches")
    }

    private var header: some View {
        PopoverHeader(section: section, items: headerItems)
    }

    private func gauges(_ state: MonitorState) -> some View {
        // Three equal cards.
        HStack(spacing: PanelGrid.cardGap) {
            gauge(.cpu, share: state.cpu, temperature: state.temperatures?.cpu)
            gauge(.memory, share: state.memoryShare, temperature: nil)
            gauge(.gpu, share: state.gpu, temperature: state.temperatures?.gpu)
        }
        .padding(PanelGrid.surface)
    }

    private func gauge(_ metric: MonitorMetric, share: Double?, temperature: Double?) -> some View {
        let selected = selection?.gaugeDrawer?.metric == metric
        return Button {
            if selected, let selection {
                toggle(selection)
            } else if case .consumers = gauge, let resource = ConsumerResource(metric) {
                open(.consumers(resource))
            } else {
                open(.trend(metric))
            }
        } label: {
            GaugeView(
                title: metric.title, share: share, temperature: temperature,
                showsTemperature: metric.hasTemperature, selected: selected, hovered: hovered == metric)
        }
        .buttonStyle(.still)
        .pointerOver { inside in
            if inside { hovered = metric } else if hovered == metric { hovered = nil }
        }
        .accessibilityLabel(metric.title)
        .accessibilityValue(
            [MonitorFormat.percent(share), metric.hasTemperature ? MonitorFormat.temperature(temperature) : nil]
                .compactMap { $0 }.joined(separator: ", ")
        )
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(selected ? "Hides details" : "Shows trend and top apps")
        .accessibilityAction(named: "Top apps") {
            if let resource = ConsumerResource(metric) { open(.consumers(resource)) }
        }
    }

    /// The drawer's line: what it shows (`CPU activity`, or `Using the most CPU` with its tip) and the Trend | Apps switch,
    /// shared with the Network's charts (`DetailHeader`).
    private func drawerHeader(_ detail: GaugeDrawer) -> some View {
        let mode = Binding<DetailMode>(
            get: {
                if case .consumers = detail { return .apps }
                return .trend
            },
            set: { mode in
                if mode == .apps, let resource = ConsumerResource(detail.metric) {
                    open(.consumers(resource))
                } else {
                    open(.trend(detail.metric))
                }
            })
        // Keep one control mounted and focused through title and body changes.
        let resource: ConsumerResource? =
            if case .consumers(let resource) = detail { resource } else { nil }
        return DetailHeader(
            title: resource?.drawerLine ?? "\(detail.metric.title) activity", tip: resource?.drawerTip, mode: mode)
    }

    private var footer: some View {
        PopoverFooter(onOpenWindow: onOpenWindow)
    }

    nonisolated private struct DrawerMeasurement: Equatable, Sendable {
        let drawer: GaugeDrawer
        let height: CGFloat
    }
}

/// Settings and Quick Capture on the left, the window on the right. Quick Capture starts a capture at once, over a closed
/// popover; its page is in the window. Opening the window never starts a scan.
struct PopoverFooter: View {
    /// For its shortcut, in the tip; nil in a picture of the panel.
    var capture: QuickCapture?
    var onCapture: () -> Void = {}
    /// Its button as under the pointer, in a picture of the panel.
    var litCapture = false
    var update: String?
    /// The update was put off: its icon stays beside Settings, and the button opens the window again.
    var quietUpdate = false
    var onOpenWindow: (WindowSection) -> Void

    var body: some View {
        PanelFooter {
            HStack(spacing: WholeMetrics.rowGap) {
                Button {
                    onOpenWindow(.settings)
                } label: {
                    Image(systemName: WindowSection.settings.symbol)
                }
                .buttonStyle(.inlineQuietCircle)
                .accessibilityLabel("Settings")
                .help("Settings (⌘,)")  // design-lint: allow (icon-only button)
                .keyboardShortcut(",")
                if quietUpdate, let update {
                    Button {
                        UpdateNotice.shared.present()
                    } label: {
                        Image(systemName: "arrow.down.circle.fill")
                    }
                    .buttonStyle(InlineButtonStyle(circular: true))
                    .accessibilityLabel("Update to Whole \(update)")
                    .wholeTip("Update to Whole \(update)")
                }
                if capture?.settings.enabled ?? true {
                    Button {
                        onCapture()
                    } label: {
                        Label {
                            Text("Quick Capture")
                        } icon: {
                            Image(systemName: QuickCapture.symbol)
                        }
                        .font(WholeType.label)
                    }
                    .buttonStyle(InlineButtonStyle(quiet: true, lit: litCapture))
                    .accessibilityLabel("Quick Capture")
                    .wholeAnimation(WholeMotion.hover, value: litCapture)
                    .wholeTip("Copy text from the screen", keys: capture?.activeKeys ?? [])
                }
            }
        } action: {
            let leads = update != nil && !quietUpdate
            ShortcutButton(
                leads ? "Update Whole" : "Open Whole", shortcut: KeyboardShortcut(.return, modifiers: .command)
            ) {
                if leads {
                    UpdateNotice.shared.present()
                } else {
                    onOpenWindow(.disk)
                }
            }
            .wholeTip("Review Whole " + (update ?? ""), enabled: leads)
            .background {
                // Quit has no button any more, but keeps its shortcut while the panel is open; the window's app menu
                // has it too.
                Button("Quit") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
                    .hidden()
            }
        }
    }
}

/// The three gauges (`MonitorMetric`, in WholeKit), each of which can open its trend.
extension MonitorMetric {
    /// CPU and GPU have a temperature; memory and the network don't.
    var hasTemperature: Bool { self == .cpu || self == .gpu }

    var title: String {
        switch self {
        case .cpu: "CPU"
        case .gpu: "GPU"
        case .memory: "RAM"
        case .network: "Network"
        }
    }
}
