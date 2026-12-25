import SwiftUI
import WholeKit

/// "You're set": the two places Whole is in from now on, side by side, each acted out once the page is there. On the
/// left the menu bar, where a pointer clicks the ring and the panel opens. On the right an agent: a question is typed,
/// sent and answered, and the panel turns to what was asked. The next agent in the dock then takes the next question.
struct OnboardingFinale: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let model: OnboardingModel

    static let height: CGFloat = 338
    private static let panelScale: CGFloat = 0.92

    var body: some View {
        HStack(spacing: WholeMetrics.onboardingInset) {
            MenuBarPreview(model: model, opens: true, scale: Self.panelScale)
            AgentScene(
                still: reduceMotion || WholeMotion.isReduced, tabs: MenuBarSettingsModel.shared.popover.sections
            ) { model.section = $0 }
        }
        .frame(height: Self.height)
        .padding(.horizontal, WholeMetrics.onboardingInset)
    }
}

/// The agents people know, by their logos (App/Resources/Agents). All of them read Whole's skills once they're set up on
/// this Mac (`AgentSkills`).
private enum KnownAgent: String, CaseIterable {
    case claude, chatgpt, gemini, grok, cursor

    var name: String {
        switch self {
        case .claude: "Claude"
        case .chatgpt: "ChatGPT"
        case .gemini: "Gemini"
        case .grok: "Grok"
        case .cursor: "Cursor"
        }
    }

    /// Black in its file, so it takes the ink around it.
    private var isPlain: Bool { self != .claude && self != .gemini }

    private static let images: [KnownAgent: NSImage] = Dictionary(
        uniqueKeysWithValues: allCases.compactMap { agent in
            guard
                let url = Bundle.main.url(forResource: agent.rawValue, withExtension: "svg", subdirectory: "Agents"),
                let image = NSImage(contentsOf: url)
            else { return nil }
            image.isTemplate = agent.isPlain
            return (agent, image)
        })

    @ViewBuilder var logo: some View {
        if let image = Self.images[self] {
            Image(nsImage: image).resizable().scaledToFit().foregroundStyle(.primary)
        }
    }

    /// Short enough for one line each, and true to the readings on the panel beside them.
    var exchange: (question: String, answer: String, tab: PopoverSection) {
        switch self {
        case .claude: ("Free up some space", "I found 7.2 GB of caches. Clear them?", .monitor)
        case .chatgpt: ("Keep my Mac awake", "Done, it won’t fall asleep.", .awake)
        case .gemini: ("Is my internet slow?", "No, you’re getting 348 Mbps.", .network)
        case .grok: ("Is my Mac running hot?", "Not at all, it’s nice and cool.", .monitor)
        case .cursor: ("How’s my Mac doing?", "All good: memory, heat and disk.", .monitor)
        }
    }
}

/// A chat on a small desktop, with the agents in its Dock. Clicking one asks it its question.
private struct AgentScene: View {
    let still: Bool
    /// The panel's tabs: a question about a tool that's off isn't asked.
    let tabs: [PopoverSection]
    /// Turns the panel beside it to the answer's tab.
    let show: (PopoverSection) -> Void

    @State private var agent = KnownAgent.claude
    @State private var beat = Beat.waiting
    @State private var typed = 0
    /// +1 for each click in the Dock, which starts over from that agent.
    @State private var clicks = 0

    private enum Beat: Comparable { case waiting, typing, sent, thinking, answered }

    private var agents: [KnownAgent] { KnownAgent.allCases.filter { tabs.contains($0.exchange.tab) } }

    var body: some View {
        ZStack {
            AppearanceWallpaper()
            VStack(spacing: Self.gap) {
                chat
                dock
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(theme.shape(.card))
        .task(id: Run(clicks: clicks, still: still)) { await play() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Your agent can use Whole too")
    }

    @Environment(\.wholeTheme) private var theme

    private static let gap: CGFloat = 18
    private static let chatSize = CGSize(width: 340, height: 176)
    private static let radius: CGFloat = 18
    private static let inset: CGFloat = 14
    private static let bubble = EdgeInsets(top: 8, leading: 13, bottom: 8, trailing: 13)
    private static let avatar: CGFloat = 24
    private static let field: CGFloat = 36
    private static let send: CGFloat = 24
    private static let caret = CGSize(width: 1.5, height: 15)
    private static let tile: CGFloat = 48
    private static let tileRadius: CGFloat = 13
    private static let logo: CGFloat = 28
    private static let lift: CGFloat = 5

    // MARK: The chat

    private var chat: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                conversation.id(agent).transition(still ? .opacity : WholeMotion.handOver)
            }
            .frame(maxHeight: .infinity, alignment: .top)
            field
        }
        .padding(Self.inset)
        .frame(width: Self.chatSize.width, height: Self.chatSize.height)
        .modifier(CaptureStepSurface(shape: RoundedRectangle(cornerRadius: Self.radius, style: .continuous)))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(agent.name): “\(agent.exchange.question)” “\(agent.exchange.answer)”")
    }

    private var conversation: some View {
        VStack(alignment: .leading, spacing: Self.inset) {
            Text(agent.exchange.question)
                .padding(Self.bubble)
                .foregroundStyle(.white)
                .background(Capsule().fill(WholeColors.choiceRing))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .modifier(Arrives(shown: beat >= .sent, anchor: .bottomTrailing))
            HStack(spacing: WholeMetrics.boxGap) {
                agent.logo.frame(width: Self.avatar, height: Self.avatar)
                ZStack(alignment: .leading) {
                    if beat == .answered {
                        Text(agent.exchange.answer).transition(still ? .opacity : WholeMotion.meltTransition)
                    } else {
                        ThinkingDots(moves: beat == .thinking).transition(.opacity)
                    }
                }
            }
            .modifier(Arrives(shown: beat >= .thinking, anchor: .leading))
        }
        .font(WholeType.title)
        .lineLimit(1)
        .wholeAnimation(WholeMotion.melt, value: beat)
    }

    private var field: some View {
        let question = agent.exchange.question
        let writing = beat == .typing
        return HStack(spacing: WholeMetrics.lineGap) {
            if writing, typed > 0 {
                Text(question.prefix(typed)).font(WholeType.title)
            } else {
                Text("Ask your agent").font(WholeType.title).foregroundStyle(.tertiary)
            }
            if writing {
                Capsule().fill(WholeColors.choiceRing).frame(width: Self.caret.width, height: Self.caret.height)
            }
            Spacer(minLength: 0)
            Image(systemName: "arrow.up")
                .font(WholeType.strong)
                .foregroundStyle(.white)
                .frame(width: Self.send, height: Self.send)
                .background(Circle().fill(writing && typed > 0 ? WholeColors.choiceRing : WholeColors.track))
                .wholeAnimation(WholeMotion.hover, value: writing)
        }
        .lineLimit(1)
        .padding(.leading, Self.inset)
        .padding(.trailing, (Self.field - Self.send) / 2)
        .frame(height: Self.field)
        .background(Capsule().fill(WholeFill.surface))
    }

    // MARK: The Dock

    private var dock: some View {
        HStack(spacing: WholeMetrics.boxGap) {
            ForEach(KnownAgent.allCases, id: \.self) { one in
                let asked = one == agent
                Button {
                    agent = one
                    clicks += 1
                } label: {
                    let shape = RoundedRectangle(cornerRadius: Self.tileRadius, style: .continuous)
                    one.logo
                        .frame(width: Self.logo, height: Self.logo)
                        .frame(width: Self.tile, height: Self.tile)
                        .background(shape.fill(WholeColors.tile))
                        .overlay(shape.strokeBorder(WholeColors.hairline, lineWidth: WholeMetrics.hairlineWidth))
                        .contentShape(shape)
                        .focusRing(shape)
                }
                .buttonStyle(.still)
                .offset(y: asked ? -Self.lift : 0)
                .overlay(alignment: .bottom) {
                    Circle().fill(.primary).frame(width: WholeMetrics.lineGap * 2, height: WholeMetrics.lineGap * 2)
                        .offset(y: WholeMetrics.edgeInset - 1)
                        .opacity(asked ? 1 : 0)
                }
                .wholeAnimation(WholeMotion.dockLift, value: asked)
                .accessibilityLabel(one.name)
                .accessibilityAddTraits(asked ? .isSelected : [])
                .disabled(!agents.contains(one))
            }
        }
        .padding(WholeMetrics.boxGap)
        .wholeSurface(.panel, in: RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
    }

    // MARK: Playing

    private struct Run: Equatable {
        let clicks: Int
        let still: Bool
    }

    private func play() async {
        guard !still else {
            beat = .answered
            show(agent.exchange.tab)
            return
        }
        do {
            // After the panel has opened from the ring: one thing at a time.
            if clicks == 0 { try await Task.sleep(for: WholeMotion.agentWait) }
            while true {
                (beat, typed) = (.typing, 0)
                try await Task.sleep(for: WholeMotion.agentPause)
                for count in 1...agent.exchange.question.count {
                    typed = count
                    try await Task.sleep(for: WholeMotion.agentKey)
                }
                try await Task.sleep(for: WholeMotion.agentPause)
                beat = .sent
                try await Task.sleep(for: WholeMotion.agentPause)
                beat = .thinking
                try await Task.sleep(for: WholeMotion.agentThinks)
                beat = .answered
                show(agent.exchange.tab)
                try await Task.sleep(for: WholeMotion.agentRests)
                let agents = agents
                beat = .waiting
                agent = agents[((agents.firstIndex(of: agent) ?? -1) + 1) % agents.count]
            }
        } catch { return }
    }
}

/// A message coming in: it grows a little from where it was sent.
private struct Arrives: ViewModifier {
    let shown: Bool
    let anchor: UnitPoint

    func body(content: Content) -> some View {
        content
            .scaleEffect(shown || WholeMotion.isReduced ? 1 : WholeMotion.welcomeScale, anchor: anchor)
            .opacity(shown ? 1 : 0)
    }
}

/// Three dots taking turns while an answer comes.
private struct ThinkingDots: View {
    let moves: Bool
    @State private var lit = 0

    var body: some View {
        HStack(spacing: WholeMetrics.dotGap) {
            ForEach(0..<3, id: \.self) { index in
                Circle().fill(.secondary)
                    .frame(width: WholeMetrics.dot, height: WholeMetrics.dot)
                    .opacity(index == lit ? 1 : WholeOpacity.muted)
            }
        }
        .wholeAnimation(WholeMotion.hover, value: lit)
        .task(id: moves) {
            while moves, (try? await Task.sleep(for: WholeMotion.agentDot)) != nil { lit = (lit + 1) % 3 }
        }
    }
}
