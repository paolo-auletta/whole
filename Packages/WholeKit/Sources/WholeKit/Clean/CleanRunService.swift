import Foundation

/// `clean.safe` and `clean.apply`: run a live plan of the app's one `CleanPlanService` with the app's one `CleanEngine`.
///
/// The method is the command and the origin is always `cli`: a request can only name a plan and shrink its selection.
/// Any other field is refused, so an invented approval is an error and never just ignored. The run goes in the
/// request's task, so a client that goes away stops it after the current item. There's no deadline here, since a run
/// is never abandoned: each item's guards have their own, and the client decides how long it waits.
public struct CleanRunService: IPCHandler {
    public static let safeMethod = "clean.safe"
    public static let applyMethod = "clean.apply"
    public static let methods = [safeMethod, applyMethod]

    private let plans: CleanPlanService
    private let engine: CleanEngine

    public init(plans: CleanPlanService, engine: CleanEngine) {
        self.plans = plans
        self.engine = engine
    }

    public func respond(to method: String, params: JSONValue) async -> IPCReply {
        await respond(to: method, params: params, progress: .ignored)
    }

    public func respond(to method: String, params: JSONValue, progress: IPCProgress) async -> IPCReply {
        let command: CleanRunCommand
        switch method {
        case Self.safeMethod: command = .safe
        case Self.applyMethod: command = .apply
        default: return .unsupported(method)
        }
        do {
            let request = try Self.request(params, command)
            let owner = try await plans.owner(of: request.planID)
            var engine = engine
            #if DEBUG
                // A made-up home's plan never reaches the real engine, its log or its gates. The plan's own store still
                // makes it single-use, so each run can have its own.
                if owner.isFixture { engine = CleanPlanFixture.engine(for: owner.plans) }
            #endif
            let result = try await engine.run(request, of: owner.plans, origin: .cli) { value in
                if let data = try? WholeJSON.value(of: value) { progress.report(data) }
            }
            return .data(try WholeJSON.value(of: result))
        } catch let error as WholeError {
            return .failure(error)
        } catch is CancellationError {
            // Only a client that stayed reads this: Whole is quitting.
            return .failure(WholeError(.internal, "Whole is quitting, so nothing was run."))
        } catch {
            // Without its text, which could hold a path.
            return .failure(WholeError(.internal, "Couldn't answer the cleaning request."))
        }
    }

    private static func request(
        _ params: JSONValue, _ command: CleanRunCommand
    ) throws(WholeError) -> CleanRunRequest {
        let fields = try CleanPlanService.fields(params, ["planId", "only", "exclude"])
        return CleanRunRequest(
            planID: try CleanPlanService.planID(fields), command: command, only: try ids(fields, "only"),
            exclude: try ids(fields, "exclude") ?? [])
    }

    /// Nil when absent. An empty `only` is a selection of nothing, not the whole plan.
    private static func ids(_ fields: [String: JSONValue], _ name: String) throws(WholeError) -> Set<String>? {
        guard let value = fields[name] else { return nil }
        guard case .array(let values) = value else { throw WholeError(.usage, "\(name) must be a list of item ids.") }
        var ids: Set<String> = []
        for value in values {
            guard case .string(let id) = value else {
                throw WholeError(.usage, "\(name) must be a list of item ids.")
            }
            ids.insert(id)
        }
        return ids
    }
}
