import Darwin
import Foundation
import Synchronization
import Testing

@testable import WholeKit

/// The shipped `reportOnly` rules over a fake home and fake tool output (#48).
@Suite struct CleanInformationTests {
    private static let ids = ["user-logs", "unavailable-simulators", "simulator-runtimes", "docker", "trash"]
    private static let runtimes = """
        {"A":{"identifier":"A","sizeBytes":7000,"path":"/Users/someone/private.dmg","state":"Ready"},
         "B":{"identifier":"B","sizeBytes":500}}
        """
    private static let devices = """
        {"devices":{"r":[{"udid":"\(UUID())","isAvailable":false,"dataPathSize":300,"dataPath":"/Users/someone/x"}]}}
        """

    private func planner(
        _ f: DeletionFixture, devices: String? = Self.devices, runtimes: OwningToolReading = .missing,
        docker: @escaping @Sendable (String) -> Bool? = { _ in true }, trash: Bool = true
    ) throws -> CleanPlanner {
        let sources = CleanProcessCheck.Sources(
            apps: { .init([]) }, processes: { .init([]) }, resolve: { .path($0) }, fileIdentity: { _ in .missing },
            readlink: { _ in .absent }, probe: { _ in ESRCH }, hostname: { nil }, protected: { _ in false })
        return CleanPlanner(
            testHome: f.home, catalog: try ShippedCatalog.load(),
            matcher: CleanRuleMatcher(
                testHome: f.home, sources: sources, simulators: { devices.map { Data($0.utf8) } },
                runtimes: { runtimes }, exists: docker),
            canOpen: { $0 != nil || trash })
    }

    private func plans(_ planner: CleanPlanner) -> CleanPlans {
        CleanPlans(planner: planner, summaries: .init(load: { _ in nil }, save: { _ in }))
    }

    private func rows(_ plan: CleanPlan, _ rule: String) -> [CleanPlanItem] { plan.items.filter { $0.rule == rule } }

    @Test(arguments: CleanPreset.allCases)
    func everyRowAppearsOnceAndCanNeverBeUsed(_ preset: CleanPreset) async throws {
        let f = try DeletionFixture()
        try f.file(f.home + "/Library/Logs/App/secret.log", String(repeating: "x", count: 10_000))
        try f.file(f.home + "/.Trash/secret folder/secret.txt", String(repeating: "x", count: 20_000))
        let plans = plans(try planner(f, runtimes: .data(Data(Self.runtimes.utf8))))
        let plan = try await plans.plan(preset)

        #expect(plan.items.map(\.rule) == Self.ids && plan.complete)
        for item in plan.items {
            #expect(item.target == .informational && item.tier == .review && item.disposal == .reportOnly)
            #expect(item.authorization == .none && item.reason == .reportOnly && !item.selected && !item.isExecutable)
            #expect((item.reclaimableBytes == nil) == (item.sizeReason != nil), "\(item.rule)")
            #expect(item.explanation.guidance != nil && item.nested.isEmpty)
        }
        #expect(rows(plan, "unavailable-simulators")[0].reclaimableBytes == 300)
        #expect(rows(plan, "simulator-runtimes")[0].reclaimableBytes == 7500)
        #expect(rows(plan, "simulator-runtimes")[0].count == 2)
        #expect(rows(plan, "docker")[0].sizeReason == .notMeasured)
        #expect(try #require(rows(plan, "trash")[0].reclaimableBytes) >= 20_000)

        // In no total but their own.
        let (eligible, selected, report) = (plan.totals.eligible, plan.totals.selected, plan.totals.reportOnly)
        #expect(eligible.safeBytes == 0 && eligible.reviewBytes == 0 && eligible.unknownSizeItems == 0)
        #expect(eligible.safeItems == 0 && eligible.reviewItems == 0)
        #expect(selected.safeBytes == 0 && selected.reviewBytes == 0 && selected.items == 0 && selected.groups.isEmpty)
        #expect(plan.totals.blocked.items == 0)
        #expect(report.bytes == plan.items.reduce(0) { $0 + ($1.reclaimableBytes ?? 0) })
        #expect(report.items == 5 && report.unknownSizeItems == 1)

        // No name or path from the home folder or a tool's output.
        let text = String(decoding: try WholeJSON.makeEncoder().encode(plan), as: UTF8.self)
        for secret in ["secret", f.home, "someone", "/Users/"] { #expect(!text.contains(secret), "\(secret)") }

        for id in plan.items.map(\.id) {
            for (only, exclude) in [(Set([id]), Set<String>()), (Set<String>(), Set([id]))] {
                do {
                    _ = try await plans.use(plan.id, only: only, exclude: exclude)
                    Issue.record("used a report-only item")
                } catch { #expect((error as? WholeError)?.code == .cleanSelectionInvalid) }
            }
        }
        #expect(try await plans.show(plan.id) == plan)  // No refusal used the plan up.
        #expect(try f.children(f.home + "/.Trash") == ["secret folder"])
        #expect(try f.children(f.home + "/Library/Application Support/Whole").isEmpty)
    }

    @Test(arguments: CleanRunService.methods) func noRunOverTheSocketTakesAReport(_ method: String) async throws {
        let f = try DeletionFixture()
        try f.file(f.home + "/Library/Logs/App/secret.log")
        try f.file(f.home + "/.Trash/secret folder/secret.txt")
        let plans = plans(try planner(f, runtimes: .data(Data(Self.runtimes.utf8))))
        let plan = try await plans.plan(.deep)
        #expect(plan.items.map(\.rule) == Self.ids)
        // Gates open: the refusal isn't the dry run's doing.
        let chokepoint = DeletionChokepoint(testHome: f.home, live: true, logging: true)
        let socket = try CleanRunSocket(plans, CleanEngine(chokepoint: chokepoint))
        for id in plan.items.map(\.id) {
            for field in ["only", "exclude"] {
                let reply = try await socket.send(method, ["planId": .string(plan.id), field: .array([.string(id)])])
                #expect(reply.error?.code == .cleanSelectionInvalid)
            }
        }
        #expect(try await plans.show(plan.id) == plan)
        #expect(try f.children(f.home + "/Library/Application Support/Whole").isEmpty)
        // The whole plan is nothing to clean.
        let result = try await socket.send(method, ["planId": .string(plan.id)]).run()
        #expect(result.items.isEmpty && result.succeeded && result.totals == .init())
        #expect(try f.children(f.home + "/.Trash") == ["secret folder"])
        #expect(f.exists(f.home + "/Library/Logs/App/secret.log"))
    }

    // MARK: Runtimes

    @Test(
        arguments: [
            (#"{"A":{"identifier":"A","sizeBytes":5}}"#, 1, 5, nil),
            ("{}", 0, nil, .notFound),
            (#"{"A":{"identifier":"A","sizeBytes":5},"B":{"identifier":"B"}}"#, 2, nil, .notReported),
            (#"{"A":{"identifier":"A","sizeBytes":-1}}"#, 1, nil, .notReported),
            (#"{"A":{"identifier":"A","sizeBytes":"5"}}"#, 1, nil, .notReported),
            (
                #"{"A":{"identifier":"A","sizeBytes":18446744073709551615},"B":{"identifier":"B","sizeBytes":1}}"#, 2,
                nil,
                .notReported
            ),
            (#"{"A":{"identifier":"B","sizeBytes":5}}"#, nil, nil, .readFailed),
            (#"{"error":{}}"#, nil, nil, .readFailed), ("[]", nil, nil, .readFailed), ("", nil, nil, .readFailed),
            ("not JSON", nil, nil, .readFailed),
        ] as [(String, Int?, UInt64?, CleanPlanItem.SizeReason?)])
    func runtimeLists(_ output: String, _ count: Int?, _ bytes: UInt64?, _ reason: CleanPlanItem.SizeReason?)
        async throws
    {
        let f = try DeletionFixture()
        let plan = try await plans(planner(f, runtimes: .data(Data(output.utf8)))).plan()
        let row = try #require(rows(plan, "simulator-runtimes").first)
        #expect(row.count == count && row.reclaimableBytes == bytes && row.sizeReason == reason)
        #expect(plan.complete == (reason != .readFailed))
    }

    @Test func missingAndFailedToolsHaveAReason() async throws {
        let f = try DeletionFixture()
        var plan = try await plans(planner(f, devices: nil, runtimes: .failed)).plan()
        for rule in ["unavailable-simulators", "simulator-runtimes"] {
            #expect(rows(plan, rule).map(\.sizeReason) == [.readFailed])
            #expect(plan.coverage.first { $0.rule == rule }?.status == .unreadable)
        }
        // A Mac without Xcode isn't a partial plan.
        plan = try await plans(planner(f, devices: #"{"devices":{}}"#, runtimes: .missing)).plan()
        #expect(rows(plan, "simulator-runtimes").map(\.sizeReason) == [.toolMissing] && plan.complete)
        #expect(rows(plan, "unavailable-simulators").isEmpty)
    }

    /// `script` runs for every call, after it's recorded.
    private func tool(_ f: DeletionFixture, _ script: String, trusted: Bool = true) throws -> OwningToolConfiguration {
        let path = f.root + "/fake-tool"
        try f.file(path, "#!/bin/sh\nprintf '%s\\n' \"$*\" >> '\(f.root)/calls'\nprintf 'noise' >&2\n" + script)
        try #require(chmod(path, 0o700) == 0)
        return .init(testPath: path, timeout: .seconds(2), limit: 4096, validate: { _ in trusted })
    }

    private func runner(_ f: DeletionFixture, _ tool: OwningToolConfiguration) -> DeletionChokepoint {
        DeletionChokepoint(testHome: f.home, live: false, logging: true, tool: tool)
    }

    @Test func runtimesUseOneFixedCommandAndNoLog() async throws {
        let f = try DeletionFixture()
        let checker = runner(f, try tool(f, "printf '{}'"))
        #expect(await checker.simulatorRuntimes() == .data(Data("{}".utf8)))
        #expect(try f.text(f.root + "/calls") == "runtime list -j\n")
        #expect(try f.children(f.home + "/Library/Application Support/Whole").isEmpty)
    }

    @Test(arguments: ["exit 7", "exec /bin/sleep 10", "while :; do printf '0123456789'; done"])
    func failedSlowAndEndlessToolsAreUnknown(_ script: String) async throws {
        let f = try DeletionFixture()
        #expect(await runner(f, try tool(f, script)).simulatorRuntimes() == .failed)
    }

    @Test func untrustedAndMissingToolsAreNeverSpawned() async throws {
        let f = try DeletionFixture()
        #expect(await runner(f, try tool(f, "printf '{}'", trusted: false)).simulatorRuntimes() == .failed)
        #expect(!f.fm.fileExists(atPath: f.root + "/calls"))
        #expect(await runner(f, .init(testPath: f.root + "/none")).simulatorRuntimes() == .missing)
        #expect(await DeletionChokepoint(testHome: f.home, live: false).simulatorRuntimes() == .failed)
    }

    // MARK: Docker

    @Test func dockerIsOnlyLookedFor() async throws {
        let f = try DeletionFixture()
        let looked = Mutex<[String]>([])
        func row(_ answer: @escaping @Sendable (String) -> Bool?) async throws -> CleanPlanItem {
            let plan = try await plans(planner(f, docker: answer)).plan(.deep)
            #expect(plan.coverage.first { $0.rule == "docker" }?.status == .complete)
            let found = rows(plan, "docker")
            try #require(found.count == 1)
            #expect(found[0].reclaimableBytes == nil && found[0].count == nil)
            return found[0]
        }
        #expect(
            try await row { path in
                looked.withLock { $0.append(path) }
                return false
            }.sizeReason == .notFound)
        #expect(
            looked.withLock { $0 } == CleanRuleMatcher.dockerPaths
                + CleanRuleMatcher.dockerHomePaths.map { f.home + "/" + $0 })
        #expect(try await row { $0 == "/opt/homebrew/bin/docker" }.sizeReason == .notMeasured)
        // Can't tell isn't absent.
        #expect(try await row { _ in nil }.sizeReason == .notMeasured)
    }

    // MARK: Trash

    @Test func theTrashIsNotReadWithoutAccess() async throws {
        let f = try DeletionFixture()
        // Reading it would give `readFailed`.
        try f.directory(f.home + "/.Trash/closed")
        #expect(chmod(f.home + "/.Trash/closed", 0) == 0)
        defer { chmod(f.home + "/.Trash/closed", 0o700) }
        var plan = try await plans(planner(f, trash: false)).plan()
        #expect(rows(plan, "trash").map(\.sizeReason) == [.needsPermission])
        #expect(plan.coverage.first { $0.rule == "trash" }?.status == .needsPermission && !plan.complete)
        plan = try await plans(planner(f)).plan()
        #expect(rows(plan, "trash").map(\.sizeReason) == [.readFailed])
        #expect(rows(plan, "trash")[0].reclaimableBytes == nil && !plan.complete)
    }

    @Test func aLinkedTrashIsNotFollowedAndAnEmptyOneHasNoRow() async throws {
        let f = try DeletionFixture()
        let trash = f.home + "/.Trash"
        #expect(rows(try await plans(planner(f)).plan(), "trash").isEmpty)
        try f.fm.removeItem(atPath: trash)
        #expect(try await plans(planner(f)).plan().complete)
        try f.fm.createSymbolicLink(atPath: trash, withDestinationPath: f.outside)
        #expect(rows(try await plans(planner(f)).plan(), "trash").map(\.sizeReason) == [.readFailed])
    }

    // MARK: The catalog

    @Test func shippedGuidanceIsReviewed() throws {
        let catalog = try ShippedCatalog.load()
        let simctl = "/Library/Developer/PrivateFrameworks/CoreSimulator.framework/Versions/A/Resources/bin/simctl "
        for rule in catalog.rules {
            #expect((rule.explanation.guidance != nil) == (rule.disposal == .reportOnly), "\(rule.id)")
            let commands = rule.explanation.commands ?? []
            switch rule.id {
            case "unavailable-simulators", "simulator-runtimes":
                #expect(!commands.isEmpty && commands.allSatisfy { $0.hasPrefix(simctl) })
            case "docker":
                #expect(commands.first == "docker system df")
                #expect(!commands.contains { $0.contains("system prune") || $0.contains(" -") })
            default: #expect(rule.explanation.commands == nil, "\(rule.id)")
            }
        }
        let trash = try ShippedCatalog.rule("trash")
        #expect(trash.explanation.guidance?.contains("Finder > Empty Trash") == true && trash.templates.isEmpty)
        #expect(!(try String(contentsOf: ShippedCatalog.url, encoding: .utf8)).contains("xcrun"))
        #expect(CleanRulesReply(catalog).rules.last?.explanation.guidance == trash.explanation.guidance)
    }

    @Test func unreviewedGuidanceIsRefused() throws {
        typealias F = CatalogFixture
        let texts = try #require(F.report["explanation"] as? [String: Any])
        func refusal(_ source: String, _ explanation: [String: Any]) -> CleanCatalogError.Reason? {
            F.refusal(
                ["source": source, "templates": [String](), "explanation": texts.merging(explanation) { $1 }],
                base: F.report)
        }
        for source in ["unavailableSimulators", "simulatorRuntimes", "trashTotal", "docker"] {
            #expect(refusal(source, [:]) == nil)
            #expect(F.refusal(["source": source], base: F.report) == .sourceMismatch)
            #expect(F.refusal(["source": source, "templates": [String]()]) == .sourceMismatch)
        }
        for (source, command) in [
            ("trashTotal", "rm -rf ~/.Trash/*"), ("docker", "docker system prune -a --volumes"),
            ("simulatorRuntimes", "xcrun simctl runtime delete all"), ("docker", "docker system df; true"),
        ] { #expect(refusal(source, ["commands": [command]]) == .commandNotReviewed(command)) }
        #expect(refusal("trashTotal", ["guidance": " "]) == .missingExplanation)
        #expect(
            F.refusal(["explanation": texts.filter { $0.key != "guidance" }], base: F.report) == .missingExplanation)
        // Each report once.
        let trash = F.report.merging(["source": "trashTotal", "templates": [String]()]) { $1 }
        #expect(throws: CleanCatalogError(rule: "again", reason: .duplicateSource)) {
            try CleanCatalog(data: F.data([trash, trash.merging(["id": "again"]) { $1 }]))
        }
    }
}
