import Dispatch
import Foundation
import Synchronization

/// Reads everything `whole net diagnose` reports, on demand, like `SystemStatsSampler`: no timer, nothing on the
/// sampling clock, no state between requests. Every resource has its own `BlockingReader` on a serial queue of its own
/// (blocking calls stay off the main actor and the cooperative pool), with a deadline that turns a stalled read into
/// `null` for its own part of the reply only, and the request's cancellation (its client went away) ends its wait. The
/// reads run side by side; the internet probe, which needs the route's and the interfaces' reads to know whether it
/// may send, starts once they're in, so a diagnosis takes about as long as that probe (under 2 s), and at most
/// `readTimeout + probeTimeout` when a read stalls.
///
/// **It never sends to a local-network destination it can see** (TN3179, docs/research/NETWORK-DIAGNOSE.md): no
/// probe of the router, no DNS server asked directly, and the internet probe sends only when `LocalNetworkGuard`
/// allows it, from the address and its route in the routing table (`RouteTable`, read without sending anything),
/// checked again right before every echo. When the route can't be read, isn't through a router, or changes, nothing
/// more is sent and the reply says why (`NetworkDiagnosis.Skip`). A route that flips to on-link within microseconds
/// of a check can still take one echo (the residual race, in the research doc). It sends `LatencyProbe.count` ICMP
/// echoes to `LatencyProbe.internetTarget` and one lookup through the system resolver. One read per resource runs at
/// a time, so concurrent requests share reads instead of multiplying the packets, and a probe or lookup nobody waits
/// for anymore stops (`ReadStop`).
public final class NetworkDiagnoser: Sendable {
    public struct Calls: Sendable {
        public var connection: ConnectionSensor.Calls
        public var wifi: WiFiSensor.Calls
        public var latency: LatencyProbe.Calls
        public var dns: DNSProbe.Calls
        public var firewall: FirewallSensor.Calls

        public init(
            connection: ConnectionSensor.Calls, wifi: WiFiSensor.Calls, latency: LatencyProbe.Calls,
            dns: DNSProbe.Calls, firewall: FirewallSensor.Calls
        ) {
            self.connection = connection
            self.wifi = wifi
            self.latency = latency
            self.dns = dns
            self.firewall = firewall
        }

        public static let live = Calls(
            connection: .live, wifi: .live, latency: .live, dns: .live, firewall: .live)
    }

    /// A read of local state (the connection, Wi-Fi, the firewall) that takes longer is `null`.
    public static let readTimeout: Duration = .seconds(2)
    /// A probe that takes longer is `null`: past the probes' own limits (`LatencyProbe`, `DNSProbe`).
    public static let probeTimeout: Duration = .seconds(3)

    /// What the internet probe did with the route it was given.
    private enum InternetOutcome: Sendable {
        case measured(NetworkDiagnosis.Probe)
        /// The route changed before an echo, so it stopped.
        case routeChanged
        /// No socket.
        case failed
    }

    /// The route the internet probe may send along, and the interfaces it was judged against.
    private struct Approval: Sendable, Equatable {
        var route: Route
        var interfaces: [InterfaceAddress]?
    }

    private let path: BlockingReader<PathReading>
    private let store: BlockingReader<StoreReading>
    private let addresses: BlockingReader<[InterfaceAddress]>
    private let proxy: BlockingReader<NetworkDiagnosis.Proxy>
    private let route: BlockingReader<Route>
    private let wifi: BlockingReader<WiFiReading>
    /// The route the internet probe may send along, set by each request before it waits; a read uses the latest.
    private let approval = Latest<Approval>()
    private let internet: BlockingReader<(approval: Approval, outcome: InternetOutcome)>
    private let lookup: BlockingReader<Double>
    private let firewall: BlockingReader<NetworkDiagnosis.Firewall>

    public init(calls: Calls = .live, readTimeout: Duration = readTimeout, probeTimeout: Duration = probeTimeout) {
        func queue(_ name: String) -> DispatchQueue { DispatchQueue(label: "dev.whole.diagnose.\(name)") }
        let connection = calls.connection
        path = BlockingReader(on: queue("path"), timeout: readTimeout, connection.path)
        store = BlockingReader(on: queue("store"), timeout: readTimeout, connection.store)
        addresses = BlockingReader(on: queue("addresses"), timeout: readTimeout, connection.addresses)
        proxy = BlockingReader(on: queue("proxy"), timeout: readTimeout, connection.proxy)
        // One serial non-overlapping slot shared by both the initial route lookup and per-echo route rechecks:
        // overlapping diagnoses never run two route lookups at once and fail closed while a stalled lookup runs.
        let routeSlot = RouteSlot(queue: queue("route")) { connection.route(LatencyProbe.internetTarget) }
        route = BlockingReader(on: queue("route-wait"), timeout: readTimeout) { stop in
            routeSlot.read(timeout: readTimeout, stop: { stop.isSet })
        }
        wifi = BlockingReader(on: queue("wifi"), timeout: readTimeout, calls.wifi.read)
        let latency = calls.latency
        let approval = self.approval
        internet = BlockingReader(on: queue("internet"), timeout: probeTimeout) { stop in
            guard let approved = approval.value else { return nil }
            let target = LatencyProbe.internetTarget
            let changed = Atomic(false)
            let trips = latency.echo(
                target, { stop.isSet },
                {
                    let now = routeSlot.read(timeout: readTimeout, stop: { stop.isSet })
                    guard
                        LocalNetworkGuard.stillHolds(
                            target, approved: approved.route, now: now, interfaces: approved.interfaces)
                    else {
                        changed.store(true, ordering: .relaxed)
                        return false
                    }
                    return true
                })
            if changed.load(ordering: .relaxed) { return (approved, .routeChanged) }
            return (approved, trips.map { .measured(LatencyProbe.probe(target: target, roundTrips: $0)) } ?? .failed)
        }
        let dns = calls.dns
        lookup = BlockingReader(on: queue("lookup"), timeout: probeTimeout) { stop in
            dns.lookup(DNSProbe.name, { stop.isSet })
        }
        let firewallCalls = calls.firewall
        firewall = BlockingReader(on: queue("firewall"), timeout: readTimeout) {
            firewallCalls.output().flatMap(FirewallSensor.parse)
        }
    }

    /// The diagnosis, read now, with `throughput` measured over the same moments and the speed test as given.
    public func diagnose(
        throughput: @escaping @Sendable () async -> NetworkStatus.Throughput, speedTest: NetworkStatus.SpeedTest
    ) async -> NetworkDiagnosis {
        async let traffic = throughput()
        async let path = self.path.value()
        async let store = self.store.value()
        async let proxy = self.proxy.value()
        async let wifi = self.wifi.value()
        async let lookup = self.lookup.value()
        async let firewall = self.firewall.value()
        // The probe goes out only where the address and its route show it's not the local network.
        async let interfaces = addresses.value()
        async let route = self.route.value()
        let (interfacesValue, routeValue) = await (interfaces, route)
        async let internet = self.internet(
            LocalNetworkGuard.verdict(LatencyProbe.internetTarget, route: routeValue, interfaces: interfacesValue),
            route: routeValue, interfaces: interfacesValue)
        let storeValue = await store
        let reading = ConnectionReading(
            path: await path, store: storeValue, addresses: interfacesValue, proxy: await proxy,
            internetRoute: routeValue)
        let (wifiValue, internetValue, lookupValue) = await (wifi, internet, lookup)
        let (firewallValue, trafficValue) = await (firewall, traffic)
        let serversValue = storeValue?.dnsServers.map { DNSProbe.servers($0, interfaces: interfacesValue) }
        return NetworkDiagnosis(
            sampledAt: Date(), connection: ConnectionSensor.connection(reading), wifi: wifiValue.map(WiFiSensor.wifi),
            latency: .init(internet: internetValue.probe, internetSkipped: internetValue.skipped),
            dns: .init(name: DNSProbe.name, lookupMs: lookupValue, servers: serversValue),
            vpn: ConnectionSensor.vpn(reading), proxy: reading.proxy, firewall: firewallValue,
            throughput: trafficValue, speedTest: speedTest)
    }

    /// The internet probe, run only when the guard allowed `route`; otherwise why it wasn't. A read that ran along
    /// another route (a concurrent request's, after the route changed) counts as a route change.
    private func internet(_ verdict: LocalNetworkGuard.Verdict, route: Route?, interfaces: [InterfaceAddress]?) async
        -> (probe: NetworkDiagnosis.Probe?, skipped: String?)
    {
        if case .refused(let reason) = verdict { return (nil, reason) }
        guard let route else { return (nil, NetworkDiagnosis.Skip.routeUnknown) }
        let approved = Approval(route: route, interfaces: interfaces)
        approval.value = approved
        guard let read = await internet.value() else { return (nil, nil) }
        guard read.approval == approved else { return (nil, NetworkDiagnosis.Skip.routeChanged) }
        switch read.outcome {
        case .measured(let probe): return (probe, nil)
        case .routeChanged: return (nil, NetworkDiagnosis.Skip.routeChanged)
        case .failed: return (nil, nil)
        }
    }
}

/// The latest value set, shared between a request and the read it waits for.
private final class Latest<Value: Sendable>: Sendable {
    private let storage = Mutex<Value?>(nil)

    var value: Value? {
        get { storage.withLock { $0 } }
        set { storage.withLock { $0 = newValue } }
    }
}

/// One bounded, non-overlapping route-lookup owner shared by initial route reads and per-echo rechecks.
/// Only one lookup runs at a time; a stalled lookup holds the slot until it returns so overlapping callers
/// never run concurrent lookups and fail closed (`nil`) once their timeout or stop fires.
private final class RouteSlot: Sendable {
    private let queue: DispatchQueue
    private let lookup: @Sendable () -> Route?
    private let slot = DispatchSemaphore(value: 1)

    init(queue: DispatchQueue, lookup: @escaping @Sendable () -> Route?) {
        self.queue = queue
        self.lookup = lookup
    }

    func read(timeout: Duration, stop: @Sendable () -> Bool) -> Route? {
        let deadline = ContinuousClock.now + timeout
        while true {
            if stop() { return nil }
            if slot.wait(timeout: .now() + .milliseconds(25)) == .success { break }
            if ContinuousClock.now >= deadline { return nil }
        }

        let result = Mutex<Route?>(nil)
        let done = DispatchSemaphore(value: 0)
        queue.async { [slot, lookup] in
            defer {
                slot.signal()
                done.signal()
            }
            let value = lookup()
            result.withLock { $0 = value }
        }

        while true {
            if done.wait(timeout: .now() + .milliseconds(25)) == .success {
                return result.withLock { $0 }
            }
            if stop() || ContinuousClock.now >= deadline { return nil }
        }
    }
}

/// Answers `net.diagnose` (`whole net diagnose`) over IPC. Read-only: it changes no setting and runs no speed test.
/// Its reply has no Wi-Fi name, BSSID, MAC address, public or global IPv6 address, DNS server address or process name.
public struct NetworkDiagnoseService: IPCHandler {
    public static let method = "net.diagnose"

    private let diagnoser: NetworkDiagnoser
    private let sampler: NetworkStatsSampler
    private let speedTest: SpeedTestCoordinator

    public init(diagnoser: NetworkDiagnoser, sampler: NetworkStatsSampler, speedTest: SpeedTestCoordinator) {
        self.diagnoser = diagnoser
        self.sampler = sampler
        self.speedTest = speedTest
    }

    public func respond(to method: String, params: JSONValue) async -> IPCReply {
        guard method == Self.method else { return .unsupported(method) }
        let sampler = self.sampler
        let diagnosis = await diagnoser.diagnose(
            throughput: { await sampler.sample() }, speedTest: .init(await speedTest.current))
        do {
            return .data(try WholeJSON.value(of: diagnosis))
        } catch {
            return .failure(WholeError(.internal, "Couldn't encode the network diagnosis: \(error)"))
        }
    }
}
