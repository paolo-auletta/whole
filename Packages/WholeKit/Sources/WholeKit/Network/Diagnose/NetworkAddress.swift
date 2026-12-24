import Darwin

/// What an address is, for `whole net diagnose`: whether sending to it is a local network operation (which makes macOS
/// ask for Local Network access), and whether it may be shown. Pure: it decides from the address, the interfaces'
/// addresses and the routing table's answer (`LocalNetworkGuard`), and never sends anything.
///
/// Every decision starts from `normalized(_:)`, so an address that embeds an IPv4 address (`::ffff:192.168.1.53`) is
/// judged, and sent to, as that IPv4 address.
public enum NetworkAddress {
    /// The kind of an IPv4 address, as `connection.ipv4AddressKind` and `routerKind` report it.
    public enum IPv4Kind: String, Sendable, Equatable {
        /// RFC 1918: `10/8`, `172.16/12`, `192.168/16`. Shown.
        case `private`
        /// `169.254/16`, self-assigned when DHCP gave nothing. Shown.
        case linkLocal
        /// `100.64/10`, carrier-grade NAT (RFC 6598): the ISP's, not the home network's. Not shown.
        case carrierNAT
        /// Globally routable: it identifies the Mac on the internet. Not shown.
        case `public`
        /// Loopback, multicast, the rest of the IANA special-purpose registry (documentation, benchmarking
        /// `198.18/15`, reserved `240/4`, …), or unparseable. Not shown.
        case other

        /// Whether the address may cross IPC: only addresses that mean something on the local network alone.
        public var shown: Bool { self == .private || self == .linkLocal }
    }

    /// The kind of a DNS server, as `dns.servers[].kind` reports it (never its address).
    public enum ServerKind: String, Sendable, Equatable {
        /// On a local network (the router, usually): never sent to, since that would ask for Local Network access.
        case local
        /// The Mac itself (a local resolver or a VPN's DNS proxy).
        case loopback
        /// A private address that isn't on a local network: reached through a router or a VPN's tunnel.
        case `private`
        /// Globally routable (the ISP's resolver, or a public one).
        case `public`
        /// Special-purpose space (`198.18/15`, reserved, documentation), or an address Whole doesn't send to (not
        /// numeric, IPv4-compatible IPv6).
        case other
    }

    /// The four bytes of an IPv4 literal, nil for anything else.
    static func ipv4(_ text: String) -> [UInt8]? {
        var address = in_addr()
        guard inet_pton(AF_INET, text, &address) == 1 else { return nil }
        return withUnsafeBytes(of: address) { Array($0) }
    }

    /// The sixteen bytes of an IPv6 literal (a `%scope` suffix ignored), nil for anything else.
    static func ipv6(_ text: String) -> [UInt8]? {
        let bare = text.split(separator: "%", maxSplits: 1).first.map(String.init) ?? text
        var address = in6_addr()
        guard inet_pton(AF_INET6, bare, &address) == 1 else { return nil }
        return withUnsafeBytes(of: address) { Array($0) }
    }

    /// The address to judge and to send to. An IPv4-mapped IPv6 address (`::ffff:0:0/96`) is its IPv4 address, in
    /// dotted form: that's where a socket sends it. Nil, so nothing is sent, for what isn't a numeric address, the
    /// unspecified addresses, and an IPv4-compatible IPv6 address (`::/96`, deprecated by RFC 4291), which no stack is
    /// meant to send to. Everything else comes back as it was (a NAT64 address stays IPv6: it's reached through the
    /// NAT64 gateway, and `isLocal` judges its embedded IPv4 address as well).
    public static func normalized(_ text: String) -> String? {
        if let bytes = ipv4(text) { return bytes == [0, 0, 0, 0] ? nil : text }
        guard let bytes = ipv6(text) else { return nil }
        let zeros = [UInt8](repeating: 0, count: 10)
        if Array(bytes[0..<10]) == zeros && bytes[10] == 0xFF && bytes[11] == 0xFF {
            let v4 = Array(bytes[12..<16])
            return v4 == [0, 0, 0, 0] ? nil : v4.map(String.init).joined(separator: ".")
        }
        if Array(bytes[0..<12]) == zeros + [0, 0] {
            // `::1` is loopback; `::` and `::a.b.c.d` aren't sent to.
            return bytes == loopback6 ? text : nil
        }
        return text
    }

    private static let loopback6 = [UInt8](repeating: 0, count: 15) + [1]

    /// The IPv4 address inside a NAT64 address of the well-known prefix (`64:ff9b::/96`, RFC 6052), nil otherwise.
    static func nat64(_ bytes: [UInt8]) -> [UInt8]? {
        let prefix: [UInt8] = [0x00, 0x64, 0xFF, 0x9B] + [UInt8](repeating: 0, count: 8)
        return Array(bytes[0..<12]) == prefix ? Array(bytes[12..<16]) : nil
    }

    /// The IANA IPv4 special-purpose registry's blocks that aren't private, link-local, carrier NAT or loopback:
    /// `0/8`, `192.0.0/24`, `192.0.2/24`, `192.31.196/24`, `192.52.193/24`, `192.88.99/24`, `192.175.48/24`,
    /// `198.18/15`, `198.51.100/24`, `203.0.113/24`, multicast `224/4`, reserved `240/4` and broadcast.
    private static let specialPurpose: [(prefix: [UInt8], bits: Int)] = [
        ([0], 8), ([192, 0, 0], 24), ([192, 0, 2], 24), ([192, 31, 196], 24), ([192, 52, 193], 24),
        ([192, 88, 99], 24), ([192, 175, 48], 24), ([198, 18], 15), ([198, 51, 100], 24), ([203, 0, 113], 24),
        ([224], 3),
    ]

    static func ipv4Kind(bytes: [UInt8]) -> IPv4Kind {
        switch (bytes[0], bytes[1]) {
        case (10, _), (172, 16...31), (192, 168): return .private
        case (169, 254): return .linkLocal
        case (100, 64...127): return .carrierNAT
        case (127, _): return .other
        default: break
        }
        let special = specialPurpose.contains { block in matches(bytes, block.prefix, bits: block.bits) }
        return special ? .other : .public
    }

    public static func ipv4Kind(_ text: String) -> IPv4Kind {
        guard let bytes = ipv4(text) else { return .other }
        return ipv4Kind(bytes: bytes)
    }

    /// Whether the first `bits` of `bytes` are those of `prefix`.
    private static func matches(_ bytes: [UInt8], _ prefix: [UInt8], bits: Int) -> Bool {
        for bit in stride(from: 0, to: bits, by: 8) {
            let width = min(8, bits - bit)
            let mask = UInt8(truncatingIfNeeded: 0xFF << (8 - width))
            if bytes[bit / 8] & mask != prefix[bit / 8] & mask { return false }
        }
        return true
    }

    /// Whether `text` is a loopback address (`127/8`, `::1`), after `normalized(_:)`.
    static func isLoopback(_ text: String) -> Bool {
        guard let address = normalized(text) else { return false }
        if let bytes = ipv4(address) { return bytes[0] == 127 }
        return ipv6(address) == loopback6
    }

    /// Whether sending to `text` is a local network operation in macOS's sense (TN3179), judged from the address alone:
    /// the address (after `normalized(_:)`) is on an IP network of a broadcast-capable interface (Wi-Fi, Ethernet; not
    /// a VPN's tunnel or loopback), so traffic goes to it directly, not through a router; or it's link-local,
    /// multicast, broadcast or `0/8`; or it's a NAT64 address whose IPv4 address is any of those. With the interfaces
    /// unreadable (`nil`) every address but loopback counts as local, and so does anything `normalized(_:)` refuses:
    /// when in doubt, nothing is sent. `LocalNetworkGuard` adds the routing table's answer before anything is sent.
    public static func isLocal(_ text: String, interfaces: [InterfaceAddress]?) -> Bool {
        guard let address = normalized(text) else { return true }
        if let bytes = ipv4(address) { return isLocalIPv4(bytes, interfaces: interfaces) }
        if let bytes = ipv6(address) {
            // fe80::/10, ff00::/8.
            if bytes[0] == 0xFE && bytes[1] & 0xC0 == 0x80 || bytes[0] == 0xFF { return true }
            if bytes == loopback6 { return false }
            if let embedded = nat64(bytes), isLocalIPv4(embedded, interfaces: interfaces) { return true }
            guard let interfaces else { return true }
            return interfaces.contains { onLink(bytes, of: $0, family: AF_INET6) }
        }
        return true
    }

    private static func isLocalIPv4(_ bytes: [UInt8], interfaces: [InterfaceAddress]?) -> Bool {
        // This network, link-local, multicast, broadcast.
        if bytes[0] == 0 || bytes[0] == 169 && bytes[1] == 254 || bytes[0] >= 224 { return true }
        if bytes[0] == 127 { return false }
        guard let interfaces else { return true }
        return interfaces.contains { onLink(bytes, of: $0, family: AF_INET) }
    }

    /// Whether `bytes` are on the network of an interface address that's up and broadcast-capable. A missing netmask
    /// counts as a wide one (`/16`, `/48`), so a doubt makes more addresses local, never fewer.
    private static func onLink(_ bytes: [UInt8], of entry: InterfaceAddress, family: Int32) -> Bool {
        let flags = Int32(bitPattern: entry.flags)
        guard entry.family == family, flags & IFF_UP != 0, flags & IFF_BROADCAST != 0,
            flags & (IFF_POINTOPOINT | IFF_LOOPBACK) == 0,
            let own = family == AF_INET ? ipv4(entry.address) : ipv6(entry.address)
        else { return false }
        let prefix = min(entry.prefixLength ?? (family == AF_INET ? 16 : 48), own.count * 8)
        return matches(bytes, own, bits: prefix)
    }

    /// What a DNS server is, from its address and the interfaces'.
    public static func serverKind(_ text: String, interfaces: [InterfaceAddress]?) -> ServerKind {
        guard let address = normalized(text) else { return .other }
        if isLocal(address, interfaces: interfaces) { return .local }
        if isLoopback(address) { return .loopback }
        func kind(_ bytes: [UInt8]) -> ServerKind {
            switch ipv4Kind(bytes: bytes) {
            case .public: .public
            case .private, .carrierNAT: .private
            case .linkLocal: .local
            case .other: .other
            }
        }
        if let bytes = ipv4(address) { return kind(bytes) }
        if let bytes = ipv6(address), let embedded = nat64(bytes) { return kind(embedded) }
        return ConnectionSensor.isGlobalIPv6(address) ? .public : .private
    }
}

/// Decides whether a probe may send to an address without it being a local network operation (TN3179), from the
/// address (`NetworkAddress.isLocal`) and the route the routing table holds for it (`RouteTable`), read without
/// sending anything. The rule is the kernel's (XNU `necp.c`, `IS_NECP_DEST_IN_LOCAL_NETWORKS`): a destination is on a
/// local network when its route has no gateway and goes out an interface that isn't point-to-point. So a host route
/// straight out of Ethernet (`route add -host 1.1.1.1 -interface en0`) is local even though `1.1.1.1` isn't on
/// Ethernet's network. It fails closed: no route, a route that isn't usable, or an interface it can't place means
/// nothing is sent. A probe checks the route again right before each packet (`stillHolds`), so a route that changed
/// since stops it. That check is passive and takes about 10 µs, but it can't be atomic with the send: a route that
/// flips to on-link in those microseconds gets one packet, and macOS then shows its Local Network alert once
/// (nothing is exposed: the packet is an ICMP echo to 1.1.1.1). docs/research/NETWORK-DIAGNOSE.md, "Residual race".
public enum LocalNetworkGuard {
    public enum Verdict: Sendable, Equatable {
        /// The route goes through a router (or a point-to-point tunnel, or loopback for a loopback address).
        case allowed
        /// Why nothing may be sent: `NetworkDiagnosis.Skip`'s `localNetworkPrivacy`, `routeUnknown` or
        /// `unsupportedAddress`.
        case refused(String)
    }

    /// The route flags the verdict depends on: a route whose interface, gateway or these flags changed must be judged
    /// again. (Others, like `RTF_WASCLONED`, change as the kernel uses a route.)
    static let decisiveFlags: Int32 =
        RTF_UP | RTF_GATEWAY | RTF_REJECT | RTF_BLACKHOLE | RTF_LLINFO | RTF_LOCAL | RTF_BROADCAST | RTF_MULTICAST
        | RTF_CLONING

    public static func verdict(_ destination: String, route: Route?, interfaces: [InterfaceAddress]?) -> Verdict {
        guard let address = NetworkAddress.normalized(destination) else {
            return .refused(NetworkDiagnosis.Skip.unsupportedAddress)
        }
        if NetworkAddress.isLocal(address, interfaces: interfaces) {
            return .refused(NetworkDiagnosis.Skip.localNetworkPrivacy)
        }
        let unknown = Verdict.refused(NetworkDiagnosis.Skip.routeUnknown)
        guard let route, let interfaces, let name = route.interface,
            route.flags & RTF_UP != 0, route.flags & (RTF_REJECT | RTF_BLACKHOLE) == 0,
            let interfaceFlags = flags(of: name, in: interfaces)
        else { return unknown }
        if NetworkAddress.isLoopback(address) { return interfaceFlags & IFF_LOOPBACK != 0 ? .allowed : unknown }
        // A route to one of the Mac's own addresses, or a broadcast, multicast or link-layer route.
        let local = Verdict.refused(NetworkDiagnosis.Skip.localNetworkPrivacy)
        if interfaceFlags & IFF_LOOPBACK != 0
            || route.flags & (RTF_LLINFO | RTF_LOCAL | RTF_BROADCAST | RTF_MULTICAST) != 0
        {
            return local
        }
        if route.flags & RTF_GATEWAY != 0 {
            guard case .address = route.gateway else { return local }
            return .allowed
        }
        // No gateway: on the link, unless the link is a point-to-point tunnel (every interface owning the route's
        // source address must be point-to-point, so an alias shared with a broadcast interface is refused).
        let pointToPoint = { (flags: Int32) in flags & IFF_POINTOPOINT != 0 && flags & IFF_BROADCAST == 0 }
        guard pointToPoint(interfaceFlags), let source = route.source else { return local }
        let owners = interfaces.filter { $0.address == source }
        guard !owners.isEmpty, owners.allSatisfy({ pointToPoint(Int32(bitPattern: $0.flags)) }) else { return local }
        return .allowed
    }

    /// Whether the route read now for `destination` is the one approved: same interface, gateway, source address and
    /// decisive flags, and still allowed by `verdict` against the same interfaces (so a route with no gateway still
    /// goes out a point-to-point tunnel that owns its source address, as the first verdict checked).
    public static func stillHolds(
        _ destination: String, approved: Route, now: Route?, interfaces: [InterfaceAddress]?
    ) -> Bool {
        guard let now else { return false }
        return now.interface == approved.interface && now.gateway == approved.gateway && now.source == approved.source
            && now.flags & decisiveFlags == approved.flags & decisiveFlags
            && verdict(destination, route: now, interfaces: interfaces) == .allowed
    }

    /// An interface's flags, nil when no address of it was read. One interface has the same flags on every address.
    private static func flags(of name: String, in interfaces: [InterfaceAddress]) -> Int32? {
        interfaces.first { $0.interface == name }.map { Int32(bitPattern: $0.flags) }
    }
}
