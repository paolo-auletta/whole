/// Whether the disk scan shown may be saved yet, beside Quick Clean's runs, and what quitting waits for.
///
/// A run reports what it deleted only when it returns, and a scan that finishes while one works may have walked a
/// folder the run deleted since. So that scan is held: saved once the run's deletions are reconciled with it
/// (`DiskScanResult.afterCleaning`), or as it is when the run deleted nothing, was a dry run or failed. A scan that
/// overlapped deletions already reported waits for them the same way. A quit waits for a run on to report, then for
/// the reconciliation and its save, never longer than its timeout.
@MainActor public final class DiskSaveHold {
    /// The shown scan isn't saved until it's reconciled with every deletion it may have missed.
    public private(set) var isHeld = false
    /// A run that was on as the scan finished, or as the app began quitting, hasn't reported.
    private var awaitsRun = false
    /// Deletions are being reconciled with the shown scan, or wait for its tree to do so.
    private var reconciling = false
    private var waiters: [Int: (continuation: CheckedContinuation<Void, Never>, timer: Task<Void, Never>)] = [:]
    private var nextWaiter = 0

    /// The longest a quit waits for a run's report and the reconciliation, so a wedged step never hangs ⌘Q or logout.
    public static let defaultShutdownTimeout: Duration = .seconds(3)

    public init() {}

    /// A scan finished. `overlapping`: deletions reported while it walked are still to be reconciled with it.
    /// `runActive`: a run that may have deleted what it saw hasn't reported yet.
    public func scanFinished(overlapping: Bool, runActive: Bool) {
        isHeld = overlapping || runActive
        if runActive { awaitsRun = true }
    }

    /// A run reported, with any deletions already passed on to be reconciled (`reconciling(_:)`). True when the held
    /// scan is to be saved now: nothing is being reconciled with it, so it's never left held.
    public func runEnded() -> Bool {
        awaitsRun = false
        defer { resumeIfSettled() }
        guard isHeld, !reconciling else { return false }
        isHeld = false
        return true
    }

    /// Whether deletions are being reconciled with the shown scan, after each step that may have changed it.
    public func reconciling(_ reconciling: Bool) {
        self.reconciling = reconciling
        resumeIfSettled()
    }

    /// The shown scan reflects the deletions reported so far. True when it's to be saved now: no run on as it
    /// finished is still to report.
    public func reconciled() -> Bool {
        if isHeld { isHeld = awaitsRun }
        return !isHeld
    }

    /// For the app's quit: returns once a run on (`runActive`) has reported and the deletions are reconciled with the
    /// shown scan (whose save is then queued), or after `timeout`, so a wedged step never hangs ⌘Q or logout.
    public func settled(runActive: Bool, timeout: Duration) async {
        if runActive { awaitsRun = true }
        guard !isSettled else { return }
        let id = nextWaiter
        nextWaiter += 1
        await withCheckedContinuation { continuation in
            let timer = Task {
                guard (try? await Task.sleep(for: timeout, clock: .continuous)) != nil else { return }
                self.waiters.removeValue(forKey: id)?.continuation.resume()
            }
            waiters[id] = (continuation, timer)
        }
    }

    private var isSettled: Bool { !awaitsRun && !reconciling }

    private func resumeIfSettled() {
        guard isSettled, !waiters.isEmpty else { return }
        let ready = waiters.values
        waiters = [:]
        for waiter in ready {
            waiter.timer.cancel()
            waiter.continuation.resume()
        }
    }
}
