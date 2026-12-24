import Darwin
import Foundation
import Synchronization
import Testing

@testable import WholeKit

/// Every path is below the fixture's own temporary fake home.
@Suite struct CleanRuleMatcherTests {
    private static let project = "App-" + String(repeating: "b", count: 28)
    private static let derived = "Library/Developer/Xcode/DerivedData/"

    private func process(_ name: String, _ path: String?, uid: uid_t = getuid()) -> ProcessReading {
        ProcessReading(
            pid: 42, uid: uid, name: name, path: path, start: nil, footprintBytes: nil, cpuNanoseconds: nil)
    }
    private func sources(
        apps: [String] = [], processes: [ProcessReading] = [], complete: Bool = true,
        link: CleanProcessCheck.Link = .absent
    ) -> CleanProcessCheck.Sources {
        .init(
            apps: {
                .init(
                    apps.map { RunningApp(pid: 42, bundleID: $0, bundlePath: nil, name: nil, policy: .regular) },
                    complete: complete)
            },
            processes: { .init(processes, complete: complete) }, resolve: { .path($0) },
            fileIdentity: { _ in .missing }, readlink: { _ in link }, probe: { _ in 0 }, hostname: { "host" },
            protected: { _ in false })
    }
    private func items(
        _ rule: CleanRule, _ f: DeletionFixture, _ sources: CleanProcessCheck.Sources? = nil, now: Date = Date()
    ) async throws -> (items: [String: [CleanBlock]], complete: Bool) {
        let matcher = CleanRuleMatcher(testHome: f.home, sources: sources ?? self.sources(), now: { now })
        guard case .items(let items, let complete) = await matcher.matches(of: rule) else {
            throw CleanCatalogError(reason: .sourceMismatch)
        }
        return (
            Dictionary(uniqueKeysWithValues: items.map { (String($0.path.dropFirst(f.home.count + 1)), $0.blocks) }),
            complete
        )
    }

    /// Literal on purpose: a leaf added to the policy must be added here too.
    private static let electronLeaves = [
        "Cache", "Code Cache", "GPUCache", "DawnWebGPUCache", "DawnGraphiteCache", "ShaderCache", "GrShaderCache",
        "GraphiteDawnCache", "GPUPersistentCache",
    ]

    /// What each Safe rule must pick, and lookalikes beside it that none may.
    private static let picks: [String: [String]] = [
        "vscode-cache": ["Library/Caches/com.microsoft.VSCode"],
        "ccache": "0123456789abcdef".map { "Library/Caches/ccache/" + String($0) },
        "sccache": ["Library/Caches/Mozilla.sccache"],
        "discord-web-cache": electronLeaves.map { "Library/Application Support/discord/" + $0 },
        "slack-web-cache": electronLeaves.map { "Library/Application Support/Slack/" + $0 },
        "code-web-cache": electronLeaves.map { "Library/Application Support/Code/" + $0 },
        "cursor-web-cache": electronLeaves.map { "Library/Application Support/Cursor/" + $0 },
        "obsidian-web-cache": electronLeaves.map { "Library/Application Support/obsidian/" + $0 },
        "claude-web-cache": electronLeaves.map { "Library/Application Support/Claude/" + $0 },
        "postman-web-cache": electronLeaves.map { "Library/Application Support/Postman/" + $0 },
        "signal-web-cache": electronLeaves.map { "Library/Application Support/Signal/" + $0 },
        "linear-web-cache": electronLeaves.map { "Library/Application Support/Linear/" + $0 },
        "vscodium-web-cache": electronLeaves.map { "Library/Application Support/VSCodium/" + $0 },
        "github-desktop-web-cache": electronLeaves.map { "Library/Application Support/GitHub Desktop/" + $0 },
        "element-web-cache": electronLeaves.map { "Library/Application Support/Element/" + $0 },
        "pip-cache": ["http", "http-v2", "wheels"].map { "Library/Caches/pip/" + $0 },
        "yarn-cache": ["Library/Caches/Yarn/v6"],
        "npm-cache": [".npm/_cacache"],
        "go-build-cache": ["Library/Caches/go-build/00"],
        "helium-cache": ["Library/Caches/net.imput.helium/Default/Cache"],
        "chromium-cache": ["Library/Caches/Chromium/Profile 2/Code Cache"],
        "chrome-cache": ["Default/Cache", "Profile 1/Code Cache"].map { "Library/Caches/Google/Chrome/" + $0 }
            + ["Default/GPUCache", "Profile 1/DawnWebGPUCache", "GrShaderCache"].map {
                "Library/Application Support/Google/Chrome/" + $0
            },
        "brave-cache": ["Library/Caches/BraveSoftware/Brave-Browser/Default/Cache"],
        "arc-cache": ["Library/Caches/Arc/User Data/Default/Cache"],
        "edge-cache": ["Default/Cache", "Profile 1/Code Cache"].map { "Library/Caches/Microsoft Edge/" + $0 },
        "firefox-cache": ["Library/Caches/Firefox/Profiles/abcd1234.default-release/cache2"],
        "xcode-derived-data": [
            derived + project + "/Build", derived + project + "/Index.noindex", derived + "ModuleCache.noindex",
        ],
        "xcode-products": ["Library/Developer/Xcode/Products"],
        "xcode-cache": ["Library/Caches/com.apple.dt.Xcode"],
        "xcode-device-support": ["Library/Developer/Xcode/iOS DeviceSupport/iPhone12,1 16.4 (20E247)"],
    ]
    private static let kept = ["17.5 (21F79)", "iPhone15,2 18.1 (22B83)", "iPhone12,1 18.1 (22B83)"]
        .map { "Library/Developer/Xcode/iOS DeviceSupport/" + $0 }
    private static let untouched = [
        "Library/Application Support/discord/IndexedDB", "Library/Application Support/Slack/Local Storage",
        "Library/Application Support/Code/User", "Library/Application Support/Novel/GPUCache",
        "Library/Application Support/discord/Service Worker/CacheStorage", "Library/Application Support/Code/Cookies",
        "Library/Application Support/Cursor/User", "Library/Application Support/Cursor/Local Storage",
        "Library/Application Support/obsidian/IndexedDB", "Library/Application Support/obsidian/Local Storage",
        "Library/Application Support/Claude/Cookies", "Library/Application Support/Postman/IndexedDB",
        "Library/Application Support/Signal/sql", "Library/Application Support/Linear/Local Storage",
        "Library/Application Support/Figma/DesktopProfile/v1/Cache",
        "Library/Application Support/Notion/Partitions/notion/Cache",
        "Library/Containers/com.anthropic.claudefordesktop/Data/Library/Application Support/Claude/Cache",
        "Documents/Cache", "Desktop/x", "Downloads/old", ".claude/projects/log", ".codex/x", "Library/Keychains/x",
        "Library/Logs/App/app.log", "Library/Logs/DiagnosticReports/x",
        "Library/Developer/CoreSimulator/Devices/4C5B3C5E-0000-0000-0000-000000000000/data",
        "Library/Developer/Xcode/Archives/2026-01-01/App.xcarchive", "Library/Developer/Xcode/UserData/x",
        derived + project + "/Logs/Test", derived + project + "/SourcePackages/checkouts", derived + "Other/Build",
        "Library/Caches/com.apple.Spotlight", "Library/Caches/com.apple.FontRegistry", "Library/Caches/CloudKit",
        "Library/Caches/com.apple.finder", "Library/Caches/ms-playwright/chromium-1", "Library/Caches/Cypress/13",
        "Library/Caches/puppeteer/x", "Library/Caches/huggingface/models", "Library/Caches/llama.cpp/model.gguf",
        "Library/Caches/com.spotify.client/Data", "Library/Caches/com.example.unknown/Cache",
        "Library/Caches/com.microsoft.VSCode.ShipIt/update", "Library/Caches/pip/selfcheck",
        "Library/Caches/Google/Chrome/Profile 1/Storage", "Library/Caches/Google/Chrome/My Profile/Cache",
        "Library/Caches/Google/GoogleSoftwareUpdate",
        "Library/Caches/Microsoft Edge/Default/Storage", "Library/Caches/Microsoft Edge/Profile 1/Service Worker",
        "Library/Caches/Microsoft Edge/Guest Profile/Cache", "Library/Caches/Microsoft Edge/System Profile/Cache",
        "Library/Caches/Microsoft Edge/Profile 0/Cache", "Library/Caches/Microsoft Edge/My Profile/Cache",
        "Library/Caches/Microsoft Edge Beta/Default/Cache", "Library/Caches/com.microsoft.edgemac/Cache",
        "Library/Application Support/Microsoft Edge/Default/Cookies",
        "Library/Application Support/Microsoft Edge/Default/Extensions",
        "Library/Caches/Firefox/Profiles/abcd1234.mine/cache2",
        "Library/Application Support/Google/Chrome/Default/Cookies",
        "Library/Application Support/Google/Chrome/Default/Service Worker/ScriptCache",
        "Library/Application Support/Google/Chrome/Default/Storage/ext/abc/def/GPUCache",
        "Library/Application Support/Google/Chrome/Guest Profile/GPUCache",
        "Library/Application Support/Google/Chrome/Default/ShaderCache",
        "Library/Application Support/Google/Chrome/GPUCache",
        "Library/Application Support/Google/Chrome/component_crx_cache",
        "Library/Application Support/Google/Chrome Canary/GrShaderCache",
        "Library/Application Support/Unknown/GrShaderCache",
        "Library/Application Support/Slack/Partitions/x/GPUCache",
        "Library/Application Support/GitHub Desktop/IndexedDB",
        "Library/Application Support/GitHub Desktop/Local Storage",
        "Library/Application Support/VSCodium/User", "Library/Application Support/Element/EventStore",
        ".npm/_npx/deadbeef",
        ".npm/_logs/2026-12-15T00_00_00_000Z-debug-0.log",
        ".npm/_locks",
        "go/pkg/mod/cache/download",
        "Library/Application Support/go/telemetry",
        "Library/Caches/gopls",
        "Library/Caches/Homebrew/downloads",
        "Library/Caches/uv",
    ]

    @Test func catalogPicksOnlyWhatItDescribes() async throws {
        let f = try DeletionFixture()
        for path in Self.picks.values.flatMap({ $0 }) + Self.kept + Self.untouched {
            try f.directory(f.home + "/" + path)
        }
        let before = try f.fm.subpathsOfDirectory(atPath: f.home).sorted()
        let rules = try ShippedCatalog.load().rules.filter { $0.tier == .safe }
        #expect(Set(rules.map(\.id)) == Set(Self.picks.keys))
        for rule in rules {
            let (found, complete) = try await items(rule, f)
            #expect(complete, "\(rule.id)")
            #expect(Set(found.filter { $0.value.isEmpty }.keys) == Set(Self.picks[rule.id]!), "\(rule.id)")
            #expect(
                found.filter { !$0.value.isEmpty }
                    == (rule.id == "xcode-device-support"
                        ? Dictionary(uniqueKeysWithValues: Self.kept.map { ($0, [.keptNewest]) }) : [:]))
        }
        #expect(try f.fm.subpathsOfDirectory(atPath: f.home).sorted() == before)
    }

    @Test func webAndCompilerCachesRequireIdleOwners() async throws {
        let f = try DeletionFixture()
        let ids = CleanRulePolicy.webCacheOwners.map(\.id) + ["sccache"]
        for id in ids {
            let rule = try ShippedCatalog.rule(id)
            let path = try #require(Self.picks[id]?.first)
            try f.directory(f.home + "/" + path)
            let guardRule = try #require(rule.guards.processes.first)
            let helper = try #require(guardRule.family.first)
            let busy = sources(processes: [process(helper, "/bin/" + helper)])
            for state in [busy, sources(complete: false)] {
                let found = try await items(rule, f, state)
                #expect(found.items[path]?.isEmpty == false, "\(id)")
            }
            if let bundle = guardRule.bundleID {
                let running = try await items(rule, f, sources(apps: [bundle]))
                #expect(running.items[path] == [.appRunning(guardRule.app)], "\(id)")
            }
            if let lock = guardRule.singletonLock {
                let asked = Mutex<[String]>([])
                var probe = sources(link: .target("host-42"))
                probe.readlink = { linkPath in
                    asked.withLock { $0.append(linkPath) }
                    return .target("host-42")
                }
                let locked = try await items(rule, f, probe)
                #expect(locked.items[path] == [.appRunning(guardRule.app)], "\(id)")
                let expectedLock = f.home + "/" + String(lock.dropFirst(2))
                #expect(asked.withLock { $0 } == [expectedLock], "\(id)")
            }
        }
    }

    @Test func candidatesPassTheChokepointAsADryRun() async throws {
        let f = try DeletionFixture()
        try f.file(f.home + "/Library/Caches/Yarn/v6/package")
        let matcher = CleanRuleMatcher(testHome: f.home, sources: sources())
        guard case .items(let found, true) = await matcher.matches(of: try ShippedCatalog.rule("yarn-cache")),
            let item = found.first
        else {
            Issue.record("no match")
            return
        }
        let run = await DeletionChokepoint(testHome: f.home, live: false).run([
            DeletionItem(
                path: item.path, device: item.device, inode: item.inode, modifiedSeconds: item.modifiedSeconds,
                modifiedNanoseconds: item.modifiedNanoseconds, kind: item.kind, regenerates: true, estimatedBytes: 0,
                disposal: .permanently, rule: item.rule)
        ])
        #expect(run.items.map(\.outcome) == [.skipped("dry run")])
        #expect(f.exists(f.home + "/Library/Caches/Yarn/v6/package"))
    }

    @Test func emptyHomeAndMissingHome() async throws {
        let f = try DeletionFixture()
        for rule in try ShippedCatalog.load().rules where rule.source == .paths {
            let (found, complete) = try await items(rule, f)
            #expect(found.isEmpty && complete)
            let matcher = CleanRuleMatcher(testHome: nil, sources: sources())
            #expect(await matcher.matches(of: rule) == .items([], complete: false))
        }
    }

    // MARK: Guards

    @Test func runningAndUnknownAppsBlock() async throws {
        let f = try DeletionFixture()
        let rule = try ShippedCatalog.rule("chrome-cache")
        let path = "Library/Caches/Google/Chrome/Default/Cache"
        try f.directory(f.home + "/" + path)
        func blocks(_ sources: CleanProcessCheck.Sources) async throws -> [CleanBlock]? {
            try await items(rule, f, sources).items[path]
        }
        #expect(try await blocks(sources()) == [])
        #expect(try await blocks(sources(apps: ["com.google.Chrome"])) == [.appRunning("Google Chrome")])
        #expect(
            try await blocks(sources(processes: [process("Google Chrome", "/x/Google Chrome")]))
                == [.appRunning("Google Chrome")])
        #expect(try await blocks(sources(link: .target("host-42"))) == [.appRunning("Google Chrome")])
        #expect(try await blocks(sources(link: .target("other-42"))) == [.processUnknown("Google Chrome")])
        #expect(try await blocks(sources(link: .unreadable)) == [.processUnknown("Google Chrome")])
        #expect(try await blocks(sources(complete: false)) == [.processUnknown("Google Chrome")])
    }

    @Test func singletonLockIsReadInTheGivenHome() async throws {
        let f = try DeletionFixture()
        try f.directory(f.home + "/Library/Caches/Google/Chrome/Default/Cache")
        let asked = Mutex<[String]>([])
        var sources = sources()
        sources.readlink = { path in
            asked.withLock { $0.append(path) }
            return .absent
        }
        _ = try await items(ShippedCatalog.rule("chrome-cache"), f, sources)
        #expect(
            asked.withLock { $0 } == [f.home + "/Library/Application Support/Google/Chrome/SingletonLock"])
    }

    @Test func chromiumFamilyProtectsProfilesAndActiveHelpers() async throws {
        for owner in CleanRulePolicy.chromiumOwners {
            let f = try DeletionFixture()
            let rule = try ShippedCatalog.rule(owner.id)
            let base = "Library/Caches/" + owner.supportFolder
            let hit = base + "/Default/Cache"
            for path in [
                hit, base + "/Default/IndexedDB", base + "/Guest Profile/Cache", base + "-headless/Default/Cache",
                "Library/Application Support/" + owner.supportFolder + "/Default/Cache",
            ] {
                try f.directory(f.home + "/" + path)
            }
            #expect(try await items(rule, f).items == [hit: []])
            let helper = owner.helperPrefix + " (GPU)"
            let active = sources(processes: [process(helper, "/Applications/" + helper)])
            #expect(try await items(rule, f, active).items[hit] == [.appRunning(owner.app)])
            #expect(try await items(rule, f, sources(link: .unreadable)).items[hit] == [.processUnknown(owner.app)])
        }
    }

    @Test func browserShaderCachesNeedAnIdleOwnerAndRealFolders() async throws {
        let profile = ["GPUCache", "DawnWebGPUCache", "DawnGraphiteCache"]
        let shared = ["ShaderCache", "GrShaderCache", "GraphiteDawnCache", "GPUPersistentCache"]
        for owner in CleanRulePolicy.chromiumOwners {
            let f = try DeletionFixture()
            let rule = try ShippedCatalog.rule(owner.id)
            let base = "Library/Application Support/" + owner.supportFolder
            let hits =
                (profile.map { "/Default/" + $0 } + profile.map { "/Profile 12/" + $0 } + shared.map { "/" + $0 })
                .map { base + $0 }
            let ignored = [
                "/Default/Cookies", "/Default/IndexedDB", "/Default/Local Storage", "/Default/Service Worker",
                "/Default/Extensions", "/Profile 0/GPUCache", "/System Profile/GPUCache", "/GPUCache",
                "/Default/GrShaderCache", " Beta/GrShaderCache",
            ].map { base + $0 }
            for path in hits + ignored { try f.directory(f.home + "/" + path) }
            let idle = try await items(rule, f)
            #expect(
                idle.complete && idle.items == Dictionary(uniqueKeysWithValues: hits.map { ($0, []) }), "\(owner.id)")

            let helper = owner.helperPrefix + " (GPU)"
            for (state, block) in [
                (sources(apps: [owner.bundleID]), CleanBlock.appRunning(owner.app)),
                (sources(processes: [process(helper, "/Applications/" + helper)]), .appRunning(owner.app)),
                (sources(link: .target("host-42")), .appRunning(owner.app)),
                (sources(link: .unreadable), .processUnknown(owner.app)),
                (sources(complete: false), .processUnknown(owner.app)),
            ] {
                let found = try await items(rule, f, state).items
                #expect(found == Dictionary(uniqueKeysWithValues: hits.map { ($0, [block]) }), "\(owner.id)")
            }
        }

        let f = try DeletionFixture()
        let root = f.home + "/Library/Application Support/Google/Chrome"
        try f.directory(root + "/Default")
        try f.fm.createSymbolicLink(atPath: root + "/ShaderCache", withDestinationPath: f.outside)
        try f.fm.createSymbolicLink(atPath: root + "/Default/GPUCache", withDestinationPath: f.outside)
        try f.file(root + "/GrShaderCache")
        #expect(try await items(ShippedCatalog.rule("chrome-cache"), f) == ([:], false))
        try f.sentinelSurvives()
    }

    @Test func edgeCacheMatchesOnlyDefaultAndNumberedProfilesAndRespectsGuardsAndSymlinks() async throws {
        let f = try DeletionFixture()
        let rule = try ShippedCatalog.rule("edge-cache")
        let expected = [
            "Library/Caches/Microsoft Edge/Default/Cache",
            "Library/Caches/Microsoft Edge/Default/Code Cache",
            "Library/Caches/Microsoft Edge/Profile 1/Cache",
            "Library/Caches/Microsoft Edge/Profile 12/Code Cache",
        ]
        let ignored = [
            "Library/Caches/Microsoft Edge/Default/Service Worker",
            "Library/Caches/Microsoft Edge/Default/IndexedDB",
            "Library/Caches/Microsoft Edge/Profile 1/Storage",
            "Library/Caches/Microsoft Edge/Profile 0/Cache",
            "Library/Caches/Microsoft Edge/Guest Profile/Cache",
            "Library/Caches/Microsoft Edge/System Profile/Cache",
            "Library/Caches/Microsoft Edge/Work Profile/Cache",
            "Library/Caches/Microsoft Edge Beta/Default/Cache",
            "Library/Caches/com.microsoft.edgemac/Cache",
            "Library/Application Support/Microsoft Edge/Default/Cookies",
            "Library/Application Support/Microsoft Edge/Default/Sessions",
            "Library/Application Support/Microsoft Edge/Default/Extensions",
        ]
        for path in expected + ignored { try f.directory(f.home + "/" + path) }

        let (found, complete) = try await items(rule, f)
        #expect(complete)
        #expect(found == Dictionary(uniqueKeysWithValues: expected.map { ($0, []) }))

        // SingletonLock is read inside the fake home, never the real home.
        let asked = Mutex<[String]>([])
        var probeSources = sources()
        probeSources.readlink = { path in
            asked.withLock { $0.append(path) }
            return .absent
        }
        _ = try await items(rule, f, probeSources)
        #expect(asked.withLock { $0 } == [f.home + "/Library/Application Support/Microsoft Edge/SingletonLock"])

        // Running and unknown process states fail closed.
        func firstBlocks(_ sources: CleanProcessCheck.Sources) async throws -> [CleanBlock]? {
            try await items(rule, f, sources).items[expected[0]]
        }
        #expect(try await firstBlocks(sources(apps: ["com.microsoft.edgemac"])) == [.appRunning("Microsoft Edge")])
        #expect(
            try await firstBlocks(
                sources(processes: [
                    process("Microsoft Edge", "/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge")
                ]))
                == [.appRunning("Microsoft Edge")])
        #expect(try await firstBlocks(sources(link: .target("host-42"))) == [.appRunning("Microsoft Edge")])
        #expect(try await firstBlocks(sources(link: .target("other-42"))) == [.processUnknown("Microsoft Edge")])
        #expect(try await firstBlocks(sources(link: .unreadable)) == [.processUnknown("Microsoft Edge")])
        #expect(try await firstBlocks(sources(complete: false)) == [.processUnknown("Microsoft Edge")])

        // Symlinked parent, profile, or leaf and regular files are never matched.
        let linkFixture = try DeletionFixture()
        let root = linkFixture.home + "/Library/Caches/Microsoft Edge"
        try linkFixture.directory(linkFixture.outside + "/Default/Cache")
        try linkFixture.fm.createSymbolicLink(atPath: root, withDestinationPath: linkFixture.outside)
        #expect(try await items(rule, linkFixture) == ([:], false))

        try linkFixture.fm.removeItem(atPath: root)
        try linkFixture.directory(root)
        try linkFixture.fm.createSymbolicLink(
            atPath: root + "/Default", withDestinationPath: linkFixture.outside + "/Default")
        #expect(try await items(rule, linkFixture) == ([:], false))

        try linkFixture.fm.removeItem(atPath: root + "/Default")
        try linkFixture.directory(root + "/Default")
        try linkFixture.fm.createSymbolicLink(
            atPath: root + "/Default/Cache", withDestinationPath: linkFixture.outside + "/Default/Cache")
        try linkFixture.file(root + "/Default/Code Cache")
        #expect(try await items(rule, linkFixture) == ([:], false))
        try linkFixture.sentinelSurvives()
    }

    @Test func interpretersBlockTheirPackageCaches() async throws {
        let f = try DeletionFixture()
        try f.directory(f.home + "/Library/Caches/pip/http-v2")
        let rule = try ShippedCatalog.rule("pip-cache")
        for name in ["python3.14", "Python", "pip3"] {
            let found = try await items(rule, f, sources(processes: [process(name, "/x/" + name)])).items
            #expect(Array(found.values) == [[.appRunning("Python")]])
        }
    }

    @Test func goBuildCacheRespectsGuardsHelpersLinksAndPermissions() async throws {
        let f = try DeletionFixture()
        let rule = try ShippedCatalog.rule("go-build-cache")
        let path = "Library/Caches/go-build/00"
        for sibling in ["fuzz", "0", "AA", "abc", "gg"] {
            try f.file(f.home + "/Library/Caches/go-build/" + sibling + "/keep")
        }
        try f.file(f.home + "/" + path + "/0001-a")
        for ignored in [
            "go/pkg/mod/example.com/pkg@v1.0.0", "Library/Application Support/go/telemetry", "Library/Caches/gopls",
        ] {
            try f.directory(f.home + "/" + ignored)
        }

        // Positive match and unrelated process names do not false-block.
        #expect(try await items(rule, f) == ([path: []], true))
        let unrelated = sources(processes: [
            process("Google Chrome", "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"),
            process("gotop", "/opt/homebrew/bin/gotop"),
        ])
        #expect(try await items(rule, f, unrelated) == ([path: []], true))

        // Go binary, versioned go1.* binary, language server, toolchain helpers, and linters/debuggers block.
        let guarded: [(name: String, app: String)] = [
            ("go", "Go"),
            ("go1.23.4", "Go"),
            ("gopls", "Go language server"),
            ("compile", "Go toolchain"),
            ("link", "Go toolchain"),
            ("cgo", "Go toolchain"),
            ("asm", "Go toolchain"),
            ("vet", "Go toolchain"),
            ("cover", "Go toolchain"),
            ("dlv", "Delve"),
            ("golangci-lint", "golangci-lint"),
        ]
        for entry in guarded {
            let found = try await items(rule, f, sources(processes: [process(entry.name, "/x/" + entry.name)])).items
            #expect(found == [path: [.appRunning(entry.app)]], "\(entry.name)")
        }

        // Incomplete process enumeration fails closed.
        let unknown = try await items(rule, f, sources(complete: false)).items[path] ?? []
        #expect(!unknown.isEmpty && unknown.allSatisfy { if case .processUnknown = $0 { true } else { false } })

        // Candidate passes DeletionChokepoint policy as a dry run without modifying disk.
        let matcher = CleanRuleMatcher(testHome: f.home, sources: sources())
        guard case .items(let matched, true) = await matcher.matches(of: rule), let candidate = matched.first else {
            Issue.record("no go-build-cache match")
            return
        }
        let dryRun = await DeletionChokepoint(testHome: f.home, live: false).run([
            DeletionItem(
                path: candidate.path, device: candidate.device, inode: candidate.inode,
                modifiedSeconds: candidate.modifiedSeconds, modifiedNanoseconds: candidate.modifiedNanoseconds,
                kind: candidate.kind, regenerates: true, estimatedBytes: 0, disposal: .permanently,
                rule: candidate.rule)
        ])
        #expect(dryRun.items.map(\.outcome) == [.skipped("dry run")])
        #expect(f.exists(f.home + "/" + path + "/0001-a"))

        // Symlinked parent, symlinked leaf, regular file, and unreadable parent are never matched.
        let hostile = try DeletionFixture()
        let caches = hostile.home + "/Library/Caches"
        try hostile.directory(hostile.outside + "/go-build")
        try hostile.fm.moveItem(atPath: caches, toPath: hostile.home + "/Library/OriginalCaches")
        try hostile.fm.createSymbolicLink(atPath: caches, withDestinationPath: hostile.outside)
        #expect(try await items(rule, hostile) == ([:], false))

        try hostile.fm.removeItem(atPath: caches)
        try hostile.directory(caches)
        try hostile.fm.createSymbolicLink(
            atPath: caches + "/go-build", withDestinationPath: hostile.outside + "/go-build")
        #expect(try await items(rule, hostile) == ([:], false))

        try hostile.fm.removeItem(atPath: caches + "/go-build")
        try hostile.file(caches + "/go-build")
        #expect(try await items(rule, hostile) == ([:], false))

        try hostile.fm.removeItem(atPath: caches + "/go-build")
        try hostile.directory(caches + "/go-build")
        #expect(chmod(caches, 0) == 0)
        defer { chmod(caches, 0o700) }
        #expect(try await items(rule, hostile) == ([:], false))
        try hostile.sentinelSurvives()
    }

    @Test func npmCacheTargetsOnlyCacacheAndRespectsGuardsLinksAndPermissions() async throws {
        let f = try DeletionFixture()
        let rule = try ShippedCatalog.rule("npm-cache")
        let path = ".npm/_cacache"
        try f.file(f.home + "/" + path + "/index-v5/entry")
        for ignored in [".npm/_npx/deadbeef", ".npm/_logs", ".npm/_locks"] {
            try f.directory(f.home + "/" + ignored)
        }
        try f.file(f.home + "/.npm/_update-notifier-last-checked")

        #expect(try await items(rule, f) == ([path: []], true))

        // Node.js and npm-family helpers block cleaning.
        for name in ["node", "npm", "npx", "corepack"] {
            let found = try await items(rule, f, sources(processes: [process(name, "/x/" + name)])).items
            #expect(found == [path: [.appRunning("Node.js")]], "\(name)")
        }
        #expect(try await items(rule, f, sources(complete: false)).items == [path: [.processUnknown("Node.js")]])

        // Candidate passes DeletionChokepoint policy as a dry run without modifying disk.
        let matcher = CleanRuleMatcher(testHome: f.home, sources: sources())
        guard case .items(let matched, true) = await matcher.matches(of: rule), let candidate = matched.first else {
            Issue.record("no npm-cache match")
            return
        }
        let dryRun = await DeletionChokepoint(testHome: f.home, live: false).run([
            DeletionItem(
                path: candidate.path, device: candidate.device, inode: candidate.inode,
                modifiedSeconds: candidate.modifiedSeconds, modifiedNanoseconds: candidate.modifiedNanoseconds,
                kind: candidate.kind, regenerates: true, estimatedBytes: 0, disposal: .permanently,
                rule: candidate.rule)
        ])
        #expect(dryRun.items.map(\.outcome) == [.skipped("dry run")])
        #expect(f.exists(f.home + "/" + path + "/index-v5/entry"))

        // Symlinked .npm parent, symlinked _cacache leaf, regular file, and unreadable parent are never matched.
        let hostile = try DeletionFixture()
        let npmDir = hostile.home + "/.npm"
        try hostile.directory(hostile.outside + "/_cacache")
        try hostile.fm.createSymbolicLink(atPath: npmDir, withDestinationPath: hostile.outside)
        #expect(try await items(rule, hostile) == ([:], false))

        try hostile.fm.removeItem(atPath: npmDir)
        try hostile.directory(npmDir)
        try hostile.fm.createSymbolicLink(
            atPath: npmDir + "/_cacache", withDestinationPath: hostile.outside + "/_cacache")
        #expect(try await items(rule, hostile) == ([:], false))

        try hostile.fm.removeItem(atPath: npmDir + "/_cacache")
        try hostile.file(npmDir + "/_cacache")
        #expect(try await items(rule, hostile) == ([:], false))

        try hostile.fm.removeItem(atPath: npmDir + "/_cacache")
        try hostile.directory(npmDir + "/_cacache")
        #expect(chmod(npmDir, 0) == 0)
        defer { chmod(npmDir, 0o700) }
        #expect(try await items(rule, hostile) == ([:], false))
        try hostile.sentinelSurvives()
    }

    @Test func aProcessRunningInsideABuildBlocksOnlyThatItem() async throws {
        let f = try DeletionFixture()
        let build = Self.derived + Self.project + "/Build"
        let modules = Self.derived + "ModuleCache.noindex"
        try f.directory(f.home + "/" + build)
        try f.directory(f.home + "/" + modules)
        let rule = try ShippedCatalog.rule("xcode-derived-data")
        let inside = f.home + "/" + build + "/Products/Debug/App.app/Contents/MacOS/App"
        for path in [inside, inside.uppercased(), "/System/Volumes/Data" + inside] {
            let found = try await items(rule, f, sources(processes: [process("App", path)])).items
            #expect(found == [build: [.runningInside], modules: []])
        }
        let beside = f.home + "/" + build + "2/App"
        #expect(try await items(rule, f, sources(processes: [process("App", beside)])).items[build] == [])
        let pathless = try await items(rule, f, sources(processes: [process("App", nil)])).items
        #expect(pathless.values.allSatisfy { $0 == [.processUnknown(rule.name)] })
        let others = try await items(rule, f, sources(processes: [process("App", nil, uid: getuid() + 1)])).items
        #expect(others.values.allSatisfy { $0.isEmpty })
    }

    @Test func minimumAgeUsesTheNewestChangeInside() async throws {
        let f = try DeletionFixture()
        let path = "Library/Caches/example"
        try f.file(f.home + "/" + path + "/sub/file")
        let rule = try CatalogFixture.rule([
            "guards": ["processes": [["app": "A", "bundleID": "a"]], "minimumAgeDays": 30]
        ])
        func age(_ path: String, days: Double) throws {
            try f.fm.setAttributes(
                [.modificationDate: Date(timeIntervalSinceNow: -days * 86_400)], ofItemAtPath: f.home + "/" + path)
        }
        for item in ["/sub/file", "/sub", ""] { try age(path + item, days: 60) }
        #expect(try await items(rule, f).items == [path: []])
        try age(path + "/sub/file", days: 2)
        #expect(try await items(rule, f).items == [path: [.tooRecent]])
        #expect(chmod(f.home + "/" + path + "/sub", 0) == 0)
        defer { chmod(f.home + "/" + path + "/sub", 0o700) }
        #expect(try await items(rule, f).items == [path: [.ageUnknown]])
    }

    // MARK: Device support

    @Test func keepsTheNewestTwoVersionsOfEachSystem() async throws {
        let f = try DeletionFixture()
        let root = "Library/Developer/Xcode/"
        let names: [String: [CleanBlock]] = [
            "iOS DeviceSupport/iPhone15,2 18.10 (22K1)": [.keptNewest],
            "iOS DeviceSupport/iPhone12,1 18.10 (22K1)": [.keptNewest],
            "iOS DeviceSupport/iPhone15,2 18.9 (22J1)": [.keptNewest],
            "iOS DeviceSupport/iPhone15,2 18.2 (22C1)": [],
            "iOS DeviceSupport/9.3 (13E1)": [],
            "iOS DeviceSupport/19.0 copy": [.versionUnknown],
            "watchOS DeviceSupport/Watch6,1 10.0 (21R1)": [.keptNewest],
        ]
        for name in names.keys { try f.directory(f.home + "/" + root + name) }
        try f.file(f.home + "/" + root + "iOS DeviceSupport/.DS_Store")
        let (found, complete) = try await items(ShippedCatalog.rule("xcode-device-support"), f)
        #expect(complete)
        #expect(found == Dictionary(uniqueKeysWithValues: names.map { (root + $0.key, $0.value) }))
    }

    @Test func linkedVersionsNeverCountAsKept() async throws {
        let f = try DeletionFixture()
        let root = f.home + "/Library/Developer/Xcode/iOS DeviceSupport"
        for name in ["17.0 (21A1)", "16.0 (20A1)"] { try f.directory(root + "/" + name) }
        try f.fm.createSymbolicLink(atPath: root + "/18.0 (22A1)", withDestinationPath: f.outside)
        let (found, complete) = try await items(ShippedCatalog.rule("xcode-device-support"), f)
        #expect(!complete && found.count == 2 && found.values.allSatisfy { $0 == [.keptNewest] })
    }

    // MARK: Hostile folders

    @Test func symlinksAndFilesAreNeverMatched() async throws {
        let f = try DeletionFixture()
        let rule = try ShippedCatalog.rule("yarn-cache")
        let parent = f.home + "/Library/Caches/Yarn"
        try f.directory(f.outside + "/v6")
        try f.fm.createSymbolicLink(atPath: parent, withDestinationPath: f.outside)
        #expect(try await items(rule, f) == ([:], false))
        try f.fm.removeItem(atPath: parent)
        try f.directory(parent)
        try f.fm.createSymbolicLink(atPath: parent + "/v6", withDestinationPath: f.outside)
        #expect(try await items(rule, f) == ([:], false))
        try f.fm.removeItem(atPath: parent + "/v6")
        try f.file(parent + "/v6")
        #expect(try await items(rule, f) == ([:], false))
        try f.sentinelSurvives()
    }

    @Test func anUnreadableFolderIsIncomplete() async throws {
        let f = try DeletionFixture()
        let profiles = f.home + "/Library/Caches/Google/Chrome"
        try f.directory(profiles + "/Default/Cache")
        #expect(chmod(profiles, 0) == 0)
        defer { chmod(profiles, 0o700) }
        #expect(try await items(ShippedCatalog.rule("chrome-cache"), f) == ([:], false))
    }

    // MARK: Information

    @Test func logsAreOneTotalOrUnknown() async throws {
        let f = try DeletionFixture()
        let matcher = CleanRuleMatcher(testHome: f.home, sources: sources())
        let rule = try ShippedCatalog.rule("user-logs")
        #expect(await matcher.matches(of: rule) == .information(count: nil, bytes: 0))
        let logs = f.home + "/Library/Logs"
        try f.file(logs + "/App/a.log", String(repeating: "x", count: 10_000))
        let first = await matcher.matches(of: rule)
        guard case .information(nil, let bytes?) = first else {
            Issue.record("no total")
            return
        }
        #expect(bytes >= 10_000)
        // A hard link adds nothing; a link out of the folder isn't followed.
        try f.fm.linkItem(atPath: logs + "/App/a.log", toPath: logs + "/App/b.log")
        #expect(await matcher.matches(of: rule) == first)
        #expect(chmod(logs + "/App", 0) == 0)
        #expect(await matcher.matches(of: rule) == .information(count: nil, bytes: nil))
        chmod(logs + "/App", 0o700)
        try f.fm.removeItem(atPath: logs)
        try f.fm.createSymbolicLink(atPath: logs, withDestinationPath: f.outside)
        #expect(await matcher.matches(of: rule) == .information(count: nil, bytes: nil))
    }

    @Test func unavailableSimulatorsCountAndSize() async throws {
        let f = try DeletionFixture()
        let rule = try ShippedCatalog.rule("unavailable-simulators")
        func match(_ devices: [String]?) async -> CleanRuleMatch {
            let output = devices.map { Data("{\"devices\":{\"runtime\":[\($0.joined(separator: ","))]}}".utf8) }
            return await CleanRuleMatcher(testHome: f.home, sources: sources(), simulators: { output })
                .matches(of: rule)
        }
        func device(_ available: String, _ size: String, id: UUID = UUID()) -> String {
            "{\"udid\":\"\(id)\",\"name\":\"n\"\(available)\(size)}"
        }
        let gone = ",\"isAvailable\":false"
        let here = ",\"isAvailable\":true"
        let size = ",\"dataPathSize\":100"
        #expect(await match([]) == .information(count: 0, bytes: 0))
        #expect(
            await match([device(gone, size), device(gone, size), device(here, "")])
                == .information(count: 2, bytes: 200))
        for unknown in ["", ",\"dataPathSize\":null", ",\"dataPathSize\":-1", ",\"dataPathSize\":\"1\""] {
            #expect(
                await match([device(gone, size), device(gone, unknown)]) == .information(count: 2, bytes: nil))
        }
        let nothing = CleanRuleMatch.information(count: nil, bytes: nil)
        #expect(await match([device(gone, size), device("", size)]) == nothing)
        let id = UUID()
        #expect(await match([device(gone, size, id: id), device(here, size, id: id)]) == nothing)
        #expect(await match(["{}"]) == nothing)
        #expect(await match(nil) == nothing)
    }
}
