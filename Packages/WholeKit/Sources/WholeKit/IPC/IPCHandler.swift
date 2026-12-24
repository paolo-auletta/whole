import Synchronization

/// One request may publish a resource before the socket has accepted its reply.
final class IPCDelivery: Sendable {
    private enum State {
        case pending((@Sendable () -> Void)?)
        case failed
        case sent
    }
    private let state = Mutex<State>(.pending(nil))

    func onFailure(_ action: @escaping @Sendable () -> Void) {
        let failed = state.withLock { state in
            switch state {
            case .pending: state = .pending(action); return false
            case .failed: return true
            case .sent: return false
            }
        }
        if failed { action() }
    }

    func finish(sent: Bool) {
        let action = state.withLock { state -> (@Sendable () -> Void)? in
            guard case .pending(let action) = state else { return nil }
            state = sent ? .sent : .failed
            return sent ? nil : action
        }
        action?()
    }
}

/// Answers requests that arrive over IPC. Lives in WholeKit, never as a closure in the MainActor app target.
public protocol IPCHandler: Sendable {
    /// Called once per connection. The task is cancelled if the client goes away.
    func respond(to method: String, params: JSONValue) async -> IPCReply

    /// The same, for a request that may take long: `progress` sends `progress` frames to the client while it runs. The
    /// default ignores `progress` and calls `respond(to:params:)`.
    func respond(to method: String, params: JSONValue, progress: IPCProgress) async -> IPCReply
}

extension IPCHandler {
    public func respond(to method: String, params: JSONValue, progress: IPCProgress) async -> IPCReply {
        await respond(to: method, params: params)
    }
}

/// Sends `progress` frames for one request (docs/CLI.md, "Wire protocol"). Coalesced: while the client hasn't read
/// the last frame, a newer one replaces the one waiting, so a slow client gets fewer frames, never stale ones, and the
/// app never buffers more than one. A frame sent after the reply is dropped.
public struct IPCProgress: Sendable {
    var delivery: IPCDelivery?
    private let send: @Sendable (JSONValue) -> Void

    public init(_ send: @escaping @Sendable (JSONValue) -> Void) { self.send = send }

    /// Sends `data` as the frame's `data`. Never blocks.
    public func report(_ data: JSONValue) { send(data) }

    /// Drops everything: for requests answered without a connection, such as tests.
    public static let ignored = IPCProgress { _ in }
}

public enum IPCReply: Sendable, Equatable {
    case data(JSONValue)
    case failure(WholeError)

    public static func unsupported(_ method: String) -> IPCReply {
        .failure(
            WholeError(.unsupportedMethod, "The app doesn't know the request \"\(method)\".", hint: "Update Whole."))
    }
}
