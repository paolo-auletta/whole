/// A literal path below the home folder, with at most a few closed placeholders. Never a glob or a substring match.
struct CleanTemplate: Sendable, Equatable {
    enum Component: Sendable, Equatable {
        case literal(String)
        case placeholder(Placeholder)
    }

    /// Each placeholder stands for one folder name of a known shape.
    enum Placeholder: String, Sendable, CaseIterable {
        case goBuildShard, chromiumProfile, firefoxProfile, derivedDataProject, deviceSupportVersion

        /// A readable stand-in for human output.
        var label: String {
            switch self {
            case .goBuildShard: "<build shard>"
            case .chromiumProfile, .firefoxProfile: "<profile>"
            case .derivedDataProject: "<project>"
            case .deviceSupportVersion: "<system version>"
            }
        }

        var sample: String {
            switch self {
            case .goBuildShard: "00"
            case .chromiumProfile: "Default"
            case .firefoxProfile: "abcd1234.default"
            case .derivedDataProject: "App-" + String(repeating: "a", count: 28)
            case .deviceSupportVersion: "18.0 (22A100)"
            }
        }

        func matches(_ name: String) -> Bool {
            switch self {
            case .goBuildShard: name.wholeMatch(of: /[0-9a-f]{2}/) != nil
            case .chromiumProfile:
                name.wholeMatch(of: /Default|Profile [1-9][0-9]{0,3}/) != nil
            case .firefoxProfile:
                name.wholeMatch(
                    of: /[a-z0-9]{8}\.(?:default|dev-edition-default)(?:-(?:release|esr|nightly|beta))?(?:-[0-9]{1,6})?/
                ) != nil
            case .derivedDataProject:
                name.wholeMatch(of: /[^.\/][^\/]*-[a-z]{28}/) != nil
            case .deviceSupportVersion: DeviceSupportVersion(folder: name) != nil
            }
        }
    }

    let components: [Component]

    init(components: [Component]) { self.components = components }

    /// `~/` then plain components. Nil for anything else, an unknown placeholder or a pattern character included.
    init?(_ text: String) {
        guard text.hasPrefix("~/") else { return nil }
        var components: [Component] = []
        for part in text.dropFirst(2).split(separator: "/", omittingEmptySubsequences: false).map(String.init) {
            if part.hasPrefix("{"), part.hasSuffix("}") {
                guard let placeholder = Placeholder(rawValue: String(part.dropFirst().dropLast())) else { return nil }
                components.append(.placeholder(placeholder))
            } else {
                guard !part.isEmpty, part != ".", part != "..", !part.contains(where: { "*?[]{}$~\\".contains($0) })
                else { return nil }
                components.append(.literal(part))
            }
        }
        self.components = components
    }

    var placeholders: [Placeholder] {
        components.compactMap { if case .placeholder(let value) = $0 { value } else { nil } }
    }

    /// One path the template can produce, for checks on its literal parts.
    func sample(home: String) -> String {
        components.reduce(home) { path, component in
            switch component {
            case .literal(let name): path + "/" + name
            case .placeholder(let placeholder): path + "/" + placeholder.sample
            }
        }
    }

    /// Whether some path of one can be the same as, inside, or an ancestor of some path of the other.
    func overlaps(_ other: CleanTemplate) -> Bool {
        zip(components, other.components).allSatisfy { pair in
            switch pair {
            case (.literal(let a), .literal(let b)): DeletionPolicy.key(a) == DeletionPolicy.key(b)
            case (.literal(let name), .placeholder(let placeholder)),
                (.placeholder(let placeholder), .literal(let name)):
                placeholder.matches(name)
            case (.placeholder, .placeholder): true
            }
        }
    }

    /// Whether every path of this template is `root` or below it.
    func isInside(_ root: CleanTemplate) -> Bool { components.count >= root.components.count && overlaps(root) }
}

/// An `<OS> DeviceSupport` folder name: `[<model> ]<version>[ (<build>)][ <architecture>]`, such as
/// `iPhone15,2 18.1 (22B83)` or `15.0 (19A346) arm64e`. Nil when Whole can't tell the version.
struct DeviceSupportVersion: Comparable, Sendable {
    /// Without trailing zeros, so 18.0 and 18 are one version.
    let numbers: [Int]

    init?(folder: String) {
        guard
            let match = folder.wholeMatch(
                of:
                    /(?:[A-Za-z]+[0-9]+,[0-9]+ )?([0-9]{1,3}(?:\.[0-9]{1,3}){0,3})(?: \([0-9]{1,3}[A-Z][0-9]{1,6}[a-z]?\))?(?: arm64e?)?/
            )
        else { return nil }
        var numbers = match.1.split(separator: ".").compactMap { Int($0) }
        while numbers.count > 1, numbers.last == 0 { numbers.removeLast() }
        self.numbers = numbers
    }

    static func < (a: Self, b: Self) -> Bool { a.numbers.lexicographicallyPrecedes(b.numbers) }
}
