# Research: Diagnosing the internet connection

> Investigation for the `whole-network` skill and `whole net diagnose`, stacked on
> #73, run 2026-11-27 on macOS 27.2 (Xcode 27.2 SDK), Apple M4,
> on Wi-Fi with a split-tunnel corporate VPN up. Covers ROADMAP M2's open items (connection type, signal, link speed,
> local IP, router vs internet ping) and M6's `slow-network` playbook.

## TL;DR

**Almost everything a diagnosis needs is readable by a plain, signed, non-sandboxed app, without a prompt and without
root.** Two things are left out: the Wi-Fi name and the access point's BSSID, which need Location (ROADMAP §6), and
**latency to the router, which needs Local Network access**: any packet to an address on the local network makes
macOS ask "Allow Whole to find devices on local networks?" (see [Local Network privacy](#local-network-privacy)).
So Whole sends nothing to an address it can see is on the local network: not the router, no DNS server (none is asked
directly), and nothing along a route that goes straight out of Wi-Fi or Ethernet, whatever the address (the kernel's
rule, below). The route check can't be atomic with the send, so a route that flips within microseconds of it could
still take one echo ([Residual race](#residual-race)).

| Fact | How | Cost | Permission |
|---|---|---|---|
| Interface type, online, metered (hotspot/tethered), Low Data Mode | `NWPathMonitor`'s first path | ~1 ms | None |
| Local IPv4 (private or link-local only), IPv6 present, router (private only) | `getifaddrs`; `SCDynamicStore` `State:/Network/Service/*/IPv4` | < 1 ms | None |
| Wi-Fi RSSI, noise, channel, band, width, PHY mode, transmit rate, security | CoreWLAN `CWInterface` | ~5 ms | **None** |
| Wi-Fi name (SSID), BSSID, country code | CoreWLAN | — | **Location** (not used) |
| Nearby networks per channel | `CWInterface.cachedScanResults()` (the system's last scan) | ~15 ms | None (names and BSSIDs come back `nil`) |
| Internet latency, loss, jitter | ICMP echo over a datagram socket to `1.1.1.1` | ~0.8–1.8 s, 5 packets | None |
| Router latency | ICMP echo to the router | — | **Local Network** (not used) |
| DNS servers (by kind, in order), the system resolver's lookup time | `SCDynamicStore` `State:/Network/Global/DNS` (configuration only, no server asked); `DNSServiceGetAddrInfo` of an absolute name (cancellable) | 1–100 ms | None (TN3179 exempts the system resolver) |
| VPN up; whether the route to `1.1.1.1` goes through it | `getifaddrs` (point-to-point, up, with an address of its own) + the routing table's route to `1.1.1.1` (`RTM_GET`: its interface) | < 1 ms | None |
| Whether a probe's route is local | The routing table (`RTM_GET` on a routing socket, as `route -n get`): flags, gateway, interface | µs | None (nothing sent) |
| System proxies | `CFNetworkCopySystemProxySettings` | < 1 ms | None |
| Application firewall | `/usr/libexec/ApplicationFirewall/socketfilterfw --getglobalstate --getstealthmode --getblockall` | ~4 ms | None |
| Capacity and idle latency | #79's `networkQuality -s` result (`whole net`) | the test: ~15 s, hundreds of MB | None (opt-in) |

A whole diagnosis took **0.8 s** on this Mac (the latency probes set the pace; the rest runs beside them).

## What was measured, and how

All of it was probed from a throwaway Swift script and then from the WholeKit code, on the Mac above. The terminal had
no Location permission, which is the same as Whole's case: SSID, BSSID and country code came back `nil`, everything
else came back. **The terminal hid one prompt, though:** macOS allows command-line tools run from Terminal the local
network without asking, but not an app, so the router probe that ran silently here made the Debug app (launched
through LaunchServices) show the Local Network alert in the maintainer's first live test, and its send failed
(`Router latency: Couldn't send`). The next section is the fix.

### Local Network privacy

From [TN3179: Understanding local network privacy](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy)
(revised 2026-10-06; macOS 15 and later):

- **What a local network is.** "An IP network associated with a broadcast-capable network interface. Such interfaces
  include Wi-Fi and Ethernet, but not cellular (WWAN) or VPN. A local network address is any address on a local
  network. Traffic to a local network address goes directly; it's not forwarded by a router." All multicast addresses
  and `255.255.255.255` count too.
- **What needs access.** "Outgoing traffic to a local network address requires local network access." The note's table
  lists, for TCP and UDP: making an outgoing TCP connection, sending a UDP unicast, multicast or broadcast,
  **connecting a UDP socket**, receiving multicast or broadcast: yes. Listening for TCP and receiving an incoming UDP
  unicast: no. The checks are "deep in the networking stack, and thus they apply to all networking APIs", BSD sockets
  included. **ICMP isn't in the table**, but the general rule covers it, and the live test settles it: an ICMP echo to
  the router from the app raised the alert and failed to send.
- **DNS.** "Resolving a non-local DNS name with the system resolver" needs no access; resolving a `.local` name does.
  And: "If your device's DNS server is on a local network, traffic to it doesn't require local network access" (same
  for a proxy on the local network).
- **Who is exempt on macOS.** `launchd` daemons, anything running as root, and "command-line tools run from Terminal or
  over SSH, including any child processes they spawn". Not apps, and not `launchd` agents. The probes run in Whole.app
  (the `whole` CLI only talks to it over its Unix socket), so the app is the one asking.
- **No way to check or ask silently.** There's no API that says whether a process has access, and the alert can't be
  avoided once a local network operation runs: the system may deny the operation at once, before the user answers.

**How the kernel decides.** The check lives in XNU's NECP
([`necp.c`](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/net/necp.c),
`IS_NECP_DEST_IN_LOCAL_NETWORKS` and `necp_is_route_local`): it looks up the destination's route, and the destination
is on a local network when that route **has no gateway** (`RTF_GATEWAY` not set) and goes out an interface that isn't
point-to-point (or "direct link"), leaving out the Mac's own addresses unless asked. So it's the route that decides, not
the address alone: an explicit host route straight out of Ethernet (`route add -host 1.1.1.1 -interface en0`) makes
`1.1.1.1` local although it's on no interface's network, and an address embedded in IPv6 (`::ffff:192.168.1.53`) is
the IPv4 address it carries.

**What Whole does about it.** Nothing it sends goes to an address on a local network, so no `whole` command can raise
the alert. `LocalNetworkGuard` decides before anything is sent, and fails closed:

1. **Normalize** the address (`NetworkAddress.normalized`): an IPv4-mapped address (`::ffff:0:0/96`) is judged, and
   sent to, as its IPv4 address; an IPv4-compatible one (`::/96`, deprecated by RFC 4291) and the unspecified address
   are never sent to; a NAT64 address (`64:ff9b::/96`) stays IPv6 (it's reached through the NAT64 gateway) but is
   local when its IPv4 address would be.
2. **The address** must not be local (`NetworkAddress.isLocal`, TN3179's definition, below).
3. **Its route**, read from the routing table with an `RTM_GET` message on a routing socket (`RouteTable`; what
   `route -n get` does: no packet, no socket connected anywhere), must go through a router: `RTF_GATEWAY` with an IP
   gateway, no link-layer (`RTF_LLINFO`), local, broadcast or multicast flag, and out of an interface that isn't
   loopback. A route with no gateway is allowed only over a point-to-point tunnel (the kernel's exemption; the route's
   address must belong to a tunnel too), and a loopback address only out of `lo0`. No route, a route that isn't up, a
   reject or blackhole route, or an interface that wasn't read: nothing is sent (`routeUnknown`).
4. **Right before every echo** the route is read again and must be the one approved (`stillHolds`: same interface,
   gateway, source address and the flags the decision read; the kernel's own bookkeeping, like a cloned host route,
   doesn't count), and the verdict is run again on it against the interfaces read for the request, so a tunnel route
   must still go out a point-to-point interface that owns its source address. A change stops the probe
   (`routeChanged`). The check can't be atomic with the send: see [Residual race](#residual-race).

Every skip is in the reply with its reason (`latency.internetSkipped`).

| Operation | Local network? | Whole |
|---|---|---|
| ICMP echo to the router | Yes: the router is always on the local network | **Not sent.** `latency.router` is `null` with `routerSkipped: "localNetworkPrivacy"` |
| ICMP echo to `1.1.1.1` | No when routed through a router; yes along a direct route | Sent only when `LocalNetworkGuard` allows it (its address and its route), the route checked again right before each echo; otherwise `internetSkipped` says why |
| Query to a DNS server directly (UDP 53) | Unclear for one on the local network (TN3179 exempts traffic to it, but that can't be checked without risking the alert); no for one routed elsewhere | **Never sent** (round 3): the servers are listed as configuration (`dns.servers[].kind`), never asked. Round 2 asked each non-local one, but each query added its own route race (below) for a figure the system lookup mostly gives |
| `DNSServiceGetAddrInfo("www.apple.com.")` | No: a non-local name through the system resolver | Sent (by `mDNSResponder`) |
| `RTM_GET` on a routing socket (the route lookups) | No traffic: a read of the routing table | Read. (Round 1 used a UDP socket connected to `1.1.1.1` and `getsockname`; TN3179 counts connecting a UDP socket to a local address, so it's gone.) |
| `NWPathMonitor`, `SCDynamicStore`, `getifaddrs`, CoreWLAN, proxy settings, `socketfilterfw` | No traffic | Read |

`NetworkAddress.isLocal` follows TN3179's definition: an address on the network (address and netmask from
`getifaddrs`) of an interface that's up and broadcast-capable (`IFF_BROADCAST`, not point-to-point or loopback),
link-local (`169.254/16`, `fe80::/10`), multicast, broadcast or `0/8`, after normalizing. When in doubt it says local:
with the interfaces unreadable, every address but loopback; an address that isn't a literal; a missing netmask read
as a wide one. It's the first of the guard's checks; the route is the second.

**Router latency without Local Network access.** No way found that respects the prompt's intent:

- An echo to an internet address with TTL 1 makes the first router answer "time exceeded", and its destination isn't
  local, so it might not be checked. Rejected: it reaches the router to avoid asking for access to it, and under a
  VPN or double NAT the first hop isn't the home router anyway.
- Asking for Local Network access (`NSLocalNetworkUsageDescription`) only when the user asks for a router test, from
  the app's UI, would work. A CLI command an agent runs should never raise an alert, so not here; a possible later
  feature.
- The Wi-Fi link's own figures (RSSI, SNR, transmit rate, the channel's crowding) stand in for the local link's health,
  and the skill reads them for that.

**Pending, needs a human:** with a fresh, signed build that has never been allowed or denied Local Network access
(macOS 27.2 adds a remove button to System Settings › Privacy & Security › Local Network to reset an app), run
`whole net diagnose` with the app launched through LaunchServices and check that no alert appears and Whole isn't
added to that list. Not done here: it can't be checked from a terminal, which is exempt.

### Residual race

`LocalNetworkGuard` reads the routing table; the kernel decides at send time from the routing table as it is then.
Nothing joins the two: there's no "send only if the route is still X" call. So the guarantee is "nothing is sent to a destination Whole can see is local", not
"nothing ever reaches the local network":

- **The window.** `stillHolds` runs right before each `sendto` and takes about 10 µs (one `RTM_GET` and a comparison).
  A route to `1.1.1.1` that changes from through-a-router to on-link (no `RTF_GATEWAY`, out of Wi-Fi or Ethernet)
  inside that window, and stays so until the send, takes one echo. Five echoes, so five such windows a request.
- **What it takes.** Something that installs a direct route to `1.1.1.1` (or a network holding it) out of a
  broadcast-capable interface: a user's `route add -host 1.1.1.1 -interface en0`, a misconfigured DHCP option 121, a
  network that really puts `1.1.1.1` on its LAN. Then the next check sees it and the probe stops (`routeChanged`), so
  at most the one echo in flight crosses. A route that is already local when the request starts is refused before
  anything is sent.
- **The worst case.** macOS treats that one echo as a local network operation: it shows its Local Network alert once
  (the system may also refuse that send at once, TN3179), and the probe counts the echo as lost. Nothing is exposed: the packet is a fixed ICMP
  echo to a fixed public address with a random payload.
- **What isn't re-read.** The interfaces are read once per request; the recheck compares routes and re-runs the
  verdict against that snapshot. An address change on an interface shows up in the route (a new on-link route has no
  gateway), which is what the kernel judges too.
- **What was removed to keep it small.** Round 2 also asked each non-local DNS server directly: up to 3 more targets,
  each with a connect and a send, each its own window, and a server's address the network chose (DHCP, a VPN).
  Round 3 drops them: the servers are configuration only, and the system lookup through `DNSServiceGetAddrInfo` (an
  absolute name, which TN3179 exempts) is the one DNS traffic.

A new probe that widens this (more packets, more targets, a target a caller or the network chooses) needs the same
review (AGENTS.md, "Network probes").

### Interface and path

`NWPathMonitor` delivers its first `NWPath` about a millisecond after `start`. It gives the status (`.satisfied` =
online), `availableInterfaces` in the order macOS prefers them, each with a type (`.wifi`, `.wiredEthernet`,
`.cellular`, `.other`), `isExpensive` and `isConstrained`
([NWPath](https://developer.apple.com/documentation/network/nwpath)).

- **Tethered:** there's no "tethered" flag, but `isExpensive` marks a path macOS treats as expensive: cellular, and a
  phone's Personal Hotspot (over Wi-Fi or USB)
  ([isExpensive](https://developer.apple.com/documentation/network/nwpath/isexpensive)). Reported as `expensive`; not
  tested on a hotspot here (pending).
- **Low Data Mode** is `isConstrained` ([isConstrained](https://developer.apple.com/documentation/network/nwpath/isconstrained)).
- Under a full-tunnel VPN the first interface is the tunnel (`utun4`, type `.other`), so the physical link is the
  first Wi-Fi, Ethernet or cellular interface in the list.
- The list repeated `en0` twice on this Mac; it's de-duplicated by name.

### Addresses and the router

`getifaddrs` gives every interface's addresses with its flags and netmask. The router is per service in the dynamic
store (`scutil`'s `State:/Network/Service/<id>/IPv4` `Router`), the same place `scutil --nwi` and System Settings
read it ([SCDynamicStore](https://developer.apple.com/documentation/systemconfiguration/scdynamicstore)). The router
of the *physical* interface is reported, so a full-tunnel VPN doesn't swap in its own peer. When two IPv4 services
share one interface (a second service on the same port), the global IPv4 state's `Router` wins for its primary
interface (it's what the default route uses); otherwise the services must agree, or the router is unknown, never
whichever service sorts first. Without a path reading,
the default route's interface stands in only when `getifaddrs` shows it's broadcast-capable, never a tunnel.

- **Which addresses cross IPC.** Raw addresses stay inside the app. An IPv4 address or router is shown only when it's
  private (RFC 1918) or link-local (`169.254/16`, which also tells that DHCP failed); otherwise the reply gives its kind
  only (`carrierNAT` for `100.64/10`, `public`, `other`): a Mac with a public address (no NAT, some campus and
  business networks) would otherwise give it away. `other` is loopback and the rest of the
  [IANA IPv4 special-purpose registry](https://www.iana.org/assignments/iana-ipv4-special-registry/): `0/8`,
  `192.0.0/24`, the documentation blocks, `198.18/15` (benchmarking; some VPN and proxy apps hand it out), `240/4`,
  multicast and broadcast, so none of them is called `public`. Tests feed public addresses through the fakes and check the JSON
  and the human output.
- **IPv6:** reported as `hasIPv6` (a global `2000::/3` address on the interface), never the address: a global IPv6
  address is effectively a public address and identifies the Mac, and an interface identifier made with EUI-64 even
  encodes the MAC address ([RFC 4291, appendix A](https://www.rfc-editor.org/rfc/rfc4291#appendix-A)).
- **Never read:** MAC addresses (the dynamic store has the router's under `ARPResolvedHardwareAddress`; it's not
  copied), `NetworkSignature` (it embeds the router's MAC).
- **Public IP:** not looked up. It needs a request to an outside service and is identifying (ROADMAP §6).

### Wi-Fi (CoreWLAN)

`CWWiFiClient.shared().interface()` answers without any entitlement. From the macOS 27.2 SDK's `CWInterface.h`:
`ssid`, `ssidData`, `bssid` and `countryCode` are "not available unless Location Services is enabled and the user has
authorized the calling app to use location services", and scans return networks without BSSIDs. No other getter
carries that note, and on this Mac (no Location) they all answered:

```
rssi -66  noise -92  txRate 816.0  channel 36 band 2 (5 GHz) width 4 (160 MHz)  phy 6 (802.11ax)  security 4 (WPA2 Personal)
ssid nil  bssid nil  country nil
```

- `rssiValue()` and `noiseMeasurement()` return 0 when unknown; Whole reports `null` then, never 0 dBm.
- `security()` is the joined network's (`CWSecurity`: none, WEP, WPA/WPA2/WPA3 Personal or Enterprise, transition
  modes, OWE). This is enough for the security advice without knowing the network's name.
- `transmitRate()` is the PHY rate of the last frames sent, in Mbps: the Wi-Fi link's speed, not the internet's.
- **Calling `ssid()` doesn't prompt**, it returns `nil`. Whole never calls it anyway.

**Nearby networks.** `scanForNetworks(withSSID:)` blocks for the scan (seconds) and takes the radio off its channel,
which shows up as latency spikes on the very link being diagnosed, so Whole **never starts a scan**.
`cachedScanResults()` returns the system's own last scan in about 15 ms, with each network's channel and RSSI but no
names or BSSIDs (11 networks here, five of them on 2.4 GHz channel 11). Its age isn't reported, one router with two
names (or a mesh) counts more than once, and it usually includes the joined network, so it's reported as counts only:
`networks`, `sameChannel`, and on 2.4 GHz `overlappingChannel` (channels less than five apart overlap; 1, 6 and 11 are
the non-overlapping set).

### Latency

macOS lets an unprivileged process send ICMP echoes through `socket(AF_INET, SOCK_DGRAM, IPPROTO_ICMP)`; that's how
`/sbin/ping` runs without being setuid ([ping.c](https://github.com/apple-oss-distributions/network_cmds/blob/main/ping.tproj/ping.c),
[icmp(4)](https://keith.github.io/xcode-man-pages/icmp.4.html)). Measured on macOS 27.2: the reply arrives with its
20-byte IPv4 header in front, and the identifier we set is kept. Other processes' echo replies can reach the socket,
so a reply counts only from the target, with our identifier, a sequence number we sent and our random payload.

- **Probe:** 5 echoes 200 ms apart, then up to 1 s for replies: at most 1.8 s, 5 packets. Reported as sent, received,
  loss, min/median/max and jitter (mean change between consecutive round trips). It checks its deadline and its
  `ReadStop` between packets, also while draining a socket that keeps receiving (other processes' echoes arrive on it
  too), so it never runs past its deadline or on after its last request went away; and it leaves the drain when the
  next echo is due, so a busy socket can't cut the probe to one echo.
- **Target:** fixed, `1.1.1.1` (Cloudflare's resolver, anycast, answers ICMP;
  [1.1.1.1](https://developers.cloudflare.com/1.1.1.1/)). Documented in docs/CLI.md. Sent only along a route through
  a router, checked before each echo (Local Network privacy, above). **No router probe.**
- **Reading it:** in the router probes run from Terminal while researching, the first echo came back in 84 ms in one
  run, then 3–5 ms: Wi-Fi power save and ICMP answered on a slow path inflate single samples, so the **median** is the
  figure to read. A network that blocks ICMP shows 100% loss to `1.1.1.1` while browsing works.
- **What it can't say:** the internet median is the whole path, Wi-Fi included. Even with a router median beside it,
  the difference of two ICMP medians wouldn't be "the ISP's part": routers answer pings on a slow path, the two
  probes cross different queues, and a median hides when the delay happened. It's a clue to weigh with the Wi-Fi
  link's figures, not a split.
- **Not spawning `ping`:** possible (fixed path, the router address checked as an IPv4 literal), but the socket is
  cheaper, needs no output parsing and can be tested with fakes.

### DNS

The system's servers are `State:/Network/Global/DNS` `ServerAddresses` (what `scutil --dns` shows as resolver #1).
One timing:

- **The system resolver** (`DNSServiceGetAddrInfo` of the absolute name `www.apple.com.`, for IPv4 and IPv6, until
  the first address): what apps wait. `mDNSResponder` caches, so a recent answer comes back in about a millisecond
  whatever the servers do (measured from a test: 14 ms cold, 1.7 ms cached). Reported as `lookupMs`. It's
  `DNSServiceGetAddrInfo` rather than `getaddrinfo` because a blocking `getaddrinfo` can't be cancelled: a stalled one
  kept the lookup's serial reader busy after its reply had gone out as `null`, so the next request waited behind it.
  - **Its start can block too.** `DNSServiceGetAddrInfo` returns only once `mDNSResponder` has acknowledged the
    request, and the client library waits up to a minute for that. So the start runs on the resolver's own serial
    queue, not the reader's thread: the 2 s deadline covers the start, and the reader returns `null` when it passes.
    One start runs at a time; a lookup that comes while one is stuck is `null` at once rather than queuing behind it,
    so nothing piles up. A start that finishes after its lookup gave up is deallocated where it lands. A lookup
    stopped before it starts (its `ReadStop`) never starts.
  - **Then** the lookup's socket is polled at most 100 ms at a time, and `DNSServiceRefDeallocate` cancels it once
    nobody waits for it, or at the deadline.
  - **One family's negative answer isn't the end.** `kDNSServiceErr_NoSuchRecord` for A (say, on an IPv6-only
    network) waits for AAAA, or the deadline; the lookup fails only when both families have no record.
- **No server is asked directly** (since round 3). Round 2 sent one UDP query per server whose address and route
  weren't local (at most 3), for the server's own response time past the Mac's cache (6 ms for both university
  resolvers here). Each query was another target, chosen by the network, with its own route check and race
  ([Residual race](#residual-race)), and a local server could never be asked anyway. The servers are now
  configuration only: in order, by kind (`local`, `loopback`, `private`, `public`, `other`), never by address: the
  ISP's resolver's address names the ISP, and an IPv6 server's address can carry a MAC address. An IPv4-mapped server
  address is its IPv4 address's kind; an IPv4-compatible or non-numeric one is `other`.
- **Encrypted DNS** (a DoH/DoT profile or an app's `NEDNSSettingsManager` settings;
  [WWDC20 "Enable encrypted DNS"](https://developer.apple.com/videos/play/wwdc2020/10047/)) isn't visible to another
  app: the dynamic store keeps listing the network's servers. **Whole can't tell whether DNS is encrypted**; the skill
  says so.

### VPN and proxy

macOS keeps several `utun` interfaces up for its own services (iCloud, Continuity, Back to My Mac's successors), each
with only a link-local IPv6 address; this Mac had eleven. A VPN's tunnel (`utun`, `ipsec`, `ppp`; WireGuard and
Tailscale use `utun`) has an address of its own. So a VPN is **a point-to-point interface that's up with an IPv4
address that isn't link-local, or an IPv6 address that isn't** (`utun4` with `172.30.2.72` here, a split tunnel). It's
**not** called a full tunnel from the primary interface: OpenVPN's `redirect-gateway def1`
([manual](https://openvpn.net/community-resources/reference-manual-for-openvpn-2-6/)) adds `0.0.0.0/1` and
`128.0.0.0/1` through the tunnel and keeps the original default route, so the primary interface stays Wi-Fi while all
internet traffic goes through the VPN. What's reported is the effective route: `internetViaTunnel` is whether the
routing table's route to `1.1.1.1` (`RTM_GET`, nothing sent) goes out a tunnel, by the route's own interface. Round 1
looked the interface up by the route's source address, which two interfaces can share (a reversed order flipped the
answer); the interface name can't be ambiguous. It says **that one route only**: a VPN can leave `1.1.1.1` out of its
routes (or route only it) and still carry the web traffic the user cares about, so it's a clue, never "your traffic
goes through the VPN". `null` when the route couldn't be read, isn't usable, or goes out a point-to-point interface
that isn't a VPN's.

- **Not detected:** iCloud Private Relay (it's a proxy inside `networkd`, not an interface), app-level proxies and
  VPNs that don't create an interface. Configured VPN services' names (`SCNetworkConnection`) aren't read: they can
  name an employer.
- **Proxies:** `CFNetworkCopySystemProxySettings()`'s `HTTPEnable`, `HTTPSEnable`, `SOCKSEnable`,
  `ProxyAutoConfigEnable`, `ProxyAutoDiscoveryEnable`
  ([docs](https://developer.apple.com/documentation/cfnetwork/cfnetworkcopysystemproxysettings())). Only on/off, never
  the hosts or the PAC URL. They're **configuration**, not where traffic goes: a PAC file (or WPAD) can answer
  `DIRECT` for some or all hosts, so "auto-config on" doesn't mean traffic goes through a proxy. The CLI labels them
  "Proxy settings".

### Firewall

macOS 15 and later have no readable `/Library/Preferences/com.apple.alf.plist` (gone on this Mac) and no API. The
documented way is `socketfilterfw`'s getters, which need no root and change nothing
([Apple: firewall](https://support.apple.com/guide/mac-help/block-connections-to-your-mac-with-a-firewall-mh34041/mac)):

```
$ /usr/libexec/ApplicationFirewall/socketfilterfw --getglobalstate --getstealthmode --getblockall
Firewall is disabled. (State = 0)
Firewall stealth mode is off
Firewall has block all state set to disabled.
```

It runs through `ChildProcess` with a fixed absolute path and fixed arguments (no shell, no caller input, no inherited
descriptors, killed at 2 s), about 4 ms. State 2 means "block all".

### Responsiveness and bufferbloat (from #73; not reported since #79)

Whole no longer reports responsiveness: #79 runs `networkQuality -s` (the download, then the upload, one gauge),
whose report has `responsiveness: null`, and the maintainer dropped the RPM figure as jargon. The diagnosis and the
skill read only capacity and the idle latency, and never infer lag under load from them. What follows is kept for
the record.

`networkQuality` reports the idle round trip (`base_rtt`) and the responsiveness under load in round trips per minute
(RPM). RPM is defined by [draft-ietf-ippm-responsiveness-09](https://datatracker.ietf.org/doc/draft-ietf-ippm-responsiveness/)
("Responsiveness under Working Conditions"): 60 divided by the working round trip in seconds, where that round trip
averages probes on new connections (TCP handshake, TLS handshake, an HTTP GET) and probes on the loaded connections
(the HTTP GET), all while the line is saturated. The draft rates it **poor under 300 RPM** (over 200 ms, the limit for
a usable call), fair to 1000 (60 ms), good to 6000 (10 ms), excellent above; it says idle latency doesn't predict
behaviour under load, and that client and server, not only the network, shape the score.

So **low RPM means poor responsiveness under load**, which is what makes calls and games stutter while the line is
busy. It is **not a measured bufferbloat figure**: `60000 / RPM` counts several round trips of different kinds (TCP,
TLS, HTTP) and `base_rtt` is a different measurement, so `60000 / RPM − idle latency` mixes unlike things. Low RPM is
evidence of poor responsiveness under load, and bufferbloat (queues that fill under load) is **one possible cause**
among others (a busy or distant test server, Wi-Fi contention, the Mac itself); telling which needs idle and loaded
measurements of the same kind (the same probe, idle and under load: a loaded-latency test). Apple's own page rates responsiveness
Low, Medium or High and suggests a router with Smart Queue Management for Low
([Apple: Network Responsiveness](https://support.apple.com/en-us/101942)). `whole net diagnose` includes the last test
as `whole net` does; it never starts one (it costs ~15 s and hundreds of megabytes).

### Left out, and why

| Reading | Why not |
|---|---|
| Wi-Fi name, BSSID, country code | Need Location (a prompt), and identify the place (ROADMAP §6) |
| Router latency | Needs Local Network access (a prompt, TN3179); see Local Network privacy |
| Each DNS server's own response time | A direct query per server: more targets the network chooses, each its own route race, and a local server can't be asked without risking the alert; see DNS |
| A public IPv4 address on the interface or router, global IPv6 addresses, DNS servers' addresses | Identifying (an EUI-64 IPv6 address carries the MAC); reported by kind |
| A fresh Wi-Fi scan | Blocks for seconds and disturbs the link being measured |
| Public IP, ISP name | Needs an outside lookup; identifying (ROADMAP §6) |
| MAC addresses (the Mac's, the router's) | Identifying, and nothing to advise from |
| Encrypted DNS state, Private Relay | Not visible to another app |
| `wdutil info`, `airport -I` | `wdutil` needs root (`sudo wdutil info`); the `airport` tool isn't on macOS 27.2 |
| The apps using the network | #73 keeps process names inside the app (AGENTS.md); the skill points to the Network section's list |
| The router's admin page, SQM state | Needs the router's credentials; the skill tells the user what to look for |
| Interface error counters, retransmits | Too noisy to advise from in one snapshot |

## What to suggest

Thresholds are guidance, not verdicts: the skill gives them as "likely" and ranks by expected gain.

### Speed

| Finding | Reading | Suggest | Likely gain |
|---|---|---|---|
| Weak signal | RSSI below −67 dBm (voice/video needs about −67; below −75 is unreliable), or SNR under 25 dB ([MetaGeek: RSSI](https://www.metageek.com/training/resources/understanding-rssi/)) | Move closer or remove obstacles; put the router high and central; add a mesh node or access point; use Ethernet for a desk | Large: link rate and retries improve together |
| 2.4 GHz | `band` `2.4GHz` with 5/6 GHz possible | Join the 5 or 6 GHz network (same name with band steering, or a separate one) | Large: 2.4 GHz is slow and crowded |
| Crowded channel | many networks on `sameChannel`, any `overlappingChannel` on 2.4 GHz | Set the router's channel to automatic; on 2.4 GHz use 1, 6 or 11 at 20 MHz ([Apple: recommended settings](https://support.apple.com/en-us/102766)) | Medium |
| Old PHY | `802.11n` or older on a newer Mac | A Wi-Fi 6/6E/7 router | Medium to large |
| Wi-Fi vs wired | `wifi` and the link rate well under the plan's speed | An Ethernet cable for the desk | Large for latency and stability |
| Internet slow or lossy | Internet median high (over ~50 ms on a home line) or any loss, with a clean Wi-Fi link | A clue, not a split: the Wi-Fi link looks fine, so the router or the line may be the cause. Restart the router; test again at another time of day; contact the ISP with the numbers if it lasts | — |
| Internet slow or lossy, weak Wi-Fi | Same, with weak signal or a crowded channel | Fix the Wi-Fi first (above): it's the likelier cause | — |
| Slow DNS | `lookupMs` over ~100 ms, or `null` (failed), on more than one run (a cached answer takes about 1 ms) | Another resolver (the ISP's, or a public one) in System Settings › Network › Details › DNS, or on the router | Small: only the first request to each site |
| VPN | `vpn.active`, especially with `internetViaTunnel` true, and the speed test far under the plan | Test with the VPN off to compare; pick a closer server; split tunnel if allowed | Medium to large |
| Busy now | Throughput high during the diagnosis | Look at the apps in Whole's Network section; pause syncs, backups, updates | Varies |
| Hotspot / Low Data Mode | `expensive`, `lowDataMode` | Expected slower and capped; turn Low Data Mode off if not needed | — |

### Security

| Finding | Suggest |
|---|---|
| `security` `none` (open) | Use a VPN on it, or a trusted network; at home, set WPA3 Personal on the router |
| `wep`, `wpaPersonal`, `wpaPersonalMixed`, `dynamicWEP`, `wpaEnterprise` | Broken or deprecated: switch the router to WPA3 Personal, or WPA2/WPA3 Transitional for old devices, AES only, never TKIP ([Apple](https://support.apple.com/en-us/102766)) |
| `wpa2Personal`, `wpa2Enterprise` | Not broken; WPA3 is newer. On a managed network, contact the administrator rather than replacing Enterprise with Personal |
| `wpa3Personal`, `wpa3Transition`, `wpa3Enterprise` | Newer WPA3 modes; no WPA2-style deprecation advice |
| `personal`, `enterprise` | CoreWLAN doesn't identify the WPA version; report without a security judgment |
| `owe` / `oweTransition` | Encrypted but unauthenticated (Enhanced Open): treat like a public network |
| Firewall off | System Settings › Network › Firewall: turn it on (matters most on public networks); stealth mode for public networks |
| Public or unknown network, no VPN | A VPN, or at least only HTTPS sites; turn off sharing services |
| HTTP/SOCKS proxy or PAC on, unexpected | Check who set it (System Settings › Network › Details › Proxies); an unknown proxy sees the traffic |
| DNS | Whole can't see whether DNS is encrypted; if the user wants it, a DoH/DoT profile or the router's setting |

## Decision

- `whole net diagnose` (`net.diagnose`) reports the facts above in one read-only reply, with every read behind a
  `BlockingReader` (own serial queue, deadline → `null`, cancellation) and sensors behind injectable `Calls`.
- It sends little (5 ICMP echoes to `1.1.1.1` and one system lookup of `www.apple.com.`), **nothing to an address it
  can see is on a local network**: each echo only when `LocalNetworkGuard` allows it from the normalized address and
  its route in the routing table, checked again right before every echo, failing closed. No DNS server is asked
  directly. The check can't be atomic with the send ([Residual race](#residual-race)): worst case, one echo and macOS's
  Local Network alert once, with nothing exposed. It spawns one fixed tool (`socketfilterfw`). One reader per
  resource, one read at a time, never on the sampling clock; a probe nobody waits for stops.
- The reply carries no public, carrier-NAT or global IPv6 address and no DNS server's address: kinds instead.
- The `whole-network` skill reads it, asks before a speed test, and turns it into ranked advice; it changes nothing.
