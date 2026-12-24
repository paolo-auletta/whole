import Darwin
import Foundation

/// Round trips to the internet for `whole net diagnose`: `count` ICMP echo requests, `interval` apart, then up to
/// `wait` for the last replies, 1.8 s at most. macOS lets any process send ICMP echoes through a datagram socket
/// (`socket(AF_INET, SOCK_DGRAM, IPPROTO_ICMP)`, as `/sbin/ping` does without root), so nothing is spawned. Its replies
/// arrive with their IP header, and other processes' echoes can reach the socket too, so a reply counts only from the
/// target, with this probe's identifier, a sequence number it sent and its random cookie in the payload.
///
/// **Never to the local network.** Sending to an address on a local network (the router) is a local network
/// operation: macOS would ask the user for Local Network access (TN3179, docs/research/NETWORK-DIAGNOSE.md). So the
/// only target is the internet one, the caller sends only when `LocalNetworkGuard` allows it (its address and its
/// route through a router), and every echo first asks `mayStillSend` whether the route is still the one approved.
///
/// The internet target is fixed and documented (docs/CLI.md): Cloudflare's public resolver, `1.1.1.1`, which answers
/// ICMP from anycast servers close to most networks. A network that blocks ICMP shows as 100% loss there while
/// everything else works.
public enum LatencyProbe {
    public static let internetTarget = "1.1.1.1"
    public static let count = 5
    public static let interval: Duration = .milliseconds(200)
    /// How long after the last echo its reply may come.
    public static let wait: Duration = .seconds(1)

    public struct Calls: Sendable {
        /// The round trip of each echo sent to an IPv4 address, in sequence order, in milliseconds, nil for one that
        /// got no reply; echoes that couldn't be sent (no route) aren't in it. Nil when no socket could be opened.
        /// It returns early, with what it has, once `stop` is true (nobody waits for it anymore), and stops sending
        /// once `mayStillSend`, asked before each echo, says no (the route changed).
        public var echo:
            @Sendable (_ target: String, _ stop: @Sendable () -> Bool, _ mayStillSend: @Sendable () -> Bool) ->
                [Double?]?

        public init(
            echo:
                @escaping @Sendable (
                    _ target: String, _ stop: @Sendable () -> Bool, _ mayStillSend: @Sendable () -> Bool
                ) -> [Double?]?
        ) {
            self.echo = echo
        }

        public static let live = Calls(echo: { target, stop, mayStillSend in
            EchoSocket.open(target).flatMap { socket in
                defer { socket.close() }
                return ping(socket, stop: stop, mayStillSend: mayStillSend)
            }
        })
    }

    /// An ICMP datagram socket connected to one IPv4 target, as `ping` uses it; injectable for tests.
    struct EchoSocket {
        /// Sends one packet to the target; false when it couldn't.
        var send: ([UInt8]) -> Bool
        /// Waits up to the given milliseconds for a packet: true when one is there, false on timeout, nil on an error.
        var poll: (Int32) -> Bool?
        /// The next waiting packet, if it came from the target (`fromTarget`), or nil when none is left.
        var receive: () -> (packet: [UInt8], fromTarget: Bool)?
        var close: () -> Void = {}

        /// A non-blocking `socket(AF_INET, SOCK_DGRAM, IPPROTO_ICMP)` for an IPv4 literal, nil otherwise.
        static func open(_ target: String) -> EchoSocket? {
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            guard inet_pton(AF_INET, target, &address.sin_addr) == 1 else { return nil }
            let socket = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_ICMP)
            guard socket >= 0 else { return nil }
            _ = fcntl(socket, F_SETFD, FD_CLOEXEC)
            guard fcntl(socket, F_SETFL, O_NONBLOCK) == 0 else {
                Darwin.close(socket)
                return nil
            }
            let destination = address
            return EchoSocket(
                send: { packet in
                    var to = destination
                    let sent = withUnsafePointer(to: &to) { pointer in
                        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                            sendto(socket, packet, packet.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                        }
                    }
                    return sent == packet.count
                },
                poll: { milliseconds in
                    var descriptor = pollfd(fd: socket, events: Int16(POLLIN), revents: 0)
                    let ready = Darwin.poll(&descriptor, 1, milliseconds)
                    if ready < 0 { return errno == EINTR ? false : nil }
                    if ready == 0 { return false }
                    if descriptor.revents & Int16(POLLIN) != 0 { return true }
                    if descriptor.revents & Int16(POLLERR | POLLHUP | POLLNVAL) != 0 { return nil }
                    return false
                },
                receive: {
                    var buffer = [UInt8](repeating: 0, count: 1500)
                    var from = sockaddr_in()
                    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
                    let received = withUnsafeMutablePointer(to: &from) { pointer in
                        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                            recvfrom(socket, &buffer, buffer.count, 0, $0, &length)
                        }
                    }
                    guard received > 0 else { return nil }
                    return (Array(buffer[0..<received]), from.sin_addr.s_addr == destination.sin_addr.s_addr)
                },
                close: { Darwin.close(socket) })
        }
    }

    /// The probe's figures from its round trips (one per echo sent, nil for none back).
    public static func probe(target: String, roundTrips: [Double?]) -> NetworkDiagnosis.Probe {
        let replies = roundTrips.compactMap { $0 }
        let sorted = replies.sorted()
        func tenth(_ value: Double) -> Double { (value * 10).rounded() / 10 }
        let median: Double? =
            sorted.isEmpty
            ? nil
            : sorted.count % 2 == 1
                ? sorted[sorted.count / 2] : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
        let jitter: Double? =
            replies.count < 2
            ? nil : zip(replies, replies.dropFirst()).map { abs($1 - $0) }.reduce(0, +) / Double(replies.count - 1)
        return NetworkDiagnosis.Probe(
            target: target, sent: roundTrips.count, received: replies.count,
            lossPercent: roundTrips.isEmpty
                ? nil : tenth(Double(roundTrips.count - replies.count) * 100 / Double(roundTrips.count)),
            minMs: sorted.first.map(tenth), medianMs: median.map(tenth), maxMs: sorted.last.map(tenth),
            jitterMs: jitter.map(tenth))
    }

    // MARK: ICMP

    /// An ICMP echo request: type 8, code 0, checksum, identifier, sequence, payload.
    static func request(identifier: UInt16, sequence: UInt16, payload: [UInt8]) -> [UInt8] {
        var packet: [UInt8] = [8, 0, 0, 0, UInt8(identifier >> 8), UInt8(identifier & 0xFF)]
        packet += [UInt8(sequence >> 8), UInt8(sequence & 0xFF)] + payload
        let sum = checksum(packet)
        packet[2] = UInt8(sum >> 8)
        packet[3] = UInt8(sum & 0xFF)
        return packet
    }

    /// The internet checksum (RFC 1071).
    static func checksum(_ bytes: [UInt8]) -> UInt16 {
        var sum: UInt32 = 0
        var index = 0
        while index + 1 < bytes.count {
            sum += UInt32(bytes[index]) << 8 | UInt32(bytes[index + 1])
            index += 2
        }
        if index < bytes.count { sum += UInt32(bytes[index]) << 8 }
        while sum >> 16 != 0 { sum = (sum & 0xFFFF) + (sum >> 16) }
        return ~UInt16(sum)
    }

    /// The sequence number of an echo reply with this identifier and payload, nil for anything else. The packet may
    /// start with its IPv4 header (macOS delivers it on datagram ICMP sockets) or with the ICMP header.
    static func sequence(ofReply packet: [UInt8], identifier: UInt16, payload: [UInt8]) -> UInt16? {
        var start = 0
        if let first = packet.first, first >> 4 == 4 {
            start = Int(first & 0x0F) * 4
            guard start >= 20 else { return nil }
        }
        let icmp = packet.dropFirst(start)
        guard icmp.count >= 8 + payload.count else { return nil }
        let bytes = Array(icmp)
        guard bytes[0] == 0, bytes[1] == 0, UInt16(bytes[4]) << 8 | UInt16(bytes[5]) == identifier,
            Array(bytes[8..<(8 + payload.count)]) == payload
        else { return nil }
        return UInt16(bytes[6]) << 8 | UInt16(bytes[7])
    }

    /// Sends `count` echoes through `socket` and collects the replies. Blocks for at most
    /// `interval * (count - 1) + wait`, checking the deadline and `stop` between packets, also while it drains a socket
    /// that keeps receiving (other processes' echoes reach it too; it leaves the drain when the next echo is due), and
    /// returns early once `stop` is true. Before each echo it asks `mayStillSend`; once that says no, it sends nothing
    /// more and returns.
    static func ping(
        _ socket: EchoSocket, count: Int = count, interval: Duration = interval, wait: Duration = wait,
        stop: () -> Bool = { false }, mayStillSend: () -> Bool = { true }
    ) -> [Double?] {
        let identifier = UInt16.random(in: 1...UInt16.max)
        let payload = (0..<16).map { _ in UInt8.random(in: 0...255) }
        let clock = ContinuousClock()
        let start = clock.now
        let deadline = start + interval * (count - 1) + wait
        var sentAt: [ContinuousClock.Instant?] = Array(repeating: nil, count: count)
        var roundTrips: [Double?] = Array(repeating: nil, count: count)
        var next = 0

        outer: while !stop() {
            let now = clock.now
            guard now < deadline else { break }
            if next < count, now >= start + interval * next {
                guard mayStillSend(), !stop(), clock.now < deadline else { break }
                if socket.send(request(identifier: identifier, sequence: UInt16(next), payload: payload)) {
                    sentAt[next] = clock.now
                }
                next += 1
                continue
            }
            let waiting = (0..<next).contains { sentAt[$0] != nil && roundTrips[$0] == nil }
            if next == count, !waiting { break }
            let until = next < count ? min(start + interval * next, deadline) : deadline
            // At most 100 ms per wait, so `stop` is seen soon even when nothing arrives.
            let milliseconds = Int32(min(max(now.duration(to: until) / .milliseconds(1), 1), 100).rounded(.up))
            guard let ready = socket.poll(milliseconds) else { break }
            guard ready else { continue }
            while let (packet, fromTarget) = socket.receive() {
                let arrived = clock.now
                if fromTarget,
                    let sequence = Self.sequence(ofReply: packet, identifier: identifier, payload: payload),
                    Int(sequence) < next, let sent = sentAt[Int(sequence)], roundTrips[Int(sequence)] == nil
                {
                    roundTrips[Int(sequence)] = sent.duration(to: arrived) / .milliseconds(1)
                }
                // A socket that keeps receiving can't hold the probe past its deadline, or past a stop, and the next
                // echo goes out when it's due.
                if arrived >= deadline || stop() { break outer }
                if next < count, arrived >= start + interval * next { break }
            }
        }
        return (0..<count).compactMap { index -> Double?? in sentAt[index] == nil ? nil : .some(roundTrips[index]) }
    }
}
