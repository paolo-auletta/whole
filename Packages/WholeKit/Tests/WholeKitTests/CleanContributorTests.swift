import Foundation
import Testing

@testable import WholeKit

@Suite struct CleanContributorTests {
    private func rule(
        _ id: String, _ name: String, _ bytes: UInt64?, tier: CleanPlanItem.Tier = .safe,
        disposal: CleanPlanItem.Disposal = .delete
    ) -> CleanCoverage {
        .init(
            rule: id, name: name, status: .complete, omittedCount: 0, tier: tier, disposal: disposal,
            eligibleSafeBytes: bytes)
    }

    @Test func rulesOfOneAppAreOneRowLargestFirst() {
        let list = CleanContributor.list([
            rule("vscode-cache", "Visual Studio Code cache", 1_000_000),
            rule("npm-cache", "npm package cache", 5_000_000),
            rule("code-web-cache", "Visual Studio Code web cache", 9_000_000),
            rule("chrome-cache", "Google Chrome cache", nil),
            rule("trash", "Trash", 90_000_000, tier: .review, disposal: .reportOnly),
        ])
        #expect(list.map(\.name) == ["Visual Studio Code", "npm"])
        #expect(list.map(\.bytes) == [10_000_000, 5_000_000])
        #expect(list.map(\.bundleID) == ["com.microsoft.VSCode", nil])
    }

    /// The app names and icons are the ones each shipped rule checks isn't running.
    @Test func appsMatchTheShippedGuards() throws {
        let rules = try ShippedCatalog.load().rules.filter { $0.tier == .safe }
        for (id, app) in CleanContributor.apps {
            let rule = try #require(rules.first { $0.id == id })
            #expect(rule.guards.processes.contains { $0.bundleID == app.bundleID && $0.app == app.name })
        }
        for rule in rules where CleanContributor.apps[rule.id] == nil {
            #expect(rule.guards.processes.allSatisfy { $0.bundleID == nil }, "\(rule.id) belongs to an app")
        }
        // Every app a Safe guard names, under the guard's own name, and nothing else.
        let guarded = rules.flatMap(\.guards.processes).filter { $0.bundleID != nil }
        for process in guarded {
            #expect(CleanContributor.appNames[process.bundleID ?? ""] == process.app, "\(process.bundleID ?? "")")
        }
        #expect(Set(CleanContributor.appNames.keys) == Set(guarded.compactMap(\.bundleID)))
    }

    /// One row, Firefox, guards three editions: each open one goes by its own name, once.
    @Test(arguments: [
        (["org.mozilla.firefoxdeveloperedition"], ["Firefox Developer Edition"]),
        (["org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition"], ["Firefox", "Firefox Developer Edition"]),
    ])
    @MainActor func eachOpenAppGoesByItsGuardsName(open: [String], names: [String]) {
        let firefox = CleanContributor(
            id: "org.mozilla.firefox", name: "Firefox", bundleID: "org.mozilla.firefox", bytes: 1,
            openItemIDs: ["i1"], openApps: Set(open))
        let tool = CleanContributor(id: "tool", name: "Tool", bytes: 1, openApps: ["com.example.tool"])
        #expect(CleanContributor.openNames([firefox]) == names)
        #expect(CleanContributor.openAppNames([firefox, tool]).values.sorted() == (names + ["Tool"]).sorted())
        #expect(CleanReviewController.wouldQuit(names + names).hasPrefix(CleanContributor.names(names) + " "))
        let kept = CleanReviewController.keptCaches(names + names)
        #expect(kept == "Kept the caches for \(CleanContributor.names(names)).")
    }

    @Test func aPlanGivesEachRowItsItemsAndUnknownSizes() {
        let plan = CleanPlan.debugSample(
            [
                .debugSample(1, "npm package cache", "/h/a", bytes: 2_000_000, rule: "npm-cache"),
                .debugSample(2, "npm package cache", "/h/b", bytes: nil, rule: "npm-cache"),
                .debugSample(3, "Firefox cache", "/h/c", bytes: 3_000_000, reason: .appRunning, rule: "firefox-cache"),
            ], gaps: [])
        let list = CleanReview(plan).contributors
        #expect(list.map(\.itemIDs) == [["sample-1", "sample-2"]])
        #expect(list.first?.size == "at least 2.0 MB")
        #expect(CleanContributor.total(list) == "at least 2.0 MB")
    }

    @Test func aLongListKeepsEverythingInItsLastRow() {
        let all = (1...8).map {
            CleanContributor(id: "\($0)", name: "\($0)", bytes: UInt64(10 - $0) * 1_000_000, itemIDs: ["i\($0)"])
        }
        #expect(CleanContributor.fitting(Array(all.prefix(5)), limit: 5).count == 5)
        let short = CleanContributor.fitting(all, limit: 5)
        #expect(short.count == 5 && short.last?.name == "4 more")
        #expect(short.last?.itemIDs == ["i5", "i6", "i7", "i8"])
        #expect(CleanContributor.total(short) == CleanContributor.total(all))
    }

    @Test func onlyTheTinyOnesShareTheLastRowOfAFullList() {
        func row(_ name: String, _ bytes: UInt64, unknown: Bool = false) -> CleanContributor {
            .init(id: name, name: name, bytes: bytes, hasUnknownSizes: unknown, itemIDs: ["i" + name])
        }
        let big = row("Figma", 1_000_000)
        let unknown = row("Music", 0, unknown: true)
        let tiny = [row("Stocks", 999_999), row("Home", 4_000)]
        let list = CleanContributor.foldingSmall([big] + tiny + [unknown])
        #expect(list.map(\.name) == ["Figma", "Music", "2 small ones"])
        #expect(list.last?.parts.map(\.name) == ["Stocks", "Home"])
        #expect(list.last?.itemIDs == ["iStocks", "iHome"])
        #expect(list.last?.isRest == true)
        #expect(CleanContributor.total(list) == CleanContributor.total([big] + tiny + [unknown]))
        // One alone keeps its name, and a list of nothing else stays a list.
        #expect(CleanContributor.foldingSmall([big, tiny[0]]) == [big, tiny[0]])
        #expect(CleanContributor.foldingSmall(tiny) == tiny)
    }

    @Test func anAppListsItsPartsWithoutItsName() throws {
        let plan = CleanPlan.debugSample(
            [
                .debugSample(1, "Visual Studio Code cache", "/h/a", bytes: 2_000_000, rule: "vscode-cache"),
                .debugSample(2, "Visual Studio Code web cache", "/h/b", bytes: 5_000_000, rule: "code-web-cache"),
            ], gaps: [])
        let app = try #require(CleanReview(plan).contributors.first)
        #expect(app.parts.map(\.name) == ["Web cache", "Cache"])
        #expect(app.parts.map(\.size) == ["5.0 MB", "2.0 MB"])
        #expect(app.parts.reduce(0) { $0 + $1.bytes } == app.bytes)
    }
}
