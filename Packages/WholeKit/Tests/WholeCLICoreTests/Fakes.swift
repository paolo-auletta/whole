import Foundation
import Synchronization
import WholeCLICore
import WholeKit
import WholeTestSupport

/// Counts launches and does whatever `onLaunch` says.
final class FakeLauncher: AppLauncher {
    let launches = Mutex(0)
    let onLaunch: @Sendable (@escaping @Sendable (String?) -> Void) throws(WholeError) -> Void

    init(_ onLaunch: @escaping @Sendable (@escaping @Sendable (String?) -> Void) throws(WholeError) -> Void = { _ in })
    {
        self.onLaunch = onLaunch
    }

    var count: Int { launches.withLock { $0 } }

    func launch(_ flavor: Flavor, completion: @escaping @Sendable (String?) -> Void) throws(WholeError) {
        launches.withLock { $0 += 1 }
        try onLaunch(completion)
    }
}

/// A client that never touches a socket: counts connects and requests and answers with fixed data.
final class FakeClient: IPCConnecting, IPCSession {
    let connects = Mutex(0)
    let requests = Mutex<[String]>([])
    /// Each request's params and deadline.
    let sent = Mutex<[(params: JSONValue, deadline: ContinuousClock.Instant)]>([])
    let data: JSONValue
    /// Sent as progress frames before the answer.
    let progress: [JSONValue]
    var helloAck: Frame.HelloAck { .init(protocolVersion: 1, appVersion: Whole.version, flavor: "debug") }

    init(data: JSONValue = .object([:]), progress: [JSONValue] = []) {
        self.data = data
        self.progress = progress
    }

    func connect(until deadline: ContinuousClock.Instant) async -> Result<any IPCSession, IPCConnectFailure> {
        connects.withLock { $0 += 1 }
        return .success(self)
    }

    func request(
        _ method: String, params: JSONValue, until deadline: ContinuousClock.Instant,
        onProgress: (@Sendable (JSONValue) -> Void)?
    ) async -> Result<JSONValue, IPCRequestFailure> {
        requests.withLock { $0.append(method) }
        sent.withLock { $0.append((params, deadline)) }
        for frame in progress { onProgress?(frame) }
        return .success(data)
    }
}

/// Short deadlines so failure paths finish fast.
func fastTiming(startup: Duration = .seconds(2), request: Duration = .seconds(1)) -> CLIContext.Timing {
    var timing = CLIContext.Timing()
    timing.startup = startup
    timing.request = request
    timing.backoff = [.milliseconds(10), .milliseconds(20), .milliseconds(50)]
    return timing
}

/// A context over real sockets in `temp`, with `launcher`.
func socketContext(
    _ temp: TempDir, launcher: FakeLauncher, fileSystem: IPCFileSystem = .live, timing: CLIContext.Timing = fastTiming()
) -> CLIContext {
    CLIContext(
        bundleIdentifier: Flavor.debug.cliBundleIdentifier, supportDirectory: temp.path, launcher: launcher,
        makeClient: { IPCClient(paths: $0, flavor: $1, fileSystem: fileSystem) }, timing: timing)
}

/// Holds a host started later by a fake launcher, and stops it with the test.
final class HostBox: @unchecked Sendable {
    private let lock = NSLock()
    private var hosts: [IPCHost] = []

    func add(_ host: IPCHost) {
        lock.lock()
        hosts.append(host)
        lock.unlock()
    }

    deinit { hosts.forEach { $0.stop() } }
}
