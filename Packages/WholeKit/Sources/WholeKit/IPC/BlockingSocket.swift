import Darwin
import Foundation

/// `poll`-driven I/O on a nonblocking fd against an absolute monotonic deadline. Blocks the calling thread, so it
/// runs only on the client's own threads (see `IPCClient`), never on the cooperative pool.
struct BlockingSocket {
    enum Failure: Error, Equatable {
        case timedOut
        case closed
        case system(SystemCallError)
    }

    let fd: Int32

    /// Waits until `events` are ready. Throws `.timedOut` at the deadline.
    func wait(for events: Int16, until deadline: ContinuousClock.Instant) throws(Failure) {
        while true {
            let remaining = ContinuousClock.now.duration(to: deadline)
            guard remaining > .zero else { throw .timedOut }
            let (seconds, attoseconds) = remaining.components
            let milliseconds = Int32(
                clamping: seconds * 1000 + (attoseconds + 999_999_999_999_999) / 1_000_000_000_000_000)
            var descriptor = pollfd(fd: fd, events: events, revents: 0)
            let ready = poll(&descriptor, 1, milliseconds)
            if ready > 0 { return }
            if ready < 0, errno != EINTR { throw .system(SystemCallError("poll")) }
        }
    }

    /// Throws `.timedOut` once the deadline has passed, even if the fd is ready: a reply that arrives late is late.
    func checkDeadline(_ deadline: ContinuousClock.Instant) throws(Failure) {
        guard ContinuousClock.now < deadline else { throw .timedOut }
    }

    func writeAll(_ bytes: [UInt8], until deadline: ContinuousClock.Instant) throws(Failure) {
        var offset = 0
        while offset < bytes.count {
            try checkDeadline(deadline)
            let written = bytes.withUnsafeBytes { write(fd, $0.baseAddress! + offset, $0.count - offset) }
            if written >= 0 {
                offset += written
            } else if errno == EAGAIN {
                try wait(for: Int16(POLLOUT), until: deadline)
            } else if errno != EINTR {
                throw .system(SystemCallError("write"))
            }
        }
    }

    /// Reads whatever is available, waiting for at least one byte. Throws `.closed` on EOF.
    func readSome(until deadline: ContinuousClock.Instant) throws(Failure) -> ArraySlice<UInt8> {
        var buffer = [UInt8](repeating: 0, count: 64 << 10)
        while true {
            try checkDeadline(deadline)
            let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if count > 0 { return buffer[0..<count] }
            if count == 0 { throw .closed }
            if errno == EAGAIN {
                try wait(for: Int16(POLLIN), until: deadline)
            } else if errno != EINTR {
                throw .system(SystemCallError("read"))
            }
        }
    }

    /// Reads until `reader` yields a frame.
    func readFrame(into reader: inout FrameReader, until deadline: ContinuousClock.Instant) throws(ReadFailure) -> Frame
    {
        while true {
            let next: Frame?
            do { next = try reader.nextFrame() } catch { throw .codec(error) }
            if let frame = next {
                do { try checkDeadline(deadline) } catch { throw .io(error) }
                return frame
            }
            do {
                reader.append(try readSome(until: deadline))
            } catch {
                throw .io(error)
            }
        }
    }

    enum ReadFailure: Error {
        case io(Failure)
        case codec(FrameCodec.Failure)
    }
}

/// Runs blocking work on a dedicated thread and resumes the caller when it's done, so blocking socket calls never
/// occupy a cooperative-pool thread.
func onDedicatedThread<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { continuation in
        let thread = Thread { continuation.resume(returning: body()) }
        thread.name = "dev.whole.ipc.client"
        thread.start()
    }
}
