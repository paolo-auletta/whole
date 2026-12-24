import Darwin
import Dispatch
import Foundation
import Network
import Synchronization
import SystemConfiguration

/// The kind of a network interface, as the Network framework names it.
public enum LinkKind: String, Sendable, Equatable {
    case wifi, ethernet, cellular, loopback, other
}

/// What `NWPathMonitor` says about the path to the internet now.
public struct PathReading: Sendable, Equatable {
    /// Whether the internet is reachable (`.satisfied`).
    public var satisfied: Bool
    public var expensive: Bool
    public var constrained: Bool
    /// The usable interfaces, the one macOS prefers first.
    public var interfaces: [Interface]

    public struct Interface: Sendable, Equatable {
        public var name: String
        public var kind: LinkKind

        public init(name: String, kind: LinkKind) {
            self.name = name
            self.kind = kind
        }
    }

    public init(satisfied: Bool, expensive: Bool, constrained: Bool, interfaces: [Interface]) {
        self.satisfied = satisfied
        self.expensive = expensive
        self.constrained = constrained
        self.interfaces = interfaces
    }
}

/// What the SystemConfiguration dynamic store holds about routing and DNS (`scutil`'s `State:/Network/…` keys).
public struct StoreReading: Sendable, Equatable {
    /// The interface of the IPv4 default route (`State:/Network/Global/IPv4` `PrimaryInterface`).
    public var primaryInterface: String?
    /// The IPv4 router of each interface that has one (`State:/Network/Service/*/IPv4` `Router`).
    public var routers: [String: String]
    /// The system's DNS servers, in order (`State:/Network/Global/DNS` `ServerAddresses`), nil when there are none.
    public var dnsServers: [String]?

    public init(primaryInterface: String?, routers: [String: String], dnsServers: [String]?) {
        self.primaryInterface = primaryInterface
        self.routers = routers
        self.dnsServers = dnsServers
    }
}

/// One address of one interface (`getifaddrs`).
public struct InterfaceAddress: Sendable, Equatable {
    public var interface: String
    /// `ifa_flags` (`IFF_UP`, `IFF_POINTOPOINT`, …).
    public var flags: UInt32
    /// `AF_INET` or `AF_INET6`.
    public var family: Int32
    /// Numeric, IPv6 with its `%scope` when link-local. Stays inside the app: only `NetworkAddress` decides what of it
    /// may be shown.
    public var address: String
    /// The netmask's length in bits, nil when there's none.
    public var prefixLength: Int?

    public init(interface: String, flags: UInt32, family: Int32, address: String, prefixLength: Int? = nil) {
        self.interface = interface
        self.flags = flags
        self.family = family
        self.address = address
        self.prefixLength = prefixLength
    }
}

/// The connection's reads for one diagnosis, each read on its own (`NetworkDiagnoser`), each nil when it couldn't be
/// read. The reply's interface, router and VPN all come from this one set, so they can't disagree.
public struct ConnectionReading: Sendable, Equatable {
    public var path: PathReading?
    public var store: StoreReading?
    public var addresses: [InterfaceAddress]?
    public var proxy: NetworkDiagnosis.Proxy?
    /// The routing table's route to `LatencyProbe.internetTarget` (`RouteTable`): the interface it goes out of. Stays
    /// inside the app.
    public var internetRoute: Route?

    public init(
        path: PathReading?, store: StoreReading?, addresses: [InterfaceAddress]?, proxy: NetworkDiagnosis.Proxy?,
        internetRoute: Route? = nil
    ) {
        self.path = path
        self.store = store
        self.addresses = addresses
        self.proxy = proxy
        self.internetRoute = internetRoute
    }
}

/// The connection's facts for `whole net diagnose`: which interface reaches the internet and how, its addresses and
/// router, whether a VPN or proxy is on. All of it is local state, read without a packet sent and without a prompt
/// (docs/research/NETWORK-DIAGNOSE.md): `NWPathMonitor`'s first update, the dynamic store, `getifaddrs`,
/// `CFNetworkCopySystemProxySettings` and a routing table lookup (`RouteTable`), about 20 ms together. Addresses stay inside the app: the
/// reply shows an IPv4 address only when it's private or link-local (`NetworkAddress.IPv4Kind.shown`).
public enum ConnectionSensor {
    /// The reads, injectable for tests. Each blocks briefly; each runs through its own `BlockingReader`, so one that
    /// stalls nulls only its own part of the reply.
    public struct Calls: Sendable {
        public var path: @Sendable () -> PathReading?
        public var store: @Sendable () -> StoreReading?
        public var addresses: @Sendable () -> [InterfaceAddress]?
        public var proxy: @Sendable () -> NetworkDiagnosis.Proxy?
        /// The routing table's route to a numeric address (`RouteTable.lookup`): read, never sent to.
        public var route: @Sendable (_ destination: String) -> Route?

        public init(
            path: @escaping @Sendable () -> PathReading?, store: @escaping @Sendable () -> StoreReading?,
            addresses: @escaping @Sendable () -> [InterfaceAddress]?,
            proxy: @escaping @Sendable () -> NetworkDiagnosis.Proxy?,
            route: @escaping @Sendable (_ destination: String) -> Route? = { _ in nil }
        ) {
            self.path = path
            self.store = store
            self.addresses = addresses
            self.proxy = proxy
            self.route = route
        }

        public static let live = Calls(
            path: { currentPath() }, store: readStore, addresses: readAddresses, proxy: readProxy,
            route: RouteTable.lookup)
    }

    /// How long `NWPathMonitor` has to deliver its first path (it comes in about a millisecond).
    public static let pathTimeout: Duration = .seconds(1)

    /// The interface that carries the Mac's traffic to the internet: the first usable Wi-Fi, Ethernet or cellular
    /// interface macOS prefers (so a VPN's tunnel gives the interface it rides). When the path couldn't be read, the
    /// default route's interface, but only when the interfaces show it's broadcast-capable (a Wi-Fi or Ethernet port,
    /// never a VPN's point-to-point tunnel); with the interfaces unreadable too, nil.
    public static func physicalInterface(_ reading: ConnectionReading) -> PathReading.Interface? {
        let physical: Set<LinkKind> = [.wifi, .ethernet, .cellular]
        if let path = reading.path {
            return path.interfaces.first { physical.contains($0.kind) }
        }
        guard let name = reading.store?.primaryInterface, let addresses = reading.addresses,
            addresses.contains(where: { entry in
                let flags = Int32(bitPattern: entry.flags)
                return entry.interface == name && flags & IFF_UP != 0 && flags & IFF_BROADCAST != 0
                    && flags & (IFF_POINTOPOINT | IFF_LOOPBACK) == 0
            })
        else { return nil }
        return PathReading.Interface(name: name, kind: .other)
    }

    /// The physical interface's IPv4 router. Nil without one, or when it isn't an IPv4 address. Stays inside the app:
    /// the reply shows it only when it's private or link-local.
    static func router(_ reading: ConnectionReading) -> String? {
        guard let name = physicalInterface(reading)?.name, let store = reading.store else { return nil }
        guard let router = store.routers[name], isIPv4(router) else { return nil }
        return router
    }

    public static func connection(_ reading: ConnectionReading) -> NetworkDiagnosis.Connection? {
        guard reading.path != nil || reading.store != nil || reading.addresses != nil else { return nil }
        let physical = physicalInterface(reading)
        let own = (reading.addresses ?? []).filter { $0.interface == physical?.name }
        let ipv4 = own.first { $0.family == AF_INET }?.address
        let ipv4Kind = ipv4.map(NetworkAddress.ipv4Kind)
        let router = router(reading)
        let routerKind = router.map(NetworkAddress.ipv4Kind)
        return NetworkDiagnosis.Connection(
            type: physical.map { $0.kind == .loopback ? LinkKind.other.rawValue : $0.kind.rawValue },
            interface: physical?.name,
            online: reading.path?.satisfied,
            expensive: reading.path?.expensive,
            lowDataMode: reading.path?.constrained,
            ipv4Address: ipv4Kind?.shown == true ? ipv4 : nil,
            ipv4AddressKind: ipv4Kind?.rawValue,
            router: routerKind?.shown == true ? router : nil,
            routerKind: routerKind?.rawValue,
            hasIPv6: physical == nil || reading.addresses == nil
                ? nil : own.contains { $0.family == AF_INET6 && isGlobalIPv6($0.address) })
    }

    /// The tunnels, and whether the routing table's route to the internet target goes out one of them: the route's
    /// own interface decides, so a VPN that adds narrower default routes (OpenVPN's `redirect-gateway def1`: `0/1` and
    /// `128/1`, the original default route kept) counts, and one that routes only its own networks doesn't. It says
    /// that one route only. Nil when the route or the interfaces couldn't be read, when the route isn't usable, or when
    /// its interface is a point-to-point one that isn't a VPN's (it can't be placed).
    public static func vpn(_ reading: ConnectionReading) -> NetworkDiagnosis.VPN? {
        guard let addresses = reading.addresses else { return nil }
        let names = tunnels(addresses)
        var viaTunnel: Bool?
        if let route = reading.internetRoute, route.flags & RTF_UP != 0,
            route.flags & (RTF_REJECT | RTF_BLACKHOLE) == 0, let name = route.interface,
            let entry = addresses.first(where: { $0.interface == name })
        {
            if names.contains(name) {
                viaTunnel = true
            } else if Int32(bitPattern: entry.flags) & IFF_POINTOPOINT == 0 {
                viaTunnel = false
            }
        }
        return NetworkDiagnosis.VPN(active: !names.isEmpty, internetViaTunnel: viaTunnel, interfaces: names.sorted())
    }

    /// Point-to-point interfaces that are up with an address of their own: an IPv4 address that isn't link-local, or
    /// an IPv6 address that isn't. macOS keeps several `utun` interfaces up for its own services (iCloud, Continuity),
    /// each with only a link-local IPv6 address, so those aren't VPNs.
    public static func tunnels(_ addresses: [InterfaceAddress]) -> Set<String> {
        var names: Set<String> = []
        for entry in addresses {
            let flags = Int32(bitPattern: entry.flags)
            guard flags & IFF_UP != 0, flags & IFF_POINTOPOINT != 0, flags & IFF_LOOPBACK == 0 else { continue }
            let routable =
                entry.family == AF_INET
                ? isIPv4(entry.address) && !entry.address.hasPrefix("169.254.")
                : entry.family == AF_INET6 && !isLinkLocalIPv6(entry.address) && entry.address != "::1"
            if routable { names.insert(entry.interface) }
        }
        return names
    }

    static func isIPv4(_ text: String) -> Bool {
        var address = in_addr()
        return inet_pton(AF_INET, text, &address) == 1
    }

    /// In `2000::/3`, global unicast.
    static func isGlobalIPv6(_ text: String) -> Bool {
        guard let bytes = NetworkAddress.ipv6(text) else { return false }
        return bytes[0] & 0xE0 == 0x20
    }

    /// In `fe80::/10`.
    static func isLinkLocalIPv6(_ text: String) -> Bool {
        guard let bytes = NetworkAddress.ipv6(text) else { return false }
        return bytes[0] == 0xFE && bytes[1] & 0xC0 == 0x80
    }

    /// Which proxies a `CFNetworkCopySystemProxySettings` dictionary turns on.
    public static func proxy(settings: [String: Any]) -> NetworkDiagnosis.Proxy {
        func on(_ key: String) -> Bool { (settings[key] as? NSNumber)?.boolValue ?? false }
        return NetworkDiagnosis.Proxy(
            http: on("HTTPEnable"), https: on("HTTPSEnable"), socks: on("SOCKSEnable"),
            autoConfig: on("ProxyAutoConfigEnable"), autoDiscovery: on("ProxyAutoDiscoveryEnable"))
    }

    static func kind(_ type: NWInterface.InterfaceType) -> LinkKind {
        switch type {
        case .wifi: .wifi
        case .wiredEthernet: .ethernet
        case .cellular: .cellular
        case .loopback: .loopback
        default: .other
        }
    }

    /// The first path `NWPathMonitor` delivers, or nil after `timeout`.
    static func currentPath(timeout: Duration = pathTimeout) -> PathReading? {
        let monitor = NWPathMonitor()
        let first = Mutex<PathReading?>(nil)
        let delivered = DispatchSemaphore(value: 0)
        monitor.pathUpdateHandler = { path in
            var seen: Set<String> = []
            let interfaces = path.availableInterfaces.compactMap { interface -> PathReading.Interface? in
                guard seen.insert(interface.name).inserted else { return nil }
                return PathReading.Interface(name: interface.name, kind: kind(interface.type))
            }
            let reading = PathReading(
                satisfied: path.status == .satisfied, expensive: path.isExpensive, constrained: path.isConstrained,
                interfaces: interfaces)
            let isFirst = first.withLock { value in
                guard value == nil else { return false }
                value = reading
                return true
            }
            if isFirst { delivered.signal() }
        }
        monitor.start(queue: DispatchQueue(label: "dev.whole.diagnose.path"))
        let milliseconds = Int(timeout / .milliseconds(1))
        _ = delivered.wait(timeout: .now() + .milliseconds(milliseconds))
        monitor.cancel()
        return first.withLock { $0 }
    }

    private static func readStore() -> StoreReading? {
        guard let store = SCDynamicStoreCreate(nil, "dev.whole.diagnose" as CFString, nil, nil) else { return nil }
        func value(_ key: String) -> [String: Any]? {
            SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any]
        }
        let global = value("State:/Network/Global/IPv4")
        let keys = SCDynamicStoreCopyKeyList(store, "State:/Network/Service/[^/]+/IPv4" as CFString) as? [String]
        let services = (keys ?? []).compactMap(value)
        let servers = value("State:/Network/Global/DNS")?["ServerAddresses"] as? [String]
        return StoreReading(
            primaryInterface: global?["PrimaryInterface"] as? String,
            routers: routers(global: global, services: services),
            dnsServers: servers.flatMap { $0.isEmpty ? nil : $0 })
    }

    /// Each interface's IPv4 router, from the global IPv4 state (`State:/Network/Global/IPv4`) and the services'
    /// (`State:/Network/Service/*/IPv4`). The global state's router wins for its primary interface: it's the one the
    /// default route uses. Otherwise an interface's services must agree on one router; when two services on one
    /// interface name different routers, it has none (unknown), rather than whichever sorts first.
    static func routers(global: [String: Any]?, services: [[String: Any]]) -> [String: String] {
        var candidates: [String: Set<String>] = [:]
        for service in services {
            guard let name = service["InterfaceName"] as? String, let router = service["Router"] as? String else {
                continue
            }
            candidates[name, default: []].insert(router)
        }
        var routers = candidates.compactMapValues { $0.count == 1 ? $0.first : nil }
        if let name = global?["PrimaryInterface"] as? String, let router = global?["Router"] as? String {
            routers[name] = router
        }
        return routers
    }

    private static func readAddresses() -> [InterfaceAddress]? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        var addresses: [InterfaceAddress] = []
        var cursor = list
        while let entry = cursor?.pointee {
            defer { cursor = entry.ifa_next }
            guard let address = entry.ifa_addr else { continue }
            let family = Int32(address.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6 else { continue }
            guard let text = numericHost(address) else { continue }
            addresses.append(
                InterfaceAddress(
                    interface: String(cString: entry.ifa_name), flags: entry.ifa_flags, family: family, address: text,
                    prefixLength: entry.ifa_netmask.flatMap { prefixLength($0, family: family) }))
        }
        return addresses
    }

    private static func numericHost(_ address: UnsafePointer<sockaddr>) -> String? {
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard
            getnameinfo(
                address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
                == 0
        else { return nil }
        return String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// The number of set bits in a netmask `sockaddr`. getifaddrs can give one shorter than its family's (`sa_len`
    /// covering only the bytes that aren't zero), so only the bytes that are there are counted.
    private static func prefixLength(_ mask: UnsafeMutablePointer<sockaddr>, family: Int32) -> Int? {
        let (offset, size) =
            family == AF_INET
            ? (MemoryLayout<sockaddr_in>.offset(of: \.sin_addr)!, 4)
            : (MemoryLayout<sockaddr_in6>.offset(of: \.sin6_addr)!, 16)
        let length = Int(mask.pointee.sa_len)
        let raw = UnsafeRawPointer(mask)
        var bits = 0
        for index in 0..<size where offset + index < length {
            bits += raw.load(fromByteOffset: offset + index, as: UInt8.self).nonzeroBitCount
        }
        return bits
    }

    private static func readProxy() -> NetworkDiagnosis.Proxy? {
        guard let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any] else {
            return nil
        }
        return proxy(settings: settings)
    }
}
