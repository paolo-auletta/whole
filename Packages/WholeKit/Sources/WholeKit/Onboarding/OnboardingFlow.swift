import Foundation

/// A page of the onboarding window: only the steps that are actually needed (docs/design/README.md, "Onboarding").
public enum OnboardingStep: String, Sendable, Equatable, CaseIterable {
    /// What Whole is, in one sentence.
    case welcome
    /// Why Whole needs Full Disk Access, its state, and the button that opens System Settings.
    case fullDiskAccess
    /// "You're set": where Whole lives (the menu bar) and its popover, live. Its Continue ends the onboarding and opens
    /// the popover.
    case done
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
/// Full Disk Access report.
///
/// Welcome → Full Disk Access → You're set. The Full Disk Access page is dropped when the first report already says
/// `granted` while the user is still on the welcome, so a Mac that granted access earlier sees two pages. After that
/// the pages never change, so the page dots don't jump while the user is on them.
public struct OnboardingFlow: Sendable, Equatable {
    public private(set) var steps: [OnboardingStep] = OnboardingStep.allCases
    public private(set) var index = 0
    public private(set) var status: FullDiskAccessStatus = .checking
    /// +1 after a move forward, -1 after a move back: the page transition's direction.
    public private(set) var direction = 1
    /// Whether the pages are settled: after the first report, or once the user leaves the welcome.
    private var settled = false

    /// Starts on `step`: the welcome, or a later page when a relaunch picks the onboarding up again.
    public init(startingAt step: OnboardingStep = .welcome) {
        index = steps.firstIndex(of: step) ?? 0
        settled = index > 0
    }

    public var step: OnboardingStep { steps[index] }
    public var isLastStep: Bool { index == steps.count - 1 }
    public var canGoBack: Bool { index > 0 }

    /// Whether the primary button is enabled: on the Full Disk Access page once access is granted, or when Whole can't
    /// tell (`unknown`: a home it doesn't probe, say), so it never holds the user there; always elsewhere.
    public var canContinue: Bool {
        step != .fullDiskAccess || status.isGranted || status == .unknown
    }

    /// Whether the quiet "Not Now" shows: on the Full Disk Access page while access is known to be missing (or still
    /// being checked).
    public var canSkip: Bool { step == .fullDiskAccess && !status.isGranted && status != .unknown }

    /// Takes a new report. Returns true when access has just become granted (it wasn't before): on the Full Disk Access
    /// page, the app shows "Allowed" for a beat and then calls `advanceAfterGrant()`.
    @discardableResult public mutating func update(_ report: FullDiskAccessReport?) -> Bool {
        let was = status
        status = FullDiskAccessStatus(report)
        if !settled, report != nil {
            settled = true
            if status.isGranted, index == 0 { steps.removeAll { $0 == .fullDiskAccess } }
        }
        return status.isGranted && !was.isGranted
    }

    /// Goes to the next page. Returns true when the user finished the last one.
    public mutating func advance() -> Bool {
        settled = true
        guard !isLastStep else { return true }
        index += 1
        direction = 1
        return false
    }

    public mutating func back() {
        guard index > 0 else { return }
        index -= 1
        direction = -1
    }

    /// "Not Now" on the Full Disk Access page: on to "You're set", which still says where Whole lives.
    public mutating func skip() {
        guard canSkip, let done = steps.firstIndex(of: .done) else { return }
        settled = true
        index = done
        direction = 1
    }

    /// After the grant's beat: on to "You're set", if the user is still on the Full Disk Access page and access is
    /// still granted. Returns whether it moved.
    @discardableResult public mutating func advanceAfterGrant() -> Bool {
        guard step == .fullDiskAccess, status.isGranted else { return false }
        return !advance()
    }
}

/// What Whole remembers about the onboarding, in `UserDefaults`.
///
/// The onboarding opens on its own at the first launch. It's completed only by the last page's Continue, by Not Now,
/// or by closing its window; until then the page reached is remembered, with the time of the last thing the user did
/// in it that can relaunch Whole: the click on Allow, or reaching "You're set" (System Settings offers "Quit & Reopen"
/// after a grant, and the user may take it on either page). A launch within `resumeWindow` of that, with the
/// onboarding not completed, opens it again: on "You're set" if access is granted by then, on Full Disk Access if not.
public struct OnboardingRecord {
    public static let shownKey = "OnboardingShown"
    /// A launch argument (`-WholeLaunchedInBackground YES`) the CLI passes when it starts the app without activating
    /// it: such a launch doesn't open the first-launch onboarding over whatever the user is doing.
    public static let backgroundLaunchKey = "WholeLaunchedInBackground"
    public static let completedKey = "OnboardingCompleted"
    public static let stepKey = "OnboardingStep"
    public static let activityAtKey = "OnboardingActivityAt"
    /// Written by the first build, which marked the onboarding completed on a grant. Removed on every write.
    static let legacyAllowedAtKey = "OnboardingAllowedAt"
    /// How long after the last onboarding activity a relaunch picks the onboarding up again.
    public static let resumeWindow: TimeInterval = 10 * 60

    private let defaults: UserDefaults

    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    public var wasShown: Bool { defaults.bool(forKey: Self.shownKey) }
    public var isCompleted: Bool { defaults.bool(forKey: Self.completedKey) }
    public var step: OnboardingStep? { defaults.string(forKey: Self.stepKey).flatMap(OnboardingStep.init(rawValue:)) }
    /// The last activity. A record from the first build has only its click on Allow (`legacyAllowedAtKey`), which counts
    /// until the onboarding is completed or reaches a page here.
    public var activityAt: Date? {
        (defaults.object(forKey: Self.activityAtKey) ?? defaults.object(forKey: Self.legacyAllowedAtKey)) as? Date
    }

    /// Whether a launch now may resume the onboarding, so it's worth checking access before deciding
    /// (`launchStep(access:now:)`).
    public func mayResume(now: Date = Date()) -> Bool {
        wasShown && !isCompleted && Self.isRecent(activityAt, now: now)
    }

    /// The page the onboarding window opens on at launch, or nil when launching doesn't open it. `access` is the
    /// check made at launch; it matters only for a resume.
    public func launchStep(access: FullDiskAccess?, now: Date = Date()) -> OnboardingStep? {
        Self.launchStep(
            shown: wasShown, completed: isCompleted, activityAt: activityAt, access: access, now: now)
    }

    public static func launchStep(
        shown: Bool, completed: Bool, activityAt: Date?, access: FullDiskAccess?, now: Date
    ) -> OnboardingStep? {
        guard shown else { return .welcome }
        guard !completed, isRecent(activityAt, now: now) else { return nil }
        return access == .granted ? .done : .fullDiskAccess
    }

    static func isRecent(_ date: Date?, now: Date) -> Bool {
        guard let date else { return false }
        let elapsed = now.timeIntervalSince(date)
        return elapsed >= 0 && elapsed < resumeWindow
    }

    public func markShown() {
        defaults.set(true, forKey: Self.shownKey)
    }

    /// The user reached `step`. Reaching "You're set" counts as activity: Settings' "Quit & Reopen" may come next.
    public func markReached(_ step: OnboardingStep, at date: Date = Date()) {
        defaults.set(step.rawValue, forKey: Self.stepKey)
        // Only new activity replaces the first build's Allow: going back to an earlier page keeps it.
        guard step == .done else { return }
        defaults.set(date, forKey: Self.activityAtKey)
        defaults.removeObject(forKey: Self.legacyAllowedAtKey)
    }

    /// The click on Allow, which opens System Settings. It reopens a completed onboarding (Not Now, then Back and
    /// Allow), so "Quit & Reopen" resumes it.
    public func markAllowRequested(at date: Date = Date()) {
        defaults.removeObject(forKey: Self.completedKey)
        defaults.set(OnboardingStep.fullDiskAccess.rawValue, forKey: Self.stepKey)
        defaults.set(date, forKey: Self.activityAtKey)
        defaults.removeObject(forKey: Self.legacyAllowedAtKey)
    }

    /// The last page's Continue, Not Now, or the window closed: nothing to resume.
    public func markCompleted() {
        defaults.set(true, forKey: Self.completedKey)
        defaults.removeObject(forKey: Self.stepKey)
        defaults.removeObject(forKey: Self.activityAtKey)
        defaults.removeObject(forKey: Self.legacyAllowedAtKey)
    }
}
