import Darwin
import Testing

@testable import WholeKit

@Suite struct BlockingSocketTests {
    /// A reply already sitting in the socket buffer is still late once the deadline has passed.
    @Test func aBufferedFrameAfterTheDeadlineTimesOut() throws {
        var fds: [Int32] = [0, 0]
        #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
        defer {
            close(fds[0])
            close(fds[1])
        }
        let frame = try FrameCodec.encode(.helloAck(.init(protocolVersion: 1, appVersion: "0.1.0", flavor: "debug")))
        #expect(frame.withUnsafeBytes { write(fds[1], $0.baseAddress, $0.count) } == frame.count)

        let socket = BlockingSocket(fd: fds[0])
        var reader = FrameReader()
        #expect(timedOut { _ = try socket.readFrame(into: &reader, until: .now - .milliseconds(1)) })
        #expect(throws: BlockingSocket.Failure.timedOut) {
            try socket.writeAll([1, 2, 3], until: .now - .milliseconds(1))
        }
        // The same frame is accepted while there is time left.
        #expect(
            try socket.readFrame(into: &reader, until: .now + .seconds(1))
                == .helloAck(
                    .init(protocolVersion: 1, appVersion: "0.1.0", flavor: "debug")))
    }

    /// Two frames that arrived in one read: the second is already complete in the reader, and is still late. Both are
    /// loaded into the reader directly (nothing on the socket), so the expired call can only take the buffered-frame
    /// path, never the socket-read path.
    @Test func aFrameAlreadyInTheReaderAfterTheDeadlineTimesOut() throws {
        var fds: [Int32] = [0, 0]
        #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
        defer {
            close(fds[0])
            close(fds[1])
        }
        let ack = Frame.helloAck(.init(protocolVersion: 1, appVersion: "0.1.0", flavor: "debug"))
        let result = Frame.result(.init(id: "r1", data: .null))
        var reader = FrameReader()
        reader.append(try FrameCodec.encode(ack) + FrameCodec.encode(result))

        let socket = BlockingSocket(fd: fds[0])
        #expect(try socket.readFrame(into: &reader, until: .now + .seconds(1)) == ack)
        #expect(timedOut { _ = try socket.readFrame(into: &reader, until: .now - .milliseconds(1)) })
    }

    /// True if `body` failed with exactly `.io(.timedOut)` (`ReadFailure` isn't `Equatable`).
    private func timedOut(_ body: () throws -> Void) -> Bool {
        do {
            try body()
            return false
        } catch let error as BlockingSocket.ReadFailure {
            if case .io(.timedOut) = error { return true }
            return false
        } catch {
            return false
        }
    }
}
