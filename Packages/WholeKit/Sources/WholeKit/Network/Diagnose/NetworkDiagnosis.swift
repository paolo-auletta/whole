import Foundation

/// What `whole net diagnose` reports (docs/CLI.md): the connection, the Wi-Fi link, latency to the internet (the
/// router isn't probed: Local Network privacy), DNS, VPN, proxy and firewall state, the throughput during the probes and the last speed test. Read on
/// demand, read-only. Never the Wi-Fi name, a BSSID, a MAC address, a public or global IPv6 address, or a DNS server's
/// address (docs/research/NETWORK-DIAGNOSE.md).
///
/// A documented field that applies but couldn't be read is `null`, never a made-up 0 (docs/CLI.md, "Field
/// conventions"), so every `encode(to:)` here writes its optionals as `null` rather than leaving them out.
public struct NetworkDiagnosis: Codable, Sendable, Equatable {
    /// When the diagnosis was complete: after every read returned or timed out.
    public var sampledAt: Date
    /// Null when the network state couldn't be read.
    public var connection: Connection?
    /// Null when CoreWLAN couldn't be read.
    public var wifi: WiFi?
    public var latency: Latency
    public var dns: DNS
    /// Null when the interfaces couldn't be read.
    public var vpn: VPN?
    /// Null when the proxy settings couldn't be read.
    public var proxy: Proxy?
    /// Null when the firewall's state couldn't be read.
    public var firewall: Firewall?
    /// The traffic measured while the probes ran, as `whole net` reports it.
    public var throughput: NetworkStatus.Throughput
    /// The speed test's state and last result, as `whole net` reports them.
    public var speedTest: NetworkStatus.SpeedTest

    public init(
        sampledAt: Date, connection: Connection?, wifi: WiFi?, latency: Latency, dns: DNS, vpn: VPN?, proxy: Proxy?,
        firewall: Firewall?, throughput: NetworkStatus.Throughput, speedTest: NetworkStatus.SpeedTest
    ) {
        self.sampledAt = sampledAt
        self.connection = connection
        self.wifi = wifi
        self.latency = latency
        self.dns = dns
        self.vpn = vpn
        self.proxy = proxy
        self.firewall = firewall
        self.throughput = throughput
        self.speedTest = speedTest
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(sampledAt, forKey: .sampledAt)
        try container.encode(connection, forKey: .connection)
        try container.encode(wifi, forKey: .wifi)
        try container.encode(latency, forKey: .latency)
        try container.encode(dns, forKey: .dns)
        try container.encode(vpn, forKey: .vpn)
        try container.encode(proxy, forKey: .proxy)
        try container.encode(firewall, forKey: .firewall)
        try container.encode(throughput, forKey: .throughput)
        try container.encode(speedTest, forKey: .speedTest)
    }

    /// The link the Mac uses to reach the internet: its physical interface (under a VPN, the one the tunnel rides).
    public struct Connection: Codable, Sendable, Equatable {
        /// `wifi`, `ethernet`, `cellular` or `other` (Network framework's interface type). Extensible. Null when the
        /// Mac has no usable interface.
        public var type: String?
        /// The interface's BSD name (`en0`), null with `type`.
        public var interface: String?
        /// Whether macOS considers the internet reachable (`NWPath.status == .satisfied`).
        public var online: Bool?
        /// macOS treats the link as metered: a phone's hotspot or tethering, or a cellular link (`isExpensive`).
        public var expensive: Bool?
        /// Low Data Mode is on for this network (`isConstrained`).
        public var lowDataMode: Bool?
        /// The interface's IPv4 address, only when it's private or link-local (`192.168.1.20`); null otherwise.
        public var ipv4Address: String?
        /// What that address is (`NetworkAddress.IPv4Kind`): `private`, `linkLocal`, `carrierNAT`, `public` or `other`.
        /// Extensible. Null when the interface has no IPv4 address.
        public var ipv4AddressKind: String?
        /// The interface's IPv4 router, only when it's private or link-local; null otherwise.
        public var router: String?
        /// What the router's address is, as `ipv4AddressKind`; null when the interface has no IPv4 router.
        public var routerKind: String?
        /// Whether the interface has a routable (global) IPv6 address. Never the address: it identifies the Mac.
        public var hasIPv6: Bool?

        public init(
            type: String?, interface: String?, online: Bool?, expensive: Bool?, lowDataMode: Bool?,
            ipv4Address: String?, ipv4AddressKind: String?, router: String?, routerKind: String?, hasIPv6: Bool?
        ) {
            self.type = type
            self.interface = interface
            self.online = online
            self.expensive = expensive
            self.lowDataMode = lowDataMode
            self.ipv4Address = ipv4Address
            self.ipv4AddressKind = ipv4AddressKind
            self.router = router
            self.routerKind = routerKind
            self.hasIPv6 = hasIPv6
        }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(type, forKey: .type)
            try container.encode(interface, forKey: .interface)
            try container.encode(online, forKey: .online)
            try container.encode(expensive, forKey: .expensive)
            try container.encode(lowDataMode, forKey: .lowDataMode)
            try container.encode(ipv4Address, forKey: .ipv4Address)
            try container.encode(ipv4AddressKind, forKey: .ipv4AddressKind)
            try container.encode(router, forKey: .router)
            try container.encode(routerKind, forKey: .routerKind)
            try container.encode(hasIPv6, forKey: .hasIPv6)
        }
    }

    /// The Wi-Fi link, from CoreWLAN, without Location: never the network's name or its access point's BSSID.
    public struct WiFi: Codable, Sendable, Equatable {
        /// `connected`, `notConnected` (on, not joined to a network), `off`, or `unavailable` (no Wi-Fi interface).
        /// Extensible. The other fields are there only when `connected`.
        public var state: String
        /// The received signal strength, dBm (closer to 0 is stronger).
        public var rssiDbm: Int?
        /// The noise floor, dBm.
        public var noiseDbm: Int?
        /// Signal minus noise, dB: how far the signal stands out of the noise.
        public var snrDb: Int?
        public var channel: Int?
        /// `2.4GHz`, `5GHz` or `6GHz`. Extensible.
        public var band: String?
        public var channelWidthMHz: Int?
        /// `802.11a`, `b`, `g`, `n` (Wi-Fi 4), `ac` (Wi-Fi 5), `ax` (Wi-Fi 6/6E), `be` (Wi-Fi 7). Extensible.
        public var phyMode: String?
        /// The rate the link last sent at, Mbps (the link's speed, not the internet's).
        public var transmitRateMbps: Double?
        /// The network's security (`wpa2Personal`, `wpa3Personal`, `none`, …). Extensible.
        public var security: String?
        /// Other networks the Mac's last scan saw, null when there's no scan to read.
        public var nearby: Nearby?

        public init(
            state: String, rssiDbm: Int? = nil, noiseDbm: Int? = nil, snrDb: Int? = nil, channel: Int? = nil,
            band: String? = nil, channelWidthMHz: Int? = nil, phyMode: String? = nil, transmitRateMbps: Double? = nil,
            security: String? = nil, nearby: Nearby? = nil
        ) {
            self.state = state
            self.rssiDbm = rssiDbm
            self.noiseDbm = noiseDbm
            self.snrDb = snrDb
            self.channel = channel
            self.band = band
            self.channelWidthMHz = channelWidthMHz
            self.phyMode = phyMode
            self.transmitRateMbps = transmitRateMbps
            self.security = security
            self.nearby = nearby
        }

        public static let connected = "connected"

        /// Only `state` unless connected; then every link field, `null` ones included.
        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(state, forKey: .state)
            guard state == Self.connected else { return }
            try container.encode(rssiDbm, forKey: .rssiDbm)
            try container.encode(noiseDbm, forKey: .noiseDbm)
            try container.encode(snrDb, forKey: .snrDb)
            try container.encode(channel, forKey: .channel)
            try container.encode(band, forKey: .band)
            try container.encode(channelWidthMHz, forKey: .channelWidthMHz)
            try container.encode(phyMode, forKey: .phyMode)
            try container.encode(transmitRateMbps, forKey: .transmitRateMbps)
            try container.encode(security, forKey: .security)
            try container.encode(nearby, forKey: .nearby)
        }

        /// Networks in the Mac's own last Wi-Fi scan (CoreWLAN's cached results: no new scan). Counted per access
        /// point and band, so one router with two names, or a mesh, counts more than once, and the list usually
        /// includes the network the Mac is on.
        public struct Nearby: Codable, Sendable, Equatable {
            public var networks: Int
            /// On the same band and channel as the Mac's network.
            public var sameChannel: Int
            /// On 2.4 GHz only: on a different channel less than five apart, which overlaps. Null on other bands.
            public var overlappingChannel: Int?

            public init(networks: Int, sameChannel: Int, overlappingChannel: Int?) {
                self.networks = networks
                self.sameChannel = sameChannel
                self.overlappingChannel = overlappingChannel
            }

            public func encode(to encoder: any Encoder) throws {
                var container = encoder.container(keyedBy: CodingKeys.self)
                try container.encode(networks, forKey: .networks)
                try container.encode(sameChannel, forKey: .sameChannel)
                try container.encode(overlappingChannel, forKey: .overlappingChannel)
            }
        }
    }

    /// Why a probe sent nothing to an address (`latency.routerSkipped`, `latency.internetSkipped`). Extensible.
    public enum Skip {
        /// Sending to it would be a local network operation, which makes macOS ask for Local Network access: the
        /// address is on a local network, or its route goes straight out a Wi-Fi or Ethernet port with no router in
        /// between.
        public static let localNetworkPrivacy = "localNetworkPrivacy"
        /// The routing table couldn't confirm a route through a router: no route, an unusable one, or the lookup
        /// failed. When in doubt, nothing is sent.
        public static let routeUnknown = "routeUnknown"
        /// The route changed while the probe ran, so it stopped and reports nothing.
        public static let routeChanged = "routeChanged"
        /// Not an address Whole sends to (not numeric, or an IPv4-compatible IPv6 address). `LocalNetworkGuard`'s; the
        /// internet target never has it.
        public static let unsupportedAddress = "unsupportedAddress"
    }

    public struct Latency: Codable, Sendable, Equatable {
        /// To the connection's router. Null when it wasn't measured: see `routerSkipped`.
        public var router: Probe?
        /// Why `router` is null when it wasn't measured: `localNetworkPrivacy` (Whole sends nothing to the local
        /// network, which would make macOS ask for Local Network access). Extensible. Null when it was measured.
        public var routerSkipped: String?
        /// To `LatencyProbe.internetTarget`; null when the probe didn't run, couldn't, or timed out.
        public var internet: Probe?
        /// Why `internet` is null when nothing was sent, or a route change stopped it (`Skip`): `localNetworkPrivacy`,
        /// `routeUnknown`, `routeChanged`. Extensible. Null when the probe ran (or failed for another reason).
        public var internetSkipped: String?

        public static let localNetworkPrivacy = Skip.localNetworkPrivacy

        public init(
            router: Probe? = nil, routerSkipped: String? = Skip.localNetworkPrivacy, internet: Probe?,
            internetSkipped: String? = nil
        ) {
            self.router = router
            self.routerSkipped = routerSkipped
            self.internet = internet
            self.internetSkipped = internetSkipped
        }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(router, forKey: .router)
            try container.encode(routerSkipped, forKey: .routerSkipped)
            try container.encode(internet, forKey: .internet)
            try container.encode(internetSkipped, forKey: .internetSkipped)
        }
    }

    /// A few ICMP echo requests to one address, and what came back.
    public struct Probe: Codable, Sendable, Equatable {
        /// The address probed.
        public var target: String
        public var sent: Int
        public var received: Int
        /// Echoes that got no reply, 0–100. Null when none was sent.
        public var lossPercent: Double?
        /// Round trip times of the replies, ms, one decimal. Null when none came back.
        public var minMs: Double?
        public var medianMs: Double?
        public var maxMs: Double?
        /// The average change between consecutive replies' round trips, ms: how uneven the latency is. Null under two
        /// replies.
        public var jitterMs: Double?

        public init(
            target: String, sent: Int, received: Int, lossPercent: Double?, minMs: Double?, medianMs: Double?,
            maxMs: Double?, jitterMs: Double?
        ) {
            self.target = target
            self.sent = sent
            self.received = received
            self.lossPercent = lossPercent
            self.minMs = minMs
            self.medianMs = medianMs
            self.maxMs = maxMs
            self.jitterMs = jitterMs
        }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(target, forKey: .target)
            try container.encode(sent, forKey: .sent)
            try container.encode(received, forKey: .received)
            try container.encode(lossPercent, forKey: .lossPercent)
            try container.encode(minMs, forKey: .minMs)
            try container.encode(medianMs, forKey: .medianMs)
            try container.encode(maxMs, forKey: .maxMs)
            try container.encode(jitterMs, forKey: .jitterMs)
        }
    }

    public struct DNS: Codable, Sendable, Equatable {
        /// The name looked up (`DNSProbe.name`).
        public var name: String
        /// How long the system resolver took to answer for `name`, ms, one decimal: what apps wait. It may come from
        /// the Mac's own cache (then about a millisecond). Null when the lookup failed or timed out.
        public var lookupMs: Double?
        /// The system's DNS servers, in order, by kind, never by address: configuration only, none of them is asked
        /// directly. Null when they couldn't be read.
        public var servers: [Server]?

        public init(name: String, lookupMs: Double?, servers: [Server]?) {
            self.name = name
            self.lookupMs = lookupMs
            self.servers = servers
        }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(name, forKey: .name)
            try container.encode(lookupMs, forKey: .lookupMs)
            try container.encode(servers, forKey: .servers)
        }

        public struct Server: Codable, Sendable, Equatable {
            /// `local`, `loopback`, `private`, `public` or `other` (`NetworkAddress.ServerKind`). Extensible.
            public var kind: String

            public init(kind: String) {
                self.kind = kind
            }
        }
    }

    /// A VPN tunnel: a point-to-point interface that's up with an address of its own (the system's own tunnels have
    /// only link-local IPv6 addresses).
    public struct VPN: Codable, Sendable, Equatable {
        public var active: Bool
        /// Whether the routing table's route to `1.1.1.1` (the internet probe's target) goes out a tunnel: its
        /// interface (`RouteTable`) is one of `interfaces`. It says that one route only: a VPN can leave `1.1.1.1` out
        /// and still carry web traffic, or the reverse. Null when the route couldn't be read, or its interface can't be
        /// placed.
        public var internetViaTunnel: Bool?
        /// The tunnels' interface names (`utun4`).
        public var interfaces: [String]

        public init(active: Bool, internetViaTunnel: Bool?, interfaces: [String]) {
            self.active = active
            self.internetViaTunnel = internetViaTunnel
            self.interfaces = interfaces
        }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(active, forKey: .active)
            try container.encode(internetViaTunnel, forKey: .internetViaTunnel)
            try container.encode(interfaces, forKey: .interfaces)
        }
    }

    /// Which system proxies are configured (System Settings › Network › Details › Proxies): the settings, not whether
    /// traffic goes through a proxy (a PAC file can answer `DIRECT`). Never the proxies' addresses.
    public struct Proxy: Codable, Sendable, Equatable {
        public var http: Bool
        public var https: Bool
        public var socks: Bool
        /// A proxy auto-configuration (PAC) file is set.
        public var autoConfig: Bool
        /// Auto-discovery (WPAD) is on.
        public var autoDiscovery: Bool

        public init(http: Bool, https: Bool, socks: Bool, autoConfig: Bool, autoDiscovery: Bool) {
            self.http = http
            self.https = https
            self.socks = socks
            self.autoConfig = autoConfig
            self.autoDiscovery = autoDiscovery
        }

        public static let disabled = Proxy(
            http: false, https: false, socks: false, autoConfig: false, autoDiscovery: false)
    }

    /// macOS's application firewall (System Settings › Network › Firewall).
    public struct Firewall: Codable, Sendable, Equatable {
        public var enabled: Bool?
        /// Stealth mode: the Mac doesn't answer probes such as ping.
        public var stealthMode: Bool?
        /// Block all incoming connections.
        public var blockAll: Bool?

        public init(enabled: Bool?, stealthMode: Bool?, blockAll: Bool?) {
            self.enabled = enabled
            self.stealthMode = stealthMode
            self.blockAll = blockAll
        }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(enabled, forKey: .enabled)
            try container.encode(stealthMode, forKey: .stealthMode)
            try container.encode(blockAll, forKey: .blockAll)
        }
    }
}
