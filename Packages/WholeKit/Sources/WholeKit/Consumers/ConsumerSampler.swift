import Dispatch
import Foundation

/// Reads process snapshots for the consumers list, on demand: the popover's drawer while it's open, and `whole sys
/// consumers` and the quit plan per request. Never on the sampling clock, and nothing between reads: it keeps no timer
/// and no state, so an app that never asks pays nothing.
///
/// The reads are blocking system calls (the process table, the I/O Registry), so each goes through a `BlockingReader`
/// on one serial utility queue: never the main actor or the cooperative pool, one read at a time (a request during a
/// read waits for the next one, so nothing piles up behind a stall), and a deadline that turns a stalled read into nil.
public final class ConsumerSampler: Sendable {
    /// How long a list's CPU or GPU window is when nothing has been read before (the first rows, an IPC request): as
    /// `whole sys stats`'s CPU window.
    public static let defaultWindow: Duration = .milliseconds(500)
    public static let defaultReadTimeout: Duration = .seconds(2)

    public let table: ProcessTable
    private let processes: BlockingReader<ProcessSnapshot>
    private let gpu: BlockingReader<ProcessSnapshot.GPUClients>
    private let running: BlockingReader<[RunningApp]>
    private let queue: DispatchQueue
    private let readTimeout: Duration
    private let sleep: @Sendable (Duration) async -> Void

    public init(
        table: ProcessTable, readTimeout: Duration = defaultReadTimeout,
        sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        self.table = table
        self.sleep = sleep
        self.readTimeout = readTimeout
        let queue = DispatchQueue(label: "dev.whole.consumers", qos: .utility)
        self.queue = queue
        processes = BlockingReader(on: queue, timeout: readTimeout) { Self.read(table) }
        gpu = BlockingReader(on: queue, timeout: readTimeout) {
            table.gpuClients().map { ProcessSnapshot.GPUClients(takenAt: table.now(), clients: $0) }
        }
        running = BlockingReader(on: queue, timeout: readTimeout) { table.apps() }
    }

    /// The running apps alone, with no process read: what a quit plan resolves its app from before it reads anything
    /// else. Nil when the read stalled or the task was cancelled.
    public func apps() async -> [RunningApp]? {
        await running.value()
    }

    /// Result of looking up one process's identity (`identity(of:)`).
    public enum IdentityLookup: Sendable, Equatable {
        case found(ProcessReading)
        case gone
        case unreadable
    }

    /// Who one process is (`ProcessTable.identity`: uid, path, start, no measurement), for the one app a quit plan
    /// names. On the sampler's queue with the same deadline; each request has its read, which is skipped if the
    /// request has gone (its deadline passed, or it was cancelled) by the time the queue gets to it. Distinguishes a
    /// process the kernel says is gone (`ESRCH`) from a stalled, cancelled or unreadable lookup.
    public func identity(of pid: Int32) async -> IdentityLookup {
        let table = table
        let result = await BlockingReader<IdentityLookup>(on: queue, timeout: readTimeout) {
            if let reading = table.identity(pid) { return .found(reading) }
            return table.exists(pid) == false ? .gone : .unreadable
        }.value()
        return result ?? .unreadable
    }

    /// Every process now, with the GPU's clients when `gpu` is set. Nil when the process table can't be read, the
    /// read stalled, or the task was cancelled.
    public func snapshot(gpu withGPU: Bool) async -> ProcessSnapshot? {
        async let clients = gpuClients(withGPU)
        // Returning nil lets structured concurrency cancel `clients` immediately instead of waiting out the IOKit read.
        guard var snapshot = await processes.value() else { return nil }
        snapshot.gpu = await clients
        return snapshot
    }

    private func gpuClients(_ read: Bool) async -> ProcessSnapshot.GPUClients? {
        read ? await gpu.value() : nil
    }

    /// The top consumers of `resource` now: memory from one snapshot; CPU and GPU from two, `window` apart. Nil when
    /// it can't be measured (the table can't be read, no GPU clients, or the task was cancelled).
    public func consumers(
        _ resource: ConsumerResource, limit: Int = Consumers.rowLimit, window: Duration = defaultWindow
    ) async -> Measured? {
        var previous: ProcessSnapshot?
        if resource.needsWindow {
            previous = await snapshot(gpu: resource == .gpu)
            guard previous != nil else { return nil }
            await sleep(window)
            guard !Task.isCancelled else { return nil }
        }
        guard let current = await snapshot(gpu: resource == .gpu),
            let rows = rank(resource, previous: previous, current: current, limit: limit)
        else { return nil }
        let windowNanoseconds = previous.map { before -> UInt64 in
            resource == .gpu
                ? (current.gpu?.takenAt ?? 0) &- (before.gpu?.takenAt ?? 0) : current.takenAt &- before.takenAt
        }
        return Measured(rows: rows, snapshot: current, windowNanoseconds: windowNanoseconds)
    }

    /// Waits `window` without blocking a thread: between a CPU or GPU window's two snapshots.
    public func waitOutWindow(_ window: Duration = defaultWindow) async {
        await sleep(window)
    }

    /// `Consumers.rank` with this table's user and Whole's own identity.
    public func rank(
        _ resource: ConsumerResource, previous: ProcessSnapshot?, current: ProcessSnapshot,
        limit: Int = Consumers.rowLimit
    ) -> [Consumer]? {
        Consumers.rank(
            resource, previous: previous, current: current, uid: table.uid, ownPID: table.ownPID,
            ownBundleID: table.ownBundleID, limit: limit)
    }

    /// A list and what it was measured from.
    public struct Measured: Sendable {
        public var rows: [Consumer]
        /// The last snapshot read.
        public var snapshot: ProcessSnapshot
        /// The CPU or GPU window; nil for memory.
        public var windowNanoseconds: UInt64?

        public init(rows: [Consumer], snapshot: ProcessSnapshot, windowNanoseconds: UInt64?) {
            self.rows = rows
            self.snapshot = snapshot
            self.windowNanoseconds = windowNanoseconds
        }
    }

    /// One snapshot of the process table and the running apps: on the reader's queue.
    static func read(_ table: ProcessTable) -> ProcessSnapshot? {
        guard let pids = table.pids() else { return nil }
        var processes: [Int32: ProcessReading] = [:]
        processes.reserveCapacity(pids.count)
        for pid in pids {
            if let process = table.process(pid) { processes[pid] = process }
        }
        let takenAt = table.now()
        return ProcessSnapshot(takenAt: takenAt, processes: processes, apps: table.apps())
    }
}
