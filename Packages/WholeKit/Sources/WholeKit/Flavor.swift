import Foundation

/// Which build of Whole this is: the Debug "Whole Astra Tools" or the Release "Whole".
///
/// The one mapping from a flavor to its bundle IDs, socket directory and display name, so a dev build and an installed
/// build never share a socket, a lock or TCC grants (docs/STACK.md, "Build flavors"). Read at runtime from the bundle
/// ID, never from a compile-time flag.
public enum Flavor: String, Sendable, Codable, CaseIterable {
    case debug
    case release

    public init?(appBundleIdentifier id: String?) {
        guard let flavor = Self.allCases.first(where: { $0.appBundleIdentifier == id }) else { return nil }
        self = flavor
    }

    public init?(cliBundleIdentifier id: String?) {
        guard let flavor = Self.allCases.first(where: { $0.cliBundleIdentifier == id }) else { return nil }
        self = flavor
    }

    // Only the side-by-side prototype bundle uses a separate identity. Regular debug tools
    // and the installed app retain their own paths.
    private static let prototypeID = "dev.whole.app.debug.astratools"
    private static let prototypeCLI = "dev.whole.cli.debug.astratools"
    // The embedded tool reads its own Info.plist, so both processes must select the same Debug identity.
    private static let prototype = isPrototype(Bundle.main.bundleIdentifier)

    static func isPrototype(_ id: String?) -> Bool {
        id == prototypeID || id == prototypeCLI
    }

    public var appBundleIdentifier: String {
        self == .debug ? (Self.prototype ? Self.prototypeID : "dev.whole.app.debug") : "dev.whole.app"
    }
    public var cliBundleIdentifier: String {
        self == .debug ? (Self.prototype ? Self.prototypeCLI : "dev.whole.cli.debug") : "dev.whole.cli"
    }
    /// Directory under `~/Library/Application Support`. Short on purpose: `sun_path` holds 104 bytes.
    public var supportDirectoryName: String {
        self == .debug ? (Self.prototype ? "WholeAstraTools" : "WholeDev") : "Whole"
    }
    public var displayName: String { self == .debug ? (Self.prototype ? "Whole Astra Tools" : "Whole Dev") : "Whole" }
}
