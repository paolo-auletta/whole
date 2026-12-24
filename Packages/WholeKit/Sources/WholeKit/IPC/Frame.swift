/// One message of the CLI ↔ app protocol, with a flat `"type"` discriminator (docs/STACK.md, "CLI ↔ app IPC").
///
/// `hello` and `helloAck` are frozen for every protocol version, so any two versions can at least tell each other
/// apart. Decoders ignore unknown keys.
public enum Frame: Sendable, Equatable, Codable {
    case hello(Hello)
    case helloAck(HelloAck)
    case request(Request)
    case progress(Progress)
    case result(Result)
    case error(ErrorFrame)

    /// The request this frame answers, if any.
    public var requestID: String? {
        switch self {
        case .request(let frame): frame.id
        case .progress(let frame): frame.id
        case .result(let frame): frame.id
        case .error(let frame): frame.id
        case .hello, .helloAck: nil
        }
    }

    /// `{type, protocol}`. Frozen.
    public struct Hello: Sendable, Equatable, Codable {
        public var protocolVersion: Int
        public init(protocolVersion: Int) { self.protocolVersion = protocolVersion }
        enum CodingKeys: String, CodingKey { case protocolVersion = "protocol" }
    }

    /// `{type, protocol, appVersion, flavor}`. Frozen. `flavor` stays a string so an unknown value still decodes.
    public struct HelloAck: Sendable, Equatable, Codable {
        public var protocolVersion: Int
        public var appVersion: String
        public var flavor: String
        public init(protocolVersion: Int, appVersion: String, flavor: String) {
            self.protocolVersion = protocolVersion
            self.appVersion = appVersion
            self.flavor = flavor
        }
        enum CodingKeys: String, CodingKey {
            case protocolVersion = "protocol"
            case appVersion, flavor
        }
    }

    public struct Request: Sendable, Equatable, Codable {
        public var id: String
        public var method: String
        public var params: JSONValue
        public init(id: String, method: String, params: JSONValue = .object([:])) {
            self.id = id
            self.method = method
            self.params = params
        }
    }

    /// Where a long request is, before its `result` or `error`. `data` is the method's own payload (docs/CLI.md, "Wire
    /// protocol"); omitted when there is none.
    public struct Progress: Sendable, Equatable, Codable {
        public var id: String
        public var data: JSONValue?
        public init(id: String, data: JSONValue? = nil) {
            self.id = id
            self.data = data
        }
    }

    public struct Result: Sendable, Equatable, Codable {
        public var id: String
        public var data: JSONValue
        public init(id: String, data: JSONValue) {
            self.id = id
            self.data = data
        }
    }

    /// `id` is null for errors raised before any request id exists. `hint` is omitted when nil.
    public struct ErrorFrame: Sendable, Equatable, Codable {
        public var id: String?
        public var code: WholeError.Code
        public var message: String
        public var hint: String?

        public init(id: String?, error: WholeError) {
            self.id = id
            self.code = error.code
            self.message = error.message
            self.hint = error.hint
        }

        public var error: WholeError { WholeError(code, message, hint: hint) }

        enum CodingKeys: String, CodingKey { case id, code, message, hint }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(id, forKey: .id)  // `encode`, not `encodeIfPresent`: a missing id is `null`.
            try container.encode(code, forKey: .code)
            try container.encode(message, forKey: .message)
            try container.encodeIfPresent(hint, forKey: .hint)
        }
    }

    private enum Kind: String, Codable {
        case hello, helloAck, request, progress, result, error
    }

    private enum TypeKey: String, CodingKey { case type }

    public init(from decoder: any Decoder) throws {
        let kind = try decoder.container(keyedBy: TypeKey.self).decode(Kind.self, forKey: .type)
        switch kind {
        case .hello: self = .hello(try Hello(from: decoder))
        case .helloAck: self = .helloAck(try HelloAck(from: decoder))
        case .request: self = .request(try Request(from: decoder))
        case .progress: self = .progress(try Progress(from: decoder))
        case .result: self = .result(try Result(from: decoder))
        case .error: self = .error(try ErrorFrame(from: decoder))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        // The payload and the discriminator share one keyed container: JSONEncoder merges repeated requests for a
        // keyed container at the same level into one object.
        let kind: Kind
        switch self {
        case .hello(let payload): kind = .hello; try payload.encode(to: encoder)
        case .helloAck(let payload): kind = .helloAck; try payload.encode(to: encoder)
        case .request(let payload): kind = .request; try payload.encode(to: encoder)
        case .progress(let payload): kind = .progress; try payload.encode(to: encoder)
        case .result(let payload): kind = .result; try payload.encode(to: encoder)
        case .error(let payload): kind = .error; try payload.encode(to: encoder)
        }
        var container = encoder.container(keyedBy: TypeKey.self)
        try container.encode(kind, forKey: .type)
    }
}

/// The IPC protocol version, sent in `hello`. Separate from `whole/v1` and from the app version.
public enum IPCProtocol {
    /// Longest request id the app accepts, in UTF-8 bytes. Keeps room in a frame for an error that echoes it.
    public static let maxRequestIDBytes = 256
    public static let version = 1
}
