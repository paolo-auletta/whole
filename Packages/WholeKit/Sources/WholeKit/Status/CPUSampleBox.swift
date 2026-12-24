import Synchronization

/// The latest CPU sample and the clock's schedule, written by the app's one sampling clock and read by IPC requests.
/// No second timer.
public final class CPUSampleBox: Sendable {
    private struct State {
        var sample: CPUSample?
        var samples = 0
        var schedule = SamplingSchedule.every(SamplingPolicy.idleInterval)
        var reasons: [SamplingReason] = []
    }

    private let state = Mutex(State())

    public init() {}

    public func record(_ newSample: CPUSample) {
        state.withLock {
            $0.sample = newSample
            $0.samples += 1
        }
    }

    /// Called by the app whenever it applies a sampling event, so `whole status` shows why sampling is paused or slow.
    public func update(from policy: SamplingPolicy) {
        state.withLock {
            $0.schedule = policy.schedule
            $0.reasons = policy.pauseReasons + policy.slowReasons
        }
    }

    public var latest: CPUSample? { state.withLock { $0.sample } }

    public var sampling: StatusSnapshot.Sampling { state.withLock { Self.sampling($0) } }

    /// The latest sample and the clock's state from one read, so a reply can't pair a sample with a count or schedule
    /// from a later tick.
    public var current: (cpu: StatusSnapshot.CPU, sampling: StatusSnapshot.Sampling) {
        state.withLock { (StatusSnapshot.CPU($0.sample), Self.sampling($0)) }
    }

    private static func sampling(_ state: State) -> StatusSnapshot.Sampling {
        let interval: Double? =
            if case .every(let duration) = state.schedule { duration.seconds } else { nil }
        let mode: StatusSnapshot.Sampling.State =
            if interval == nil {
                .paused
            } else if state.reasons.isEmpty {
                .running
            } else {
                .slowed
            }
        return .init(
            state: mode, intervalSeconds: interval, reasons: state.reasons.map(\.rawValue), samples: state.samples)
    }
}

extension Duration {
    fileprivate var seconds: Double {
        let (seconds, attoseconds) = components
        return Double(seconds) + Double(attoseconds) / 1e18
    }
}
