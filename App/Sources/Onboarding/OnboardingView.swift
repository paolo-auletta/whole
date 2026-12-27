import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers
import WholeKit

/// What the onboarding window shows, shared between its controller (which feeds it reports and acts on its buttons)
/// and the view.
@Observable final class OnboardingModel {
    var flow: OnboardingFlow { didSet { if flow.step != oldValue.step { showTab(for: flow.step) } } }
    /// Quick Capture, for its switch, its shortcut and Screen Recording.
    @ObservationIgnored let capture: QuickCapture
    /// Whether this Mac has a lid, and this build the helper that holds it.
    @ObservationIgnored let canHoldLid: Bool
    /// The tab the picture of the panel shows, and the tool under the pointer.
    var section = PopoverSection.monitor
    var pointed: ToolPage?
    @ObservationIgnored var primary: () -> Void = {}
    @ObservationIgnored var back: () -> Void = {}
    @ObservationIgnored var skip: () -> Void = {}
    @ObservationIgnored var allow: () -> Void = {}
    @ObservationIgnored var allowLid: () -> Void = {}
    /// Screen Recording's state changed.
    @ObservationIgnored var recording: (ScreenRecordingAccess) -> Void = { _ in }

    init(flow: OnboardingFlow, capture: QuickCapture, canHoldLid: Bool = true) {
        self.flow = flow
        self.capture = capture
        self.canHoldLid = canHoldLid
        showTab(for: flow.step)
    }

    /// With the page, so the panel arrives on its tab: Keep Awake's own, and all the colors for the look.
    private func showTab(for step: OnboardingStep) {
        switch step {
        case .keepAwake: section = .awake
        case .appearance: section = .monitor
        default: break
        }
    }
}

/// The onboarding: Welcome → Tools → Quick Capture → Keep Awake → Full Disk Access → Appearance → Usage → You're set (only the
/// pages needed; `OnboardingFlow`), in its own window. The welcome is centered; its picture and words then slide in over the same window, and every
/// other page is a headline (`OnboardingTitle`) over short rows, a card each, on the left, beside one picture as tall as
/// the window. What leaves fades out before what's next fades in, and the dots and the buttons stay where they are.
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
        let started = flow.step != .welcome
        let done = flow.step == .done
        // Both are always there, so the first click has nothing to build and a second one turns the motion around.
        ZStack {
            welcome
                .scaleEffect(started && !reduceMotion ? WholeMotion.welcomeScale : 1)
                .opacity(started ? 0 : 1)
                .animation(arrival(started ? WholeMotion.welcomeOut : WholeMotion.welcomeIn), value: started)
                .disabled(started)
                .accessibilityHidden(started)
            setup(flow, started: started && !done)
                .disabled(!started || done)
                .accessibilityHidden(!started || done)
            // The end answers the welcome: the two sides leave, and what's left is centered.
            if done { finale.transition(reduceMotion ? .opacity : WholeMotion.finale) }
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        .ignoresSafeArea()
        // The one motion Reduce Motion keeps: a page that just switched would read as a glitch, so it cross-fades.
        .animation(reduceMotion ? WholeMotion.crossfade : WholeMotion.page, value: flow.step)
        .onChange(of: model.capture.settings.enabled) { _, enabled in model.flow.capturesText = enabled }
        .onChange(of: MenuBarSettingsModel.shared.popover.awake) { _, on in
            model.flow.holdsLid = on && model.canHoldLid
        }
        .onChange(of: model.capture.screenRecording) { _, access in model.recording(access) }
        #if DEBUG
            .overlay { DebugPointerShown() }
        #endif
    }

    private func transition(_ flow: OnboardingFlow) -> AnyTransition {
        .onboardingPage(direction: flow.direction, reduceMotion: reduceMotion)
    }

    /// The welcome's hand-over to the first page, or a plain cross-fade.
    private func arrival(_ animation: Animation) -> Animation {
        reduceMotion ? WholeMotion.crossfade : animation
    }

    private var welcome: some View {
        VStack(spacing: Self.gap) {
            AppIconTile(icon: NSApp.applicationIconImage)
            OnboardingTitle(words: .init(lead: "Welcome to Whole", rest: "Your Mac, one click away"), centered: true)
            primaryButton(.welcome, active: model.flow.step == .welcome).padding(.top, WholeMetrics.boxGap)
        }
    }

    private var finale: some View {
        VStack(spacing: Self.gap) {
            OnboardingTitle(words: words(.done), centered: true)
            OnboardingFinale(model: model)
            HStack(spacing: WholeMetrics.boxGap) {
                Button("Back") { model.back() }.buttonStyle(.capsule(.secondary))
                primaryButton(.done, active: true)
            }
        }
    }

    private func setup(_ flow: OnboardingFlow, started: Bool) -> some View {
        // Behind the welcome the first page waits, and the last one leaves as it was.
        let step = started ? flow.step : flow.step == .done ? .usage : .tools
        return HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: Self.gap) {
                // The welcome isn't one of the steps.
                PageDots(count: flow.steps.count - 1, current: max(0, flow.index - 1))
                ZStack(alignment: .topLeading) {
                    page(step)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .id(step)
                        .transition(transition(flow))
                }
                bar(flow, step: step, active: started)
            }
            .frame(width: WholeMetrics.onboardingColumn)
            .padding(.top, Self.top)
            .padding(.bottom, Self.bottom)
            .frame(maxWidth: .infinity)
            .offset(x: started || reduceMotion ? 0 : WholeMotion.arrivalWordsShift)
            .opacity(started ? 1 : 0)
            .animation(arrival(started ? WholeMotion.arrivalWords : WholeMotion.welcomeOut), value: started)
            ZStack {
                // The same desktop under every picture, so only what's on it changes.
                AppearanceWallpaper().clipShape(theme.shape(.card))
                picture(step)
                    .id(pictured(step))
                    .transition(reduceMotion ? .opacity : WholeMotion.handOver)
            }
            // In place as the page opens: the gauges filling and the page arriving are two motions at once.
            .environment(\.fillsOnOpen, false)
            .frame(width: WholeMetrics.onboardingPicture)
            .padding([.vertical, .trailing], WholeMetrics.onboardingInset)
            // Solid all the way, from outside the window.
            .offset(x: started || reduceMotion ? 0 : WholeMetrics.onboardingPicture + WholeMetrics.onboardingInset)
            .opacity(started || !reduceMotion ? 1 : 0)
            .animation(arrival(started ? WholeMotion.arrival : WholeMotion.departure), value: started)
        }
    }

    private func page(_ step: OnboardingStep) -> some View {
        VStack(alignment: .leading, spacing: Self.gap) {
            OnboardingTitle(words: words(step))
            OnboardingCards {
                switch step {
                case .welcome, .done: EmptyView()
                case .tools: ToolChoices(model: model)
                case .keepAwake: LidAccessRow(access: model.flow.lid) { model.allowLid() }
                case .quickCapture:
                    CaptureShortcutRow(capture: model.capture)
                    ScreenRecordingRow(capture: model.capture)
                case .fullDiskAccess:
                    FullDiskAccessRow(status: model.flow.status, reopens: model.flow.needsReopen) { model.allow() }
                case .appearance: AppearanceChoices()
                case .usage:
                    UsageRow()
                    UsageNeverRow()
                }
            }
            if step == .usage { UsageNote().padding(.horizontal, WholeMetrics.windowCardInset) }
        }
    }

    private func words(_ step: OnboardingStep) -> PageHead.Words {
        switch step {
        case .welcome: .init(lead: "", rest: "")
        case .tools:
            model.pointed.map { .init(lead: $0.title, rest: $0.does) }
                ?? .init(lead: "Pick your tools", rest: "for the menu bar")
        case .keepAwake: .init(lead: "Stay awake", rest: "even with the lid closed")
        case .quickCapture: .init(lead: "Press", rest: "to copy text", keys: model.capture.shortcutKeys)
        case .fullDiskAccess: .init(lead: "See everything", rest: "that fills your disk")
        case .appearance: .init(lead: "Make it yours", rest: "it changes as you pick")
        case .usage: .init(lead: "Help improve Whole", rest: "only if you want to")
        case .done: .init(lead: "You’re set", rest: "Whole is in your menu bar, and with your agent")
        }
    }

    /// The pages that show the panel share one picture, which stays as they follow each other.
    private func pictured(_ step: OnboardingStep) -> OnboardingStep {
        step == .keepAwake || step == .appearance ? .tools : step
    }

    @ViewBuilder private func picture(_ step: OnboardingStep) -> some View {
        switch step {
        case .welcome, .done: EmptyView()
        case .tools, .keepAwake, .appearance: MenuBarPreview(model: model)
        case .quickCapture: QuickCaptureSteps(capture: model.capture, scene: true)
        case .fullDiskAccess: ProtectedFoldersPicture(measured: model.flow.status.isGranted)
        case .usage: UsagePicture(sharing: UsageModel.shared.isSharing)
        }
    }

    /// `active`: on the side that's showing, so Return never presses the other one's.
    private func primaryButton(_ step: OnboardingStep, active: Bool) -> some View {
        let label = step == .fullDiskAccess && model.flow.asksToReopen ? "Reopen Whole" : Self.primaryLabel(step)
        return Button {
            model.primary()
        } label: {
            ZStack { Text(label).id(label).transition(reduceMotion ? .opacity : WholeMotion.handOver) }
        }
        .buttonStyle(.capsule(.primary, leadsOn: true))
        .keyboardShortcut(active ? .defaultAction : nil)
    }

    private func bar(_ flow: OnboardingFlow, step: OnboardingStep, active: Bool) -> some View {
        HStack(spacing: WholeMetrics.boxGap) {
            Button("Back") { model.back() }.buttonStyle(.capsule(.secondary))
            Spacer(minLength: 0)
            if flow.canSkip {
                Button("Skip for Now") { model.skip() }.buttonStyle(.capsule(.quiet))
                    .transition(reduceMotion ? .opacity : WholeMotion.handOver)
            }
            primaryButton(step, active: active).disabled(!flow.canContinue)
        }
    }

    static func primaryLabel(_ step: OnboardingStep) -> String {
        switch step {
        case .welcome: "Get Started"
        case .tools, .keepAwake, .quickCapture, .fullDiskAccess, .appearance, .usage: "Continue"
        case .done: "Open Whole"
        }
    }
}

/// A page's headline, in the voice of the window's own (`PageHead`): what matters, then the rest under it, quieter. Two
/// lines on every page, so what follows never moves.
private struct OnboardingTitle: View {
    let words: PageHead.Words
    var centered = false

    private static let line: CGFloat = 34

    var body: some View {
        ZStack(alignment: centered ? .center : .leading) {
            VStack(alignment: centered ? .center : .leading, spacing: 0) {
                PageHead.Sentence(words: .init(lead: words.lead, rest: "", keys: words.keys))
                    .frame(height: Self.line)
                Text(words.rest).font(PageHead.font).foregroundStyle(.secondary)
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .frame(height: Self.line)
            }
            .id(words)
            .transition(WholeMotion.handOver)
        }
        .animation(WholeMotion.swap, value: words)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// An onboarding page's rows, each in a card of its own (`SettingsCard`), without a hairline, as the tool pages' cards.
struct OnboardingCards<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        Group(subviews: content) { rows in
            VStack(spacing: SettingsGrid.onboardingCardGap) {
                ForEach(rows) { row in SettingsCard { row } }
            }
        }
        .environment(\.isLayout, true)
        .environment(\.inOnboardingCard, true)
    }
}

/// A row in an onboarding card: a symbol, a name and its control.
private struct OnboardingRow<Control: View>: View {
    let symbol: String
    let title: String
    @ViewBuilder let control: Control

    var body: some View {
        HStack(spacing: WholeMetrics.boxGap) {
            Image(systemName: symbol).font(WholeType.headline).foregroundStyle(.secondary)
                .frame(width: WholeMetrics.boxSymbol).accessibilityHidden(true)
            Text(title).font(WholeType.title)
            Spacer(minLength: WholeMetrics.boxGap)
            control
        }
        .padding(.horizontal, WholeMetrics.windowCardInset)
        .frame(height: SettingsGrid.onboardingRow)
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
    }
}

/// The three tools and a switch each: the same preferences as Settings ▸ Menu Bar. Pointing at one says what it does in
/// the headline and shows it on the panel beside them.
struct ToolChoices: View {
    @Environment(\.wholeTheme) private var theme
    @Bindable var preferences = MenuBarSettingsModel.shared
    let model: OnboardingModel

    var body: some View {
        row(.speed, PopoverSection.network.symbol, $preferences.popover.network)
        row(.awake, PopoverSection.awake.symbol, $preferences.popover.awake)
        row(
            .capture, QuickCapture.symbol,
            Binding(get: { model.capture.settings.enabled }, set: model.capture.setEnabled))
    }

    private func row(_ tool: ToolPage, _ symbol: String, _ enabled: Binding<Bool>) -> some View {
        OnboardingRow(symbol: symbol, title: tool.title) {
            Toggle(tool.title, isOn: enabled)
                .toggleStyle(.switch).controlSize(.small).labelsHidden().clickPointer()
                .accessibilityHint(tool.does)
        }
        .background {
            theme.shape(.card).fill(WholeFill.hover).opacity(model.pointed == tool ? 1 : 0)
                .wholeAnimation(WholeMotion.hover, value: model.pointed == tool)
        }
        .pointerOver { over in
            if over {
                model.pointed = tool
                show(tool)
            } else if model.pointed == tool {
                model.pointed = nil
            }
        }
        // Turned on under the pointer: its tab is there now.
        .onChange(of: enabled.wrappedValue) { _, on in if on, model.pointed == tool { show(tool) } }
    }

    private func show(_ tool: ToolPage) {
        switch tool {
        case .speed: if preferences.popover.network { model.section = .network }
        case .awake: if preferences.popover.awake { model.section = .awake }
        case .capture: model.section = .monitor
        }
    }
}

/// Settings' three appearance choices, a small swatch per choice, drawn as what it sets. The window and the panel beside
/// them are the preview.
struct AppearanceChoices: View {
    var body: some View {
        @Bindable var appearance = WholeAppearance.shared
        row(
            "circle.lefthalf.filled", "Color", AppearanceMode.allCases, \.title, $appearance.mode,
            shape: { _ in AppearanceSwatchGrid.disc }, swatch: ModeSwatch.init)
        row(
            "square.on.circle", "Corners", CornerStyle.allCases, \.title, $appearance.cornerStyle,
            shape: { RoundedRectangle(cornerRadius: $0.swatchRadius, style: .continuous) },
            swatch: { _ in WholeColors.track })
        row(
            "square.stack.3d.up", "Surface", SurfaceStyle.allCases, \.title, $appearance.surfaceStyle,
            shape: { _ in AppearanceSwatchGrid.disc }, swatch: SurfaceSwatch.init)
    }

    private func row<Value: Hashable, Swatch: View>(
        _ symbol: String, _ title: String, _ values: [Value], _ name: @escaping (Value) -> String,
        _ selection: Binding<Value>, shape: @escaping (Value) -> RoundedRectangle,
        swatch: @escaping (Value) -> Swatch
    ) -> some View {
        OnboardingRow(symbol: symbol, title: title) {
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
    static let side: CGFloat = 26
    /// Around a swatch, so white shows on white and dark on dark.
    static let edge = 0.16
    static let gap: CGFloat = 14
    static let ring: CGFloat = 2
    static let ringGap: CGFloat = 2.5
    static let disc = RoundedRectangle(cornerRadius: side / 2, style: .circular)
    /// The pill on Surface's wallpaper.
    static let pill: CGFloat = 14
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

extension CornerStyle {
    fileprivate var swatchRadius: CGFloat { self == .squircle ? 10 : 3 }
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

/// Where Whole lives, shown rather than told: the top right of a screen, with the ring in the menu bar and its panel
/// hanging from it, with the tools that are on, in the chosen look. Its tabs work; the rest is a picture with example
/// readings, so a new Mac has something to show. With `opens` (`OnboardingFinale`) a pointer clicks the ring first, and the
/// panel opens from it.
struct MenuBarPreview: View {
    @Environment(\.wholeTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Each tab's height, and the panel's: the last one known while a new tab is measured.
    @State private var tabHeights: [PopoverSection: CGFloat] = [:]
    @State private var heldHeight: CGFloat = 0
    /// Each tab's first row, where the divider under it goes, as `PopoverView` draws it.
    @State private var firstRow: CGFloat = 0
    @State private var click: Click
    @Bindable var model: OnboardingModel
    let opens: Bool
    /// The panel's size.
    let scale: CGFloat
    let preferences: MenuBarSettingsModel

    init(
        model: OnboardingModel, opens: Bool = false, scale: CGFloat = 1.2,
        preferences: MenuBarSettingsModel = .shared
    ) {
        self.model = model
        self.opens = opens
        self.scale = scale
        self.preferences = preferences
        _click = State(initialValue: opens ? .waiting : .done)
    }

    /// The pointer opening the panel. `done` is the panel open with no pointer, as on the other pages.
    private enum Click { case waiting, aiming, pressed, open, done }

    static let barHeight: CGFloat = 24
    private static let pointerScale: CGFloat = 1.5
    /// Where the pointer comes from, and where on the ring it clicks.
    private static let pointerStart = CGSize(width: -190, height: 260)
    private static let pointerEnd = CGSize(width: 12, height: 10)
    /// Around the ring in its highlight, as the menu bar draws a clicked item.
    private static let ringPadding = CGSize(width: 6, height: 2)
    /// The strip and the panel over the wallpaper: enough of it shows for the glass, and the words stay readable.
    private static let opacity = 0.84

    private var isOpen: Bool { click == .open || click == .done }
    private var section: PopoverSection { preferences.popover.restored(model.section) }
    private var tabHeight: CGFloat { tabHeights[section] ?? heldHeight }

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .topTrailing) {
                VStack(alignment: .trailing, spacing: PanelPlacement.gap) {
                    strip.zIndex(1)
                    panel
                        .scaleEffect(scale, anchor: .topTrailing)
                        .padding(.trailing, PanelPlacement.screenMargin)
                        .opacity(isOpen ? 1 : 0)
                        .wholeAnimation(WholeMotion.swap, value: isOpen)
                }
            }
            .background { AppearanceWallpaper() }
            .clipShape(theme.shape(.card))
            .environment(\.isPanelPicture, true)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Whole’s menu bar panel, with example readings")
            .task(id: opens) { await openFromRing() }
    }

    private func openFromRing() async {
        guard opens, !reduceMotion, !WholeMotion.isReduced else {
            click = .done
            return
        }
        click = .waiting
        do {
            try await Task.sleep(for: WholeMotion.ringWait)
            // Once the panel has gone, so no tab moves while it fades.
            model.section = .monitor
            click = .aiming
            try await Task.sleep(for: WholeMotion.ringReachWait)
            click = .pressed
            try await Task.sleep(for: WholeMotion.ringPress)
            click = .open
            try await Task.sleep(for: WholeMotion.ringLeave)
            click = .done
        } catch { return }
    }

    private var strip: some View {
        HStack(spacing: MenuBarMetrics.chipGap) {
            Spacer(minLength: 0)
            Image(nsImage: MenuBarIcon.image)
                .renderingMode(.template)
                .foregroundStyle(.primary)
                .padding(.horizontal, Self.ringPadding.width)
                .padding(.vertical, Self.ringPadding.height)
                .background {
                    Capsule().fill(WholeFill.selected)
                        .opacity(isOpen || click == .pressed ? 1 : 0)
                        .wholeAnimation(WholeMotion.hover, value: click)
                }
                .overlay(alignment: .topLeading) { pointer }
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
        .allowsHitTesting(false)
    }

    private var pointer: some View {
        Image(nsImage: NSCursor.arrow.image)
            .scaleEffect(Self.pointerScale * (click == .pressed ? WholeMotion.pressScale : 1), anchor: .topLeading)
            .fixedSize()
            .offset(click == .waiting ? Self.pointerStart : Self.pointerEnd)
            .animation(click == .aiming ? WholeMotion.ringReach : nil, value: click)
            .opacity(click == .done ? 0 : 1)
            .animation(WholeMotion.swap, value: click == .done)
            .accessibilityHidden(true)
    }

    private var panel: some View {
        let shape = theme.shape(.panel)
        return VStack(spacing: 0) {
            PopoverHeader(
                section: Binding(get: { section }, set: { model.section = $0 }), items: preferences.popover.sections)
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
                            .transition(WholeMotion.handOver)
                    }
                }
                .clipped()
                .overlay(alignment: .top) { if section != .monitor, firstRow > 0 { Divider().offset(y: firstRow) } }
                .allowsHitTesting(false)
            Divider()
            PopoverFooter(capture: model.capture, litCapture: model.pointed == .capture) { _ in }
                .allowsHitTesting(false)
        }
        .frame(width: PanelGrid.width)
        .fixedSize()
        .environment(\.wholeTypeScale, WholeType.Scale(factor: 1))
        .onChange(of: tabHeight) { _, height in heldHeight = height }
        .background {
            shape.fill(WholeSurface.panel.opacity(Self.opacity))
                .wholeSurface(.panel, in: shape)
                .compositingGroup()
                .shadow(
                    color: WholeColors.shadow, radius: WholeMetrics.raisedShadowRadius, y: WholeMetrics.raisedShadowY)
        }
        .wholeAnimation(WholeMotion.swap, value: section)
        // The footer, the background and the shadow move with the height, not only what's between them.
        .wholeAnimation(tabHeights.count > 1 ? WholeMotion.page : nil, value: tabHeight)
        // A tool turned on or off: its tab comes or goes and the others make room.
        .wholeAnimation(WholeMotion.page, value: preferences.popover.sections)
    }

    @ViewBuilder private func tab(_ section: PopoverSection) -> some View {
        switch section {
        case .monitor: MenuBarSampleMonitor()
        case .network:
            NetworkPanelView(
                model: PanelExample.monitor, network: PanelExample.network,
                onFirstRow: { if $0 > 0 { firstRow = $0 } })
        case .awake:
            // Allowing the lid turns its switch on in the picture.
            let lid = model.flow.lid == .allowed
            AwakePanelView(
                awake: lid ? PanelExample.awakeLidClosed : PanelExample.awake,
                onFirstRow: { if $0 > 0 { firstRow = $0 } })
        }
    }
}

/// Example readings for the panel's Network and Awake tabs, made once. Nothing here reads, tests or holds.
private enum PanelExample {
    static let network = NetworkModel(
        pinned: .init(
            last: .init(
                testedAt: .now, durationMs: 15_800, downloadBitsPerSecond: 348_000_000,
                uploadBitsPerSecond: 70_800_000, idleLatencyMs: 26, interface: nil)))

    /// Two hours, 36 minutes in.
    static let awake = awake(lidClosed: false)
    static let awakeLidClosed = awake(lidClosed: true)

    private static func awake(lidClosed: Bool) -> AwakeModel {
        let start = Date.now - 36 * 60
        return AwakeModel(
            pinned: .init(
                session: .init(startedAt: start, endsAt: start + 7200, duration: .minutes(120), lidClosed: lidClosed),
                lid: lidClosed ? .holding : .off),
            duration: .minutes(120), lidClosed: lidClosed)
    }

    /// Three minutes of traffic: a quiet line with a few downloads.
    static let monitor: MonitorModel = {
        let model = MonitorModel()
        let step = Duration.seconds(3)
        let count = 60
        for index in 0..<count {
            let x = Double(index)
            func bump(_ center: Double, _ width: Double) -> Double { exp(-pow((x - center) / width, 2)) }
            let time = ContinuousClock.now - step * (count - 1 - index)
            let rate = NetworkRate(
                download: 1e6 * (3 + sin(x / 2) + 46 * bump(16, 3) + 82 * bump(37, 4) + 30 * bump(51, 2.5)),
                upload: 1e6 * (1 + 0.4 * sin(x / 3) + 9 * bump(24, 3) + 17 * bump(44, 3.5)))
            guard
                let ticket = model.state.beginTick(
                    at: time, cadence: .init(focused: step, base: step), readCPU: { nil })
            else { continue }
            _ = model.state.finish(ticket, readings: .init(temperatures: nil, network: rate, measuredAt: time))
        }
        return model
    }()
}

/// The lid helper as a `PermissionRow`, named as its list in Login Items.
struct LidAccessRow: View {
    let access: LidAccess
    let allow: () -> Void

    var body: some View {
        PermissionRow(
            symbol: "laptopcomputer", title: "Background Activity", hint: hint, granted: access == .allowed,
            allow: allow)
    }

    private var hint: PermissionRow.Hint {
        switch access {
        case .checking: .pending("Checking…")
        case .needsApproval: .note("You turn it on in System Settings")
        case .allowed: .note("Ready when you close the lid")
        case .unavailable: .error("Its helper didn’t answer")
        }
    }
}

/// Full Disk Access as a `PermissionRow`, saying what's missing. Its symbol is the permission's (`symbol`, Privacy &
/// Security's raised hand), never the drive: the Disk section has that, and a permission isn't a disk.
struct FullDiskAccessRow: View {
    @Environment(\.inOnboardingCard) private var brief
    let status: FullDiskAccessStatus
    /// Granted, once Whole reopens.
    var reopens = false
    let allow: () -> Void

    var body: some View {
        PermissionRow(
            symbol: Self.symbol, title: "Full Disk Access", hint: hint, granted: status.isGranted,
            allow: allow)
    }

    private var hint: PermissionRow.Hint {
        switch status {
        case .denied where brief: .note("You turn it on in System Settings")
        case .granted where reopens: .action("Reopen \(AppIdentity.name) to finish")
        case .granted where brief: .note("Every folder counts")
        default: Self.hint(status)
        }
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
