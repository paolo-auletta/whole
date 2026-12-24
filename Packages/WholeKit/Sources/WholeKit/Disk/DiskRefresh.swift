import Foundation

/// When free space has moved enough for the scan to be out of date. It compares with the last completed walk, not with
/// the last sample, ignores short-lived spikes and bounds repeated walks during large downloads or builds: a walk of
/// a startup disk is about 30 s of processor time. The app supplies its existing sampling clock.
public struct DiskRefreshPolicy: Sendable {
    private static let threshold: UInt64 = 1_000_000_000
    private var baseline: UInt64?
    private var changedAt: ContinuousClock.Instant?
    private var scannedAt: ContinuousClock.Instant?

    public init() {}

    public mutating func reset(available: UInt64?, afterScan: Bool, now: ContinuousClock.Instant = .now) {
        baseline = available
        changedAt = nil
        scannedAt = afterScan ? now : nil
    }

    /// `watched`: the Disk page shows, so it's kept fresher.
    public mutating func due(available: UInt64, watched: Bool, now: ContinuousClock.Instant = .now) -> Bool {
        guard let baseline else {
            self.baseline = available
            return false
        }
        guard max(available, baseline) - min(available, baseline) >= Self.threshold else {
            changedAt = nil
            return false
        }
        guard let changedAt else {
            self.changedAt = now
            return false
        }
        if let scannedAt, scannedAt.duration(to: now) < (watched ? .seconds(300) : .seconds(1_800)) { return false }
        return changedAt.duration(to: now) >= .seconds(15)
    }
}

/// A fixed startup-volume refresh, independent of the client's lifetime. No paths or scan data cross IPC.
public struct DiskRescanService: IPCHandler {
    public static let method = "disk.rescan"
    public enum State: String, Sendable { case started, queued, unavailable }
    private let request: @MainActor @Sendable () -> State

    public init(request: @escaping @MainActor @Sendable () -> State) {
        self.request = request
    }

    public func respond(to method: String, params: JSONValue) async -> IPCReply {
        guard method == Self.method else { return .unsupported(method) }
        guard params == .object([:]) else {
            return .failure(WholeError(.usage, "disk.rescan takes no parameters."))
        }
        return .data(.object(["state": .string(await request().rawValue)]))
    }
}
