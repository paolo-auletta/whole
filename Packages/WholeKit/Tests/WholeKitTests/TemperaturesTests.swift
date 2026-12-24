import Foundation
import Testing

@testable import WholeKit

@Suite struct TemperaturesTests {
    // MARK: Codes and decoding

    @Test func codesRoundTripThroughStrings() throws {
        let key = try #require(SMCCode("Tp01"))
        #expect(key.rawValue == 0x5470_3031)
        #expect(key.description == "Tp01")
        #expect(SMCCode.float.description == "flt ")
        #expect(SMCCode.keyCount.description == "#KEY")
        #expect(SMCCode("Tp0") == nil)
        #expect(SMCCode("Tp001") == nil)
        #expect(SMCCode("Tp0é") == nil)
    }

    @Test func groupsComeFromThePrefix() throws {
        func group(_ key: String) throws -> TemperatureGroup? {
            SMCTemperatureKeys.group(of: try #require(SMCCode(key)))
        }
        #expect(try group("Tp0A") == .cpu)
        #expect(try group("Te05") == .cpu)
        #expect(try group("Tg0C") == .gpu)
        // Case matters: TPD*, TG0B and TeXX-like keys from other blocks aren't CPU or GPU dies.
        #expect(try group("TPD0") == nil)
        #expect(try group("TG0B") == nil)
        #expect(try group("Ta00") == nil)
        #expect(try group("Ts0P") == nil)
    }

    // MARK: Plausibility and aggregation

    @Test func averageDropsImplausibleValues() {
        #expect(Temperatures.average([40, 60]) == 50)
        // 0, a few degrees, negative (PMU tdev1 reads -21.9), above 150 and NaN are dropped.
        #expect(Temperatures.average([0, 5, -21.9, 200, .nan, 40, 60]) == 50)
        #expect(Temperatures.average([0, 5, -21.9]) == nil)
        #expect(Temperatures.average([]) == nil)
    }

    @Test func plausibleBounds() {
        #expect(!Temperatures.isPlausible(10))
        #expect(Temperatures.isPlausible(10.1))
        #expect(Temperatures.isPlausible(150))
        #expect(!Temperatures.isPlausible(150.1))
        #expect(!Temperatures.isPlausible(.infinity))
    }

    // MARK: SMC discovery on a recorded M4

    @Test func discoversTemperatureKeysOnRecordedM4() throws {
        let smc = try RecordedSMC.m4()
        let keys = try #require(SMCTemperatureKeys.discover(in: smc))
        #expect(keys.cpu.count == 55)  // 16 Te* + 39 Tp*
        #expect(keys.gpu.count == 18)
        #expect(keys.cpu.prefix(3).map(\.description) == ["Te04", "Te05", "Te06"])  // In SMC index order.
        #expect(keys.cpu.last?.description == "Tp3X")
        #expect(keys.gpu.first?.description == "Tg0C")
        #expect(keys.cpu.allSatisfy { ["Tp", "Te"].contains(String($0.description.prefix(2))) })
        #expect(keys.gpu.allSatisfy { $0.description.hasPrefix("Tg") })
        // Discovery reads no values at all, only `#KEY`; samples read the temperature keys.
        #expect(smc.readKeys == [.keyCount])
    }

    @Test func averagesRecordedM4() throws {
        let smc = try RecordedSMC.m4()
        let reading = try #require(SMCTemperatureKeys.discover(in: smc)?.read(from: smc))
        #expect(reading.source == .smc)
        #expect(abs(try #require(reading.cpu) - 52.902) < 0.001)
        #expect(abs(try #require(reading.gpu) - 48.364) < 0.001)
    }

    @Test func discoveryKeepsFourByteFloatsWhateverTheyReadNow() throws {
        let smc = try RecordedSMC(entries: [
            .init(key: "Tp01", type: "flt ", size: 4, bytes: "00004842"),  // 50 °C
            .init(key: "Tp02", type: "sp78", size: 2, bytes: "3200"),  // Intel fixed point: not read.
            .init(key: "Tp03", type: "flt ", size: 8, bytes: "0000484200000000"),
            .init(key: "Tp04", type: "flt ", size: 4, bytes: nil),  // Info works, the read fails.
            .init(key: "Tp05", type: nil, size: nil, bytes: nil),  // The key-info call fails.
            .init(key: "Tp06", type: "flt ", size: 4, bytes: "0000c07f"),  // NaN.
            .init(key: "Tg01", type: "flt ", size: 4, bytes: "00000000"),  // 0 °C now, but a real sensor.
        ])
        let keys = try #require(SMCTemperatureKeys.discover(in: smc))
        // Unreadable and NaN keys are kept: they may read later. Wrong types and sizes aren't temperatures.
        #expect(keys.cpu.map(\.description) == ["Tp01", "Tp04", "Tp06"])
        #expect(keys.gpu.map(\.description) == ["Tg01"])
        // The GPU key reads 0, so there is no GPU figure rather than a fake zero.
        #expect(keys.read(from: smc) == Temperatures(cpu: 50, gpu: nil, source: .smc))
    }

    @Test func noKeyCountMeansTheScanDidNotRun() throws {
        let smc = try RecordedSMC(entries: [], hasKeyCount: false)
        #expect(SMCTemperatureKeys.discover(in: smc) == nil)
    }

    @Test func anAbsurdKeyCountIsIgnored() throws {
        let smc = try RecordedSMC(entries: [
            .init(key: "#KEY", type: "ui32", size: 4, bytes: "ffffffff"),
            .init(key: "Tp01", type: "flt ", size: 4, bytes: "00004842"),
        ])
        #expect(SMCTemperatureKeys.discover(in: smc) == nil)
        #expect(smc.indexCalls == 0)
    }

    @Test func readIsNilWhenNothingIsPlausible() throws {
        let smc = try RecordedSMC(entries: [
            .init(key: "Tp01", type: "flt ", size: 4, bytes: "0000a040")  // 5 °C
        ])
        let keys = try #require(SMCTemperatureKeys.discover(in: smc))
        #expect(keys.cpu.count == 1)
        #expect(keys.read(from: smc) == nil)
    }

    // MARK: HID

    @Test func recordedM4HIDHasNoCPUOrGPUSensors() throws {
        // macOS 27 on an M4 lists only PMU die/device, battery, NAND and ambient-light sensors: none can be labeled.
        let hid = try RecordedHID.m4()
        #expect(hid.sensorNames.count == 47)
        #expect(HIDTemperatureSensors.discover(in: hid).isEmpty)
    }

    @Test func hidSensorsAreGroupedByName() {
        let hid = RecordedHID(sensors: [
            ("pACC MTR Temp Sensor0", 60),
            ("eACC MTR Temp Sensor1", 40),
            ("GPU MTR Temp Sensor2", 45),
            ("PMU tdie1", 90),
            ("gas gauge battery", 30),
            (nil, 50),
            ("GPU MTR Temp Sensor5", -21),  // Implausible, dropped.
        ])
        let sensors = HIDTemperatureSensors.discover(in: hid)
        #expect(sensors == HIDTemperatureSensors(cpu: [0, 1], gpu: [2, 6]))
        #expect(sensors.read(from: hid) == Temperatures(cpu: 50, gpu: 45, source: .hid))
    }

    // MARK: Reader: SMC first, HID fallback

    @Test func readerUsesSMCAndNeverOpensHID() throws {
        let opened = Counter()
        var reader = TemperatureReader(smc: try RecordedSMC.m4()) { () -> RecordedHID? in
            opened.count += 1
            return RecordedHID.m1Like
        }
        #expect(reader.sample()?.source == .smc)
        #expect(reader.sample()?.source == .smc)
        #expect(opened.count == 0)
    }

    @Test func readerDiscoversSMCKeysOnce() throws {
        let smc = try RecordedSMC.m4()
        var reader = TemperatureReader<RecordedSMC, RecordedHID>(smc: smc) { nil }
        _ = reader.sample()
        let afterFirst = smc.indexCalls
        _ = reader.sample()
        #expect(afterFirst == 2267)
        #expect(smc.indexCalls == afterFirst)
    }

    @Test func readerFallsBackToHIDWithoutSMC() {
        let opened = Counter()
        var reader = TemperatureReader<RecordedSMC, RecordedHID>(smc: nil) {
            opened.count += 1
            return RecordedHID.m1Like
        }
        #expect(reader.sample() == Temperatures(cpu: 50, gpu: 45, source: .hid))
        #expect(reader.sample()?.source == .hid)
        #expect(opened.count == 1)
    }

    @Test func readerFallsBackToHIDWhenSMCHasNoTemperatureKeys() throws {
        let smc = try RecordedSMC(entries: [.init(key: "TPD0", type: "flt ", size: 4, bytes: "00004842")])
        var reader = TemperatureReader(smc: smc) { RecordedHID.m1Like }
        #expect(reader.sample()?.source == .hid)
    }

    @Test func readerIsNilWithoutAnySensor() throws {
        // A CI VM: no SMC and no HID temperature sensors. A failed open is retried later, not on the very next sample.
        let opened = Counter()
        var reader = TemperatureReader<RecordedSMC, RecordedHID>(smc: nil) {
            opened.count += 1
            return nil
        }
        #expect(reader.sample() == nil)
        #expect(reader.sample() == nil)
        #expect(opened.count == 1)

        // The M4's HID sensors alone can't be labeled CPU or GPU, so they give nil too, not a guess.
        var hidOnly = TemperatureReader<RecordedSMC, RecordedHID>(smc: nil) { try? RecordedHID.m4() }
        #expect(hidOnly.sample() == nil)
    }

    // MARK: Reader: recovery

    @Test func readerRetriesDiscoveryAfterAFailedKeyCount() throws {
        let smc = try RecordedSMC.m4()
        smc.failKeyCountReads = 1
        var reader = TemperatureReader<RecordedSMC, RecordedHID>(smc: smc) { nil }
        #expect(reader.sample() == nil)  // `#KEY` failed: no scan.
        #expect(reader.sample() == nil)  // Waiting one sample.
        #expect(reader.sample()?.source == .smc)  // Retried and found the keys.
    }

    @Test func readerRetriesAFailedSMCOpenWithBackoff() throws {
        let smc = try RecordedSMC.m4()
        let opens = Counter()
        var reader = TemperatureReader<RecordedSMC, RecordedHID>(openSMC: {
            opens.count += 1
            return opens.count >= 3 ? smc : nil
        }) { nil }
        // Attempts on samples 1, 3 (after waiting 1) and 6 (after waiting 2).
        let results = (1...6).map { _ in reader.sample()?.source }
        #expect(results == [nil, nil, nil, nil, nil, .smc])
        #expect(opens.count == 3)
    }

    @Test func readerRetriesAnEnumerationThatFailedPartWay() throws {
        let smc = try RecordedSMC.m4()
        // Fail once, right after the first CPU key, so a partial key list would have something in it to cache.
        smc.failIndexCallAt = try #require(smc.index(of: "Te04")) + 1
        var reader = TemperatureReader<RecordedSMC, RecordedHID>(smc: smc) { nil }
        #expect(reader.sample() == nil)  // `#KEY` read, but a key-by-index call failed: not a completed scan.
        #expect(reader.sample() == nil)  // Waiting one sample.
        #expect(reader.sample()?.source == .smc)
    }

    @Test func readerRetriesAFailedHIDOpen() {
        let opens = Counter()
        var reader = TemperatureReader<RecordedSMC, RecordedHID>(smc: nil) {
            opens.count += 1
            return opens.count >= 2 ? RecordedHID.m1Like : nil
        }
        #expect(reader.sample() == nil)  // The open failed.
        #expect(reader.sample() == nil)  // Waiting one sample.
        #expect(reader.sample()?.source == .hid)
        #expect(opens.count == 2)
    }

    @Test func smcKeysThatReadNothingFallBackToHID() throws {
        // Keys found, but every value implausible: the SMC gives nothing, so HID answers.
        let smc = try RecordedSMC(entries: [.init(key: "Tp01", type: "flt ", size: 4, bytes: "00000000")])
        var reader = TemperatureReader(smc: smc) { RecordedHID.m1Like }
        #expect(reader.sample()?.source == .hid)
    }

    @Test func emptyHIDMatchIsCachedNotRetried() {
        let opened = Counter()
        var reader = TemperatureReader<RecordedSMC, RecordedHID>(smc: nil) {
            opened.count += 1
            return RecordedHID(sensors: [])  // The event system answered, with no sensors (a CI VM).
        }
        for _ in 1...100 { #expect(reader.sample() == nil) }
        #expect(opened.count == 1)
    }

    @Test func backoffDoublesUpToItsCap() {
        var backoff = Backoff()
        var attempts: [Int] = []
        for sample in 1...200 where backoff.shouldTry() {
            attempts.append(sample)
            backoff.failedIfTried()
        }
        #expect(attempts.prefix(6) == [1, 3, 6, 11, 20, 37])
        let gaps = zip(attempts.dropFirst(), attempts).map { $0 - $1 - 1 }
        #expect(gaps.max() == Backoff.maxWait)
    }

    @Test func aKeyThatFailsAtFirstCountsOnceReadable() throws {
        let smc = try RecordedSMC(entries: [
            .init(key: "Tp01", type: "flt ", size: 4, bytes: "00004842"),  // 50 °C
            .init(key: "Tg01", type: "flt ", size: 4, bytes: nil),  // Not readable yet.
        ])
        var reader = TemperatureReader<RecordedSMC, RecordedHID>(smc: smc) { nil }
        #expect(reader.sample() == Temperatures(cpu: 50, gpu: nil, source: .smc))
        try smc.setBytes("00002042", for: "Tg01")  // 40 °C
        #expect(reader.sample() == Temperatures(cpu: 50, gpu: 40, source: .smc))
    }

    // MARK: Hardware

    @Test func systemSensorReadsTheHostOrNothing() {
        let sensor = SystemTemperatureSensor()
        // Nil on CI VMs. On a Mac, every figure present is a plausible temperature, never a fake zero.
        if let reading = sensor.sample() {
            #expect(reading.cpu != nil || reading.gpu != nil)
            #expect([reading.cpu, reading.gpu].compactMap(\.self).allSatisfy(Temperatures.isPlausible))
        }
    }
}

// MARK: - Recordings

private final class Counter: @unchecked Sendable {
    var count = 0
}

/// A recorded SMC: keys by index, their info, and the bytes recorded for some of them.
private final class RecordedSMC: SMCReading {
    struct Entry: Decodable {
        var key: String
        var type: String?
        var size: UInt32?
        var bytes: String?
    }

    private let keys: [SMCCode]
    private let infos: [SMCCode: SMCKeyInfo]
    private var values: [SMCCode: [UInt8]]
    /// How many upcoming `#KEY` reads fail, to simulate a transient SMC error.
    var failKeyCountReads = 0
    /// The index whose next key-by-index call fails, once.
    var failIndexCallAt: UInt32?
    private(set) var readKeys: Set<SMCCode> = []
    private(set) var indexCalls = 0

    /// Without a recorded `#KEY`, one is added first, counting every key like the real SMC does, unless
    /// `hasKeyCount` is false.
    init(entries: [Entry], hasKeyCount: Bool = true) throws {
        var entries = entries
        if hasKeyCount, !entries.contains(where: { $0.key == "#KEY" }) {
            let hex = String(format: "%08x", entries.count + 1)
            entries.insert(Entry(key: "#KEY", type: "ui32", size: 4, bytes: hex), at: 0)
        }
        var keys: [SMCCode] = []
        var infos: [SMCCode: SMCKeyInfo] = [:]
        var values: [SMCCode: [UInt8]] = [:]
        for entry in entries {
            let key = try #require(SMCCode(entry.key))
            keys.append(key)
            if let type = entry.type, let size = entry.size {
                infos[key] = SMCKeyInfo(size: size, type: try #require(SMCCode(type)))
            }
            if let hex = entry.bytes { values[key] = try Self.decodeHex(hex) }
        }
        self.keys = keys
        self.infos = infos
        self.values = values
    }

    static func m4() throws -> RecordedSMC {
        try RecordedSMC(entries: try Recording.m4().smc)
    }

    func key(at index: UInt32) -> SMCCode? {
        indexCalls += 1
        if index == failIndexCallAt {
            failIndexCallAt = nil
            return nil
        }
        return index < keys.count ? keys[Int(index)] : nil
    }

    func info(of key: SMCCode) -> SMCKeyInfo? { infos[key] }

    func index(of key: String) -> UInt32? {
        SMCCode(key).flatMap(keys.firstIndex(of:)).map(UInt32.init)
    }

    func setBytes(_ hex: String, for key: String) throws {
        values[try #require(SMCCode(key))] = try Self.decodeHex(hex)
    }

    func read(_ key: SMCCode, size: UInt32) -> [UInt8]? {
        readKeys.insert(key)
        if key == .keyCount, failKeyCountReads > 0 {
            failKeyCountReads -= 1
            return nil
        }
        guard let bytes = values[key], bytes.count == size else { return nil }
        return bytes
    }

    private static func decodeHex(_ hex: String) throws -> [UInt8] {
        let chars = Array(hex)
        return try stride(from: 0, to: chars.count, by: 2).map {
            try #require(UInt8(String(chars[$0...$0 + 1]), radix: 16))
        }
    }
}

/// Recorded HID temperature sensors, in the event system's order.
private struct RecordedHID: HIDThermalReading {
    let sensorNames: [String?]
    private let readings: [Double?]

    init(sensors: [(name: String?, celsius: Double?)]) {
        sensorNames = sensors.map(\.name)
        readings = sensors.map(\.celsius)
    }

    static func m4() throws -> RecordedHID {
        RecordedHID(sensors: try Recording.m4().hid.map { ($0.name.isEmpty ? nil : $0.name, $0.celsius) })
    }

    /// The names of M1-era HID sensors (not recorded here: no such Mac on hand).
    static let m1Like = RecordedHID(sensors: [
        ("pACC MTR Temp Sensor0", 60), ("eACC MTR Temp Sensor1", 40), ("GPU MTR Temp Sensor2", 45),
    ])

    func read(at index: Int) -> Double? { readings.indices.contains(index) ? readings[index] : nil }
}

/// `Fixtures/temperatures-m4-macos27.json`: every SMC key and HID temperature sensor of an M4 on macOS 27.
private struct Recording: Decodable {
    struct HIDSensor: Decodable {
        var name: String
        var celsius: Double?
    }

    var smc: [RecordedSMC.Entry]
    var hid: [HIDSensor]

    static func m4() throws -> Recording {
        let url = try #require(
            Bundle.module.url(forResource: "temperatures-m4-macos27", withExtension: "json", subdirectory: "Fixtures"))
        return try JSONDecoder().decode(Recording.self, from: Data(contentsOf: url))
    }
}
