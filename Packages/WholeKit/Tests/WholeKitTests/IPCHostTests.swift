import Darwin
import Foundation
import Testing
import WholeKit
import WholeTestSupport

/// Server and client over real sockets in short temp directories.
@Suite struct IPCHostTests {
    private func call(
        _ paths: IPCPaths, method: String = "status", flavor: Flavor = .debug,
        protocolVersion: Int = IPCProtocol.version,
        timeout: Duration = .seconds(2)
    ) async -> Result<JSONValue, IPCRequestFailure>? {
        let client = IPCClient(paths: paths, flavor: flavor, protocolVersion: protocolVersion)
        guard case .success(let session) = await client.connect(until: .now + timeout) else { return nil }
        return await session.request(method, params: .object([:]), until: .now + timeout)
    }

    @Test func roundTripReturnsTheStatusShape() async throws {
        let temp = TempDir()
        let cpu = CPUSampleBox()
        cpu.record(CPUSample(sampledAt: Date(timeIntervalSince1970: 1_800_000_000), load: 0.12345))
        let host = try startHost(temp.paths, handler: fakeStatusService(cpu: cpu))
        defer { host.stop() }

        guard case .success(let data) = await call(temp.paths) else {
            Issue.record("no result")
            return
        }
        let object = try #require(jsonObject(String(decoding: try WholeJSON.makeEncoder().encode(data), as: UTF8.self)))
        #expect(
            Set(object.keys) == ["app", "cpu", "permissions", "sampling", "memory", "temperatures", "disk", "findings"])
        let app = try #require(object["app"] as? [String: Any])
        #expect(app["flavor"] as? String == "debug")
        #expect(app["version"] as? String == Whole.version)
        let cpuObject = try #require(object["cpu"] as? [String: Any])
        #expect(cpuObject["usagePercent"] as? Double == 12.3)
        #expect(cpuObject["sampledAt"] as? String == "2027-01-15T08:00:00Z")
        let permissions = try #require(object["permissions"] as? [String: Any])
        #expect(permissions["fullDiskAccess"] as? String == "denied")
        let sampling = try #require(object["sampling"] as? [String: Any])
        #expect(sampling["samples"] as? Int == 1)
    }

    @Test func secondInstanceIsRefusedAndTheFirstKeepsServing() async throws {
        let temp = TempDir()
        let first = try startHost(temp.paths)
        let before = try FileManager.default.attributesOfItem(atPath: temp.paths.socket)[.systemFileNumber] as? Int

        guard case .heldByAnotherInstance = IPCHost.acquire(paths: temp.paths) else {
            Issue.record("second instance acquired the lock")
            return
        }
        let after = try FileManager.default.attributesOfItem(atPath: temp.paths.socket)[.systemFileNumber] as? Int
        #expect(before == after)
        guard case .success = await call(temp.paths) else {
            Issue.record("first instance stopped answering")
            return
        }

        first.stop()
        #expect(!FileManager.default.fileExists(atPath: temp.paths.socket))
        let second = try startHost(temp.paths)
        defer { second.stop() }
        guard case .success = await call(temp.paths) else {
            Issue.record("new host didn't answer")
            return
        }
    }

    @Test func stopLeavesASocketItDidNotBind() throws {
        let temp = TempDir()
        let host = try startHost(temp.paths)
        // Someone replaced the socket (a newer instance after a forced unlock, say): stop must not unlink theirs.
        unlink(temp.paths.socket)
        let other = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(other) }
        #expect(bindUnix(other, temp.paths.socket) == 0)
        host.stop()
        #expect(FileManager.default.fileExists(atPath: temp.paths.socket))
    }

    @Test func refusesToUnlinkANonSocket() throws {
        let temp = TempDir()
        try temp.paths.prepareForServer(.live)
        FileManager.default.createFile(atPath: temp.paths.socket, contents: Data("keep".utf8))
        guard case .acquired(let host) = IPCHost.acquire(paths: temp.paths) else {
            Issue.record("not acquired")
            return
        }
        defer { host.stop() }
        #expect(throws: IPCHost.StartFailure.self) {
            try host.start(handler: fakeStatusService(), configuration: testConfiguration())
        }
        #expect(FileManager.default.contents(atPath: temp.paths.socket) == Data("keep".utf8))
    }

    @Test func clientAcceptsA0755SocketInA0700Directory() async throws {
        let temp = TempDir()
        let host = try startHost(temp.paths)
        defer { host.stop() }
        // What bind() gives under the usual umask 022. Set with chmod, not umask: umask is process-wide and tests run
        // in parallel.
        #expect(chmod(temp.paths.socket, 0o755) == 0)
        let mode = try FileManager.default.attributesOfItem(atPath: temp.paths.socket)[.posixPermissions] as? Int
        #expect(mode == 0o755)
        guard case .success = await call(temp.paths) else {
            Issue.record("client refused a 0755 socket in a 0700 directory")
            return
        }
    }

    @Test func protocolMismatchIsReportedWithBothVersions() async throws {
        let temp = TempDir()
        var configuration = testConfiguration()
        configuration.protocolVersion = 2
        let host = try startHost(temp.paths, configuration: configuration)
        defer { host.stop() }
        let result = await IPCClient(paths: temp.paths, flavor: .debug).connect(until: .now + .seconds(2))
        guard case .failure(.incompatibleHandshake(let ack)) = result else {
            Issue.record("expected a mismatch, got \(result)")
            return
        }
        #expect(ack.protocolVersion == 2)
        #expect(ack.flavor == "debug")
        #expect(ack.appVersion == Whole.version)
    }

    @Test func mismatchHelloAckIsFlushedBeforeClose() throws {
        let temp = TempDir()
        var configuration = testConfiguration()
        configuration.protocolVersion = 2
        let host = try startHost(temp.paths, configuration: configuration)
        defer { host.stop() }
        let raw = try #require(RawClient(path: temp.paths.socket))
        try raw.send(.hello(.init(protocolVersion: 1)))
        let (frames, eof) = raw.readFrames()
        #expect(frames == [.helloAck(.init(protocolVersion: 2, appVersion: Whole.version, flavor: "debug"))])
        #expect(eof)
    }

    @Test func wrongFlavorPreservesTheRejectedHandshake() async throws {
        let temp = TempDir()
        let host = try startHost(temp.paths, configuration: testConfiguration(flavor: .release))
        defer { host.stop() }
        let result = await IPCClient(paths: temp.paths, flavor: .debug).connect(until: .now + .seconds(2))
        guard case .failure(.incompatibleHandshake(let ack)) = result else {
            Issue.record("expected an incompatible handshake, got \(result)")
            return
        }
        #expect(ack.flavor == "release")
        #expect(ack.appVersion == Whole.version)
        #expect(ack.protocolVersion == IPCProtocol.version)
    }

    @Test func unknownMethodIsUnsupported() async throws {
        let temp = TempDir()
        let host = try startHost(temp.paths)
        defer { host.stop() }
        guard case .failure(.app(let error)) = await call(temp.paths, method: "teleport") else {
            Issue.record("expected an error")
            return
        }
        #expect(error.code == .unsupportedMethod)
    }

    @Test func handlerThatNeverRepliesTimesOut() async throws {
        let temp = TempDir()
        let host = try startHost(
            temp.paths,
            handler: ClosureHandler { _, _ in
                try? await Task.sleep(for: .seconds(30))
                return .data(.null)
            })
        defer { host.stop() }
        let client = IPCClient(paths: temp.paths, flavor: .debug)
        guard case .success(let session) = await client.connect(until: .now + .seconds(2)) else {
            Issue.record("no connection")
            return
        }
        let started = ContinuousClock.now
        let result = await session.request("status", params: .null, until: .now + .milliseconds(300))
        #expect(result == .failure(.timedOut))
        #expect(started.duration(to: .now) < .seconds(2))
    }

    @Test func overlongRequestIDIsRefusedWithoutAnID() throws {
        let temp = TempDir()
        let host = try startHost(temp.paths)
        defer { host.stop() }
        let raw = try #require(RawClient(path: temp.paths.socket))
        let hello = Frame.hello(.init(protocolVersion: IPCProtocol.version))
        let id = String(repeating: "i", count: IPCProtocol.maxRequestIDBytes + 1)
        let request = Frame.request(.init(id: id, method: "status", params: .null))
        raw.send(try FrameCodec.encode(hello) + FrameCodec.encode(request))
        let frames = raw.readFrames(timeout: .seconds(2)).frames
        guard case .error(let frame) = frames.last else {
            Issue.record("expected an error frame, got \(frames)")
            return
        }
        #expect(frame.id == nil)
        #expect(frame.code == .ipcError)
    }

    @Test func oversizedReplyBecomesAnInternalError() async throws {
        let temp = TempDir()
        let big = String(repeating: "x", count: FrameCodec.maxPayloadBytes + 1)
        let host = try startHost(temp.paths, handler: ClosureHandler { _, _ in .data(.string(big)) })
        defer { host.stop() }
        guard case .failure(.app(let error)) = await call(temp.paths) else {
            Issue.record("expected an error frame")
            return
        }
        #expect(error.code == .internal)

        // On the wire, the fallback error still answers the request it replaces.
        let raw = try #require(RawClient(path: temp.paths.socket))
        let hello = Frame.hello(.init(protocolVersion: IPCProtocol.version))
        let request = Frame.request(.init(id: "r1", method: "status", params: .null))
        raw.send(try FrameCodec.encode(hello) + FrameCodec.encode(request))
        let frames = raw.readFrames(timeout: .seconds(2)).frames
        guard case .error(let frame) = frames.last else {
            Issue.record("expected an error frame, got \(frames)")
            return
        }
        #expect(frame.id == "r1")
    }
}
