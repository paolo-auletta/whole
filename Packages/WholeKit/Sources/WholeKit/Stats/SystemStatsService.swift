/// Answers `sys.stats` over IPC (`whole sys stats`). Read-only, and the reply has no paths.
public struct SystemStatsService: IPCHandler {
    public static let method = "sys.stats"

    private let sampler: SystemStatsSampler

    public init(sampler: SystemStatsSampler) {
        self.sampler = sampler
    }

    public func respond(to method: String, params: JSONValue) async -> IPCReply {
        guard method == Self.method else { return .unsupported(method) }
        do {
            return .data(try WholeJSON.value(of: await sampler.sample()))
        } catch {
            return .failure(WholeError(.internal, "Couldn't encode the system stats: \(error)"))
        }
    }
}
