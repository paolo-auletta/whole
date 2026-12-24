import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers
import WholeKit

/// What the onboarding window shows, shared between its controller (which feeds it reports and acts on its buttons)
/// and the view.
@Observable final class OnboardingModel {
    var flow: OnboardingFlow
    /// Quick Capture, for its switch, its shortcut and Screen Recording.
    @ObservationIgnored let capture: QuickCapture
    /// The popover's models, for the live preview on "You're set".
    @ObservationIgnored let monitor: MonitorModel
    @ObservationIgnored let network: NetworkModel
    @ObservationIgnored let awake: AwakeModel
    /// Off while the window changes size between the welcome and the other pages, so only an empty window moves.
    var contentShown = true
    /// What the preview on "You're set" shows.
    var stop = TourStop.monitor
    @ObservationIgnored var primary: () -> Void = {}
    @ObservationIgnored var back: () -> Void = {}
    @ObservationIgnored var skip: () -> Void = {}
    @ObservationIgnored var allow: () -> Void = {}
    /// Screen Recording's state changed.
    @ObservationIgnored var recording: (ScreenRecordingAccess) -> Void = { _ in }

    init(
        flow: OnboardingFlow, capture: QuickCapture, monitor: MonitorModel, network: NetworkModel, awake: AwakeModel
    ) {
        self.flow = flow
        self.capture = capture
        self.monitor = monitor
        self.network = network
        self.awake = awake
    }
}

/// The onboarding: Welcome → Tools → Quick Capture → Full Disk Access → Appearance → You're set (only the pages
/// needed; `OnboardingFlow`), in its own window. The welcome is a small centered page. The window then grows, and every
/// other page has its words, its controls and the buttons in a column on the left, on the window itself, beside one
/// picture as tall as the window. Words and pictures hand over (`AnyTransition.handover`), and the dots and the
/// buttons stay where they are.
struct OnboardingView: View {
    let model: OnboardingModel

    /// From the window's top to the dots: past the traffic lights.
    static let top: CGFloat = 72
    /// Around the column, and under the buttons.
    static let margin: CGFloat = 46
    static let bottom: CGFloat = 32
    /// Between a page's words and its controls, and between the dots and the words.
    static let gap: CGFloat = 22

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.wholeTheme) private var theme

    var body: some View {
        let flow = model.flow
        ZStack {
            if flow.step == .welcome {
                welcome.transition(reduceMotion ? .opacity : .identity)
            } else {
                // At its final size while the window grows around it, so nothing in it moves.
                setup(flow)
                    .frame(width: WholeMetrics.onboardingWindow.width, height: WholeMetrics.onboardingWindow.height)
                    .transition(reduceMotion ? .opacity : .identity)
            }
        }
        .opacity(model.contentShown ? 1 : 0)
        .allowsHitTesting(model.contentShown)
        .animation(
            model.contentShown ? WholeMotion.windowContentIn : WholeMotion.windowContentOut, value: model.contentShown
        )
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        .ignoresSafeArea()
        // The one motion Reduce Motion keeps: a page that just switched would read as a glitch, so it cross-fades.
        .animation(reduceMotion ? WholeMotion.crossfade : WholeMotion.page, value: flow.step)
        .onChange(of: model.capture.settings.enabled) { _, enabled in model.flow.capturesText = enabled }
        .onChange(of: model.capture.screenRecording) { _, access in model.recording(access) }
    }

    private func transition(_ flow: OnboardingFlow) -> AnyTransition {
        .onboardingPage(direction: flow.direction, reduceMotion: reduceMotion)
    }

    private var welcome: some View {
        VStack(spacing: Self.gap) {
            AppIconTile(icon: NSApp.applicationIconImage)
            TitleBlock(
                title: "Welcome to Whole",
                text:
                    "Your Mac’s health, storage and a few handy tools, one click away in the menu bar. Setting it up takes a minute.",
                centered: true
            )
            .frame(width: WholeMetrics.onboardingText)
            primaryButton(.welcome).padding(.top, WholeMetrics.boxGap)
        }
    }

    private func setup(_ flow: OnboardingFlow) -> some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: Self.gap) {
                // The welcome isn't one of the steps.
                PageDots(count: flow.steps.count - 1, current: flow.index - 1)
                ZStack(alignment: .topLeading) {
                    page(flow.step)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .id(flow.step)
                        .transition(transition(flow))
                }
                bar(flow)
            }
            .frame(width: WholeMetrics.onboardingColumn)
            .padding(.top, Self.top)
            .padding(.bottom, Self.bottom)
            .frame(maxWidth: .infinity)
            ZStack {
                // The same desktop under every picture, so only what's on it changes.
                AppearanceWallpaper().clipShape(theme.shape(.card))
                picture(flow.step)
                    .id(pictured(flow.step))
                    .transition(.handover(reduceMotion: reduceMotion))
            }
            // In place as the page opens: the gauges filling and the page arriving are two motions at once.
            .environment(\.fillsOnOpen, false)
            .frame(width: WholeMetrics.onboardingPicture)
            .padding([.vertical, .trailing], WholeMetrics.onboardingInset)
        }
    }

    private func page(_ step: OnboardingStep) -> some View {
        VStack(alignment: .leading, spacing: Self.gap) {
            switch step {
            case .welcome: EmptyView()
            case .tools:
                TitleBlock(
                    title: "Pick your tools",
                    text:
                        "Your Mac’s readings are always there. Add what you’ll use, and change it anytime in Settings."
                )
                ToolChoices(capture: model.capture)
            case .quickCapture:
                TitleBlock(
                    title: "Copy text from anywhere",
                    text:
                        "Press the shortcut, drag over any text on your screen, and paste it. It works on videos and pictures too."
                )
                PlainRows {
                    CaptureShortcutRow(capture: model.capture)
                    ScreenRecordingRow(capture: model.capture)
                }
            case .fullDiskAccess:
                TitleBlock(
                    title: "See all of your storage",
                    text:
                        "macOS keeps some folders private. Full Disk Access lets Whole measure them too when it scans your disk."
                )
                PlainRows { FullDiskAccessRow(status: model.flow.status) { model.allow() } }
            case .appearance:
                TitleBlock(title: "Make it yours", text: "Whole changes as you choose.")
                AppearanceChoices()
            case .done:
                TitleBlock(
                    title: "You’re set", text: "Whole lives in your menu bar. Click its ring and everything’s there.")
                TourRows(model: model)
            }
        }
    }

    /// Tools and Appearance show the same picture, which stays when they follow each other.
    private func pictured(_ step: OnboardingStep) -> OnboardingStep { step == .appearance ? .tools : step }

    @ViewBuilder private func picture(_ step: OnboardingStep) -> some View {
        switch step {
        case .welcome: EmptyView()
        case .tools, .appearance:
            MenuBarIllustration(
                preferences: .shared, capture: model.capture, maxScale: MenuBarPreview.illustrationScale)
        case .quickCapture: QuickCaptureSteps(capture: model.capture, scene: true)
        case .fullDiskAccess: ProtectedFoldersPicture(measured: model.flow.status.isGranted)
        case .done:
            ZStack {
                if model.stop == .capture {
                    QuickCaptureSteps(capture: model.capture, scene: true).transition(.handover())
                } else {
                    MenuBarPreview(model: model).transition(.handover())
                }
            }
            .wholeAnimation(WholeMotion.page, value: model.stop)
        }
    }

    private func primaryButton(_ step: OnboardingStep) -> some View {
        Button(Self.primaryLabel(step)) { model.primary() }
            .buttonStyle(.capsule(.primary, leadsOn: true))
            .keyboardShortcut(.defaultAction)
    }

    private func bar(_ flow: OnboardingFlow) -> some View {
        HStack(spacing: WholeMetrics.boxGap) {
            if flow.canGoBack {
                Button("Back") { model.back() }.buttonStyle(.capsule(.secondary))
            }
            Spacer(minLength: 0)
            if flow.canSkip {
                Button("Skip for Now") { model.skip() }.buttonStyle(.capsule(.quiet))
            }
            primaryButton(flow.step).disabled(!flow.canContinue)
        }
    }

    static func primaryLabel(_ step: OnboardingStep) -> String {
        switch step {
        case .welcome: "Get Started"
        case .tools, .quickCapture, .fullDiskAccess, .appearance: "Continue"
        case .done: "Finish"
        }
    }
}

/// An onboarding page's title, in the display style, and its sentence under it, secondary.
private struct TitleBlock: View {
    let title: String
    let text: String
    var centered = false

    /// Between the title and its sentence.
    static let gap: CGFloat = 8

    var body: some View {
        VStack(alignment: centered ? .center : .leading, spacing: Self.gap) {
            Text(title).font(WholeType.display).accessibilityAddTraits(.isHeader)
            Text(text)
                .font(WholeType.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(centered ? .center : .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The three tools, a row and a switch each: the same preferences as Settings ▸ Menu Bar. The picture beside them
/// follows.
struct ToolChoices: View {
    @Bindable var preferences = MenuBarSettingsModel.shared
    let capture: QuickCapture

    var body: some View {
        PlainRows {
            row(
                PopoverSection.network.symbol, "Speed Test", "Test your connection and see which apps use it.",
                $preferences.popover.network)
            row(
                PopoverSection.awake.symbol, "Keep Awake", "Keep your Mac from sleeping, for as long as you choose.",
                $preferences.popover.awake)
            row(
                QuickCapture.symbol, "Quick Capture", "Copy text from anywhere on the screen. Needs Screen Recording.",
                Binding(get: { capture.settings.enabled }, set: capture.setEnabled))
        }
    }

    private func row(_ symbol: String, _ title: String, _ detail: String, _ enabled: Binding<Bool>) -> some View {
        SettingRow(symbol: symbol, title: title) {
            Text(detail).foregroundStyle(.secondary)
        } action: {
            Toggle(title, isOn: enabled)
                .toggleStyle(.switch).controlSize(.small).labelsHidden().clickPointer()
        }
    }
}

/// Settings' three appearance choices as the tools' rows: what's chosen in the row's line, and a small swatch per
/// choice in the switch's place, drawn as what it sets. The window and the picture beside them are the preview.
struct AppearanceChoices: View {
    var body: some View {
        @Bindable var appearance = WholeAppearance.shared
        PlainRows {
            row(
                "circle.lefthalf.filled", "Color Scheme", appearance.mode.line, AppearanceMode.allCases, \.title,
                $appearance.mode, shape: { _ in AppearanceSwatchGrid.disc }, swatch: ModeSwatch.init)
            row(
                "square.on.circle", "Corners", appearance.cornerStyle.line, CornerStyle.allCases, \.title,
                $appearance.cornerStyle,
                shape: { RoundedRectangle(cornerRadius: $0.swatchRadius, style: .continuous) },
                swatch: { _ in WholeColors.track })
            row(
                "square.stack.3d.up", "Surface", appearance.surfaceStyle.line, SurfaceStyle.allCases, \.title,
                $appearance.surfaceStyle, shape: { _ in AppearanceSwatchGrid.disc }, swatch: SurfaceSwatch.init)
        }
    }

    private func row<Value: Hashable, Swatch: View>(
        _ symbol: String, _ title: String, _ line: String, _ values: [Value], _ name: @escaping (Value) -> String,
        _ selection: Binding<Value>, shape: @escaping (Value) -> RoundedRectangle,
        swatch: @escaping (Value) -> Swatch
    ) -> some View {
        SettingRow(symbol: symbol, title: title) {
            Text(line).foregroundStyle(.secondary)
        } action: {
            HStack(spacing: AppearanceSwatchGrid.gap) {
                ForEach(values, id: \.self) { value in
                    AppearanceSwatch(
                        name: name(value), shape: shape(value), selected: selection.wrappedValue == value,
                        select: { selection.wrappedValue = value }
                    ) { swatch(value) }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(title)
        }
    }
}

enum AppearanceSwatchGrid {
    static let side: CGFloat = 32
    /// Around a swatch, so white shows on white and dark on dark.
    static let edge = 0.16
    static let gap: CGFloat = 14
    static let ring: CGFloat = 2
    static let ringGap: CGFloat = 2.5
    static let disc = RoundedRectangle(cornerRadius: side / 2, style: .circular)
    /// The pill on Surface's wallpaper.
    static let pill: CGFloat = 16
}

/// One choice: its picture in its own shape, ringed when chosen, as Settings' appearance tiles.
private struct AppearanceSwatch<Picture: View>: View {
    @State private var hovered = false
    let name: String
    let shape: RoundedRectangle
    let selected: Bool
    let select: () -> Void
    @ViewBuilder let picture: Picture

    private typealias Grid = AppearanceSwatchGrid

    var body: some View {
        let ring = shape.inset(by: -Grid.ringGap - Grid.ring)
        Button(action: select) {
            picture
                .frame(width: Grid.side, height: Grid.side)
                .clipShape(shape)
                .overlay { shape.strokeBorder(.primary.opacity(Grid.edge), lineWidth: WholeMetrics.captureEdgeWidth) }
                .overlay {
                    ring.strokeBorder(
                        selected ? WholeColors.choiceRing : WholeColors.hairline, lineWidth: Grid.ring
                    )
                    .opacity(selected || hovered ? 1 : 0)
                }
                .focusRing(shape)
                .contentShape(Rectangle().inset(by: -Grid.gap / 2))
        }
        .buttonStyle(.still)
        .pointerOver { hovered = $0 }
        .wholeAnimation(WholeMotion.hover, value: hovered)
        .wholeAnimation(WholeMotion.hover, value: selected)
        .wholeTip(name)
        .accessibilityLabel(name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A light disc, a dark one, or both halves.
private struct ModeSwatch: View {
    let mode: AppearanceMode

    init(_ mode: AppearanceMode) { self.mode = mode }

    var body: some View {
        HStack(spacing: 0) {
            AppearanceGrid.windowFill(dark: mode == .dark)
            AppearanceGrid.windowFill(dark: mode != .light)
        }
    }
}

/// The app's own surface in that style over the wallpaper.
private struct SurfaceSwatch: View {
    let style: SurfaceStyle

    init(_ style: SurfaceStyle) { self.style = style }

    var body: some View {
        ZStack {
            AppearanceWallpaper()
            Color.clear
                .frame(width: AppearanceSwatchGrid.pill, height: AppearanceSwatchGrid.pill)
                .wholeSurface(.panel, in: Circle())
                .wholeTheme(WholeTheme(surfaceStyle: style))
        }
    }
}

extension AppearanceMode {
    fileprivate var line: String {
        switch self {
        case .system: "Follows your Mac."
        case .light: "Always light."
        case .dark: "Always dark."
        }
    }
}

extension CornerStyle {
    fileprivate var line: String {
        switch self {
        case .squircle: "Squircle: soft and round."
        case .geometric: "Geometric: crisp and square."
        }
    }

    fileprivate var swatchRadius: CGFloat { self == .squircle ? 12 : 3 }
}

extension SurfaceStyle {
    fileprivate var line: String {
        switch self {
        case .glass: "Liquid Glass: clear and bright."
        case .classic: "Classic: solid and calm."
        }
    }
}

/// What Full Disk Access adds to a scan: the folders macOS protects, locked, then measured once access is there. The
/// sizes are examples.
struct ProtectedFoldersPicture: View {
    let measured: Bool

    private static let folders: [(name: String, app: String, share: Double, size: String)] = [
        ("Messages", "com.apple.MobileSMS", 1, "12.6 GB"),
        ("Mail", "com.apple.mail", 0.4, "4.8 GB"),
        ("Safari", "com.apple.Safari", 0.2, "1.9 GB"),
    ]
    private static let width: CGFloat = 400
    private static let icon: CGFloat = 40
    private static let rowGap: CGFloat = 20
    private static let inset: CGFloat = 24
    private static let radius: CGFloat = 18
    private static let sizeColumn: CGFloat = 60

    private static func icon(_ app: String) -> NSImage {
        let workspace = NSWorkspace.shared
        guard let url = workspace.urlForApplication(withBundleIdentifier: app) else {
            return workspace.icon(for: .folder)
        }
        // Safari in Applications is a link, whose icon has the alias arrow.
        return workspace.icon(forFile: url.resolvingSymlinksInPath().path)
    }

    var body: some View {
        GuidePicture(height: nil) {
            VStack(spacing: Self.rowGap) {
                ForEach(Self.folders, id: \.name) { folder in
                    HStack(spacing: WholeMetrics.boxGap) {
                        Image(nsImage: Self.icon(folder.app))
                            .resizable().frame(width: Self.icon, height: Self.icon)
                        Text(folder.name).font(WholeType.title)
                        Spacer(minLength: 0)
                        ShareSegments(share: measured ? folder.share : 0)
                        ZStack(alignment: .trailing) {
                            Text(folder.size).font(WholeType.label).monospacedDigit().opacity(measured ? 1 : 0)
                            Image(systemName: "lock.fill").font(WholeType.caption).foregroundStyle(.secondary)
                                .opacity(measured ? 0 : 1)
                        }
                        .frame(width: Self.sizeColumn, alignment: .trailing)
                    }
                }
            }
            .padding(Self.inset)
            .frame(width: Self.width)
            .modifier(
                CaptureStepSurface(
                    shape: RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
            )
            .wholeAnimation(WholeMotion.swap, value: measured)
        }
        .accessibilityHidden(true)
    }
}

/// What "You're set" shows of Whole: a tab of the panel, or Quick Capture.
enum TourStop: Hashable {
    case monitor, network, awake, capture

    /// The Mac's readings, then the tools that are on.
    static func stops(_ tabs: [PopoverSection], capturing: Bool) -> [TourStop] {
        tabs.map { tab in
            switch tab {
            case .monitor: .monitor
            case .network: .network
            case .awake: .awake
            }
        } + (capturing ? [.capture] : [])
    }

    var section: PopoverSection {
        switch self {
        case .monitor, .capture: .monitor
        case .network: .network
        case .awake: .awake
        }
    }

    var symbol: String { self == .capture ? QuickCapture.symbol : section.symbol }
}

/// "You're set": what the user has now, a row each. The picture shows the chosen row's own panel. It goes through them
/// once by itself, until a row is clicked.
private struct TourRows: View {
    @Environment(\.wholeTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered: TourStop?
    @State private var picked = false
    let model: OnboardingModel
    var preferences = MenuBarSettingsModel.shared

    private var stops: [TourStop] {
        TourStop.stops(preferences.popover.sections, capturing: model.capture.settings.enabled)
    }

    /// The chosen row's fill, past the column's edge so its symbol stays on it.
    private static let outset: CGFloat = 12

    var body: some View {
        VStack(spacing: WholeMetrics.rowGap) {
            ForEach(stops, id: \.self) { stop in
                Button {
                    picked = true
                    model.stop = stop
                } label: {
                    row(stop)
                        .padding(.horizontal, Self.outset)
                        .background {
                            theme.shape(.card).fill(WholeFill.hover)
                                .opacity(hovered == stop && model.stop != stop ? 1 : 0)
                        }
                        .contentShape(Rectangle())
                }
                .selectionBounds(stop)
                .buttonStyle(.still)
                .focusRing(theme.shape(.card))
                .pointerOver { hovered = $0 ? stop : (hovered == stop ? nil : hovered) }
                .accessibilityAddTraits(model.stop == stop ? .isSelected : [])
            }
        }
        .slidingSelection(model.stop) { theme.shape(.card).fill(WholeFill.selected) }
        .wholeAnimation(WholeMotion.hover, value: hovered)
        .padding(.horizontal, -Self.outset)
        .task(id: picked) {
            guard !picked, !reduceMotion, !WholeMotion.isReduced else { return }
            for stop in stops.dropFirst() + stops.prefix(1) {
                do { try await Task.sleep(for: WholeMotion.tourStop) } catch { return }
                model.stop = stop
            }
        }
        .onDisappear { model.stop = .monitor }
    }

    private func row(_ stop: TourStop) -> some View {
        SettingRow(symbol: stop.symbol, title: title(stop)) {
            Text(detail(stop)).foregroundStyle(.secondary)
        } action: {
            if stop == .capture { Keycap(model.capture.shortcutKeys) }
        }
        .environment(\.inPlainRows, true)
    }

    private func title(_ stop: TourStop) -> String {
        switch stop {
        case .monitor: "Your Mac"
        case .network: "Speed Test"
        case .awake: "Keep Awake"
        case .capture: "Quick Capture"
        }
    }

    private func detail(_ stop: TourStop) -> String {
        switch stop {
        case .monitor: "How it’s doing, and how much space is left."
        case .network: "How fast your connection is right now."
        case .awake: "No sleep for an hour, a night, or until you stop."
        case .capture:
            model.capture.screenRecording == .granted
                ? "Copy text from any app." : "Asks for Screen Recording the first time."
        }
    }
}

/// Where Whole lives, shown rather than told: the top right of a screen, with Whole's ring in the menu bar,
/// highlighted as when it's clicked, and the real panel hanging from it on the tour's tab, fed by the app's own models,
/// with the tools the user turned on, in the look they chose. A live picture, not a control: it takes no clicks or keys.
struct MenuBarPreview: View {
    @Environment(\.wholeTheme) private var theme
    /// Each tab's height, and the panel's: the last one known while a new tab is measured.
    @State private var tabHeights: [PopoverSection: CGFloat] = [:]
    @State private var heldHeight: CGFloat = 0
    private var tabHeight: CGFloat { tabHeights[model.stop.section] ?? heldHeight }
    /// Each tab's first row, where the divider under it goes, as `PopoverView` draws it.
    @State private var firstRow: CGFloat = 0
    let model: OnboardingModel
    var preferences = MenuBarSettingsModel.shared

    static let barHeight: CGFloat = 24
    /// The panel's size on the onboarding's tall pictures (`MenuBarIllustration` too).
    static let illustrationScale: CGFloat = 1.2
    /// Around the ring in its highlight, as the menu bar draws a clicked item.
    static let ringPadding = CGSize(width: 6, height: 2)
    /// The strip and the panel over the wallpaper: enough of it shows for the glass, and the words stay readable.
    static let opacity = 0.84

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .topTrailing) {
                VStack(alignment: .trailing, spacing: PanelPlacement.gap) {
                    strip
                    panel
                        .scaleEffect(Self.illustrationScale, anchor: .topTrailing)
                        .padding(.trailing, PanelPlacement.screenMargin)
                }
            }
            .background { AppearanceWallpaper() }
            .clipShape(theme.shape(.card))
            .allowsHitTesting(false)
            .environment(\.isPanelPicture, true)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Whole’s menu bar panel")
    }

    private var strip: some View {
        HStack(spacing: MenuBarMetrics.chipGap) {
            Spacer(minLength: 0)
            Image(nsImage: MenuBarIcon.image)
                .renderingMode(.template)
                .foregroundStyle(.primary)
                .padding(.horizontal, Self.ringPadding.width)
                .padding(.vertical, Self.ringPadding.height)
                .background(Capsule().fill(WholeFill.selected))
            HStack(spacing: MenuBarMetrics.chipGap) {
                ForEach(MenuBarSettingsGrid.wideExtras, id: \.self) { Image(systemName: $0) }
                Text("9:41").monospacedDigit()
            }
            .font(Font(MenuBarMetrics.font))
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, MenuBarMetrics.chipGap)
        .frame(height: MenuBarSettingsGrid.stripHeight)
        .frame(maxWidth: .infinity)
        .background(WholeSurface.panel.opacity(Self.opacity))
    }

    private var panel: some View {
        let shape = theme.shape(.panel)
        let section = model.stop.section
        return VStack(spacing: 0) {
            PopoverHeader(section: .constant(section), items: preferences.popover.sections)
            Divider()
            // The panel grows and shrinks around its tabs, whose contents hand over in place, clipped to it.
            Color.clear
                .frame(height: tabHeight)
                .overlay(alignment: .top) {
                    ZStack(alignment: .top) {
                        tab(section)
                            .fixedSize(horizontal: false, vertical: true)
                            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
                                if height > 0 { tabHeights[section] = height }
                            }
                            .id(section)
                            .transition(.handover())
                    }
                }
                .clipped()
                .overlay(alignment: .top) { if firstRow > 0 { Divider().offset(y: firstRow) } }
            Divider()
            PopoverFooter(capture: model.capture) { _ in }
        }
        .frame(width: PanelGrid.width)
        .fixedSize()
        .onChange(of: tabHeight) { _, height in heldHeight = height }
        .background {
            shape.fill(WholeSurface.panel.opacity(Self.opacity))
                .wholeSurface(.panel, in: shape)
                .compositingGroup()
                .shadow(
                    color: WholeColors.shadow, radius: WholeMetrics.raisedShadowRadius, y: WholeMetrics.raisedShadowY)
        }
        // The footer, the background and the shadow move with the height, not only what's between them.
        .wholeAnimation(tabHeights.count > 1 ? WholeMotion.page : nil, value: tabHeight)
    }

    @ViewBuilder private func tab(_ section: PopoverSection) -> some View {
        let measure: (CGFloat) -> Void = { if $0 > 0 { firstRow = $0 } }
        switch section {
        case .monitor: StatusPanelView(model: model.monitor, showsChrome: false, onFirstRow: measure)
        case .network: NetworkPanelView(model: model.monitor, network: model.network, onFirstRow: measure)
        case .awake: AwakePanelView(awake: model.awake, onFirstRow: measure)
        }
    }
}

/// Full Disk Access as a `PermissionRow`, saying what's missing. Its symbol is the permission's (`symbol`, Privacy &
/// Security's raised hand), never the drive: the Disk section has that, and a permission isn't a disk.
struct FullDiskAccessRow: View {
    let status: FullDiskAccessStatus
    let allow: () -> Void

    var body: some View {
        PermissionRow(
            symbol: Self.symbol, title: "Full Disk Access", hint: Self.hint(status), granted: status.isGranted,
            allow: allow)
    }

    /// Full Disk Access's symbol wherever it's shown (the onboarding, Settings, the Gallery).
    static let symbol = "hand.raised"

    static func hint(_ status: FullDiskAccessStatus) -> PermissionRow.Hint {
        let name = AppIdentity.name
        switch status {
        case .checking: return .pending("Checking…")
        case .granted: return .note("\(name) can read every folder.")
        case .denied:
            return .action("Drag \(name) into the Full Disk Access list, or turn it on there in System Settings.")
        case .partial(let missing) where !missing.isEmpty:
            return .action(
                "\(name) still can’t read \(Self.list(missing)). Turn on Full Disk Access for \(name) in System Settings."
            )
        case .partial:
            return .action(
                "\(name) can’t read every folder yet. Turn on Full Disk Access for \(name) in System Settings.")
        case .unknown:
            return .error("\(name) couldn’t check its access. System Settings shows it.")
        }
    }

    /// "Mail", "Mail and Safari", "Mail, Messages and Safari", as the user's language joins them.
    static func list(_ names: [String]) -> String {
        ListFormatter.localizedString(byJoining: names)
    }
}

/// The Disk section's notice while Whole knows it can't read some protected folders: the same Allow as the
/// onboarding's, which opens System Settings with the guide.
struct FullDiskAccessBanner: View {
    let status: FullDiskAccessStatus
    let allow: () -> Void

    var body: some View {
        Banner(kind: .warning, message: message, detail: detail) {
            Button("Allow…", action: allow).buttonStyle(.capsule(.secondary))
        }
    }

    private var message: String {
        if case .partial(let missing) = status, !missing.isEmpty {
            return "Whole can’t read \(FullDiskAccessRow.list(missing))."
        }
        return "Whole can’t read every folder."
    }

    private var detail: String {
        if case .partial = status { return "They’re left out until they’re on in Full Disk Access." }
        return "Mail, Messages and Safari data are left out until it has Full Disk Access."
    }
}
