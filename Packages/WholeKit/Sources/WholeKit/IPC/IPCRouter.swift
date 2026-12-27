/// The app's one `IPCHandler`: hands each request to the handler registered for its method, and answers
/// `unsupported-method` for anything else. Each handler still checks its own method.
public struct IPCRouter: IPCHandler {
    private let routes: [String: any IPCHandler]
    private let onRequest: @Sendable (String) -> Void

    /// One handler per method. A method listed twice keeps the last handler. `onRequest` gets the name of each request
    /// that has one, never its params.
    public init(
        _ routes: [(method: String, handler: any IPCHandler)],
        onRequest: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.onRequest = onRequest
        self.routes = Dictionary(routes.map { ($0.method, $0.handler) }, uniquingKeysWith: { _, last in last })
    }

    public var methods: Set<String> { Set(routes.keys) }

    public func respond(to method: String, params: JSONValue) async -> IPCReply {
        await respond(to: method, params: params, progress: .ignored)
    }

    public func respond(to method: String, params: JSONValue, progress: IPCProgress) async -> IPCReply {
        guard let handler = routes[method] else { return .unsupported(method) }
        onRequest(method)
        return await handler.respond(to: method, params: params, progress: progress)
    }
}
