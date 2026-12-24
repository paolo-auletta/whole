internal import CWholeShims
import Dispatch

/// Temperatures from this Mac's SMC, with the HID event system as fallback. See `TemperatureReader`.
///
/// The SMC connection and the HID client live on one serial queue (STACK "Concurrency"), so `sample()` may be called
/// from any thread. It blocks for about 10 ms per call (SMC round trips), and the first call also discovers the
/// keys (~8 ms more), so keep it off the main thread. Nothing is opened until the first `sample()`.
public final class SystemTemperatureSensor: TemperatureSensing, @unchecked Sendable {
    private let queue = DispatchQueue(label: "dev.whole.temperatures")
    // Touched only on `queue`.
    private var reader: TemperatureReader<SMCConnection, HIDThermalSensors>?

    public init() {}

    /// Closes the handles on their queue too, whichever thread drops the last reference.
    deinit { queue.sync { reader = nil } }

    public func sample() -> Temperatures? {
        queue.sync {
            if reader == nil {
                reader = TemperatureReader(openSMC: { SMCConnection() }, openHID: { HIDThermalSensors() })
            }
            return reader?.sample()
        }
    }
}

/// An open AppleSMC user client. Read-only: the shim has no write call. Confined to `SystemTemperatureSensor`'s queue.
final class SMCConnection: SMCReading {
    private let connection: WholeSMCConnection

    /// Nil when there is no SMC (CI VMs) or it can't be opened.
    init?() {
        connection = whole_smc_open()
        if connection == 0 { return nil }
    }

    deinit { whole_smc_close(connection) }

    func key(at index: UInt32) -> SMCCode? {
        var key: UInt32 = 0
        return whole_smc_key_at_index(connection, index, &key) ? SMCCode(rawValue: key) : nil
    }

    func info(of key: SMCCode) -> SMCKeyInfo? {
        var size: UInt32 = 0
        var type: UInt32 = 0
        guard whole_smc_key_info(connection, key.rawValue, &size, &type) else { return nil }
        return SMCKeyInfo(size: size, type: SMCCode(rawValue: type))
    }

    func read(_ key: SMCCode, size: UInt32) -> [UInt8]? {
        guard size <= WHOLE_SMC_MAX_BYTES else { return nil }
        var bytes = [UInt8](repeating: 0, count: Int(WHOLE_SMC_MAX_BYTES))
        guard whole_smc_read(connection, key.rawValue, size, &bytes) else { return nil }
        return Array(bytes.prefix(Int(size)))
    }
}

/// The HID event system's temperature sensors, matched once. Confined to `SystemTemperatureSensor`'s queue.
final class HIDThermalSensors: HIDThermalReading {
    private let thermal: WholeHIDThermalRef
    let sensorNames: [String?]

    /// Nil when the event system can't be reached. With no temperature sensors (CI VMs) it opens with none, which the
    /// reader records as a completed match rather than a failure to retry.
    init?() {
        guard let thermal = whole_hid_thermal_open() else { return nil }
        self.thermal = thermal
        sensorNames = (0..<whole_hid_thermal_count(thermal)).map { index in
            var name = [CChar](repeating: 0, count: 128)
            guard whole_hid_thermal_name(thermal, index, &name, name.count) else { return nil }
            return String(validating: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }
    }

    deinit { whole_hid_thermal_close(thermal) }

    func read(at index: Int) -> Double? {
        guard index >= 0 else { return nil }
        var celsius = 0.0
        return whole_hid_thermal_read(thermal, index, &celsius) ? celsius : nil
    }
}
