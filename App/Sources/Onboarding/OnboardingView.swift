import AppKit
import Observation
import SwiftUI
import WholeKit

/// What the onboarding window shows, shared between its controller (which feeds it reports and acts on its buttons)
/// and the view.
@Observable final class OnboardingModel {
    var flow: OnboardingFlow
    /// The popover's model, for the live preview on "You're set".
    @ObservationIgnored let monitor: MonitorModel
    @ObservationIgnored var primary: () -> Void = {}
    @ObservationIgnored var back: () -> Void = {}
    @ObservationIgnored var skip: () -> Void = {}
    @ObservationIgnored var allow: () -> Void = {}

    init(flow: OnboardingFlow, monitor: MonitorModel) {
        self.flow = flow
        self.monitor = monitor
    }
}

/// The onboarding: Welcome → Full Disk Access → You're set (only the pages needed; `OnboardingFlow`), in its own
/// small window. Each page is a centered column (a title in the display style and a sentence or two, secondary), and a
/// bottom bar holds Back, the page dots and the actions. Pages come and go with
/// `PageTransition`, and the bar's labels and dots move with them.
struct OnboardingView: View {
    let model: OnboardingModel

    /// Room for the traffic lights above the page.
    static let top: CGFloat = 28
    /// Between the bottom bar and the window's edges.
    static let barInset: CGFloat = 24

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let flow = model.flow
        VStack(spacing: 0) {
            ZStack {
                page(flow.step)
                    .id(flow.step)
                    .transition(.onboardingPage(direction: flow.direction, reduceMotion: reduceMotion))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.top, Self.top)
            bar(flow)
        }
        // The one motion Reduce Motion keeps: a page that just switched would read as a glitch, so it cross-fades.
        .animation(reduceMotion ? WholeMotion.crossfade : WholeMotion.page, value: flow.index)
    }

    @ViewBuilder private func page(_ step: OnboardingStep) -> some View {
        switch step {
        case .welcome:
            VStack(spacing: 22) {
                AppIconTile(icon: NSApp.applicationIconImage)
                TitleBlock(
                    title: "Welcome to Whole",
                    text:
                        "Monitor your Mac, test your connection and keep your Mac awake from the menu bar. Open Whole to explore storage or use Quick Capture to copy text from your screen."
                )
            }
            .frame(width: WholeMetrics.onboardingWidth)
        case .fullDiskAccess:
            VStack(spacing: 22) {
                TitleBlock(
                    title: "Include protected folders?",
                    text:
                        "Full Disk Access lets Whole measure Mail, Messages and Safari data during disk scans. You can skip this and allow access later in Whole’s Settings."
                )
                FullDiskAccessRow(status: model.flow.status) { model.allow() }
            }
            .frame(width: WholeMetrics.onboardingWidth)
        case .done:
            VStack(spacing: 18) {
                TitleBlock(
                    title: "You’re set",
                    text: "Whole lives in your menu bar. Click its ring at the top right of your screen to open it.")
                // Takes the room left and never more: the preview hangs into it and fades out at its bottom.
                Color.clear
                    .frame(maxHeight: .infinity)
                    .overlay(alignment: .top) { MenuBarPreview(model: model.monitor) }
                    .clipped()
                    .mask {
                        LinearGradient(
                            stops: [.init(color: .black, location: 0.75), .init(color: .clear, location: 1)],
                            startPoint: .top, endPoint: .bottom)
                    }
            }
            .frame(width: WholeMetrics.onboardingWidth)
        }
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
        case .fullDiskAccess, .done: "Continue"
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
    }
}

/// Where Whole lives, shown rather than told: a strip of menu bar with Whole's ring at its right end, highlighted as
/// when it's clicked, and the real popover (`StatusPanelView`, fed by the app's own `MonitorModel`) hanging from it,
/// scaled down, on its glass. A live picture, not a control: it takes no clicks. The page fades its bottom out where
/// the room ends.
struct MenuBarPreview: View {
    @Environment(\.wholeTheme) private var theme
    let model: MonitorModel

    static let scale: CGFloat = 0.72
    static let barHeight: CGFloat = 24
    /// From the strip's right end to the ring, as a status item sits a little in from the clock.
    static let ringInset: CGFloat = 40
    /// The panel's natural height before scaling; the preview shows what fits and fades the rest.
    static let panelHeight: CGFloat = 400
    /// Around the ring in its highlight, as the menu bar draws a clicked item.
    static let ringPadding = CGSize(width: 6, height: 2)
    /// Between the strip and the panel: the real panel's 1 pt drop (`PanelPlacement.gap`) and 2 pt more, so the
    /// scaled-down panel's top edge doesn't merge with the strip's hairline.
    static let dropGap = PanelPlacement.gap + 2

    var body: some View {
        let panelWidth = PanelGrid.width * Self.scale
        VStack(alignment: .trailing, spacing: Self.dropGap) {
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                Image(nsImage: MenuBarIcon.image)
                    .renderingMode(.template)
                    .foregroundStyle(.primary)
                    .padding(.horizontal, Self.ringPadding.width)
                    .padding(.vertical, Self.ringPadding.height)
                    .background(Capsule().fill(WholeFill.selected))
                    .padding(.trailing, Self.ringInset)
            }
            .frame(height: Self.barHeight)
            .frame(maxWidth: .infinity)
            .background(Rectangle().fill(WholeFill.surface))
            .overlay(alignment: .bottom) {
                Rectangle().fill(WholeColors.hairline).frame(height: WholeMetrics.hairlineWidth)
            }
            StatusPanelView(model: model)
                .fixedSize()
                .wholeSurface(.panel, in: theme.shape(.panel))
                .scaleEffect(Self.scale, anchor: .topLeading)
                .frame(width: panelWidth, height: Self.panelHeight * Self.scale, alignment: .topLeading)
                .shadow(
                    color: WholeColors.shadow, radius: WholeMetrics.raisedShadowRadius, y: WholeMetrics.raisedShadowY
                )
                .padding(.trailing, Self.ringInset - WholeMetrics.inset * Self.scale)
                .allowsHitTesting(false)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Whole’s menu bar panel")
        }
        .clipShape(theme.shape(.card))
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
