import Darwin
import Foundation
import Testing
import WholeKit
import WholeTestSupport

/// The server against misbehaving raw clients.
@Suite struct IPCServerTests {
    private let hello = Frame.hello(.init(protocolVersion: IPCProtocol.version))
    private let request = Frame.request(.init(id: "r1", method: "status"))

    @Test func stalledAndTricklingClientsAreClosedAtTheDeadlineWhileOthersAreServed() async throws {
        let temp = TempDir()
        // Short enough to test, long enough that a loaded machine still serves the good client in time.
        let host = try startHost(temp.paths, configuration: testConfiguration(deadline: .seconds(1)))
        defer { host.stop() }

        let stalled = try #require(RawClient(path: temp.paths.socket))
        stalled.send(Array(try FrameCodec.encode(hello).prefix(5)))  // Half a frame, then nothing.

        let trickler = try #require(RawClient(path: temp.paths.socket))
        let helloBytes = try FrameCodec.encode(hello)
        let trickle = Task.detached {
            // One byte every 300 ms: progress, but slower than the absolute deadline allows.
            for byte in helloBytes {
                guard trickler.send([byte]) else { return }
                try? await Task.sleep(for: .milliseconds(300))
            }
        }

        // Meanwhile a well-behaved client gets its answer. Its hello and request go in one write, so it doesn't race
        // the deadline between the two.
        let client = try #require(RawClient(path: temp.paths.socket))
        client.send(try FrameCodec.encode(hello) + FrameCodec.encode(request))
        let (frames, _) = client.readFrames(timeout: .seconds(5))
        guard case .result = frames.last else {
            Issue.record("well-behaved client wasn't served: \(frames)")
            return
        }

        let started = ContinuousClock.now
        let stalledResult = stalled.readAll(timeout: .seconds(5))
        #expect(stalledResult.eof)
        #expect(stalledResult.bytes.isEmpty)
        let trickleResult = trickler.readAll(timeout: .seconds(5))
        #expect(trickleResult.eof)
        #expect(started.duration(to: .now) < .seconds(4))
        trickle.cancel()
    }

    @Test func malformedJSONGetsAnIPCErrorFrame() throws {
        let temp = TempDir()
        let host = try startHost(temp.paths)
        defer { host.stop() }
        let raw = try #require(RawClient(path: temp.paths.socket))
        let junk = Array("{nope".utf8)
        raw.send([0, 0, 0, UInt8(junk.count)] + junk)
        let (frames, eof) = raw.readFrames()
        guard case .error(let error) = frames.first else {
            Issue.record("expected an error frame, got \(frames)")
            return
        }
        #expect(error.code == .ipcError)
        #expect(error.id == nil)
        #expect(eof)
    }

    @Test func oversizedAndEmptyFramesAreRejected() throws {
        let temp = TempDir()
        let host = try startHost(temp.paths)
        defer { host.stop() }
        for header: [UInt8] in [[0x00, 0x40, 0x00, 0x01], [0, 0, 0, 0]] {
            let raw = try #require(RawClient(path: temp.paths.socket))
            raw.send(header)
            let (frames, eof) = raw.readFrames()
            guard case .error(let error) = frames.first else {
                Issue.record("expected an error frame for \(header)")
                continue
            }
            #expect(error.code == .ipcError)
            #expect(eof)
        }
    }

    @Test func requestBeforeHelloIsRefused() throws {
        let temp = TempDir()
        let host = try startHost(temp.paths)
        defer { host.stop() }
        let raw = try #require(RawClient(path: temp.paths.socket))
        try raw.send(request)
        let (frames, _) = raw.readFrames()
        guard case .error(let error) = frames.first else {
            Issue.record("expected an error frame")
            return
        }
        #expect(error.code == .ipcError)
    }

    @Test func coalescedHelloAndRequestAreBothServed() throws {
        let temp = TempDir()
        let host = try startHost(temp.paths)
        defer { host.stop() }
        let raw = try #require(RawClient(path: temp.paths.socket))
        raw.send(try FrameCodec.encode(hello) + FrameCodec.encode(request))
        let (frames, eof) = raw.readFrames()
        #expect(frames.count == 2)
        guard case .helloAck = frames.first, case .result(let result) = frames.last else {
            Issue.record("unexpected frames \(frames)")
            return
        }
        #expect(result.id == "r1")
        #expect(eof)  // One request per connection.
    }

    @Test func secondRequestOnOneConnectionClosesIt() throws {
        let temp = TempDir()
        let gate = Gate()
        let host = try startHost(
            temp.paths,
            handler: ClosureHandler { _, _ in
                await gate.wait()
                return .data(.null)
            })
        defer { host.stop() }
        let raw = try #require(RawClient(path: temp.paths.socket))
        raw.send(try FrameCodec.encode(hello) + FrameCodec.encode(request) + FrameCodec.encode(request))
        let (frames, eof) = raw.readFrames()
        // Closed without a result; a pending helloAck may or may not have been flushed first.
        #expect(!frames.contains { if case .result = $0 { true } else { false } })
        #expect(eof)
        gate.open()
    }

    @Test func clientEOFCancelsTheHandler() async throws {
        let temp = TempDir()
        let cancelled = Gate()
        let host = try startHost(
            temp.paths,
            handler: ClosureHandler { _, _ in
                try? await Task.sleep(for: .seconds(30))
                if Task.isCancelled { cancelled.open() }
                return .data(.null)
            })
        defer { host.stop() }
        do {
            let raw = try #require(RawClient(path: temp.paths.socket))
            raw.send(try FrameCodec.encode(hello) + FrameCodec.encode(request))
            _ = raw.readFrames(timeout: .milliseconds(100))
        }  // RawClient closes here.
        #expect(await cancelled.wait(timeout: .seconds(2)))
    }

    @Test func connectionsBeyondTheCapAreClosed() throws {
        let temp = TempDir()
        var configuration = testConfiguration(deadline: .seconds(5))
        configuration.maxConnections = 2
        let host = try startHost(temp.paths, configuration: configuration)
        defer { host.stop() }
        let held = try (0..<2).map { _ in try #require(RawClient(path: temp.paths.socket)) }
        // The held clients must stay open until the extra one has been refused, whatever the optimizer does.
        try withExtendedLifetime(held) {
            Thread.sleep(forTimeInterval: 0.1)
            let extra = try #require(RawClient(path: temp.paths.socket))
            let (bytes, eof) = extra.readAll(timeout: .seconds(1))
            #expect(bytes.isEmpty)
            #expect(eof)
        }
    }
}
