import AppKit
import SwiftUI
import WholeKit

/// Uses the same template as the real status button, like onboarding's ring illustration.
struct MenuBarItemIllustration: View {
    let chips: [MenuBarActivity.Chip]
    var settings = MenuBarActivitySettings()
    var selected = false

    var body: some View {
        let parts = MenuBarActivityContent.statusParts(MenuBarActivity.style(chips, settings: settings))
        Image(nsImage: MenuBarActivityContent.image(parts, position: settings.position, selection: selected ? 1 : nil))
            .renderingMode(.template)
            .foregroundStyle(.primary)
            .accessibilityHidden(true)
    }
}

enum MenuBarSettingsGrid {
    static let stripHeight: CGFloat = 28
    static let stripOpacity = 0.84
    static let controlWidth: CGFloat = 240
    static let sample: [MenuBarActivity.Chip] = [.init(kind: .disk, text: "42%"), .init(kind: .awake, text: "1h 24m")]
    static let extras = ["wifi", "battery.100percent", "switch.2"]
    static let wideExtras = ["moon.fill", "magnifyingglass"] + extras
}

/// The menu bar uses real preferences with a fixed set of example readings.
struct MenuBarSettingsCard: View {
    @Environment(\.wholeTypeScale) private var typeScale
    let preferences: MenuBarSettingsModel
    let capture: QuickCapture

    init(preferences: MenuBarSettingsModel, capture: QuickCapture) {
        self.capture = capture
        #if DEBUG
            self.preferences =
                UserDefaults.standard.bool(forKey: "WholeDebugMenuBarMotion")
                ? Self.recordingPreferences : preferences
        #else
            self.preferences = preferences
        #endif
    }

    #if DEBUG
        private static let recordingPreferences = MenuBarSettingsModel(
            defaults: AppDelegate.scratchDefaults(name: "dev.whole.debug.menuBarMotion"))
    #endif

    var body: some View {
        HStack(alignment: .top, spacing: AppearanceGrid.gap) {
            MenuBarIllustration(preferences: self.preferences, capture: capture)
            AppearanceCard { controls }.fixedSize()
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var controls: some View {
        @Bindable var model = preferences
        return VStack(alignment: .leading, spacing: typeScale.scaled(AppearanceGrid.gap)) {
            controlGroup("Activity Position") {
                SegmentedControl(
                    items: MenuBarActivitySettings.Position.allCases.map { .init(value: $0, title: $0.title) },
                    selection: Binding(
                        get: { preferences.settings.position },
                        set: { preferences.update(.init(position: $0, show: preferences.settings.show)) }),
                    label: "Activity Position", equalWidths: true)
            }
            controlGroup("Activity Style") {
                SegmentedControl(
                    items: MenuBarActivitySettings.Show.allCases.map { .init(value: $0, title: $0.title) },
                    selection: Binding(
                        get: { preferences.settings.show },
                        set: { preferences.update(.init(position: preferences.settings.position, show: $0)) }),
                    label: "Activity Style", equalWidths: true
                )
                .disabled(preferences.settings.position == .hidden)
            }
            Divider()
            controlGroup("Tools") {
                VStack(spacing: WholeMetrics.boxGap) {
                    tool("Monitor", symbol: PopoverSection.monitor.symbol)
                    tool("Speed Test", symbol: PopoverSection.network.symbol, enabled: $model.popover.network)
                    tool("Keep Awake", symbol: PopoverSection.awake.symbol, enabled: $model.popover.awake)
                    tool(
                        "Quick Capture", symbol: QuickCapture.symbol,
                        enabled: Binding(get: { capture.settings.enabled }, set: capture.setEnabled))
                }
            }
        }
        .frame(width: MenuBarSettingsGrid.controlWidth, alignment: .leading)
    }

    private func tool(_ title: String, symbol: String, enabled: Binding<Bool>? = nil) -> some View {
        HStack(spacing: WholeMetrics.boxGap) {
            Image(systemName: symbol).foregroundStyle(.secondary)
                .frame(width: WholeMetrics.boxSymbol).accessibilityHidden(true)
            Text(title).font(typeScale.body)
            Spacer()
            if let enabled {
                Toggle(title, isOn: enabled)
                    .toggleStyle(.switch).controlSize(.small).labelsHidden().clickPointer()
            } else {
                Text("Always shown").font(typeScale.caption).foregroundStyle(.secondary)
            }
        }
        .frame(minHeight: 22)
        .accessibilityElement(children: .combine)
    }

    private func controlGroup<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: typeScale.scaled(WholeMetrics.boxGap)) {
            Text(title).font(typeScale.strong).accessibilityAddTraits(.isHeader)
            content()
                .frame(width: MenuBarSettingsGrid.controlWidth, alignment: .leading)
        }
    }
}

/// The corner of a screen with Whole's ring and its panel, as the preferences set them, with example readings. Settings'
/// Menu Bar card and the onboarding's Tools and Appearance pages share it.
struct MenuBarIllustration: View {
    @Environment(\.wholeTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var displayed: MenuBarActivitySettings?
    @State private var visible = true
    @State private var extrasWidth: CGFloat = 0
    @State private var sampleHeight: CGFloat = PanelGrid.width
    let preferences: MenuBarSettingsModel
    let capture: QuickCapture
    /// The panel's largest size, as a share of the real one's.
    var maxScale: CGFloat = 0.9

    // Render the status glyphs once per choice. Only offsets and opacity change between frames.
    var body: some View {
        let settings = displayed ?? preferences.settings
        let parts = MenuBarActivityContent.parts(MenuBarActivity.style(MenuBarSettingsGrid.sample, settings: settings))
        let chips = MenuBarActivityContent.image(parts, position: settings.position, includesRing: false)
        let trailing = settings.position == .right ? chips.size.width : 0
        let ring = MenuBarIcon.size.width
        let span = visible && !parts.isEmpty ? chips.size.width : 0
        let shape = theme.shape(.panel)
        return Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                GeometryReader { proxy in
                    let screen = CGRect(origin: .zero, size: proxy.size)
                    let available =
                        screen.height - MenuBarSettingsGrid.stripHeight - PanelPlacement.gap - WholeMetrics.inset
                    let scale = max(
                        0,
                        min(
                            maxScale, available / sampleHeight,
                            (screen.width - 2 * PanelPlacement.screenMargin) / PanelGrid.width))
                    let width = PanelGrid.width * scale
                    let x = screen.width - extrasWidth - 2 * MenuBarMetrics.chipGap - trailing - ring
                    let item = CGRect(
                        x: x + (ring - MenuBarIcon.outer.width) / 2, y: 0,
                        width: MenuBarIcon.outer.width, height: MenuBarSettingsGrid.stripHeight)
                    let origin = PanelPlacement.origin(
                        for: CGSize(width: width, height: 0), item: item, screen: screen, visible: screen,
                        overhang: PanelGrid.content * scale)
                    ZStack(alignment: .topLeading) {
                        AppearanceWallpaper()
                        HStack(spacing: MenuBarMetrics.chipGap) {
                            ZStack(alignment: .trailing) {
                                if !parts.isEmpty {
                                    Image(nsImage: chips).renderingMode(.template)
                                        .fixedSize()
                                        .offset(x: settings.position == .left ? -ring : 0)
                                        .opacity(visible ? 1 : 0)
                                        .wholeAnimation(WholeMotion.step, value: visible)
                                        .transition(.identity)
                                }
                                Image(nsImage: MenuBarIcon.image).renderingMode(.template)
                                    .background {
                                        Capsule().fill(WholeFill.selected)
                                            .frame(
                                                width: ring + 2 * MenuBarMetrics.highlightInset + span,
                                                height: MenuBarPreview.barHeight
                                            )
                                            .offset(x: (settings.position == .left ? -span : span) / 2)
                                            .wholeAnimation(WholeMotion.step, value: visible)
                                    }
                                    .offset(x: -trailing)
                                    .wholeAnimation(WholeMotion.hover, value: trailing)
                            }
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            HStack(spacing: MenuBarMetrics.chipGap) {
                                let extras =
                                    screen.width >= PanelGrid.width + 2 * PanelGrid.content
                                    ? MenuBarSettingsGrid.wideExtras : MenuBarSettingsGrid.extras
                                ForEach(extras, id: \.self) { Image(systemName: $0) }
                                Text("9:41").monospacedDigit()
                            }
                            .fixedSize()
                            .font(Font(MenuBarMetrics.font))
                            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { extrasWidth = $0 }
                            .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, MenuBarMetrics.chipGap)
                        .frame(height: MenuBarSettingsGrid.stripHeight)
                        .background(WholeSurface.panel.opacity(MenuBarSettingsGrid.stripOpacity))
                        MenuBarSamplePanel(items: preferences.popover.sections, capture: capture)
                            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
                                if height > 0 { sampleHeight = height }
                            }
                            .background {
                                // Only the backdrop casts a shadow. Keep the miniature legible even when the
                                // window server cannot sample the wallpaper behind the glass.
                                shape.fill(WholeSurface.panel.opacity(MenuBarSettingsGrid.stripOpacity))
                                    .wholeSurface(.panel, in: shape)
                                    .compositingGroup()
                                    .shadow(
                                        color: WholeColors.shadow, radius: WholeMetrics.raisedShadowRadius,
                                        y: WholeMetrics.raisedShadowY)
                            }
                            .scaleEffect(scale, anchor: .topLeading)
                            .frame(width: width, height: 0, alignment: .topLeading)
                            .offset(x: origin.x, y: MenuBarSettingsGrid.stripHeight + PanelPlacement.gap)
                            .wholeAnimation(WholeMotion.hover, value: trailing)
                    }
                }
            }
            .clipShape(theme.shape(.card))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task(id: preferences.settings) {
                let next = preferences.settings
                guard let displayed, !reduceMotion, !WholeMotion.isReduced else {
                    self.displayed = next
                    visible = true
                    return
                }
                // Cancel on a new selection. Keep the current image until it has fully faded.
                do {
                    if displayed.position != .hidden {
                        visible = false
                        try await Task.sleep(for: .seconds(WholeMotion.activityFade))
                    }
                    visible = false
                    self.displayed = next
                    try await Task.sleep(for: .seconds(WholeMotion.activityFade))
                    visible = true
                } catch { return }
            }
            .task {
                #if DEBUG
                    if UserDefaults.standard.bool(forKey: "WholeDebugMenuBarMotion") {
                        let steps: [MenuBarActivitySettings] = [
                            .init(position: .left), .init(position: .left, show: .iconOnly),
                            .init(position: .left), .init(position: .left, show: .valueOnly),
                            .init(position: .hidden, show: .valueOnly), .init(), .init(position: .left), .init(),
                        ]
                        try? await Task.sleep(for: .seconds(2))
                        for settings in steps {
                            guard !Task.isCancelled else { return }
                            preferences.update(settings)
                            try? await Task.sleep(for: .milliseconds(650))
                        }
                    }
                #endif
            }
    }
}

/// No sampler, disk scan or activity clock. Onboarding still owns its live StatusPanelView.
private struct MenuBarSamplePanel: View {
    let items: [PopoverSection]
    let capture: QuickCapture

    private static let disk = DiskUsage(
        totalBytes: 512_000_000_000, availableBytes: 146_000_000_000, purgeableBytes: nil)
    private static let mix: DiskCategoryTotals = {
        var totals = DiskCategoryTotals()
        totals[.apps] = 128_000_000_000
        totals[.documents] = 87_000_000_000
        totals[.media] = 64_000_000_000
        totals[.developer] = 46_000_000_000
        totals[.other] = 15_000_000_000
        totals[.system] = 26_000_000_000
        return totals
    }()

    var body: some View {
        VStack(spacing: 0) {
            PopoverHeader(section: .constant(.monitor), items: items)
            Divider()
            HStack(spacing: PanelGrid.cardGap) {
                gauge(.cpu, share: 0.24, temperature: 47)
                gauge(.memory, share: 0.63)
                gauge(.gpu, share: 0.38, temperature: 41)
            }
            .padding(PanelGrid.surface)
            Divider()
            DiskSection(
                disk: Self.disk, breakdown: .init(Self.mix, usedBytes: Self.mix.total, wholeDisk: true), compact: true
            )
            .environment(\.diskCategoryRanking, .init(Self.mix))
            .padding(.horizontal, PanelGrid.content)
            .padding(.vertical, PanelGrid.sectionPadding)
            HStack(spacing: SizeRow.Density.compact.iconGap) {
                IconTile(icon: .symbol("shippingbox.fill"), side: IconTile.side)
                Text("7.2 GB in caches").font(WholeType.body).monospacedDigit()
                Spacer()
                Text("Quick Clean").font(WholeType.label)
            }
            .padding(.horizontal, PanelGrid.content)
            .padding(.bottom, PanelGrid.sectionPadding)
            Divider()
            PopoverFooter(capture: capture) { _ in }
        }
        .frame(width: PanelGrid.width)
        .fixedSize()
        .environment(\.wholeTypeScale, WholeType.Scale(factor: 1))
        // A tool turned on or off: its tab comes or goes and the others make room.
        .wholeAnimation(WholeMotion.page, value: items)
        .wholeAnimation(WholeMotion.swap, value: capture.settings.enabled)
    }

    private func gauge(_ metric: MonitorMetric, share: Double, temperature: Double? = nil) -> some View {
        GaugeView(
            title: metric.title, share: share, temperature: temperature,
            showsTemperature: metric.hasTemperature, selected: false, hovered: false)
    }
}

/// Settings and the tool pages edit the exact same preference.
struct PopoverTabRow: View {
    @Bindable var preferences: MenuBarSettingsModel
    let network: Bool

    var body: some View {
        let tab = network ? PopoverSection.network : .awake
        let title = network ? "Show Speed Test in Menu Bar" : "Show Keep Awake in Menu Bar"
        SettingRow(symbol: tab.symbol, title: title) {
            Text(
                network
                    ? "Test your speed and see live traffic from the Network tab."
                    : "Start a timer or add time from the Awake tab."
            )
            .foregroundStyle(.secondary)
        } action: {
            Toggle(title, isOn: network ? $preferences.popover.network : $preferences.popover.awake)
                .labelsHidden().toggleStyle(.switch).controlSize(.small).clickPointer()
        }
    }
}
