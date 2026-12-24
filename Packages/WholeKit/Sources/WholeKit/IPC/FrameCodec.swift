import Foundation

/// Frames on the wire: a 4-byte big-endian length, then that many bytes of UTF-8 JSON.
public enum FrameCodec {
    /// Largest payload either side accepts. Checked before anything is allocated.
    public static let maxPayloadBytes = 4 << 20

    public enum Failure: Error, Equatable, Sendable {
        case emptyFrame
        case frameTooLarge(Int)
        case malformed(String)
    }

    public static func encode(_ frame: Frame, maxPayloadBytes: Int = maxPayloadBytes) throws -> [UInt8] {
        let payload = try WholeJSON.makeEncoder().encode(frame)
        guard payload.count <= maxPayloadBytes else { throw Failure.frameTooLarge(payload.count) }
        let length = UInt32(payload.count)
        return [UInt8(length >> 24), UInt8(length >> 16 & 0xff), UInt8(length >> 8 & 0xff), UInt8(length & 0xff)]
            + payload
    }

    public static func decode(_ payload: some Collection<UInt8>) throws -> Frame {
        do {
            return try WholeJSON.makeDecoder().decode(Frame.self, from: Data(payload))
        } catch {
            throw Failure.malformed(String(describing: error))
        }
    }
}

/// Reassembles frames from a byte stream that may arrive fragmented or coalesced.
public struct FrameReader: Sendable {
    private var buffer: [UInt8] = []
    private var offset = 0
    private let maxPayloadBytes: Int

    public init(maxPayloadBytes: Int = FrameCodec.maxPayloadBytes) {
        self.maxPayloadBytes = maxPayloadBytes
    }

    /// Bytes received but not yet returned as a frame.
    public var pendingByteCount: Int { buffer.count - offset }

    public mutating func append(_ bytes: some Collection<UInt8>) {
        buffer.append(contentsOf: bytes)
    }

    /// The next complete payload, or nil if more bytes are needed. Throws on a zero or oversized length, before the
    /// payload is buffered.
    public mutating func nextPayload() throws(FrameCodec.Failure) -> [UInt8]? {
        guard pendingByteCount >= 4 else { return nil }
        let length = buffer[offset..<offset + 4].reduce(0) { $0 << 8 | Int($1) }
        guard length > 0 else { throw .emptyFrame }
        guard length <= maxPayloadBytes else { throw .frameTooLarge(length) }
        guard pendingByteCount >= 4 + length else { return nil }
        let payload = Array(buffer[offset + 4..<offset + 4 + length])
        offset += 4 + length
        if offset == buffer.count {
            buffer.removeAll(keepingCapacity: true)
            offset = 0
        } else if offset > 64 << 10 {
            buffer.removeFirst(offset)
            offset = 0
        }
        return payload
    }

    public mutating func nextFrame() throws(FrameCodec.Failure) -> Frame? {
        guard let payload = try nextPayload() else { return nil }
        do { return try FrameCodec.decode(payload) } catch let failure as FrameCodec.Failure {
            throw failure
        } catch {
            throw .malformed(String(describing: error))
        }
    }
}
