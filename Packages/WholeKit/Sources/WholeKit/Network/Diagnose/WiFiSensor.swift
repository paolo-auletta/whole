import CoreWLAN
import Foundation

/// What CoreWLAN gives about the Wi-Fi link, raw (its enums' values), for `WiFiSensor.wifi(_:)` to name.
public struct WiFiReading: Sendable, Equatable {
    /// Whether the Mac has a Wi-Fi interface at all.
    public var present: Bool
    public var powerOn: Bool
    /// The joined network's channel: number, `CWChannelBand` and `CWChannelWidth` raw values; nil when not joined.
    public var channel: Channel?
    /// dBm; 0 means unknown, as CoreWLAN returns it.
    public var rssi: Int
    public var noise: Int
    /// `CWPHYMode` raw value.
    public var phyMode: Int
    /// Mbps.
    public var transmitRate: Double
    /// `CWSecurity` raw value.
    public var security: Int
    /// The channels of the networks in the last scan the system made, nil when it has none.
    public var scanned: [Channel]?

    public struct Channel: Sendable, Equatable {
        public var number: Int
        public var band: Int
        public var width: Int

        public init(number: Int, band: Int, width: Int) {
            self.number = number
            self.band = band
            self.width = width
        }
    }

    public init(
        present: Bool, powerOn: Bool, channel: Channel?, rssi: Int, noise: Int, phyMode: Int, transmitRate: Double,
        security: Int, scanned: [Channel]?
    ) {
        self.present = present
        self.powerOn = powerOn
        self.channel = channel
        self.rssi = rssi
        self.noise = noise
        self.phyMode = phyMode
        self.transmitRate = transmitRate
        self.security = security
        self.scanned = scanned
    }

    public static let absent = WiFiReading(
        present: false, powerOn: false, channel: nil, rssi: 0, noise: 0, phyMode: 0, transmitRate: 0, security: 0,
        scanned: nil)
}

/// The Wi-Fi link for `whole net diagnose`, from CoreWLAN's `CWInterface`, without Location: signal (RSSI), noise,
/// channel, band and width, PHY mode, transmit rate and security need no permission. `ssid()`, `bssid()` and
/// `countryCode()` need Location, so they're never called (ROADMAP §6 keeps the Wi-Fi name out of the pilot), and no
/// scan is started: a scan blocks for seconds and takes the radio off its channel, which would disturb the link
/// being diagnosed. The neighbours come from `cachedScanResults()`, the system's own last scan (docs/research/
/// NETWORK-DIAGNOSE.md).
public enum WiFiSensor {
    public struct Calls: Sendable {
        /// The interface's state, nil when CoreWLAN couldn't be asked.
        public var read: @Sendable () -> WiFiReading?

        public init(read: @escaping @Sendable () -> WiFiReading?) {
            self.read = read
        }

        public static let live = Calls(read: readInterface)
    }

    /// The link as `whole net diagnose` reports it.
    public static func wifi(_ reading: WiFiReading) -> NetworkDiagnosis.WiFi {
        guard reading.present else { return .init(state: "unavailable") }
        guard reading.powerOn else { return .init(state: "off") }
        guard let channel = reading.channel, reading.phyMode != 0 else { return .init(state: "notConnected") }
        let rssi = reading.rssi != 0 ? reading.rssi : nil
        let noise = reading.noise != 0 ? reading.noise : nil
        return NetworkDiagnosis.WiFi(
            state: NetworkDiagnosis.WiFi.connected, rssiDbm: rssi, noiseDbm: noise,
            snrDb: rssi.flatMap { rssi in noise.map { rssi - $0 } },
            channel: channel.number > 0 ? channel.number : nil, band: band(channel.band),
            channelWidthMHz: width(channel.width), phyMode: phyMode(reading.phyMode),
            transmitRateMbps: reading.transmitRate > 0 && reading.transmitRate.isFinite
                ? (reading.transmitRate * 10).rounded() / 10 : nil,
            security: security(reading.security),
            nearby: reading.scanned.map { nearby($0, around: channel) })
    }

    /// Counts the scanned networks against the joined one's channel.
    public static func nearby(_ scanned: [WiFiReading.Channel], around own: WiFiReading.Channel)
        -> NetworkDiagnosis.WiFi.Nearby
    {
        let sameBand = scanned.filter { $0.band == own.band }
        let same = sameBand.filter { $0.number == own.number }.count
        let overlapping =
            own.band == 1
            ? sameBand.filter { $0.number != own.number && abs($0.number - own.number) < 5 }.count : nil
        return .init(networks: scanned.count, sameChannel: same, overlappingChannel: overlapping)
    }

    /// `CWChannelBand`.
    public static func band(_ raw: Int) -> String? {
        switch raw {
        case 1: "2.4GHz"
        case 2: "5GHz"
        case 3: "6GHz"
        default: nil
        }
    }

    /// `CWChannelWidth`, in MHz.
    public static func width(_ raw: Int) -> Int? {
        switch raw {
        case 1: 20
        case 2: 40
        case 3: 80
        case 4: 160
        default: nil
        }
    }

    /// `CWPHYMode`.
    public static func phyMode(_ raw: Int) -> String? {
        switch raw {
        case 1: "802.11a"
        case 2: "802.11b"
        case 3: "802.11g"
        case 4: "802.11n"
        case 5: "802.11ac"
        case 6: "802.11ax"
        case 7: "802.11be"
        default: nil
        }
    }

    /// `CWSecurity`. `personal` and `enterprise` are WPA or WPA2 without the version.
    public static func security(_ raw: Int) -> String {
        switch raw {
        case 0: "none"
        case 1: "wep"
        case 2: "wpaPersonal"
        case 3: "wpaPersonalMixed"
        case 4: "wpa2Personal"
        case 5: "personal"
        case 6: "dynamicWEP"
        case 7: "wpaEnterprise"
        case 8: "wpaEnterpriseMixed"
        case 9: "wpa2Enterprise"
        case 10: "enterprise"
        case 11: "wpa3Personal"
        case 12: "wpa3Enterprise"
        case 13: "wpa3Transition"
        case 14: "owe"
        case 15: "oweTransition"
        default: "unknown"
        }
    }

    private static func channel(_ channel: CWChannel) -> WiFiReading.Channel {
        WiFiReading.Channel(
            number: channel.channelNumber, band: channel.channelBand.rawValue, width: channel.channelWidth.rawValue)
    }

    private static func readInterface() -> WiFiReading? {
        guard let interface = CWWiFiClient.shared().interface() else { return .absent }
        let scanned = interface.cachedScanResults().map { networks in
            networks.compactMap { $0.wlanChannel.map(channel) }
        }
        return WiFiReading(
            present: true, powerOn: interface.powerOn(), channel: interface.wlanChannel().map(channel),
            rssi: interface.rssiValue(), noise: interface.noiseMeasurement(),
            phyMode: interface.activePHYMode().rawValue, transmitRate: interface.transmitRate(),
            security: interface.security().rawValue, scanned: scanned)
    }
}
