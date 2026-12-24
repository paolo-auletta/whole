public struct CleanLogService: IPCHandler {
    public static let method = "clean.log"
    private let log: OperationsLog
    public init(flavor: Flavor) { log = OperationsLog(flavor: flavor) }

    public init(log: OperationsLog) { self.log = log }

    public static func validPlanID(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 256 && !value.unicodeScalars.contains { $0.value < 32 || $0.value == 127 }
    }

    public func respond(to method: String, params: JSONValue) async -> IPCReply {
        guard method == Self.method else { return .unsupported(method) }
        guard case .object(let fields) = params else {
            return .failure(WholeError(.usage, "Expected clean log parameters."))
        }
        var planID: String?
        if let value = fields["plan"] {
            guard case .string(let id) = value, Self.validPlanID(id) else {
                return .failure(
                    WholeError(.usage, "--plan must be a nonempty id of at most 256 bytes without controls."))
            }
            planID = id
        }
        do {
            let snapshot = try await log.snapshot(planID: planID)
            return .data(try WholeJSON.value(of: snapshot))
        } catch let error as WholeError {
            return .failure(error)
        } catch {
            return .failure(WholeError(.internal, "Couldn't encode the operations log."))
        }
    }
}
