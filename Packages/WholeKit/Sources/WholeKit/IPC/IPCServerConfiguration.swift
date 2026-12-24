import Dispatch

/// Limits and identity for `IPCServer`. Tests shorten the deadlines.
public struct IPCServerConfiguration: Sendable {
    /// What the server answers `hello` with.
    public var protocolVersion = IPCProtocol.version
    public var appVersion = Whole.version
    public var flavor: Flavor

    /// Absolute deadline for the client's `hello`, from accept.
    public var helloDeadline: Duration = .seconds(5)
    /// Absolute deadline for the request frame, from the end of the handshake.
    public var requestDeadline: Duration = .seconds(5)
    /// Absolute deadline for flushing each response.
    public var writeDeadline: Duration = .seconds(5)
    /// Connections beyond this are accepted and closed at once.
    public var maxConnections = 32
    /// Accepts per listener event, rejected ones included, so a flood can't monopolize the server queue.
    public var acceptsPerEvent = 16
    /// How long `stop()` waits for connections to close before moving on.
    public var stopTimeout: Duration = .seconds(1)

    public init(flavor: Flavor) {
        self.flavor = flavor
    }
}

extension Duration {
    var dispatchInterval: DispatchTimeInterval {
        let (seconds, attoseconds) = components
        return .nanoseconds(Int(seconds) * 1_000_000_000 + Int(attoseconds / 1_000_000_000))
    }
}
