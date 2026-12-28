import AppKit
import SwiftUI

/// Motion besides the popover's frame (docs/design/README.md, "Motion"), for the popover and the window. Each one is
/// scoped to the value it animates (`.animation(_:value:)`), never `withAnimation`, so nothing it touches moves the
/// layout, and none keeps a timer once it ends. With Reduce Motion none of them runs (`ReduceMotion`): the one
/// exception is the onboarding's page change, which cross-fades instead (`crossfade`), as a page that just switched
/// would read as a glitch.
///
/// Three kinds, by type: an `Animation` is a SwiftUI animation; a `TimeInterval` (seconds) is an AppKit or Core
/// Animation duration, or a delay; a `Duration` is how long something waits (`Task.sleep`).
enum MotionStyle: String {
    case full, reduced
}

enum WholeMotion {
    /// A button's `shimmer`: one lap, the wait before the first, and the rest between two.
    static let shimmerLap: TimeInterval = 2.5
    static let shimmerDelay: Duration = .milliseconds(650)
    static let shimmerRest: Duration = .seconds(5)
    /// Observable appearance storage, shared by SwiftUI and imperative AppKit animations.
    static var isReduced: Bool { WholeAppearance.shared.motionStyle == .reduced }
    private static var shortReveal: Animation { .timingCurve(0.23, 1, 0.32, 1, duration: 0.2) }
    static var selection: Animation? { isReduced ? nil : expand }
    static func toastTransition(reduceMotion: Bool) -> AnyTransition {
        guard isReduced else { return .opacity.combined(with: .offset(y: 8)) }
        return reduceMotion ? .identity : .opacity
    }

    // MARK: SwiftUI animations

    /// The fill on open (`OpenFill`): a critically damped spring (no overshoot) with a 0.5 s
    /// response. Fast at first, then a long tail: half the ticks are lit after about 0.15 s, the last few settle in
    /// slowly until about 0.5 s.
    static var fill: Animation { isReduced ? shortReveal : Animation.smooth(duration: 0.5) }
    /// Awake's ring sweeping on as it starts, tick by tick behind a soft edge, and winding back as it stops, quicker
    /// (`SweepTicks`). Both critically damped, and interruptible: a stop midway turns the edge round where it is.
    static func sweep(on: Bool) -> Animation {
        isReduced ? shortReveal : Animation.smooth(duration: on ? 0.7 : 0.45)
    }
    /// What stands in a gauge giving its place to something else (Awake's cup and its time), blurring through: longer
    /// than `swap`, so it moves with the ring around it.
    static let melt = Animation.smooth(duration: 0.35)
    static var meltTransition: AnyTransition { isReduced ? .opacity : AnyTransition(.blurReplace) }
    /// A new value while it's shown (`liveAnimation`): the same spring, shorter (about
    /// 0.3 s). The ticks and segments ease from the old count to the new one, and the disk's figures roll their
    /// digits.
    static let update = Animation.smooth(duration: 0.3)
    /// The disk's sunburst sweeping in, on its first appearance and a new scan (`Sunburst`): the chart revealed
    /// clockwise from the top behind one edge, every ring at once, on one critically damped spring.
    static var sunburst: Animation { isReduced ? shortReveal : Animation.smooth(duration: 0.5) }
    /// The disk's sunburst zooming into a folder that opens, or out of it when it goes up (`SunburstZoom`): the
    /// folder's wedge widening to the circle as its rings move in, or the reverse. Critically damped, half a
    /// second. It hands over to the still chart when the animation is done.
    static var sunburstZoom: Animation { isReduced ? Animation.smooth(duration: 0.2) : Animation.smooth(duration: 0.5) }
    /// Disk category emphasis and the short settle into a timer slot.
    static let diskFocus = Animation.smooth(duration: 0.18)
    static let presetSettle = Animation.smooth(duration: 0.21)
    /// A control's highlight fading in and out (`HighlightFill`): hover, press and selection alike.
    static let hover = Animation.easeOut(duration: 0.12)
    /// A stepped value (the Awake duration wheels) rolling its digits to the next one, at the hover's pace; Reduced
    /// shows the new value at once.
    static var step: Animation? { isReduced ? nil : hover }
    static func stepTransition(value: Double) -> ContentTransition {
        isReduced ? .identity : .numericText(value: value)
    }
    /// One selection moving between choices, shared by tabs and segmented controls.
    static let expand = Animation.smooth(duration: 0.28)
    /// A folder's column pushing in beside the search results, and back out. Nothing fades across anything.
    static var column: Animation? { isReduced ? nil : Animation.smooth(duration: 0.32) }
    /// A tip (`TipPanel`) fading in and out, and the bar's other parts muting under a hovered one: as quick as a
    /// highlight, so the tip arrives with the pointer.
    static let tip = Animation.easeOut(duration: 0.12)
    /// A bar's tip moving to the next part under the pointer: it glides there as one piece, its words already the new
    /// part's (cross-fading them, two names read over each other).
    static var tipGlide: Animation? { isReduced ? nil : shortReveal }
    /// One label giving its place to another in the same spot (a gauge card's name and its Free pill).
    static let swap = Animation.easeOut(duration: 0.12)
    /// A page's search opening or closing: the sentence becomes the field.
    static var search: Animation { isReduced ? shortReveal : Animation.smooth(duration: 0.26) }
    /// One line of words giving its place to another: the old ones gone before the new ones come, never both at once.
    static var handOver: AnyTransition {
        .asymmetric(
            insertion: .opacity.animation(isReduced ? nil : .easeOut(duration: 0.14).delay(0.07)),
            removal: .opacity.animation(isReduced ? nil : .easeOut(duration: 0.07)))
    }
    /// The search's filters coming in one after another, just behind the room made for them.
    static func filterIn(_ index: Int) -> Animation? {
        isReduced ? nil : Animation.smooth(duration: 0.24).delay(0.05 + 0.03 * Double(index))
    }
    /// What moves with the panel's edge as a drawer opens or closes (Quick Clean's rows as some go): the frame's own curve and duration, so they read as one motion.
    static var drawerContent: Animation? { isReduced ? nil : Animation.easeInOut(duration: drawer) }
    /// Quick Clean's words taking its icons' place as the drawer opens, and its icons settling: most of the way in the
    /// first frames, so they're there before the edge is.
    static var drawerLead: Animation? { isReduced ? nil : shortReveal }
    /// Icons leaving one place in a drawer for another (Quick Clean's stack and its rows): out fast, in as the place is
    /// clear. Opacity only, so reduced motion keeps it.
    static func iconFade(in arriving: Bool) -> Animation {
        arriving ? .easeOut(duration: 0.12).delay(0.03) : .easeOut(duration: 0.07)
    }
    /// A page's content giving its place to other content (the Disk page's folders and its caches): the old goes fast and
    /// the new comes right behind it, so two lists are never read over each other. Opacity only.
    static func handoff(in arriving: Bool) -> Animation {
        arriving ? .easeOut(duration: 0.16).delay(0.03) : .easeOut(duration: 0.1)
    }
    static var handoffTransition: AnyTransition {
        .asymmetric(
            insertion: .opacity.animation(handoff(in: true)), removal: .opacity.animation(handoff(in: false)))
    }
    /// What waits on something else dimming and coming back (`WholeOpacity.dimmed`: the last scan's rows under a
    /// new one, the popover under a gauge's Free), and the footer's status changing with it. Opacity only.
    static let dim = Animation.easeInOut(duration: 0.2)
    /// The caches going out of the window's bar as they're cleared, from the right.
    static let cleanFinish = Duration.milliseconds(350)
    static var cleanProgress: Animation? { isReduced || ReduceMotion.isOn ? nil : .easeOut(duration: 0.32) }
    static var cleaning: Animation? { isReduced || ReduceMotion.isOn ? nil : Animation.easeInOut(duration: 1.2) }
    /// A toast appearing and going (`Toast`).
    static let toast = Animation.easeOut(duration: 0.2)
    /// An onboarding page leaving, then the next one arriving, a moment after it's gone, and how far it comes from.
    static let pageOut = Animation.easeOut(duration: 0.1)
    static let pageIn = Animation.easeOut(duration: 0.24).delay(0.09)
    static let pageShift: CGFloat = 10
    /// The onboarding's page changing (`AnyTransition.onboardingPage`): the page dots' pill and the buttons' labels move with it (a grant's "Allowed" takes `handOver`). A critically damped
    /// spring.
    static var page: Animation { isReduced ? shortReveal : Animation.smooth(duration: 0.35) }
    /// A piece of the window's bar growing and shrinking (`WindowBarPiece`), with the least of a settle at the end, and
    /// what it holds giving way to what's next as it does.
    static var bar: Animation? { isReduced ? nil : Animation.spring(duration: 0.38, bounce: 0.14) }
    static var barSwap: AnyTransition {
        let fade = Animation.easeOut(duration: 0.2)
        return isReduced ? .opacity.animation(swap) : AnyTransition(.blurReplace).animation(fade)
    }
    /// Quick Clean coming into the bar as **Ask your agent** makes room for it: it follows the edge that uncovers it. It
    /// leaves at once.
    static var barPiece: AnyTransition {
        guard !isReduced, !ReduceMotion.isOn else { return .opacity.animation(swap) }
        return .asymmetric(
            insertion: .opacity.animation(.easeOut(duration: 0.18).delay(0.07))
                .combined(with: .offset(x: 18).animation(.spring(duration: 0.38, bounce: 0.14))),
            removal: .opacity.animation(.easeOut(duration: 0.08)))
    }
    /// A button leaving its row as the others close up (`bar`), and coming back once they've made room.
    static var buttonSwap: AnyTransition {
        guard !isReduced else { return .opacity.animation(swap) }
        let away = AnyTransition.scale(scale: 0.5).combined(with: .opacity)
        return .asymmetric(
            insertion: away.animation(.spring(duration: 0.3, bounce: 0.14).delay(0.08)),
            removal: away.animation(.easeOut(duration: 0.14)))
    }
    /// The agent's face (`AgentFace`). Its eyes turning after the pointer, a beat behind it.
    static let faceLook = Animation.smooth(duration: 0.28)
    /// Its eyes shutting and bending into a smile, and back: the one thing in the window with a real bounce, as it's the
    /// smallest.
    static let faceMood = Animation.spring(duration: 0.38, bounce: 0.32)
    /// The button giving under a press, and coming back.
    static let facePress = Animation.spring(duration: 0.24, bounce: 0.3)
    static var pressScale: CGFloat { isReduced || ReduceMotion.isOn ? 1 : 0.95 }
    /// A blink: shut faster than it opens, with seconds between two.
    static let blinkShut = Animation.easeIn(duration: 0.07)
    static let blinkOpen = Animation.easeOut(duration: 0.14)
    static let blinkHold = Duration.milliseconds(85)
    static let blinkRest = 2.8...6.5
    /// What the head says, coming out of it.
    static var bubbleMove: Animation? { isReduced ? nil : .spring(duration: 0.26, bounce: 0.18) }
    static var bubble: AnyTransition {
        isReduced
            ? .opacity.animation(swap)
            : .asymmetric(
                insertion: .scale(scale: 0.8, anchor: .bottom).combined(with: .opacity).combined(with: .offset(y: 6)),
                removal: .opacity.animation(swap))
    }
    /// The onboarding's page changing under Reduce Motion: a plain cross-fade, the one motion Reduce Motion keeps.
    static let crossfade = Animation.easeInOut(duration: 0.2)

    // MARK: Durations and delays, in seconds (AppKit, Core Animation)

    /// The menu bar panel fading in as it opens and out as it closes (its window's alpha), ease out: quick, and
    /// quicker out.
    static let panelFadeIn: TimeInterval = 0.12
    static let panelFadeOut: TimeInterval = 0.1
    /// A drawer opening or closing: the panel's frame (ease in-out), and the trend's fade with it.
    static let drawer: TimeInterval = 0.22
    /// Clear the old labels early so app names and chart values don't read through each other.
    /// The new body settles with the panel edge. Only the body fades, never the switch or divider.
    static func detailTransition(reduceMotion: Bool) -> AnyTransition {
        guard !reduceMotion else { return .identity }
        let lead = drawer / 4
        return .asymmetric(
            insertion: .opacity.animation(.easeInOut(duration: drawer - lead).delay(lead)),
            removal: .opacity.animation(.easeOut(duration: drawer / 2)))
    }
    /// Full-width activity labels fade through a clear interval for the ring to change sides.
    static let activityPill: TimeInterval = 0.22
    static let activityFade: TimeInterval = 0.12
    static let activitySlide: TimeInterval = 0.30
    static let activityTravel: TimeInterval = 0.35
    /// One full sweep of `PendingDots`'s three-dot wave, the pulse each dot rides, and the stagger between them.
    static let pendingWave: TimeInterval = 1.2
    static let pendingPulse: TimeInterval = 0.54
    static let pendingStagger: TimeInterval = 0.15
    /// Quick capture's overlay fading in as capture mode starts (it goes at once, so the capture never waits on it).
    static let captureOverlayIn: TimeInterval = 0.12
    /// The capture's toast coming down from under the menu bar (`captureToastDrop` points, fading in) and fading out.
    static let captureToastIn: TimeInterval = 0.22
    static let captureToastOut: TimeInterval = 0.18
    static let captureToastDrop: CGFloat = 10

    // MARK: Waits

    /// How long a button in the bar waits before it says so: most checks are quicker.
    static let barWait = Duration.milliseconds(150)
    /// How long the bar takes to grow (`bar`), until which it doesn't answer the pointer.
    static let barGrowth = Duration.milliseconds(450)
    /// How long the bar says what was cleaned before it goes back to rest.
    static let barResult = Duration.seconds(2.6)
    /// How long "Allowed" shows on the Full Disk Access page before the onboarding moves on by itself.
    static let grantBeat = Duration.seconds(1.2)
    /// The guide's switch showing what to do, over and over: off for a moment, then on for longer.
    static let switchHintOff = Duration.seconds(1.1)
    static let switchHintOn = Duration.seconds(2.4)
    /// "You're set": the pointer waiting, going to the ring, and its click, before the panel opens.
    static let ringWait = Duration.seconds(0.5)
    static let ringReach = Animation.smooth(duration: 0.7)
    static let ringReachWait = Duration.seconds(0.75)
    static let ringPress = Duration.seconds(0.14)
    static let ringLeave = Duration.seconds(0.9)
    /// "You're set", its agent: waiting for the panel to open, then each question typed, sent, thought about and answered,
    /// and how long the answer stays.
    static let agentWait = Duration.seconds(2.2)
    static let agentPause = Duration.milliseconds(350)
    static let agentKey = Duration.milliseconds(38)
    static let agentThinks = Duration.milliseconds(900)
    static let agentDot = Duration.milliseconds(220)
    static let agentRests = Duration.seconds(3.2)
    /// The agent that's asked rising in its Dock.
    static let dockLift = Animation.spring(duration: 0.4, bounce: 0.35)
    /// The usage message (`UsageMessage`): its rows counting up, then lighting as sharing is turned on, one after another;
    /// and how long the popover says thanks.
    static func usageRow(_ index: Int, arriving: Bool = false) -> Animation? {
        isReduced ? nil : Animation.smooth(duration: 0.4).delay(0.055 * Double(index) + (arriving ? 0.3 : 0))
    }
    static let usageThanks = Duration.seconds(1.8)
    /// Until the popover's question is folded: the panel's own time (`drawer`), and a little.
    static let usageFold = Duration.seconds(0.4)
    /// From the welcome to the first page and back, in a window that stays still. The picture leads, sliding in from the
    /// side the user is going to; the words follow it and the welcome leaves at once, both with less motion. Going back
    /// everything leaves together, faster.
    static let welcomeOut = Animation.easeOut(duration: 0.14)
    static let welcomeIn = Animation.smooth(duration: 0.4).delay(0.1)
    static let welcomeScale: CGFloat = 0.96
    static let arrival = Animation.smooth(duration: 0.65)
    static let arrivalWords = Animation.smooth(duration: 0.45).delay(0.12)
    static let departure = Animation.smooth(duration: 0.4)
    static let arrivalWordsShift: CGFloat = 20
    /// "You're set" taking over from the last page, and leaving: as the welcome does.
    static let finale = AnyTransition.asymmetric(
        insertion: .opacity.combined(with: .scale(scale: welcomeScale)).animation(welcomeIn),
        removal: .opacity.animation(welcomeOut))
    /// The ring around a switch in System Settings: landing on it, then pulsing.
    static let ringLand = Animation.smooth(duration: 0.35)
    static let ringPulse = Animation.easeOut(duration: 1.5).repeatForever(autoreverses: false)
    /// How long the pointer rests on something before its tip shows (`wholeTip`), as a system tooltip waits.
    static let tipDelay = Duration.seconds(0.5)
    /// How long the capture's toast stays: text copied, then a short notice (no text found), then one with something
    /// to do (allow Screen Recording). The pointer over it holds it; leaving starts the time again.
    static let captureToastLife = Duration.seconds(4)
    static let captureNoticeLife = Duration.seconds(2.5)
    static let captureActionLife = Duration.seconds(8)
    /// How long a capture's recognition runs before the toast says it's reading (usually it's done in a tenth of a
    /// second, and the result is the first toast).
    static let captureReadingDelay = Duration.seconds(0.4)
}

/// Reduce Motion, in one place for SwiftUI and AppKit (docs/design/README.md, "Motion"). SwiftUI views read the
/// environment through `.wholeAnimation(_:value:)` and `ReduceMotion.animation(_:_:)`; AppKit code asks
/// `ReduceMotion.isOn` and animates through `ReduceMotion.run`.
enum ReduceMotion {
    /// Whether the user asked for less motion: AppKit's reading of the setting SwiftUI's
    /// `accessibilityReduceMotion` reflects.
    static var isOn: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// `animation`, or none under Reduce Motion.
    static func animation(_ animation: Animation?, _ reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : animation
    }

    /// Runs `changes` through the animator over `duration` with `timing`, or at once under Reduce Motion (the
    /// `animator()` proxy then applies them with no duration). `completion` runs either way, on the main thread.
    @MainActor static func run(
        _ duration: TimeInterval, timing: CAMediaTimingFunctionName, changes: @escaping () -> Void,
        completion: (@MainActor () -> Void)? = nil
    ) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = isOn ? 0 : duration
            context.timingFunction = CAMediaTimingFunction(name: timing)
            changes()
        } completionHandler: {
            MainActor.assumeIsolated { completion?() }
        }
    }
}

/// `.animation(_:value:)` that reads Reduce Motion from the environment: none under it.
private struct WholeAnimation<Value: Equatable>: ViewModifier {
    let animation: Animation?
    let value: Value

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.animation(ReduceMotion.animation(animation, reduceMotion), value: value)
    }
}

extension View {
    /// Animates changes of `value` with `animation` (one of `WholeMotion`'s), and not at all under Reduce Motion.
    func wholeAnimation<Value: Equatable>(_ animation: Animation?, value: Value) -> some View {
        modifier(WholeAnimation(animation: animation, value: value))
    }
}

/// Animates a change of `value` with `WholeMotion.update`: a new reading eases in instead of jumping. A change to or
/// from a missing value (nil) just switches, and so does everything under Reduce Motion.
///
/// Only the content moves with it, never where it sits: its position and size are resolved by its parent
/// (`geometryGroup`), with the parent's own animation. A value scoped `.animation` otherwise takes over the view's frame
/// too, so a reading that lands while the layout moves (the window resizing) jumps the value to its new place
/// while the words beside it slide.
struct LiveAnimation<Value: Equatable>: ViewModifier {
    let value: Value?

    /// Whether the value was there before this change. Updated after each change, so it still holds the old answer
    /// while the change renders.
    @State private var had = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let reduced = WholeMotion.isReduced
        content
            .transaction { if reduced { $0.animation = nil } }
            .animation(had && value != nil && !reduceMotion && !reduced ? WholeMotion.update : nil, value: value)
            .geometryGroup()
            .onChange(of: value != nil, initial: true) { _, has in had = has }
    }
}

extension View {
    /// Eases a new reading in (`LiveAnimation`): pass the value as shown, nil when it's missing.
    func liveAnimation<Value: Equatable>(_ value: Value?) -> some View {
        modifier(LiveAnimation(value: value))
    }
}

/// Fills a gauge or a segment bar on open: `progress` runs from 0 to 1 once, and the content lights
/// that share of its ticks or segments (`MonitorGauge.filling`), one by one, so every part finishes together. It
/// starts when the view appears, or when its first value arrives if it has none yet. It runs once per open (the
/// panel is built on open), not when a section is switched to (`fillsOnOpen`), so later values ease in (`liveAnimation`) instead; and with Reduce Motion the values show
/// at once. Only the content's animatable progress moves, so it costs nothing once it ends: there's no timer.
struct OpenFill<Content: View>: View {
    /// Whether there's a value to fill up to. The fill waits for one.
    let ready: Bool
    @ViewBuilder let content: (Double) -> Content

    /// Nil until it fills: then empty, or already full where nothing opened (`fillsOnOpen` false).
    @State private var progress: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.fillsOnOpen) private var fillsOnOpen

    var body: some View {
        content(progress ?? (fillsOnOpen ? 0 : 1))
            // Scoped to the progress: values that change meanwhile don't take this animation.
            .animation(reduceMotion ? nil : WholeMotion.fill, value: progress)
            .onChange(of: ready, initial: true) { _, ready in
                if ready { progress = 1 }
            }
    }
}

extension EnvironmentValues {
    /// Whether `OpenFill` fills from empty as it appears: true when the popover opens; false for a section switched
    /// to inside an open popover, whose figures were already read and shouldn't build in again on every switch.
    @Entry var fillsOnOpen = true
}

/// Full presents finished drawer content. Reduced reveals each chart and breakdown together in 200 ms; content whose
/// reading arrives after the drawer opened (the first per-core load needs a second sample) shows at its final value.
struct DrawerReveal<Content: View>: View {
    var ready = true
    @ViewBuilder let content: (Double) -> Content
    @State private var appeared = false
    @State private var late = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        content(!WholeMotion.isReduced || appeared || late || reduceMotion ? 1 : 0)
            .animation(reduceMotion || !WholeMotion.isReduced ? nil : WholeMotion.fill, value: appeared)
            .onChange(of: ready, initial: true) { old, ready in
                guard ready else { return }
                // The initial call (old == new) reveals with the drawer; a later one is a late reading.
                if old == ready { appeared = true } else { late = true }
            }
    }
}
