import Darwin
import Foundation

/// The complete allowlist. Delete candidates must come from the recorded plan, never a fresh scan.
public enum OwningToolCommand: Sendable {
    case listSimulators
    case deleteSimulators(udids: [UUID], planID: String? = nil, rule: String? = nil)
}

public struct OwningToolRun: Sendable {
    /// Captured JSON for a successful read-only list; nil on failure or a deletion command.
    public let output: Data?
    public let result: DeletionRun
}

/// The read-only lists planning may ask for. With `OwningToolCommand`, every argument list Whole can spawn.
enum OwningToolList: CaseIterable {
    case devices, runtimes

    var arguments: [String] {
        switch self {
        case .devices: ["list", "devices", "-j"]
        case .runtimes: ["runtime", "list", "-j"]
        }
    }
}

enum OwningToolReading: Sendable, Equatable {
    case data(Data)
    /// No such file: a Mac without Xcode's simulator support.
    case missing
    /// Refused by the path check, failed, timed out or wrote too much.
    case failed
}

struct OwningToolConfiguration: Sendable {
    static let simctl =
        "/Library/Developer/PrivateFrameworks/CoreSimulator.framework/Versions/A/Resources/bin/simctl"

    let path: String?
    let validate: @Sendable (String) -> Bool
    let timeout: Duration
    let limit: Int
    let slot = ChildProcess.Slot()

    init() {
        path = Self.simctl
        validate = { Self.validatePath($0) }
        timeout = .seconds(15)
        limit = 4 * 1024 * 1024
    }

    #if DEBUG
        init(
            testPath: String? = nil, timeout: Duration = .seconds(2), limit: Int = 65536,
            validate: @escaping @Sendable (String) -> Bool = { OwningToolConfiguration.validatePath($0) }
        ) {
            path = testPath
            self.validate = validate
            self.timeout = timeout
            self.limit = limit
        }
    #endif

    /// Walk from the root without following a symlink at any component.
    static func validatePath(
        _ path: String,
        inspect: (String) -> stat? = { path in
            var info = stat()
            return lstat(path, &info) == 0 ? info : nil
        }
    ) -> Bool {
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { return false }
        // Empty components (`//`, a trailing slash) are refused, so the validated spelling is the spawned one.
        let components = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
        guard !components.contains(""), !components.contains("."), !components.contains(".."),
            let root = inspect("/"), root.st_uid == 0,
            root.st_mode & 0o022 == 0, root.st_mode & S_IFMT == S_IFDIR
        else { return false }
        var current = ""
        for (index, component) in components.enumerated() {
            current += "/" + component
            guard let info = inspect(current), info.st_uid == 0,
                info.st_mode & 0o022 == 0,
                info.st_mode & S_IFMT == (index == components.count - 1 ? S_IFREG : S_IFDIR)
            else { return false }
        }
        return !components.isEmpty
    }

    enum Output {
        /// `notStarted`: no child was created (no pipe, no spawn or no slot), so nothing was requested.
        case data(Data), unavailable, notStarted, failed, interrupted
    }

    func run(_ arguments: [String], lock: DeletionFD? = nil) -> Output {
        guard let path, validate(path) else { return .unavailable }
        guard
            let result = ChildProcess.outputResult(
                path, arguments, timeout: timeout, limit: limit, slot: slot,
                environment: ["PATH=/usr/bin:/bin", "LANG=C", "LC_ALL=C"], retaining: lock,
                discardStderr: OwningToolList.allCases.contains { $0.arguments == arguments })
        else { return .notStarted }
        switch result {
        case .exited(0, let data): return .data(data)
        case .exited: return .failed
        case .interrupted: return .interrupted
        }
    }
}

extension DeletionWorker {
    /// A read-only list for planning: the same tool and path checks, without the log entry of `runOwningTool`,
    /// since planning writes nothing.
    func planningList(_ list: OwningToolList, tool: OwningToolConfiguration) -> OwningToolReading {
        guard let path = tool.path else { return .failed }
        var info = stat()
        if lstat(path, &info) != 0, errno == ENOENT { return .missing }
        guard case .data(let data) = tool.run(list.arguments) else { return .failed }
        return .data(data)
    }

    /// A Mac that never had the tool has no simulators. Nil when the list is unknown.
    func simulatorList(tool: OwningToolConfiguration) -> Data? {
        switch planningList(.devices, tool: tool) {
        case .data(let data): data
        case .missing: Data(#"{"devices":{}}"#.utf8)
        case .failed: nil
        }
    }

    func runOwningTool(_ command: OwningToolCommand, tool: OwningToolConfiguration) -> OwningToolRun {
        let ids: [UUID]
        let plan: String?
        let rule: String?
        let listing: Bool
        switch command {
        case .listSimulators:
            ids = []
            plan = nil
            rule = nil
            listing = true
        case .deleteSimulators(let candidates, let planID, let provenance):
            var seen = Set<UUID>()
            ids = candidates.filter { seen.insert($0).inserted }
            plan = planID
            rule = provenance
            listing = false
        }
        let paths = listing ? ["simulator:list"] : ids.map { "simulator:" + $0.uuidString }
        func value(_ path: String, _ outcome: DeletionResult.Outcome) -> DeletionResult {
            var result = DeletionResult(path: path, outcome: outcome, deletedBytes: 0, trashedBytes: 0)
            result.planID = plan
            result.rule = rule
            return result
        }
        let unavailable = "operations log unavailable"
        func stopped() -> OwningToolRun {
            OwningToolRun(
                output: nil,
                result: DeletionRun(
                    items: paths.map { value($0, .skipped(unavailable)) }, freeSpaceChange: nil, logError: unavailable))
        }
        guard configuredHome != nil else { return stopped() }
        let runID = UUID().uuidString
        do {
            try log?.append(
                .init(recordedAt: Date(), runID: runID, itemCount: paths.count, kind: "start", planID: plan))
        } catch { return stopped() }
        var lock: DeletionFD?
        var lockFailure: String?
        if !listing && live && !ids.isEmpty {
            do { lock = try owningToolLock() } catch DeletionFailure.skip(let reason) {
                lockFailure = reason
            } catch { lockFailure = "staging unavailable" }
            if lock == nil && lockFailure == nil { lockFailure = "staging unavailable" }
        }
        defer { withExtendedLifetime(lock) {} }
        var results: [DeletionResult] = []
        var logError: String?
        var output: Data?
        for (index, path) in paths.enumerated() {
            guard logError == nil else {
                results.append(value(path, .skipped(unavailable)))
                continue
            }
            // Refuse oversized provenance before any spawn, as disposal does for its worst-case log entry.
            let preflight = try? WholeJSON.makeEncoder().encode(
                OperationsLogEntry.item(
                    value(path, .conflict(String(repeating: "\"", count: 256))), runID: runID))
            guard let preflight, preflight.count + 1 <= OperationsLogWriter.entryLimit else {
                results.append(value(path, .skipped(unavailable)))
                logError = unavailable
                continue
            }
            let outcome: DeletionResult.Outcome
            if !listing && !live {
                outcome = .skipped("dry run")
            } else if tool.path == nil {
                outcome = listing ? .failed("owning tool unavailable") : .skipped("owning tool unavailable")
            } else if let toolPath = tool.path, !tool.validate(toolPath) {
                outcome = listing ? .failed("simulator tool unavailable") : .skipped("simulator tool unavailable")
            } else if listing {
                switch tool.run(["list", "devices", "-j"]) {
                case .data(let data):
                    if (try? JSONDecoder().decode(SimulatorList.self, from: data)) != nil {
                        output = data
                        outcome = .skipped("read only")
                    } else {
                        outcome = .failed("simulator list invalid")
                    }
                case .unavailable: outcome = .failed("simulator tool unavailable")
                case .notStarted, .failed, .interrupted: outcome = .failed("simulator list failed")
                }
            } else if let lockFailure {
                outcome = .skipped(lockFailure)
            } else if case .data(let data) = tool.run(["list", "devices", "-j"], lock: lock),
                let devices = try? JSONDecoder().decode(SimulatorList.self, from: data)
            {
                let matches = devices.devices.values.flatMap { $0 }.filter { $0.udid == ids[index] }
                if matches.isEmpty {
                    outcome = .skipped("already absent")
                } else if matches.count != 1 || matches[0].isAvailable == nil {
                    outcome = .skipped("simulator state unknown")
                } else if matches[0].isAvailable == true {
                    outcome = .skipped("simulator became available")
                } else {
                    let deletion = tool.run(["delete", ids[index].uuidString], lock: lock)
                    switch deletion {
                    case .data: outcome = .deleted
                    case .unavailable: outcome = .skipped("simulator tool unavailable")
                    case .notStarted: outcome = .skipped("simulator delete did not start")
                    case .failed, .interrupted:
                        if case .data(let data) = tool.run(["list", "devices", "-j"], lock: lock),
                            let after = try? JSONDecoder().decode(SimulatorList.self, from: data)
                        {
                            if !after.devices.values.flatMap({ $0 }).contains(where: { $0.udid == ids[index] }) {
                                outcome = .deleted
                            } else if case .interrupted = deletion {
                                outcome = .conflict("simulator delete may still be in progress")
                            } else {
                                outcome = .failed("simulator delete failed")
                            }
                        } else {
                            outcome = .conflict("simulator delete outcome unknown")
                        }
                    }
                }
            } else {
                outcome = .skipped("simulator list unavailable or invalid")
            }
            let result = value(path, outcome)
            results.append(result)
            do { try log?.append(.item(result, runID: runID)) } catch { logError = unavailable }
        }
        var run = DeletionRun(items: results, freeSpaceChange: nil, logError: logError)
        if logError == nil {
            do { try log?.append(.summary(run, runID: runID)) } catch { run.logError = unavailable }
        }
        return OwningToolRun(output: output, result: run)
    }
}

/// The one decoder for `simctl list devices -j`, shared by planning (#40) and the pre-delete checks.
struct SimulatorList: Decodable {
    struct Device: Decodable {
        let udid: UUID
        let isAvailable: Bool?
        /// Nil when simctl doesn't report it, or not as a plain byte count. It never fails the list.
        let dataPathSize: UInt64?

        enum CodingKeys: CodingKey { case udid, isAvailable, dataPathSize }
        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            udid = try values.decode(UUID.self, forKey: .udid)
            isAvailable = try values.decodeIfPresent(Bool.self, forKey: .isAvailable)
            dataPathSize = try? values.decodeIfPresent(UInt64.self, forKey: .dataPathSize)
        }
    }
    let devices: [String: [Device]]
}

/// `simctl runtime list -j`: one entry per installed runtime, by identifier. Its paths are never decoded.
struct SimulatorRuntimeList: Decodable {
    private struct Runtime: Decodable {
        let identifier: String
        /// Nil when simctl doesn't report it, or not as a plain byte count. It never fails the list.
        let sizeBytes: UInt64?

        enum CodingKeys: CodingKey { case identifier, sizeBytes }
        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            identifier = try values.decode(String.self, forKey: .identifier)
            sizeBytes = try? values.decodeIfPresent(UInt64.self, forKey: .sizeBytes)
        }
    }

    let sizes: [UInt64?]

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let runtimes = try container.decode([String: Runtime].self)
        guard runtimes.allSatisfy({ $0.key == $0.value.identifier }) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Mismatched runtime identifier")
        }
        sizes = runtimes.values.map(\.sizeBytes)
    }
}
