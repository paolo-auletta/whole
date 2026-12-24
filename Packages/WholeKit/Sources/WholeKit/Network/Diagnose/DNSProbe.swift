import Dispatch
import Foundation
import Synchronization
import dnssd

/// DNS for `whole net diagnose`: the system resolver's time for one fixed name (`name`), and the system's DNS servers
/// as configuration (their order and kind, never their addresses).
///
/// The lookup goes through `DNSServiceGetAddrInfo` (what `getaddrinfo` asks) with an absolute name, so no search
/// domain is tried: a non-local name through the system resolver, which TN3179 exempts from Local Network privacy.
/// macOS caches answers (`mDNSResponder`), so a name looked up recently answers in about a millisecond whatever the
/// DNS servers do.
///
/// **No DNS server is asked directly.** Whole once sent each server a plain query to time it, but a route can change
/// from through-a-router to on-link between any check and the send, and a query to a server on the local network
/// would make macOS ask for Local Network access (docs/research/NETWORK-DIAGNOSE.md). The system lookup measures what
/// apps wait anyway.
public enum DNSProbe {
    /// The name looked up: Apple's site, which every Mac resolves anyway. Absolute (`.` at the end) for the system
    /// resolver, so no search domain is tried.
    public static let name = "www.apple.com"
    /// How long the system resolver has for `name`, its start included.
    public static let lookupTimeout: Duration = .seconds(2)

    public struct Calls: Sendable {
        /// The system resolver's time for a name, ms; nil when the lookup failed, timed out or was stopped. It stops
        /// (and cancels the lookup) once `stop` is true (nobody waits for it anymore).
        public var lookup: @Sendable (_ name: String, _ stop: @Sendable () -> Bool) -> Double?

        public init(lookup: @escaping @Sendable (_ name: String, _ stop: @Sendable () -> Bool) -> Double?) {
            self.lookup = lookup
        }

        public static let live = Calls(lookup: { systemLookup($0, stop: $1) })
    }

    /// The system's DNS servers, in order, by kind (`NetworkAddress.ServerKind`), never by address. Nothing is sent.
    public static func servers(_ addresses: [String], interfaces: [InterfaceAddress]?) -> [NetworkDiagnosis.DNS.Server]
    {
        addresses.map { .init(kind: NetworkAddress.serverKind($0, interfaces: interfaces).rawValue) }
    }

    // MARK: The system lookup

    /// What a lookup reports. A negative answer is for one address family: the other may still have an address.
    enum Answer: Sendable, Equatable {
        case address
        /// No record of this family (`AF_INET` or `AF_INET6`) for the name.
        case noSuchRecord(family: Int32)
        case failed
    }

    /// A lookup that has started (the daemon acknowledged it). Used by one thread at a time.
    struct Session: @unchecked Sendable {
        /// Waits up to the given milliseconds for answers: those that came, `[]` when none did, nil on an error.
        var next: (_ milliseconds: Int32) -> [Answer]?
        /// Cancels the lookup and frees it (`DNSServiceRefDeallocate`). Called once.
        var cancel: () -> Void
    }

    /// Starts lookups: `start` blocks until the system resolver acknowledges the lookup (up to a minute when
    /// `mDNSResponder` stalls), so it runs on `Resolver`'s own queue, never the reader's. Injectable for tests.
    final class Resolver: Sendable {
        let start: @Sendable (_ name: String) -> Session?
        private let queue: DispatchQueue
        /// Whether a start is still running. One at a time: while one is stalled, lookups fail at once instead of
        /// piling up threads behind it.
        private let starting = Mutex(false)

        init(label: String, start: @escaping @Sendable (_ name: String) -> Session?) {
            self.start = start
            queue = DispatchQueue(label: label)
        }

        static let live = Resolver(label: "dev.whole.diagnose.lookup-start", start: liveStart)

        /// Starts a lookup on the queue and hands it to `delivered` (on the queue): nil when it couldn't start. False,
        /// with nothing started, while another start is still running.
        func begin(_ name: String, delivered: @escaping @Sendable (Session?) -> Void) -> Bool {
            let free = starting.withLock { starting in
                defer { starting = true }
                return !starting
            }
            guard free else { return false }
            queue.async { [self] in
                let session = start(name)
                // Free before the lookup goes on, so the next one never finds this start still running.
                starting.withLock { $0 = false }
                delivered(session)
            }
            return true
        }
    }

    /// The system resolver's time to the first address for `name`, through `resolver` (`DNSServiceGetAddrInfo`, what
    /// `getaddrinfo` asks, but cancellable). Nothing starts once `stop` is true. The start runs on the resolver's queue
    /// and counts against `timeout`, so a resolver that never acknowledges the lookup can't hold this thread (and the
    /// reads behind it) past the deadline; a start that comes back late is cancelled there. Then it waits for
    /// answers at most 100 ms at a time, until one of them is an address, both families have none, or `timeout`
    /// passes, or `stop`.
    static func systemLookup(
        _ name: String, timeout: Duration = lookupTimeout, stop: () -> Bool = { false },
        resolver: Resolver = .live
    ) -> Double? {
        guard !stop() else { return nil }
        let clock = ContinuousClock()
        let start = clock.now
        let deadline = start + timeout
        let absolute = name.hasSuffix(".") ? name : name + "."

        // At most 100 ms per wait, so `stop` is seen soon.
        func milliseconds(_ left: Duration) -> Int { Int(min(max(left / .milliseconds(1), 1), 100).rounded(.up)) }
        let handoff = Handoff()
        guard resolver.begin(absolute, delivered: handoff.deliver) else { return nil }
        let session: Session
        while true {
            let left = clock.now.duration(to: deadline)
            if left > .zero, !stop(), !handoff.wait(milliseconds: milliseconds(left)) { continue }
            // Started, or given up: either way this side decides now, once.
            guard let started = handoff.take() else { return nil }
            session = started
            break
        }
        defer { session.cancel() }

        var missing: Set<Int32> = []
        while !stop() {
            let left = clock.now.duration(to: deadline)
            guard left > .zero else { return nil }
            guard let answers = session.next(Int32(milliseconds(left))) else { return nil }
            for answer in answers {
                switch answer {
                case .address:
                    let elapsed = start.duration(to: clock.now) / .milliseconds(1)
                    return (elapsed * 10).rounded() / 10
                case .noSuchRecord(let family):
                    // Only this family has none: wait for the other.
                    missing.insert(family)
                    if missing.isSuperset(of: [AF_INET, AF_INET6]) { return nil }
                case .failed:
                    return nil
                }
            }
        }
        return nil
    }

    /// Where a start hands its session to the lookup waiting for it, or cancels it itself once that lookup gave up.
    private final class Handoff: Sendable {
        private enum State {
            case waiting
            case started(Session?)
            case abandoned
        }

        private let state = Mutex(State.waiting)
        private let ready = DispatchSemaphore(value: 0)

        /// On the resolver's queue, when the start returns.
        @Sendable func deliver(_ session: Session?) {
            let kept = state.withLock { state -> Bool in
                guard case .waiting = state else { return false }
                state = .started(session)
                return true
            }
            if kept { ready.signal() } else { session?.cancel() }
        }

        /// Waits up to the given milliseconds for the start: true once it returned.
        func wait(milliseconds: Int) -> Bool { ready.wait(timeout: .now() + .milliseconds(milliseconds)) == .success }

        /// The started session; nil when the start failed or hasn't returned, and then a late one is cancelled.
        func take() -> Session? {
            state.withLock { state in
                if case .started(let session) = state { return session }
                state = .abandoned
                return nil
            }
        }
    }

    /// Starts a `DNSServiceGetAddrInfo` lookup for both address families (blocks until `mDNSResponder` acknowledges
    /// it).
    @Sendable private static func liveStart(_ name: String) -> Session? {
        final class Answers {
            var list: [Answer] = []
        }
        let answers = Answers()
        let context = Unmanaged.passRetained(answers)
        var lookup: DNSServiceRef?
        let status = DNSServiceGetAddrInfo(
            &lookup, 0, 0, DNSServiceProtocol(kDNSServiceProtocol_IPv4 | kDNSServiceProtocol_IPv6), name,
            { _, flags, _, error, _, address, _, context in
                guard let context else { return }
                let answers = Unmanaged<Answers>.fromOpaque(context).takeUnretainedValue()
                switch Int(error) {
                case kDNSServiceErr_NoError:
                    if flags & DNSServiceFlags(kDNSServiceFlagsAdd) != 0, address != nil {
                        answers.list.append(.address)
                    }
                case kDNSServiceErr_NoSuchRecord:
                    // The address carries the family that has no record.
                    if let family = address.map({ Int32($0.pointee.sa_family) }),
                        family == AF_INET || family == AF_INET6
                    {
                        answers.list.append(.noSuchRecord(family: family))
                    }
                default:
                    answers.list.append(.failed)
                }
            }, context.toOpaque())
        guard status == DNSServiceErrorType(kDNSServiceErr_NoError), let lookup else {
            context.release()
            return nil
        }
        let socket = DNSServiceRefSockFD(lookup)
        return Session(
            next: { milliseconds in
                guard socket >= 0 else { return nil }
                var descriptor = pollfd(fd: socket, events: Int16(POLLIN), revents: 0)
                let ready = poll(&descriptor, 1, milliseconds)
                if ready < 0 { return errno == EINTR ? [] : nil }
                guard ready > 0 else { return [] }
                guard DNSServiceProcessResult(lookup) == DNSServiceErrorType(kDNSServiceErr_NoError) else { return nil }
                defer { answers.list = [] }
                return answers.list
            },
            cancel: {
                DNSServiceRefDeallocate(lookup)
                context.release()
            })
    }
}
