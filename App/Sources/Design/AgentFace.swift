import SwiftUI

// The agent's face (docs/design/README.md, "The agent's face"): two eyes on a round end of a button, which is its head.

/// What the face shows, for what's happening beside it.
enum AgentMood: Equatable {
    /// Looking at the pointer, or at the page when there's none.
    case awake
    /// Following the bar's work on its left.
    case watching
    /// Something went well: the prompt was copied, or the caches are gone.
    case happy
}

/// Where the pointer is in the window. Only the face reads it, so a move redraws two eyes and nothing else.
@Observable final class AgentGaze {
    var pointer: CGPoint?
}

/// The two eyes, in a square as large as the head. They blink now and then while they can be seen.
struct AgentFace: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let gaze: AgentGaze
    var mood = AgentMood.awake
    /// Under the pointer: the eyes open a little wider.
    var alert = false
    /// Held down: half closed.
    var pressed = false
    /// Whether it can be seen: it doesn't blink otherwise.
    var visible = true
    let side: CGFloat

    @State private var center = CGPoint.zero
    @State private var blinking = false

    private var still: Bool { reduceMotion || WholeMotion.isReduced }

    var body: some View {
        let look = look
        let open = blinking ? 0 : pressed ? 0.55 : 1
        AgentEyes(look: look, open: open, joy: mood == .happy ? 1 : 0, size: alert && !pressed ? 1.1 : 1)
            .animation(still ? nil : blinking ? WholeMotion.blinkShut : WholeMotion.blinkOpen, value: blinking)
            .wholeAnimation(WholeMotion.faceLook, value: look)
            .wholeAnimation(WholeMotion.faceMood, value: mood)
            .wholeAnimation(WholeMotion.facePress, value: [alert, pressed])
            .frame(width: side, height: side)
            .onGeometryChange(for: CGPoint.self, of: { $0.frame(in: .global).center }) { center = $0 }
            .task(id: visible && !still && mood != .happy) {
                guard visible, !still, mood != .happy else { return blinking = false }
                await blink()
            }
            .accessibilityHidden(true)
    }

    /// Which way the eyes turn, each axis -1 to 1. Far things turn them all the way, near ones less.
    private var look: CGPoint {
        // Nothing to follow: up and to the left, where the page is.
        let rest = CGPoint(x: -0.6, y: -0.6)
        guard !still else { return rest }
        switch mood {
        case .happy: return CGPoint(x: 0, y: -0.2)
        case .watching: return CGPoint(x: -1, y: 0)
        case .awake:
            guard let pointer = gaze.pointer else { return rest }
            let (x, y) = (pointer.x - center.x, pointer.y - center.y)
            let reach = (x * x + y * y).squareRoot() + side
            // In steps too small to see, so a still hand draws nothing.
            return CGPoint(x: (x / reach * 20).rounded() / 20, y: (y / reach * 20).rounded() / 20)
        }
    }

    /// At uneven times, and sometimes twice: evenly it reads as a lamp.
    private func blink() async {
        do {
            while true {
                try await Task.sleep(for: .seconds(.random(in: WholeMotion.blinkRest)))
                for _ in 0..<(Int.random(in: 0..<5) == 0 ? 2 : 1) {
                    blinking = true
                    try await Task.sleep(for: WholeMotion.blinkHold)
                    blinking = false
                    try await Task.sleep(for: WholeMotion.blinkHold * 2)
                }
            }
        } catch { blinking = false }
    }
}

/// The eyes themselves, as one shape: upright capsules that turn, shut to a line and bend into a smile.
nonisolated private struct AgentEyes: Shape {
    var look: CGPoint
    /// 1 open, 0 shut.
    var open: CGFloat
    /// 1 is a smile: the eyes shut on the way there, then bend.
    var joy: CGFloat
    var size: CGFloat

    // Shares of the head's side.
    private static let width = 0.14
    private static let height = 0.235
    private static let apart = 0.285
    private static let line = 0.07
    private static let smile = 0.15
    private static let smileApart = 0.32
    private static let bend = 0.15
    private static let turn = CGSize(width: 0.1, height: 0.085)

    var animatableData:
        AnimatablePair<CGPoint.AnimatableData, AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>>>
    {
        get { .init(look.animatableData, .init(open, .init(joy, size))) }
        set {
            look.animatableData = newValue.first
            open = newValue.second.first
            joy = newValue.second.second.first
            size = newValue.second.second.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        let shut = min(max(min(open, 1 - joy * 2), 0), 1.2)
        let bend = max(joy * 2 - 1, 0)
        let middle = CGPoint(
            x: rect.midX + look.x * Self.turn.width * side, y: rect.midY + look.y * Self.turn.height * side)
        var path = Path()
        for way in [-1.0, 1.0] {
            let eye = CGPoint(x: middle.x + way * mix(Self.smileApart, Self.apart, shut) / 2 * side, y: middle.y)
            let wide = mix(Self.smile + Self.line, Self.width, shut) * side * size
            let tall = mix(Self.line, Self.height, shut) * side * size
            if bend > 0 {
                let half = Self.smile / 2 * side * size
                let rise = Self.bend * side * size * bend
                var arc = Path()
                arc.move(to: CGPoint(x: eye.x - half, y: eye.y + rise / 4))
                arc.addQuadCurve(
                    to: CGPoint(x: eye.x + half, y: eye.y + rise / 4),
                    control: CGPoint(x: eye.x, y: eye.y - rise))
                path.addPath(arc.strokedPath(StrokeStyle(lineWidth: Self.line * side * size, lineCap: .round)))
            } else {
                path.addRoundedRect(
                    in: CGRect(x: eye.x - wide / 2, y: eye.y - tall / 2, width: wide, height: tall),
                    cornerSize: CGSize(width: min(wide, tall) / 2, height: min(wide, tall) / 2), style: .circular)
            }
        }
        return path
    }

    private func mix(_ from: CGFloat, _ to: CGFloat, _ share: CGFloat) -> CGFloat { from + (to - from) * share }
}

extension CGRect {
    nonisolated fileprivate var center: CGPoint { CGPoint(x: midX, y: midY) }
}

/// **Ask your agent**, at the window bar's end: it copies a prompt. Wide, or only its head beside another piece. The eyes
/// stay on the head as it goes from one to the other, and its words leave first.
struct AskAgentButton: View {
    @Environment(\.wholeTheme) private var theme
    let prompt: AgentPrompt
    var folder: String?
    let gaze: AgentGaze
    /// What the bar beside it is doing.
    var mood = AgentMood.awake
    let visible: Bool
    let compact: Bool
    /// The head's: the bar's, or a control's beside another (a folder's Reveal in Finder).
    var side = WholeMetrics.barHeight
    /// Its name's bubble ends on the head's right edge instead of centering on it, for a head on a column's edge.
    var bubbleTrailing = false
    let failed: () -> Void

    private var title: String { folder == nil ? "Ask your agent" : "Ask about this folder" }
    /// About as long as the title, so the button keeps its width and nothing beside it moves.
    private static let copiedTitle = "Prompt copied"

    @State private var copied = false
    @State private var clicks = 0
    @State private var hovered = false
    @State private var wordsWidth: CGFloat = 0
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: copy) {
            Label(
                words: copied ? Self.copiedTitle : title, copied: copied, compact: compact, hovered: hovered,
                width: wordsWidth, side: side, face: face)
        }
        .buttonStyle(.still)
        .focused($focused)
        .pointerOver { hovered = $0 }
        .background(alignment: .leading) { measure }
        .overlay(alignment: bubbleTrailing ? .topTrailing : .top) { bubble }
        .accessibilityLabel(copied ? "Prompt copied" : title)
        .accessibilityHint(
            folder == nil
                ? "Copies a prompt to paste into your agent."
                : "Copies a read-only question including this folder’s path."
        )
        .onChange(of: folder) { copied = false }
        .task(id: clicks) {
            guard clicks > 0, (try? await Task.sleep(for: Toast.duration)) != nil else { return }
            copied = false
        }
    }

    private func face(_ pressed: Bool) -> AgentFace {
        AgentFace(
            gaze: gaze, mood: copied ? .happy : mood, alert: hovered, pressed: pressed, visible: visible,
            side: side)
    }

    /// The longer of its words, for the one width.
    private var measure: some View {
        ZStack {
            Text(title)
            Text(Self.copiedTitle)
        }
        .font(WholeType.emphasis)
        .fixedSize()
        .hidden()
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { wordsWidth = $0 }
        .accessibilityHidden(true)
    }

    /// What the head alone says: its name under the pointer, then that it copied.
    private var bubble: some View {
        ZStack {
            if compact && (hovered || focused || copied) {
                ZStack {
                    Text(copied ? Self.copiedTitle : title)
                        .id(copied)
                        .transition(WholeMotion.meltTransition)
                }
                .font(WholeType.body)
                .fixedSize()
                .padding(.horizontal, WholeMetrics.inset)
                .padding(.vertical, WholeMetrics.boxGap)
                .wholeSurface(.bar, in: theme.shape(.control))
                .transition(WholeMotion.bubble)
            }
        }
        .wholeAnimation(WholeMotion.swap, value: copied)
        .fixedSize()
        .frame(width: 0, height: 0, alignment: bubbleTrailing ? .bottomTrailing : .bottom)
        .offset(y: -WholeMetrics.boxGap)
        .wholeAnimation(WholeMotion.bubbleMove, value: compact && (hovered || focused || copied))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func copy() {
        if let folder {
            guard let text = AgentPrompt.investigation(folder: folder) else { return failed() }
            NSPasteboard.general.clearContents()
            guard NSPasteboard.general.setString(text, forType: .string) else { return failed() }
        } else {
            guard prompt.copy(to: .general, fullAccess: AgentAccessModel.shared.isFull) else { return failed() }
        }
        copied = true
        clicks += 1
        AccessibilityNotification.Announcement("Prompt copied. Paste it into your agent.").post()
    }

    private struct Label: View {
        @Environment(\.controlPressed) private var pressed
        @Environment(\.wholeTheme) private var theme
        let words: String
        let copied: Bool
        let compact: Bool
        let hovered: Bool
        let width: CGFloat
        let side: CGFloat
        let face: (Bool) -> AgentFace

        var body: some View {
            let shape = theme.shape(.bar)
            HStack(spacing: 0) {
                face(pressed)
                ZStack(alignment: .leading) {
                    Text(words).id(copied).transition(WholeMotion.meltTransition)
                }
                .font(WholeType.emphasis)
                .lineLimit(1)
                .fixedSize()
                .wholeAnimation(WholeMotion.melt, value: copied)
                .opacity(compact ? 0 : 1)
                .animation(WholeMotion.handoff(in: !compact), value: compact)
                .frame(width: compact ? 0 : width + WholeMetrics.agentEnd, alignment: .leading)
            }
            .frame(height: side)
            .foregroundStyle(WholeColors.onContrast)
            .background(HighlightFill(shape, fill: WholeFill.contrast(.init(hovered: hovered, pressed: pressed))))
            .clipShape(shape)
            .wholeSurface(.bar, in: shape)
            .focusRing(shape)
            .contentShape(shape)
            .scaleEffect(pressed ? WholeMotion.pressScale : 1)
            .wholeAnimation(WholeMotion.facePress, value: pressed)
            .wholeAnimation(WholeMotion.bar, value: compact)
        }
    }
}
