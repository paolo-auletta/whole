import Darwin
import Foundation

/// Why a connect-and-hello attempt failed. The CLI's startup loop decides from this whether to launch the app, retry
/// or stop.
public enum IPCConnectFailure: Error, Equatable, Sendable {
    /// No socket, or nobody listening (`ENOENT`, `ECONNREFUSED`): the app may need launching.
    case notRunning
    /// Backlog full, reset, or EOF before `helloAck` (connection cap, app quitting): retry without launching.
    case transient(String)
    case timedOut
    /// `EPERM`/`EACCES`, typically an agent sandbox. Never launch.
    case permissionDenied(String)
    /// The app answered, but its protocol or flavor differs. Keep the full handshake for diagnostics. Never launch.
    case incompatibleHandshake(Frame.HelloAck)
    /// Unsafe directory, not a socket, path too long, malformed reply. Never launch.
    case invalid(String)
}

/// Why a request failed after a successful handshake.
public enum IPCRequestFailure: Error, Equatable, Sendable {
    case timedOut
    /// Malformed frame, early EOF, wrong request id.
    case protocolError(String)
    /// The app answered with an `error` frame.
    case app(WholeError)
}

/// Opens connections to the app. A protocol so the CLI can be tested without sockets.
public protocol IPCConnecting: Sendable {
    /// Connects and completes the `hello` handshake before `deadline`.
    func connect(until deadline: ContinuousClock.Instant) async -> Result<any IPCSession, IPCConnectFailure>
}

/// A handshaken connection that carries exactly one request.
public protocol IPCSession: Sendable {
    var helloAck: Frame.HelloAck { get }
    /// Sends the request and waits for its reply until `deadline`. `onProgress` gets each `progress` frame's `data`
    /// for this request, on the thread reading the socket.
    func request(
        _ method: String, params: JSONValue, until deadline: ContinuousClock.Instant,
        onProgress: (@Sendable (JSONValue) -> Void)?
    ) async -> Result<JSONValue, IPCRequestFailure>
}

extension IPCSession {
    public func request(_ method: String, params: JSONValue, until deadline: ContinuousClock.Instant) async -> Result<
        JSONValue, IPCRequestFailure
    > {
        await request(method, params: params, until: deadline, onProgress: nil)
    }
}

/// The CLI's client over the real socket.
public struct IPCClient: IPCConnecting {
    public var paths: IPCPaths
    public var flavor: Flavor
    public var fileSystem: IPCFileSystem
    public var protocolVersion: Int

    public init(
        paths: IPCPaths, flavor: Flavor, fileSystem: IPCFileSystem = .live, protocolVersion: Int = IPCProtocol.version
    ) {
        self.paths = paths
        self.flavor = flavor
        self.fileSystem = fileSystem
        self.protocolVersion = protocolVersion
    }

    public func connect(until deadline: ContinuousClock.Instant) async -> Result<any IPCSession, IPCConnectFailure> {
        await onDedicatedThread { [self] in
            Result { () throws(IPCConnectFailure) -> any IPCSession in try connectBlocking(until: deadline) }
        }
    }

    private func connectBlocking(until deadline: ContinuousClock.Instant) throws(IPCConnectFailure) -> ClientSession {
        // Checked before "missing": the app could never bind an overlong path, so launching it would only wait out the
        // whole startup deadline.
        guard let address = POSIXSocket.address(for: paths.socket) else {
            throw .invalid("The socket path is longer than \(POSIXSocket.maxPathBytes - 1) bytes: \(paths.socket)")
        }
        switch paths.checkForClient(fileSystem) {
        case .ready: break
        case .missing: throw .notRunning
        case .permissionDenied(let reason): throw .permissionDenied(reason)
        case .unsafe(let reason): throw .invalid(reason)
        }
        let fd: Int32
        do { fd = try POSIXSocket.makeSocket() } catch { throw .invalid(error.description) }
        let session = ClientSession(fd: fd)  // Owns the fd from here; closes it on every exit path.
        let socket = BlockingSocket(fd: fd)

        if POSIXSocket.withSockaddr(address, { Darwin.connect(fd, $0, $1) }) != 0 {
            var code = errno
            if code == EINPROGRESS {
                do { try socket.wait(for: Int16(POLLOUT), until: deadline) } catch { throw Self.classify(error) }
                var length = socklen_t(MemoryLayout<Int32>.size)
                getsockopt(fd, SOL_SOCKET, SO_ERROR, &code, &length)
            }
            if code != 0 { throw Self.classify(SystemCallError("connect", errno: code)) }
        }

        do {
            try socket.writeAll(try FrameCodec.encode(.hello(.init(protocolVersion: protocolVersion))), until: deadline)
        } catch let failure as BlockingSocket.Failure {
            throw Self.classify(failure)
        } catch {
            throw .invalid("\(error)")
        }

        let frame: Frame
        do {
            frame = try socket.readFrame(into: &session.reader, until: deadline)
        } catch {
            switch error {
            case .io(let failure): throw Self.classify(failure)
            case .codec(let failure): throw .invalid("Malformed reply from the app: \(failure)")
            }
        }
        guard case .helloAck(let ack) = frame else { throw .invalid("The app didn't answer the handshake") }
        guard ack.protocolVersion == protocolVersion, ack.flavor == flavor.rawValue else {
            throw .incompatibleHandshake(ack)
        }
        session.helloAck = ack
        return session
    }

    private static func classify(_ failure: BlockingSocket.Failure) -> IPCConnectFailure {
        switch failure {
        case .timedOut: .timedOut
        case .closed: .transient("The app closed the connection before the handshake")
        case .system(let error): classify(error)
        }
    }

    private static func classify(_ error: SystemCallError) -> IPCConnectFailure {
        switch error.errno {
        case ENOENT, ECONNREFUSED: .notRunning
        case EPERM, EACCES: .permissionDenied(error.description)
        // ENOTCONN: the server accepted and closed at once (connection cap) before our first write.
        case EAGAIN, ECONNRESET, EPIPE, EINTR, ENOTCONN, ECONNABORTED: .transient(error.description)
        default: .invalid(error.description)
        }
    }
}

/// The client end of one connection. Used by one task at a time.
final class ClientSession: IPCSession, @unchecked Sendable {
    let fd: Int32
    var reader = FrameReader()
    var helloAck = Frame.HelloAck(protocolVersion: 0, appVersion: "", flavor: "")

    init(fd: Int32) { self.fd = fd }

    deinit { close(fd) }

    func request(
        _ method: String, params: JSONValue, until deadline: ContinuousClock.Instant,
        onProgress: (@Sendable (JSONValue) -> Void)?
    ) async -> Result<JSONValue, IPCRequestFailure> {
        await onDedicatedThread { [self] in
            Result { () throws(IPCRequestFailure) -> JSONValue in
                try requestBlocking(method, params: params, until: deadline, onProgress: onProgress)
            }
        }
    }

    private func requestBlocking(
        _ method: String, params: JSONValue, until deadline: ContinuousClock.Instant,
        onProgress: (@Sendable (JSONValue) -> Void)?
    ) throws(IPCRequestFailure) -> JSONValue {
        let id = UUID().uuidString.lowercased()
        let socket = BlockingSocket(fd: fd)
        do {
            try socket.writeAll(
                try FrameCodec.encode(.request(.init(id: id, method: method, params: params))), until: deadline)
        } catch BlockingSocket.Failure.timedOut {
            throw .timedOut
        } catch {
            throw .protocolError("Couldn't send the request: \(error)")
        }
        while true {
            let frame: Frame
            do {
                frame = try socket.readFrame(into: &reader, until: deadline)
            } catch {
                switch error {
                case .io(.timedOut): throw .timedOut
                case .io(.closed): throw .protocolError("The app closed the connection without answering")
                case .io(let failure): throw .protocolError("\(failure)")
                case .codec(let failure): throw .protocolError("Malformed reply from the app: \(failure)")
                }
            }
            switch frame {
            case .progress(let progress) where progress.id == id:
                if let data = progress.data { onProgress?(data) }
                continue
            case .result(let result) where result.id == id: return result.data
            case .error(let error) where error.id == id || error.id == nil: throw .app(error.error)
            default: throw .protocolError("Unexpected reply from the app")
            }
        }
    }
}
