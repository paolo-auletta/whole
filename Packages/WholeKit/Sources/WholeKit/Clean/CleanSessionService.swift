import Foundation

/// `clean.session.list`, `.show`, `.dismiss` and `.restoreDismissed`, over the sessions of the app's one
/// `CleanPlanService`. Nothing here scans, plans, ticks, approves or removes anything.
///
/// Over IPC the origin is always `cli`, and any field that isn't expected is refused. The public functions are the
/// app's own, with `app`.
public struct CleanSessionService: IPCHandler {
    public static let listMethod = "clean.session.list"
    public static let showMethod = "clean.session.show"
    public static let dismissMethod = "clean.session.dismiss"
    public static let restoreMethod = "clean.session.restoreDismissed"
    public static let methods = [listMethod, showMethod, dismissMethod, restoreMethod]

    private let plans: CleanPlanService

    public init(plans: CleanPlanService) { self.plans = plans }

    public func respond(to method: String, params: JSONValue) async -> IPCReply {
        do {
            switch method {
            case Self.listMethod:
                guard params == .object([:]) else { throw WholeError(.usage, "Expected no parameters.") }
                return .data(try WholeJSON.value(of: await list()))
            case Self.showMethod:
                let fields = try CleanPlanService.fields(params, ["sessionId"])
                return .data(try WholeJSON.value(of: await detail(Self.sessionID(fields))))
            case Self.dismissMethod, Self.restoreMethod:
                let fields = try CleanPlanService.fields(params, ["sessionId", "items"])
                let (id, items) = (try Self.sessionID(fields), try Self.items(fields))
                let detail =
                    method == Self.dismissMethod
                    ? try await dismiss(items, in: id, origin: .cli)
                    : try await restoreDismissed(items, in: id, origin: .cli)
                return .data(try WholeJSON.value(of: detail))
            default: return .unsupported(method)
            }
        } catch let error as WholeError {
            return .failure(error)
        } catch {
            // Without its text, which could hold a path.
            return .failure(WholeError(.internal, "Couldn't answer the cleaning session request."))
        }
    }

    /// Recent sessions, the last used first. The Debug fixture's are never in it.
    public func list() async throws -> CleanSessionList {
        guard let sessions = plans.sessions else { throw CleanSessions.unavailable }
        return try await sessions.store.list()
    }

    public func detail(_ id: String) async throws -> CleanSessionDetail {
        try await plans.sessions(of: id).detail(id)
    }

    /// Keeps these items of a session, in every plan of it from now on and in a run that's already going.
    public func dismiss(_ items: [String], in id: String) async throws -> CleanSessionDetail {
        try await dismiss(items, in: id, origin: .app)
    }

    /// Stops keeping them. It ticks and approves nothing.
    public func restoreDismissed(_ items: [String], in id: String) async throws -> CleanSessionDetail {
        try await restoreDismissed(items, in: id, origin: .app)
    }

    private func dismiss(_ items: [String], in id: String, origin: CleanRunOrigin) async throws
        -> CleanSessionDetail
    {
        try await plans.sessions(of: id).dismiss(items, in: id, origin: origin)
    }

    private func restoreDismissed(_ items: [String], in id: String, origin: CleanRunOrigin) async throws
        -> CleanSessionDetail
    {
        try await plans.sessions(of: id).restoreDismissed(items, in: id, origin: origin)
    }

    // MARK: - Parameters

    private static func sessionID(_ fields: [String: JSONValue]) throws(WholeError) -> String {
        guard case .string(let id)? = fields["sessionId"] else {
            throw WholeError(.usage, "sessionId must be a session's id.")
        }
        try CleanSessionStorage.validateSessionID(id)
        return id
    }

    private static func items(_ fields: [String: JSONValue]) throws(WholeError) -> [String] {
        let usage = WholeError(.usage, "items must be a nonempty list of item ids.")
        guard case .array(let values)? = fields["items"], !values.isEmpty else { throw usage }
        var ids: [String] = []
        for value in values {
            // The error for an unknown id repeats it, so only something like an id gets that far.
            guard case .string(let id) = value, isItemID(id) else { throw usage }
            ids.append(id)
        }
        return ids
    }

    /// `CleanFrozenPlan`'s own: eight characters of the plan's id, a dash and a number.
    private static func isItemID(_ id: String) -> Bool {
        let parts = id.split(separator: "-", omittingEmptySubsequences: false)
        return parts.count == 2 && parts[0].utf8.count == 8
            && parts[0].utf8.allSatisfy { (48...57).contains($0) || (97...122).contains($0) }
            && (1...9).contains(parts[1].utf8.count) && parts[1].utf8.allSatisfy { (48...57).contains($0) }
    }
}
