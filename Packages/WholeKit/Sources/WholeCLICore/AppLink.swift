import Synchronization
import WholeKit

/// Gets one request to the running app, starting it if needed (docs/STACK.md, "App launch from CLI").
///
/// One loop with one absolute deadline from the very first attempt. Each pass connects and says hello, with every
/// attempt and pause clamped to the time left. The launch happens at most once; its callback only records an outcome
/// and is never awaited, so a launch that never reports back can't hang the CLI.
struct AppLink {
    let context: CLIContext
    let flavor: Flavor
    var observeHandshake: (@Sendable (Frame.HelloAck) -> Void)? = nil

    /// Sends one request. With `waitsForever`, the request has no deadline once the app answered the handshake (a disk
    /// scan can take minutes); the app ends it, or the user does. `timeout` overrides `context.timing.request` when
    /// provided (ignored when `waitsForever` is true).
    func request(
        _ method: String, params: JSONValue = .object([:]), waitsForever: Bool = false, timeout: Duration? = nil,
        onProgress: (@Sendable (JSONValue) -> Void)? = nil
    ) async throws(WholeError) -> JSONValue {
        let session = try await connect()
        let limit = waitsForever ? .seconds(100 * 365 * 86_400) : (timeout ?? context.timing.request)
        let deadline = ContinuousClock.now + limit
        switch await session.request(method, params: params, until: deadline, onProgress: onProgress) {
        case .success(let data): return data
        case .failure(.timedOut): throw CLIErrors.timeout(flavor)
        case .failure(.protocolError(let detail)): throw CLIErrors.ipcError(flavor, detail)
        case .failure(.app(let error)): throw error
        }
    }

    func connect() async throws(WholeError) -> any IPCSession {
        guard let support = context.supportDirectory else { throw CLIErrors.noHomeDirectory }
        let client = context.makeClient(IPCPaths(supportDirectory: support, flavor: flavor), flavor)
        let timing = context.timing
        let deadline = ContinuousClock.now + timing.startup
        let launch = LaunchState()
        var launched = false
        var attempt = 0

        while true {
            switch launch.check(deadline: deadline) {
            case .launchFailed(let error): throw CLIErrors.appLaunchFailed(flavor, error)
            case .expired: throw CLIErrors.appUnreachable(flavor, after: timing.startup)
            case .pending: break
            }
            switch await client.connect(until: deadline) {
            case .success(let session):
                launch.decide()
                observeHandshake?(session.helloAck)
                return session
            case .failure(.notRunning):
                // Never launch once the deadline has passed (a connect can return just after it).
                guard !launched, ContinuousClock.now < deadline else { break }
                launched = true
                do {
                    try context.launcher.launch(flavor) { error in launch.record(error) }
                } catch {
                    launch.decide()
                    throw error
                }
            case .failure(.transient), .failure(.timedOut):
                break
            case .failure(.permissionDenied(let detail)):
                throw CLIErrors.permissionDenied(flavor, detail)
            case .failure(.incompatibleHandshake(let ack)):
                observeHandshake?(ack)
                if ack.protocolVersion != IPCProtocol.version {
                    throw CLIErrors.protocolMismatch(
                        flavor, app: ack.protocolVersion, client: IPCProtocol.version, appVersion: ack.appVersion)
                }
                throw CLIErrors.ipcError(flavor, "A \(ack.flavor) app answered on the \(flavor.rawValue) socket")
            case .failure(.invalid(let detail)):
                throw CLIErrors.ipcError(flavor, detail)
            }
            let pause = min(
                timing.backoff[min(attempt, timing.backoff.count - 1)], ContinuousClock.now.duration(to: deadline))
            if pause > .zero { try? await Task.sleep(for: pause) }
            attempt += 1
        }
    }
}

/// The launch callback's outcome. One synchronized decision ends the startup loop; a callback after it has no effect.
///
/// The decision uses the time the launch error *arrived*, under the same lock as the deadline check, so neither order
/// of "error" and "deadline" can race: an error that arrived before the deadline is reported even if the loop only
/// notices it later, and one that arrived after it can't turn `app-unreachable` into `app-launch-failed`.
final class LaunchState: Sendable {
    enum Check: Equatable {
        case pending
        case launchFailed(String)
        case expired
    }

    private struct State {
        var decided = false
        var launchError: (message: String, at: ContinuousClock.Instant)?
    }

    private let state = Mutex(State())

    /// Called from the launcher's callback, on any thread. The arrival time is read inside the lock, so publishing the
    /// error and `check`'s deadline decision are ordered: a callback paused before the lock can't be stamped earlier
    /// than a decision it lost to. `at` is for tests only.
    func record(_ error: String?, at injected: ContinuousClock.Instant? = nil) {
        state.withLock { state in
            guard !state.decided, state.launchError == nil, let error else { return }
            state.launchError = (error, injected ?? .now)
        }
    }

    /// Marks the outcome decided (a connection succeeded); later callbacks have no effect.
    func decide() {
        state.withLock { $0.decided = true }
    }

    /// Decides the outcome if the launch failed before the deadline or the deadline has passed.
    func check(deadline: ContinuousClock.Instant, now: ContinuousClock.Instant = .now) -> Check {
        state.withLock { state in
            guard !state.decided else { return .pending }
            if let error = state.launchError, error.at < deadline {
                state.decided = true
                return .launchFailed(error.message)
            }
            guard now < deadline else {
                state.decided = true
                return .expired
            }
            return .pending
        }
    }
}
