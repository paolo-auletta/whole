import Foundation
import Observation
import WholeKit

/// Sharing anonymous usage, for the onboarding's page, the popover's one question and Settings. The choice and the counts
/// are `UsageRecorder`'s, and each finished day goes once (`UsageSender`).
@Observable final class UsageModel {
    static let shared = UsageModel(defaults: ownDefaults)

    @ObservationIgnored let recorder: UsageRecorder
    @ObservationIgnored private let defaults: UserDefaults
    private(set) var choice: UsageChoice
    /// "See what's shared", over the window.
    var presented = false
    /// The popover's question: whether it has one this time, and where it is.
    private(set) var hasQuestion = false
    private(set) var question = Question.closed

    enum Question { case open, thanked, closed }

    @ObservationIgnored private var sending: Task<Void, Never>?
    @ObservationIgnored private var nextLook = ContinuousClock.now

    init(defaults: UserDefaults) {
        self.defaults = defaults
        recorder = UsageRecorder(defaults: defaults)
        choice = recorder.choice
    }

    /// On the sampling clock, which has no timer to add to: at launch and then once an hour, it notes that Whole runs today
    /// and sends the finished days still waiting. Only the installed app sends; a Debug build says where to
    /// (`-WholeDebugUsageAddress http://localhost:3000/api/usage`).
    func tick() {
        guard ContinuousClock.now >= nextLook else { return }
        nextLook = .now + .seconds(3600)
        guard isSharing, sending == nil else { return }
        recorder.ran()
        guard let address = Self.address else { return }
        sending = Task {
            await UsageSender(to: address).sendPending(from: recorder)
            sending = nil
        }
    }

    var isSharing: Bool {
        get { choice == .sharing }
        set { choose(newValue ? .sharing : .declined) }
    }

    private func choose(_ next: UsageChoice) {
        if next != .sharing { sending?.cancel() }
        recorder.choose(next)
        choice = next
        // Whole is open: today counts.
        recorder.opened()
    }

    /// The onboarding's page was passed: leaving the switch off is an answer, so the popover never asks again.
    func passedOnboarding() {
        if choice == .undecided { choose(.declined) }
    }

    /// Whoever set Whole up before there was a page for it is asked once, in the popover, until they answer.
    func popoverOpened() {
        recorder.opened()
        hasQuestion =
            choice == .undecided && OnboardingRecord(defaults: defaults).isCompleted
        question = hasQuestion ? .open : .closed
    }

    func answer(_ shares: Bool) {
        guard question == .open else { return }
        choose(shares ? .sharing : .declined)
        question = shares ? .thanked : .closed
        Task {
            if shares { try? await Task.sleep(for: WholeMotion.usageThanks) }
            // The panel opened again meanwhile, with nothing to ask.
            guard hasQuestion else { return }
            question = .closed
            try? await Task.sleep(for: WholeMotion.usageFold)
            hasQuestion = false
        }
    }

    #if DEBUG
        /// The gallery and a hidden run have a throwaway choice. `-OnboardingCompleted YES` asks in the
        /// popover.
        private static let ownDefaults =
            Gallery.isRequested || StatusItemController.hidden
            ? AppDelegate.scratchDefaults(name: "dev.whole.debug.usage") : UserDefaults.standard
        private static let address = UserDefaults.standard.string(forKey: "WholeDebugUsageAddress").flatMap(
            URL.init(string:))
    #else
        private static let ownDefaults = UserDefaults.standard
        private static let address: URL? = UsageSender.address
    #endif
}
