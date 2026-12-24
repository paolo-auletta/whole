import Darwin
import Foundation
import Testing
import WholeKit
import WholeTestSupport

@testable import WholeCLICore

private let diagnosis = NetworkDiagnosis(
    sampledAt: Date(timeIntervalSince1970: 1_800_000_000),
    connection: .init(
        type: "wifi", interface: "en0", online: true, expensive: false, lowDataMode: false,
        ipv4Address: "192.168.1.20", ipv4AddressKind: "private", router: "192.168.1.1", routerKind: "private",
        hasIPv6: true),
    wifi: .init(
        state: "connected", rssiDbm: -61, noiseDbm: -94, snrDb: 33, channel: 36, band: "5GHz", channelWidthMHz: 80,
        phyMode: "802.11ax", transmitRateMbps: 864, security: "wpa2Personal",
        nearby: .init(networks: 9, sameChannel: 2, overlappingChannel: nil)),
    latency: .init(
        internet: .init(
            target: "1.1.1.1", sent: 5, received: 4, lossPercent: 20, minMs: 14.2, medianMs: 15.1, maxMs: 15.4,
            jitterMs: 0.4)),
    dns: .init(
        name: "www.apple.com", lookupMs: 0.3,
        servers: [.init(kind: "local"), .init(kind: "public"), .init(kind: "public")]),
    vpn: .init(active: false, internetViaTunnel: false, interfaces: []),
    proxy: .disabled,
    firewall: .init(enabled: true, stealthMode: true, blockAll: false),
    throughput: .init(downloadBitsPerSecond: 1_200_000, uploadBitsPerSecond: 32_000, windowMs: 503),
    speedTest: .init(state: "idle", last: nil, progress: nil))

@Suite struct NetDiagnoseCommandTests {
    private func run(_ arguments: [String], data: JSONValue) async -> (CLIOutcome, FakeClient) {
        let client = FakeClient(data: data)
        let context = CLIContext(
            bundleIdentifier: Flavor.debug.cliBundleIdentifier, supportDirectory: "/nonexistent",
            launcher: FakeLauncher(), makeClient: { _, _ in client })
        return (await WholeCLI.run(arguments: arguments, context: context), client)
    }

    @Test(arguments: [["net", "diagnose", "--json"], ["--json", "net", "diagnose"]])
    func jsonPassesTheAppsDataThrough(_ arguments: [String]) async throws {
        let (outcome, client) = await run(arguments, data: try WholeJSON.value(of: diagnosis))
        #expect(outcome.exitCode == 0)
        #expect(outcome.stderr.isEmpty)
        let object = try #require(jsonObject(outcome.stdout))
        let payload = try #require(object["data"] as? [String: Any])
        #expect((payload["wifi"] as? [String: Any])?["rssiDbm"] as? Int == -61)
        #expect((payload["firewall"] as? [String: Any])?["blockAll"] as? Bool == false)
        #expect(client.requests.withLock { $0 } == ["net.diagnose"])
    }

    @Test func humanOutput() async throws {
        let (outcome, _) = await run(["net", "diagnose"], data: try WholeJSON.value(of: diagnosis))
        #expect(outcome.exitCode == 0)
        #expect(
            outcome.stdout == """
                Connection         Wi-Fi (en0), online
                Address            192.168.1.20, router 192.168.1.1, IPv6
                Wi-Fi signal       -61 dBm, noise -94 dBm (33 dB above it)
                Wi-Fi link         Channel 36 (5 GHz, 80 MHz), 802.11ax, 864 Mbps link
                Wi-Fi security     WPA2 Personal
                Nearby networks    9 seen, 2 on this channel
                Router latency     Not measured (Whole stays off the local network)
                Internet latency   15 ms (14–15 ms) to 1.1.1.1, 20% loss, 0 ms jitter
                DNS lookup         <1 ms (www.apple.com)
                DNS servers        Local, public, public
                VPN                Off
                Proxy settings     None
                Firewall           On, stealth mode
                Download           1.2 Mbps
                Upload             32 Kbps
                Speed test         Not run yet → whole net speedtest

                """)
    }

    @Test func unreadableAddressesAreNotReportedAsAbsent() {
        var bare = diagnosis
        bare.connection = .init(
            type: "ethernet", interface: "en7", online: true, expensive: false, lowDataMode: false,
            ipv4Address: nil, ipv4AddressKind: nil, router: nil, routerKind: nil, hasIPv6: nil)
        let text = NetDiagnoseText.render(bare)
        #expect(text.contains("Address            Couldn't read\n"))
        #expect(!text.contains("No IPv4 address"))
    }

    @Test func humanOutputWhenThingsAreMissing() {
        var bare = diagnosis
        bare.connection = .init(
            type: "ethernet", interface: "en7", online: false, expensive: true, lowDataMode: true, ipv4Address: nil,
            ipv4AddressKind: nil, router: nil, routerKind: nil, hasIPv6: false)
        bare.wifi = .init(state: "off")
        bare.latency = .init(
            routerSkipped: nil,
            internet: .init(
                target: "1.1.1.1", sent: 5, received: 0, lossPercent: 100, minMs: nil, medianMs: nil, maxMs: nil,
                jitterMs: nil))
        bare.dns = .init(name: "www.apple.com", lookupMs: nil, servers: [])
        bare.vpn = .init(active: true, internetViaTunnel: true, interfaces: ["utun4"])
        bare.proxy = .init(http: true, https: true, socks: false, autoConfig: true, autoDiscovery: false)
        bare.firewall = nil
        let text = NetDiagnoseText.render(bare)
        #expect(
            text.contains("Connection         Ethernet (en7), no internet, metered (hotspot or phone), Low Data Mode\n")
        )
        #expect(text.contains("Address            No IPv4 address, no IPv6\n"))
        #expect(text.contains("Wi-Fi              Off\n"))
        #expect(text.contains("Router latency     No router\n"))
        #expect(text.contains("Internet latency   No reply from 1.1.1.1 (5 sent)\n"))
        #expect(text.contains("DNS lookup         Couldn't read\n"))
        #expect(text.contains("DNS servers        None\n"))
        #expect(text.contains("VPN                On (utun4), the route to 1.1.1.1 goes through it\n"))
        #expect(text.contains("Proxy settings     HTTP, HTTPS, auto-config\n"))
        #expect(text.contains("Firewall           Couldn't read\n"))
        bare.vpn = .init(active: true, internetViaTunnel: false, interfaces: ["utun4"])
        #expect(
            NetDiagnoseText.render(bare).contains("VPN                On (utun4), the route to 1.1.1.1 bypasses it\n"))
        bare.vpn = .init(active: true, internetViaTunnel: nil, interfaces: ["utun4"])
        #expect(NetDiagnoseText.render(bare).contains("VPN                On (utun4), route to 1.1.1.1 unknown\n"))
        // The internet probe skipped, and why.
        bare.latency = .init(routerSkipped: nil, internet: nil, internetSkipped: "localNetworkPrivacy")
        #expect(
            NetDiagnoseText.render(bare).contains(
                "Internet latency   Not measured (its route stays on the local network)\n"))
        bare.latency = .init(routerSkipped: nil, internet: nil, internetSkipped: "routeUnknown")
        #expect(NetDiagnoseText.render(bare).contains("Internet latency   Not measured (no route through a router)\n"))
        bare.latency = .init(routerSkipped: nil, internet: nil, internetSkipped: "routeChanged")
        #expect(NetDiagnoseText.render(bare).contains("Internet latency   Not measured (the route changed)\n"))
        bare.latency = .init(routerSkipped: nil, internet: nil)
        #expect(NetDiagnoseText.render(bare).contains("Internet latency   Couldn't read\n"))
        bare.connection = nil
        bare.wifi = nil
        let unread = NetDiagnoseText.render(bare)
        #expect(unread.contains("Connection         Couldn't read\n"))
        #expect(unread.contains("Wi-Fi              Couldn't read\n"))
        #expect(unread.contains("Router latency     Couldn't read\n"))
    }

    /// Addresses that aren't shown read as their kind.
    @Test func hiddenAddressesReadAsTheirKind() {
        var hidden = diagnosis
        hidden.connection?.ipv4Address = nil
        hidden.connection?.ipv4AddressKind = "public"
        hidden.connection?.router = nil
        hidden.connection?.routerKind = "public"
        #expect(
            NetDiagnoseText.render(hidden).contains(
                "Address            Public IPv4 address (not shown), router at a public address (not shown), IPv6\n"))
        hidden.connection?.ipv4AddressKind = "carrierNAT"
        #expect(NetDiagnoseText.render(hidden).contains("Address            Carrier NAT IPv4 address (not shown),"))
        hidden.connection?.ipv4Address = "169.254.3.4"
        hidden.connection?.ipv4AddressKind = "linkLocal"
        #expect(NetDiagnoseText.render(hidden).contains("Address            169.254.3.4 (self-assigned),"))
    }

    /// The human output of a real diagnosis of a Mac with a public IPv4 address and router, a global IPv6 address that
    /// encodes a MAC address, and the ISP's DNS servers: none of those addresses is printed.
    @Test func sensitiveAddressesNeverReachTheHumanOutput() async throws {
        let up = UInt32(IFF_UP | IFF_RUNNING | IFF_BROADCAST)
        let exposed = [
            InterfaceAddress(interface: "en0", flags: up, family: AF_INET, address: "17.5.7.9", prefixLength: 24),
            InterfaceAddress(
                interface: "en0", flags: up, family: AF_INET6, address: "2001:db8:1:0:a8bb:ccff:fedd:eeff",
                prefixLength: 64),
        ]
        let path = PathReading(
            satisfied: true, expensive: false, constrained: false, interfaces: [.init(name: "en0", kind: .ethernet)])
        let store = StoreReading(
            primaryInterface: "en0", routers: ["en0": "17.5.7.1"],
            dnsServers: ["17.5.7.53", "2001:4860:4860::8888", "fe80::a8bb:ccff:fedd:eeff%en0"])
        let diagnoser = NetworkDiagnoser(
            calls: .init(
                connection: .init(
                    path: { path }, store: { store }, addresses: { exposed }, proxy: { .disabled },
                    route: { _ in
                        Route(
                            flags: RTF_UP | RTF_GATEWAY, interface: "en0", gateway: .address("17.5.7.1"),
                            source: "17.5.7.9")
                    }),
                wifi: .init(read: { nil }),
                latency: .init(echo: { _, _, mayStillSend in mayStillSend() ? [12, 13] : [] }),
                dns: .init(lookup: { _, _ in 3 }),
                firewall: .init(output: { nil })))
        let real = await diagnoser.diagnose(
            throughput: { .init(downloadBitsPerSecond: 0, uploadBitsPerSecond: 0, windowMs: 500) },
            speedTest: .init(state: "idle", last: nil, progress: nil))
        let (outcome, _) = await run(["net", "diagnose"], data: try WholeJSON.value(of: real))
        #expect(outcome.exitCode == 0)
        for secret in ["17.5.7", "2001:db8", "a8bb", "ccff:fedd", "2001:4860", "fe80"] {
            #expect(!outcome.stdout.contains(secret), "\(secret) is in the output")
        }
        #expect(outcome.stdout.contains("DNS servers        Local, public, local\n"))
    }

    @Test func securityNames() {
        #expect(NetDiagnoseText.securityName("none") == "None (open network)")
        #expect(NetDiagnoseText.securityName("wpa3Transition") == "WPA2/WPA3 Personal")
        #expect(NetDiagnoseText.securityName("somethingNew") == "Unknown")
    }

    @Test func helpListsIt() async {
        let (net, _) = await run(["net", "--help"], data: .object([:]))
        #expect(net.stdout.contains("diagnose"))
        let (help, _) = await run(["net", "diagnose", "--help"], data: .object([:]))
        #expect(help.stdout.contains("1.1.1.1"))
        #expect(help.stdout.contains("whole net diagnose --json"))
    }
}
