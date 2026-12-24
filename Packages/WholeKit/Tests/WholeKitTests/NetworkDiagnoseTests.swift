import Darwin
import Foundation
import Synchronization
import Testing

@testable import WholeKit

// MARK: Fakes

private let wifiPath = PathReading(
    satisfied: true, expensive: false, constrained: false,
    interfaces: [.init(name: "en0", kind: .wifi)])

/// A VPN's tunnel first, the Wi-Fi it rides second, as `NWPathMonitor` lists them under a full-tunnel VPN.
private let vpnPath = PathReading(
    satisfied: true, expensive: false, constrained: false,
    interfaces: [.init(name: "utun4", kind: .other), .init(name: "en0", kind: .wifi)])

private let store = StoreReading(
    primaryInterface: "en0", routers: ["en0": "192.168.1.1"], dnsServers: ["192.168.1.1", "1.0.0.1"])

/// A Wi-Fi or Ethernet port's flags: up and broadcast-capable.
private let up = UInt32(IFF_UP | IFF_RUNNING | IFF_BROADCAST)
private let tunnelFlags = UInt32(IFF_UP | IFF_RUNNING | IFF_POINTOPOINT)

private let addresses = [
    InterfaceAddress(
        interface: "lo0", flags: UInt32(IFF_UP | IFF_LOOPBACK), family: AF_INET, address: "127.0.0.1", prefixLength: 8),
    InterfaceAddress(interface: "en0", flags: up, family: AF_INET6, address: "fe80::1c2b:3a4d%en0", prefixLength: 64),
    InterfaceAddress(interface: "en0", flags: up, family: AF_INET, address: "192.168.1.20", prefixLength: 24),
    InterfaceAddress(interface: "en0", flags: up, family: AF_INET6, address: "2001:db8:1::20", prefixLength: 64),
    // The system's own tunnels: up, but only link-local IPv6.
    InterfaceAddress(interface: "utun0", flags: tunnelFlags, family: AF_INET6, address: "fe80::c753%utun0"),
    InterfaceAddress(interface: "utun1", flags: tunnelFlags, family: AF_INET6, address: "fe80::d00d%utun1"),
]

private let vpnAddresses =
    addresses + [
        InterfaceAddress(
            interface: "utun4", flags: tunnelFlags, family: AF_INET, address: "172.30.2.72", prefixLength: 32)
    ]

/// The default route through the Wi-Fi's router, as `RouteTable.lookup("1.1.1.1")` reads it.
private let viaRouter = Route(
    flags: RTF_UP | RTF_GATEWAY | RTF_STATIC | RTF_PRCLONING, interface: "en0", gateway: .address("192.168.1.1"),
    source: "192.168.1.20")

/// A host route straight out of the Wi-Fi port, no router (`route add -host 1.1.1.1 -interface en0`).
private let onLinkHost = Route(
    flags: RTF_UP | RTF_HOST | RTF_STATIC, interface: "en0", gateway: .link, source: "192.168.1.20")

/// A VPN's route through its tunnel.
private let viaTunnel = Route(
    flags: RTF_UP | RTF_GATEWAY | RTF_STATIC, interface: "utun4", gateway: .address("172.30.2.72"),
    source: "172.30.2.72")

/// The loopback route, as the routing table has it for `127.0.0.1`.
private let loopbackRoute = Route(
    flags: RTF_UP | RTF_HOST | RTF_LOCAL, interface: "lo0", gateway: .address("127.0.0.1"), source: "127.0.0.1")

/// Routes as a routing table with a default route through the Wi-Fi's router: loopback to `lo0`, the rest through
/// the router (the guard refuses the local ones from their address before it looks).
@Sendable private func routerRoutes(_ destination: String) -> Route? {
    NetworkAddress.isLoopback(destination) ? loopbackRoute : viaRouter
}

private func reading(
    path: PathReading? = wifiPath, store: StoreReading? = store, addresses: [InterfaceAddress]? = addresses,
    proxy: NetworkDiagnosis.Proxy? = NetworkDiagnosis.Proxy.disabled, internetRoute: Route? = viaRouter
) -> ConnectionReading {
    ConnectionReading(
        path: path, store: store, addresses: addresses, proxy: proxy, internetRoute: internetRoute)
}

private let joined = WiFiReading(
    present: true, powerOn: true, channel: .init(number: 36, band: 2, width: 3), rssi: -61, noise: -94, phyMode: 6,
    transmitRate: 864, security: 11,
    scanned: [
        .init(number: 36, band: 2, width: 3), .init(number: 36, band: 2, width: 1),
        .init(number: 6, band: 1, width: 1),
    ])

/// Records every address a fake sent to: echo targets, each only once its route check passed. Route lookups send
/// nothing, so they aren't in it.
private final class SendLog: Sendable {
    let targets = Mutex<[String]>([])

    func record(_ addresses: [String]) { targets.withLock { $0 += addresses } }
    var all: [String] { targets.withLock { $0 } }
}

private func calls(
    connection: ConnectionReading = reading(), routes: @escaping @Sendable (String) -> Route? = routerRoutes,
    wifi: WiFiReading? = joined, log: SendLog = SendLog(),
    echo: @escaping @Sendable (String, @Sendable () -> Bool) -> [Double?]? = { _, _ in [4, 5, nil, 6, 5] },
    lookup: Double? = 12.34,
    firewall: String? = "Firewall is enabled. (State = 1)\n"
) -> NetworkDiagnoser.Calls {
    NetworkDiagnoser.Calls(
        connection: .init(
            path: { connection.path }, store: { connection.store }, addresses: { connection.addresses },
            proxy: { connection.proxy }, route: routes),
        wifi: .init(read: { wifi }),
        // As the live probe: nothing is sent unless the route check before it passes.
        latency: .init(echo: { target, stop, mayStillSend in
            guard mayStillSend() else { return [] }
            log.record([target])
            return echo(target, stop)
        }),
        dns: .init(lookup: { _, _ in lookup }),
        firewall: .init(output: { firewall }))
}

private let quiet = NetworkStatus.Throughput(downloadBitsPerSecond: 8_000, uploadBitsPerSecond: 4_000, windowMs: 500)
private let idle = NetworkStatus.SpeedTest(state: "idle", last: nil, progress: nil)

// MARK: Connection

@Suite struct ConnectionSensorTests {
    @Test func wifiConnection() throws {
        let connection = try #require(ConnectionSensor.connection(reading()))
        #expect(
            connection
                == NetworkDiagnosis.Connection(
                    type: "wifi", interface: "en0", online: true, expensive: false, lowDataMode: false,
                    ipv4Address: "192.168.1.20", ipv4AddressKind: "private", router: "192.168.1.1",
                    routerKind: "private", hasIPv6: true))
        let vpn = try #require(ConnectionSensor.vpn(reading()))
        #expect(vpn == NetworkDiagnosis.VPN(active: false, internetViaTunnel: false, interfaces: []))
    }

    /// Under a VPN the connection is the interface the tunnel rides, never the tunnel.
    @Test func aVPNsTunnelIsNotTheConnection() throws {
        let full = reading(
            path: vpnPath,
            store: StoreReading(
                primaryInterface: "utun4", routers: ["en0": "192.168.1.1", "utun4": "172.30.2.72"], dnsServers: nil),
            addresses: vpnAddresses, internetRoute: viaTunnel)
        #expect(ConnectionSensor.physicalInterface(full) == .init(name: "en0", kind: .wifi))
        #expect(ConnectionSensor.router(full) == "192.168.1.1")
        #expect(
            ConnectionSensor.vpn(full)
                == NetworkDiagnosis.VPN(active: true, internetViaTunnel: true, interfaces: ["utun4"]))
        // Split tunnel: the tunnel is up with an address, but the internet's route stays on Wi-Fi.
        let split = reading(addresses: vpnAddresses)
        #expect(
            ConnectionSensor.vpn(split)
                == NetworkDiagnosis.VPN(active: true, internetViaTunnel: false, interfaces: ["utun4"]))
    }

    /// OpenVPN's `redirect-gateway def1` adds `0/1` and `128/1` through the tunnel and keeps the default route on
    /// Wi-Fi, so the primary interface stays `en0` while internet traffic goes through the tunnel: the route decides.
    @Test func aVPNThatKeepsTheDefaultRouteStillCarriesTheInternet() {
        // `0/1` through the tunnel: the route the table gives `1.1.1.1`.
        var halfDefault = viaTunnel
        halfDefault.flags |= RTF_PRCLONING
        let def1 = reading(addresses: vpnAddresses, internetRoute: halfDefault)
        #expect(def1.store?.primaryInterface == "en0")
        #expect(ConnectionSensor.vpn(def1)?.internetViaTunnel == true)
        // No route read, or one out of an interface that wasn't read: unknown, not "some traffic".
        #expect(ConnectionSensor.vpn(reading(addresses: vpnAddresses, internetRoute: nil))?.internetViaTunnel == nil)
        var elsewhere = viaTunnel
        elsewhere.interface = "utun9"
        #expect(
            ConnectionSensor.vpn(reading(addresses: vpnAddresses, internetRoute: elsewhere))?.internetViaTunnel == nil)
        // A route that isn't usable says nothing.
        var down = viaTunnel
        down.flags &= ~RTF_UP
        #expect(ConnectionSensor.vpn(reading(addresses: vpnAddresses, internetRoute: down))?.internetViaTunnel == nil)
        // Out of one of the system's own tunnels (not a VPN): it can't be placed.
        var system = viaTunnel
        system.interface = "utun0"
        #expect(ConnectionSensor.vpn(reading(addresses: vpnAddresses, internetRoute: system))?.internetViaTunnel == nil)
    }

    /// Two interfaces with the same address (a VPN that hands out the LAN's address, say): the route's interface
    /// decides, so the order the interfaces are listed in can't flip the answer.
    @Test func theRoutesInterfaceDecidesNotItsSourceAddress() {
        let port = InterfaceAddress(interface: "en0", flags: up, family: AF_INET, address: "10.0.0.5", prefixLength: 24)
        let tunnel = InterfaceAddress(
            interface: "utun4", flags: tunnelFlags, family: AF_INET, address: "10.0.0.5", prefixLength: 32)
        let throughTunnel = Route(
            flags: RTF_UP | RTF_GATEWAY, interface: "utun4", gateway: .address("10.0.0.5"), source: "10.0.0.5")
        let throughPort = Route(
            flags: RTF_UP | RTF_GATEWAY, interface: "en0", gateway: .address("10.0.0.1"), source: "10.0.0.5")
        for order in [[port, tunnel], [tunnel, port]] {
            #expect(
                ConnectionSensor.vpn(reading(addresses: order, internetRoute: throughTunnel))?.internetViaTunnel == true
            )
            #expect(
                ConnectionSensor.vpn(reading(addresses: order, internetRoute: throughPort))?.internetViaTunnel == false)
        }
    }

    @Test func systemTunnelsAreNotVPNs() {
        #expect(ConnectionSensor.tunnels(addresses).isEmpty)
        let ula = InterfaceAddress(interface: "utun7", flags: tunnelFlags, family: AF_INET6, address: "fd7a:115c::1")
        #expect(ConnectionSensor.tunnels(addresses + [ula]) == ["utun7"])
        let down = InterfaceAddress(
            interface: "utun8", flags: UInt32(IFF_POINTOPOINT), family: AF_INET, address: "10.8.0.2")
        let linkLocal = InterfaceAddress(
            interface: "utun9", flags: tunnelFlags, family: AF_INET, address: "169.254.10.1")
        #expect(ConnectionSensor.tunnels([down, linkLocal]).isEmpty)
    }

    @Test func offlineAndUnreadable() throws {
        let offline = try #require(
            ConnectionSensor.connection(
                reading(path: PathReading(satisfied: false, expensive: false, constrained: false, interfaces: []))))
        #expect(offline.type == nil)
        #expect(offline.interface == nil)
        #expect(offline.online == false)
        #expect(offline.router == nil)
        #expect(offline.routerKind == nil)
        #expect(offline.hasIPv6 == nil)
        #expect(ConnectionSensor.connection(reading(path: nil, store: nil, addresses: nil)) == nil)
        #expect(ConnectionSensor.vpn(reading(addresses: nil)) == nil)
    }

    /// Without a path, the default route's interface stands in, only when the interfaces show it's a broadcast-capable
    /// port: never a VPN's tunnel, whose peer would then pass for the router.
    @Test func withoutAPathTheDefaultRouteIsUsedOnlyWhenItsAPort() throws {
        #expect(ConnectionSensor.physicalInterface(reading(path: nil))?.name == "en0")
        let vpnStore = StoreReading(
            primaryInterface: "utun4", routers: ["utun4": "172.30.2.1", "en0": "192.168.1.1"], dnsServers: nil)
        let tunnel = reading(path: nil, store: vpnStore, addresses: vpnAddresses)
        #expect(ConnectionSensor.physicalInterface(tunnel) == nil)
        // The interfaces unreadable too: the tunnel can't be told from a port, so there's no interface and no router.
        let blind = reading(path: nil, store: vpnStore, addresses: nil)
        #expect(ConnectionSensor.physicalInterface(blind) == nil)
        #expect(ConnectionSensor.router(blind) == nil)
        let connection = try #require(ConnectionSensor.connection(blind))
        #expect(connection.router == nil)
        #expect(connection.routerKind == nil)
        #expect(connection.interface == nil)
    }

    @Test func hotspotAndNoIPv6() throws {
        let hotspot = PathReading(
            satisfied: true, expensive: true, constrained: true, interfaces: [.init(name: "en0", kind: .wifi)])
        let ipv4Only = addresses.filter { $0.address != "2001:db8:1::20" }
        let connection = try #require(ConnectionSensor.connection(reading(path: hotspot, addresses: ipv4Only)))
        #expect(connection.expensive == true)
        #expect(connection.lowDataMode == true)
        #expect(connection.hasIPv6 == false)
    }

    /// Two IPv4 services on one interface (a second service for the same port, a VLAN left over) naming different
    /// routers: the global state's router wins for its primary interface; otherwise there's no router, rather than
    /// whichever service sorts first.
    @Test func theRouterComesFromTheGlobalStateOrServicesThatAgree() {
        let first: [String: Any] = ["InterfaceName": "en0", "Router": "192.168.1.1"]
        let second: [String: Any] = ["InterfaceName": "en0", "Router": "192.168.9.1"]
        let global: [String: Any] = ["PrimaryInterface": "en0", "Router": "192.168.9.1"]
        #expect(ConnectionSensor.routers(global: global, services: [first, second]) == ["en0": "192.168.9.1"])
        #expect(ConnectionSensor.routers(global: global, services: [second, first]) == ["en0": "192.168.9.1"])
        // No global router for en0 (the VPN is primary): the services disagree, so en0 has none.
        let vpnGlobal: [String: Any] = ["PrimaryInterface": "utun4", "Router": "172.30.2.72"]
        #expect(ConnectionSensor.routers(global: vpnGlobal, services: [first, second]) == ["utun4": "172.30.2.72"])
        // Services that agree, or one alone, give their router.
        let ethernet: [String: Any] = ["InterfaceName": "en5", "Router": "10.0.0.1"]
        #expect(
            ConnectionSensor.routers(global: nil, services: [first, first, ethernet])
                == ["en0": "192.168.1.1", "en5": "10.0.0.1"])
        #expect(ConnectionSensor.routers(global: nil, services: [["InterfaceName": "en0"]]).isEmpty)
    }

    @Test func aRouterThatIsntIPv4IsNotReported() {
        let v6Router = StoreReading(primaryInterface: "en0", routers: ["en0": "fe80::1"], dnsServers: nil)
        #expect(ConnectionSensor.router(reading(store: v6Router)) == nil)
    }

    /// A Mac with a public address (no NAT), or behind carrier-grade NAT: only the kinds cross IPC, never the address.
    @Test func publicAddressesAreNotShown() throws {
        let exposed = [
            InterfaceAddress(interface: "en0", flags: up, family: AF_INET, address: "17.5.7.9", prefixLength: 24)
        ]
        let publicStore = StoreReading(primaryInterface: "en0", routers: ["en0": "17.5.7.1"], dnsServers: nil)
        let connection = try #require(ConnectionSensor.connection(reading(store: publicStore, addresses: exposed)))
        #expect(connection.ipv4Address == nil)
        #expect(connection.ipv4AddressKind == "public")
        #expect(connection.router == nil)
        #expect(connection.routerKind == "public")
        let cgnat = [
            InterfaceAddress(interface: "en0", flags: up, family: AF_INET, address: "100.72.1.9", prefixLength: 10)
        ]
        let shared = try #require(ConnectionSensor.connection(reading(addresses: cgnat)))
        #expect(shared.ipv4Address == nil)
        #expect(shared.ipv4AddressKind == "carrierNAT")
        let selfAssigned = [
            InterfaceAddress(interface: "en0", flags: up, family: AF_INET, address: "169.254.3.4", prefixLength: 16)
        ]
        let dhcpFailed = try #require(ConnectionSensor.connection(reading(addresses: selfAssigned)))
        #expect(dhcpFailed.ipv4Address == "169.254.3.4")
        #expect(dhcpFailed.ipv4AddressKind == "linkLocal")
    }

    @Test func proxySettings() {
        let settings: [String: Any] = [
            "HTTPEnable": NSNumber(value: 1), "HTTPProxy": "proxy.example", "HTTPSEnable": NSNumber(value: 0),
            "ProxyAutoConfigEnable": NSNumber(value: 1), "ExceptionsList": ["*.local"],
        ]
        #expect(
            ConnectionSensor.proxy(settings: settings)
                == NetworkDiagnosis.Proxy(
                    http: true, https: false, socks: false, autoConfig: true, autoDiscovery: false))
        #expect(ConnectionSensor.proxy(settings: [:]) == .disabled)
    }

    @Test func addressClasses() {
        #expect(ConnectionSensor.isGlobalIPv6("2a01:4f8::1"))
        #expect(!ConnectionSensor.isGlobalIPv6("fd00::1"))
        #expect(!ConnectionSensor.isGlobalIPv6("fe80::1%en0"))
        #expect(ConnectionSensor.isLinkLocalIPv6("fe80::1%en0"))
        #expect(!ConnectionSensor.isLinkLocalIPv6("not an address"))
        #expect(ConnectionSensor.isIPv4("10.0.0.1"))
        #expect(!ConnectionSensor.isIPv4("10.0.0"))
    }

    /// The live routing table lookup (no packet sent): loopback goes out `lo0`, and what isn't an address has no route.
    @Test func theRouteTableAnswersForLoopback() throws {
        let route = try #require(RouteTable.lookup("127.0.0.1"))
        #expect(route.interface == "lo0")
        #expect(route.flags & RTF_UP != 0)
        #expect(route.flags & RTF_GATEWAY == 0)
        #expect(RouteTable.lookup("not an address") == nil)
        #expect(RouteTable.lookup("::ffff:1.1.1.1x") == nil)
    }
}

// MARK: Addresses

@Suite struct NetworkAddressTests {
    @Test func ipv4Kinds() {
        #expect(NetworkAddress.ipv4Kind("10.1.2.3") == .private)
        #expect(NetworkAddress.ipv4Kind("172.16.0.1") == .private)
        #expect(NetworkAddress.ipv4Kind("172.32.0.1") == .public)
        #expect(NetworkAddress.ipv4Kind("192.168.1.1") == .private)
        #expect(NetworkAddress.ipv4Kind("169.254.0.9") == .linkLocal)
        #expect(NetworkAddress.ipv4Kind("100.64.0.1") == .carrierNAT)
        #expect(NetworkAddress.ipv4Kind("100.128.0.1") == .public)
        #expect(NetworkAddress.ipv4Kind("8.8.8.8") == .public)
        #expect(NetworkAddress.ipv4Kind("127.0.0.1") == .other)
        #expect(NetworkAddress.ipv4Kind("239.1.1.1") == .other)
        #expect(NetworkAddress.ipv4Kind("nope") == .other)
        #expect(NetworkAddress.IPv4Kind.private.shown)
        #expect(NetworkAddress.IPv4Kind.linkLocal.shown)
        #expect(!NetworkAddress.IPv4Kind.public.shown)
        #expect(!NetworkAddress.IPv4Kind.carrierNAT.shown)
    }

    /// The rest of the IANA special-purpose registry is `other`, never `public`: benchmarking, documentation, reserved.
    @Test func specialPurposeIPv4IsOther() {
        for address in [
            "0.1.2.3", "192.0.0.9", "192.0.2.7", "192.31.196.1", "192.52.193.1", "192.88.99.1", "192.175.48.1",
            "198.18.0.1", "198.19.255.254", "198.51.100.1", "203.0.113.9", "240.0.0.1", "255.255.255.255",
        ] {
            #expect(NetworkAddress.ipv4Kind(address) == .other, "\(address)")
        }
        // Their neighbors are public.
        for address in ["192.0.1.1", "198.17.255.1", "198.20.0.1", "203.0.114.1", "223.255.255.1"] {
            #expect(NetworkAddress.ipv4Kind(address) == .public, "\(address)")
        }
        #expect(NetworkAddress.serverKind("198.18.0.2", interfaces: addresses) == .other)
    }

    /// An IPv6 address that embeds an IPv4 one is judged, and sent to, as that IPv4 address; the deprecated
    /// IPv4-compatible form and the unspecified address are never sent to.
    @Test func embeddedIPv4IsNormalized() {
        #expect(NetworkAddress.normalized("::ffff:192.168.1.53") == "192.168.1.53")
        #expect(NetworkAddress.normalized("::FFFF:c0a8:0135") == "192.168.1.53")
        #expect(NetworkAddress.normalized("::ffff:1.0.0.1") == "1.0.0.1")
        #expect(NetworkAddress.normalized("::192.168.1.53") == nil)
        #expect(NetworkAddress.normalized("::") == nil)
        #expect(NetworkAddress.normalized("0.0.0.0") == nil)
        #expect(NetworkAddress.normalized("::ffff:0.0.0.0") == nil)
        #expect(NetworkAddress.normalized("::1") == "::1")
        #expect(NetworkAddress.normalized("64:ff9b::1.0.0.1") == "64:ff9b::1.0.0.1")
        #expect(NetworkAddress.normalized("router.lan") == nil)
        func local(_ address: String) -> Bool { NetworkAddress.isLocal(address, interfaces: addresses) }
        #expect(local("::ffff:192.168.1.53"))  // On en0's /24.
        #expect(local("::ffff:169.254.1.1"))
        #expect(local("::ffff:224.0.0.251"))
        #expect(local("::ffff:255.255.255.255"))
        #expect(!local("::ffff:127.0.0.1"))
        #expect(!local("::ffff:1.0.0.1"))
        #expect(local("::1.0.0.1"))  // IPv4-compatible: never sent to.
        // NAT64: its IPv4 address on the LAN, link-local or multicast is local too.
        #expect(local("64:ff9b::192.168.1.53"))
        #expect(local("64:ff9b::169.254.1.1"))
        #expect(!local("64:ff9b::1.0.0.1"))
        #expect(NetworkAddress.serverKind("::ffff:192.168.1.53", interfaces: addresses) == .local)
        #expect(NetworkAddress.serverKind("::ffff:127.0.0.1", interfaces: addresses) == .loopback)
        #expect(NetworkAddress.serverKind("::ffff:1.0.0.1", interfaces: addresses) == .public)
        #expect(NetworkAddress.serverKind("::ffff:10.8.0.1", interfaces: addresses) == .private)
        #expect(NetworkAddress.serverKind("64:ff9b::10.8.0.1", interfaces: addresses) == .private)
        #expect(NetworkAddress.serverKind("::10.8.0.1", interfaces: addresses) == .other)
    }

    /// Local in macOS's sense (TN3179): on a broadcast-capable interface's network, link-local, multicast or broadcast.
    @Test func localNetworkAddresses() {
        func local(_ address: String, _ interfaces: [InterfaceAddress]? = vpnAddresses) -> Bool {
            NetworkAddress.isLocal(address, interfaces: interfaces)
        }
        #expect(local("192.168.1.1"))  // The router: on en0's /24.
        #expect(local("192.168.1.255"))
        #expect(!local("192.168.2.1"))  // Another private network, through the router.
        #expect(!local("172.30.2.1"))  // The VPN's side: a point-to-point tunnel isn't a local network.
        #expect(!local("1.1.1.1"))
        #expect(local("169.254.1.1"))
        #expect(local("224.0.0.251"))
        #expect(local("255.255.255.255"))
        #expect(!local("127.0.0.1"))
        #expect(local("fe80::1%en0"))
        #expect(local("ff02::fb"))
        #expect(local("2001:db8:1::1"))  // On en0's /64.
        #expect(!local("2001:4860:4860::8888"))
        #expect(!local("::1"))
        // When in doubt, local: unreadable interfaces, or something that isn't an address.
        #expect(local("1.1.1.1", nil))
        #expect(local("2001:4860:4860::8888", nil))
        #expect(!local("127.0.0.1", nil))
        #expect(local("router.lan"))
        // A missing netmask counts as a wide one.
        let noMask = [InterfaceAddress(interface: "en0", flags: up, family: AF_INET, address: "10.0.5.2")]
        #expect(local("10.0.200.1", noMask))
        #expect(!local("10.1.0.1", noMask))
    }

    @Test func serverKinds() {
        #expect(NetworkAddress.serverKind("192.168.1.1", interfaces: addresses) == .local)
        #expect(NetworkAddress.serverKind("10.8.0.1", interfaces: addresses) == .private)
        #expect(NetworkAddress.serverKind("1.0.0.1", interfaces: addresses) == .public)
        #expect(NetworkAddress.serverKind("127.0.0.1", interfaces: addresses) == .loopback)
        #expect(NetworkAddress.serverKind("::1", interfaces: addresses) == .loopback)
        #expect(NetworkAddress.serverKind("fe80::1%en0", interfaces: addresses) == .local)
        #expect(NetworkAddress.serverKind("fd00::53", interfaces: addresses) == .private)
        #expect(NetworkAddress.serverKind("2001:4860:4860::8888", interfaces: addresses) == .public)
    }
}

// MARK: Routes

@Suite struct LocalNetworkGuardTests {
    private func verdict(_ route: Route?, to destination: String = "1.1.1.1") -> LocalNetworkGuard.Verdict {
        LocalNetworkGuard.verdict(destination, route: route, interfaces: vpnAddresses)
    }

    private let local = LocalNetworkGuard.Verdict.refused(NetworkDiagnosis.Skip.localNetworkPrivacy)
    private let unknown = LocalNetworkGuard.Verdict.refused(NetworkDiagnosis.Skip.routeUnknown)

    @Test func throughARouterIsAllowed() {
        #expect(verdict(viaRouter) == .allowed)
        #expect(verdict(viaTunnel, to: "10.8.0.1") == .allowed)
        #expect(verdict(loopbackRoute, to: "127.0.0.1") == .allowed)
    }

    /// A route with no router in between, out of a Wi-Fi or Ethernet port, is local, whatever the address: the
    /// kernel's own rule (XNU's `IS_NECP_DEST_IN_LOCAL_NETWORKS`).
    @Test func aDirectRouteOutOfAPortIsLocal() {
        #expect(verdict(onLinkHost) == local)
        var cloning = onLinkHost
        cloning.flags = RTF_UP | RTF_CLONING | RTF_STATIC
        #expect(verdict(cloning) == local)
        var arp = onLinkHost
        arp.flags = RTF_UP | RTF_HOST | RTF_LLINFO | RTF_WASCLONED
        #expect(verdict(arp) == local)
        // A gateway flag with a link-layer gateway, or an ARP entry: still on the link.
        var linkGateway = viaRouter
        linkGateway.gateway = .link
        #expect(verdict(linkGateway) == local)
        var gatewayWithARP = viaRouter
        gatewayWithARP.flags |= RTF_LLINFO
        #expect(verdict(gatewayWithARP) == local)
        // One of the Mac's own addresses (out of `lo0`).
        #expect(verdict(loopbackRoute) == local)
        // A host route with no gateway at all.
        var bare = onLinkHost
        bare.gateway = .none
        #expect(verdict(bare) == local)
    }

    /// A direct route over a point-to-point tunnel isn't a local network (the kernel exempts `IFF_POINTOPOINT`), but
    /// only when the route's address is the tunnel's too.
    @Test func aDirectRouteOverATunnelIsAllowed() {
        let tunnel = Route(flags: RTF_UP | RTF_HOST, interface: "utun4", gateway: .link, source: "172.30.2.72")
        #expect(verdict(tunnel, to: "10.8.0.1") == .allowed)
        var mixed = tunnel
        mixed.source = "192.168.1.20"
        #expect(verdict(mixed, to: "10.8.0.1") == local)
        mixed.source = nil
        #expect(verdict(mixed, to: "10.8.0.1") == local)
        // If a broadcast interface also owns the tunnel's source address, refuse regardless of interface order.
        let sharedAlias = InterfaceAddress(
            interface: "en0", flags: UInt32(IFF_UP | IFF_BROADCAST), family: AF_INET, address: "172.30.2.72",
            prefixLength: 24)
        #expect(
            LocalNetworkGuard.verdict("10.8.0.1", route: tunnel, interfaces: vpnAddresses + [sharedAlias]) == local)
        #expect(
            LocalNetworkGuard.verdict("10.8.0.1", route: tunnel, interfaces: [sharedAlias] + vpnAddresses) == local)
    }

    /// When the route can't be confirmed, nothing is sent.
    @Test func anUnknownRouteFailsClosed() {
        #expect(verdict(nil) == unknown)
        var down = viaRouter
        down.flags &= ~RTF_UP
        #expect(verdict(down) == unknown)
        var reject = viaRouter
        reject.flags |= RTF_REJECT
        #expect(verdict(reject) == unknown)
        var blackhole = viaRouter
        blackhole.flags |= RTF_BLACKHOLE
        #expect(verdict(blackhole) == unknown)
        var nameless = viaRouter
        nameless.interface = nil
        #expect(verdict(nameless) == unknown)
        var unread = viaRouter
        unread.interface = "en7"
        #expect(verdict(unread) == unknown)
        #expect(LocalNetworkGuard.verdict("1.1.1.1", route: viaRouter, interfaces: nil) == local)
        // Loopback through anything but loopback.
        #expect(verdict(viaRouter, to: "127.0.0.1") == unknown)
    }

    /// The address decides first: a local address is refused whatever its route, and so is one Whole never sends to.
    @Test func theAddressDecidesFirst() {
        #expect(verdict(viaRouter, to: "192.168.1.1") == local)
        #expect(verdict(viaRouter, to: "::ffff:192.168.1.1") == local)
        #expect(verdict(viaRouter, to: "::ffff:1.1.1.1") == .allowed)
        #expect(verdict(viaRouter, to: "::1.1.1.1") == .refused(NetworkDiagnosis.Skip.unsupportedAddress))
    }

    /// A route still holds while its interface, gateway and the flags the verdict reads stay; the kernel's own
    /// bookkeeping (a cloned host route) doesn't count as a change.
    @Test func aRouteStillHoldsUntilItReallyChanges() {
        func holds(_ approved: Route, _ now: Route?, to destination: String = "1.1.1.1") -> Bool {
            LocalNetworkGuard.stillHolds(destination, approved: approved, now: now, interfaces: vpnAddresses)
        }
        var cloned = viaRouter
        cloned.flags |= RTF_WASCLONED | RTF_HOST
        #expect(holds(viaRouter, cloned))
        #expect(!holds(viaRouter, nil))
        #expect(!holds(viaRouter, onLinkHost))
        var otherRouter = viaRouter
        otherRouter.gateway = .address("192.168.1.2")
        #expect(!holds(viaRouter, otherRouter))
        var otherPort = viaRouter
        otherPort.interface = "en5"
        #expect(!holds(viaRouter, otherPort))
        var direct = viaRouter
        direct.flags &= ~RTF_GATEWAY
        #expect(!holds(viaRouter, direct))
    }

    /// A direct route over a tunnel holds only while its source address is still the tunnel's, and its interface is
    /// still point-to-point: what the first verdict checked.
    @Test func aTunnelRouteStillHoldsOnlyAsTheVerdictSawIt() {
        let tunnel = Route(flags: RTF_UP | RTF_HOST, interface: "utun4", gateway: .link, source: "172.30.2.72")
        #expect(LocalNetworkGuard.stillHolds("1.1.1.1", approved: tunnel, now: tunnel, interfaces: vpnAddresses))
        // The source moved to the Wi-Fi port's address.
        var moved = tunnel
        moved.source = "192.168.1.20"
        #expect(!LocalNetworkGuard.stillHolds("1.1.1.1", approved: tunnel, now: moved, interfaces: vpnAddresses))
        // The interface isn't point-to-point (a broadcast port that took the name).
        let broadcast = vpnAddresses.map { entry in
            var entry = entry
            if entry.interface == "utun4" { entry.flags = up }
            return entry
        }
        #expect(!LocalNetworkGuard.stillHolds("1.1.1.1", approved: tunnel, now: tunnel, interfaces: broadcast))
    }
}

@Suite struct RouteTableTests {
    /// A reply as the kernel writes it: the header, then the addresses it asked for, each padded to 4 bytes.
    private func reply(
        pid: pid_t = getpid(), sequence: Int32 = 7, errno: Int32 = 0, flags: Int32 = RTF_UP | RTF_GATEWAY
    ) throws -> [UInt8] {
        let destination = try #require(RouteTable.sockaddrBytes("1.1.1.1"))
        let gateway = try #require(RouteTable.sockaddrBytes("192.168.1.1"))
        var link = [UInt8](repeating: 0, count: MemoryLayout<sockaddr_dl>.size)
        link[0] = UInt8(link.count)
        link[1] = UInt8(AF_LINK)
        link[MemoryLayout<sockaddr_dl>.offset(of: \.sdl_nlen)!] = 3
        let data = MemoryLayout<sockaddr_dl>.offset(of: \.sdl_data)!
        link.replaceSubrange(data..<(data + 3), with: Array("en0".utf8))
        let source = try #require(RouteTable.sockaddrBytes("192.168.1.20"))
        func padded(_ bytes: [UInt8]) -> [UInt8] {
            bytes + [UInt8](repeating: 0, count: RouteTable.roundUp(bytes.count) - bytes.count)
        }
        // RTA_NETMASK comes empty: a zero-length address that still takes 4 bytes.
        let body = padded(destination) + padded(gateway) + [0, 0, 0, 0] + padded(link) + padded(source)
        var header = rt_msghdr()
        header.rtm_msglen = UInt16(MemoryLayout<rt_msghdr>.size + body.count)
        header.rtm_version = UInt8(RTM_VERSION)
        header.rtm_type = UInt8(RTM_GET)
        header.rtm_flags = flags
        header.rtm_addrs = RTA_DST | RTA_GATEWAY | RTA_NETMASK | RTA_IFP | RTA_IFA
        header.rtm_pid = pid
        header.rtm_seq = sequence
        header.rtm_errno = errno
        return withUnsafeBytes(of: header) { Array($0) } + body
    }

    @Test func aReplyGivesTheRoute() throws {
        let parsed = RouteTable.parse(reply: try reply(), pid: getpid(), sequence: 7)
        #expect(
            parsed?.route
                == Route(
                    flags: RTF_UP | RTF_GATEWAY, interface: "en0", gateway: .address("192.168.1.1"),
                    source: "192.168.1.20"))
    }

    /// Every routing message on the system reaches the socket: only this process's reply with its number counts.
    @Test func otherMessagesAreIgnored() throws {
        #expect(RouteTable.parse(reply: try reply(pid: getpid() + 1), pid: getpid(), sequence: 7) == nil)
        #expect(RouteTable.parse(reply: try reply(sequence: 8), pid: getpid(), sequence: 7) == nil)
        #expect(RouteTable.parse(reply: Array(try reply().prefix(40)), pid: getpid(), sequence: 7) == nil)
        // A malformed header claiming rtm_msglen smaller than rt_msghdr is ignored.
        var shortLen = try reply()
        shortLen[0] = 4
        shortLen[1] = 0
        #expect(RouteTable.parse(reply: shortLen, pid: getpid(), sequence: 7) == nil)
        // The kernel's error (no route): a reply, with no route.
        let failed = RouteTable.parse(reply: try reply(errno: ESRCH), pid: getpid(), sequence: 7)
        #expect(failed != nil)
        #expect(failed?.route == nil)
    }

    @Test func aRequestAsksForTheInterface() throws {
        let request = try #require(RouteTable.request("1.1.1.1", sequence: 3))
        let header = request.withUnsafeBytes { $0.loadUnaligned(as: rt_msghdr.self) }
        #expect(Int(header.rtm_msglen) == request.count)
        #expect(header.rtm_type == UInt8(RTM_GET))
        #expect(header.rtm_addrs == RTA_DST | RTA_IFP)
        #expect(header.rtm_seq == 3)
        #expect(RouteTable.request("www.apple.com", sequence: 1) == nil)
    }
}

// MARK: Wi-Fi

@Suite struct WiFiSensorTests {
    @Test func joinedLink() {
        #expect(
            WiFiSensor.wifi(joined)
                == NetworkDiagnosis.WiFi(
                    state: "connected", rssiDbm: -61, noiseDbm: -94, snrDb: 33, channel: 36, band: "5GHz",
                    channelWidthMHz: 80, phyMode: "802.11ax", transmitRateMbps: 864, security: "wpa3Personal",
                    nearby: .init(networks: 3, sameChannel: 2, overlappingChannel: nil)))
    }

    @Test func notJoinedOffAndAbsent() {
        #expect(WiFiSensor.wifi(.absent) == .init(state: "unavailable"))
        var off = joined
        off.powerOn = false
        #expect(WiFiSensor.wifi(off) == .init(state: "off"))
        var idle = joined
        idle.channel = nil
        idle.phyMode = 0
        #expect(WiFiSensor.wifi(idle) == .init(state: "notConnected"))
    }

    /// CoreWLAN's 0 means it couldn't measure: null, never 0 dBm.
    @Test func unknownValuesAreNull() {
        var link = joined
        link.noise = 0
        link.transmitRate = 0
        link.security = Int.max
        link.channel = .init(number: 0, band: 0, width: 0)
        link.scanned = nil
        let wifi = WiFiSensor.wifi(link)
        #expect(wifi.noiseDbm == nil)
        #expect(wifi.snrDb == nil)
        #expect(wifi.transmitRateMbps == nil)
        #expect(wifi.security == "unknown")
        #expect(wifi.channel == nil)
        #expect(wifi.band == nil)
        #expect(wifi.channelWidthMHz == nil)
        #expect(wifi.nearby == nil)
    }

    /// On 2.4 GHz, channels less than five apart overlap; 1, 6 and 11 don't.
    @Test func overlappingChannelsOn24GHz() {
        let own = WiFiReading.Channel(number: 6, band: 1, width: 1)
        let scanned =
            [1, 3, 6, 6, 9, 11].map { WiFiReading.Channel(number: $0, band: 1, width: 1) }
            + [.init(number: 6, band: 3, width: 1)]
        #expect(
            WiFiSensor.nearby(scanned, around: own)
                == .init(networks: 7, sameChannel: 2, overlappingChannel: 2))
    }

    @Test func names() {
        #expect((0...16).map(WiFiSensor.security).count == 17)
        #expect(WiFiSensor.security(0) == "none")
        #expect(WiFiSensor.security(1) == "wep")
        #expect(WiFiSensor.security(4) == "wpa2Personal")
        #expect(WiFiSensor.security(13) == "wpa3Transition")
        #expect(WiFiSensor.security(99) == "unknown")
        #expect(WiFiSensor.phyMode(4) == "802.11n")
        #expect(WiFiSensor.phyMode(7) == "802.11be")
        #expect(WiFiSensor.phyMode(0) == nil)
        #expect(WiFiSensor.band(1) == "2.4GHz")
        #expect(WiFiSensor.band(3) == "6GHz")
        #expect(WiFiSensor.width(4) == 160)
        #expect(WiFiSensor.width(5) == nil)
    }
}

// MARK: Probes

@Suite struct LatencyProbeTests {
    @Test func figures() {
        let probe = LatencyProbe.probe(target: "1.1.1.1", roundTrips: [10, nil, 12, 11.04, 30])
        #expect(
            probe
                == NetworkDiagnosis.Probe(
                    target: "1.1.1.1", sent: 5, received: 4, lossPercent: 20, minMs: 10, medianMs: 11.5, maxMs: 30,
                    jitterMs: 7.3))
        let odd = LatencyProbe.probe(target: "1.1.1.1", roundTrips: [3, 9, 4])
        #expect(odd.medianMs == 4)
    }

    @Test func noReplyAndNothingSent() {
        let lost = LatencyProbe.probe(target: "192.168.1.1", roundTrips: [nil, nil, nil])
        #expect(lost.sent == 3)
        #expect(lost.received == 0)
        #expect(lost.lossPercent == 100)
        #expect(lost.minMs == nil)
        #expect(lost.medianMs == nil)
        #expect(lost.jitterMs == nil)
        let one = LatencyProbe.probe(target: "192.168.1.1", roundTrips: [nil, 7])
        #expect(one.jitterMs == nil)
        #expect(one.lossPercent == 50)
        let none = LatencyProbe.probe(target: "192.168.1.1", roundTrips: [])
        #expect(none.sent == 0)
        #expect(none.lossPercent == nil)
    }

    @Test func echoRequestAndReply() {
        let payload: [UInt8] = Array(1...16)
        let request = LatencyProbe.request(identifier: 0xBEEF, sequence: 3, payload: payload)
        #expect(request.count == 24)
        #expect(request[0] == 8)
        #expect(LatencyProbe.checksum(request) == 0)  // A valid checksum sums to zero.
        var reply = request
        reply[0] = 0
        // As macOS delivers it: with a 20-byte IPv4 header.
        let header: [UInt8] = [0x45, 0, 0, 44, 0, 0, 0, 0, 64, 1, 0, 0, 1, 1, 1, 1, 192, 168, 1, 20]
        #expect(LatencyProbe.sequence(ofReply: header + reply, identifier: 0xBEEF, payload: payload) == 3)
        #expect(LatencyProbe.sequence(ofReply: reply, identifier: 0xBEEF, payload: payload) == 3)
        // Another process's echo, a request, a wrong payload, a truncated packet.
        #expect(LatencyProbe.sequence(ofReply: header + reply, identifier: 0xBEEE, payload: payload) == nil)
        #expect(LatencyProbe.sequence(ofReply: header + request, identifier: 0xBEEF, payload: payload) == nil)
        #expect(
            LatencyProbe.sequence(ofReply: reply, identifier: 0xBEEF, payload: Array(repeating: 0, count: 16)) == nil)
        #expect(LatencyProbe.sequence(ofReply: Array(reply.prefix(10)), identifier: 0xBEEF, payload: payload) == nil)
        #expect(LatencyProbe.sequence(ofReply: [0x41] + reply, identifier: 0xBEEF, payload: payload) == nil)
    }

    @Test func openRefusesWhatIsntAnIPv4Address() {
        #expect(LatencyProbe.EchoSocket.open("example.com") == nil)
        #expect(LatencyProbe.EchoSocket.open("::1") == nil)
    }

    /// A socket that keeps receiving (other processes' echoes, a flood) can't hold the probe past its deadline: the
    /// deadline is checked while it drains.
    @Test func aFloodCantHoldThePingPastItsDeadline() {
        let started = ContinuousClock.now
        let socket = LatencyProbe.EchoSocket(
            send: { _ in true }, poll: { _ in true },
            receive: {
                // Someone else's packet, for 3 s (so a probe that never checks its deadline fails instead of hanging).
                ContinuousClock.now - started < .seconds(3) ? ([0, 0, 0, 0, 0, 0, 0, 0], false) : nil
            })
        let trips = LatencyProbe.ping(socket, count: 2, interval: .milliseconds(20), wait: .milliseconds(100))
        #expect(ContinuousClock.now - started < .seconds(1))
        #expect(trips.count <= 2)
        #expect(trips.allSatisfy { $0 == nil })
    }

    /// Once nobody waits for it, the probe stops sending and returns.
    @Test func aStopEndsThePing() {
        let sent = Mutex(0)
        let socket = LatencyProbe.EchoSocket(
            send: { _ in
                sent.withLock { $0 += 1 }
                return true
            },
            poll: { milliseconds in
                usleep(UInt32(milliseconds) * 1000)
                return false
            },
            receive: { nil })
        let started = ContinuousClock.now
        let trips = LatencyProbe.ping(
            socket, count: 5, interval: .milliseconds(200), wait: .seconds(1), stop: { sent.withLock { $0 } >= 1 })
        #expect(ContinuousClock.now - started < .milliseconds(500))
        #expect(sent.withLock { $0 } == 1)
        #expect(trips == [nil])
    }

    /// Before each echo the route is checked again: once it changed, nothing more is sent.
    @Test func aRouteThatChangesStopsTheEchoes() {
        let sent = Mutex(0)
        let checks = Mutex(0)
        let socket = LatencyProbe.EchoSocket(
            send: { _ in
                sent.withLock { $0 += 1 }
                return true
            },
            poll: { milliseconds in
                usleep(UInt32(milliseconds) * 1000)
                return false
            },
            receive: { nil })
        let started = ContinuousClock.now
        let trips = LatencyProbe.ping(
            socket, count: 5, interval: .milliseconds(20), wait: .milliseconds(200),
            mayStillSend: {
                checks.withLock { checks in
                    checks += 1
                    return checks <= 2
                }
            })
        #expect(sent.withLock { $0 } == 2)
        #expect(checks.withLock { $0 } == 3)
        #expect(trips.count == 2)
        #expect(ContinuousClock.now - started < .milliseconds(200))
    }

    /// A socket that receives without pause (other processes' echoes) still lets every echo out when it's due.
    @Test func aBusySocketStillSendsEveryEcho() {
        let started = ContinuousClock.now
        let sent = Mutex(0)
        let socket = LatencyProbe.EchoSocket(
            send: { _ in
                sent.withLock { $0 += 1 }
                return true
            },
            poll: { _ in true },
            receive: {
                // Someone else's packet, every 2 ms, for 3 s.
                usleep(2000)
                return ContinuousClock.now - started < .seconds(3) ? ([0, 0, 0, 0, 0, 0, 0, 0], false) : nil
            })
        _ = LatencyProbe.ping(socket, count: 5, interval: .milliseconds(20), wait: .milliseconds(100))
        #expect(sent.withLock { $0 } == 5)
        #expect(ContinuousClock.now - started < .seconds(1))
    }
    @Test func aDelayedPollNeverSendsPastDeadlineAndCancelInCheckStopsSend() {
        // Delayed poll pushes past the deadline after echo 0: echoes 1 and 2 are never sent.
        var sentAfterDelay = 0
        let slowSocket = LatencyProbe.EchoSocket(
            send: { _ in
                sentAfterDelay += 1
                return true
            },
            poll: { _ in
                Thread.sleep(forTimeInterval: 0.08)
                return false
            },
            receive: { nil })
        let delayed = LatencyProbe.ping(
            slowSocket, count: 3, interval: .milliseconds(10), wait: .milliseconds(20))
        #expect(sentAfterDelay == 1)
        #expect(delayed.count == 1)

        // Cancellation triggered inside `mayStillSend` prevents the echo from being sent.
        var sentAfterCancel = 0
        var stopped = false
        let cancelSocket = LatencyProbe.EchoSocket(
            send: { _ in
                sentAfterCancel += 1
                return true
            },
            poll: { _ in false },
            receive: { nil })
        let cancelled = LatencyProbe.ping(
            cancelSocket, count: 3, interval: .milliseconds(10), wait: .milliseconds(50),
            stop: { stopped },
            mayStillSend: {
                stopped = true
                return true
            })
        #expect(sentAfterCancel == 0)
        #expect(cancelled.isEmpty)
    }
}

@Suite struct DNSProbeTests {
    /// The servers are configuration: every one, in order, by kind (mapped IPv4 judged as its IPv4 address), and
    /// nothing is sent to any of them.
    @Test func serversAreListedInOrderByKind() {
        let servers = DNSProbe.servers(
            ["192.168.1.1", "1.0.0.1", "10.8.0.1", "9.9.9.9", "::ffff:192.168.1.53", "::ffff:127.0.0.1", "::1.0.0.1"],
            interfaces: addresses)
        #expect(servers.map(\.kind) == ["local", "public", "private", "public", "local", "loopback", "other"])
    }

    /// A fake resolver: counts its starts, can stall a start until it's released, and gives each session's answers
    /// in turn (one list per wait), then nothing.
    private final class FakeResolver: Sendable {
        let starts = Mutex(0)
        let cancels = Mutex(0)
        let released = Mutex(true)
        let answers: [[DNSProbe.Answer]]
        let resolver: DNSProbe.Resolver

        init(stalls: Bool = false, answers: [[DNSProbe.Answer]] = [[.address]]) {
            self.answers = answers
            released.withLock { $0 = !stalls }
            let state = Box()
            resolver = DNSProbe.Resolver(label: "test.lookup-start") { _ in
                state.fake?.start()
            }
            state.fake = self
        }

        private final class Box: @unchecked Sendable {
            weak var fake: FakeResolver?
        }

        private final class Queue: Sendable {
            private let lists: Mutex<[[DNSProbe.Answer]]>

            init(_ lists: [[DNSProbe.Answer]]) { self.lists = Mutex(lists) }

            func next() -> [DNSProbe.Answer]? { lists.withLock { $0.isEmpty ? nil : $0.removeFirst() } }
        }

        private func start() -> DNSProbe.Session? {
            starts.withLock { $0 += 1 }
            stall(until: released)
            let queue = Queue(answers)
            return DNSProbe.Session(
                next: { milliseconds in
                    if let next = queue.next() { return next }
                    usleep(useconds_t(milliseconds) * 1000)
                    return []
                },
                cancel: { [self] in cancels.withLock { $0 += 1 } })
        }
    }

    /// A lookup asked to stop before it begins never starts one.
    @Test func aStoppedLookupNeverStarts() {
        let fake = FakeResolver()
        #expect(
            DNSProbe.systemLookup("www.apple.com", timeout: .seconds(5), stop: { true }, resolver: fake.resolver) == nil
        )
        usleep(200_000)  // A start would have run on the resolver's queue by now.
        #expect(fake.starts.withLock { $0 } == 0)
    }

    /// A start the resolver never acknowledges can't hold the lookup past its deadline: it returns null then, a lookup
    /// meanwhile doesn't start a second one, and the start, once it comes back, is cancelled.
    @Test func aStalledStartEndsAtTheDeadline() {
        let fake = FakeResolver(stalls: true)
        // A start that's never released fails the test after 5 s instead of hanging it.
        let started = ContinuousClock.now
        #expect(DNSProbe.systemLookup("www.apple.com", timeout: .milliseconds(200), resolver: fake.resolver) == nil)
        #expect(ContinuousClock.now - started < .seconds(1))
        #expect(DNSProbe.systemLookup("www.apple.com", timeout: .milliseconds(200), resolver: fake.resolver) == nil)
        #expect(fake.starts.withLock { $0 } == 1)
        fake.released.withLock { $0 = true }
        let deadline = ContinuousClock.now + .seconds(2)
        while fake.cancels.withLock({ $0 }) == 0, ContinuousClock.now < deadline { usleep(1000) }
        #expect(fake.cancels.withLock { $0 } == 1)
        // The resolver is free again: the next lookup starts and answers.
        #expect(DNSProbe.systemLookup("www.apple.com", timeout: .seconds(1), resolver: fake.resolver) != nil)
        #expect(fake.starts.withLock { $0 } == 2)
    }

    /// No record for one family isn't a failed lookup: the other family's address still counts. Both without one is.
    @Test func aNegativeAnswerForOneFamilyWaitsForTheOther() {
        let mixed = FakeResolver(answers: [[.noSuchRecord(family: AF_INET6)], [], [.address]])
        #expect(DNSProbe.systemLookup("www.apple.com", timeout: .seconds(1), resolver: mixed.resolver) != nil)
        let neither = FakeResolver(answers: [[.noSuchRecord(family: AF_INET6)], [.noSuchRecord(family: AF_INET)]])
        let started = ContinuousClock.now
        #expect(DNSProbe.systemLookup("www.apple.com", timeout: .seconds(1), resolver: neither.resolver) == nil)
        #expect(ContinuousClock.now - started < .milliseconds(500))
        #expect(neither.cancels.withLock { $0 } == 1)
    }

    /// The live lookup, stopped: it returns at once without starting.
    @Test func aStoppedLookupReturnsAtOnce() {
        let started = ContinuousClock.now
        #expect(DNSProbe.systemLookup("www.apple.com", timeout: .seconds(5), stop: { true }) == nil)
        #expect(ContinuousClock.now - started < .milliseconds(500))
    }
}

@Suite struct FirewallSensorTests {
    @Test func macOS27() {
        let off = """
            Firewall is disabled. (State = 0)
            Firewall stealth mode is off
            Firewall has block all state set to disabled.

            """
        #expect(FirewallSensor.parse(off) == .init(enabled: false, stealthMode: false, blockAll: false))
        let on = """
            Firewall is enabled. (State = 1)
            Firewall stealth mode is on
            Firewall has block all state set to enabled.
            """
        #expect(FirewallSensor.parse(on) == .init(enabled: true, stealthMode: true, blockAll: true))
        #expect(
            FirewallSensor.parse("Firewall is blocking all non-essential incoming connections. (State = 2)")
                == .init(enabled: true, stealthMode: nil, blockAll: true))
    }

    @Test func olderWording() {
        #expect(
            FirewallSensor.parse("Firewall is enabled.\nStealth mode enabled\nBlock all DISABLED!\n")
                == .init(enabled: true, stealthMode: true, blockAll: false))
    }

    @Test func unrecognizedOutputIsUnreadable() {
        #expect(FirewallSensor.parse("") == nil)
        #expect(FirewallSensor.parse("usage: socketfilterfw …") == nil)
    }
}

// MARK: Diagnoser and service

@Suite struct NetworkDiagnoserTests {
    @Test func everythingInOneReply() async {
        let log = SendLog()
        let diagnoser = NetworkDiagnoser(
            calls: calls(
                log: log,
                echo: { target, _ in target == LatencyProbe.internetTarget ? [20, 21, 22, 23, 24] : [2, 3, 2, 3, 2] }))
        let diagnosis = await diagnoser.diagnose(throughput: { quiet }, speedTest: idle)
        #expect(diagnosis.connection?.type == "wifi")
        #expect(diagnosis.connection?.router == "192.168.1.1")
        #expect(diagnosis.wifi?.security == "wpa3Personal")
        #expect(diagnosis.latency.router == nil)
        #expect(diagnosis.latency.routerSkipped == "localNetworkPrivacy")
        #expect(diagnosis.latency.internet?.medianMs == 22)
        #expect(
            diagnosis.dns
                == .init(
                    name: "www.apple.com", lookupMs: 12.34,
                    servers: [.init(kind: "local"), .init(kind: "public")]))
        #expect(diagnosis.vpn == .init(active: false, internetViaTunnel: false, interfaces: []))
        #expect(diagnosis.proxy == NetworkDiagnosis.Proxy.disabled)
        #expect(diagnosis.firewall == .init(enabled: true, stealthMode: nil, blockAll: nil))
        #expect(diagnosis.throughput == quiet)
        #expect(diagnosis.speedTest == idle)
    }

    /// Nothing is sent to the local network, so macOS never asks for Local Network access: not the router, no DNS
    /// server, not even the internet target when it's on a local network, and nothing at all when the interfaces
    /// can't be read.
    @Test func nothingGoesToTheLocalNetwork() async {
        let log = SendLog()
        _ = await NetworkDiagnoser(calls: calls(log: log)).diagnose(throughput: { quiet }, speedTest: idle)
        #expect(log.all == ["1.1.1.1"])  // The echoes only.
        for address in log.all { #expect(!NetworkAddress.isLocal(address, interfaces: addresses)) }

        let onLink = [
            InterfaceAddress(interface: "en0", flags: up, family: AF_INET, address: "1.1.1.20", prefixLength: 24)
        ]
        let strangeLog = SendLog()
        let strange = await NetworkDiagnoser(calls: calls(connection: reading(addresses: onLink), log: strangeLog))
            .diagnose(throughput: { quiet }, speedTest: idle)
        #expect(!strangeLog.all.contains("1.1.1.1"))
        #expect(strange.latency.internet == nil)

        let blindLog = SendLog()
        let blind = await NetworkDiagnoser(calls: calls(connection: reading(addresses: nil), log: blindLog))
            .diagnose(throughput: { quiet }, speedTest: idle)
        #expect(blindLog.all.isEmpty)
        #expect(blind.latency.internet == nil)
        #expect(blind.dns.servers?.map(\.kind) == ["local", "local"])
    }

    /// An explicit host route for `1.1.1.1` straight out of the Wi-Fi port (no router) makes it local even though its
    /// address isn't on the Wi-Fi's network: nothing is sent to it, and the reply says why. The VPN reading comes from
    /// the same route.
    @Test func anOnLinkRouteSendsNothing() async {
        let log = SendLog()
        let diagnosis = await NetworkDiagnoser(calls: calls(routes: { _ in onLinkHost }, log: log))
            .diagnose(throughput: { quiet }, speedTest: idle)
        #expect(log.all.isEmpty)
        #expect(diagnosis.latency.internet == nil)
        #expect(diagnosis.latency.internetSkipped == "localNetworkPrivacy")
        #expect(diagnosis.vpn?.internetViaTunnel == false)
    }

    /// No route to read: nothing is sent, and the reply says the route is unknown.
    @Test func anUnknownRouteSendsNothing() async {
        let log = SendLog()
        let diagnosis = await NetworkDiagnoser(calls: calls(routes: { _ in nil }, log: log))
            .diagnose(throughput: { quiet }, speedTest: idle)
        #expect(log.all.isEmpty)
        #expect(diagnosis.latency.internet == nil)
        #expect(diagnosis.latency.internetSkipped == "routeUnknown")
        #expect(diagnosis.vpn?.internetViaTunnel == nil)
    }

    /// The route changed between the check and the first echo: the probe sends nothing and says so.
    @Test func aRouteThatChangesBeforeTheProbeSendsNothing() async {
        let log = SendLog()
        let lookups = Mutex(0)
        let diagnosis = await NetworkDiagnoser(
            calls: calls(
                routes: { destination in
                    guard destination == LatencyProbe.internetTarget else { return viaRouter }
                    return lookups.withLock { lookups in
                        lookups += 1
                        return lookups == 1 ? viaRouter : onLinkHost
                    }
                }, log: log)
        ).diagnose(throughput: { quiet }, speedTest: idle)
        #expect(!log.all.contains(LatencyProbe.internetTarget))
        #expect(diagnosis.latency.internet == nil)
        #expect(diagnosis.latency.internetSkipped == "routeChanged")
    }

    /// A direct route over the VPN's tunnel is allowed, but once its source address is the Wi-Fi port's, the next
    /// echo doesn't go out: the recheck judges the route as the first verdict did.
    @Test func aTunnelRouteWhoseSourceMovesStopsTheProbe() async {
        let tunnel = Route(flags: RTF_UP | RTF_HOST, interface: "utun4", gateway: .link, source: "172.30.2.72")
        let moved = Route(flags: tunnel.flags, interface: "utun4", gateway: .link, source: "192.168.1.20")
        let log = SendLog()
        let lookups = Mutex(0)
        let diagnosis = await NetworkDiagnoser(
            calls: calls(
                connection: reading(addresses: vpnAddresses, internetRoute: tunnel),
                routes: { _ in
                    lookups.withLock { lookups in
                        lookups += 1
                        return lookups == 1 ? tunnel : moved
                    }
                }, log: log)
        ).diagnose(throughput: { quiet }, speedTest: idle)
        #expect(log.all.isEmpty)
        #expect(diagnosis.latency.internetSkipped == "routeChanged")
    }

    /// Reads that fail are null; nothing is made up.
    @Test func failedReadsAreNull() async {
        let diagnoser = NetworkDiagnoser(
            calls: calls(
                connection: reading(path: nil, store: nil, addresses: nil, proxy: nil, internetRoute: nil),
                wifi: nil, echo: { _, _ in nil }, lookup: nil, firewall: nil))
        let diagnosis = await diagnoser.diagnose(throughput: { quiet }, speedTest: idle)
        #expect(diagnosis.connection == nil)
        #expect(diagnosis.wifi == nil)
        // The interfaces unreadable: every address but loopback counts as local, so nothing was sent.
        #expect(diagnosis.latency == .init(internet: nil, internetSkipped: "localNetworkPrivacy"))
        #expect(diagnosis.dns == .init(name: "www.apple.com", lookupMs: nil, servers: nil))
        #expect(diagnosis.vpn == nil)
        #expect(diagnosis.proxy == nil)
        #expect(diagnosis.firewall == nil)
    }

    /// A stalled read times out as null without holding up the rest of the reply.
    @Test func aStalledReadTimesOut() async {
        let released = Mutex(false)
        var stalled = calls()
        stalled.wifi = .init(read: {
            stall(until: released)
            return joined
        })
        let diagnoser = NetworkDiagnoser(
            calls: stalled, readTimeout: .milliseconds(100), probeTimeout: .milliseconds(500))
        let started = ContinuousClock.now
        let diagnosis = await diagnoser.diagnose(throughput: { quiet }, speedTest: idle)
        released.withLock { $0 = true }
        #expect(ContinuousClock.now - started < .seconds(2))
        #expect(diagnosis.wifi == nil)
        #expect(diagnosis.connection?.type == "wifi")
        #expect(diagnosis.latency.internet != nil)
    }

    /// The dynamic store stalling nulls only what comes from it (the router, the DNS servers): the path, the
    /// addresses and the proxy settings, read on their own, still come through.
    @Test func aStalledStoreNullsOnlyItsOwnPart() async throws {
        let released = Mutex(false)
        var stalled = calls()
        stalled.connection.store = {
            stall(until: released)
            return store
        }
        let diagnoser = NetworkDiagnoser(
            calls: stalled, readTimeout: .milliseconds(100), probeTimeout: .milliseconds(500))
        let diagnosis = await diagnoser.diagnose(throughput: { quiet }, speedTest: idle)
        released.withLock { $0 = true }
        let connection = try #require(diagnosis.connection)
        #expect(connection.type == "wifi")
        #expect(connection.online == true)
        #expect(connection.ipv4Address == "192.168.1.20")
        #expect(connection.router == nil)
        #expect(diagnosis.proxy == NetworkDiagnosis.Proxy.disabled)
        #expect(diagnosis.vpn?.active == false)
        #expect(diagnosis.dns.servers == nil)
        #expect(diagnosis.latency.internet != nil)
    }

    /// A probe that outlives its request stops, so the next request gets a fresh probe instead of a timeout.
    @Test func aProbeNobodyWaitsForStopsAndTheNextRequestIsServed() async {
        let probes = Mutex(0)
        let diagnoser = NetworkDiagnoser(
            calls: calls(echo: { _, stop in
                let number = probes.withLock { probes in
                    probes += 1
                    return probes
                }
                guard number == 1 else { return [9] }
                // The first probe hangs until it's told to stop (or 5 s, so a probe never stopped fails the test).
                let deadline = ContinuousClock.now + .seconds(5)
                while !stop(), ContinuousClock.now < deadline { usleep(1000) }
                return [nil]
            }), probeTimeout: .milliseconds(300))
        let first = await diagnoser.diagnose(throughput: { quiet }, speedTest: idle)
        #expect(first.latency.internet == nil)
        let second = await diagnoser.diagnose(throughput: { quiet }, speedTest: idle)
        #expect(second.latency.internet?.medianMs == 9)
    }

    /// A system resolver lookup that stalls is stopped once its request times out, so it doesn't hold the lookup's
    /// queue: the next request gets a fresh lookup instead of waiting behind it.
    @Test func aStalledLookupIsStoppedAndTheNextRequestIsServed() async {
        let lookups = Mutex(0)
        var stalling = calls()
        stalling.dns.lookup = { _, stop in
            let number = lookups.withLock { lookups in
                lookups += 1
                return lookups
            }
            guard number == 1 else { return 4.2 }
            // The first lookup stalls until it's stopped (or 5 s, so a lookup never stopped fails the test).
            let deadline = ContinuousClock.now + .seconds(5)
            while !stop(), ContinuousClock.now < deadline { usleep(1000) }
            return nil
        }
        let diagnoser = NetworkDiagnoser(calls: stalling, probeTimeout: .milliseconds(300))
        let first = await diagnoser.diagnose(throughput: { quiet }, speedTest: idle)
        #expect(first.dns.lookupMs == nil)
        let started = ContinuousClock.now
        let second = await diagnoser.diagnose(throughput: { quiet }, speedTest: idle)
        #expect(second.dns.lookupMs == 4.2)
        #expect(ContinuousClock.now - started < .seconds(2))
    }

    /// Per-echo route rechecks share the same serial route slot as initial route reads: a stalled recheck never
    /// runs concurrently with an overlapping diagnosis, which fails closed (`routeUnknown`), and recovers once free.
    @Test func overlappingDiagnosesShareRouteSlotAndFailClosedDuringStalledRecheck() async throws {
        let state = Mutex((calls: 0, active: 0, maxActive: 0, stalled: false))
        let releaseStall = DispatchSemaphore(value: 0)
        var testCalls = calls()
        testCalls.connection.route = { _ in
            let callNumber = state.withLock { s -> Int in
                s.calls += 1
                s.active += 1
                s.maxActive = max(s.maxActive, s.active)
                return s.calls
            }
            defer { state.withLock { $0.active -= 1 } }
            if callNumber == 2 {
                // Stall the per-echo route recheck until the overlapping diagnosis has finished.
                state.withLock { $0.stalled = true }
                _ = releaseStall.wait(timeout: .now() + .seconds(5))
            }
            return viaRouter
        }
        testCalls.latency.echo = { _, _, mayStillSend in
            guard mayStillSend() else { return [] }
            return [5]
        }
        let diagnoser = NetworkDiagnoser(
            calls: testCalls, readTimeout: .milliseconds(150), probeTimeout: .milliseconds(500))

        let firstTask = Task { await diagnoser.diagnose(throughput: { quiet }, speedTest: idle) }
        let waitDeadline = ContinuousClock.now + .seconds(2)
        while !state.withLock({ $0.stalled }), ContinuousClock.now < waitDeadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(state.withLock { $0.stalled })

        // While the first diagnosis's per-echo recheck is stalled, an overlapping diagnosis must not start
        // a concurrent route lookup and must fail closed.
        let second = await diagnoser.diagnose(throughput: { quiet }, speedTest: idle)
        #expect(second.latency.internet == nil)
        #expect(second.latency.internetSkipped == NetworkDiagnosis.Skip.routeUnknown)

        let first = await firstTask.value
        #expect(first.latency.internet == nil)
        #expect(first.latency.internetSkipped == NetworkDiagnosis.Skip.routeChanged)

        releaseStall.signal()

        // Once the stalled lookup returns, the slot is free again.
        let third = await diagnoser.diagnose(throughput: { quiet }, speedTest: idle)
        #expect(third.latency.internet?.medianMs == 5)
        #expect(state.withLock { $0.maxActive } == 1)
    }
}

@Suite struct NetworkDiagnoseServiceTests {
    private func service(_ calls: NetworkDiagnoser.Calls) -> NetworkDiagnoseService {
        let sampler = NetworkStatsSampler(
            calls: .init(counters: { [InterfaceCounters(name: "en0", received: 0, sent: 0)] }, sleep: { _ in }))
        // Never asked to run a test: the diagnosis only reads its state.
        let speedTest = SpeedTestCoordinator()
        return NetworkDiagnoseService(diagnoser: NetworkDiagnoser(calls: calls), sampler: sampler, speedTest: speedTest)
    }

    private func encoded(_ reply: IPCReply) throws -> (json: [String: Any], text: String) {
        guard case .data(let data) = reply else { throw ReplyError(reply: reply) }
        let bytes = try WholeJSON.makeEncoder().encode(data)
        let json = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        return (json, String(decoding: bytes, as: UTF8.self))
    }

    private struct ReplyError: Error {
        var reply: IPCReply
    }

    @Test func repliesWithEveryFieldNullsIncluded() async throws {
        var notJoined = joined
        notJoined.powerOn = false
        let reply = await service(
            calls(wifi: notJoined, echo: { _, _ in [nil, nil] }, lookup: nil, firewall: nil)
        ).respond(to: NetworkDiagnoseService.method, params: .null)
        let (json, _) = try encoded(reply)
        #expect(
            Set(json.keys) == [
                "sampledAt", "connection", "wifi", "latency", "dns", "vpn", "proxy", "firewall", "throughput",
                "speedTest",
            ])
        #expect(json["firewall"] is NSNull)
        // Off: only the state, no link fields.
        #expect((json["wifi"] as? [String: Any])?.keys.sorted() == ["state"])
        let latency = try #require(json["latency"] as? [String: Any])
        #expect(latency["router"] is NSNull)
        #expect(latency["routerSkipped"] as? String == "localNetworkPrivacy")
        let internet = try #require(latency["internet"] as? [String: Any])
        #expect(internet["received"] as? Int == 0)
        #expect(internet["medianMs"] is NSNull)
        #expect(internet["jitterMs"] is NSNull)
        let dns = try #require(json["dns"] as? [String: Any])
        #expect(dns["lookupMs"] is NSNull)
        let servers = try #require(dns["servers"] as? [[String: Any]])
        #expect(
            servers.map { $0.keys.sorted() } == [["kind"], ["kind"]])
        let connection = try #require(json["connection"] as? [String: Any])
        #expect(connection.count == 10)
        #expect((json["vpn"] as? [String: Any])?.keys.sorted() == ["active", "interfaces", "internetViaTunnel"])
        #expect(latency.keys.sorted() == ["internet", "internetSkipped", "router", "routerSkipped"])
        #expect(latency["internetSkipped"] is NSNull)
        // Round trip: the CLI decodes what the app sends.
        guard case .data(let data) = reply else { return }
        let decoded = try WholeJSON.decode(NetworkDiagnosis.self, from: data)
        #expect(decoded.wifi == .init(state: "off"))
        #expect(decoded.latency.internet?.sent == 2)
    }

    @Test func aConnectedWiFiHasEveryLinkField() async throws {
        let (json, text) = try encoded(
            await service(calls()).respond(to: NetworkDiagnoseService.method, params: .null))
        let wifi = try #require(json["wifi"] as? [String: Any])
        #expect(wifi.count == 11)
        #expect((wifi["nearby"] as? [String: Any])?["overlappingChannel"] is NSNull)
        // Never a name, a BSSID or a hardware address.
        for key in ["\"ssid\"", "\"bssid\"", "\"macAddress\"", "\"publicIP\"", "\"address\""] {
            #expect(!text.contains(key))
        }
    }

    /// A Mac with a public IPv4 address, a public router, a global IPv6 address whose interface identifier encodes a
    /// MAC address (EUI-64), and DNS servers that are the ISP's, public and link-local: none of the addresses, and
    /// nothing of the hardware address, reaches the reply.
    @Test func sensitiveAddressesNeverReachTheReply() async throws {
        let (json, text) = try encoded(
            await service(sensitiveCalls).respond(to: NetworkDiagnoseService.method, params: .null))
        for secret in sensitiveValues { #expect(!text.contains(secret), "\(secret) is in the reply") }
        let connection = try #require(json["connection"] as? [String: Any])
        #expect(connection["ipv4Address"] is NSNull)
        #expect(connection["ipv4AddressKind"] as? String == "public")
        #expect(connection["router"] is NSNull)
        #expect(connection["routerKind"] as? String == "public")
        #expect(connection["hasIPv6"] as? Bool == true)
        let servers = try #require((json["dns"] as? [String: Any])?["servers"] as? [[String: Any]])
        #expect(servers.compactMap { $0["kind"] as? String } == ["local", "public", "local"])
    }

    @Test func otherMethodsAreUnsupported() async {
        let reply = await service(calls()).respond(to: "net.other", params: .null)
        #expect(reply == .unsupported("net.other"))
    }
}

/// Values that must never cross IPC: a public IPv4 address and its router, a global IPv6 address with an EUI-64
/// interface identifier (MAC `a8:bb:cc:dd:ee:ff`), the ISP's DNS server, and a link-local DNS server with the same
/// identifier. `NetDiagnoseCommandTests` checks the human output with the same values.
private let sensitiveValues = [
    "17.5.7.9", "17.5.7.1", "17.5.7.53", "2001:db8:1:0:a8bb:ccff:fedd:eeff", "a8bb", "ccff:fedd",
]

private let sensitiveCalls: NetworkDiagnoser.Calls = {
    let exposed = [
        InterfaceAddress(interface: "en0", flags: up, family: AF_INET, address: "17.5.7.9", prefixLength: 24),
        InterfaceAddress(
            interface: "en0", flags: up, family: AF_INET6, address: "2001:db8:1:0:a8bb:ccff:fedd:eeff",
            prefixLength: 64),
        InterfaceAddress(
            interface: "en0", flags: up, family: AF_INET6, address: "fe80::a8bb:ccff:fedd:eeff%en0", prefixLength: 64),
    ]
    let ispStore = StoreReading(
        primaryInterface: "en0", routers: ["en0": "17.5.7.1"],
        dnsServers: ["17.5.7.53", "2001:4860:4860::8888", "fe80::a8bb:ccff:fedd:eeff%en0"])
    return calls(connection: reading(store: ispStore, addresses: exposed))
}()
