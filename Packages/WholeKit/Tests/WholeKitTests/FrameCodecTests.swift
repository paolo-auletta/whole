import Foundation
import Testing
import WholeKit

@Suite struct FrameCodecTests {
    let hello = Frame.hello(.init(protocolVersion: 1))
    let request = Frame.request(.init(id: "a", method: "status"))

    @Test func roundTripsEveryFrameType() throws {
        let frames: [Frame] = [
            hello,
            .helloAck(.init(protocolVersion: 1, appVersion: "0.1.0", flavor: "debug")),
            request,
            .progress(.init(id: "a")),
            .result(
                .init(id: "a", data: .object(["x": .double(1.5), "y": .null, "z": .array([.int(1), .bool(true)])]))),
            .error(.init(id: nil, error: WholeError(.ipcError, "bad"))),
            .error(.init(id: "a", error: WholeError(.timeout, "slow", hint: "retry"))),
        ]
        for frame in frames {
            var reader = FrameReader()
            reader.append(try FrameCodec.encode(frame))
            #expect(try reader.nextFrame() == frame)
            #expect(reader.pendingByteCount == 0)
        }
    }

    @Test func handlesFragmentedBytes() throws {
        var reader = FrameReader()
        let bytes = try FrameCodec.encode(request)
        for byte in bytes.dropLast() {
            reader.append([byte])
            #expect(try reader.nextFrame() == nil)
        }
        reader.append([bytes.last!])
        #expect(try reader.nextFrame() == request)
    }

    @Test func handlesCoalescedFrames() throws {
        var reader = FrameReader()
        let second = try FrameCodec.encode(request)
        reader.append(try FrameCodec.encode(hello) + second.prefix(3))
        #expect(try reader.nextFrame() == hello)
        #expect(try reader.nextFrame() == nil)
        reader.append(second.dropFirst(3))
        #expect(try reader.nextFrame() == request)
    }

    @Test func rejectsZeroLength() {
        var reader = FrameReader()
        reader.append([0, 0, 0, 0])
        #expect(throws: FrameCodec.Failure.emptyFrame) { try reader.nextFrame() }
    }

    @Test func rejectsOversizedLengthBeforeThePayloadArrives() {
        var reader = FrameReader()
        let length = FrameCodec.maxPayloadBytes + 1
        // Only the header: the reader must refuse without waiting for (or allocating) 4 MiB.
        reader.append([
            UInt8(length >> 24), UInt8(length >> 16 & 0xff), UInt8(length >> 8 & 0xff), UInt8(length & 0xff),
        ])
        #expect(throws: FrameCodec.Failure.frameTooLarge(length)) { try reader.nextFrame() }
        #expect(reader.pendingByteCount == 4)
    }

    @Test func refusesToEncodeAnOversizedFrame() {
        let big = Frame.result(.init(id: "a", data: .string(String(repeating: "x", count: 100))))
        #expect(throws: FrameCodec.Failure.self) { try FrameCodec.encode(big, maxPayloadBytes: 50) }
    }

    @Test func rejectsMalformedJSONAndUnknownTypes() {
        for payload in [#"{"type":"#, #"{"type":"teleport"}"#, #"[1,2]"#, #"{"type":"request","id":"a"}"#] {
            var reader = FrameReader()
            let bytes = Array(payload.utf8)
            reader.append([0, 0, 0, UInt8(bytes.count)] + bytes)
            #expect(throws: FrameCodec.Failure.self) { try reader.nextFrame() }
        }
    }
}

@Suite struct WireFormatTests {
    private func json(_ frame: Frame) throws -> [String: Any] {
        let bytes = try FrameCodec.encode(frame)
        return try #require(try JSONSerialization.jsonObject(with: Data(bytes.dropFirst(4))) as? [String: Any])
    }

    @Test func handshakeShapeIsFrozen() throws {
        let hello = try json(.hello(.init(protocolVersion: 1)))
        #expect(Set(hello.keys) == ["type", "protocol"])
        #expect(hello["type"] as? String == "hello")
        #expect(hello["protocol"] as? Int == 1)

        let ack = try json(.helloAck(.init(protocolVersion: 1, appVersion: "0.1.0", flavor: "debug")))
        #expect(Set(ack.keys) == ["type", "protocol", "appVersion", "flavor"])
        #expect(ack["type"] as? String == "helloAck")
    }

    @Test func errorFrameHasNullIdAndOmitsMissingHint() throws {
        let error = try json(.error(.init(id: nil, error: WholeError(.ipcError, "bad"))))
        #expect(Set(error.keys) == ["type", "id", "code", "message"])
        #expect(error["id"] is NSNull)
        #expect(error["code"] as? String == "ipc-error")
    }

    @Test func decodesAFutureProtocolHelloAckWithExtraFields() throws {
        let url = try #require(
            Bundle.module.url(forResource: "helloAck-protocol2", withExtension: "bin", subdirectory: "Fixtures"))
        var reader = FrameReader()
        reader.append(Array(try Data(contentsOf: url)))
        #expect(
            try reader.nextFrame() == .helloAck(.init(protocolVersion: 2, appVersion: "2.0.0", flavor: "release")))
    }
}
