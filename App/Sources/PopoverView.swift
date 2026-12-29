import SwiftUI
import WholeKit

/// The popover's sections, switched from its header (`PopoverHeader`).
extension PopoverSection {
    var title: String {
        switch self {
        case .monitor: "Monitor"
        case .network: "Network"
        case .awake: "Awake"
        }
    }

    var symbol: String {
        switch self {
        case .monitor: MacModel.current.symbol
        case .network: "network"
        case .awake: "cup.and.heat.waves"
        }
    }
}

/// The visible tabs divide the space between the surface edges equally.
struct PopoverHeader: View {
    @Binding var section: PopoverSection
    var items = PopoverSection.allCases

    var body: some View {
        HStack(spacing: 0) {
            if items.count == 1 {
                HStack(spacing: WholeMetrics.boxGap) {
                    Text("Whole").font(WholeType.strong)
                    Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
                        .font(WholeType.label).foregroundStyle(.secondary).monospacedDigit()
                }
                .padding(.horizontal, PanelGrid.surfacePadding)
                .frame(height: SegmentButtonStyle.gridRowHeight)
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
            } else {
                SectionSwitcher(
                    items: items.map { .init(section: $0, title: $0.title, symbol: $0.symbol) },
                    selection: $section)
            }
        }
        .padding(PanelGrid.surface)
    }
}

/// The menu bar popover: the section it shows, the Monitor (`StatusPanelView`), the Network (`NetworkPanelView`) or
/// Keep awake (`AwakePanelView`), in
/// the chrome the sections share, drawn once here so it never moves: the header's switcher and its divider, the divider under
/// the first row (the gauges, the speed test, Keep awake's gauge, the same height), and the footer (`PopoverFooter`) with its divider.
/// Each section reports the height it needs without the chrome; the panel follows the chrome's and the shown section's
/// (`onResize`), its frame the only thing that moves, and the footer rides its bottom edge. Switching changes only the
/// sections' own content, at once and in place, while the frame grows or shrinks to the new one; the gauges show their
/// readings without filling again (`fillsOnOpen`). No layout animation, and the Network charts appear whole (no build-in).
///
/// The Network section counts as the network's trend for the sampling clock (`onTrend(.network)`, its throughput read
/// every second while it shows), and the apps using the network are read only while its Apps view shows (`onApps`);
/// leaving it ends both. The drawer and detail mode are restored on return, without keeping hidden readers alive.
struct PopoverView: View {
    let model: MonitorModel
    /// Last readings held during the panel's closing fade.
    var frozenState: MonitorState?
    let network: NetworkModel
    let awake: AwakeModel
    /// What can be cleaned, for the Monitor's disk drawer.
    let clean: CleanSummaryModel
    var disk: DiskAnalyzerModel?
    @State var section: PopoverSection
    var preferences = MenuBarSettingsModel.shared
    private var tabs: [PopoverSection] { preferences.popover.sections }
    /// A Monitor drawer to open as the panel appears (Debug: `-WholeDebugPanelDrawer`).
    var initialDrawer: PanelDrawer?
    /// Whether the Network section shows its apps as it appears (Debug: `-WholeDebugNetworkApps`).
    var initialApps = false
    var onResize: (CGSize) -> Void = { _ in }
    var onTrend: (MonitorMetric?) -> Void = { _ in }
    var onOpenWindow: (WindowSection) -> Void = { _ in }
    /// Quick Capture, for its shortcut, and starting one from the footer: the panel closes first.
    var capture: QuickCapture?
    var onCapture: () -> Void = {}
    /// The Network's apps showed (true) or hid: the apps using the network are read only while they show.
    var onApps: (Bool) -> Void = { _ in }
    /// The section changed, so the next popover opens on it.
    var onSection: (PopoverSection) -> Void = { _ in }

    /// The shown section's measured height; cleared on every switch so the next visit reports its new height.
    @State private var sectionHeight: CGFloat?
    /// Keep only navigation state between visits. Hidden readers and measurements are discarded.
    @State private var monitorDrawer: PanelDrawer?
    @State private var networkApps = false
    @State private var visit = 0
    /// Each section's first row (the gauges, the speed test), where the shared divider under it goes.
    @State private var firstRows: [PopoverSection: CGFloat] = [:]
    @State private var headerHeight: CGFloat = 0
    @State private var footerHeight: CGFloat = 0
    /// The usage question's, while there's one (`UsageQuestion`).
    @State private var questionHeight: CGFloat = 0
    private let usage = UsageModel.shared
    /// Global ⌘D opens the Monitor's disk drawer (on appear if switching tabs, or in place if Monitor is shown).
    @State private var openDiskOnAppear = false
    @State private var openDiskTrigger = 0

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                PopoverHeader(section: sectionBinding, items: tabs)
                Divider()
            }
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { headerHeight = $0 }
            sections
            if usage.hasQuestion { question }
            VStack(spacing: 0) {
                Divider()
                PopoverFooter(
                    capture: capture, onCapture: onCapture, update: UpdateNotice.shared.version,
                    quietUpdate: UpdateNotice.shared.quiet, onOpenWindow: onOpenWindow)
            }
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { footerHeight = $0 }
        }
        .frame(width: PanelGrid.width)
        .tipBounds()
        .background {
            // Global popover shortcuts: work from any tab, switching to the owning tab and starting the action.
            Group {
                if preferences.popover.network {
                    Button("Test speed") { triggerSpeedTest() }
                        .keyboardShortcut(NetworkPanelView.run)
                }
                if let disk {
                    Button("Analyze disk") { triggerDiskScan() }
                        .keyboardShortcut(DiskAnalyzerModel.scanShortcut)
                    // The folders' own Stop is hidden with them.
                    if !StatusPanelView.showsFolders, section == .monitor, disk.isRunning {
                        Button("Stop scan") { disk.stop() }.keyboardShortcut(DiskDrawer.stop)
                    }
                }
            }
            .hidden()
        }
        .onChange(of: neededHeight, initial: true) { _, height in
            if let height { onResize(CGSize(width: PanelGrid.width, height: height)) }
        }
        #if DEBUG
            .overlay { DebugPointerShown() }
            // `-WholeDebugPopoverSwitch`: the gallery's panel switches sections on a timer, for frame captures.
            .onReceive(NotificationCenter.default.publisher(for: PopoverView.debugToggle)) { _ in
                let all = tabs
                switchSection(to: all[((all.firstIndex(of: section) ?? 0) + 1) % all.count])
            }
        #endif
        .onChange(of: tabs, initial: true) { _, _ in
            switchSection(to: preferences.popover.restored(section))
        }
        .onChange(of: section) { old, new in
            // Leaving Monitor immediately detaches any open consumers drawer so it stops reading on clock ticks;
            // leaving Network closes any open chart.
            if old == .monitor {
                model.consumers = nil
                // Its Quick Clean list stays, but a press of Clean there ends.
                clean.popover.leftView()
            }
            if old == .network { onApps(false) }
            onTrend(new == .network ? .network : nil)
            onSection(new)
        }
    }

    private var sectionBinding: Binding<PopoverSection> {
        Binding(get: { section }, set: { switchSection(to: $0) })
    }

    private func switchSection(to next: PopoverSection, openDisk: Bool = false) {
        guard next != section, tabs.contains(next) else { return }
        sectionHeight = nil
        openDiskOnAppear = openDisk
        visit += 1
        section = next
    }

    private func triggerSpeedTest() {
        switchSection(to: .network)
        if !network.speedTest.isRunning, !network.speedTest.stopping { network.start() }
    }

    private func triggerDiskScan() {
        guard let disk, !clean.isRunning else { return }
        if section == .monitor {
            openDiskTrigger += 1
        } else {
            switchSection(to: .monitor, openDisk: StatusPanelView.showsFolders)
        }
        if !disk.isRunning { disk.start() }
    }

    #if DEBUG
        nonisolated static let debugToggle = Notification.Name("WholeDebugTogglePopoverSection")
    #endif

    /// The chrome and the shown section, once all are measured.
    private var neededHeight: CGFloat? {
        guard headerHeight > 0, footerHeight > 0, let sectionHeight else { return nil }
        guard !asks || questionHeight > 0 else { return nil }
        return headerHeight + sectionHeight + (asks ? questionHeight : 0) + footerHeight
    }

    private var asks: Bool { usage.hasQuestion && usage.question != .closed }
    private var folds: Bool { usage.hasQuestion && usage.question == .closed }

    /// Answered, it takes the room the panel's edge leaves it as that comes up, so the section over it doesn't move.
    private var question: some View {
        UsageQuestion(model: usage) {
            usage.presented = true
            onOpenWindow(.settings)
        }
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { questionHeight = $0 }
        .frame(minHeight: asks ? questionHeight : 0, maxHeight: questionHeight, alignment: .top)
        .clipped()
    }

    private var sections: some View {
        let activeVisit = visit
        return ZStack(alignment: .top) {
            switch section {
            case .monitor:
                StatusPanelView(
                    model: model, frozenState: frozenState, disk: disk, clean: clean, section: sectionBinding,
                    showsChrome: false,
                    initialDrawer: openDiskOnAppear ? .disk : (activeVisit == 0 ? initialDrawer : monitorDrawer),
                    openDiskTrigger: openDiskTrigger,
                    onResize: { if visit == activeVisit { sectionHeight = $0.height } },
                    onTrend: { metric in if visit == activeVisit { onTrend(metric) } },
                    onOpenWindow: onOpenWindow,
                    onFirstRow: { if $0 > 0 { firstRows[.monitor] = $0 } },
                    onDrawer: { if visit == activeVisit { monitorDrawer = $0 } }
                )
                .id(activeVisit)
            case .network:
                NetworkPanelView(
                    model: model, frozenState: frozenState, network: network,
                    initialApps: activeVisit == 0 ? initialApps : networkApps,
                    onResize: { if visit == activeVisit { sectionHeight = $0.height } },
                    onFirstRow: { if $0 > 0 { firstRows[.network] = $0 } },
                    onApps: { open in if visit == activeVisit { networkApps = open; onApps(open) } }
                )
                .id(activeVisit)
            case .awake:
                AwakePanelView(
                    awake: awake,
                    onResize: { if visit == activeVisit { sectionHeight = $0.height } },
                    onFirstRow: { if $0 > 0 { firstRows[.awake] = $0 } }
                )
                .id(activeVisit)
            }
        }
        // Gauges fill only as the popover opens, not on each switch, so a switch shows the section's readings at once.
        .environment(\.fillsOnOpen, activeVisit == 0)
        // Exactly the room the panel has, top aligned and clipped: while the frame grows to a taller section, the
        // section hangs from the header and the frame uncovers it. Without `minHeight: 0` a section taller than the
        // panel overflowed and was centered, so everything jumped up, the header off the top, until the frame caught
        // up.
        .frame(minHeight: 0, maxHeight: folds ? sectionHeight ?? .infinity : .infinity, alignment: .top)
        .clipped()
        .layoutPriority(folds ? 1 : 0)
        .overlay(alignment: .top) {
            // The divider under the first row, the same place in every section: it doesn't fade with them. The sections keep
            // an unseen one in its place.
            // Until the incoming section has measured its row, the other's (the same height) holds it.
            if let first = firstRows[section] ?? firstRows.values.first {
                Divider().offset(y: first)
            }
        }
    }
}
