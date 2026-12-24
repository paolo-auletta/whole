import Foundation

/// One finished speed test: Apple's `networkQuality` (docs/CLI.md, `whole net speedtest`). In the `whole/v1` shape:
/// rates in bits per second, latency in milliseconds, a value the test didn't report `null`.
public struct SpeedTestResult: Codable, Sendable, Equatable {
    /// When the test started.
    public var testedAt: Date
    /// How long it ran.
    public var durationMs: Int
    /// The download capacity, in bits per second.
    public var downloadBitsPerSecond: Int64?
    public var uploadBitsPerSecond: Int64?
    /// The round trip with the connection idle, in milliseconds, one decimal.
    public var idleLatencyMs: Double?
    /// The interface the test ran on (`en0`).
    public var interface: String?

    public init(
        testedAt: Date, durationMs: Int, downloadBitsPerSecond: Int64?, uploadBitsPerSecond: Int64?,
        idleLatencyMs: Double?, interface: String?
    ) {
        self.testedAt = testedAt
        self.durationMs = durationMs
        self.downloadBitsPerSecond = downloadBitsPerSecond
        self.uploadBitsPerSecond = uploadBitsPerSecond
        self.idleLatencyMs = idleLatencyMs
        self.interface = interface
    }

    /// Every field, `null` ones included (docs/CLI.md: a field that applies but has no value is `null`).
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(testedAt, forKey: .testedAt)
        try container.encode(durationMs, forKey: .durationMs)
        try container.encode(downloadBitsPerSecond, forKey: .downloadBitsPerSecond)
        try container.encode(uploadBitsPerSecond, forKey: .uploadBitsPerSecond)
        try container.encode(idleLatencyMs, forKey: .idleLatencyMs)
        try container.encode(interface, forKey: .interface)
    }

    /// Reads the report `networkQuality -c` writes: `dl_throughput` and `ul_throughput` (bits per second),
    /// `base_rtt` (milliseconds), `interface_name`. Nil when it measured neither direction
    /// (a test that couldn't reach its server writes a report too).
    public init?(report: Data, testedAt: Date, duration: Duration) {
        guard let report = try? JSONDecoder().decode(Report.self, from: report) else { return nil }
        let download = report.download.flatMap(Self.rate)
        let upload = report.upload.flatMap(Self.rate)
        guard download != nil || upload != nil else { return nil }
        self.init(
            testedAt: testedAt, durationMs: Int(exactly: (duration / .milliseconds(1)).rounded()) ?? 0,
            downloadBitsPerSecond: download,
            uploadBitsPerSecond: upload,
            idleLatencyMs: report.baseRTT.flatMap {
                $0.isFinite && $0 >= 0 && $0 < 1e9 ? ($0 * 10).rounded() / 10 : nil
            },
            interface: report.interface.flatMap { $0.isEmpty ? nil : $0 })
    }

    /// A rate the report gives, as a whole number: nil unless it's finite, positive and under a petabit (anything
    /// else is a malformed report, never a trap in the conversion).
    static func rate(_ value: Double) -> Int64? {
        value.isFinite && value > 0 && value < 1e15 ? Int64(exactly: value.rounded()) : nil
    }

    /// The keys read from `networkQuality`'s report.
    private struct Report: Decodable {
        var download: Double?
        var upload: Double?
        var baseRTT: Double?
        var interface: String?

        enum CodingKeys: String, CodingKey {
            case download = "dl_throughput"
            case upload = "ul_throughput"
            case baseRTT = "base_rtt"
            case interface = "interface_name"
        }
    }
}

/// A running speed test's live figures, from the line `networkQuality` redraws on its terminal
/// (`Downlink: 88.582 Mbps, 333 RPM - Uplink: 0.000 Mbps, 0 RPM`). Also the `progress` frames of
/// `whole net speedtest`.
///
/// The test runs in sequence (`networkQuality -s`): the download first, then the upload. While it measures the
/// download the uplink reads 0; once the upload starts, the downlink keeps its final figure and the uplink climbs. So
/// the upload phase begins when the uplink first moves, and it never goes back (`following(_:)`).
public struct SpeedTestProgress: Codable, Sendable, Equatable {
    /// In the order a test goes through them. Extensible: readers treat an unfamiliar value as `unknown`.
    public enum Phase: String, Codable, Sendable, Comparable {
        /// Started, nothing measured yet (finding a server, the idle latency).
        case starting
        /// The download is being measured.
        case download
        /// The download is done (its figure stays) and the upload is being measured.
        case upload

        private var order: Int {
            switch self {
            case .starting: 0
            case .download: 1
            case .upload: 2
            }
        }

        public static func < (a: Self, b: Self) -> Bool { a.order < b.order }
    }

    public var phase: Phase
    /// The download so far; in the upload phase, its final figure. Nil until it has moved.
    public var downloadBitsPerSecond: Int64?
    /// The upload so far; nil until the upload phase.
    public var uploadBitsPerSecond: Int64?

    public init(phase: Phase, downloadBitsPerSecond: Int64? = nil, uploadBitsPerSecond: Int64? = nil) {
        self.phase = phase
        self.downloadBitsPerSecond = downloadBitsPerSecond
        self.uploadBitsPerSecond = uploadBitsPerSecond
    }

    public static let starting = SpeedTestProgress(phase: .starting)

    /// The rate the phase measures: the gauge's. Nil while starting.
    public var currentBitsPerSecond: Int64? {
        switch phase {
        case .starting: nil
        case .download: downloadBitsPerSecond
        case .upload: uploadBitsPerSecond
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(phase, forKey: .phase)
        try container.encode(downloadBitsPerSecond, forKey: .downloadBitsPerSecond)
        try container.encode(uploadBitsPerSecond, forKey: .uploadBitsPerSecond)
    }

    /// The progress a line of `networkQuality`'s terminal output says, or nil for any other line: `upload` once the
    /// uplink moves, `download` once the downlink alone has, `starting` before (`0.000 Mbps` both ways). A direction
    /// at 0 has no figure yet. The RPMs on the line aren't kept.
    public init?(line: String) {
        let halves = Self.withoutEscapes(line).components(separatedBy: " - ")
        guard halves.count == 2, let down = Self.direction(halves[0], named: "Downlink"),
            let up = Self.direction(halves[1], named: "Uplink")
        else { return nil }
        let phase: Phase = up > 0 ? .upload : down > 0 ? .download : .starting
        self.init(
            phase: phase, downloadBitsPerSecond: down > 0 ? down : nil, uploadBitsPerSecond: up > 0 ? up : nil)
    }

    /// This line's figures after `previous`, the test's progress so far: the phase never goes back (a line that
    /// reads the uplink at 0 once the upload has started is still the upload), and a figure the line doesn't have
    /// keeps the one before. A later phase's figure is never carried back: the upload has none while downloading.
    public func following(_ previous: SpeedTestProgress?) -> SpeedTestProgress {
        guard let previous else { return self }
        let phase = max(phase, previous.phase)
        return SpeedTestProgress(
            phase: phase, downloadBitsPerSecond: downloadBitsPerSecond ?? previous.downloadBitsPerSecond,
            uploadBitsPerSecond: phase == .upload ? uploadBitsPerSecond ?? previous.uploadBitsPerSecond : nil)
    }

    /// The rate in `Downlink: 233.261 Mbps, 145 RPM` (its RPM checked, not kept).
    private static func direction(_ text: String, named name: String) -> Int64? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix(name + ":") else { return nil }
        let parts = trimmed.dropFirst(name.count + 1).split(separator: ",").map {
            $0.split(separator: " ", omittingEmptySubsequences: true)
        }
        guard parts.count == 2, parts[0].count == 2, parts[1].count == 2, parts[1][1] == "RPM",
            let value = Double(parts[0][0]), value.isFinite, value >= 0, let rpm = Int(parts[1][0]), rpm >= 0,
            rpm < 1_000_000_000
        else { return nil }
        let scale: Double
        switch parts[0][1] {
        case "bps": scale = 1
        case "Kbps": scale = 1e3
        case "Mbps": scale = 1e6
        case "Gbps": scale = 1e9
        default: return nil
        }
        let rate = value * scale
        guard rate < 1e15, let whole = Int64(exactly: rate.rounded()) else { return nil }
        return whole
    }

    /// The line without the terminal's escape sequences (`ESC [ 2 K` clears it before each redraw).
    static func withoutEscapes(_ line: String) -> String {
        var result = ""
        var scalars = line.unicodeScalars.makeIterator()
        while let scalar = scalars.next() {
            guard scalar == "\u{1B}" else {
                if scalar.properties.generalCategory != .control { result.unicodeScalars.append(scalar) }
                continue
            }
            // CSI: ESC [ parameters, then a final letter.
            guard scalars.next() == "[" else { continue }
            while let next = scalars.next(), !(("@"...("~")).contains(next)) {}
        }
        return result
    }
}
