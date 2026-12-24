/// CPU and GPU temperatures in degrees Celsius, each the **average** of that group's readable sensors.
///
/// Average, not max: an Apple Silicon chip reports dozens of CPU sensors (about 50 on an M4) whose spread under load
/// is 20 °C or more, and the hottest one jumps with every short burst on a single core. The average moves smoothly,
/// and tracks sustained heat.
public struct Temperatures: Sendable, Equatable {
    /// Where the readings came from.
    public enum Source: String, Sendable {
        case smc
        case hid
    }

    /// Nil when no CPU sensor had a plausible reading.
    public var cpu: Double?
    /// Nil when no GPU sensor had a plausible reading.
    public var gpu: Double?
    public var source: Source

    public init(cpu: Double?, gpu: Double?, source: Source) {
        self.cpu = cpu
        self.gpu = gpu
        self.source = source
    }

    /// Whether `celsius` can be a die temperature: above 10 °C and at most 150 °C. Some sensors
    /// read a few degrees, 0 or a negative number right after boot or when their block is unused; those are dropped,
    /// never shown.
    public static func isPlausible(_ celsius: Double) -> Bool { celsius > 10 && celsius <= 150 }

    /// The mean of the plausible values, or nil when there are none.
    public static func average(_ values: [Double]) -> Double? {
        let valid = values.filter(isPlausible)
        guard !valid.isEmpty else { return nil }
        return valid.reduce(0, +) / Double(valid.count)
    }
}

/// Reads CPU and GPU temperatures. A protocol so callers and tests don't need the hardware.
public protocol TemperatureSensing: Sendable {
    /// The current temperatures, or nil when no sensor is readable (CI VMs have none). Never a fake zero.
    ///
    /// **Blocks** for the hardware round trips (about 10 ms of wall time and 1 ms of CPU per sample on an M4, ~17 ms
    /// more on the first call for key discovery; the HID fallback costs about 1 ms per sensor read): call it off the
    /// main thread.
    func sample() -> Temperatures?
}

/// Which temperature a sensor belongs to.
enum TemperatureGroup: Sendable, Equatable {
    case cpu
    case gpu
}

// MARK: - SMC

/// A four-character SMC code, used both for keys (`Tp01`) and value types (`flt `). Stored big-endian, the way the
/// SMC takes it.
struct SMCCode: RawRepresentable, Hashable, Sendable, CustomStringConvertible {
    var rawValue: UInt32

    init(rawValue: UInt32) { self.rawValue = rawValue }

    /// Nil unless `string` is exactly four ASCII characters.
    init?(_ string: String) {
        let bytes = Array(string.utf8)
        guard bytes.count == 4, bytes.allSatisfy({ $0 < 0x80 }) else { return nil }
        rawValue = bytes.reduce(0) { $0 << 8 | UInt32($1) }
    }

    var description: String {
        let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: rawValue >> $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// The number of keys (`ui32`, big-endian).
    static let keyCount = SMCCode(rawValue: 0x234B_4559)  // "#KEY"
    /// A 32-bit little-endian float, the type of every Apple Silicon temperature key.
    static let float = SMCCode(rawValue: 0x666C_7420)  // "flt "
}

/// The size and type of an SMC key.
struct SMCKeyInfo: Sendable, Equatable {
    var size: UInt32
    var type: SMCCode

    init(size: UInt32, type: SMCCode) {
        self.size = size
        self.type = type
    }
}

/// Read-only access to the SMC. The real one wraps the AppleSMC user client; tests replay a recorded key list.
protocol SMCReading {
    /// The key at `index`, or nil when the call fails.
    func key(at index: UInt32) -> SMCCode?
    /// The size and type of `key`, or nil when it doesn't exist.
    func info(of key: SMCCode) -> SMCKeyInfo?
    /// The raw bytes of `key` (`size` of them), or nil when the read fails.
    func read(_ key: SMCCode, size: UInt32) -> [UInt8]?
}

/// The SMC temperature keys found on this Mac, by group.
struct SMCTemperatureKeys: Sendable, Equatable {
    var cpu: [SMCCode]
    var gpu: [SMCCode]

    init(cpu: [SMCCode], gpu: [SMCCode]) {
        self.cpu = cpu
        self.gpu = gpu
    }

    var isEmpty: Bool { cpu.isEmpty && gpu.isEmpty }

    /// Finds the temperature keys by enumerating every SMC key, with no per-chip table: `Tp*` and `Te*` (performance
    /// and efficiency cores) are CPU, `Tg*` is GPU, and only 4-byte `flt ` keys are kept. Values aren't read here:
    /// a sensor whose read fails or is implausible now may work later, so readability and plausibility are checked on
    /// every sample instead.
    ///
    /// Nil when the scan couldn't run or was cut short (`#KEY` unreadable, or a key-by-index call failed), so the caller
    /// can retry (an SMC where one index always fails is rescanned about once a minute at the backoff cap, and shows no
    /// temperature); an empty result means the scan completed and found nothing. A key whose info call fails is skipped:
    /// that's a property of the key, not of the scan. Costs one SMC call per key (about 2,300 on an M4, ~8 ms), so keep the result.
    static func discover(in smc: some SMCReading) -> SMCTemperatureKeys? {
        var keys = SMCTemperatureKeys(cpu: [], gpu: [])
        guard let count = keyCount(in: smc) else { return nil }
        for index in 0..<count {
            guard let key = smc.key(at: index) else { return nil }
            guard let group = group(of: key),
                let info = smc.info(of: key), info.size == 4, info.type == .float
            else { continue }
            switch group {
            case .cpu: keys.cpu.append(key)
            case .gpu: keys.gpu.append(key)
            }
        }
        return keys
    }

    /// The group a key belongs to by its prefix, or nil when it isn't a CPU or GPU temperature key.
    static func group(of key: SMCCode) -> TemperatureGroup? {
        switch key.rawValue >> 16 {
        case 0x5470, 0x5465: .cpu  // "Tp", "Te"
        case 0x5467: .gpu  // "Tg"
        default: nil
        }
    }

    /// Reads every key and averages each group. Nil when neither group has a plausible reading.
    ///
    /// One SMC round trip per key: about 0.1 ms of wall time and 12 µs of CPU each on an M4 (73 keys: ~8 ms, ~0.9 ms
    /// CPU). The caller picks how often to pay that.
    func read(from smc: some SMCReading) -> Temperatures? {
        let cpu = Temperatures.average(cpu.compactMap { Self.readFloat($0, in: smc) })
        let gpu = Temperatures.average(gpu.compactMap { Self.readFloat($0, in: smc) })
        guard cpu != nil || gpu != nil else { return nil }
        return Temperatures(cpu: cpu, gpu: gpu, source: .smc)
    }

    /// The number of keys from `#KEY`, or nil when it can't be read or is beyond any real SMC (an M4 has ~2,300), so a
    /// bad value can't turn discovery into billions of calls.
    static func keyCount(in smc: some SMCReading) -> UInt32? {
        guard let info = smc.info(of: .keyCount), info.size == 4,
            let bytes = smc.read(.keyCount, size: 4), bytes.count == 4
        else { return nil }
        let count = bytes.reduce(0) { $0 << 8 | UInt32($1) }
        return count <= maxKeyCount ? count : nil
    }

    static let maxKeyCount: UInt32 = 65_536

    /// A `flt ` value: four bytes, little-endian. Nil when the read fails or isn't a finite number.
    static func readFloat(_ key: SMCCode, in smc: some SMCReading) -> Double? {
        guard let bytes = smc.read(key, size: 4) else { return nil }
        return decodeFloat(bytes)
    }

    static func decodeFloat(_ bytes: [UInt8]) -> Double? {
        guard bytes.count == 4 else { return nil }
        let bits = bytes.reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        let value = Double(Float(bitPattern: bits))
        return value.isFinite ? value : nil
    }
}

// MARK: - HID event system

/// The HID event system's temperature sensors. The real one wraps `IOHIDEventSystemClient`; tests replay a recording.
protocol HIDThermalReading {
    /// Every matched sensor's product name, by index; nil when a sensor has none.
    var sensorNames: [String?] { get }
    /// The current reading of the sensor at `index`, or nil when it has none.
    func read(at index: Int) -> Double?
}

/// The HID temperature sensors that belong to the CPU or GPU, by index into `HIDThermalReading.sensorNames`.
struct HIDTemperatureSensors: Sendable, Equatable {
    var cpu: [Int]
    var gpu: [Int]

    init(cpu: [Int], gpu: [Int]) {
        self.cpu = cpu
        self.gpu = gpu
    }

    var isEmpty: Bool { cpu.isEmpty && gpu.isEmpty }

    /// Picks the CPU and GPU sensors by product name: "pACC/eACC MTR Temp Sensor…" are CPU cores,
    /// "GPU MTR Temp Sensor…" is GPU. Other sensors (PMU die and device sensors, battery, NAND) are ignored: they
    /// can't be told apart as CPU or GPU, and a mislabeled number is worse than none.
    static func discover(in hid: some HIDThermalReading) -> HIDTemperatureSensors {
        var sensors = HIDTemperatureSensors(cpu: [], gpu: [])
        for (index, name) in hid.sensorNames.enumerated() {
            switch name.flatMap(group(ofSensorNamed:)) {
            case .cpu: sensors.cpu.append(index)
            case .gpu: sensors.gpu.append(index)
            case nil: continue
            }
        }
        return sensors
    }

    static func group(ofSensorNamed name: String) -> TemperatureGroup? {
        if name.hasPrefix("pACC MTR Temp Sensor") || name.hasPrefix("eACC MTR Temp Sensor") { return .cpu }
        if name.hasPrefix("GPU MTR Temp Sensor") { return .gpu }
        return nil
    }

    /// Reads every sensor and averages each group. Nil when neither group has a plausible reading.
    func read(from hid: some HIDThermalReading) -> Temperatures? {
        let cpu = Temperatures.average(cpu.compactMap { hid.read(at: $0) })
        let gpu = Temperatures.average(gpu.compactMap { hid.read(at: $0) })
        guard cpu != nil || gpu != nil else { return nil }
        return Temperatures(cpu: cpu, gpu: gpu, source: .hid)
    }
}

// MARK: - Reader

/// SMC first, with the HID event system as fallback. Holds no hardware itself, so tests drive it with recordings.
///
/// The SMC is opened and its keys discovered on the first sample. The HID sensors are matched the first time the SMC
/// yields nothing readable. A setup step that fails (the open, or the `#KEY` read) is retried on later samples with
/// `Backoff`, so a transient failure at launch doesn't disable temperatures for the app's lifetime. A step that
/// completes is kept, including a scan that finds no temperature keys or no CPU/GPU HID sensors (a CI VM, an unknown
/// Mac): retrying those would only repeat the same answer.
struct TemperatureReader<SMC: SMCReading, HID: HIDThermalReading> {
    private let openSMC: () -> SMC?
    private let openHID: () -> HID?
    private var smc = SMCState.pending(Backoff())
    private var hid = HIDState.pending(Backoff())

    private enum SMCState {
        case pending(Backoff)
        case noKeys
        case ready(SMC, SMCTemperatureKeys)
    }

    private enum HIDState {
        case pending(Backoff)
        case noSensors
        case ready(HID, HIDTemperatureSensors)
    }

    /// `openSMC` and `openHID` return nil when there's no SMC or event system (CI VMs) or it can't be opened right now.
    init(openSMC: @escaping () -> SMC?, openHID: @escaping () -> HID?) {
        self.openSMC = openSMC
        self.openHID = openHID
    }

    /// An already-open SMC, or none.
    init(smc: SMC?, openHID: @escaping () -> HID?) {
        self.init(openSMC: { smc }, openHID: openHID)
    }

    mutating func sample() -> Temperatures? {
        if let reading = sampleSMC() { return reading }
        return sampleHID()
    }

    private mutating func sampleSMC() -> Temperatures? {
        switch smc {
        case .noKeys:
            return nil
        case .ready(let connection, let keys):
            return keys.read(from: connection)
        case .pending(var backoff):
            guard backoff.shouldTry(), let connection = openSMC(),
                let keys = SMCTemperatureKeys.discover(in: connection)
            else {
                backoff.failedIfTried()
                smc = .pending(backoff)
                return nil
            }
            guard !keys.isEmpty else {
                smc = .noKeys
                return nil
            }
            smc = .ready(connection, keys)
            return keys.read(from: connection)
        }
    }

    private mutating func sampleHID() -> Temperatures? {
        switch hid {
        case .noSensors:
            return nil
        case .ready(let reader, let sensors):
            return sensors.read(from: reader)
        case .pending(var backoff):
            guard backoff.shouldTry(), let reader = openHID() else {
                backoff.failedIfTried()
                hid = .pending(backoff)
                return nil
            }
            let sensors = HIDTemperatureSensors.discover(in: reader)
            guard !sensors.isEmpty else {
                hid = .noSensors
                return nil
            }
            hid = .ready(reader, sensors)
            return sensors.read(from: reader)
        }
    }
}

/// When to retry a failed setup step, counted in samples: try now, then wait 1, 2, 4 … and at most `maxWait` samples
/// between attempts. At the 2 s idle interval that's a retry about once a minute at worst.
struct Backoff: Equatable {
    static let maxWait = 32
    private var wait = 0
    private var skipped = 0
    private var tried = false

    /// True when this sample should attempt the step; otherwise counts the sample as skipped.
    mutating func shouldTry() -> Bool {
        guard skipped >= wait else {
            skipped += 1
            tried = false
            return false
        }
        tried = true
        return true
    }

    /// Records a failed attempt (a no-op if this sample was skipped), doubling the wait.
    mutating func failedIfTried() {
        guard tried else { return }
        tried = false
        wait = wait == 0 ? 1 : min(wait * 2, Self.maxWait)
        skipped = 0
    }
}
