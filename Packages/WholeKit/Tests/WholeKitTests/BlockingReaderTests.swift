import Dispatch
import Foundation
import Synchronization
import Testing

@testable import WholeKit

@Suite struct BlockingReaderTests {
    /// A read that blocks until released, counting how many times it started.
    final class Gate: Sendable {
        let started = Mutex(0)
        let released = Mutex(false)

        func read() -> Int {
            let number = started.withLock { started in
                started += 1
                return started
            }
            stall(until: released)
            return number
        }

        /// False if `count` reads haven't started within 5 s.
        func waitUntilStarted(_ count: Int) async -> Bool {
            await eventually { self.started.withLock { $0 } >= count }
        }
    }

    /// Repeated requests during one stalled read time out without starting more reads behind it, and the reader
    /// recovers once the read returns.
    @Test func aStallHoldsBackOneReadAndRecovers() async {
        let gate = Gate()
        let reader = BlockingReader(on: DispatchQueue(label: "test.stall"), timeout: .milliseconds(150)) {
            gate.read()
        }
        defer { gate.released.withLock { $0 = true } }
        for _ in 0..<5 { #expect(await reader.value() == nil) }
        #expect(gate.started.withLock { $0 } == 1)

        gate.released.withLock { $0 = true }
        #expect(await reader.value() == 2)  // A fresh read, started once the stalled one returned.
        #expect(gate.started.withLock { $0 } == 2)
    }

    /// A request that comes while a read is running gets the next read, not the running one's result.
    @Test func aRequestDuringAReadWaitsForAFreshOne() async {
        let gate = Gate()
        let reader = BlockingReader(on: DispatchQueue(label: "test.fresh"), timeout: .seconds(10)) { gate.read() }
        defer { gate.released.withLock { $0 = true } }
        async let first = reader.value()
        #expect(await gate.waitUntilStarted(1))
        async let second = reader.value()
        // Release the first read only once the second request is waiting on it.
        #expect(await eventually { reader.waiterCount == 2 })
        gate.released.withLock { $0 = true }
        #expect(await first == 1)
        #expect(await second == 2)
    }

    /// A cancelled request returns at once, and a read nobody waits for anymore never starts.
    @Test func aCancelledRequestReturnsAndItsReadIsSkipped() async {
        let queue = DispatchQueue(label: "test.cancel")
        let busy = Mutex(true)
        defer { busy.withLock { $0 = false } }
        queue.async { stall(until: busy, released: false) }  // Keeps the read queued.
        let reads = Mutex(0)
        let reader = BlockingReader(on: queue, timeout: .seconds(10)) { reads.withLock { $0 += 1 } }
        let request = Task { await reader.value() }
        #expect(await eventually { reader.waiterCount == 1 })  // Queued behind the busy queue, not cancelled early.
        request.cancel()
        let started = ContinuousClock.now
        #expect(await request.value == nil)
        #expect(ContinuousClock.now - started < .seconds(1))
        busy.withLock { $0 = false }
        await withCheckedContinuation { done in queue.async { done.resume() } }
        #expect(reads.withLock { $0 } == 0)
    }

    /// A stoppable read whose first run works until it's stopped (or 5 s, so a read never stopped fails the test).
    private func stoppableReader(timeout: Duration, label: String) -> BlockingReader<Int> {
        let reads = Mutex(0)
        let reader = BlockingReader(on: DispatchQueue(label: label), timeout: timeout) { stop in
            let number = reads.withLock { reads in
                reads += 1
                return reads
            }
            guard number == 1 else { return number }
            let deadline = ContinuousClock.now + .seconds(5)
            while !stop.isSet, ContinuousClock.now < deadline { usleep(1000) }
            return number
        }
        return reader
    }

    /// Once its only request timed out, the read is stopped, so a later request is served by a fresh read instead of
    /// timing out behind it.
    @Test func aReadIsStoppedWhenItsRequestTimesOut() async {
        let reader = stoppableReader(timeout: .milliseconds(300), label: "test.stop-timeout")
        #expect(await reader.value() == nil)
        #expect(await reader.value() == 2)
    }

    /// Once its only request went away (the client disconnected), the read is stopped, and a later request is served.
    @Test func aReadIsStoppedWhenItsRequestGoesAway() async {
        let reader = stoppableReader(timeout: .milliseconds(800), label: "test.stop-cancel")
        let request = Task { await reader.value() }
        #expect(await eventually { reader.waiterCount == 1 })
        request.cancel()
        #expect(await request.value == nil)
        let started = ContinuousClock.now
        #expect(await reader.value() == 2)
        #expect(ContinuousClock.now - started < .milliseconds(800))
    }

    /// A read still has a waiter: it isn't stopped while one request remains, even after another went away.
    @Test func aReadWithAWaiterLeftIsNotStopped() async {
        // Hold read #1 so both `leaving` and `staying` deterministically queue onto read #2 with the same `needs`.
        let reads = Mutex(0)
        let stoppedOnSecond = Mutex<Bool?>(nil)
        let releaseFirst = Mutex(false)
        let releaseSecond = Mutex(false)
        let reader = BlockingReader(on: DispatchQueue(label: "test.stop-kept"), timeout: .seconds(10)) { stop in
            let n = reads.withLock {
                $0 += 1
                return $0
            }
            if n == 1 {
                stall(until: releaseFirst)
                return 1
            }
            stall(until: releaseSecond)
            stoppedOnSecond.withLock { $0 = stop.isSet }
            return 2
        }
        defer {
            releaseFirst.withLock { $0 = true }
            releaseSecond.withLock { $0 = true }
        }
        let blocker = Task { await reader.value() }
        #expect(await eventually { reads.withLock { $0 } == 1 })
        let leaving = Task { await reader.value() }
        let staying = Task { await reader.value() }
        #expect(await eventually { reader.waiterCount == 3 })
        releaseFirst.withLock { $0 = true }
        #expect(await blocker.value == 1)
        #expect(await eventually { reads.withLock { $0 } == 2 })
        leaving.cancel()
        _ = await leaving.value
        releaseSecond.withLock { $0 = true }
        #expect(await staying.value == 2)
        #expect(reads.withLock { $0 } == 2)
        #expect(stoppedOnSecond.withLock { $0 } == false)
    }

    @Test func aRequestCancelledBeforeItWaitsReturnsNil() async {
        let reader = BlockingReader(on: DispatchQueue(label: "test.early"), timeout: .seconds(10)) { 1 }
        let request = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await reader.value()
        }
        #expect(await request.value == nil)
    }
}

/// Polls `condition` until it holds or `timeout` passes, so a test fails instead of hanging.
func eventually(timeout: Duration = .seconds(5), _ condition: @Sendable () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        guard ContinuousClock.now < deadline else { return false }
        try? await Task.sleep(for: .milliseconds(2))
    }
    return true
}

/// Blocks until `flag` equals `released`, or until `fallback` passes: a fake sensor that stalls this way can't hang a
/// test if the code under test fails to time it out. Tests check that their request returned well before `fallback`.
func stall(until flag: borrowing Mutex<Bool>, released: Bool = true, fallback: Duration = .seconds(5)) {
    let deadline = ContinuousClock.now + fallback
    while flag.withLock({ $0 }) != released, ContinuousClock.now < deadline { usleep(1000) }
}
