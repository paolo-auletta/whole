import Foundation
import Observation
import WholeKit

/// The speed test as the popover shows it: the app's one `SpeedTestCoordinator` (shared with `whole net speedtest`),
/// its changes copied here on the main actor. It listens for the app's life, but that costs nothing between tests: the
/// coordinator only sends a change when a test starts, makes progress or ends. Nothing here reads on its own.
@Observable final class NetworkModel {
    private(set) var speedTest = SpeedTestCoordinator.Snapshot() { didSet { onActivityChange() } }
    @ObservationIgnored var onActivityChange: () -> Void = {}
    @ObservationIgnored let coordinator: SpeedTestCoordinator
    @ObservationIgnored private var listening: Task<Void, Never>?
    /// A picture of one state (the onboarding's; Debug: the Gallery, `-WholeDebugSpeedTest`): it never follows the coordinator, and
    /// Test speed and Stop do nothing, so no real test runs behind it.
    @ObservationIgnored private var pinned = false

    init(coordinator: SpeedTestCoordinator) {
        self.coordinator = coordinator
        listening = Task { [weak self] in
            for await snapshot in await coordinator.updates() {
                guard let self else { return }
                if snapshot != self.speedTest { self.speedTest = snapshot }
            }
        }
    }

    /// Shows `snapshot` and nothing else (`pinned`).
    init(pinned snapshot: SpeedTestCoordinator.Snapshot) {
        coordinator = SpeedTestCoordinator()
        speedTest = snapshot
        pinned = true
    }

    #if DEBUG
        /// Shows `snapshot` on a pinned model (the Gallery's `simulate`).
        func show(_ snapshot: SpeedTestCoordinator.Snapshot) {
            guard pinned, snapshot != speedTest else { return }
            speedTest = snapshot
        }
    #endif

    deinit { listening?.cancel() }

    /// Starts a test unless one runs. Closing the popover doesn't stop it; `stop()` does.
    func start() {
        guard !pinned else { return }
        UsageModel.shared.recorder.used(.speedTest)
        Task { await coordinator.start() }
    }

    func stop() {
        guard !pinned else { return }
        Task { await coordinator.stop() }
    }
}

extension SpeedTestCoordinator.Snapshot {
    var isFailure: Bool {
        switch failure {
        case .failed?, .busy?, .coolingDown?: true
        case .stopped?, nil: false
        }
    }

    /// What the test is doing, how it ended, or how old its result is.
    func words(now: Date) -> String {
        if let progress {
            switch progress.phase {
            case .starting: return "Starting…"
            case .download: return "Downloading…"
            case .upload: return "Uploading…"
            }
        }
        if stopping { return "Stopping…" }
        switch failure {
        case .stopped?: return "Stopped"
        case .failed(let reason)?:
            if finishing { return "Ending…" }
            switch reason {
            case .offline: return "Offline"
            case .timedOut: return "Timed out"
            case .noResult: return "No result"
            case .couldntStart, .reportNotWritten, .exited: return "Failed"
            }
        case .busy?: return "Busy"
        case .coolingDown?: return "Try later"
        case nil: break
        }
        guard let last else { return "Not tested" }
        return DiskFormat.age(of: last.testedAt, now: now)
    }
}
