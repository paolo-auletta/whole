import Dispatch
import Foundation
import Synchronization
import WholeKit

/// The read-only filesystem boundary for doctor. Implementations must not create directories or repair links.
public protocol DoctorFileSystem: Sendable {
    func kind(at path: String) throws -> DoctorFileKind
    func children(at path: String) throws -> [String]
    func resolvingSymlinks(_ path: String) -> String
}

public enum DoctorFileKind: Sendable, Equatable {
    case missing, directory, symlink, other
}

public struct LocalDoctorFileSystem: DoctorFileSystem {
    public init() {}

    public func kind(at path: String) throws -> DoctorFileKind {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: path)
            switch attributes[.type] as? FileAttributeType {
            case .typeDirectory: return .directory
            case .typeSymbolicLink: return .symlink
            default: return .other
            }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return .missing
        }
    }

    public func children(at path: String) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: path)
    }

    public func resolvingSymlinks(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }
}

/// A single, bounded read on an owned queue. Neither LaunchServices nor filesystem calls block the cooperative pool.
enum DoctorInstallation {
    private static let inspectionQueue = DispatchQueue(label: "dev.whole.cli.doctor.installation", qos: .utility)
    static let reinstall = "Run `make install` or re-run Whole's installer."

    static func read(
        context: CLIContext, on queue: DispatchQueue = inspectionQueue
    ) async -> [DoctorCheck] {
        await withCheckedContinuation { continuation in
            let pending = Mutex<CheckedContinuation<[DoctorCheck], Never>?>(continuation)
            let finish: @Sendable ([DoctorCheck]) -> Void = { checks in
                let waiter = pending.withLock { state in
                    let waiter = state
                    state = nil
                    return waiter
                }
                waiter?.resume(returning: checks)
            }
            // A symlink can lead to a stalled volume. Return a useful report even then; a late result is discarded.
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                finish([DoctorCheck("skills", .unknown, "Skill inspection timed out.", fix: reinstall)])
            }
            queue.async {
                guard pending.withLock({ $0 != nil }) else { return }
                finish(inspect(context: context))
            }
        }
    }

    static func inspect(context: CLIContext) -> [DoctorCheck] {
        let files = context.doctorFileSystem
        let root: String
        let names: [String]
        do {
            // `make install` links the Release app's skills, whatever build this CLI belongs to: a Debug CLI checks
            // the same links, against the installed Release app.
            root = try context.locateApp(.release).appendingPathComponent("Contents/Resources/Skills").path
            names = try files.children(at: root).filter { name in
                try files.kind(at: root + "/" + name) == .directory
            }.sorted()
        } catch {
            // A sentence, never the error's debug description (type names, user-info dictionaries).
            let reason = (error as? WholeError)?.message ?? error.localizedDescription
            return [
                DoctorCheck(
                    "skills", .unknown, "Couldn't locate or read the installed Whole app's skills: \(reason)",
                    fix: (error as? WholeError)?.hint ?? reinstall)
            ]
        }
        guard !names.isEmpty else {
            return [DoctorCheck("skills", .warning, "The app bundle ships no skill folders.", fix: reinstall)]
        }
        guard let home = context.homeDirectory else {
            return [
                DoctorCheck(
                    "skills", .unknown, "Couldn't find your home directory.",
                    fix: "Run `whole doctor` from your own account.")
            ]
        }
        var checks: [DoctorCheck] = []
        // Match scripts/install.sh's defaults. SKILL_DIRS overrides are intentionally not inferred.
        // Agents that share a folder share its checks, named after the first one that's set up.
        var checked: Set<String> = []
        for configured in AgentSkills.Agent.allCases where !checked.contains(configured.skills) {
            let agent = configured == .claudeCode ? "claude" : configured.rawValue
            let agentHome = configured.home
            let skillDirectory = configured.skills
            do {
                let kind = try files.kind(at: home + "/" + agentHome)
                guard kind != .missing else { continue }
                let resolvedHome = files.resolvingSymlinks(home + "/" + agentHome)
                guard try files.kind(at: resolvedHome) == .directory else { continue }
            } catch {
                checks.append(
                    DoctorCheck("skills-\(agent)", .unknown, "Couldn't inspect ~/\(agentHome).", fix: reinstall))
                continue
            }
            checked.insert(skillDirectory)
            for name in names {
                let id = "skill-\(agent)-\(name)"
                let link = home + "/" + skillDirectory + "/" + name
                let target = root + "/" + name
                let shown = "~/\(skillDirectory)/\(name)"
                do {
                    switch try files.kind(at: link) {
                    case .missing:
                        checks.append(DoctorCheck(id, .warning, "\(shown) is missing.", fix: reinstall))
                    case .symlink:
                        if files.resolvingSymlinks(link) == files.resolvingSymlinks(target) {
                            checks.append(DoctorCheck(id, .ok, "\(shown) links to the app's \(name) skill."))
                        } else {
                            checks.append(
                                DoctorCheck(
                                    id, .warning, "\(shown) points elsewhere.",
                                    fix: "Keep the link, or move it aside yourself before running `make install`."))
                        }
                    case .directory, .other:
                        checks.append(
                            DoctorCheck(
                                id, .warning, "\(shown) already exists and isn't Whole's symlink.",
                                fix: "Keep your skill, or move it aside yourself before re-running Whole's installer."))
                    }
                } catch {
                    checks.append(DoctorCheck(id, .unknown, "Couldn't inspect \(shown).", fix: reinstall))
                }
            }
        }
        if checks.isEmpty {
            checks.append(
                DoctorCheck(
                    "skills", .ok, "\(names.count) shipped skills; no agent set up here to link into."))
        }
        return checks
    }
}
