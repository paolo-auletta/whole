import Foundation
import Testing

@testable import WholeKit

/// The shipped catalog and matcher on the synthetic paths in `Spikes/CleanCoverage/workload.json`: what each rule
/// reaches, and what none does.
struct CatalogCoverageTests {
    private struct Workload: Decodable {
        struct Item: Decodable {
            let path: String
            /// The Safe rule that removes it, `report:` and the rule that only totals it, or nil.
            let whole: String?
        }
        let workload: [Item]
    }

    @Test func shippedMatcherCoversTheRecordedPaths() async throws {
        let url = ShippedCatalog.url.deletingLastPathComponent()
            .appending(path: "../Spikes/CleanCoverage/workload.json").standardizedFileURL
        let items = try JSONDecoder().decode(Workload.self, from: Data(contentsOf: url)).workload
        let f = try DeletionFixture()
        for item in items { try f.file(f.home + "/" + item.path) }

        // Every app is closed.
        let sources = CleanProcessCheck.Sources(
            apps: { .init([]) }, processes: { .init([]) }, resolve: { .path($0) }, fileIdentity: { _ in .missing },
            readlink: { _ in .absent }, probe: { _ in ESRCH }, hostname: { "synthetic-mac" }, protected: { _ in false })
        let matcher = CleanRuleMatcher(testHome: f.home, sources: sources)
        var covered: [String: String] = [:]
        for rule in try ShippedCatalog.load().rules {
            switch await matcher.matches(of: rule) {
            case .items(let found, let complete):
                #expect(complete, "\(rule.id)")
                for match in found where match.blocks.isEmpty {
                    let folder = String(match.path.dropFirst(f.home.count + 1)) + "/"
                    for item in items where item.path.hasPrefix(folder) { covered[item.path] = rule.id }
                }
            case .information(_, let bytes):
                let template = rule.source == .trashTotal ? "~/.Trash" : rule.templates.first
                guard let template, bytes != nil else { continue }
                let folder = String(template.dropFirst(2)) + "/"
                for item in items where item.path.hasPrefix(folder) { covered[item.path] = "report:" + rule.id }
            }
        }
        for item in items { #expect(covered[item.path] == item.whole, "\(item.path)") }
    }
}
