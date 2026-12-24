import Foundation

/// What `whole awake` reports (docs/CLI.md): whether Keep awake runs, until when, and what the lid is doing.
public struct AwakeStatus: Codable, Sendable, Equatable {
    /// `on` or `off`. Extensible.
    public var state: String
    public var startedAt: Date?
    /// When it ends; null while off or until stopped.
    public var endsAt: Date?
    /// Whole seconds left; null while off or until stopped.
    public var remainingSeconds: Int?
    /// `15m`, `2h` or `indefinitely`; null while off.
    public var duration: String?
    public var lidClosed: Lid

    public struct Lid: Codable, Sendable, Equatable {
        /// Whether it was asked to keep the Mac awake with the lid closed.
        public var requested: Bool
        /// `off`, `starting`, `holding`, `needs-approval`, `unavailable` or `low-battery`.
        public var state: LidAwakeState

        public init(requested: Bool, state: LidAwakeState) {
            self.requested = requested
            self.state = state
        }
    }

    public init(
        state: String, startedAt: Date?, endsAt: Date?, remainingSeconds: Int?, duration: String?, lidClosed: Lid
    ) {
        self.state = state
        self.startedAt = startedAt
        self.endsAt = endsAt
        self.remainingSeconds = remainingSeconds
        self.duration = duration
        self.lidClosed = lidClosed
    }

    public init(_ snapshot: KeepAwakeCoordinator.Snapshot, now: Date) {
        let session = snapshot.session
        self.init(
            state: session == nil ? "off" : "on", startedAt: session?.startedAt, endsAt: session?.endsAt,
            remainingSeconds: session?.endsAt.map { max(Int($0.timeIntervalSince(now).rounded(.up)), 0) },
            duration: session?.duration.token,
            lidClosed: Lid(requested: session?.lidClosed ?? false, state: snapshot.lid))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(state, forKey: .state)
        try container.encode(startedAt, forKey: .startedAt)
        try container.encode(endsAt, forKey: .endsAt)
        try container.encode(remainingSeconds, forKey: .remainingSeconds)
        try container.encode(duration, forKey: .duration)
        try container.encode(lidClosed, forKey: .lidClosed)
    }
}

/// What `whole awake start` asks for.
public struct AwakeStartRequest: Codable, Sendable, Equatable {
    /// `AwakeDuration.token`: `30m`, `2h`, `indefinitely`.
    public var duration: String
    public var lidClosed: Bool

    public init(duration: String, lidClosed: Bool) {
        self.duration = duration
        self.lidClosed = lidClosed
    }
}

/// Answers `awake.status`, `awake.start` and `awake.stop` over IPC (`whole awake`). Keep awake only keeps the Mac from
/// sleeping: no paths, nothing read or deleted. Starting while it runs replaces its length and lid choice, as in the
/// popover.
public struct AwakeService: IPCHandler {
    public static let statusMethod = "awake.status"
    public static let startMethod = "awake.start"
    public static let stopMethod = "awake.stop"

    private let coordinator: KeepAwakeCoordinator
    private let now: @Sendable () -> Date
    /// How long a start waits for the lid helper's answer before replying `starting`.
    private let lidWait: Duration

    public init(
        coordinator: KeepAwakeCoordinator, now: @escaping @Sendable () -> Date = { Date() },
        lidWait: Duration = .seconds(3)
    ) {
        self.coordinator = coordinator
        self.now = now
        self.lidWait = lidWait
    }

    public func respond(to method: String, params: JSONValue) async -> IPCReply {
        switch method {
        case Self.statusMethod:
            return reply(await coordinator.current)
        case Self.startMethod:
            guard let request = try? WholeJSON.decode(AwakeStartRequest.self, from: params),
                let duration = AwakeDuration(token: request.duration)
            else {
                return .failure(
                    WholeError(
                        .usage, "That isn't a length Keep awake takes.",
                        hint: "Use minutes or hours (30m, 2h, 1h30m) up to a week, or indefinitely."))
            }
            let started = await coordinator.start(duration, lidClosed: request.lidClosed)
            if started.failed {
                return .failure(
                    WholeError(
                        .awakeFailed, "macOS refused to keep the Mac awake.",
                        hint: "Check `pmset -g assertions`, then try again."))
            }
            return reply(await settled(started))
        case Self.stopMethod:
            await coordinator.stop()
            return reply(await coordinator.current)
        default:
            return .unsupported(method)
        }
    }

    /// The snapshot once the lid helper has answered (or `lidWait` has passed), so a reply says whether the lid is held.
    private func settled(_ snapshot: KeepAwakeCoordinator.Snapshot) async -> KeepAwakeCoordinator.Snapshot {
        guard snapshot.lid == .starting else { return snapshot }
        let coordinator = coordinator
        let wait = lidWait
        return await withTaskGroup(of: KeepAwakeCoordinator.Snapshot?.self) { group in
            group.addTask {
                for await next in await coordinator.updates() where next.lid != .starting { return next }
                return nil
            }
            group.addTask {
                try? await Task.sleep(for: wait)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            if let first { return first }
            return await coordinator.current
        }
    }

    private func reply(_ snapshot: KeepAwakeCoordinator.Snapshot) -> IPCReply {
        do {
            return .data(try WholeJSON.value(of: AwakeStatus(snapshot, now: now())))
        } catch {
            return .failure(WholeError(.internal, "Couldn't encode Keep awake's status: \(error)"))
        }
    }
}

extension WholeError.Code {
    /// macOS refused the power assertions that keep the Mac awake.
    public static let awakeFailed: WholeError.Code = "awake-failed"
}
