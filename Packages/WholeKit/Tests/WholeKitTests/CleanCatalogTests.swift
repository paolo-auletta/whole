import Foundation
import Synchronization
import Testing

@testable import WholeKit

/// The shipped file, `Rules/catalog.json`, read from the checkout.
enum ShippedCatalog {
    static let url = URL(filePath: #filePath).deletingLastPathComponent()
        .appending(path: "../../../../Rules/catalog.json").standardizedFileURL
    private static let catalog = Result { try CleanCatalog(data: Data(contentsOf: url)) }
    static func load() throws -> CleanCatalog { try catalog.get() }
    static func rule(_ id: String) throws -> CleanRule { try #require(load().rules.first { $0.id == id }) }
}

/// A one-rule catalog, valid until a test changes it.
enum CatalogFixture {
    static var safe: [String: Any] {
        [
            "id": "test-rule", "name": "Test", "group": "test", "tier": "safe", "disposal": "delete",
            "regenerates": true,
            "source": "paths", "templates": ["~/Library/Caches/example"],
            "guards": ["processes": [["app": "Example", "bundleID": "com.example.app"]]],
            "explanation": ["why": "Why.", "afterRemoval": "After.", "unknown": "Unknown."],
        ]
    }
    static var report: [String: Any] {
        safe.merging([
            "tier": "review", "disposal": "reportOnly", "regenerates": false, "source": "folderTotal",
            "templates": ["~/Library/Logs"], "guards": [String: Any](),
            "explanation": [
                "why": "Why.", "afterRemoval": "After.", "unknown": "Unknown.", "whyNotActing": "Because.",
                "guidance": "By hand.",
            ],
        ]) { $1 }
    }

    static func data(_ rules: [[String: Any]], version: Int = 1, extra: [String: Any] = [:]) throws -> Data {
        let groups = [["id": "test", "name": "Test", "symbol": "circle"]]
        return try JSONSerialization.data(
            withJSONObject: ["version": version, "groups": groups, "rules": rules].merging(extra) { $1 })
    }
    static func catalog(_ changes: [String: Any], base: [String: Any] = safe) throws -> CleanCatalog {
        try CleanCatalog(data: data([base.merging(changes) { $1 }]))
    }
    static func rule(_ changes: [String: Any], base: [String: Any] = safe) throws -> CleanRule {
        try catalog(changes, base: base).rules[0]
    }
    static func refusal(_ changes: [String: Any], base: [String: Any] = safe) -> CleanCatalogError.Reason? {
        do {
            _ = try catalog(changes, base: base)
            return nil
        } catch { return (error as? CleanCatalogError)?.reason }
    }
}

@Suite struct CleanCatalogTests {
    private typealias F = CatalogFixture
    private static let template = "~/Library/Caches/example"

    // MARK: The shipped catalog

    @Test func shippedTiersAndDisposals() throws {
        let catalog = try ShippedCatalog.load()
        for rule in catalog.rules where rule.tier == .safe {
            #expect(rule.regenerates && rule.disposal == .delete && rule.source == .paths, "\(rule.id)")
            #expect(!rule.guards.processes.isEmpty && !rule.privateNames && rule.explanation.whyNotActing == nil)
        }
        let review = catalog.rules.filter { $0.tier == .review }
        #expect(review.map(\.id) == ["user-logs", "unavailable-simulators", "simulator-runtimes", "docker", "trash"])
        for rule in review {
            #expect(rule.disposal == .reportOnly && !rule.regenerates && rule.explanation.whyNotActing != nil)
        }
        #expect(Set(catalog.rules.map(\.group.id)) == Set(catalog.groups.map(\.id)))
    }

    @Test func noSafeRuleReachesLogsSimulatorsOrProtectedPlaces() throws {
        let forbidden =
            CleanRulePolicy.never + CleanRulePolicy.notSafe
            + ["~/Library/Logs/x", "~/Library/Developer/CoreSimulator/Devices", "~/Downloads", "~/.claude/projects"]
            .compactMap { CleanTemplate($0) }
        for rule in try ShippedCatalog.load().rules where rule.tier == .safe {
            for path in rule.paths {
                #expect(!forbidden.contains(where: path.overlaps), "\(rule.id)")
                #expect(!CleanRulePolicy.isPrivate(path), "\(rule.id)")
            }
        }
    }

    @Test func electronWebCacheFamilyExpandsAllReviewedOwners() throws {
        let catalog = try ShippedCatalog.load()
        let byID = Dictionary(uniqueKeysWithValues: catalog.rules.map { ($0.id, $0) })
        let expectedIDs = [
            "discord-web-cache", "slack-web-cache", "code-web-cache", "cursor-web-cache",
            "obsidian-web-cache", "claude-web-cache", "postman-web-cache", "signal-web-cache", "linear-web-cache",
            "vscodium-web-cache", "github-desktop-web-cache", "element-web-cache",
        ]
        #expect(CleanRulePolicy.webCacheOwners.map(\.id) == expectedIDs)
        for owner in CleanRulePolicy.webCacheOwners {
            let rule = try #require(byID[owner.id], "missing expanded rule \(owner.id)")
            #expect(rule.name == owner.name)
            #expect(rule.group.id == "user-caches")
            #expect(rule.tier == .safe && rule.disposal == .delete && rule.regenerates && rule.source == .paths)
            #expect(!rule.privateNames)
            #expect(rule.templates == owner.templates)
            #expect(rule.paths.count == 9 && rule.paths.allSatisfy(\.placeholders.isEmpty))
            #expect(
                rule.guards.processes
                    == [
                        CleanRule.ProcessGuard(
                            app: owner.app, bundleID: owner.bundleID, executable: owner.executable,
                            family: [owner.helperPrefix], singletonLock: owner.singletonLock)
                    ])
            #expect(rule.explanation.why.contains(owner.app) && !rule.explanation.why.contains("{app}"))
        }
    }

    // MARK: Refusals

    @Test func webCachesRequireExactLeavesAndTheirOwnGuard() throws {
        let base = "~/Library/Application Support/"
        for path in [
            "discord", "discord/Cache/subfolder", "discord/IndexedDB", "Unknown/Cache", "Slack/User",
            "Cursor/User", "obsidian/IndexedDB", "Figma/DesktopProfile/v1/Cache", "Notion/Partitions/notion/Cache",
        ] {
            #expect(F.refusal(["templates": [base + path]]) == .unknownRoot(base + path), "\(path)")
        }
        #expect(F.refusal(["templates": [base + "discord/Cache"]]) == .invalidGuard)
        #expect(F.refusal(["templates": [base + "Cursor/Cache"]]) == .invalidGuard)
        #expect(F.refusal(["templates": [base + "obsidian/Code Cache"]]) == .invalidGuard)
        let validCursor = try F.rule([
            "templates": [base + "Cursor/Cache"],
            "guards": [
                "processes": [
                    [
                        "app": "Cursor", "bundleID": "com.todesktop.230313mzl4w4u92", "executable": "Cursor",
                        "family": ["Cursor Helper"], "singletonLock": base + "Cursor/SingletonLock",
                    ]
                ]
            ],
        ])
        #expect(validCursor.templates == [base + "Cursor/Cache"])
    }

    @Test func browserShaderCachesRequireExactLeavesAndTheirOwnGuard() throws {
        let arc = "~/Library/Application Support/Arc/User Data/"
        let incomplete: [String: Any] = [
            "app": "Arc", "bundleID": "company.thebrowser.Browser", "executable": "Arc",
            "family": ["Arc Helper"], "singletonLock": arc + "SingletonLock",
        ]
        #expect(
            F.refusal(["templates": [arc + "ShaderCache"], "guards": ["processes": [incomplete]]]) == .invalidGuard)
        let base = "~/Library/Application Support/Google/Chrome/"
        for leaf in [
            "Default", "{chromiumProfile}", "Default/GPUCache", "{chromiumProfile}/Cookies", "GPUCache",
            "{chromiumProfile}/ShaderCache", "{chromiumProfile}/Service Worker", "ShaderCache/x", "component_crx_cache",
        ] {
            #expect(F.refusal(["templates": [base + leaf]]) == .unknownRoot(base + leaf), "\(leaf)")
        }
        let chrome: [String: Any] = [
            "app": "Google Chrome", "bundleID": "com.google.Chrome", "executable": "Google Chrome",
            "family": ["Google Chrome Helper"], "singletonLock": base + "SingletonLock",
        ]
        for leaf in ["{chromiumProfile}/GPUCache", "GrShaderCache"] {
            let templates: [String: Any] = ["templates": [base + leaf]]
            func reason(_ process: [String: Any]) -> CleanCatalogError.Reason? {
                F.refusal(templates.merging(["guards": ["processes": [process]]]) { $1 })
            }
            #expect(F.refusal(templates) == .invalidGuard)
            #expect(try F.rule(templates.merging(["guards": ["processes": [chrome]]]) { $1 }).paths.count == 1)
            for key in ["bundleID", "executable", "family", "singletonLock"] {
                #expect(reason(chrome.filter { $0.key != key }) == .invalidGuard, "\(key)")
            }
        }
    }

    @Test func electronWebCacheFamilyRefusals() throws {
        let family: [String: Any] = [
            "id": "electron-web-caches", "group": "test", "tier": "safe", "disposal": "delete", "regenerates": true,
            "explanation": ["why": "Cached by {app}.", "afterRemoval": "After.", "unknown": "Unknown."],
        ]
        func decode(_ families: [[String: Any]], rules: [[String: Any]] = []) throws -> CleanCatalog {
            try CleanCatalog(data: F.data(rules, extra: ["families": families]))
        }
        #expect(try decode([family]).rules.count == CleanRulePolicy.webCacheOwners.count)
        #expect(throws: CleanCatalogError(rule: "custom-web-caches", reason: .unknownFamily("custom-web-caches"))) {
            try decode([family.merging(["id": "custom-web-caches"]) { $1 }])
        }
        #expect(throws: CleanCatalogError(rule: "electron-web-caches", reason: .duplicateID)) {
            try decode([family, family])
        }
        #expect(throws: CleanCatalogError(reason: .unknownKey("owners"))) {
            try decode([family.merging(["owners": ["Novel"]]) { $1 }])
        }
        #expect(throws: CleanCatalogError(rule: "electron-web-caches", reason: .invalidGroup)) {
            try decode([family.merging(["group": "other"]) { $1 }])
        }
        #expect(throws: CleanCatalogError(rule: "electron-web-caches", reason: .tierDisposalMismatch)) {
            try decode([family.merging(["tier": "review"]) { $1 }])
        }
        #expect(throws: CleanCatalogError(rule: "electron-web-caches", reason: .safeMustRegenerate)) {
            try decode([family.merging(["regenerates": false]) { $1 }])
        }
        #expect(throws: CleanCatalogError(rule: "electron-web-caches", reason: .missingExplanation)) {
            try decode([family.merging(["explanation": NSNull()]) { $1 }])
        }
        let duplicateExplicit = F.safe.merging(["id": "discord-web-cache"]) { $1 }
        #expect(throws: CleanCatalogError(rule: "discord-web-cache", reason: .duplicateID)) {
            try decode([family], rules: [duplicateExplicit])
        }
        let overlappingExplicit = F.safe.merging([
            "id": "overlap-cursor",
            "templates": ["~/Library/Application Support/Cursor/Cache"],
            "guards": [
                "processes": [
                    [
                        "app": "Cursor", "bundleID": "com.todesktop.230313mzl4w4u92", "executable": "Cursor",
                        "family": ["Cursor Helper"],
                        "singletonLock": "~/Library/Application Support/Cursor/SingletonLock",
                    ]
                ]
            ],
        ]) { $1 }
        #expect(
            throws: CleanCatalogError(
                rule: "overlap-cursor", reason: .overlappingTemplate("~/Library/Application Support/Cursor/Cache"))
        ) {
            try decode([family], rules: [overlappingExplicit])
        }
    }

    @Test func fixturesAreValid() throws {
        #expect(F.refusal([:]) == nil)
        #expect(F.refusal([:], base: F.report) == nil)
    }

    @Test func tierAndDisposalTable() {
        #expect(F.refusal(["regenerates": false]) == .safeMustRegenerate)
        #expect(F.refusal(["disposal": "trash"]) == .tierDisposalMismatch)
        #expect(F.refusal(["disposal": "reportOnly"]) == .tierDisposalMismatch)
        #expect(F.refusal(["tier": "review"]) == .tierDisposalMismatch)
        #expect(F.refusal(["tier": "review", "regenerates": false]) == .tierDisposalMismatch)
        #expect(F.refusal(["tier": "review", "disposal": "trash", "regenerates": false]) == nil)
        #expect(F.refusal(["tier": "never"]) == .unknownTier)
        for tool in ["tool", "owningTool", "simctl", "Delete", ""] {
            #expect(F.refusal(["disposal": tool]) == .unknownDisposal(tool))
        }
    }

    @Test func sourcesMatchDisposals() {
        #expect(F.refusal(["source": "folderTotal"]) == .sourceMismatch)
        #expect(F.refusal(["source": "unavailableSimulators", "templates": [String]()]) == .sourceMismatch)
        #expect(F.refusal(["templates": [String]()]) == .sourceMismatch)
        #expect(F.refusal(["source": "paths"], base: F.report) == .sourceMismatch)
        #expect(F.refusal(["source": "unavailableSimulators"], base: F.report) == .sourceMismatch)
        #expect(F.refusal(["source": "command"]) == .unknownSource)
    }

    @Test func explanationsAreRequired() {
        let full = ["why": "Why.", "afterRemoval": "After.", "unknown": "Unknown."]
        #expect(F.refusal(["explanation": NSNull()]) == .missingExplanation)
        for key in full.keys {
            #expect(F.refusal(["explanation": full.filter { $0.key != key }]) == .missingExplanation)
            #expect(F.refusal(["explanation": full.merging([key: " \n"]) { $1 }]) == .missingExplanation)
        }
        #expect(F.refusal(["explanation": full], base: F.report) == .missingExplanation)
        #expect(F.refusal(["explanation": full.merging(["whyNotActing": "x"]) { $1 }]) == .missingExplanation)
    }

    @Test func unknownKeysAtEveryLevel() throws {
        #expect(F.refusal(["override": true]) == .unknownKey("override"))
        #expect(F.refusal(["guards": ["force": true]]) == .unknownKey("force"))
        #expect(F.refusal(["guards": ["processes": [["app": "A", "pid": 1]]]]) == .unknownKey("pid"))
        #expect(F.refusal(["explanation": ["generated": true]]) == .unknownKey("generated"))
        #expect(throws: CleanCatalogError(reason: .unknownKey("tiers"))) {
            try CleanCatalog(data: F.data([F.safe], extra: ["tiers": [String]()]))
        }
        #expect(throws: CleanCatalogError(reason: .unknownKey("color"))) {
            try CleanCatalog(
                data: F.data(
                    [F.safe], extra: ["groups": [["id": "test", "name": "T", "symbol": "s", "color": "red"]]]))
        }
    }

    @Test func malformedFilesAndIDs() throws {
        #expect(throws: CleanCatalogError(reason: .malformed)) { try CleanCatalog(data: Data("{".utf8)) }
        #expect(throws: CleanCatalogError(reason: .malformed)) { try CleanCatalog(data: F.data([])) }
        #expect(throws: CleanCatalogError(reason: .unsupportedVersion)) {
            try CleanCatalog(data: F.data([F.safe], version: 2))
        }
        #expect(F.refusal(["regenerates": "true"]) == .malformed)
        #expect(F.refusal(["group": "other"]) == .invalidGroup)
        #expect(F.refusal(["id": "Not Kebab"]) == .invalidID)
        #expect(throws: CleanCatalogError(rule: "test-rule", reason: .duplicateID)) {
            try CleanCatalog(
                data: F.data([F.safe, F.safe.merging(["templates": ["~/Library/Caches/other"]]) { $1 }]))
        }
        #expect(throws: CleanCatalogError(rule: "b", reason: .overlappingTemplate(Self.template + "/inner"))) {
            try CleanCatalog(
                data: F.data([
                    F.safe, F.safe.merging(["id": "b", "templates": [Self.template + "/inner"]]) { $1 },
                ]))
        }
    }

    @Test(arguments: [
        "Library/Caches/x", "/Users/x/Library/Caches/x", "~", "~/", "~/Library/Caches/*", "~/Library/Caches/a?",
        "~/Library/Caches/../Keychains", "~/Library/Caches/./x", "~/Library/Caches//x", "~/Library/Caches/x/",
        "~/Library/Caches/{anything}", "~/Library/Caches/{bundleID}", "~/Library/Caches/pre{chromiumProfile}",
        "~/Library/Caches/$HOME", "~/Library/Caches/~",
    ])
    func onlyLiteralTemplates(_ text: String) {
        #expect(F.refusal(["templates": [text]]) == .invalidTemplate(text))
    }

    @Test func templatesThatReachTheNeverDenylist() {
        for path in DeletionPolicy.never {
            for text in ["~/" + path, "~/" + path + "/inner", "~/" + path.uppercased()] {
                #expect(F.refusal(["templates": [text]]) == .neverPath(text), "\(text)")
            }
        }
        for text in [
            "~/Library", "~/Library/Caches", "~/Library/Caches/x/Preferences", "~/Library/Caches/x/HTTPStorages",
            "~/Library/Caches/x/disk.vmdk", "~/Library/Caches/A.app/Contents", "~/Library/Caches/x\u{7}",
        ] { #expect(F.refusal(["templates": [text]]) == .neverPath(text), "\(text)") }
        // An informational rule is held to the same list.
        #expect(
            F.refusal(["templates": ["~/Library/Mail"]], base: F.report) == .neverPath("~/Library/Mail"))
    }

    @Test(arguments: [
        "~/Library/Logs/App", "~/library/LOGS/App", "~/Library/Developer/Xcode", "~/Library/Developer/Xcode/Archives",
        "~/Library/Developer/Xcode/UserData", "~/Library/Developer/Xcode/DerivedData",
        "~/Library/Developer/Xcode/DerivedData/{derivedDataProject}",
        "~/Library/Developer/Xcode/DerivedData/{derivedDataProject}/Logs",
        "~/Library/Caches/com.apple.Spotlight", "~/Library/Caches/com.apple.FontRegistry", "~/Library/Caches/CloudKit",
        "~/Library/Caches/com.apple.finder", "~/Library/Caches/ms-playwright/chromium-1", "~/Library/Caches/Cypress",
        "~/Library/Caches/puppeteer", "~/Library/Caches/llama.cpp", "~/Library/Caches/huggingface",
        "~/Library/Caches/go-build", "~/Library/Caches/go-build/fuzz", "~/Library/Caches/com.spotify.client",
    ])
    func placesNoSafeRuleCanReach(_ text: String) {
        #expect(F.refusal(["templates": [text]]) == .notSafe(text))
    }

    @Test func otherRootsAreRefused() {
        for text in [
            "~/Library/Developer/CoreSimulator/Devices", "~/Library/Application Support/x", "~/Projects/x",
            "~/.npm", "~/.npm/_npx", "~/.npm/_logs", "~/go/pkg/mod", "~/.cargo/registry/cache", "~/.bun/install/cache",
        ] {
            #expect(F.refusal(["templates": [text]]) == .unknownRoot(text), "\(text)")
        }
    }

    @Test func rulesBelowProtectedRootsMustBeMarked() throws {
        let review: [String: Any] = ["tier": "review", "disposal": "trash", "regenerates": false]
        for text in ["~/Downloads/item", "~/Library/Containers/com.example/Data", "~/Library/Caches/x.backup"] {
            #expect(
                F.refusal(review.merging(["templates": [text]]) { $1 }) == .unmarkedPrivateNames(text), "\(text)")
        }
        let marked = review.merging(["templates": ["~/Downloads/item"], "privateNames": true]) { $1 }
        #expect(try F.rule(marked).privateNames)
        // Names of the user's own items are never Safe.
        #expect(F.refusal(["templates": ["~/Downloads/item"], "privateNames": true]) == .privateNamesNotReviewed)
        #expect(F.refusal(["templates": ["~/Downloads/item"]]) == .unmarkedPrivateNames("~/Downloads/item"))
    }

    @Test func guards() throws {
        func guarded(_ guards: [String: Any], _ more: [String: Any] = [:]) -> CleanCatalogError.Reason? {
            F.refusal(["guards": guards].merging(more) { $1 })
        }
        let app: [String: Any] = ["app": "A", "bundleID": "a"]
        #expect(guarded([:]) == .missingProcessGuard)
        #expect(guarded(["processes": [["app": "A"]]]) == .invalidGuard)
        #expect(guarded(["processes": [["app": "A", "executable": "bin/tool"]]]) == .invalidGuard)
        #expect(guarded(["processes": [["app": "A", "family": [""]]]]) == .invalidGuard)
        for lock in [
            "~/Library/Application Support/SingletonLock", "~/Library/Application Support/App/lock",
            "~/Library/Safari/x/y/SingletonLock", "/tmp/a/b/c/SingletonLock",
            "~/Library/Application Support/MobileSync/SingletonLock",
        ] {
            #expect(
                guarded(["processes": [app.merging(["singletonLock": lock]) { $1 }]]) == .invalidGuard, "\(lock)")
        }
        #expect(guarded(["processes": [app], "minimumAgeDays": 0]) == .invalidGuard)
        #expect(guarded(["processes": [app], "minimumAgeDays": 30]) == nil)
        // Versions are kept exactly where they can be ordered.
        let versions = ["templates": ["~/Library/Developer/Xcode/iOS DeviceSupport/{deviceSupportVersion}"]]
        #expect(guarded(["processes": [app], "keepNewest": 2]) == .invalidGuard)
        #expect(guarded(["processes": [app]], versions) == .invalidGuard)
        #expect(guarded(["processes": [app], "keepNewest": 0], versions) == .invalidGuard)
        #expect(guarded(["processes": [app], "keepNewest": 2], versions) == nil)
        #expect(F.refusal(["guards": ["processes": [app]]], base: F.report) == .invalidGuard)
        // A helper names another guard's app in the same rule, and has no bundle of its own.
        func helper(_ fields: [String: Any]) -> [String: Any] {
            ["app": "A's helper", "executable": "AHelper"].merging(fields) { $1 }
        }
        let helped = ["processes": [app, helper(["helperOf": "a"])]]
        #expect(try F.rule(["guards": helped]).guards.processes.map(\.helperOf) == [nil, "a"])
        for bad in [
            [helper(["helperOf": "a"])], [app, helper(["helperOf": "b"])], [app, helper(["helperOf": ""])],
            [app, helper(["helperOf": "a", "bundleID": "c"])], [app.merging(["helperOf": "a"]) { $1 }],
        ] {
            #expect(guarded(["processes": bad]) == .invalidGuard, "\(bad)")
        }
    }

    @Test func placeholdersAreClosed() {
        typealias P = CleanTemplate.Placeholder
        for placeholder in P.allCases { #expect(placeholder.matches(placeholder.sample)) }
        for name in ["Profile 0", "Profile", "profile 1", "Default2", "System Profile", ""] {
            #expect(!P.chromiumProfile.matches(name))
        }
        for name in ["abcd1234", "abcd1234.mine", "abcd1234.utm", "default"] {
            #expect(!P.firefoxProfile.matches(name))
        }
        for name in ["App", "ModuleCache.noindex", "-" + String(repeating: "a", count: 28), "App-abc"] {
            #expect(!P.derivedDataProject.matches(name))
        }
    }

    @Test func deviceSupportVersions() throws {
        func numbers(_ name: String) -> [Int]? { DeviceSupportVersion(folder: name)?.numbers }
        #expect(numbers("iPhone15,2 18.1 (22B83)") == [18, 1])
        #expect(numbers("15.0 (19A346) arm64e") == [15])
        #expect(numbers("Watch6,1 10.0.1 (21R360)") == [10, 0, 1])
        #expect(numbers("17.4") == [17, 4])
        for name in ["", "latest", "18.1 copy", "16.5.1 (c) (20F770750d)", "iPhone 18.1", "18.1beta"] {
            #expect(numbers(name) == nil, "\(name)")
        }
        #expect(try #require(DeviceSupportVersion(folder: "9.3")) < #require(DeviceSupportVersion(folder: "18.0")))
    }

    // MARK: The service

    @Test func listingExposesEveryRuleAndReadsOnlyTheCatalog() async throws {
        let reads = Mutex(0)
        let data = try Data(contentsOf: ShippedCatalog.url)
        let service = CleanRulesService(timeout: .seconds(60)) {
            reads.withLock { $0 += 1 }
            return data
        }
        let answer = await service.respond(to: "clean.rules", params: .object([:]))
        guard case .data(let value) = answer else {
            Issue.record("no data: \(answer)")
            return
        }
        #expect(reads.withLock { $0 } == 1)
        let reply = try WholeJSON.decode(CleanRulesReply.self, from: value)
        let catalog = try ShippedCatalog.load()
        #expect(reply == CleanRulesReply(catalog) && reply.rules.count == catalog.rules.count)
        guard case .object(let root) = value, case .array(let rules) = root["rules"] else {
            Issue.record("no rules")
            return
        }
        for rule in rules {
            guard case .object(let fields) = rule, case .object(let explanation) = fields["explanation"] else {
                Issue.record("no explanation")
                continue
            }
            for key in ["tier", "disposal", "regenerates", "source", "templates", "group"] {
                #expect(fields[key] != nil)
            }
            for key in ["why", "afterRemoval", "unknown"] { #expect(explanation[key] != nil) }
        }
        // Templates are listed as written: no account home is ever resolved into the reply.
        let text = String(decoding: try WholeJSON.makeEncoder().encode(value), as: UTF8.self)
        #expect(!text.contains("/Users/"))
        #expect(!text.contains(NSHomeDirectory()))
    }

    @Test func serviceFailures() async {
        for data in [nil, Data("{}".utf8)] {
            let reply = await CleanRulesService(timeout: .seconds(60)) { data }.respond(
                to: "clean.rules", params: .object([:]))
            guard case .failure(let error) = reply else {
                Issue.record("loaded an invalid catalog")
                continue
            }
            #expect(error.code == .internal)
        }
        let service = CleanRulesService(timeout: .seconds(60)) { nil }
        #expect(await service.respond(to: "clean.plan", params: .object([:])) == .unsupported("clean.plan"))
        guard case .failure(let error) = await service.respond(to: "clean.rules", params: .null) else { return }
        #expect(error.code == .usage)
    }
}
