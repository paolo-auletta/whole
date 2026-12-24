import Foundation

/// `clean.receipt.list` and `.show`: what past runs did, from the running flavor's own `CleanReceiptStore`.
///
/// Read-only. A request can only name a receipt: there's no way to pass a path, a flavor or an origin, and any field
/// that isn't expected is refused.
public struct CleanReceiptService: IPCHandler {
    public static let listMethod = "clean.receipt.list"
    public static let showMethod = "clean.receipt.show"
    public static let methods = [listMethod, showMethod]

    private let store: CleanReceiptStore

    public init(flavor: Flavor) { self.init(store: CleanReceiptStore(flavor: flavor)) }

    init(store: CleanReceiptStore) { self.store = store }

    public func respond(to method: String, params: JSONValue) async -> IPCReply {
        do {
            switch method {
            case Self.listMethod:
                guard params == .object([:]) else { throw WholeError(.usage, "Expected no parameters.") }
                return .data(try WholeJSON.value(of: await store.recent()))
            case Self.showMethod:
                let fields = try CleanPlanService.fields(params, ["receiptId"])
                guard case .string(let id)? = fields["receiptId"] else {
                    throw WholeError(.usage, "receiptId must be a receipt's id.")
                }
                // Before the storage is touched. The error doesn't repeat the text, which could be a path.
                try CleanReceiptStorage.validate(id)
                return .data(try WholeJSON.value(of: await store.receipt(id)))
            default: return .unsupported(method)
            }
        } catch let error as WholeError {
            return .failure(error)
        } catch {
            // Without its text, which could hold a path.
            return .failure(WholeError(.internal, "Couldn't answer the cleaning receipt request."))
        }
    }
}
