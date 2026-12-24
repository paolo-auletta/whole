import Darwin
import Foundation
import Testing
import WholeKit
import WholeTestSupport

@testable import WholeCLICore

/// The startup loop over real sockets: launch at most once, one absolute deadline, the callback never awaited.
@Suite struct StartupTests {
    private func errorCode(_ outcome: CLIOutcome) -> String? {
        (jsonObject(outcome.stdout)?["error"] as? [String: Any])?["code"] as? String
    }

    @Test func coldLaunchStartsTheAppOnceAndSucceeds() async throws {
        let temp = TempDir()
        let hosts = HostBox()
        let launcher = FakeLauncher { completion in
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) {
                if let host = try? startHost(temp.paths) { hosts.add(host) }
                completion(nil)
            }
        }
        let outcome = await WholeCLI.run(
            arguments: ["status", "--json"], context: socketContext(temp, launcher: launcher))
        #expect(outcome.exitCode == 0)
        #expect(outcome.stderr.isEmpty)
        #expect(jsonObject(outcome.stdout)?["ok"] as? Bool == true)
        #expect(launcher.count == 1)
    }

    @Test func serverReadyWhileTheCallbackIsPendingSucceeds() async throws {
        let temp = TempDir()
        let hosts = HostBox()
        let launcher = FakeLauncher { _ in
            // Starts the app but never reports back.
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) {
                if let host = try? startHost(temp.paths) { hosts.add(host) }
            }
        }
        let outcome = await WholeCLI.run(
            arguments: ["status", "--json"], context: socketContext(temp, launcher: launcher))
        #expect(outcome.exitCode == 0)
        #expect(launcher.count == 1)
    }

    @Test func launcherThatNeverAnswersEndsAtTheDeadline() async throws {
        let temp = TempDir()
        let launcher = FakeLauncher()
        let started = ContinuousClock.now
        let outcome = await WholeCLI.run(
            arguments: ["status", "--json"],
            context: socketContext(temp, launcher: launcher, timing: fastTiming(startup: .milliseconds(500))))
        #expect(errorCode(outcome) == "app-unreachable")
        #expect(outcome.exitCode == 1)
        #expect(launcher.count == 1)
        #expect(started.duration(to: .now) < .seconds(2))
    }

    @Test func launchErrorBeforeReadinessIsLaunchFailed() async throws {
        let temp = TempDir()
        let launcher = FakeLauncher { completion in completion("The application can't be opened.") }
        let outcome = await WholeCLI.run(
            arguments: ["status", "--json"], context: socketContext(temp, launcher: launcher))
        #expect(errorCode(outcome) == "app-launch-failed")
        #expect(outcome.exitCode == 1)
    }

    @Test func lateLaunchErrorAfterSuccessIsIgnored() async throws {
        let temp = TempDir()
        let hosts = HostBox()
        let late = Gate()
        let launcher = FakeLauncher { completion in
            hosts.add(try! startHost(temp.paths))
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) {
                completion("too late")
                late.open()
            }
        }
        let outcome = await WholeCLI.run(
            arguments: ["status", "--json"], context: socketContext(temp, launcher: launcher))
        #expect(outcome.exitCode == 0)
        #expect(await late.wait(timeout: .seconds(2)))
    }

    @Test func appNotFoundIsReportedWithoutWaiting() async throws {
        let temp = TempDir()
        let launcher = FakeLauncher { _ throws(WholeError) in throw WholeError(.appNotFound, "none") }
        let outcome = await WholeCLI.run(
            arguments: ["status", "--json"], context: socketContext(temp, launcher: launcher))
        #expect(errorCode(outcome) == "app-not-found")
    }

    @Test func silentServerEndsAtTheDeadline() async throws {
        let temp = TempDir()
        // Listens and accepts (kernel backlog) but never says anything.
        try temp.paths.prepareForServer(.live)
        let listener = silentListener(at: temp.paths.socket)
        defer { close(listener) }
        let launcher = FakeLauncher()
        let outcome = await WholeCLI.run(
            arguments: ["status", "--json"],
            context: socketContext(temp, launcher: launcher, timing: fastTiming(startup: .milliseconds(500))))
        #expect(errorCode(outcome) == "app-unreachable")
        #expect(launcher.count == 0)
    }

    @Test func staleSocketLeadsToOneLaunchAndANewHost() async throws {
        let temp = TempDir()
        // A crashed app: the socket file stays, nobody listens, the lock is gone.
        try temp.paths.prepareForServer(.live)
        leaveStaleSocket(at: temp.paths.socket)
        #expect(FileManager.default.fileExists(atPath: temp.paths.socket))
        let hosts = HostBox()
        let launcher = FakeLauncher { completion in
            hosts.add(try! startHost(temp.paths))
            completion(nil)
        }
        let outcome = await WholeCLI.run(
            arguments: ["status", "--json"], context: socketContext(temp, launcher: launcher))
        #expect(outcome.exitCode == 0)
        #expect(launcher.count == 1)
    }

    @Test func eofBeforeHelloAckIsRetriedWithoutLaunching() async throws {
        let temp = TempDir()
        var configuration = testConfiguration(deadline: .seconds(5))
        configuration.maxConnections = 1
        let host = try startHost(temp.paths, configuration: configuration)
        defer { host.stop() }
        // Hold the only slot so the CLI's first attempts are accepted and closed at once, then let go.
        let hog = try #require(RawClient(path: temp.paths.socket))
        try await Task.sleep(for: .milliseconds(50))
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { shutdown(hog.fd, SHUT_RDWR) }
        let launcher = FakeLauncher()
        let outcome = await WholeCLI.run(
            arguments: ["status", "--json"], context: socketContext(temp, launcher: launcher))
        #expect(outcome.exitCode == 0, "\(outcome.stdout)")
        #expect(launcher.count == 0)
    }

    @Test func protocolMismatchWhenTheAppIsNewer() async throws {
        let temp = TempDir()
        var configuration = testConfiguration()
        configuration.protocolVersion = IPCProtocol.version + 1
        let host = try startHost(temp.paths, configuration: configuration)
        defer { host.stop() }
        let launcher = FakeLauncher()
        let json = await WholeCLI.run(
            arguments: ["status", "--json"], context: socketContext(temp, launcher: launcher))
        #expect(json.exitCode == 1)
        let error = try #require(jsonObject(json.stdout)?["error"] as? [String: Any])
        #expect(error["code"] as? String == "app-protocol-mismatch")
        #expect((error["message"] as? String)?.contains("protocol 2") == true)
        #expect((error["message"] as? String)?.contains("protocol 1") == true)
        #expect((error["hint"] as? String)?.contains("stale") == true)

        let human = await WholeCLI.run(arguments: ["status"], context: socketContext(temp, launcher: launcher))
        #expect(human.exitCode == 1)
        #expect(human.stdout.isEmpty)
        #expect(human.stderr.contains("stale"))
        #expect(launcher.count == 0)
    }

    @Test func protocolMismatchWhenTheAppIsOlder() async throws {
        let temp = TempDir()
        var configuration = testConfiguration()
        configuration.protocolVersion = 0
        let host = try startHost(temp.paths, configuration: configuration)
        defer { host.stop() }
        let human = await WholeCLI.run(arguments: ["status"], context: socketContext(temp, launcher: FakeLauncher()))
        #expect(human.exitCode == 1)
        #expect(human.stderr.contains("Update Whole Dev"))
        #expect(human.stderr.contains("protocol 0"))
    }

    @Test func wrongFlavorAnswerIsAnIPCError() async throws {
        let temp = TempDir()
        let host = try startHost(temp.paths, configuration: testConfiguration(flavor: .release))
        defer { host.stop() }
        let outcome = await WholeCLI.run(
            arguments: ["status", "--json"], context: socketContext(temp, launcher: FakeLauncher()))
        #expect(errorCode(outcome) == "ipc-error")
    }

    @Test func handlerThatNeverRepliesIsATimeout() async throws {
        let temp = TempDir()
        let host = try startHost(
            temp.paths,
            handler: ClosureHandler { _, _ in
                try? await Task.sleep(for: .seconds(30))
                return .data(.null)
            })
        defer { host.stop() }
        let outcome = await WholeCLI.run(
            arguments: ["status", "--json"],
            context: socketContext(temp, launcher: FakeLauncher(), timing: fastTiming(request: .milliseconds(300))))
        #expect(errorCode(outcome) == "timeout")
    }

    @Test(arguments: [EPERM, EACCES])
    func permissionDeniedNeverLaunches(_ code: Int32) async throws {
        let temp = TempDir()
        let launcher = FakeLauncher()
        let denied = IPCFileSystem(lstat: { _ in .failure(SystemCallError("lstat", errno: code)) }, userID: getuid())
        let outcome = await WholeCLI.run(
            arguments: ["status", "--json"], context: socketContext(temp, launcher: launcher, fileSystem: denied))
        #expect(errorCode(outcome) == "ipc-permission-denied")
        #expect(launcher.count == 0)
    }

    @Test func launchStateDecidesByWhenTheErrorArrived() {
        let deadline = ContinuousClock.now + .seconds(10)

        // A callback after a successful connection has no effect.
        let connected = LaunchState()
        connected.decide()
        connected.record("launch failed", at: deadline - .seconds(1))
        #expect(connected.check(deadline: deadline, now: deadline - .seconds(1)) == .pending)

        // An error that arrived before the deadline wins, even if the loop only notices it after the deadline.
        let early = LaunchState()
        early.record("launch failed", at: deadline - .milliseconds(1))
        #expect(early.check(deadline: deadline, now: deadline + .seconds(1)) == .launchFailed("launch failed"))
        #expect(early.check(deadline: deadline, now: deadline + .seconds(1)) == .pending)  // Decided once.

        // An error that arrived after the deadline can't turn "unreachable" into "launch failed".
        let late = LaunchState()
        late.record("launch failed", at: deadline + .milliseconds(1))
        #expect(late.check(deadline: deadline, now: deadline + .milliseconds(2)) == .expired)

        // No error and time left: keep trying.
        #expect(LaunchState().check(deadline: deadline, now: deadline - .seconds(1)) == .pending)
    }

    @Test func overlongSocketPathIsAnIPCErrorWithoutLaunching() async {
        let temp = TempDir()
        let launcher = FakeLauncher()
        let context = CLIContext(
            bundleIdentifier: Flavor.debug.cliBundleIdentifier,
            supportDirectory: temp.path + "/" + String(repeating: "a", count: 120), launcher: launcher,
            makeClient: { IPCClient(paths: $0, flavor: $1) }, timing: fastTiming())
        let outcome = await WholeCLI.run(arguments: ["status", "--json"], context: context)
        #expect(errorCode(outcome) == "ipc-error")
        #expect(launcher.count == 0)
    }

    @Test func connectEACCESIsPermissionDenied() async throws {
        let temp = TempDir()
        let host = try startHost(temp.paths)
        defer { host.stop() }
        // A socket the user can't write to: connect() fails with EACCES, as in a sandbox.
        chmod(temp.paths.socket, 0o000)
        defer { chmod(temp.paths.socket, 0o755) }
        let launcher = FakeLauncher()
        let outcome = await WholeCLI.run(
            arguments: ["status", "--json"], context: socketContext(temp, launcher: launcher))
        #expect(errorCode(outcome) == "ipc-permission-denied")
        #expect(launcher.count == 0)
    }

    @Test func unsafeDirectoryOrNonSocketIsAnIPCErrorWithoutLaunching() async throws {
        let temp = TempDir()
        let launcher = FakeLauncher()
        try FileManager.default.createDirectory(
            atPath: temp.paths.directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o755])
        let loose = await WholeCLI.run(
            arguments: ["status", "--json"], context: socketContext(temp, launcher: launcher))
        #expect(errorCode(loose) == "ipc-error")

        chmod(temp.paths.directory, 0o700)
        FileManager.default.createFile(atPath: temp.paths.socket, contents: Data())
        let file = await WholeCLI.run(
            arguments: ["status", "--json"], context: socketContext(temp, launcher: launcher))
        #expect(errorCode(file) == "ipc-error")
        #expect(launcher.count == 0)
    }

    // MARK: Replies after the handshake (B5 group 14)

    @Test func progressFramesAreSkippedAndDataPassesThroughExactly() async throws {
        let temp = TempDir()
        // 2^53 + 1: a Double would print 9007199254740992. A newer app's extra field must survive too.
        let server = try ScriptedServer(paths: temp.paths) { id in
            ScriptedServer.rawFrame(#"{"type":"progress","id":"\#(id)","fraction":0.5}"#)
                + ScriptedServer.rawFrame(
                    #"{"type":"result","id":"\#(id)","data":{"big":9007199254740993,"min":-9223372036854775808,"#
                        + #""max":9223372036854775807,"ratio":12.4,"nested":{"list":[1,2.5,null,"x/y"]}}}"#)
        }
        defer { withExtendedLifetime(server) {} }
        let launcher = FakeLauncher()
        let outcome = await WholeCLI.run(
            arguments: ["status", "--json"], context: socketContext(temp, launcher: launcher))
        #expect(outcome.exitCode == 0, "\(outcome.stdout)")
        #expect(outcome.stderr.isEmpty)
        #expect(outcome.stdout.contains(#""big":9007199254740993"#))
        #expect(outcome.stdout.contains(#""min":-9223372036854775808"#))
        #expect(outcome.stdout.contains(#""max":9223372036854775807"#))
        let data = try #require(jsonObject(outcome.stdout)?["data"] as? [String: Any])
        #expect((data["big"] as? NSNumber)?.int64Value == 9_007_199_254_740_993)
        #expect(data["ratio"] as? Double == 12.4)
        let list = try #require((data["nested"] as? [String: Any])?["list"] as? [Any])
        #expect(list.count == 4)
        #expect(list[2] is NSNull)
        #expect(list[3] as? String == "x/y")
        #expect(launcher.count == 0)
    }

    @Test func resultForAnotherRequestIsAnIPCError() async throws {
        let temp = TempDir()
        let server = try ScriptedServer(paths: temp.paths) { _ in
            ScriptedServer.rawFrame(#"{"type":"result","id":"someone-else","data":{}}"#)
        }
        defer { withExtendedLifetime(server) {} }
        let outcome = await WholeCLI.run(
            arguments: ["status", "--json"], context: socketContext(temp, launcher: FakeLauncher()))
        #expect(errorCode(outcome) == "ipc-error")
        #expect(outcome.exitCode == 1)
    }

    @Test func earlyEOFAfterTheHandshakeIsAnIPCError() async throws {
        let temp = TempDir()
        let server = try ScriptedServer(paths: temp.paths) { _ in [] }
        defer { withExtendedLifetime(server) {} }
        let launcher = FakeLauncher()
        let outcome = await WholeCLI.run(
            arguments: ["status", "--json"], context: socketContext(temp, launcher: launcher))
        #expect(errorCode(outcome) == "ipc-error")
        #expect(launcher.count == 0)
    }

    @Test func malformedReplyAfterTheHandshakeIsAnIPCError() async throws {
        let temp = TempDir()
        let server = try ScriptedServer(paths: temp.paths) { _ in ScriptedServer.rawFrame("{nope") }
        defer { withExtendedLifetime(server) {} }
        let outcome = await WholeCLI.run(
            arguments: ["status", "--json"], context: socketContext(temp, launcher: FakeLauncher()))
        #expect(errorCode(outcome) == "ipc-error")
    }

    @Test func appErrorFramePassesThroughWithItsCode() async throws {
        let temp = TempDir()
        let server = try ScriptedServer(paths: temp.paths) { id in
            ScriptedServer.rawFrame(#"{"type":"error","id":"\#(id)","code":"some-future-code","message":"nope"}"#)
        }
        defer { withExtendedLifetime(server) {} }
        let outcome = await WholeCLI.run(
            arguments: ["status", "--json"], context: socketContext(temp, launcher: FakeLauncher()))
        #expect(outcome.exitCode == 1)
        let error = try #require(jsonObject(outcome.stdout)?["error"] as? [String: Any])
        #expect(error["code"] as? String == "some-future-code")
        #expect(error["hint"] == nil)  // Omitted, not null.
    }

    @Test func locatorFindsTheEnclosingApp() {
        #expect(
            AppLocator.enclosingApp(ofExecutable: "/Applications/Whole.app/Contents/Helpers/whole")
                == "/Applications/Whole.app")
        #expect(AppLocator.enclosingApp(ofExecutable: "/usr/local/bin/whole") == nil)
        #expect(
            AppLocator.enclosingApp(ofExecutable: "/a/Outer.app/Contents/Helpers/In.app/Contents/MacOS/x")
                == "/a/Outer.app/Contents/Helpers/In.app")
    }
}
