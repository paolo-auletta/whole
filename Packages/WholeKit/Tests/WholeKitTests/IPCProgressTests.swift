import Darwin
import Foundation
import Synchronization
import Testing
import WholeKit
import WholeTestSupport

/// `progress` frames: from a handler, through the server, to the client.
@Suite struct IPCProgressTests {
    /// Reports through `progress`, then answers.
    private struct ProgressHandler: IPCHandler {
        let body: @Sendable (IPCProgress) async -> IPCReply

        func respond(to method: String, params: JSONValue) async -> IPCReply {
            await respond(to: method, params: params, progress: .ignored)
        }

        func respond(to method: String, params: JSONValue, progress: IPCProgress) async -> IPCReply {
            await body(progress)
        }
    }

    @Test func progressReachesTheClientBeforeTheResult() async throws {
        let temp = TempDir()
        let handler = ProgressHandler { progress in
            for step in 1...3 {
                progress.report(.object(["step": .int(Int64(step))]))
                try? await Task.sleep(for: .milliseconds(30))
            }
            return .data(.string("done"))
        }
        let host = try startHost(temp.paths, handler: IPCRouter([("slow", handler)]))
        defer { host.stop() }

        let seen = Mutex<[JSONValue]>([])
        let client = IPCClient(paths: temp.paths, flavor: .debug)
        guard case .success(let session) = await client.connect(until: .now + .seconds(2)) else {
            Issue.record("no connection"); return
        }
        let reply = await session.request(
            "slow", params: .null, until: .now + .seconds(2), onProgress: { data in seen.withLock { $0.append(data) } })
        #expect(reply == .success(.string("done")))
        #expect(seen.withLock { $0 } == (1...3).map { .object(["step": .int($0)]) })
    }

    @Test func aClientThatDoesntReadGetsOnlyTheNewestFrame() async throws {
        let temp = TempDir()
        let reported = Gate()
        let answer = Gate()
        let padding = String(repeating: "x", count: 1_000)
        let handler = ProgressHandler { progress in
            for step in 0..<5_000 { progress.report(.object(["step": .int(Int64(step)), "pad": .string(padding)])) }
            reported.open()
            await answer.wait()
            return .data(.string("done"))
        }
        let host = try startHost(temp.paths, handler: handler)
        defer { host.stop() }

        let raw = try #require(RawClient(path: temp.paths.socket))
        try raw.send(.hello(.init(protocolVersion: IPCProtocol.version)))
        try raw.send(.request(.init(id: "r1", method: "slow")))
        await reported.wait()
        try await Task.sleep(for: .milliseconds(200))  // Let the server queue send what it can.
        // Start reading while the request still runs, so the newest frame waiting goes out; answer a little later.
        Task.detached {
            try? await Task.sleep(for: .milliseconds(300))
            answer.open()
        }
        let (frames, eof) = raw.readFrames(timeout: .seconds(3))
        #expect(eof)
        let steps = frames.compactMap { frame -> Int64? in
            guard case .progress(let progress) = frame, case .int(let step)? = progress.data?["step"] else {
                return nil
            }
            return step
        }
        // Far fewer than sent, in order, and the newest one got through.
        #expect(steps.count < 500)
        #expect(steps == steps.sorted())
        #expect(steps.last == 4_999)
        guard case .result(let result) = frames.last else { Issue.record("no result: \(frames.last as Any)"); return }
        #expect(result.data == .string("done"))
    }

    @Test func nothingFollowsAnErrorFrame() async throws {
        let temp = TempDir()
        let cancelled = Gate()
        let handler = ProgressHandler { progress in
            // Reports until cancelled, as a scan would.
            while !Task.isCancelled {
                progress.report(.object(["pad": .string(String(repeating: "x", count: 4_000))]))
                try? await Task.sleep(for: .milliseconds(1))
            }
            cancelled.open()
            return .data(.string("too late"))
        }
        let host = try startHost(temp.paths, handler: handler)
        defer { host.stop() }
        let raw = try #require(RawClient(path: temp.paths.socket))
        try raw.send(.hello(.init(protocolVersion: IPCProtocol.version)))
        try raw.send(.request(.init(id: "r1", method: "slow")))
        try await Task.sleep(for: .milliseconds(100))  // Progress backs up behind an unread socket.
        let junk = Array("{nope".utf8)
        raw.send([0, 0, 0, UInt8(junk.count)] + junk)
        #expect(await cancelled.wait(timeout: .seconds(2)))  // The handler's task is cancelled.
        let (frames, eof) = raw.readFrames(timeout: .seconds(3))
        #expect(eof)
        guard case .error(let error) = frames.last else {
            Issue.record("expected the error last, got \(frames.last as Any)")
            return
        }
        #expect(error.code == .ipcError)
        #expect(!frames.contains { if case .result = $0 { true } else { false } })
    }

    @Test func aHandlerWithoutProgressStillAnswers() async throws {
        let temp = TempDir()
        let host = try startHost(temp.paths)  // `status`, through the default that ignores progress.
        defer { host.stop() }
        let client = IPCClient(paths: temp.paths, flavor: .debug)
        guard case .success(let session) = await client.connect(until: .now + .seconds(2)) else {
            Issue.record("no connection"); return
        }
        guard case .success = await session.request("status", params: .null, until: .now + .seconds(2)) else {
            Issue.record("no answer"); return
        }
    }

    @Test func aProgressFrameWithoutDataStillDecodes() throws {
        let frame = try JSONDecoder().decode(Frame.self, from: Data(#"{"type":"progress","id":"r1"}"#.utf8))
        #expect(frame == .progress(.init(id: "r1")))
        let encoded = try FrameCodec.encode(.progress(.init(id: "r1", data: .object(["entries": .int(3)]))))
        #expect(String(decoding: encoded.dropFirst(4), as: UTF8.self).contains(#""data":{"entries":3}"#))
    }
}
