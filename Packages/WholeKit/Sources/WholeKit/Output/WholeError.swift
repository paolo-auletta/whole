/// A failure reported to the caller as `{code, message, hint}`, over IPC and in the CLI's `whole/v1` envelope.
public struct WholeError: Error, Sendable, Equatable {
    public var code: Code
    public var message: String
    /// Optional advice. Omitted from JSON when nil.
    public var hint: String?

    public init(_ code: Code, _ message: String, hint: String? = nil) {
        self.code = code
        self.message = message
        self.hint = hint
    }

    /// Stable, kebab-case error codes (docs/CLI.md, "Error codes"). New codes may appear within `whole/v1`, so this is
    /// a string wrapper, not a closed enum: an unknown code from a newer app still passes through.
    public struct Code: RawRepresentable, Hashable, Sendable, Codable, ExpressibleByStringLiteral {
        public var rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }
        public init(stringLiteral value: String) { self.rawValue = value }

        public init(from decoder: any Decoder) throws {
            rawValue = try decoder.singleValueContainer().decode(String.self)
        }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(rawValue)
        }

        public static let usage: Code = "usage"
        public static let appNotFound: Code = "app-not-found"
        public static let appLaunchFailed: Code = "app-launch-failed"
        public static let appUnreachable: Code = "app-unreachable"
        public static let appProtocolMismatch: Code = "app-protocol-mismatch"
        public static let ipcPermissionDenied: Code = "ipc-permission-denied"
        public static let timeout: Code = "timeout"
        public static let unsupportedMethod: Code = "unsupported-method"
        public static let ipcError: Code = "ipc-error"
        public static let `internal`: Code = "internal"
        public static let pathNotFound: Code = "path-not-found"
        public static let pathUnreadable: Code = "path-unreadable"
        public static let replyTooLarge: Code = "reply-too-large"
        public static let speedTestFailed: Code = "speed-test-failed"
        public static let speedTestBusy: Code = "speed-test-busy"
        public static let speedTestCooldown: Code = "speed-test-cooldown"
    }
}
