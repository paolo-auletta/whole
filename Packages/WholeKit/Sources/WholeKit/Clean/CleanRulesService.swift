import Dispatch
import Foundation

/// The catalog as `whole clean rules` lists it. Strings rather than enums, so an older CLI still reads new values.
public struct CleanRulesReply: Codable, Sendable, Equatable {
    public struct Group: Codable, Sendable, Equatable {
        public var id: String
        public var name: String
        public var symbol: String
    }
    public struct Process: Codable, Sendable, Equatable {
        public var app: String
        public var bundleId: String?
        public var executable: String?
        public var family: [String]
        public var singletonLock: String?
    }
    public struct Guards: Codable, Sendable, Equatable {
        public var processes: [Process]
        public var nothingRunningInside: Bool
        public var minimumAgeDays: Int?
        public var keepNewest: Int?
    }
    public struct Explanation: Codable, Sendable, Equatable {
        public var why: String
        public var afterRemoval: String
        public var unknown: String
        public var whyNotActing: String?
        /// How the user can free the space without Whole, and commands that help. For `reportOnly` only; Whole never
        /// runs them.
        public var guidance: String?
        public var commands: [String]?
    }
    public struct Rule: Codable, Sendable, Equatable {
        public var id: String
        public var name: String
        public var group: Group
        public var tier: String
        public var disposal: String
        public var regenerates: Bool
        public var source: String
        public var templates: [String]
        public var privateNames: Bool
        public var guards: Guards
        public var explanation: Explanation
    }
    public var catalogVersion: Int
    public var rules: [Rule]

    public init(_ catalog: CleanCatalog) {
        catalogVersion = catalog.version
        rules = catalog.rules.map { rule in
            Rule(
                id: rule.id, name: rule.name,
                group: .init(id: rule.group.id, name: rule.group.name, symbol: rule.group.symbol),
                tier: rule.tier.rawValue, disposal: rule.disposal.rawValue, regenerates: rule.regenerates,
                source: rule.source.rawValue, templates: rule.templates, privateNames: rule.privateNames,
                guards: .init(
                    processes: rule.guards.processes.map {
                        .init(
                            app: $0.app, bundleId: $0.bundleID, executable: $0.executable, family: $0.family,
                            singletonLock: $0.singletonLock)
                    },
                    nothingRunningInside: rule.guards.nothingRunningInside,
                    minimumAgeDays: rule.guards.minimumAgeDays, keepNewest: rule.guards.keepNewest),
                explanation: .init(
                    why: rule.explanation.why, afterRemoval: rule.explanation.afterRemoval,
                    unknown: rule.explanation.unknown, whyNotActing: rule.explanation.whyNotActing,
                    guidance: rule.explanation.guidance, commands: rule.explanation.commands))
        }
    }

    /// A template with its placeholders in words: `{chromiumProfile}` reads `<profile>`.
    public static func readable(_ template: String) -> String {
        CleanTemplate.Placeholder.allCases.reduce(template) {
            $0.replacingOccurrences(of: "{\($1.rawValue)}", with: $1.label)
        }
    }
}

/// `clean.rules`: the app's bundled catalog, and nothing else. It has no home folder, matcher or tool to use, so
/// listing rules can't scan, spawn or log.
public struct CleanRulesService: IPCHandler {
    public static let method = "clean.rules"
    private let reader: BlockingReader<Result<JSONValue, WholeError>>

    /// `resources` is the app's `Contents/Resources`.
    public init(resources: URL?) {
        self.init { Self.catalogData(in: resources) }
    }

    /// Blocking: the bundled catalog's bytes.
    static func catalogData(in resources: URL?) -> Data? {
        resources.flatMap { try? Data(contentsOf: $0.appending(path: "Rules/catalog.json")) }
    }

    static let unreadableCatalog = WholeError(
        .internal, "Couldn't load Whole's cleaning rules.", hint: "Reinstall Whole.")

    init(timeout: Duration = .seconds(2), read: @escaping @Sendable () -> Data?) {
        reader = BlockingReader(on: DispatchQueue(label: "dev.whole.clean.rules", qos: .utility), timeout: timeout) {
            guard let data = read(), let catalog = try? CleanCatalog(data: data),
                let value = try? WholeJSON.value(of: CleanRulesReply(catalog))
            else {
                return .failure(Self.unreadableCatalog)
            }
            return .success(value)
        }
    }

    public func respond(to method: String, params: JSONValue) async -> IPCReply {
        guard method == Self.method else { return .unsupported(method) }
        guard case .object = params else {
            return .failure(WholeError(.usage, "Expected clean rules parameters."))
        }
        switch await reader.value() {
        case .success(let value): return .data(value)
        case .failure(let error): return .failure(error)
        case nil: return .failure(WholeError(.timeout, "Reading Whole's cleaning rules took too long."))
        }
    }
}
