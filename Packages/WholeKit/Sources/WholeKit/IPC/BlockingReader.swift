import Dispatch
import Synchronization

/// Runs one blocking read for IPC requests: on `queue`, off the main actor and off the Swift cooperative pool (which
/// blocking calls would starve), with a deadline per request. One reader per resource.
///
/// **One read at a time.** A request that comes while a read is running waits for the next read instead of taking the
/// running one's result, so every value was read after it was asked for (never stale). That next read starts when the
/// running one returns, so a stalled system call holds back at most one read: nothing piles up on `queue` behind it,
/// however many requests come and go.
///
/// **Deadlines.** `value()` returns nil once `timeout` has passed, so one stalled call never holds up the rest of a
/// reply. The deadline is checked again when a read starts and when it delivers, so a late timer can't let an overdue
/// value through. A cancelled request (its client went away) returns nil at once, and a read nobody waits for anymore
/// is skipped.
///
/// **Stopping.** A read made with `init(on:timeout:stoppable:)` gets a `ReadStop` it should check between steps (a
/// probe between packets): it's set once no request is waiting for that read anymore (each timed out, or went away), so
/// the read can give up its work instead of running on with nobody to serve, and the next request gets a fresh read
/// sooner.
final class BlockingReader<Value: Sendable>: Sendable {
    private struct Waiter {
        var continuation: CheckedContinuation<Value?, Never>
        var deadline: ContinuousClock.Instant
        /// The number of the first read that starts after this request came.
        var needs: Int
    }

    private struct State {
        var running = false
        /// Reads started so far.
        var reads = 0
        var waiters: [Int: Waiter] = [:]
        var nextID = 0
        /// Requests that have an id but aren't waiting yet, and those of them cancelled in that moment.
        var unregistered: Set<Int> = []
        var cancelled: Set<Int> = []
        /// The running read's number and its stop.
        var current: (number: Int, stop: ReadStop)?

        mutating func removeExpired(at now: ContinuousClock.Instant) -> [CheckedContinuation<Value?, Never>] {
            let expired = waiters.filter { $0.value.deadline <= now }
            for id in expired.keys { waiters[id] = nil }
            stopAbandonedRead()
            return expired.values.map(\.continuation)
        }

        mutating func remove(_ id: Int) -> Waiter? {
            let waiter = waiters.removeValue(forKey: id)
            if waiter != nil { stopAbandonedRead() }
            return waiter
        }

        /// Stops the running read once no request is waiting for it (only, perhaps, for the one after it).
        func stopAbandonedRead() {
            guard let current, !waiters.values.contains(where: { $0.needs <= current.number }) else { return }
            current.stop.set()
        }
    }

    private let queue: DispatchQueue
    private let timeout: Duration
    private let read: @Sendable (ReadStop) -> Value?
    private let state = Mutex(State())

    init(on queue: DispatchQueue, timeout: Duration, _ read: @escaping @Sendable () -> Value?) {
        self.queue = queue
        self.timeout = timeout
        self.read = { _ in read() }
    }

    /// A read that checks `stop` and gives up once nobody waits for it.
    init(on queue: DispatchQueue, timeout: Duration, stoppable read: @escaping @Sendable (ReadStop) -> Value?) {
        self.queue = queue
        self.timeout = timeout
        self.read = read
    }

    /// A value read after this call, or nil if the read failed, took longer than `timeout`, or the task was cancelled.
    func value() async -> Value? {
        let id = state.withLock { state in
            defer { state.nextID += 1 }
            state.unregistered.insert(state.nextID)
            return state.nextID
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let deadline = ContinuousClock.now + timeout
                let start: Bool? = state.withLock { state in
                    state.unregistered.remove(id)
                    if state.cancelled.remove(id) != nil { return nil }
                    state.waiters[id] = Waiter(continuation: continuation, deadline: deadline, needs: state.reads + 1)
                    guard !state.running else { return false }
                    state.running = true
                    return true
                }
                guard let start else { return continuation.resume(returning: nil) }
                if start { queue.async { self.run() } }
                // The timer sleeps until the waiter's own deadline on the same clock, which keeps counting while
                // the Mac sleeps (a `DispatchTime` timer counts uptime, so it would wait out the rest after wake).
                Task.detached { [self] in
                    try? await Task.sleep(until: deadline, clock: .continuous)
                    drop(id)
                }
            }
        } onCancel: {
            let waiting = state.withLock { state in
                let waiter = state.remove(id)
                if state.unregistered.contains(id) { state.cancelled.insert(id) }
                return waiter
            }
            waiting?.continuation.resume(returning: nil)
        }
    }

    /// Requests waiting for a read. For tests.
    var waiterCount: Int { state.withLock { $0.waiters.count } }

    /// Runs on `queue`, one at a time, until no request is waiting.
    private func run() {
        while true {
            let stop = ReadStop()
            let (expired, number) = state.withLock { state in
                let expired = state.removeExpired(at: .now)
                guard !state.waiters.isEmpty else {
                    state.running = false
                    return (expired, nil as Int?)
                }
                state.reads += 1
                state.current = (state.reads, stop)
                return (expired, state.reads)
            }
            for continuation in expired { continuation.resume(returning: nil) }
            guard let number else { return }

            let value = read(stop)

            let (served, late) = state.withLock { state in
                state.current = nil
                // The clock is read under the lock, so a waiter can't be served after its deadline.
                let late = state.removeExpired(at: .now)
                let served = state.waiters.filter { $0.value.needs <= number }
                for id in served.keys { state.waiters[id] = nil }
                return (served.values.map(\.continuation), late)
            }
            for continuation in late { continuation.resume(returning: nil) }
            for continuation in served { continuation.resume(returning: value) }
        }
    }

    /// The request's deadline passed.
    private func drop(_ id: Int) {
        state.withLock { $0.remove(id) }?.continuation.resume(returning: nil)
    }
}

/// Set once nobody waits for a `BlockingReader`'s running read anymore: the read should stop its work and return.
final class ReadStop: Sendable {
    private let flag = Atomic(false)

    init() {}

    var isSet: Bool { flag.load(ordering: .acquiring) }

    func set() { flag.store(true, ordering: .releasing) }
}
