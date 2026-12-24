import Foundation
import Testing

@testable import WholeKit

/// Exercise the catalog as one selection, including its accounting and the files beside each cache.
struct ShippedCleanEngineTests {
    @Test(arguments: [false, true])
    func allSafeTemplatesAgreeWithLogAndReceipt(live: Bool) async throws {
        let rules = try ShippedCatalog.load().rules.filter { $0.tier == .safe }
        let fixture = try EngineFixture(rules)
        var targets = Set<String>()
        var protected = [
            "Library/Caches/go-build/fuzz/example/seed", "Documents/Cache/file",
            "Library/Application Support/Unknown/Cache/data",
        ]
        for rule in rules {
            for template in rule.templates {
                let relative = String(template.dropFirst(2))
                    .replacingOccurrences(of: "{goBuildShard}", with: "af")
                    .replacingOccurrences(of: "{chromiumProfile}", with: "Profile 2")
                    .replacingOccurrences(of: "{firefoxProfile}", with: "abcd1234.default-release")
                    .replacingOccurrences(of: "{derivedDataProject}", with: "App-" + String(repeating: "b", count: 28))
                if relative.contains("{deviceSupportVersion}") {
                    for version in ["17.5 (21F79)", "18.1 (22B83)"] {
                        protected.append(
                            relative.replacingOccurrences(of: "{deviceSupportVersion}", with: version) + "/data")
                    }
                }
                let folder = relative.replacingOccurrences(of: "{deviceSupportVersion}", with: "16.4 (20E247)")
                try #require(!folder.contains("{"))
                targets.insert(folder)
                try fixture.write(folder + "/data")
                protected.append((folder as NSString).deletingLastPathComponent + "/KeepMe/file")
            }
        }
        for file in Set(protected) { try fixture.write(file) }
        let plan = try await fixture.plans.plan()
        let selected = plan.items.filter(\.selected)
        let ids = Set(selected.map(\.id))
        try #require(ids.count == targets.count)
        let previewPaths = selected.compactMap { item -> String? in
            guard case .file(let file) = item.target else { return nil }
            return file.path
        }
        try #require(Set(previewPaths) == Set(targets.map { fixture.path($0) }))
        let gates = DeletionGates(safeDeletion: live, reviewTrash: false)
        let result = try await fixture.engine(gates).run(
            .init(planID: plan.id, command: .apply), of: fixture.plans, origin: .cli)
        #expect(result.dryRun == !live)
        #expect(result.items.count == ids.count && Set(result.items.map(\.id)) == ids)
        for item in result.items { #expect(item.outcome == (live ? .deleted : .wouldDelete)) }
        let log = try fixture.log()
        #expect(log.allSatisfy { $0.planID == plan.id && $0.runID == result.runID })
        let rows = log.filter { $0.kind == "item" }
        #expect(rows.count == ids.count && Set(rows.compactMap(\.itemID)) == ids)
        #expect(
            rows.allSatisfy { live ? $0.outcome == "deleted" : ($0.outcome == "skipped" && $0.reason == "dry run") })
        let receiptID = try #require(result.receiptID)
        let detail = try await CleanReceiptStore(testHome: fixture.disk.home).receipt(receiptID)
        #expect(detail.receipt.runID == result.runID && detail.receipt.endedAt != nil)
        #expect(detail.items.count == ids.count && Set(detail.items.map(\.id)) == ids)
        #expect(detail.items.allSatisfy { $0.outcome == (live ? .deleted : .wouldDelete) })
        for path in targets { #expect(fixture.exists(path + "/data") == !live) }
        for file in protected { #expect(fixture.exists(file)) }
        try fixture.disk.sentinelSurvives()
    }
}

extension ShippedCleanEngineTests {
    // The per-item explanation counts toward the 256 KiB rule budget on every shard.
    @Test func fullGoCacheFitsOnePlan() async throws {
        let rules = try ShippedCatalog.load().rules.filter { $0.id == "go-build-cache" }
        let fixture = try EngineFixture(rules)
        for index in 0..<256 {
            try fixture.write(String(format: "Library/Caches/go-build/%02x/data", index))
        }
        let plan = try await fixture.plans.plan()
        #expect(plan.complete)
        #expect(plan.items.filter(\.selected).count == 256)
    }
}
