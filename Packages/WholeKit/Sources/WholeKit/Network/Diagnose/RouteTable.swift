import Darwin
import Synchronization

/// The route the routing table holds for one destination, as `route -n get` shows it. Stays inside the app.
public struct Route: Sendable, Equatable {
    /// `rtm_flags` (`RTF_UP`, `RTF_GATEWAY`, `RTF_LLINFO`, …).
    public var flags: Int32
    /// The interface the route sends through (`RTA_IFP`, else `rtm_index`), nil when the reply had none.
    public var interface: String?
    public var gateway: Gateway
    /// The address of the interface the route uses (`RTA_IFA`): the source address, nil when the reply had none.
    public var source: String?

    public enum Gateway: Sendable, Equatable {
        /// No gateway in the reply.
        case none
        /// A router's IP address (numeric).
        case address(String)
        /// A link-layer gateway (`AF_LINK`): the destination is on the link itself.
        case link
    }

    public init(flags: Int32, interface: String?, gateway: Gateway, source: String? = nil) {
        self.flags = flags
        self.interface = interface
        self.gateway = gateway
        self.source = source
    }
}

/// Reads routes from the kernel's routing table with a routing socket (`RTM_GET`), as `route -n get` does: a lookup in
/// the table, with no packet sent and no socket connected to anything, so it's never a local network operation
/// (TN3179). `LocalNetworkGuard` decides from it whether a probe may send.
public enum RouteTable {
    /// How long the kernel has to answer (it answers in microseconds).
    static let replyTimeout: Int32 = 200

    /// The route for a numeric IPv4 or IPv6 address, nil for anything else, or when there's no route or the lookup
    /// failed.
    public static func lookup(_ destination: String) -> Route? {
        guard var request = request(destination, sequence: sequence()) else { return nil }
        let socket = Darwin.socket(PF_ROUTE, SOCK_RAW, 0)
        guard socket >= 0 else { return nil }
        _ = fcntl(socket, F_SETFD, FD_CLOEXEC)
        defer { close(socket) }
        let seq = request.withUnsafeBytes { $0.load(fromByteOffset: sequenceOffset, as: Int32.self) }
        let written = request.withUnsafeMutableBytes { write(socket, $0.baseAddress, $0.count) }
        // ESRCH: no route.
        guard written == request.count else { return nil }
        let pid = getpid()
        let clock = ContinuousClock()
        let deadline = clock.now + .milliseconds(Int(replyTimeout))
        var buffer = [UInt8](repeating: 0, count: 2048)
        // Every routing message on the system reaches the socket; only the reply to this request counts.
        while clock.now < deadline {
            let left = Int32(max(clock.now.duration(to: deadline) / .milliseconds(1), 1).rounded(.up))
            var descriptor = pollfd(fd: socket, events: Int16(POLLIN), revents: 0)
            let ready = poll(&descriptor, 1, left)
            if ready < 0 && errno == EINTR { continue }
            guard ready > 0 else { return nil }
            let count = read(socket, &buffer, buffer.count)
            guard count > 0 else { return nil }
            let message = Array(buffer[0..<count])
            if let reply = parse(reply: message, pid: pid, sequence: seq) { return reply.route }
        }
        return nil
    }

    // MARK: Messages

    private static let sequenceCounter = Mutex32()

    private static func sequence() -> Int32 { sequenceCounter.next() }

    private static let headerSize = MemoryLayout<rt_msghdr>.size
    private static let sequenceOffset = MemoryLayout<rt_msghdr>.offset(of: \.rtm_seq)!

    /// An `RTM_GET` for `destination` that asks for the interface too (`RTA_IFP`, which makes the kernel add `RTA_IFA`).
    static func request(_ destination: String, sequence: Int32) -> [UInt8]? {
        guard let address = sockaddrBytes(destination) else { return nil }
        // An empty `sockaddr_dl` asks for the interface.
        var link = [UInt8](repeating: 0, count: MemoryLayout<sockaddr_dl>.size)
        link[0] = UInt8(MemoryLayout<sockaddr_dl>.size)
        link[1] = UInt8(AF_LINK)
        let body = padded(address) + padded(link)
        var header = rt_msghdr()
        header.rtm_msglen = UInt16(headerSize + body.count)
        header.rtm_version = UInt8(RTM_VERSION)
        header.rtm_type = UInt8(RTM_GET)
        header.rtm_flags = RTF_UP | RTF_HOST
        header.rtm_addrs = RTA_DST | RTA_IFP
        header.rtm_pid = getpid()
        header.rtm_seq = sequence
        return withUnsafeBytes(of: header) { Array($0) } + body
    }

    /// The kernel's reply to an `RTM_GET`: the route, nil when it answered with an error.
    struct Reply: Equatable {
        var route: Route?
    }

    /// The reply in a routing message, nil when the message isn't the reply to this process's `RTM_GET` with
    /// `sequence` (every routing message on the system reaches a routing socket).
    static func parse(reply message: [UInt8], pid: pid_t, sequence: Int32) -> Reply? {
        guard message.count >= headerSize else { return nil }
        let header = message.withUnsafeBytes { $0.loadUnaligned(as: rt_msghdr.self) }
        guard Int(header.rtm_msglen) >= headerSize, Int(header.rtm_msglen) <= message.count,
            header.rtm_version == UInt8(RTM_VERSION),
            header.rtm_type == UInt8(RTM_GET), header.rtm_pid == pid, header.rtm_seq == sequence
        else { return nil }
        guard header.rtm_errno == 0 else { return Reply(route: nil) }
        var offset = headerSize
        var gateway = Route.Gateway.none
        var interface: String?
        var source: String?
        for index in 0..<Int(RTAX_MAX) where header.rtm_addrs & (1 << index) != 0 {
            guard offset < Int(header.rtm_msglen) else { break }
            let length = Int(message[offset])
            let end = min(offset + max(length, 1), Int(header.rtm_msglen))
            let bytes = Array(message[offset..<end])
            switch Int32(index) {
            case RTAX_GATEWAY:
                if let numeric = numeric(bytes) {
                    gateway = .address(numeric)
                } else if bytes.count > 1, Int32(bytes[1]) == AF_LINK {
                    gateway = .link
                }
            case RTAX_IFP: interface = linkName(bytes)
            case RTAX_IFA: source = numeric(bytes)
            default: break
            }
            offset += roundUp(length)
        }
        if interface == nil, header.rtm_index != 0 {
            var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE) + 1)
            if if_indextoname(UInt32(header.rtm_index), &name) != nil {
                interface = String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            }
        }
        return Reply(route: Route(flags: header.rtm_flags, interface: interface, gateway: gateway, source: source))
    }

    /// Socket addresses in routing messages are padded to 4 bytes; an empty one takes 4.
    static func roundUp(_ length: Int) -> Int { length > 0 ? 1 + ((length - 1) | 3) : 4 }

    private static func padded(_ bytes: [UInt8]) -> [UInt8] {
        bytes + [UInt8](repeating: 0, count: roundUp(bytes.count) - bytes.count)
    }

    /// A `sockaddr_in` or `sockaddr_in6` for a numeric address, nil for anything else.
    static func sockaddrBytes(_ text: String) -> [UInt8]? {
        if let bytes = NetworkAddress.ipv4(text) {
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            withUnsafeMutableBytes(of: &address.sin_addr) { $0.copyBytes(from: bytes) }
            return withUnsafeBytes(of: address) { Array($0) }
        }
        if let bytes = NetworkAddress.ipv6(text) {
            var address = sockaddr_in6()
            address.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            address.sin6_family = sa_family_t(AF_INET6)
            withUnsafeMutableBytes(of: &address.sin6_addr) { $0.copyBytes(from: bytes) }
            return withUnsafeBytes(of: address) { Array($0) }
        }
        return nil
    }

    /// The numeric address in a `sockaddr_in` or `sockaddr_in6`, nil for any other family.
    static func numeric(_ bytes: [UInt8]) -> String? {
        guard bytes.count >= 2 else { return nil }
        let family = Int32(bytes[1])
        var text = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        switch family {
        case AF_INET:
            let start = MemoryLayout<sockaddr_in>.offset(of: \.sin_addr)!
            guard bytes.count >= start + 4 else { return nil }
            var address = in_addr()
            withUnsafeMutableBytes(of: &address) { $0.copyBytes(from: bytes[start..<(start + 4)]) }
            guard inet_ntop(AF_INET, &address, &text, socklen_t(text.count)) != nil else { return nil }
        case AF_INET6:
            let start = MemoryLayout<sockaddr_in6>.offset(of: \.sin6_addr)!
            guard bytes.count >= start + 16 else { return nil }
            var address = in6_addr()
            withUnsafeMutableBytes(of: &address) { $0.copyBytes(from: bytes[start..<(start + 16)]) }
            guard inet_ntop(AF_INET6, &address, &text, socklen_t(text.count)) != nil else { return nil }
        default: return nil
        }
        return String(decoding: text.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// The interface name in a `sockaddr_dl`, nil when it has none.
    static func linkName(_ bytes: [UInt8]) -> String? {
        let nameLength = MemoryLayout<sockaddr_dl>.offset(of: \.sdl_nlen)!
        let data = MemoryLayout<sockaddr_dl>.offset(of: \.sdl_data)!
        guard bytes.count > nameLength, bytes.count > 1, Int32(bytes[1]) == AF_LINK else { return nil }
        let count = Int(bytes[nameLength])
        guard count > 0, bytes.count >= data + count else { return nil }
        return String(decoding: bytes[data..<(data + count)], as: UTF8.self)
    }
}

/// A process-wide counter for routing message sequence numbers.
private final class Mutex32: Sendable {
    private let value = Atomic<Int32>(0)

    func next() -> Int32 { value.wrappingAdd(1, ordering: .relaxed).newValue }
}
