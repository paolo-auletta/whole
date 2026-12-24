import ArgumentParser
import Foundation
import WholeKit

/// `whole net diagnose`: the connection in detail, for finding what makes it slow or unsafe.
struct NetDiagnoseCommand: ParsableCommand, WholeRunnable {
    static let configuration = CommandConfiguration(
        commandName: "diagnose",
        abstract: "Diagnose the connection: link, Wi-Fi signal, latency, DNS, VPN, proxy and firewall.",
        discussion: """
            Starts Whole in the background if needed. Read-only: it changes no setting and runs no speed test.
            Takes about 2 seconds (5 at most) and sends little: 5 pings to 1.1.1.1 (Cloudflare) and one lookup
            of www.apple.com through the system resolver. Nothing goes to an address it can see is on the local
            network, so macOS doesn't ask for Local Network access: no router ping, no DNS server asked directly,
            and a ping goes out only when the routing table shows its route goes through a router (checked again
            right before each one); otherwise it's skipped, with the reason. Never reports the Wi-Fi name, a BSSID, a MAC address, a public IP or
            a DNS server's address.

            OUTPUT (--json)
              data.connection        type ("wifi", "ethernet", "cellular", "other"), interface,
                                     online, expensive (hotspot/tethered), lowDataMode,
                                     ipv4Address and router (private or link-local only),
                                     ipv4AddressKind, routerKind ("private", "linkLocal",
                                     "carrierNAT", "public", "other"), hasIPv6
              data.wifi              state ("connected", "notConnected", "off", "unavailable");
                                     when connected: rssiDbm, noiseDbm, snrDb, channel, band,
                                     channelWidthMHz, phyMode, transmitRateMbps, security,
                                     nearby {networks, sameChannel, overlappingChannel}
              data.latency.internet  target, sent, received, lossPercent, minMs, medianMs,
                                     maxMs, jitterMs (null when it didn't run); internetSkipped
                                     ("localNetworkPrivacy", "routeUnknown", "routeChanged")
              data.latency.router    null: not measured, routerSkipped "localNetworkPrivacy"
              data.dns               name, lookupMs (the system resolver), servers [{kind
                                     ("local", "loopback", "private", "public", "other")}]:
                                     the configured servers in order, none asked directly
              data.vpn               active, internetViaTunnel (whether the route to 1.1.1.1
                                     goes out a tunnel; that route only; null: unknown),
                                     interfaces
              data.proxy             http, https, socks, autoConfig, autoDiscovery: the proxy
                                     settings (a PAC file may still send traffic direct)
              data.firewall          enabled, stealthMode, blockAll
              data.throughput        As `whole net`, measured during the probes
              data.speedTest         As `whole net`: state and the last test
            A value that couldn't be read is null. Enum values may grow; treat unknown ones
            as "unknown".

            EXAMPLES
              whole net diagnose
              whole net diagnose --json
            """
    )

    @OptionGroup var output: OutputOptions

    func execute(in context: CLIContext, flavor: Flavor) async throws(WholeError) -> CommandOutput {
        // Server worst-case is `readTimeout + probeTimeout` (5 s); give 8 s so partial diagnoses always arrive.
        let data = try await AppLink(context: context, flavor: flavor).request(
            NetworkDiagnoseService.method, timeout: .seconds(8))
        return CommandOutput(data: data) { () throws(WholeError) -> String in
            do {
                return NetDiagnoseText.render(try WholeJSON.decode(NetworkDiagnosis.self, from: data))
            } catch {
                throw WholeError(.internal, "Couldn't read the app's network diagnosis: \(error)")
            }
        }
    }
}

/// Human output for `whole net diagnose`: one aligned row per fact, no color.
enum NetDiagnoseText {
    private static let unreadable = SysStatsText.unreadable

    static func render(_ diagnosis: NetworkDiagnosis, now: Date = Date()) -> String {
        var lines = connection(diagnosis.connection)
        lines += wifi(diagnosis.wifi)
        lines.append(TextRow.row("Router latency", routerLatency(diagnosis)))
        lines.append(TextRow.row("Internet latency", internetLatency(diagnosis.latency)))
        lines += dns(diagnosis.dns)
        lines.append(TextRow.row("VPN", vpn(diagnosis.vpn)))
        lines.append(TextRow.row("Proxy settings", proxy(diagnosis.proxy)))
        lines.append(TextRow.row("Firewall", firewall(diagnosis.firewall)))
        // The throughput and the speed test, as `whole net` shows them.
        let status = NetworkStatus(
            sampledAt: diagnosis.sampledAt, throughput: diagnosis.throughput, speedTest: diagnosis.speedTest)
        return lines.joined(separator: "\n") + "\n" + NetText.render(status, now: now)
    }

    private static func connection(_ connection: NetworkDiagnosis.Connection?) -> [String] {
        guard let connection else { return [TextRow.row("Connection", unreadable)] }
        guard let type = connection.type else { return [TextRow.row("Connection", "None")] }
        var text = linkName(type)
        if let interface = connection.interface { text += " (\(DiskAnalyzeText.printable(interface)))" }
        switch connection.online {
        case true?: text += ", online"
        case false?: text += ", no internet"
        case nil: break
        }
        if connection.expensive == true { text += ", metered (hotspot or phone)" }
        if connection.lowDataMode == true { text += ", Low Data Mode" }
        var address: String
        if let ipv4 = connection.ipv4Address {
            address = DiskAnalyzeText.printable(ipv4)
            if connection.ipv4AddressKind == "linkLocal" { address += " (self-assigned)" }
        } else {
            address =
                connection.ipv4AddressKind.map { "\(hiddenKind($0))IPv4 address (not shown)".capitalizedFirst }
                ?? (connection.hasIPv6 == nil ? unreadable : "No IPv4 address")
        }
        if let router = connection.router {
            address += ", router \(DiskAnalyzeText.printable(router))"
        } else if let kind = connection.routerKind {
            address += ", router at a \(hiddenKind(kind))address (not shown)"
        }
        switch connection.hasIPv6 {
        case true?: address += ", IPv6"
        case false?: address += ", no IPv6"
        case nil: break
        }
        return [TextRow.row("Connection", text), TextRow.row("Address", address)]
    }

    /// What an address that isn't shown is, as a prefix: `public `, `carrier NAT `, or nothing.
    private static func hiddenKind(_ kind: String) -> String {
        switch kind {
        case "public": "public "
        case "carrierNAT": "carrier NAT "
        default: ""
        }
    }

    private static func routerLatency(_ diagnosis: NetworkDiagnosis) -> String {
        if let router = diagnosis.latency.router { return probe(router) }
        switch diagnosis.latency.routerSkipped {
        case NetworkDiagnosis.Latency.localNetworkPrivacy?: return "Not measured (Whole stays off the local network)"
        case _?: return "Not measured"
        case nil: break
        }
        return diagnosis.connection != nil && diagnosis.connection?.routerKind == nil ? "No router" : unreadable
    }

    private static func internetLatency(_ latency: NetworkDiagnosis.Latency) -> String {
        if let internet = latency.internet { return probe(internet) }
        switch latency.internetSkipped {
        case NetworkDiagnosis.Skip.localNetworkPrivacy?: return "Not measured (its route stays on the local network)"
        case NetworkDiagnosis.Skip.routeUnknown?: return "Not measured (no route through a router)"
        case NetworkDiagnosis.Skip.routeChanged?: return "Not measured (the route changed)"
        case _?: return "Not measured"
        case nil: return unreadable
        }
    }

    private static func linkName(_ type: String) -> String {
        switch type {
        case "wifi": "Wi-Fi"
        case "ethernet": "Ethernet"
        case "cellular": "Cellular"
        default: "Other"
        }
    }

    private static func wifi(_ wifi: NetworkDiagnosis.WiFi?) -> [String] {
        guard let wifi else { return [TextRow.row("Wi-Fi", unreadable)] }
        switch wifi.state {
        case NetworkDiagnosis.WiFi.connected: break
        case "notConnected": return [TextRow.row("Wi-Fi", "On, not connected")]
        case "off": return [TextRow.row("Wi-Fi", "Off")]
        case "unavailable": return [TextRow.row("Wi-Fi", "None")]
        default: return [TextRow.row("Wi-Fi", "Unknown")]
        }
        var signal = wifi.rssiDbm.map { "\($0) dBm" } ?? unreadable
        if let noise = wifi.noiseDbm { signal += ", noise \(noise) dBm" }
        if let snr = wifi.snrDb { signal += " (\(snr) dB above it)" }
        var details: [String] = []
        if let channel = wifi.channel {
            let extras = [wifi.band.map(bandName), wifi.channelWidthMHz.map { "\($0) MHz" }].compactMap { $0 }
            details.append("channel \(channel)" + (extras.isEmpty ? "" : " (\(extras.joined(separator: ", ")))"))
        }
        if let phy = wifi.phyMode { details.append(DiskAnalyzeText.printable(phy)) }
        if let rate = wifi.transmitRateMbps { details.append("\(Int(rate.rounded())) Mbps link") }
        var lines = [
            TextRow.row("Wi-Fi signal", signal),
            TextRow.row("Wi-Fi link", details.isEmpty ? unreadable : details.joined(separator: ", ").capitalizedFirst),
            TextRow.row("Wi-Fi security", wifi.security.map(securityName) ?? unreadable),
        ]
        if let nearby = wifi.nearby {
            var text = "\(nearby.networks) seen, \(nearby.sameChannel) on this channel"
            if let overlapping = nearby.overlappingChannel, overlapping > 0 {
                text += ", \(overlapping) overlapping"
            }
            lines.append(TextRow.row("Nearby networks", text))
        }
        return lines
    }

    private static func bandName(_ band: String) -> String {
        switch band {
        case "2.4GHz": "2.4 GHz"
        case "5GHz": "5 GHz"
        case "6GHz": "6 GHz"
        default: DiskAnalyzeText.printable(band)
        }
    }

    static func securityName(_ security: String) -> String {
        switch security {
        case "none": "None (open network)"
        case "wep": "WEP"
        case "wpaPersonal": "WPA Personal"
        case "wpaPersonalMixed", "personal": "WPA/WPA2 Personal"
        case "wpa2Personal": "WPA2 Personal"
        case "dynamicWEP": "Dynamic WEP"
        case "wpaEnterprise": "WPA Enterprise"
        case "wpaEnterpriseMixed", "enterprise": "WPA/WPA2 Enterprise"
        case "wpa2Enterprise": "WPA2 Enterprise"
        case "wpa3Personal": "WPA3 Personal"
        case "wpa3Enterprise": "WPA3 Enterprise"
        case "wpa3Transition": "WPA2/WPA3 Personal"
        case "owe": "Enhanced Open"
        case "oweTransition": "Enhanced Open (transition)"
        default: "Unknown"
        }
    }

    /// `4 ms (3–9 ms), 0% loss, 1 ms jitter`, or `No reply (5 sent)`.
    private static func probe(_ probe: NetworkDiagnosis.Probe) -> String {
        guard probe.sent > 0 else { return "Couldn't send" }
        let target = DiskAnalyzeText.printable(probe.target)
        guard let median = probe.medianMs, probe.received > 0 else {
            return "No reply from \(target) (\(probe.sent) sent)"
        }
        var text = NetworkFormat.milliseconds(median)
        if let low = probe.minMs, let high = probe.maxMs, Int(low.rounded()) != Int(high.rounded()) {
            text += " (\(Int(low.rounded()))–\(NetworkFormat.milliseconds(high)))"
        }
        text += " to \(target), \(percent(probe.lossPercent ?? 0)) loss"
        if let jitter = probe.jitterMs { text += ", \(NetworkFormat.milliseconds(jitter)) jitter" }
        return text
    }

    private static func percent(_ value: Double) -> String {
        value == value.rounded() ? "\(Int(value))%" : String(format: "%.1f%%", locale: nil, value)
    }

    private static func dns(_ dns: NetworkDiagnosis.DNS) -> [String] {
        let name = DiskAnalyzeText.printable(dns.name)
        var lines = [TextRow.row("DNS lookup", dns.lookupMs.map { "\(milliseconds($0)) (\(name))" } ?? unreadable)]
        let servers = dns.servers.map { servers in
            servers.isEmpty
                ? "None"
                : servers.map { serverKind($0.kind) }.joined(separator: ", ").capitalizedFirst
        }
        lines.append(TextRow.row("DNS servers", servers ?? unreadable))
        return lines
    }

    private static func serverKind(_ kind: String) -> String {
        switch kind {
        case "local": "local"
        case "loopback": "on this Mac"
        case "private": "private"
        case "public": "public"
        case "other": "special-purpose"
        default: "unknown"
        }
    }

    /// Whole milliseconds, but `<1 ms` for a cached answer rather than `0 ms`.
    private static func milliseconds(_ value: Double) -> String {
        value < 0.5 ? "<1 ms" : NetworkFormat.milliseconds(value)
    }

    private static func vpn(_ vpn: NetworkDiagnosis.VPN?) -> String {
        guard let vpn else { return unreadable }
        guard vpn.active else { return "Off" }
        let names = vpn.interfaces.map(DiskAnalyzeText.printable).joined(separator: ", ")
        // Only what the route to 1.1.1.1 shows: a VPN can leave that address out and still carry web traffic.
        switch vpn.internetViaTunnel {
        case true?: return "On (\(names)), the route to 1.1.1.1 goes through it"
        case false?: return "On (\(names)), the route to 1.1.1.1 bypasses it"
        case nil: return "On (\(names)), route to 1.1.1.1 unknown"
        }
    }

    private static func proxy(_ proxy: NetworkDiagnosis.Proxy?) -> String {
        guard let proxy else { return unreadable }
        let on = [
            proxy.http ? "HTTP" : nil, proxy.https ? "HTTPS" : nil, proxy.socks ? "SOCKS" : nil,
            proxy.autoConfig ? "auto-config" : nil, proxy.autoDiscovery ? "auto-discovery" : nil,
        ].compactMap { $0 }
        return on.isEmpty ? "None" : on.joined(separator: ", ")
    }

    private static func firewall(_ firewall: NetworkDiagnosis.Firewall?) -> String {
        guard let firewall, let enabled = firewall.enabled else { return unreadable }
        guard enabled else { return "Off" }
        var text = "On"
        if firewall.blockAll == true { text += ", blocking all incoming connections" }
        if firewall.stealthMode == true { text += ", stealth mode" }
        return text
    }
}

extension String {
    /// `channel 36` → `Channel 36`.
    fileprivate var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
