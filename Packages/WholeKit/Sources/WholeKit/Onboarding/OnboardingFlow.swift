import Foundation

/// A page of the onboarding window, in order (docs/design/WINDOW.md, "Onboarding").
public enum OnboardingStep: String, Sendable, Equatable, CaseIterable {
    /// What Whole is, in one sentence.
    case welcome
    /// Which of the three tools (Speed Test, Keep Awake, Quick Capture) are on.
    case tools
    /// Quick Capture's shortcut and Screen Recording. Only while the tool is on.
    case quickCapture
    /// Staying awake with the lid closed, which macOS asks to allow. Only while Keep Awake is on, on a Mac with a lid.
    /// After Screen Recording, which lets the guide find Whole's switch in System Settings and ring it.
    case keepAwake
    /// Why Whole needs Full Disk Access, its state, and the button that opens System Settings.
    case fullDiskAccess
    /// Light or dark, the corners and the surface.
    case appearance
    /// Whether to share anonymous usage, off unless the user turns it on, beside all of what's shared.
    case usage
    /// "You're set": where Whole lives (the menu bar) and its popover, live. Its Continue ends the onboarding and opens
    /// the popover.
    case done

    /// Whether the page asks for a permission, so it can be skipped.
    public var asksPermission: Bool { self == .keepAwake || self == .quickCapture || self == .fullDiskAccess }
}

/// Whether Whole can keep the Mac awake with the lid closed: its helper, allowed by the user in Login Items.
public enum LidAccess: Sendable, Equatable {
    /// Not known yet.
    case checking
    case needsApproval
    /// The helper answered.
    case allowed
    /// Allowed, or not needed, but the helper doesn't answer.
    case unavailable

    public init(_ outcome: LidHoldOutcome) {
        switch outcome {
        case .held: self = .allowed
        case .needsApproval: self = .needsApproval
        case .unavailable: self = .unavailable
        }
    }
}

/// What the Full Disk Access row says, from the latest `ProtectedRootsAccessProbe` report.
public enum FullDiskAccessStatus: Sendable, Equatable {
    /// No report yet.
    case checking
    case granted
    case denied
    /// Some protected roots are readable and others aren't (macOS 27.3 can grant per folder). `missing` names the
    /// roots access is denied to, in the report's order, as `whole status` does: an unknown root isn't one to switch
    /// on. Empty when the report didn't say which.
    case partial(missing: [String])
    /// The probe couldn't tell.
    case unknown

    public init(_ report: FullDiskAccessReport?) {
        guard let report else {
            self = .checking
            return
        }
        switch report.fullDiskAccess {
        case .granted: self = .granted
        case .denied: self = .denied
        case .unknown: self = .unknown
        case .partial:
            self = .partial(missing: report.roots.filter { $0.access == .denied }.map(\.name))
        }
    }

    public var isGranted: Bool { self == .granted }

    /// Whether Whole knows it can't read some protected roots, so the window offers to fix it. `checking` and
    /// `unknown` don't: a banner for a guess would be noise.
    public var needsAccess: Bool {
        switch self {
        case .denied, .partial: true
        case .checking, .granted, .unknown: false
        }
    }
}

/// The onboarding's pages and where the user is in them. Pure state: the window shows it and the app feeds it each
/// permission's state and which tools are on.
///
/// Welcome → Tools → Quick Capture → Keep Awake → Full Disk Access → Appearance → Usage → You're set. Keep Awake's and Quick
/// Capture's pages are there while the tool is on. A permission granted before the onboarding opened needs no page. Granted later, its page stays, so
/// the page dots don't jump while the user is on them.
public struct OnboardingFlow: Sendable, Equatable {
    public private(set) var step: OnboardingStep
    public private(set) var status: FullDiskAccessStatus = .checking
    /// Full Disk Access came while Whole was running: System Settings is asking to quit and reopen it. The page waits for
    /// that, and the reopened app moves on.
    public private(set) var needsReopen = false
    public private(set) var screenRecording: ScreenRecordingAccess
    public private(set) var lid: LidAccess = .checking
    /// Whether the Keep Awake tool is on and this Mac can use it with the lid closed.
    public var holdsLid: Bool
    /// Whether the Quick Capture tool is on.
    public var capturesText: Bool
    /// +1 after a move forward, -1 after a move back: the page transition's direction.
    public private(set) var direction = 1
    /// The pages that aren't needed, as their permission was there from the start.
    private var dropped: Set<OnboardingStep> = []
    /// Whether the Full Disk Access page is settled: after the first report, or once the user leaves the welcome.
    private var settled = false

    /// Starts on `step`: the welcome, or a later page when a relaunch picks the onboarding up again, which keeps every
    /// page.
    public init(
        startingAt step: OnboardingStep = .welcome, holdsLid: Bool = true, capturesText: Bool = true,
        screenRecording: ScreenRecordingAccess = .denied
    ) {
        self.step = step
        self.holdsLid = holdsLid
        self.capturesText = capturesText
        self.screenRecording = screenRecording
        settled = step != .welcome
        if step == .welcome, screenRecording == .granted { dropped.insert(.quickCapture) }
    }

    /// The pages, the current one always among them.
    public var steps: [OnboardingStep] {
        OnboardingStep.allCases.filter { page in
            page == step
                || !(dropped.contains(page) || page == .keepAwake && !holdsLid
                    || page == .quickCapture && !capturesText)
        }
    }

    public var index: Int { steps.firstIndex(of: step) ?? 0 }
    public var isLastStep: Bool { step == .done }
    public var canGoBack: Bool { step != .welcome }

    /// Whether the current page's permission is known to be missing, or still being checked. When Whole can't tell
    /// (`unknown`), it never holds the user there.
    private var waitsForPermission: Bool {
        switch step {
        case .keepAwake: lid == .needsApproval || lid == .checking
        case .quickCapture: screenRecording == .denied
        case .fullDiskAccess: !status.isGranted && status != .unknown
        case .welcome, .tools, .appearance, .usage, .done: false
        }
    }

    /// Whether the primary button is enabled: on a permission's page once it's granted, or when Whole can't tell;
    /// always elsewhere.
    public var canContinue: Bool { !waitsForPermission }

    /// Whether the primary button reopens Whole rather than going on: for a grant Settings' "Quit & Reopen" was put off on.
    public var asksToReopen: Bool { step == .fullDiskAccess && needsReopen }

    /// Whether the quiet "Skip for Now" shows, in the primary button's place while it's disabled.
    public var canSkip: Bool { waitsForPermission }

    /// Takes a new Full Disk Access report. Returns true when Whole finds access already granted, as after "Quit &
    /// Reopen": on its page, the app shows "Allowed" for a beat and then calls `advanceAfterGrant(on:)`. Granted while
    /// it was known to be missing, it `needsReopen` first.
    @discardableResult public mutating func update(_ report: FullDiskAccessReport?) -> Bool {
        let was = status
        status = FullDiskAccessStatus(report)
        if !settled, report != nil {
            settled = true
            if status.isGranted { dropped.insert(.fullDiskAccess) }
        }
        needsReopen = status.isGranted && (needsReopen || was.needsAccess)
        return status.isGranted && !was.isGranted && !needsReopen
    }

    /// Takes Screen Recording's state. Returns true when it has just been granted, as `update(_:)`.
    @discardableResult public mutating func update(_ access: ScreenRecordingAccess) -> Bool {
        let was = screenRecording
        screenRecording = access
        return access == .granted && was != .granted
    }

    /// Takes the lid's state. Returns true when it has just been allowed, as `update(_:)`.
    @discardableResult public mutating func update(_ access: LidAccess) -> Bool {
        let was = lid
        lid = access
        if was == .checking, access == .allowed, step == .welcome { dropped.insert(.keepAwake) }
        return access == .allowed && was != .allowed
    }

    /// Goes to the next page. Returns true when the user finished the last one.
    public mutating func advance() -> Bool {
        settled = true
        let steps = steps
        guard let next = steps.firstIndex(of: step).map({ $0 + 1 }), next < steps.count else { return true }
        step = steps[next]
        direction = 1
        return false
    }

    public mutating func back() {
        let steps = steps
        guard let index = steps.firstIndex(of: step), index > 0 else { return }
        step = steps[index - 1]
        direction = -1
    }

    /// "Skip for Now" on a permission's page: on to the next one, without it.
    public mutating func skip() {
        guard canSkip else { return }
        _ = advance()
    }

    /// After the grant's beat on `page`: on to the next one, if the user is still there and the permission is still
    /// granted. Returns whether it moved.
    @discardableResult public mutating func advanceAfterGrant(on page: OnboardingStep) -> Bool {
        guard step == page, page.asksPermission, canContinue else { return false }
        _ = advance()
        return true
    }
}

/// What Whole remembers about the onboarding, in `UserDefaults`.
///
/// The onboarding opens on its own at the first launch. The last page's Continue or closing its window completes it.
/// Until then the page reached is remembered, and each launch opens it again there: granting a permission makes System
/// Settings offer "Quit & Reopen", and a quit or an update may come in the middle too.
public struct OnboardingRecord {
    public static let shownKey = "OnboardingShown"
    /// A launch argument (`-WholeLaunchedInBackground YES`) the CLI passes when it starts the app without activating
    /// it: such a launch doesn't open the onboarding over whatever the user is doing.
    public static let backgroundLaunchKey = "WholeLaunchedInBackground"
    public static let completedKey = "OnboardingCompleted"
    public static let stepKey = "OnboardingStep"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    public var wasShown: Bool { defaults.bool(forKey: Self.shownKey) }
    public var isCompleted: Bool { defaults.bool(forKey: Self.completedKey) }
    public var step: OnboardingStep? { defaults.string(forKey: Self.stepKey).flatMap(OnboardingStep.init(rawValue:)) }

    /// The page the onboarding opens on now, or nil when it's been completed.
    public var dueStep: OnboardingStep? {
        guard wasShown else { return .welcome }
        return isCompleted ? nil : step ?? .welcome
    }

    /// The window opened on `step`.
    public func markShown(on step: OnboardingStep) {
        defaults.set(true, forKey: Self.shownKey)
        defaults.removeObject(forKey: Self.completedKey)
        markReached(step)
    }

    /// The user reached `step`.
    public func markReached(_ step: OnboardingStep) {
        defaults.set(step.rawValue, forKey: Self.stepKey)
    }

    /// The last page's Continue, or the window closed: nothing to resume.
    public func markCompleted() {
        defaults.set(true, forKey: Self.completedKey)
        defaults.removeObject(forKey: Self.stepKey)
    }
}
