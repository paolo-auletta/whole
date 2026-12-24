import Foundation
import Testing

@testable import WholeKit

// Opt in locally with Go, npm and Python installed. The fixture owns every deletion target.
@Test(.enabled(if: ProcessInfo.processInfo.environment["WHOLE_TOOL_RECOVERY"] == "1"))
func realCacheRecovery() async throws {
    let rules = try ShippedCatalog.load().rules.filter { ["go-build-cache", "npm-cache"].contains($0.id) }
    let fixture = try EngineFixture(rules)
    let home = fixture.disk.home
    func exercise(_ phase: String) async throws {
        let status = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
                let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                    .appendingPathComponent("../../../../Spikes/CleanCoverage")
                process.currentDirectoryURL = repo.standardizedFileURL
                process.arguments = [
                    "-B", "-c",
                    """
                    import sys, regeneration
                    for tool in ("go", "npm"):
                        regeneration.probe(tool, sys.argv[1], sys.argv[2])
                    """, home, phase,
                ]
                do {
                    try process.run()
                    process.waitUntilExit()
                    continuation.resume(returning: process.terminationStatus)
                } catch { continuation.resume(returning: Int32(-1)) }
            }
        }
        try #require(status == 0)
    }
    try await exercise("before")
    let preview = try await fixture.plans.plan()
    try #require(preview.complete && preview.items.count == 257)
    let result = try await fixture.engine(.init(safeDeletion: true, reviewTrash: false)).run(
        .init(planID: preview.id, command: .safe), of: fixture.plans, origin: .cli)
    try #require(!result.dryRun && result.items.count == 257)
    try #require(result.items.allSatisfy { $0.outcome == .deleted })
    let receiptID = try #require(result.receiptID)
    let detail = try await CleanReceiptStore(testHome: home).receipt(receiptID)
    #expect(detail.items.count == 257 && detail.items.allSatisfy { $0.outcome == .deleted })
    #expect(try fixture.log().filter { $0.outcome == "deleted" }.count == 257)
    try await exercise("after")
}
