import Foundation
import Testing
import WholeTestSupport

@testable import WholeKit

@Suite struct StatusFindingsTests {
    private func snapshot(
        pressure: SystemStats.Memory.Pressure? = .normal, reasons: [String] = [],
        available: UInt64? = 100, total: UInt64? = 1000, access: FullDiskAccess = .granted
    ) -> StatusSnapshot {
        StatusSnapshot(
            app: .init(flavor: .debug, version: "1"), cpu: .init(nil),
            permissions: .init(fullDiskAccess: access),
            sampling: .init(state: .running, intervalSeconds: 3, reasons: reasons, samples: 0),
            headline: .init(
                memory: .init(pressure: pressure), temperatures: .init(hottestCelsius: 120),
                disk: .init(availableBytes: available, totalBytes: total)))
    }

    @Test(arguments: [SystemStats.Memory.Pressure.warning, .critical])
    func memory(_ pressure: SystemStats.Memory.Pressure) {
        let findings = StatusFindings.evaluate(snapshot(pressure: pressure))
        #expect(
            findings == [
                .init(
                    id: "memory-pressure", severity: pressure == .critical ? .critical : .warning,
                    detail: pressure == .critical ? "Memory pressure is critical." : "Memory is under pressure.",
                    next: "whole sys consumers --resource memory --json")
            ])
    }

    @Test(arguments: ["thermalSerious", "thermalCritical"])
    func thermal(_ reason: String) {
        let finding = StatusFindings.evaluate(snapshot(reasons: [reason])).first
        #expect(finding?.id == "thermal-pressure")
        #expect(finding?.severity == (reason == "thermalCritical" ? .critical : .warning))
        #expect(finding?.next == "whole sys consumers --resource cpu --json")
    }

    @Test func thermalCriticalWins() {
        let findings = StatusFindings.evaluate(snapshot(reasons: ["thermalSerious", "thermalCritical"]))
        #expect(findings.count == 1)
        #expect(findings.first?.severity == .critical)
    }

    @Test(arguments: [0, 49, 50, 51, 99, 100, 101])
    func diskBoundaries(_ available: UInt64) {
        let findings = StatusFindings.evaluate(snapshot(available: available))
        #expect(findings.count == (available < 100 ? 1 : 0))
        if available < 100 {
            #expect(findings.first?.id == "disk-low")
            #expect(findings.first?.severity == (available < 50 ? .critical : .warning))
            #expect(findings.first?.next == "whole disk --json")
        }
    }

    @Test func diskIntegerEdges() {
        #expect(StatusFindings.evaluate(snapshot(available: 100, total: 1001)).first?.severity == .warning)
        #expect(StatusFindings.evaluate(snapshot(available: 50, total: 1001)).first?.severity == .critical)
        #expect(StatusFindings.evaluate(snapshot(available: UInt64.max, total: UInt64.max)).isEmpty)
    }

    @Test(arguments: [FullDiskAccess.denied, .partial, .granted, .unknown])
    func permissions(_ access: FullDiskAccess) {
        let findings = StatusFindings.evaluate(snapshot(access: access))
        if access == .denied || access == .partial {
            #expect(
                findings == [
                    .init(
                        id: "full-disk-access", severity: .warning,
                        detail: "Whole cannot read all protected folders.", next: "whole doctor --json")
                ])
        } else {
            #expect(findings.isEmpty)
        }
    }

    @Test func emptyNullAndUnknownReadings() throws {
        #expect(StatusFindings.evaluate(snapshot()).isEmpty)
        #expect(StatusFindings.evaluate(snapshot(pressure: nil, available: nil, total: nil, access: .unknown)).isEmpty)
        #expect(StatusFindings.evaluate(snapshot(available: 0, total: nil)).isEmpty)
        #expect(StatusFindings.evaluate(snapshot(available: nil, total: 1000)).isEmpty)
        #expect(StatusFindings.evaluate(snapshot(available: 0, total: 0)).isEmpty)
        let pressure = try WholeJSON.makeDecoder().decode(
            SystemStats.Memory.Pressure.self, from: Data(#""future""#.utf8))
        let access = try WholeJSON.makeDecoder().decode(FullDiskAccess.self, from: Data(#""future""#.utf8))
        #expect(StatusFindings.evaluate(snapshot(pressure: pressure, reasons: ["future"], access: access)).isEmpty)
        var old = snapshot()
        old.memory = nil
        old.sampling = nil
        old.disk = nil
        #expect(StatusFindings.evaluate(old).isEmpty)
    }

    @Test func ordering() {
        let mixed = StatusFindings.evaluate(
            snapshot(pressure: .warning, reasons: ["thermalCritical"], available: 49, access: .denied))
        #expect(mixed.map(\.id) == ["thermal-pressure", "disk-low", "memory-pressure", "full-disk-access"])
        let critical = StatusFindings.evaluate(
            snapshot(pressure: .critical, reasons: ["thermalCritical"], available: 49, access: .partial))
        #expect(critical.map(\.id) == ["memory-pressure", "thermal-pressure", "disk-low", "full-disk-access"])
        let warnings = StatusFindings.evaluate(
            snapshot(pressure: .warning, reasons: ["thermalSerious"], available: 99, access: .partial))
        #expect(warnings.map(\.id) == ["memory-pressure", "thermal-pressure", "disk-low", "full-disk-access"])
    }

    @Test func encodingAndOlderReplies() throws {
        let data = try WholeJSON.value(of: snapshot())
        guard case .object(var object) = data else { Issue.record("expected object"); return }
        #expect(object["findings"] == .array([]))
        object.removeValue(forKey: "findings")
        let old = try WholeJSON.decode(StatusSnapshot.self, from: .object(object))
        #expect(old.findings == nil)
        let finding = StatusFinding(id: "memory-pressure", severity: .warning, detail: "Memory is tight.")
        #expect(
            try WholeJSON.value(of: finding)
                == .object([
                    "id": .string("memory-pressure"), "severity": .string("warning"),
                    "detail": .string("Memory is tight."),
                ]))
        let unknown = try WholeJSON.makeDecoder().decode(
            StatusFinding.self,
            from: Data(#"{"id":"future","severity":"future","detail":"Something changed."}"#.utf8))
        #expect(unknown.id == "future" && unknown.severity == .warning && unknown.next == nil)
    }

    @Test func serviceAttachesFindings() async {
        let snapshot = await fakeStatusService().snapshot()
        #expect(snapshot.findings == StatusFindings.evaluate(snapshot))
        #expect(snapshot.findings?.contains { $0.id == "full-disk-access" } == true)
    }
}
