import AppKit
import SwiftUI
import WholeKit

/// Whole's settings, a page of the window (⌘,) rather than a window of their own (docs/design/README.md, "Settings").
/// A page that scrolls as a whole (`WindowScrollPage`), one column of groups, each a title over its content.
/// Appearance comes first with cards for color scheme, corners, surface and motion.
/// Menu Bar configures activities and tools. Permissions groups disk, screen, agent and login access. Rows
/// sit in `SettingsCard`s. The layout is the same at every width: only the column's width changes. Titles and cards share the column's edges, which are the window bar's too.
/// Quick capture is set up on the Tools page (`ToolsSection`).
struct SettingsSection: View {
    @Environment(\.wholeTypeScale) private var typeScale
    let state: WindowState

    var body: some View {
        WindowScrollPage(title: WindowSection.settings.title) {
            VStack(alignment: .leading, spacing: typeScale.scaled(SettingsGrid.groupGap)) {
                SettingsGroup("Appearance") {
                    AppearanceCards()
                    SettingsCard { ReduceMotionRow() }
                }
                SettingsGroup("Menu Bar") {
                    MenuBarSettingsCard(preferences: .shared, capture: state.capture)
                }
                SettingsGroup("Permissions") { AccessSettingsCard(state: state) }
                Text(mono: Self.version, typeScale.mono(WholeType.Mono.label))
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// `Whole 0.1.0 (12)`, the bundle's version and build.
    static var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let short = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String
        return "\(AppIdentity.name) \(short)" + (build.map { " (\($0))" } ?? "")
    }

    /// System Settings on Login Items & Extensions, with the guide over it.
    static func openLoginItems() {
        PermissionGuide.show(.openAtLogin)
    }
}

struct AccessSettingsCard: View {
    let state: WindowState

    var body: some View {
        VStack(spacing: AppearanceGrid.gap) {
            access
            SettingsCard {
                UsageRow(showsMessage: true)
                UsageNeverRow()
            }
        }
    }

    private var access: some View {
        SettingsCard {
            FullDiskAccessRow(status: state.access.status) { state.requestAccess() }
            ScreenRecordingRow(capture: state.capture)
            AgentAccessRow()
            SettingRow(symbol: "power", title: "Open at Login") {
                Text("Choose whether \(AppIdentity.name) opens when you log in to your Mac.")
                    .foregroundStyle(.secondary)
            } action: {
                Button("Open Login Items…") { SettingsSection.openLoginItems() }
                    .buttonStyle(.capsule(.secondary)).fixedSize()
            }
        }
    }
}

/// A group on a page that scrolls (Settings, Tools, Agents): its title (`groupTitle`) over what it holds
/// (`SettingsGrid`).
struct SettingsGroup<Content: View>: View {
    @Environment(\.wholeTypeScale) private var typeScale
    let title: String
    @ViewBuilder var content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: typeScale.scaled(SettingsGrid.titleGap)) {
            Text(title).font(typeScale.groupTitle).accessibilityAddTraits(.isHeader)
            content
        }
    }
}

/// Whole's small tools, which work anywhere on the Mac (docs/design/README.md, "Tools"): a card each, with what it's
/// doing and its one action, then Quick Capture's steps and options, as it's the only one set up here. The popover has
/// the rest of the speed test and Keep Awake, and it's the same test and the same run.
struct ToolsSection: View {
    @Environment(\.wholeTypeScale) private var typeScale
    let state: WindowState

    var body: some View {
        WindowScrollPage(title: WindowSection.tools.title) {
            Text("Small things that work anywhere")
        } content: {
            VStack(alignment: .leading, spacing: typeScale.scaled(SettingsGrid.groupGap)) {
                HStack(spacing: AppearanceGrid.gap) {
                    capture
                    speedTest
                    awake
                }
                .fixedSize(horizontal: false, vertical: true)
                SettingsGroup("Quick Capture") {
                    QuickCaptureSteps(capture: state.capture)
                    QuickCaptureSettingsGroup(capture: state.capture)
                }
            }
        }
    }

    private var capture: some View {
        ToolCard(symbol: QuickCapture.symbol, title: "Quick Capture", detail: "Copy text from the screen") {
            if let keys = state.capture.activeKeys { CardShortcut(keys: keys) }
        } action: {
            if state.capture.settings.enabled {
                Button("Try") { state.capture.start() }
                    .accessibilityLabel("Try Quick Capture")
            }
        }
    }

    private var speedTest: some View {
        let test = state.network.speedTest
        return TimelineView(.everyMinute) { context in
            ToolCard(
                symbol: "gauge.with.dots.needle.50percent", title: "Speed Test",
                detail: test.words(now: context.date), failed: test.isFailure
            ) {
                if test.progress == nil, let download = test.last?.downloadBitsPerSecond {
                    Text(mono: "↓ \(NetworkFormat.rate(Double(download)))", typeScale.mono(WholeType.Mono.label))
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Download \(NetworkFormat.rate(Double(download)))")
                }
            } action: {
                if test.isRunning || test.stopping {
                    Button("Stop") { state.network.stop() }.disabled(test.stopping)
                } else {
                    Button("Test") { state.network.start() }.accessibilityLabel("Test speed")
                }
            }
        }
    }

    private var awake: some View {
        let snapshot = state.awake.snapshot
        return ToolCard(
            symbol: "cup.and.heat.waves", title: "Keep Awake",
            detail: snapshot.failed ? "Couldn’t start" : snapshot.session?.span ?? "Sleeps as usual",
            failed: snapshot.failed
        ) {
            EmptyView()
        } action: {
            Toggle(
                "Keep Awake",
                isOn: Binding(get: { snapshot.isOn }, set: { $0 ? state.awake.start() : state.awake.stop() })
            )
            .toggleStyle(.switch)
            .controlSize(.small)
            .labelsHidden()
            .clickPointer()
        }
    }
}

/// A tool as a card: its symbol, name and what it's doing over its one action, with a fact beside it.
struct ToolCard<Fact: View, Action: View>: View {
    @Environment(\.wholeTypeScale) private var typeScale
    let symbol: String
    let title: String
    let detail: String
    var failed = false
    @ViewBuilder var fact: Fact
    @ViewBuilder var action: Action

    /// The symbol's box, and the least between the words and the action.
    private static var symbolHeight: CGFloat { 24 }
    private static var actionGap: CGFloat { 18 }

    var body: some View {
        AppearanceCard {
            VStack(alignment: .leading, spacing: 0) {
                Image(systemName: symbol)
                    .font(typeScale.headline)
                    .foregroundStyle(.secondary)
                    .frame(height: typeScale.scaled(Self.symbolHeight))
                    .accessibilityHidden(true)
                Text(title).font(typeScale.title).padding(.top, typeScale.scaled(WholeMetrics.sectionGap))
                Text(detail)
                    .font(typeScale.caption)
                    .monospacedDigit()
                    .foregroundStyle(failed ? WholeColors.errorText : .secondary)
                    .lineLimit(1)
                    .truncationTip(detail)
                    .padding(.top, WholeMetrics.lineGap)
                Spacer(minLength: typeScale.scaled(Self.actionGap))
                HStack(spacing: WholeMetrics.boxGap) {
                    fact
                    Spacer(minLength: 0)
                    action.buttonStyle(.capsule(.secondary)).fixedSize()
                }
                .frame(height: typeScale.scaled(CapsuleButtonStyle.height))
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// Access applies only to disk cleanup. Both window layouts keep it with the prompt it changes.
struct AgentPromptCards: View {
    let state: WindowState
    var model = AgentAccessModel.shared

    var body: some View {
        VStack(spacing: AppearanceGrid.gap) {
            SettingsCard {
                AgentPromptRow(state: state, prompt: .disk, model: model)
                AgentAccessRow(model: model, title: "Cleanup permissions")
            }
            SettingsCard {
                ForEach(AgentPrompt.allCases.filter { $0 != .disk }, id: \.self) { prompt in
                    AgentPromptRow(state: state, prompt: prompt, model: model)
                }
            }
        }
    }
}

struct AgentPromptRow: View {
    let state: WindowState
    let prompt: AgentPrompt
    var model = AgentAccessModel.shared

    var body: some View {
        SettingRow(symbol: "text.bubble", title: prompt.question) {
            Text(prompt.detail).foregroundStyle(.secondary)
        } action: {
            CopyPromptButton(title: "Copy", prompt: prompt, kind: .secondary, model: model) {
                state.disk.toast = .promptNotCopied
            }
        }
    }
}

/// What the user's coding agents can do with Whole (docs/design/README.md, "Agents"): questions to copy and paste, each
/// for one of Whole's skills, and which agents have them.
struct AgentsSection: View {
    @Environment(\.wholeTypeScale) private var typeScale
    let state: WindowState

    @State private var agents: [AgentSkills] = []

    var body: some View {
        WindowScrollPage(title: WindowSection.agents.title) {
            Text("What your coding agents can do with \(AppIdentity.name)")
        } content: {
            VStack(alignment: .leading, spacing: typeScale.scaled(SettingsGrid.groupGap)) {
                SettingsGroup("Ask your agent") {
                    AgentPromptCards(state: state)
                }
                if !agents.isEmpty {
                    SettingsGroup("On this Mac") {
                        SettingsCard {
                            ForEach(agents) { agent in
                                SettingRow(symbol: WindowSection.agents.symbol, title: agent.agent.name) {
                                    Text(Self.skills(agent)).foregroundStyle(.secondary)
                                } action: {
                                    if agent.isComplete {
                                        Label("Ready", systemImage: "checkmark").font(typeScale.strong)
                                            .foregroundStyle(WholeColors.granted)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        .task {
            agents = await Task.detached {
                userHomeDirectory().map { AgentSkills.installed(home: URL(filePath: $0)) } ?? []
            }.value
        }
    }

    static func words(_ agents: [AgentSkills]) -> PageHead.Words {
        let names = agents.filter(\.isComplete).map(\.agent.name)
        guard !names.isEmpty else { return .init(lead: "Your agents", rest: "can know your Mac") }
        // More than two don't fit the headline, and the page lists them.
        guard names.count < 3 else { return .init(lead: "Your agents", rest: "are ready") }
        return .init(lead: names.formatted(.list(type: .and)), rest: names.count == 1 ? "is ready" : "are ready")
    }

    static func skills(_ agent: AgentSkills) -> String {
        switch agent.count {
        case 0: "Doesn’t have \(AppIdentity.name)’s skills yet"
        case AgentSkills.shipped.count: "Has all \(agent.count) of \(AppIdentity.name)’s skills"
        default: "Has \(agent.count) of \(AppIdentity.name)’s \(AgentSkills.shipped.count) skills"
        }
    }
}

extension Toast {
    static var promptNotCopied: Toast {
        Toast(symbol: "exclamationmark.circle", message: "Couldn’t copy the prompt")
    }
}

/// Copies a prompt and says so in its own place, in its own width, so nothing beside it moves.
struct CopyPromptButton: View {
    let title: String
    let prompt: AgentPrompt
    let kind: CapsuleButtonStyle.Kind
    let model: AgentAccessModel
    let failed: () -> Void

    @State private var copied = false
    @State private var clicks = 0

    var body: some View {
        Button(action: copy) {
            ZStack {
                Text(title).opacity(copied ? 0 : 1)
                if copied { CopiedLabel().transition(.opacity) }
            }
            .wholeAnimation(WholeMotion.swap, value: copied)
        }
        .buttonStyle(.capsule(kind))
        .fixedSize()
        .accessibilityLabel(copied ? "Prompt copied" : title == "Copy" ? "Copy “\(prompt.question)”" : title)
        .accessibilityHint("Copies a prompt to paste into your agent.")
        .onChange(of: model.isFull) { if prompt == .disk { copied = false } }
        .task(id: clicks) {
            guard clicks > 0, (try? await Task.sleep(for: Toast.duration)) != nil else { return }
            copied = false
        }
    }

    private func copy() {
        guard prompt.copy(to: .general, fullAccess: model.isFull) else { return failed() }
        copied = true
        clicks += 1
        AccessibilityNotification.Announcement("Prompt copied. Paste it into your agent.").post()
    }
}

/// `✓ Copied`, its check drawn as it comes.
private struct CopiedLabel: View {
    var body: some View {
        Label {
            Text("Copied")
        } icon: {
            DrawnSymbol(name: "checkmark")
        }
        .labelStyle(.titleAndIcon)
    }
}

private enum CaptureBeat: Comparable {
    case ready, modifiers, chord, aim, drag, copied, pasted
}

extension WholeMotion {
    fileprivate static let captureSequence: [(CaptureBeat, Duration)] = [
        (.modifiers, .milliseconds(350)), (.chord, .milliseconds(120)),
        (.aim, .milliseconds(200)), (.drag, .milliseconds(200)),
        (.copied, .milliseconds(700)), (.pasted, .milliseconds(350)),
    ]
}

/// Quick capture in three steps, each a picture on
/// the same desktop, over one centered line with a quieter number. The shortcut's keys; a window of text with the
/// capture's rectangle over two of its lines; and the toast that confirms the copy, over a window with those two lines
/// pasted in it. What's captured is blue in both. The guide stays readable while the shortcut is off.
struct QuickCaptureSteps: View {
    @Environment(\.wholeTheme) private var theme
    @Environment(\.wholeTypeScale) private var typeScale
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var beat = CaptureBeat.ready
    private var plays: Bool { capture.settings.enabled && !reduced && !WholeMotion.isReduced }
    private var stage: CaptureBeat { plays ? beat : .pasted }
    let capture: QuickCapture
    /// The three steps on one tall desktop, top to bottom, without their lines (the onboarding's picture).
    var scene = false

    var body: some View {
        Group {
            if scene {
                GuidePicture(enabled: capture.settings.enabled, height: nil) {
                    VStack(spacing: CaptureStepGrid.sceneGap) {
                        CaptureStepKeys(keys: capture.shortcutKeys, stage: stage)
                        CaptureStepWindow(pasted: false, stage: stage)
                        pasted
                    }
                    .scaleEffect(CaptureStepGrid.sceneScale)
                }
            } else {
                GuideStrip(enabled: capture.settings.enabled) {
                    GuideStep(1, title: "Press the shortcut") {
                        CaptureStepKeys(keys: capture.shortcutKeys, stage: stage)
                    }
                    GuideStep(2, title: "Drag over any text") { CaptureStepWindow(pasted: false, stage: stage) }
                    GuideStep(3, title: "Paste it anywhere") {
                        pasted.frame(height: typeScale.scaled(AppearanceGrid.tileHeight), alignment: .top)
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .task(id: plays) {
            beat = .ready
            guard plays else { return }
            for (next, wait) in WholeMotion.captureSequence {
                do { try await Task.sleep(for: wait) } catch { return }
                beat = next
            }
        }
        .accessibilityLabel("Press \(capture.shortcutDisplay), drag over any text, and paste it anywhere")
    }

    /// The toast that confirms the copy, over the window it's pasted in.
    private var pasted: some View {
        ZStack(alignment: .top) {
            CaptureStepWindow(pasted: true, stage: stage).padding(.top, CaptureStepGrid.pastedTop)
            HStack(spacing: CaptureStepGrid.toastGap) {
                Image(systemName: "doc.on.clipboard").foregroundStyle(.secondary)
                Text("Copied to the clipboard")
            }
            .font(WholeType.caption)
            .padding(.horizontal, CaptureStepGrid.toastPadding.width)
            .padding(.vertical, CaptureStepGrid.toastPadding.height)
            .wholeSurface(.panel, in: theme.shape(.control))
            .padding(.top, CaptureStepGrid.toastTop)
            .opacity(stage >= .copied ? 1 : 0)
            .offset(y: stage >= .copied ? 0 : -WholeMetrics.edgeInset)
            .wholeAnimation(plays ? WholeMotion.selection : nil, value: stage >= .copied)
        }
        .fixedSize()
    }
}

extension EnvironmentValues {
    @Entry var guideEnabled = true
}

/// The three scenes sit directly on the page. Only the artwork changes tone.
struct GuideStrip<Content: View>: View {
    @Environment(\.wholeTypeScale) private var scale
    let enabled: Bool
    @ViewBuilder let content: Content
    var body: some View {
        HStack(alignment: .top, spacing: scale.scaled(AppearanceGrid.gap)) { content }
            .environment(\.guideEnabled, enabled)
            .padding(.bottom, WholeMetrics.edgeInset)
    }
}

/// A picture on the guides' wallpaper, grayed while its tool is off.
struct GuidePicture<Picture: View>: View {
    @Environment(\.wholeTheme) private var theme
    @Environment(\.wholeTypeScale) private var typeScale
    var enabled = true
    /// Nil fills the room it's given.
    var height: CGFloat? = AppearanceGrid.tileHeight
    @ViewBuilder let picture: Picture

    var body: some View {
        ZStack {
            AppearanceWallpaper()
            picture.allowsHitTesting(false).accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity)
        .frame(height: height.map(typeScale.scaled))
        .clipShape(theme.shape(.card))
        // Flatten the opaque windows against their wallpaper before dimming the whole tile.
        .saturation(enabled ? 1 : 0)
        .drawingGroup()
        .opacity(enabled ? 1 : WholeOpacity.unpicked)
        .wholeAnimation(WholeMotion.hover, value: enabled)
    }
}

struct GuideStep<Picture: View>: View {
    @Environment(\.guideEnabled) private var enabled
    @Environment(\.wholeTypeScale) private var typeScale
    let number: Int
    let title: String
    let picture: Picture

    init(_ number: Int, title: String, @ViewBuilder picture: () -> Picture) {
        self.number = number
        self.title = title
        self.picture = picture()
    }

    var body: some View {
        VStack(spacing: typeScale.scaled(AppearanceGrid.labelGap)) {
            GuidePicture(enabled: enabled) { picture }
            Text("\(Text("\(number).").foregroundStyle(.secondary)) \(title)")
                .font(AppearanceGrid.tileLabel(typeScale))
                .lineLimit(1)
                .minimumScaleFactor(0.9)
        }
        .frame(maxWidth: .infinity)
    }
}

/// What the small desktop holds (a key, a window): the window's fill, a hairline and a soft shadow.
struct CaptureStepSurface<S: InsettableShape>: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    let shape: S

    func body(content: Content) -> some View {
        let dark = scheme == .dark
        content.background {
            shape.fill(AppearanceGrid.windowFill(dark: dark))
                .overlay(
                    shape.strokeBorder(AppearanceGrid.panelStroke(dark: dark), lineWidth: WholeMetrics.hairlineWidth)
                )
                .shadow(color: .black.opacity(AppearanceGrid.shadow), radius: AppearanceGrid.shadowRadius, y: 1)
        }
    }
}

/// Quick capture's first step: the shortcut's keys, each its own.
private struct CaptureStepKeys: View {
    @Environment(\.wholeTheme) private var theme
    let keys: [String]
    let stage: CaptureBeat

    var body: some View {
        HStack(spacing: CaptureStepGrid.keyGap) {
            ForEach(keys.indices, id: \.self) { index in
                let down = stage == .chord || (stage == .modifiers && index < keys.count - 1)
                glyph(keys[index])
                    .font(WholeType.strong)
                    .fixedSize()
                    .padding(.horizontal, CaptureStepGrid.keyPadding)
                    .frame(minWidth: CaptureStepGrid.key)
                    .frame(height: CaptureStepGrid.key)
                    .modifier(CaptureStepSurface(shape: theme.shape(.row)))
                    .overlay { theme.shape(.row).fill(WholeColors.used.opacity(down ? AppearanceGrid.shadow : 0)) }
                    .scaleEffect(down ? WholeMotion.pressScale : 1)
                    .offset(y: down ? WholeMetrics.edgeInset : 0)
                    .wholeAnimation(WholeMotion.step, value: down)
            }
        }
    }

    /// A modifier as its symbol, which sits on the key's center: the font's ⌃ sits high.
    @ViewBuilder private func glyph(_ key: String) -> some View {
        switch key {
        case "⌃": Image(systemName: "control")
        case "⌥": Image(systemName: "option")
        case "⇧": Image(systemName: "shift")
        case "⌘": Image(systemName: "command")
        default: Text(key)
        }
    }
}

/// A small window of text: with the capture's rectangle over two of its lines, or with only those two pasted in it and
/// the caret after them.
private struct CaptureStepWindow: View {
    let pasted: Bool
    let stage: CaptureBeat

    private typealias Grid = CaptureStepGrid

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: AppearanceGrid.lightGap) {
                ForEach(AppearanceGrid.lights.indices, id: \.self) { index in
                    Circle().fill(AppearanceGrid.lights[index])
                        .frame(width: AppearanceGrid.light, height: AppearanceGrid.light)
                }
            }
            .padding(.bottom, Grid.lightsGap)
            VStack(alignment: .leading, spacing: Grid.takenGap) {
                if !pasted { line(0) }
                taken
                if !pasted { line(3) }
            }
        }
        .padding(Grid.windowPadding)
        .frame(width: Grid.window.width, height: Grid.window.height, alignment: .topLeading)
        .modifier(
            CaptureStepSurface(shape: RoundedRectangle(cornerRadius: AppearanceGrid.windowRadius, style: .continuous)))
    }

    private func line(_ index: Int, taken: Bool = false) -> some View {
        Capsule().fill(taken ? AnyShapeStyle(WholeColors.used) : AnyShapeStyle(.primary.opacity(Grid.lineInk)))
            .frame(width: Grid.lines[index], height: Grid.line)
    }

    private func textLines(highlighted: Bool) -> some View {
        VStack(alignment: .leading, spacing: Grid.lineGap) {
            ForEach(Grid.taken, id: \.self) { index in
                HStack(spacing: 2) {
                    line(index, taken: highlighted)
                    if pasted, index == Grid.taken.upperBound {
                        Rectangle().fill(.primary).frame(width: Grid.caret.width, height: Grid.caret.height)
                            .frame(height: Grid.line)
                    }
                }
            }
        }
    }

    private var taken: some View {
        textLines(highlighted: pasted)
            .overlay {
                if !pasted {
                    textLines(highlighted: true).mask { dragArea.padding(-Grid.selectionInset) }
                }
            }
            .opacity(!pasted || stage == .pasted ? 1 : 0)
            .offset(y: pasted && stage != .pasted ? Grid.line : 0)
            .wholeAnimation(WholeMotion.step, value: stage == .pasted)
            .background {
                if !pasted {
                    selection
                        .opacity(stage >= .aim ? 1 : 0)
                        .wholeAnimation(WholeMotion.step, value: stage >= .aim)
                        .padding(-Grid.selectionInset)
                }
            }
            .wholeAnimation(WholeMotion.sweep(on: true), value: stage >= .drag)
    }

    private var dragArea: some View {
        Rectangle().foregroundStyle(.white)
            .scaleEffect(stage >= .drag ? 1 : 0, anchor: .topLeading)
    }

    /// The capture's rectangle, with the crosshair on the corner the drag ends on.
    private var selection: some View {
        GeometryReader { proxy in
            Rectangle().fill(WholeColors.used.opacity(Grid.selectionWash))
                .strokeBorder(WholeColors.used, lineWidth: WholeMetrics.captureEdgeWidth)
                .frame(width: stage >= .drag ? proxy.size.width : 0, height: stage >= .drag ? proxy.size.height : 0)
                .overlay(alignment: .bottomTrailing) {
                    ZStack {
                        Rectangle().frame(width: WholeMetrics.captureEdgeWidth)
                        Rectangle().frame(height: WholeMetrics.captureEdgeWidth)
                    }
                    .frame(width: Grid.crosshair, height: Grid.crosshair)
                    .offset(x: Grid.crosshair / 2, y: Grid.crosshair / 2)
                }
        }
    }
}

/// Keep preferences editable even while capture is off. Recording a shortcut doesn't enable it.
struct QuickCaptureSettingsGroup: View {
    let capture: QuickCapture

    var body: some View {
        VStack(spacing: AppearanceGrid.gap) {
            SettingsCard {
                SettingRow(symbol: "text.viewfinder", title: "Copy Text from Screen") {
                    Text("Drag over text to copy it to the clipboard.")
                        .foregroundStyle(.secondary)
                } action: {
                    Toggle(
                        "Copy Text from Screen",
                        isOn: Binding(get: { capture.settings.enabled }, set: { capture.setEnabled($0) })
                    )
                    .toggleStyle(.switch)
                    .clickPointer()
                    .controlSize(.small)
                    .labelsHidden()
                }
                CaptureShortcutRow(capture: capture)
                ScreenRecordingRow(capture: capture)
            }
            SettingsCard {
                SettingRow(symbol: "doc.on.clipboard", title: "Default Format") {
                    Text(
                        capture.settings.prefersMarkdown
                            ? "Copy as Markdown when formatting is available."
                            : "Copy as plain text without formatting."
                    ).foregroundStyle(.secondary)
                } action: {
                    SegmentedControl(
                        items: [.init(value: false, title: "Plain Text"), .init(value: true, title: "Markdown")],
                        selection: Binding(get: { capture.settings.prefersMarkdown }, set: capture.preferMarkdown),
                        label: "Default Format")
                }
                SettingRow(symbol: "arrow.left.arrow.right", title: "Switch Format in Preview") {
                    Text(
                        capture.settings.prefersMarkdown
                            ? "Show “Copy as Text” after copying Markdown."
                            : "Show “Copy as Markdown” when formatting is available."
                    ).foregroundStyle(.secondary)
                } action: {
                    Toggle(
                        "Switch Format in Preview",
                        isOn: Binding(
                            get: { capture.settings.offersFormatSwitch }, set: capture.offerFormatSwitch)
                    )
                    .toggleStyle(.switch).controlSize(.small).labelsHidden().clickPointer()
                }
            }
        }
    }
}

/// Quick Capture's shortcut and its recorder, on its page and in the onboarding.
struct CaptureShortcutRow: View {
    @Environment(\.inOnboardingCard) private var brief
    let capture: QuickCapture

    var body: some View {
        SettingRow(symbol: "keyboard", title: "Shortcut") {
            shortcutHint
        } action: {
            ShortcutRecorder(
                keys: capture.shortcutKeys, recording: capture.isRecording,
                held: capture.recordingHeld.symbols, toggle: capture.toggleRecording)
        }
        .onDisappear(perform: capture.endRecording)
    }

    @ViewBuilder private var shortcutHint: some View {
        if capture.isRecording {
            if let problem = capture.recordingProblem {
                Text(problem.message).foregroundStyle(WholeColors.errorText)
            } else {
                Text("Press the new shortcut. esc cancels, ⌫ restores \(CaptureShortcut.default.localDisplay).")
                    .foregroundStyle(.secondary)
            }
        } else if case .failed(let failure) = capture.registration {
            Text(
                failure == .taken
                    ? "Another app uses this shortcut. Click to choose another."
                    : "macOS didn’t accept this shortcut. Click to choose another."
            )
            .foregroundStyle(WholeColors.errorText)
        } else {
            Text(
                capture.settings.enabled
                    ? brief ? "Click to change it" : "Works in any app. Click to change it."
                    : "Choose the shortcut to use when you turn Quick Capture on."
            )
            .foregroundStyle(.secondary)
        }
    }
}

struct ScreenRecordingRow: View {
    let capture: QuickCapture
    /// Allow… was clicked. macOS tells a running app about the grant only after it reopens.
    @State private var asked = false
    @Environment(\.inOnboardingCard) private var brief

    var body: some View {
        PermissionRow(
            symbol: "rectangle.dashed.badge.record", title: "Screen Recording", hint: permissionHint,
            granted: capture.screenRecording == .granted
        ) {
            asked = true
            capture.requestPermission()
        }
        .onAppear(perform: capture.refreshPermission)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            capture.refreshPermission()
        }
    }

    private var permissionHint: PermissionRow.Hint {
        switch capture.screenRecording {
        case .granted where brief: .note("Ready to read text")
        case .denied where brief:
            asked ? .action("Drag it in, then Quit & Reopen") : .note("Nothing is recorded or kept")
        case .granted: .note("Lets \(AppIdentity.name) read the text you select. Nothing is recorded or kept.")
        case .denied where asked:
            .action("Drag \(AppIdentity.name) into the list in System Settings, then choose Quit & Reopen.")
        case .denied: .action("Needed to read the text you select. Nothing is recorded or kept.")
        case .unknown: .pending("Checking…")
        }
    }
}
