import Darwin
import Foundation
import Synchronization
import WholeKit

/// A fresh directory under `/tmp`, removed on deinit. Short on purpose: `sun_path` holds 104 bytes and `$TMPDIR` is
/// long. Never the real home directory.
public final class TempDir: @unchecked Sendable {
    public let path: String

    public init() {
        var template = Array("/tmp/wk.XXXXXX".utf8CString)
        path = String(cString: mkdtemp(&template)!)
    }

    deinit { try? FileManager.default.removeItem(atPath: path) }

    /// Socket paths for a debug app in this directory.
    public var paths: IPCPaths { IPCPaths(supportDirectory: path, flavor: .debug) }
}

/// Answers every request through a closure.
public struct ClosureHandler: IPCHandler {
    let body: @Sendable (String, JSONValue) async -> IPCReply
    public init(_ body: @escaping @Sendable (String, JSONValue) async -> IPCReply) { self.body = body }
    public func respond(to method: String, params: JSONValue) async -> IPCReply { await body(method, params) }
}

/// Answers `status` with a fixed snapshot: no CPU sample yet, FDA denied, launch at login off, and no real file access
/// or login item.
public func fakeStatusService(
    flavor: Flavor = .debug, cpu: CPUSampleBox = CPUSampleBox(), stats: SystemStatsSampler = fakeStatsSampler()
) -> StatusService {
    let probe = ProtectedRootsAccessProbe(
        roots: [.init(name: "Mail", path: "/nonexistent/Library/Mail")],
        calls: .init(open: { _, _ in -EPERM }, fstatMode: { _ in nil }, close: { _ in }))
    return StatusService(
        flavor: flavor, cpu: cpu, stats: stats, probe: probe, loginItem: FakeLoginItem(state: .disabled))
}

/// A sampler over fixed readings, with no CPU wait. By default nothing is readable, like a CI VM with failing reads.
/// `cores` is returned by successive per-core reads (the last one repeats).
public func fakeStatsSampler(
    cores: [[CPUTicks]?] = [nil], gpu: Double? = nil, memory: MemoryUsage? = nil, temperatures: Temperatures? = nil,
    disk: DiskUsage? = nil, readTimeout: Duration = .seconds(1)
) -> SystemStatsSampler {
    let reads = Mutex(0)
    return SystemStatsSampler(
        calls: .init(
            readCores: {
                let index = reads.withLock { reads in
                    defer { reads += 1 }
                    return reads
                }
                return cores[min(index, cores.count - 1)]
            },
            gpu: { gpu }, memory: { memory }, temperatures: { temperatures }, disk: { disk },
            memoryPressure: { memory?.pressure },
            diskCapacity: {
                disk.map {
                    VolumeCapacities(
                        total: Int64($0.totalBytes), available: Int64($0.availableBytes),
                        availableForImportantUsage: nil)
                }
            }, sleep: { _ in }),
        readTimeout: readTimeout)
}

/// A login item whose state is set by the test. `register()` moves it to `stateAfterRegister`, then throws if
/// `registerThrows`, like `SMAppService` does for an item that's registered but not approved.
public final class FakeLoginItem: LoginItemService, @unchecked Sendable {
    public struct RegisterFailed: Error {}

    private let lock = NSLock()
    private var _state: LaunchAtLoginState
    private var _registerCount = 0
    private let stateAfterRegister: LaunchAtLoginState
    private let registerThrows: Bool

    public init(
        state: LaunchAtLoginState, stateAfterRegister: LaunchAtLoginState = .enabled, registerThrows: Bool = false
    ) {
        _state = state
        self.stateAfterRegister = stateAfterRegister
        self.registerThrows = registerThrows
    }

    public var state: LaunchAtLoginState { lock.withLock { _state } }
    public var registerCount: Int { lock.withLock { _registerCount } }

    public func register() throws {
        try lock.withLock {
            _registerCount += 1
            _state = stateAfterRegister
            if registerThrows { throw RegisterFailed() }
        }
    }
}

/// The server's configuration for tests. Its deadlines are the app's (5 s) unless a test of the deadlines passes a short
/// one: a short default made every round trip a race with the server's request deadline, which a loaded machine (the
/// suite running in parallel next to a build) lost, closing the connection under an unrelated test.
public func testConfiguration(flavor: Flavor = .debug, deadline: Duration = .seconds(5))
    -> IPCServerConfiguration
{
    var configuration = IPCServerConfiguration(flavor: flavor)
    configuration.helloDeadline = deadline
    configuration.requestDeadline = deadline
    configuration.writeDeadline = deadline
    return configuration
}

public enum TestHostError: Error { case notAcquired(String) }

/// Acquires and starts a host on `paths`.
public func startHost(
    _ paths: IPCPaths, handler: any IPCHandler = fakeStatusService(),
    configuration: IPCServerConfiguration = testConfiguration()
) throws -> IPCHost {
    guard case .acquired(let host) = IPCHost.acquire(paths: paths) else {
        throw TestHostError.notAcquired(paths.directory)
    }
    try host.start(handler: handler, configuration: configuration)
    return host
}

/// A blocking client socket for poking the server with raw bytes.
public final class RawClient: @unchecked Sendable {
    public let fd: Int32

    public init?(path: String) {
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes + [0]) }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            close(fd)
            return nil
        }
    }

    deinit { close(fd) }

    @discardableResult public func send(_ bytes: [UInt8]) -> Bool {
        bytes.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) } == bytes.count
    }

    public func send(_ frame: Frame) throws { send(try FrameCodec.encode(frame)) }

    /// Reads until EOF or `timeout`. Returns the bytes and whether EOF was seen.
    public func readAll(timeout: Duration = .seconds(2)) -> (bytes: [UInt8], eof: Bool) {
        let deadline = ContinuousClock.now + timeout
        var result: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: 64 << 10)
        while true {
            let remaining = ContinuousClock.now.duration(to: deadline)
            guard remaining > .zero else { return (result, false) }
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ms = Int32(
                remaining.components.seconds * 1000 + remaining.components.attoseconds / 1_000_000_000_000_000)
            guard poll(&descriptor, 1, max(ms, 1)) > 0 else { continue }
            let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if count <= 0 { return (result, true) }
            result += buffer[0..<count]
        }
    }

    /// Every complete frame in what `readAll` returns.
    public func readFrames(timeout: Duration = .seconds(2)) -> (frames: [Frame], eof: Bool) {
        let (bytes, eof) = readAll(timeout: timeout)
        var reader = FrameReader()
        reader.append(bytes)
        var frames: [Frame] = []
        while let frame = try? reader.nextFrame() { frames.append(frame) }
        return (frames, eof)
    }
}

/// A fixed JSON object parsed with `JSONSerialization`, so tests assert keys and `NSNull` instead of comparing strings.
public func jsonObject(_ text: String) -> [String: Any]? {
    (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
}

/// A one-shot signal for tests.
public final class Gate: @unchecked Sendable {
    private let semaphore = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var isOpen = false

    public init() {}

    public func open() {
        lock.lock()
        defer { lock.unlock() }
        guard !isOpen else { return }
        isOpen = true
        semaphore.signal()
    }

    public func wait() async {
        _ = await wait(timeout: .seconds(60))
    }

    public func wait(timeout: Duration) async -> Bool {
        let semaphore = semaphore
        let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
        let signalled = await withCheckedContinuation { continuation in
            Thread.detachNewThread {
                continuation.resume(returning: semaphore.wait(timeout: .now() + seconds) == .success)
            }
        }
        if signalled { semaphore.signal() }  // Stay open for other waiters.
        return signalled
    }
}

/// Binds a socket at `path` and closes it without listening: what a crashed app leaves behind.
public func leaveStaleSocket(at path: String) {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    _ = bindUnix(fd, path)
    close(fd)
}

/// A listener that accepts into the kernel backlog but never reads or writes. Close the fd to stop it.
public func silentListener(at path: String) -> Int32 {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    _ = bindUnix(fd, path)
    listen(fd, 8)
    return fd
}

public func bindUnix(_ fd: Int32, _ path: String) -> Int32 {
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8) + [0]) }
    return withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
}

/// A hand-written app for one connection: answers `hello` with a `helloAck`, reads the request, then sends whatever
/// `reply` returns for its id (raw bytes, so tests can send malformed or surprising frames) and closes.
public final class ScriptedServer: @unchecked Sendable {
    private let listener: Int32
    private let done = DispatchSemaphore(value: 0)

    public init(paths: IPCPaths, flavor: Flavor = .debug, reply: @escaping @Sendable (_ requestID: String) -> [UInt8])
        throws
    {
        try paths.prepareForServer(.live)
        listener = socket(AF_UNIX, SOCK_STREAM, 0)
        guard bindUnix(listener, paths.socket) == 0, listen(listener, 8) == 0 else {
            close(listener)
            throw TestHostError.notAcquired(paths.socket)
        }
        let listener = listener
        let done = done
        Thread.detachNewThread {
            defer { done.signal() }
            let fd = accept(listener, nil, nil)
            guard fd >= 0 else { return }
            defer { close(fd) }
            var on: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            var reader = FrameReader()
            func nextFrame() -> Frame? {
                var buffer = [UInt8](repeating: 0, count: 64 << 10)
                while true {
                    if let frame = try? reader.nextFrame() { return frame }
                    let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
                    guard count > 0 else { return nil }
                    reader.append(buffer[0..<count])
                }
            }
            func send(_ bytes: [UInt8]) { _ = bytes.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) } }
            guard case .hello = nextFrame(),
                let ack = try? FrameCodec.encode(
                    .helloAck(
                        .init(protocolVersion: IPCProtocol.version, appVersion: Whole.version, flavor: flavor.rawValue))
                )
            else { return }
            send(ack)
            guard case .request(let request) = nextFrame() else { return }
            send(reply(request.id))
        }
    }

    deinit {
        close(listener)
        _ = done.wait(timeout: .now() + 2)
    }

    /// One frame as raw bytes: the length prefix, then `json`.
    public static func rawFrame(_ json: String) -> [UInt8] {
        let payload = Array(json.utf8)
        let length = UInt32(payload.count)
        return [UInt8(length >> 24), UInt8(length >> 16 & 0xff), UInt8(length >> 8 & 0xff), UInt8(length & 0xff)]
            + payload
    }
}
