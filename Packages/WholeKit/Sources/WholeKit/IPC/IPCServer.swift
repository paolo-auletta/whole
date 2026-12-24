import Darwin
import Dispatch
import Foundation
import Synchronization
import os

/// The socket server: accepts connections on a bound, listening fd and runs each through hello → request → reply.
///
/// All mutable state lives on one serial queue. One request per connection: the server closes after flushing the
/// reply. Deadlines are absolute and exist only while a connection is open, so an idle server costs nothing.
final class IPCServer: @unchecked Sendable {
    private let listenFD: Int32
    private let handler: any IPCHandler
    private let configuration: IPCServerConfiguration
    private let queue = DispatchQueue(label: "dev.whole.ipc.server")
    /// Entered once per open fd (listener and connections), left when it is closed.
    private let openFDs = DispatchGroup()

    private var acceptSource: (any DispatchSourceRead)?
    private var connections: [Int: Connection] = [:]
    private var nextConnectionID = 0
    private var stopped = false

    init(listenFD: Int32, handler: any IPCHandler, configuration: IPCServerConfiguration) {
        self.listenFD = listenFD
        self.handler = handler
        self.configuration = configuration
    }

    func start() {
        queue.sync {
            let source = DispatchSource.makeReadSource(fileDescriptor: listenFD, queue: queue)
            openFDs.enter()
            source.setEventHandler { [weak self] in self?.acceptPending() }
            source.setCancelHandler { [listenFD, openFDs] in
                close(listenFD)
                openFDs.leave()
            }
            acceptSource = source
            source.resume()
        }
    }

    /// Stops accepting, tears down every connection and waits (bounded) for their fds to close. Not reentrant from
    /// the server queue.
    func stop() {
        queue.sync {
            guard !stopped else { return }
            stopped = true
            acceptSource?.cancel()
            acceptSource = nil
            for connection in connections.values { teardown(connection) }
        }
        if openFDs.wait(timeout: .now() + configuration.stopTimeout.dispatchInterval) == .timedOut {
            ipcLog.error("IPC server stop timed out waiting for connections to close")
        }
    }

    // MARK: Accept

    private func acceptPending() {
        for _ in 0..<configuration.acceptsPerEvent {
            let fd = accept(listenFD, nil, nil)
            if fd < 0 {
                switch errno {
                case EINTR, ECONNABORTED: continue
                case EAGAIN: return
                default:
                    let error = SystemCallError("accept")  // Before the log call can touch errno.
                    ipcLog.error("accept failed: \(error.description, privacy: .public)")
                    return
                }
            }
            // At the cap, accept and close at once: leaving it queued would keep the level-triggered source firing.
            guard !stopped, connections.count < configuration.maxConnections else {
                close(fd)
                continue
            }
            do {
                try POSIXSocket.configure(fd)
            } catch {
                close(fd)
                continue
            }
            open(fd)
        }
    }

    private func open(_ fd: Int32) {
        let id = nextConnectionID
        nextConnectionID += 1
        let connection = Connection(id: id, fd: fd, queue: queue)
        connections[id] = connection
        openFDs.enter()

        connection.readSource.setEventHandler { [weak self] in self?.readable(id) }
        connection.writeSource.setEventHandler { [weak self] in self?.writable(id) }
        connection.timer.setEventHandler { [weak self] in self?.deadlinePassed(id) }
        // The fd closes only after both I/O sources have run their cancel handlers.
        let closeWhenBothCancelled: @Sendable () -> Void = { [openFDs] in
            connection.pendingCancels -= 1
            if connection.pendingCancels == 0 {
                close(fd)
                openFDs.leave()
            }
        }
        connection.readSource.setCancelHandler(handler: closeWhenBothCancelled)
        connection.writeSource.setCancelHandler(handler: closeWhenBothCancelled)

        arm(connection, configuration.helloDeadline)
        connection.timer.resume()
        connection.readSource.resume()
    }

    // MARK: Reading

    private func readable(_ id: Int) {
        guard let connection = connections[id] else { return }
        var buffer = [UInt8](repeating: 0, count: 64 << 10)
        let count = buffer.withUnsafeMutableBytes { read(connection.fd, $0.baseAddress, $0.count) }
        if count == 0 { return teardown(connection) }  // EOF, also cancels a running handler.
        if count < 0 {
            if errno == EINTR || errno == EAGAIN { return }
            return teardown(connection)
        }
        // Once a reply is queued the connection is done reading; drain and drop so the source doesn't spin.
        guard connection.state != .draining else { return }
        connection.reader.append(buffer[0..<count])
        processFrames(connection)
    }

    private func processFrames(_ connection: Connection) {
        while connection.state == .awaitingHello || connection.state == .awaitingRequest
            || connection.state == .handling
        {
            let frame: Frame?
            do {
                frame = try connection.reader.nextFrame()
            } catch {
                return fail(connection, "Bad frame: \(error)")
            }
            guard let frame else { return }
            switch (connection.state, frame) {
            case (.awaitingHello, .hello(let hello)):
                let ack = Frame.HelloAck(
                    protocolVersion: configuration.protocolVersion, appVersion: configuration.appVersion,
                    flavor: configuration.flavor.rawValue)
                // Always answer `hello` with `helloAck`, even on a mismatch, so the client can say which side is old.
                if hello.protocolVersion == configuration.protocolVersion {
                    connection.state = .awaitingRequest
                    send(.helloAck(ack), on: connection, closeAfter: false)
                    arm(connection, configuration.requestDeadline)
                } else {
                    send(.helloAck(ack), on: connection, closeAfter: true)
                }
            case (.awaitingRequest, .request(let request)):
                // Capped so an error frame echoing the id always fits in a frame.
                guard request.id.utf8.count <= IPCProtocol.maxRequestIDBytes else {
                    return fail(connection, "The request id is longer than \(IPCProtocol.maxRequestIDBytes) bytes")
                }
                connection.state = .handling
                disarm(connection)  // The client owns the request timeout.
                let id = connection.id
                // The newest report waits here; at most one hop to the server queue is scheduled to send it, so a burst
                // of reports while the queue is busy costs one payload, not one closure each.
                let latest = Mutex<(data: JSONValue?, scheduled: Bool)>((nil, false))
                var progress = IPCProgress { [weak self] data in
                    let schedule = latest.withLock { slot in
                        slot.data = data
                        defer { slot.scheduled = true }
                        return !slot.scheduled
                    }
                    guard schedule, let self else { return }
                    self.queue.async {
                        let data = latest.withLock { slot in
                            slot.scheduled = false
                            defer { slot.data = nil }
                            return slot.data
                        }
                        if let data { self.sendProgress(id, request: request.id, data: data) }
                    }
                }
                progress.delivery = connection.delivery
                connection.task = Task { [weak self, handler, progress] in
                    let reply = await handler.respond(to: request.method, params: request.params, progress: progress)
                    guard let self else { return }
                    self.queue.async { self.finish(id, request: request.id, reply: reply) }
                }
            case (.handling, _):
                // One request per connection: anything else ends it.
                return teardown(connection)
            default:
                return fail(connection, "Unexpected frame")
            }
        }
    }

    private func finish(_ id: Int, request: String, reply: IPCReply) {
        // Dropped if the connection went away while the handler ran.
        guard let connection = connections[id], connection.state == .handling else { return }
        if case .failure = reply { connection.delivery.finish(sent: false) }
        connection.task = nil
        connection.pendingProgress = nil  // The reply supersedes it.
        let frame: Frame =
            switch reply {
            case .data(let data): .result(.init(id: request, data: data))
            case .failure(let error): .error(.init(id: request, error: error))
            }
        send(frame, on: connection, closeAfter: true)
    }

    /// Queues a `progress` frame while the request runs. Coalesced: while earlier output is still unwritten, the newest
    /// frame waits in `pendingProgress`, replacing any frame already waiting, so a client that reads slowly or not at
    /// all costs one frame of memory.
    private func sendProgress(_ id: Int, request: String, data: JSONValue) {
        guard let connection = connections[id], connection.state == .handling,
            let bytes = try? FrameCodec.encode(.progress(.init(id: request, data: data)))
        else { return }
        guard connection.output.isEmpty else {
            connection.pendingProgress = bytes
            return
        }
        enqueue(bytes, on: connection)
    }

    /// Replies with an `ipc-error` frame and closes once it's flushed.
    private func fail(_ connection: Connection, _ message: String) {
        connection.delivery.finish(sent: false)
        send(.error(.init(id: nil, error: WholeError(.ipcError, message))), on: connection, closeAfter: true)
    }

    // MARK: Writing

    private func send(_ frame: Frame, on connection: Connection, closeAfter: Bool) {
        let bytes: [UInt8]
        do {
            bytes = try FrameCodec.encode(frame)
        } catch {
            connection.delivery.finish(sent: false)
            // An oversized or unencodable reply becomes an `internal` error for the same request, not a dropped
            // connection.
            let fallback = Frame.error(
                .init(id: frame.requestID, error: WholeError(.internal, "The reply couldn't be sent: \(error)")))
            guard let encoded = try? FrameCodec.encode(fallback) else { return teardown(connection) }
            bytes = encoded
        }
        if closeAfter {
            // The last frame: nothing may follow it, and the handler's work is no longer wanted.
            connection.state = .draining
            connection.pendingProgress = nil
            connection.task?.cancel()
            connection.task = nil
            arm(connection, configuration.writeDeadline)
        }
        enqueue(bytes, on: connection)
    }

    private func enqueue(_ bytes: [UInt8], on connection: Connection) {
        connection.output.append(contentsOf: bytes)
        if connection.writeSuspended {
            connection.writeSuspended = false
            connection.writeSource.resume()
        }
    }

    private func writable(_ id: Int) {
        guard let connection = connections[id] else { return }
        while true {
            while connection.outputOffset < connection.output.count {
                let written = connection.output.withUnsafeBytes {
                    write(connection.fd, $0.baseAddress! + connection.outputOffset, $0.count - connection.outputOffset)
                }
                if written < 0 {
                    if errno == EINTR { continue }
                    if errno == EAGAIN { return }
                    return teardown(connection)
                }
                connection.outputOffset += written
            }
            connection.output.removeAll(keepingCapacity: true)
            connection.outputOffset = 0
            // The newest progress frame that waited for this write goes next, while the request still runs.
            guard connection.state == .handling, let pending = connection.pendingProgress else { break }
            connection.pendingProgress = nil
            connection.output = pending
        }
        connection.writeSuspended = true
        connection.writeSource.suspend()
        if connection.state == .draining {
            connection.delivery.finish(sent: true)
            teardown(connection)
        }
    }

    // MARK: Deadlines and teardown

    private func arm(_ connection: Connection, _ duration: Duration) {
        connection.deadline = ContinuousClock.now + duration
        connection.timer.schedule(deadline: .now() + duration.dispatchInterval)
    }

    private func disarm(_ connection: Connection) {
        connection.deadline = nil
        connection.timer.schedule(deadline: .distantFuture)
    }

    /// The timer fired. Its event may be stale (latched just before the connection moved to the next phase and
    /// re-armed), so the recorded deadline decides, not the event.
    private func deadlinePassed(_ id: Int) {
        guard let connection = connections[id], connection.state != .handling, let deadline = connection.deadline
        else { return }
        let remaining = ContinuousClock.now.duration(to: deadline)
        if remaining > .zero {
            connection.timer.schedule(deadline: .now() + remaining.dispatchInterval + .milliseconds(1))
            return
        }
        teardown(connection)
    }

    private func teardown(_ connection: Connection) {
        guard connections.removeValue(forKey: connection.id) != nil else { return }
        connection.delivery.finish(sent: false)
        connection.state = .closed
        connection.task?.cancel()
        connection.task = nil
        connection.timer.cancel()
        // A suspended source never runs its cancel handler, and the fd closes only after both have run.
        if connection.writeSuspended {
            connection.writeSuspended = false
            connection.writeSource.resume()
        }
        connection.readSource.cancel()
        connection.writeSource.cancel()
    }
}

/// One accepted connection. Touched only on the server queue.
private final class Connection: @unchecked Sendable {
    enum State { case awaitingHello, awaitingRequest, handling, draining, closed }

    let id: Int
    let fd: Int32
    let readSource: any DispatchSourceRead
    let writeSource: any DispatchSourceWrite
    let timer: any DispatchSourceTimer
    var state = State.awaitingHello
    var reader = FrameReader()
    var output: [UInt8] = []
    var outputOffset = 0
    var writeSuspended = true
    var pendingCancels = 2
    let delivery = IPCDelivery()
    var task: Task<Void, Never>?
    /// The newest `progress` frame, waiting for the output before it to be written.
    var pendingProgress: [UInt8]?
    /// When the current phase ends; nil while disarmed.
    var deadline: ContinuousClock.Instant?

    init(id: Int, fd: Int32, queue: DispatchQueue) {
        self.id = id
        self.fd = fd
        readSource = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        writeSource = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: queue)
        timer = DispatchSource.makeTimerSource(queue: queue)
    }
}

let ipcLog = Logger(subsystem: "dev.whole", category: "ipc")
