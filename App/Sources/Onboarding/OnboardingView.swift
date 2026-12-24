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
    /// The popover's model, for the live preview on "You're set".
    @ObservationIgnored let monitor: MonitorModel
    @ObservationIgnored var primary: () -> Void = {}
    @ObservationIgnored var back: () -> Void = {}
    @ObservationIgnored var skip: () -> Void = {}
    @ObservationIgnored var allow: () -> Void = {}
    /// Screen Recording's state changed.
    @ObservationIgnored var recording: (ScreenRecordingAccess) -> Void = { _ in }

    init(flow: OnboardingFlow, capture: QuickCapture, monitor: MonitorModel) {
        self.flow = flow
        self.capture = capture
        self.monitor = monitor
    }
}

/// The onboarding: Welcome → Tools → Quick Capture → Full Disk Access → Appearance → You're set (only the pages
/// needed; `OnboardingFlow`), in its own small window. Each page is a centered column: a title in the display style and
/// a sentence, secondary, over the same pictures, cards and rows the main window uses. A bottom bar holds Back, the
/// page dots and the actions. Pages come and go with `PageTransition`, and the bar's labels and dots move with them.
struct OnboardingView: View {
    let model: OnboardingModel

    /// Between the title bar and the page. Every title but the welcome's starts there, so it stays put as the pages
    /// change.
    static let top: CGFloat = 28
    /// Between the bottom bar and the window's edges.
    static let barInset: CGFloat = 24
    /// Between a page's words, its picture and its rows.
    static let gap: CGFloat = 22

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let flow = model.flow
        VStack(spacing: 0) {
            ZStack {
                page(flow.step)
                    .frame(width: WholeMetrics.onboardingWidth)
                    .frame(
                        maxWidth: .infinity, maxHeight: .infinity, alignment: flow.step == .welcome ? .center : .top
                    )
                    .id(flow.step)
                    .transition(.onboardingPage(direction: flow.direction, reduceMotion: reduceMotion))
            }
            .padding(.top, Self.top)
            bar(flow)
        }
        // The one motion Reduce Motion keeps: a page that just switched would read as a glitch, so it cross-fades.
        .animation(reduceMotion ? WholeMotion.crossfade : WholeMotion.page, value: flow.step)
        .onChange(of: model.capture.settings.enabled) { _, enabled in model.flow.capturesText = enabled }
        .onChange(of: model.capture.screenRecording) { _, access in model.recording(access) }
    }

    @ViewBuilder private func page(_ step: OnboardingStep) -> some View {
        switch step {
        case .welcome:
            VStack(spacing: Self.gap) {
                AppIconTile(icon: NSApp.applicationIconImage)
                TitleBlock(
                    title: "Welcome to Whole",
                    text:
                        "Your Mac’s health, storage and a few handy tools, one click away in the menu bar. Setting it up takes a minute."
                )
            }
        case .tools:
            VStack(spacing: Self.gap) {
                TitleBlock(
                    title: "Pick your tools",
                    text:
                        "Your Mac’s readings are always there. Turn on what else you’d like. You can change this later in Settings."
                )
                ToolChoices(capture: model.capture)
            }
        case .quickCapture:
            VStack(spacing: Self.gap) {
                TitleBlock(
                    title: "Copy text from anywhere",
                    text:
                        "Quick Capture reads the text in any part of your screen: a video, a picture, an app that won’t let you copy."
                )
                QuickCaptureSteps(capture: model.capture)
                VStack(spacing: WholeMetrics.boxGap) {
                    CaptureShortcutRow(capture: model.capture)
                    ScreenRecordingRow(capture: model.capture)
                }
            }
        case .fullDiskAccess:
            VStack(spacing: Self.gap) {
                TitleBlock(
                    title: "See all of your storage",
                    text:
                        "macOS keeps some folders private. Full Disk Access lets Whole measure them too when it scans your disk."
                )
                ProtectedFoldersPicture(measured: model.flow.status.isGranted)
                FullDiskAccessRow(status: model.flow.status) { model.allow() }
            }
        case .appearance:
            VStack(spacing: Self.gap) {
                TitleBlock(title: "Make it yours", text: "Pick a look. Whole changes as you choose.")
                AppearanceCards()
            }
        case .done:
            VStack(spacing: Self.gap) {
                TitleBlock(title: "You’re set", text: doneText)
                MenuBarPreview(model: model.monitor, capture: model.capture)
            }
            .padding(.bottom, Self.gap)
        }
    }

    private var doneText: String {
        let ring = "Whole lives in your menu bar. Click its ring to open it."
        guard let keys = model.capture.activeKeys else { return ring }
        return ring + " Press \(keys.joined()) to copy text from your screen."
    }

    private func bar(_ flow: OnboardingFlow) -> some View {
        HStack(spacing: 0) {
            HStack {
                if flow.canGoBack {
                    Button("Back") { model.back() }.buttonStyle(.capsule(.secondary))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            PageDots(count: flow.steps.count, current: flow.index)
            HStack(spacing: 8) {
                if flow.canSkip {
                    Button("Skip for Now") { model.skip() }.buttonStyle(.capsule(.quiet))
                }
                Button(Self.primaryLabel(flow.step)) { model.primary() }
                    .buttonStyle(.capsule(.primary, leadsOn: true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!flow.canContinue)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding([.horizontal, .bottom], Self.barInset)
    }

    static func primaryLabel(_ step: OnboardingStep) -> String {
        switch step {
        case .welcome: "Get Started"
        case .tools, .quickCapture, .fullDiskAccess, .appearance: "Continue"
        case .done: "Finish"
        }
    }
}

/// An onboarding page's title, in the display style, and its sentence under it, secondary and centered.
private struct TitleBlock: View {
    let title: String
    let text: String

    /// Between the title and its sentence.
    static let gap: CGFloat = 8

    var body: some View {
        VStack(spacing: Self.gap) {
            Text(title).font(WholeType.display).accessibilityAddTraits(.isHeader)
            Text(text)
                .font(WholeType.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: WholeMetrics.onboardingText)
    }
}

/// The three tools, a card each: the same preferences as Settings ▸ Menu Bar ▸ Tools.
struct ToolChoices: View {
    @Bindable var preferences = MenuBarSettingsModel.shared
    let capture: QuickCapture

    var body: some View {
        HStack(spacing: AppearanceGrid.gap) {
            ToolChoice(
                tool: .speedTest, title: "Speed Test", detail: "See how fast your internet really is.",
                permission: "No permission needed", enabled: $preferences.popover.network)
            ToolChoice(
                tool: .keepAwake, title: "Keep Awake", detail: "Keep your Mac from sleeping while you’re away.",
                permission: "No permission needed", enabled: $preferences.popover.awake)
            ToolChoice(
                tool: .quickCapture, title: "Quick Capture", detail: "Copy the text in any part of your screen.",
                permission: "Needs Screen Recording",
                enabled: Binding(get: { capture.settings.enabled }, set: capture.setEnabled))
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// A tool to turn on or off: its picture, grayed while it's off, over its name and switch, what it does, and what it
/// needs from macOS. The whole card is the switch.
private struct ToolChoice: View {
    @Environment(\.wholeTheme) private var theme
    @State private var hovered = false
    let tool: ToolPicture.Tool
    let title: String
    let detail: String
    let permission: String
    @Binding var enabled: Bool

    var body: some View {
        Button {
            enabled.toggle()
        } label: {
            AppearanceCard {
                VStack(alignment: .leading, spacing: WholeMetrics.lineGap) {
                    ToolPicture(tool: tool, enabled: enabled)
                        .padding(.bottom, AppearanceGrid.titleGap)
                    HStack(spacing: 0) {
                        Text(title).font(WholeType.title)
                        Spacer(minLength: WholeMetrics.lineGap)
                        Toggle(title, isOn: $enabled)
                            .toggleStyle(.switch).controlSize(.small).labelsHidden()
                            .allowsHitTesting(false).focusable(false)
                    }
                    Text(detail).font(WholeType.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: AppearanceGrid.titleGap)
                    Text(permission).font(WholeType.caption).foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.still)
        .focusRing(theme.shape(.card))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(enabled ? "On" : "Off")
        .accessibilityHint("\(detail) \(permission).")
        .accessibilityAddTraits(.isToggle)
        .accessibilityAction { enabled.toggle() }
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
    private static let width: CGFloat = 340
    private static let icon: CGFloat = 28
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
        GuidePicture(height: AppearanceGrid.foldersPicture) {
            VStack(spacing: AppearanceGrid.gap) {
                ForEach(Self.folders, id: \.name) { folder in
                    HStack(spacing: WholeMetrics.boxGap) {
                        Image(nsImage: Self.icon(folder.app))
                            .resizable().frame(width: Self.icon, height: Self.icon)
                        Text(folder.name).font(WholeType.body)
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
            .padding(WholeMetrics.windowCardInset)
            .frame(width: Self.width)
            .modifier(
                CaptureStepSurface(
                    shape: RoundedRectangle(cornerRadius: AppearanceGrid.windowRadius, style: .continuous))
            )
            .wholeAnimation(WholeMotion.swap, value: measured)
        }
        .accessibilityHidden(true)
    }
}

/// Where Whole lives, shown rather than told: the top right of a screen, with Whole's ring in the menu bar,
/// highlighted as when it's clicked, and the real popover (`StatusPanelView`, fed by the app's own `MonitorModel`)
/// hanging from it at its own size, with the tools the user turned on, in the look they chose. A live picture, not a
/// control: it takes no clicks.
struct MenuBarPreview: View {
    @Environment(\.wholeTheme) private var theme
    let model: MonitorModel
    let capture: QuickCapture
    var preferences = MenuBarSettingsModel.shared

    static let barHeight: CGFloat = 24
    /// From the strip's right end to the ring, as a status item sits a little in from the clock.
    static let ringInset: CGFloat = 86
    /// Around the ring in its highlight, as the menu bar draws a clicked item.
    static let ringPadding = CGSize(width: 6, height: 2)
    /// Between the strip and the panel: the real panel's 1 pt drop (`PanelPlacement.gap`) and 2 pt more, so the two
    /// don't merge.
    static let dropGap = PanelPlacement.gap + 2
    /// The strip and the panel over the wallpaper: enough of it shows for the glass, and the words stay readable.
    static let opacity = 0.84

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .topTrailing) {
                VStack(alignment: .trailing, spacing: Self.dropGap) {
                    strip
                    panel
                }
            }
            .background { AppearanceWallpaper() }
            .clipShape(theme.shape(.card))
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Whole’s menu bar panel")
    }

    private var strip: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            Image(nsImage: MenuBarIcon.image)
                .renderingMode(.template)
                .foregroundStyle(.primary)
                .padding(.horizontal, Self.ringPadding.width)
                .padding(.vertical, Self.ringPadding.height)
                .background(Capsule().fill(WholeFill.selected))
            HStack(spacing: MenuBarMetrics.chipGap) {
                Image(systemName: "wifi")
                Text("9:41").monospacedDigit()
            }
            .font(Font(MenuBarMetrics.font))
            .foregroundStyle(.secondary)
            .frame(width: Self.ringInset)
        }
        .frame(height: Self.barHeight)
        .frame(maxWidth: .infinity)
        .background(WholeSurface.panel.opacity(Self.opacity))
    }

    private var panel: some View {
        let shape = theme.shape(.panel)
        return StatusPanelView(model: model, headerItems: preferences.popover.sections, capture: capture)
            .fixedSize()
            .background {
                shape.fill(WholeSurface.panel.opacity(Self.opacity))
                    .wholeSurface(.panel, in: shape)
                    .compositingGroup()
                    .shadow(
                        color: WholeColors.shadow, radius: WholeMetrics.raisedShadowRadius,
                        y: WholeMetrics.raisedShadowY)
            }
            .padding(.trailing, Self.ringInset - WholeMetrics.inset)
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
