import Foundation

/// The reviewed cleaning rules, `Rules/catalog.json`. Loading fails as a whole when any rule breaks the contract:
/// no rule is skipped or corrected, and nothing at runtime can add one, change a tier or loosen a guard.
public struct CleanCatalog: Sendable {
    public static let supportedVersion = 1
    public let version: Int
    public let groups: [CleanRule.Group]
    public let rules: [CleanRule]
}

public struct CleanRule: Sendable {
    public enum Tier: String, Sendable { case safe, review }
    /// `reportOnly`: information. Whole never selects, approves or removes it.
    public enum Disposal: String, Sendable { case delete, trash, reportOnly }
    /// How matches are found: the templates' paths, one total for one folder, or a fixed report in Swift code, which
    /// has no templates: simctl's read-only lists, the Trash's total, or Docker, which Whole never runs or asks.
    public enum Source: String, Sendable {
        case paths, folderTotal, unavailableSimulators, simulatorRuntimes, trashTotal, docker

        var hasTemplates: Bool { self == .paths || self == .folderTotal }
    }

    public struct Group: Sendable, Equatable {
        public let id: String
        public let name: String
        /// An SF Symbol name.
        public let symbol: String
    }

    /// One app or tool that must conclusively not be running.
    public struct ProcessGuard: Sendable, Equatable {
        /// The display name a blocked item can show.
        public let app: String
        public let bundleID: String?
        public let executable: String?
        public let family: [String]
        /// A Chromium profile folder's lock, as `~/…`.
        public let singletonLock: String?
        /// The bundle ID of another guard in the rule whose app runs this helper and takes it along when it quits.
        /// Reviewed, never a guard of its own: planning and every run still block on the helper itself.
        public let helperOf: String?

        init(
            app: String, bundleID: String?, executable: String?, family: [String], singletonLock: String?,
            helperOf: String? = nil
        ) {
            self.app = app
            self.bundleID = bundleID
            self.executable = executable
            self.family = family
            self.singletonLock = singletonLock
            self.helperOf = helperOf
        }
    }

    public struct Guards: Sendable, Equatable {
        public let processes: [ProcessGuard]
        /// No process may run from inside the item (a built app started from its build folder).
        public let nothingRunningInside: Bool
        /// Nothing in the item may have changed for this many days.
        public let minimumAgeDays: Int?
        /// The newest versions to keep in each templated folder.
        public let keepNewest: Int?
    }

    /// Written and reviewed with the rule, never generated.
    public struct Explanation: Sendable, Equatable {
        public let why: String
        public let afterRemoval: String
        public let unknown: String
        /// Only, and always, for `reportOnly`.
        public let whyNotActing: String?
        /// How the user can free the space without Whole. Only, and always, for `reportOnly`.
        public var guidance: String?
        /// Commands to show with `guidance`, from `CleanRulePolicy.manualCommands`. Whole never runs them for it.
        public var commands: [String]?
    }

    public let id: String
    public let name: String
    public let group: Group
    public let tier: Tier
    public let disposal: Disposal
    public let regenerates: Bool
    public let source: Source
    /// As written, such as `~/Library/Caches/Google/Chrome/{chromiumProfile}/Cache`.
    public let templates: [String]
    /// Matches are names of the user's own items below a TCC-protected root.
    public let privateNames: Bool
    public let guards: Guards
    public let explanation: Explanation

    let paths: [CleanTemplate]
}

public struct CleanCatalogError: Error, Sendable, Equatable {
    public enum Reason: Sendable, Equatable {
        case malformed, unsupportedVersion, unknownKey(String), invalidID, duplicateID, invalidText, invalidGroup
        case unknownTier, unknownDisposal(String), unknownSource, tierDisposalMismatch, safeMustRegenerate
        case sourceMismatch, missingExplanation, invalidTemplate(String), unknownRoot(String), neverPath(String)
        case notSafe(String), overlappingTemplate(String), unmarkedPrivateNames(String), privateNamesNotReviewed
        case missingProcessGuard, invalidGuard, duplicateSource, commandNotReviewed(String), unknownFamily(String)
    }
    /// Nil when the file itself is malformed.
    public var rule: String?
    public let reason: Reason
}

extension CleanCatalog {
    public init(data: Data) throws(CleanCatalogError) {
        let file: File
        do { file = try JSONDecoder().decode(File.self, from: data) } catch let error as CleanCatalogError {
            throw error
        } catch { throw CleanCatalogError(reason: .malformed) }
        guard file.version == Self.supportedVersion else { throw CleanCatalogError(reason: .unsupportedVersion) }

        var groups: [String: CleanRule.Group] = [:]
        for group in file.groups {
            guard Self.validID(group.id), Self.validText(group.name), Self.validText(group.symbol),
                groups[group.id] == nil
            else { throw CleanCatalogError(reason: .invalidGroup) }
            groups[group.id] = .init(id: group.id, name: group.name, symbol: group.symbol)
        }
        var rules: [CleanRule] = []
        var seenFamilies: Set<String> = []
        func appendRule(_ raw: File.Rule, errorRule: String) throws(CleanCatalogError) {
            do throws(CleanCatalogError) {
                let rule = try raw.validated(groups: groups)
                guard !rules.contains(where: { $0.id == rule.id }) else {
                    throw CleanCatalogError(reason: .duplicateID)
                }
                guard rule.source.hasTemplates || !rules.contains(where: { $0.source == rule.source }) else {
                    throw CleanCatalogError(reason: .duplicateSource)
                }
                for (index, path) in rule.paths.enumerated() {
                    let others = rules.flatMap(\.paths) + rule.paths[..<index]
                    guard !others.contains(where: path.overlaps) else {
                        throw CleanCatalogError(reason: .overlappingTemplate(rule.templates[index]))
                    }
                }
                rules.append(rule)
            } catch { throw CleanCatalogError(rule: errorRule, reason: error.reason) }
        }
        for family in file.families {
            guard seenFamilies.insert(family.id).inserted else {
                throw CleanCatalogError(rule: family.id, reason: .duplicateID)
            }
            let expanded: [File.Rule]
            do throws(CleanCatalogError) {
                expanded = try family.expanded()
            } catch { throw CleanCatalogError(rule: family.id, reason: error.reason) }
            for raw in expanded {
                try appendRule(raw, errorRule: family.id)
            }
        }
        for raw in file.rules {
            try appendRule(raw, errorRule: raw.id)
        }
        guard !rules.isEmpty else { throw CleanCatalogError(reason: .malformed) }
        version = file.version
        self.groups = file.groups.compactMap { groups[$0.id] }
        self.rules = rules
    }

    fileprivate static func validID(_ id: String) -> Bool {
        id.utf8.count <= 64 && id.wholeMatch(of: /[a-z0-9]+(?:-[a-z0-9]+)*/) != nil
    }

    fileprivate static func validText(_ text: String) -> Bool {
        !text.allSatisfy(\.isWhitespace)
            && !text.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }
}

/// What no rule may do, whatever the file says. Swift code, like the Never denylist it adds to.
enum CleanRulePolicy {
    /// Templates start below one of these. `Downloads` is for marked Review rules only (#46).
    /// `.npm/_cacache` is pinned to the cache subdir so sibling `~/.npm/_npx` and `~/.npm/_logs` stay unreachable.
    static let roots = templates([
        "Library/Caches", "Library/Developer/Xcode", "Library/Logs", "Downloads", ".npm/_cacache",
    ])

    // Application Support mixes durable state and web caches. Admit only these exact leaves
    // with the corresponding owner, helper and profile lock. Never add the parent to roots.
    static let webLeaves = ["Cache", "Code Cache", "GPUCache"]
    /// Compiled GPU shaders beside the profile (per session) and in the user data folder (per app). Not layout
    /// evidence for Disk, which uses `webLeaves`.
    static let profileShaderLeaves = ["GPUCache", "DawnWebGPUCache", "DawnGraphiteCache"]
    static let sharedShaderLeaves = ["ShaderCache", "GrShaderCache", "GraphiteDawnCache", "GPUPersistentCache"]
    static let electronLeaves = webLeaves + profileShaderLeaves.dropFirst() + sharedShaderLeaves
    static let electronWebCacheFamilyID = "electron-web-caches"

    /// One reviewed desktop owner in the closed web-cache family table.
    /// Single source of truth for both family expansion and explicit-rule validation.
    struct WebCacheOwner: Sendable, Equatable {
        let id: String
        let app: String
        let supportFolder: String
        let bundleID: String
        let executable: String

        var name: String { "\(app) web cache" }
        var extraHelpers: [String] = []
        var helperPrefixes: [String] { [helperPrefix] + extraHelpers }
        var helperPrefix: String { "\(executable) Helper" }
        var singletonLock: String { "~/Library/Application Support/\(supportFolder)/SingletonLock" }
        private var support: String { "~/Library/Application Support/\(supportFolder)" }
        /// An Electron app's default session is its user data folder, so both kinds of shader cache sit together.
        var templates: [String] {
            CleanRulePolicy.electronLeaves.map { "\(support)/\($0)" }
        }
        /// A browser keeps its web caches in `Library/Caches` and its shader caches with the profile.
        var browserTemplates: [String] {
            ["Cache", "Code Cache"].map { "~/Library/Caches/\(supportFolder)/{chromiumProfile}/\($0)" }
                + browserShaderTemplates
        }
        var browserShaderTemplates: [String] {
            CleanRulePolicy.profileShaderLeaves.map { "\(support)/{chromiumProfile}/\($0)" }
                + CleanRulePolicy.sharedShaderLeaves.map { "\(support)/\($0)" }
        }
    }

    static let chromiumOwners: [WebCacheOwner] = [
        .init(
            id: "chrome-cache", app: "Google Chrome", supportFolder: "Google/Chrome", bundleID: "com.google.Chrome",
            executable: "Google Chrome"),
        .init(
            id: "brave-cache", app: "Brave Browser", supportFolder: "BraveSoftware/Brave-Browser",
            bundleID: "com.brave.Browser", executable: "Brave Browser"),
        .init(
            id: "arc-cache", app: "Arc", supportFolder: "Arc/User Data", bundleID: "company.thebrowser.Browser",
            executable: "Arc", extraHelpers: ["Browser Helper"]),
        .init(
            id: "edge-cache", app: "Microsoft Edge", supportFolder: "Microsoft Edge", bundleID: "com.microsoft.edgemac",
            executable: "Microsoft Edge"),
        .init(
            id: "helium-cache", app: "Helium", supportFolder: "net.imput.helium", bundleID: "net.imput.helium",
            executable: "Helium"),
        .init(
            id: "chromium-cache", app: "Chromium", supportFolder: "Chromium", bundleID: "org.chromium.Chromium",
            executable: "Chromium"),
    ]

    static let webCacheOwners: [WebCacheOwner] = [
        .init(
            id: "discord-web-cache", app: "Discord", supportFolder: "discord",
            bundleID: "com.hnc.Discord", executable: "Discord"),
        .init(
            id: "slack-web-cache", app: "Slack", supportFolder: "Slack",
            bundleID: "com.tinyspeck.slackmacgap", executable: "Slack"),
        .init(
            id: "code-web-cache", app: "Visual Studio Code", supportFolder: "Code",
            bundleID: "com.microsoft.VSCode", executable: "Code"),
        .init(
            id: "cursor-web-cache", app: "Cursor", supportFolder: "Cursor",
            bundleID: "com.todesktop.230313mzl4w4u92", executable: "Cursor"),
        .init(
            id: "obsidian-web-cache", app: "Obsidian", supportFolder: "obsidian",
            bundleID: "md.obsidian", executable: "Obsidian"),
        .init(
            id: "claude-web-cache", app: "Claude", supportFolder: "Claude",
            bundleID: "com.anthropic.claudefordesktop", executable: "Claude"),
        .init(
            id: "postman-web-cache", app: "Postman", supportFolder: "Postman",
            bundleID: "com.postmanlabs.mac", executable: "Postman"),
        .init(
            id: "signal-web-cache", app: "Signal", supportFolder: "Signal",
            bundleID: "org.whispersystems.signal-desktop", executable: "Signal"),
        .init(
            id: "linear-web-cache", app: "Linear", supportFolder: "Linear",
            bundleID: "com.linear", executable: "Linear"),
        .init(
            id: "vscodium-web-cache", app: "VSCodium", supportFolder: "VSCodium",
            bundleID: "com.vscodium", executable: "VSCodium"),
        .init(
            id: "github-desktop-web-cache", app: "GitHub Desktop", supportFolder: "GitHub Desktop",
            bundleID: "com.github.GitHubClient", executable: "GitHub Desktop"),
        .init(
            id: "element-web-cache", app: "Element", supportFolder: "Element",
            bundleID: "im.riot.app", executable: "Element"),
    ]

    /// Every template allowed below Application Support, with the owner whose guard it needs.
    private static let webOwnersByTemplate: [String: WebCacheOwner] = Dictionary(
        uniqueKeysWithValues: webCacheOwners.flatMap { owner in owner.templates.map { ($0, owner) } }
            + chromiumOwners.flatMap { owner in owner.browserShaderTemplates.map { ($0, owner) } })

    static func webOwner(_ template: String) -> WebCacheOwner? { webOwnersByTemplate[template] }

    static let never = templates(DeletionPolicy.never)

    /// Not regenerable, or expensive or harmful to lose, though some are named caches: no Safe rule can reach them.
    static let notSafe = templates([
        // Records and user data.
        "Library/Caches/go-build/fuzz",
        "Library/Logs", "Library/Developer/CoreSimulator", "Library/Developer/Xcode/Archives",
        "Library/Developer/Xcode/UserData", "Library/Developer/Xcode/DerivedData/{derivedDataProject}/Logs",
        "Library/Developer/Xcode/DerivedData/{derivedDataProject}/SourcePackages",
        // System services.
        "Library/Caches/com.apple.Spotlight", "Library/Caches/com.apple.FontRegistry", "Library/Caches/FontRegistry",
        "Library/Caches/CloudKit", "Library/Caches/com.apple.cloudkit", "Library/Caches/com.apple.finder",
        // Browser binaries that tools install here.
        "Library/Caches/ms-playwright", "Library/Caches/ms-playwright-go", "Library/Caches/Cypress",
        "Library/Caches/puppeteer", "Library/Caches/camoufox",
        // Model weights.
        "Library/Caches/llama.cpp", "Library/Caches/huggingface", "Library/Caches/torch", "Library/Caches/whisper",
        "Library/Caches/ollama",
        // Offline media, virtual environments, and npm non-cache siblings.
        "Library/Caches/com.spotify.client", "Library/Caches/pypoetry", ".npm/_npx", ".npm/_logs",
    ])

    /// The only commands a rule may show, for the user to run. Nothing for the Trash, which Finder empties, and never
    /// `xcrun` or a Docker command that takes volumes or every unused image.
    static func manualCommands(_ source: CleanRule.Source) -> [String] {
        let simctl = OwningToolConfiguration.simctl
        return switch source {
        case .unavailableSimulators: [simctl + " list devices unavailable", simctl + " delete <identifier>"]
        case .simulatorRuntimes: [simctl + " runtime list", simctl + " runtime delete <identifier>"]
        case .docker: ["docker system df", "docker builder prune", "docker image prune"]
        case .paths, .folderTotal, .trashTotal: []
        }
    }

    private static func templates(_ paths: [String]) -> [CleanTemplate] {
        paths.map { path in
            guard let template = CleanTemplate("~/" + path) else { preconditionFailure("invalid template \(path)") }
            return template
        }
    }

    /// The IPC threat model's protected roots, as templates.
    private static let protected: (folders: [CleanTemplate], suffixes: [String]) = {
        let home = "/Users/example"
        let roots = ProtectedRoots.standard(home: home)
        let paths = (roots.folders + roots.containersOf).filter { $0.hasPrefix(home + "/") }
        return (
            templates(paths.map { String($0.dropFirst(home.count + 1)) }), roots.nameSuffixes.map(DeletionPolicy.key)
        )
    }()

    /// Can match at, below or above a root whose contents macOS protects.
    static func isPrivate(_ template: CleanTemplate) -> Bool {
        if protected.folders.contains(where: template.overlaps) { return true }
        return template.components.contains { component in
            guard case .literal(let name) = component else { return false }
            return protected.suffixes.contains(where: DeletionPolicy.key(name).hasSuffix)
        }
    }

    static func check(
        _ template: CleanTemplate, text: String, tier: CleanRule.Tier, source: CleanRule.Source, privateNames: Bool
    ) throws(CleanCatalogError) {
        guard !never.contains(where: template.overlaps) else { throw CleanCatalogError(reason: .neverPath(text)) }
        // The chokepoint's own policy on the literal parts. A total reads a bare root such as ~/Library/Logs, so its
        // contents are checked instead.
        let home = "/Users/example"
        let sample = template.sample(home: home) + (source == .folderTotal ? "/item" : "")
        do { _ = try DeletionPolicy.relative(sample, home: home) } catch {
            throw CleanCatalogError(reason: .neverPath(text))
        }
        guard !isPrivate(template) || privateNames else {
            throw CleanCatalogError(reason: .unmarkedPrivateNames(text))
        }
        guard roots.contains(where: template.isInside) || webOwner(text) != nil else {
            throw CleanCatalogError(reason: .unknownRoot(text))
        }
        guard tier != .safe || !notSafe.contains(where: template.overlaps) else {
            throw CleanCatalogError(reason: .notSafe(text))
        }
    }
}

// MARK: - The file, decoded strictly

private struct AnyKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

extension Decoder {
    fileprivate func strict<Key: CodingKey & CaseIterable>(_: Key.Type) throws -> KeyedDecodingContainer<Key> {
        let known = Set(Key.allCases.map(\.stringValue))
        if let key = try container(keyedBy: AnyKey.self).allKeys.first(where: { !known.contains($0.stringValue) }) {
            throw CleanCatalogError(reason: .unknownKey(key.stringValue))
        }
        return try container(keyedBy: Key.self)
    }
}

private struct File: Decodable {
    let version: Int
    let groups: [Group]
    let families: [Family]
    let rules: [Rule]
    enum CodingKeys: CodingKey, CaseIterable { case version, groups, families, rules }
    init(from decoder: any Decoder) throws {
        let values = try decoder.strict(CodingKeys.self)
        version = try values.decode(Int.self, forKey: .version)
        groups = try values.decode([Group].self, forKey: .groups)
        families = try values.decodeIfPresent([Family].self, forKey: .families) ?? []
        rules = try values.decode([Rule].self, forKey: .rules)
    }

    struct Family: Decodable {
        let id: String
        let group: String
        let tier: String
        let disposal: String
        let regenerates: Bool
        let explanation: Explanation?
        enum CodingKeys: CodingKey, CaseIterable {
            case id, group, tier, disposal, regenerates, explanation
        }
        init(from decoder: any Decoder) throws {
            let values = try decoder.strict(CodingKeys.self)
            id = try values.decode(String.self, forKey: .id)
            group = try values.decode(String.self, forKey: .group)
            tier = try values.decode(String.self, forKey: .tier)
            disposal = try values.decode(String.self, forKey: .disposal)
            regenerates = try values.decode(Bool.self, forKey: .regenerates)
            explanation = try values.decodeIfPresent(Explanation.self, forKey: .explanation)
        }

        func expanded() throws(CleanCatalogError) -> [Rule] {
            let browser: Bool
            switch id {
            case CleanRulePolicy.electronWebCacheFamilyID: browser = false
            case "chromium-profile-caches": browser = true
            default: throw CleanCatalogError(reason: .unknownFamily(id))
            }
            let owners = browser ? CleanRulePolicy.chromiumOwners : CleanRulePolicy.webCacheOwners
            return owners.map { owner in
                let templates = browser ? owner.browserTemplates : owner.templates
                let helpers = owner.helperPrefixes
                return Rule(
                    id: owner.id, name: browser ? "\(owner.app) cache" : owner.name, group: group, tier: tier,
                    disposal: disposal,
                    regenerates: regenerates, source: CleanRule.Source.paths.rawValue, templates: templates,
                    privateNames: false,
                    guards: Guards(
                        processes: [
                            Process(
                                app: owner.app, bundleID: owner.bundleID, executable: owner.executable,
                                family: helpers, singletonLock: owner.singletonLock, helperOf: nil)
                        ],
                        nothingRunningInside: false, minimumAgeDays: nil, keepNewest: nil),
                    explanation: explanation?.replacingApp(owner.app))
            }
        }
    }

    struct Group: Decodable {
        let id: String
        let name: String
        let symbol: String
        enum CodingKeys: CodingKey, CaseIterable { case id, name, symbol }
        init(from decoder: any Decoder) throws {
            let values = try decoder.strict(CodingKeys.self)
            id = try values.decode(String.self, forKey: .id)
            name = try values.decode(String.self, forKey: .name)
            symbol = try values.decode(String.self, forKey: .symbol)
        }
    }

    struct Rule: Decodable {
        let id: String
        let name: String
        let group: String
        let tier: String
        let disposal: String
        let regenerates: Bool
        let source: String
        let templates: [String]
        let privateNames: Bool
        let guards: Guards
        let explanation: Explanation?
        enum CodingKeys: CodingKey, CaseIterable {
            case id, name, group, tier, disposal, regenerates, source, templates, privateNames, guards, explanation
        }
    }

    struct Guards: Decodable {
        let processes: [Process]
        let nothingRunningInside: Bool
        let minimumAgeDays: Int?
        let keepNewest: Int?
        enum CodingKeys: CodingKey, CaseIterable { case processes, nothingRunningInside, minimumAgeDays, keepNewest }
    }

    struct Process: Decodable {
        let app: String
        let bundleID: String?
        let executable: String?
        let family: [String]
        let singletonLock: String?
        let helperOf: String?
        enum CodingKeys: CodingKey, CaseIterable { case app, bundleID, executable, family, singletonLock, helperOf }
    }

    struct Explanation: Decodable {
        let why: String?
        let afterRemoval: String?
        let unknown: String?
        let whyNotActing: String?
        let guidance: String?
        let commands: [String]?
        enum CodingKeys: CodingKey, CaseIterable {
            case why, afterRemoval, unknown, whyNotActing, guidance, commands
        }
        func replacingApp(_ app: String) -> Explanation {
            Explanation(
                why: why?.replacingOccurrences(of: "{app}", with: app),
                afterRemoval: afterRemoval?.replacingOccurrences(of: "{app}", with: app),
                unknown: unknown?.replacingOccurrences(of: "{app}", with: app),
                whyNotActing: whyNotActing, guidance: guidance, commands: commands)
        }
    }
}

extension File.Rule {
    init(from decoder: any Decoder) throws {
        let values = try decoder.strict(CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        group = try values.decode(String.self, forKey: .group)
        tier = try values.decode(String.self, forKey: .tier)
        disposal = try values.decode(String.self, forKey: .disposal)
        regenerates = try values.decode(Bool.self, forKey: .regenerates)
        source = try values.decode(String.self, forKey: .source)
        templates = try values.decode([String].self, forKey: .templates)
        privateNames = try values.decodeIfPresent(Bool.self, forKey: .privateNames) ?? false
        guards = try values.decode(File.Guards.self, forKey: .guards)
        explanation = try values.decodeIfPresent(File.Explanation.self, forKey: .explanation)
    }
}

extension File.Guards {
    init(from decoder: any Decoder) throws {
        let values = try decoder.strict(CodingKeys.self)
        processes = try values.decodeIfPresent([File.Process].self, forKey: .processes) ?? []
        nothingRunningInside = try values.decodeIfPresent(Bool.self, forKey: .nothingRunningInside) ?? false
        minimumAgeDays = try values.decodeIfPresent(Int.self, forKey: .minimumAgeDays)
        keepNewest = try values.decodeIfPresent(Int.self, forKey: .keepNewest)
    }
}

extension File.Process {
    init(from decoder: any Decoder) throws {
        let values = try decoder.strict(CodingKeys.self)
        app = try values.decode(String.self, forKey: .app)
        bundleID = try values.decodeIfPresent(String.self, forKey: .bundleID)
        executable = try values.decodeIfPresent(String.self, forKey: .executable)
        family = try values.decodeIfPresent([String].self, forKey: .family) ?? []
        singletonLock = try values.decodeIfPresent(String.self, forKey: .singletonLock)
        helperOf = try values.decodeIfPresent(String.self, forKey: .helperOf)
    }
}

extension File.Explanation {
    init(from decoder: any Decoder) throws {
        let values = try decoder.strict(CodingKeys.self)
        why = try values.decodeIfPresent(String.self, forKey: .why)
        afterRemoval = try values.decodeIfPresent(String.self, forKey: .afterRemoval)
        unknown = try values.decodeIfPresent(String.self, forKey: .unknown)
        whyNotActing = try values.decodeIfPresent(String.self, forKey: .whyNotActing)
        guidance = try values.decodeIfPresent(String.self, forKey: .guidance)
        commands = try values.decodeIfPresent([String].self, forKey: .commands)
    }
}

extension File.Rule {
    func validated(groups: [String: CleanRule.Group]) throws(CleanCatalogError) -> CleanRule {
        func fail(_ reason: CleanCatalogError.Reason) -> CleanCatalogError { CleanCatalogError(reason: reason) }
        guard CleanCatalog.validID(id) else { throw fail(.invalidID) }
        guard CleanCatalog.validText(name) else { throw fail(.invalidText) }
        guard let group = groups[group] else { throw fail(.invalidGroup) }
        guard let tier = CleanRule.Tier(rawValue: tier) else { throw fail(.unknownTier) }
        // An owning tool is not a disposal a rule can have.
        guard let disposal = CleanRule.Disposal(rawValue: disposal) else { throw fail(.unknownDisposal(disposal)) }
        guard let source = CleanRule.Source(rawValue: source) else { throw fail(.unknownSource) }
        switch (tier, disposal) {
        case (.safe, .delete): guard regenerates else { throw fail(.safeMustRegenerate) }
        case (.review, .trash), (.review, .reportOnly): break
        case (.safe, _), (.review, .delete): throw fail(.tierDisposalMismatch)
        }
        // Only a report can be a total or a tool's list, and a report never lists paths.
        guard (source == .paths) == (disposal != .reportOnly) else { throw fail(.sourceMismatch) }
        switch source {
        case .paths: guard !templates.isEmpty else { throw fail(.sourceMismatch) }
        case .folderTotal: guard templates.count == 1 else { throw fail(.sourceMismatch) }
        case .unavailableSimulators, .simulatorRuntimes, .trashTotal, .docker:
            guard templates.isEmpty else { throw fail(.sourceMismatch) }
        }

        guard let explanation, let why = explanation.why, let after = explanation.afterRemoval,
            let unknown = explanation.unknown,
            [why, after, unknown].allSatisfy(CleanCatalog.validText),
            (explanation.whyNotActing != nil) == (disposal == .reportOnly),
            (explanation.guidance != nil) == (disposal == .reportOnly),
            [explanation.whyNotActing, explanation.guidance].allSatisfy({ $0.map(CleanCatalog.validText) ?? true })
        else { throw fail(.missingExplanation) }
        let reviewed = CleanRulePolicy.manualCommands(source)
        if let command = explanation.commands?.first(where: { !reviewed.contains($0) }) {
            throw fail(.commandNotReviewed(command))
        }

        guard !privateNames || tier == .review else { throw fail(.privateNamesNotReviewed) }
        var paths: [CleanTemplate] = []
        for text in templates {
            guard let template = CleanTemplate(text) else { throw fail(.invalidTemplate(text)) }
            guard source == .paths || template.placeholders.isEmpty else { throw fail(.invalidTemplate(text)) }
            try CleanRulePolicy.check(template, text: text, tier: tier, source: source, privateNames: privateNames)
            if let owner = CleanRulePolicy.webOwner(text) {
                guard tier == .safe,
                    guards.processes.contains(where: {
                        $0.bundleID == owner.bundleID && $0.executable == owner.executable
                            && $0.singletonLock == owner.singletonLock
                            && owner.helperPrefixes.allSatisfy($0.family.contains)
                    })
                else { throw fail(.invalidGuard) }
            }
            paths.append(template)
        }
        return CleanRule(
            id: id, name: name, group: group, tier: tier, disposal: disposal, regenerates: regenerates, source: source,
            templates: templates, privateNames: privateNames,
            guards: try validatedGuards(tier: tier, disposal: disposal, paths: paths),
            explanation: .init(
                why: why, afterRemoval: after, unknown: unknown, whyNotActing: explanation.whyNotActing,
                guidance: explanation.guidance, commands: explanation.commands),
            paths: paths)
    }

    private func validatedGuards(
        tier: CleanRule.Tier, disposal: CleanRule.Disposal, paths: [CleanTemplate]
    ) throws(CleanCatalogError) -> CleanRule.Guards {
        let invalid = CleanCatalogError(reason: .invalidGuard)
        let processes = guards.processes.map {
            CleanRule.ProcessGuard(
                app: $0.app, bundleID: $0.bundleID, executable: $0.executable, family: $0.family,
                singletonLock: $0.singletonLock, helperOf: $0.helperOf)
        }
        for process in processes {
            let names = [process.bundleID, process.executable].compactMap { $0 } + process.family
            guard CleanCatalog.validText(process.app), !names.isEmpty, names.allSatisfy(CleanCatalog.validText),
                process.executable.map({ !$0.contains("/") || $0.hasPrefix("/") }) ?? true,
                !process.family.contains(where: { $0.contains("/") })
            else { throw invalid }
            // A helper names another guard's app in the same rule and has no bundle of its own.
            if let app = process.helperOf {
                guard process.bundleID == nil, processes.contains(where: { $0.bundleID == app && $0.helperOf == nil })
                else { throw invalid }
            }
            if let lock = process.singletonLock {
                // Only a Chromium lock in an app's own support folder.
                guard let template = CleanTemplate(lock), template.placeholders.isEmpty,
                    template.components.count > 3, template.components.last == .literal("SingletonLock"),
                    template.isInside(.init(components: [.literal("Library"), .literal("Application Support")])),
                    !CleanRulePolicy.never.contains(where: template.overlaps), !CleanRulePolicy.isPrivate(template)
                else { throw invalid }
            }
        }
        guard guards.minimumAgeDays.map({ (1...3650).contains($0) }) ?? true,
            guards.keepNewest.map({ (1...10).contains($0) }) ?? true
        else { throw invalid }
        // Versions can be kept only where Whole can order them, and are always kept there.
        let versioned = paths.filter {
            $0.components.last == .placeholder(.deviceSupportVersion)
                && $0.placeholders == [.deviceSupportVersion]
        }
        guard versioned.count == (guards.keepNewest == nil ? 0 : paths.count),
            guards.keepNewest != nil || !paths.contains(where: { $0.placeholders.contains(.deviceSupportVersion) }),
            guards.keepNewest == nil || !paths.isEmpty
        else { throw invalid }
        if disposal == .reportOnly {
            guard processes.isEmpty, !guards.nothingRunningInside, guards.minimumAgeDays == nil else { throw invalid }
        }
        guard tier != .safe || !processes.isEmpty else { throw CleanCatalogError(reason: .missingProcessGuard) }
        return .init(
            processes: processes, nothingRunningInside: guards.nothingRunningInside,
            minimumAgeDays: guards.minimumAgeDays, keepNewest: guards.keepNewest)
    }
}
