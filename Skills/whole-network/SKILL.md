---
name: whole-network
description: Diagnoses this Mac's internet connection with Whole, a command-line tool that reads the live connection (Wi-Fi signal, noise, channel and security, latency to the internet, DNS, VPN, proxy and firewall, the last speed test) and explains in plain language what makes it slow or unsafe, with concrete, prioritized fixes. Read this skill before running anything, since it says which commands to run, when to ask first, and how to read their replies. Use when the user says their internet or Wi-Fi is slow, laggy or keeps dropping, asks how to speed up their connection, has lag or stutter on video calls, games or streaming, asks whether their network or Wi-Fi is secure, or wants a speed test. Not for general networking questions that need no reading from this Mac, configuring a router for them, debugging their own server or code, or other Mac problems (CPU, memory, heat, disk).
license: MIT
---

# Whole: diagnose the connection

Whole is a menu bar app on this Mac. Its `whole` command reads the connection. Everything here is read-only: you never
change a setting yourself; you tell the user how.

## 1. Run the diagnosis

```sh
whole net diagnose --json
```

Run it first, with your normal command tool, from any directory. It takes about 2 seconds (5 at most) and sends little
(5 pings to `1.1.1.1` and one lookup of `www.apple.com` through the system resolver), nothing to an address it can
see is on the local network, so macOS doesn't ask the user for Local Network access. If Whole isn't running, the command starts it
in the background. Don't run `whole --help` or other commands first. Its reply already contains what `whole net`
reports (the traffic right now and the last speed test), so you don't need `whole net --json` too.

If `whole` isn't on PATH, try `/Applications/Whole.app/Contents/Helpers/whole net diagnose --json`. If that isn't
there either, say "I couldn't find the `whole` command on PATH or in /Applications/Whole.app." and stop.

## 2. Read the test state, then offer one only with a yes

First read `speedTest.state`: `idle` means no test is running. `running` means a test you didn't start is in progress;
don't start or offer another, and don't treat the throughput or latency measured meanwhile as a quiet-line baseline.
Read `speedTest.progress.phase` (`starting`, `download` or `upload`) and, when relevant, say one is already running
and ask whether to wait for it. `stopping` or `finishing` also means a new test isn't available yet; `last` is still
the last finished test, not the one in progress.

The diagnosis reads the link but not the line's capacity. That's the speed test (the download, then the upload):

```sh
whole net speedtest --json
```

**Ask before running it**, every time: it uses the connection flat out for about 15 seconds (a few hundred megabytes
on a fast line), which slows everything else meanwhile, and can't be repeated within a minute. Only offer it while
`speedTest.state` is `idle`, and when it would add information: the complaint is about capacity (not just latency or
security), the link isn't already busy, and `speedTest.last` is `null`, older than a day, or from a different
connection. A slow line's capacity won't explain lag by itself; an old result may not describe the current one.
Don't run a speed test while a test is already running or the measured link is busy, and don't promise a new test
from a security-only question. Say what it costs.
Skip it when the user only asks about security. If they say no, diagnose without it and say what it would have
added. Run it at most once.

Its errors: `speed-test-cooldown` (one ran less than a minute ago: use `speedTest.last` instead, or wait the seconds
in the hint), `speed-test-busy` (one is running: wait for it, then read `whole net --json`), `speed-test-failed` (it
couldn't finish; the message says why, often no connection).

## 3. Read the replies

Check `schema` (anything but `whole/v1`: say the reply wasn't understood and stop), then `ok`. In `data`, `null`
means Whole couldn't read it: say "couldn't read", never 0, and don't guess. An unknown enum value means "unknown".
A missing object means an older Whole: skip it.

**The link** (`connection`): `type` `wifi`, `ethernet`, `cellular` or `other`; `null` type means no connection.
`online: false` means macOS sees no internet. `expensive: true` is a phone's hotspot or tethering (slower and often
capped). `lowDataMode: true` is Low Data Mode. `ipv4AddressKind`: `linkLocal` (`169.254.…`) means the router didn't
give an address (DHCP failed): restart the router or rejoin. `public` means the Mac sits directly on the internet with
no router's NAT in front (the firewall matters more); `carrierNAT` means the ISP shares one address among customers
(can break port forwarding and some games). Whole shows only private addresses; never ask for the others.

**Wi-Fi** (`wifi`, only when `state` is `connected`):

| Field | Good | Weak |
|---|---|---|
| `rssiDbm` | −50 to −67 | below −67 hurts calls; below −75 is unreliable |
| `snrDb` | 25 or more | under 20 is poor; under 10 barely works |
| `band` | `5GHz` or `6GHz` | `2.4GHz` is slower and crowded |
| `phyMode` | `802.11ax`/`802.11be` (Wi-Fi 6/6E/7) | `802.11n` or older caps speed |
| `transmitRateMbps` | well above the internet plan | near or under the plan's speed: Wi-Fi is the limit |
| `nearby.sameChannel` | 1–2 (it usually counts the user's own network) | many: a crowded channel |
| `nearby.overlappingChannel` | 0 (2.4 GHz only) | any: neighbours' channels overlap |

`state` `off` or `notConnected` while `connection.type` is `ethernet` is normal.

**Latency** (`latency.internet`, pings to `1.1.1.1`): read `medianMs`, not `maxMs` (one slow ping is normal: Wi-Fi
power saving). It's the whole path: the Wi-Fi link, the router, the line and beyond, together. Treat it as a clue,
never as a split between them.
- Median under ~30 ms is typical on a home line; far more, or any `lossPercent`, means something on the path is slow
  or dropping. With a weak or crowded Wi-Fi link (below), the Wi-Fi is the likelier cause; with a clean Wi-Fi link (or
  Ethernet), the router, the line or the VPN is.
- 100% loss while `online` is true and browsing works usually means the network blocks ping, not that the internet is
  down.
- `jitterMs` over ~10–20 ms makes calls choppy.
- `latency.router` is `null` with `routerSkipped: "localNetworkPrivacy"`: Whole doesn't test the router, since that
  would make macOS ask for Local Network permission. Don't call it unreadable; judge the local link from the Wi-Fi
  figures instead.
- `latency.internet` `null` with `internetSkipped`: Whole didn't ping, on purpose. `localNetworkPrivacy`: the route to
  `1.1.1.1` doesn't go through a router (an unusual setup: a direct route out of Wi-Fi or Ethernet); `routeUnknown`:
  the Mac's routing table had no usable route to it (often no internet route at all); `routeChanged`: the network
  changed during the check, so run it again. Say which; don't call it a failure of the line.

**DNS** (`dns`): `lookupMs` is how long the Mac's own resolver took to look up `www.apple.com`: what apps wait.
Under ~2 ms came from the Mac's cache; tens of ms is normal; over ~100 ms is slow, and `null` means the lookup failed
or took over 2 s. One slow or failed lookup can be a blip: run the diagnosis again before calling DNS slow. `servers`
lists the configured DNS servers in order by `kind` (`local`: on the home network, usually the router; `public`: the
ISP's or a public resolver; `private`: reached through a VPN or another router; `loopback`: on this Mac; `other`: an
unusual address, a VPN or proxy app's, say), never by address. It's configuration only: Whole doesn't ask the servers
directly, so there's no per-server speed, and it can't say which server is slow. Slow DNS only delays the first
request to each site; it doesn't make downloads slower. Whole can't tell whether DNS is encrypted.

**VPN** (`vpn`): `active` means a VPN tunnel is up. `internetViaTunnel` says only where the Mac's route to `1.1.1.1`
goes: `true`, through the tunnel (so that probe's latency includes the VPN); `false`, around it. A VPN can leave
`1.1.1.1` out and still carry the user's web traffic, or the reverse, so never turn it into "your traffic goes (or
doesn't go) through the VPN": say "the route to 1.1.1.1 goes through (or bypasses) the VPN". `null`: unknown, say so;
don't guess. It can't see iCloud Private Relay.

**Proxy** (`proxy`): these are the proxy *settings*: any `true` means a proxy is configured, not that traffic goes
through one (an auto-config/PAC file can send everything `DIRECT`). An unexpected setting is a security question.

**Firewall** (`firewall.enabled`): macOS's application firewall. `false` is common at home, worth turning on for
public networks.

**Traffic now** (`throughput`): bits per second during the diagnosis. Several Mbps means something was busy, which
inflates latency; Whole's Network section (click Whole's menu bar icon, then switch its header to Network) lists the apps using the
network most.
Whole doesn't report them here.

**Speed test** (`speedTest.last`, or the speed test's `data`): `downloadBitsPerSecond`, `uploadBitsPerSecond` (÷
1,000,000 for Mbps), `idleLatencyMs`, `testedAt`. The test measures capacity and the idle round trip, not how the
line holds up while it's busy: don't infer lag under load (or bufferbloat) from it. A test from long ago may not
reflect now: give its date.

**`ok: false`:** `ipc-permission-denied`, or `app-launch-failed` inside a sandbox: run the same command again outside
the sandbox through your normal permission request; if you can't, ask the user to run `whole net diagnose` in their
own terminal. `app-launch-failed` outside one: pass on its hint. `usage`: you mistyped the command; run it as written
here (it's `whole net`). Any other code: say what went wrong with its hint; retry once only for `timeout`. If you got no reply at all, say "I couldn't get a reading from Whole in this session.
Run `whole net diagnose` in Terminal to see it." Never give readings you didn't get.

When Whole errors or seems misconfigured, run `whole doctor --json` and relay its fixes.

## 4. Draw the answer

**The answer is a picture, then one to three sentences**, for a quick question too. Many chats show one, each in its own
way, and the script below says how to in this one, so **run it before you write anything**. An answer in text alone is
unfinished, unless the script says this chat can't show it.

Draw the readings with the script, not with your own HTML. Replace every word in capitals with the reply's own value,
and leave out what you didn't read:

```sh
sh "<this folder>/../whole/assets/draw.sh" <<'JS'
show(
  facts([
    ["Wi-Fi signal", DBM + " dBm", TONE], ["Internet", PING_MS + " ms", TONE], ["Ping loss", LOST + "%", TONE],
    ["DNS", DNS_MS + " ms", TONE],
  ]),
  title("Speed test, " + TEST_DATE)
    + rings(speed(DOWNLOAD_BITS_PER_SECOND, "Download", "blue"), speed(UPLOAD_BITS_PER_SECOND, "Upload", "purple"))
    + note("An earlier test, maybe on another network"),
)
JS
```

`TONE` is `"warn"` or `"bad"` for a reading that section 3 calls a problem, otherwise `null`. Leave out:

- the Wi-Fi signal, unless `connection.type` is `wifi`: Wi-Fi can be on while the Mac uses a cable
- a speed test whose `interface` isn't the current connection's: it says nothing about this one
- the note, for a test you just ran

It prints how to show the picture in this chat: do exactly that. Then write the verdict and the next step. The picture
has the numbers, so don't list them again unless the script says to.

`../whole/visuals.md` has every part and which to use when. Answer in text for an
error, for a question to the user, or if the script can't run here: a picture isn't worth a permission request.

## 5. Answer

1. **The verdict** opens the text, one line on where the problem most likely is: the Wi-Fi link, the router or the
   line, DNS, the VPN, something using the connection, or nothing visible right now. Name a cause only from a reading, and say
   "likely" when the readings only point at it.
2. **Evidence**: the picture (**Draw the answer**). Without one, the two to four readings behind the verdict, in plain
   words and rounded ("signal −72 dBm, weak", "internet 18 ms, no loss").
3. **Speed fixes**, ranked by likely gain, each with how much it should help:
   - Weak signal or 2.4 GHz: move closer or clear the path, join the 5/6 GHz network, put the router high and central,
     add a mesh node; Ethernet for a desk. Usually the biggest gain on Wi-Fi.
   - Crowded channel: set the router's channel to automatic; on 2.4 GHz use 1, 6 or 11 at 20 MHz.
   - Slow or lossy internet with a clean Wi-Fi link: restart the router and check its firmware (if old, `802.11n`, a
     newer router); if it lasts, test again at another time and contact the ISP with the numbers.
   - VPN (when it may carry the traffic): compare a speed test with it off; pick a closer server.
   - DNS: if lookups are slow or fail again and again, another resolver (the ISP's, or a public one) in System
     Settings › Network › (the network) › Details › DNS, or on the router. Small gain.
   - Busy connection: check Whole's Network section for the apps using it; pause syncs, updates, backups.
4. **Security**, when asked or when something is off:
    - `security` `none`, `wep`, `wpaPersonal`, `wpaPersonalMixed`, `dynamicWEP`, `wpaEnterprise` or
      `wpaEnterpriseMixed`: open, broken or deprecated. At home: set the router to WPA3 Personal (or WPA2/WPA3
      Transitional for old devices), AES, never TKIP. Elsewhere: use a VPN or another network. `owe`/`oweTransition`
      is encrypted but open to anyone: treat as public. `wpa2Personal` and `wpa2Enterprise` are not broken;
      `wpa3Personal`, `wpa3Transition` and `wpa3Enterprise` are newer. On a managed network, don't tell the user to
      replace Enterprise with Personal or suggest changing the organization's authentication: contact its
      administrator. `personal` and `enterprise` don't identify the WPA version, so report them without calling
      them good or bad.
   - Firewall off: System Settings › Network › Firewall, on; stealth mode for public networks.
   - Unknown proxy setting on: System Settings › Network › (the network) › Details › Proxies; ask who set it.
   - Public network without a VPN: a VPN, HTTPS only, sharing off.
5. **What it can't know**: one moment, not a history; the line's capacity without a speed test; the router's own
   latency (Whole stays off the local network); how the internet latency splits between Wi-Fi, router and ISP; the
   Wi-Fi network's name (Whole doesn't read it); other devices on the network; the router's own settings (SQM,
   channel, firmware); whether DNS is encrypted; which app uses the connection (that's in Whole's window, not here).

Keep it short, never paste the raw JSON, and never run commands that change settings: give the user the steps.

## Before you send the answer

Have you run the script and shown the picture the way it said (**Draw the answer**)? If not, do that first.
