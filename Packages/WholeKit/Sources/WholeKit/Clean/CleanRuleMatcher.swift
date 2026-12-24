import Darwin
import Dispatch
import Foundation

/// Why a match can't be cleaned now. Any block keeps the item out of a selection.
public enum CleanBlock: Sendable, Equatable {
    /// With the guarded app's display name.
    case appRunning(String)
    case processUnknown(String)
    case runningInside
    case tooRecent, ageUnknown
    case keptNewest
    /// A version folder whose name Whole can't read.
    case versionUnknown
}

/// One object a rule matched, with the identity it was seen with. A candidate permits nothing by itself.
public struct CleanCandidate: Sendable, Equatable {
    public let rule: String
    public let path: String
    public let device: Int32
    public let inode: UInt64
    public let modifiedSeconds: Int64
    public let modifiedNanoseconds: Int64
    public let kind: DeletionItem.Kind
    /// For a later keep. Nil when the object changed while it was looked at.
    var created: CleanCreation?
    public internal(set) var blocks: [CleanBlock] = []
}

public enum CleanRuleMatch: Sendable, Equatable {
    /// `complete` is false when something at a template couldn't be read or was refused (a symlink, another volume).
    case items([CleanCandidate], complete: Bool)
    /// A `reportOnly` rule's total. Nil means unreadable, never zero. `count` is nil for a folder's total.
    case information(count: Int?, bytes: UInt64?)
}

/// A `reportOnly` rule's total. Nil bytes always have a reason.
struct CleanInformation: Sendable, Equatable {
    var count: Int?
    var bytes: UInt64?
    var reason: CleanPlanItem.SizeReason?
}

/// One rule's search, with the places it couldn't look at.
struct CleanRuleScan: Sendable {
    var candidates: [CleanCandidate] = []
    /// Where something may have been missed: a place that couldn't be read or was refused, or a whole template.
    /// Below the home folder, like any template.
    var gaps: [CleanTemplate] = []
    /// The search gave up at its candidate limit, so how much is missing is unknown.
    var stoppedEarly = false
    /// A `reportOnly` rule's total, instead of candidates.
    var information: CleanInformation?
}

/// Finds what a rule matches, read-only, through the chokepoint's no-follow walks and policy. It removes nothing and
/// decides no selection. Filesystem reads run on an owned queue.
public final class CleanRuleMatcher: Sendable {
    private let home: String?
    private let sources: CleanProcessCheck.Sources
    private let now: @Sendable () -> Date
    private let simulators: @Sendable () async -> Data?
    private let runtimes: @Sendable () async -> OwningToolReading
    /// Blocking: whether anything exists at a path, without following a link. Nil when that can't be told.
    private let exists: @Sendable (String) -> Bool?
    private let candidateLimit: Int
    private let queue = DispatchQueue(label: "dev.whole.clean.match", qos: .utility)

    /// `chokepoint` runs the allowlisted simulator lists.
    public init(sources: CleanProcessCheck.Sources, chokepoint: DeletionChokepoint) {
        home = userHomeDirectory()
        self.sources = sources
        now = { Date() }
        simulators = { await chokepoint.simulatorList() }
        runtimes = { await chokepoint.simulatorRuntimes() }
        exists = { path in
            var info = stat()
            if lstat(path, &info) == 0 { return true }
            return errno == ENOENT || errno == ENOTDIR ? false : nil
        }
        candidateLimit = Self.defaultCandidateLimit
    }

    /// Far above any rule's item budget. Reaching it means the search isn't finding what the rule describes.
    static let defaultCandidateLimit = 10_000

    #if DEBUG
        /// Internal and absent from Release. Tests own the fake home.
        init(
            testHome: String?, sources: CleanProcessCheck.Sources, now: @escaping @Sendable () -> Date = { Date() },
            candidateLimit: Int = CleanRuleMatcher.defaultCandidateLimit,
            simulators: @escaping @Sendable () async -> Data? = { nil },
            runtimes: @escaping @Sendable () async -> OwningToolReading = { .failed },
            exists: @escaping @Sendable (String) -> Bool? = { _ in nil }
        ) {
            self.runtimes = runtimes
            self.exists = exists
            self.candidateLimit = candidateLimit
            home = testHome
            self.sources = sources
            self.now = now
            self.simulators = simulators
        }
    #endif

    func planningSources() -> CleanProcessCheck.Sources { sources.forPlanning() }

    public func matches(of rule: CleanRule) async -> CleanRuleMatch {
        let scan = await scan(rule)
        if let information = scan.information {
            return .information(count: information.count, bytes: information.bytes)
        }
        return .items(scan.candidates, complete: scan.gaps.isEmpty)
    }

    /// A cancelled task stops the search at its next entry. Its result is then incomplete.
    func scan(_ rule: CleanRule, planning: CleanProcessCheck.Sources? = nil) async -> CleanRuleScan {
        switch rule.source {
        case .unavailableSimulators:
            return .init(information: Self.unavailableSimulators(await simulators()))
        case .simulatorRuntimes: return .init(information: Self.simulatorRuntimes(await runtimes()))
        case .docker:
            let paths = Self.dockerPaths + (home.map { home in Self.dockerHomePaths.map { home + "/" + $0 } } ?? [])
            let exists = exists
            let absent = await queue.stoppable { _ in paths.allSatisfy { exists($0) == false } }
            return .init(information: .init(reason: absent ? .notFound : .notMeasured))
        case .folderTotal, .trashTotal:
            let template = rule.source == .trashTotal ? Self.trash : rule.paths.first
            guard let home, let template else { return .init(information: .init(reason: .readFailed)) }
            let bytes = await queue.stoppable { Self.total(of: template, home: home, stop: $0) }
            return .init(information: .init(bytes: bytes, reason: bytes == nil ? .readFailed : nil))
        case .paths: break
        }
        guard let home else { return .init(gaps: rule.paths) }
        let now = now
        let limit = candidateLimit
        var scan = await queue.stoppable { Self.find(rule, home: home, now: now(), limit: limit, stop: $0) }
        guard !scan.candidates.isEmpty else { return scan }

        let blocks = await processBlocks(rule.guards.processes, rule, inside: nil, planning: planning)
        for index in scan.candidates.indices {
            scan.candidates[index].blocks += blocks
            scan.candidates[index].blocks += await processBlocks(
                [], rule, inside: scan.candidates[index].path, planning: planning)
        }
        return scan
    }

    // MARK: - Guards
    // A new guard goes here, so planning and the check right before each item both have it.

    /// These apps and, with `inside`, anything running from that item if the rule asks.
    func processBlocks(
        _ processes: [CleanRule.ProcessGuard], _ rule: CleanRule, inside path: String?, staged: String? = nil,
        planning: CleanProcessCheck.Sources? = nil
    ) async
        -> [CleanBlock]
    {
        guard let home else { return [.processUnknown(rule.name)] }
        let sources = planning ?? self.sources
        var blocks: [CleanBlock] = []
        for process in processes {
            let target = CleanProcessCheck.Target(
                bundleID: process.bundleID, executable: process.executable,
                singletonLock: process.singletonLock.map { home + $0.dropFirst() }, family: process.family)
            switch await CleanProcessCheck(target: target, sources: sources).check() {
            case .notRunning: break
            case .running: blocks.append(.appRunning(process.app))
            case .unknown: blocks.append(.processUnknown(process.app))
            }
        }
        if rule.guards.nothingRunningInside, let path {
            var target = CleanProcessCheck.Target(within: staged ?? path)
            if staged != nil { target.originalWithin = path }
            switch await CleanProcessCheck(target: target, sources: sources).check() {
            case .notRunning: break
            case .running: blocks.append(.runningInside)
            case .unknown: blocks.append(.processUnknown(rule.name))
            }
        }
        return blocks
    }

    /// The guards that need the disk, again for one match. Nil when both still allow it.
    func recheckFiles(_ rule: CleanRule, _ candidate: CleanCandidate) async -> CleanBlock? {
        let (days, keep) = (rule.guards.minimumAgeDays, rule.guards.keepNewest)
        guard days != nil || keep != nil else { return nil }
        guard let home else { return .ageUnknown }
        let now = now()
        return await queue.stoppable { stop in
            do {
                let root = try DeletionFS.home(home)
                let device = try DeletionFS.identity(root.raw).device
                let parts = try DeletionPolicy.relative(candidate.path, home: home)
                let folder = try DeletionFS.walk(root.raw, Array(parts.dropLast()), device: device)
                if let keep {
                    guard let version = DeviceSupportVersion(folder: parts.last!) else { return .versionUnknown }
                    var found: [DeviceSupportVersion] = []
                    for name in try DeletionFS.names(folder.raw) {
                        let identity = try DeletionFS.entry(folder.raw, name)
                        if identity.isFile { continue }
                        // As when planning: a hole in the list can't say which are the newest.
                        guard !stop.isSet, identity.isDirectory, identity.device == device else {
                            return .versionUnknown
                        }
                        if let version = DeviceSupportVersion(folder: name) { found.append(version) }
                    }
                    if Self.newest(keep, of: found).contains(version.numbers) { return .keptNewest }
                }
                return days.flatMap {
                    Self.ageBlock($0, parts.last!, in: folder, device: device, now: now, stop: stop)
                }
            } catch { return keep != nil ? .versionUnknown : .ageUnknown }
        }
    }

    /// A failed probe cannot establish that an ancestor is free of keeps.
    func folders(at paths: [String]) async -> [CleanKeptProbe] {
        guard !paths.isEmpty else { return [] }
        guard let home else { return [] }
        return await queue.stoppable { stop in
            guard let root = try? DeletionFS.home(home) else { return [] }
            var probes: [CleanKeptProbe] = []
            for path in paths {
                if stop.isSet { break }
                let parts = path.dropFirst(home.count).split(separator: "/").map(String.init)
                guard let name = parts.last,
                    let parent = try? DeletionFS.walk(root.raw, Array(parts.dropLast())),
                    let info = try? DeletionFS.info(parent.raw, name)
                else { continue }
                probes.append(CleanKeptProbe(path: path, info))
            }
            return probes
        }
    }

    private static func newest(_ count: Int, of versions: [DeviceSupportVersion]) -> Set<[Int]> {
        Set(Set(versions.map(\.numbers)).sorted { $1.lexicographicallyPrecedes($0) }.prefix(count))
    }

    private static func ageBlock(
        _ days: Int, _ name: String, in folder: DeletionFD, device: Int32, now: Date, stop: ReadStop
    ) -> CleanBlock? {
        var newest = Date.distantPast
        do {
            try visit(folder.raw, name, device: device, stop: stop) { info in
                newest = max(newest, Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec)))
            }
            return now.timeIntervalSince(newest) < Double(days) * 86_400 ? .tooRecent : nil
        } catch { return .ageUnknown }
    }

    // MARK: - Paths

    /// What stays the same for one rule's search.
    private struct Search {
        let rule: CleanRule
        let home: String
        let device: Int32
        let now: Date
        let limit: Int
        let stop: ReadStop

        /// The place `name` in `path`, and what the rule looks for below it.
        func gap(_ path: String, _ name: String, _ rest: ArraySlice<CleanTemplate.Component> = []) -> CleanTemplate {
            let parts = path.dropFirst(home.count).split(separator: "/").map {
                CleanTemplate.Component.literal(String($0))
            }
            return CleanTemplate(components: parts + [.literal(name)] + rest)
        }
    }

    private static func find(_ rule: CleanRule, home: String, now: Date, limit: Int, stop: ReadStop) -> CleanRuleScan {
        guard let root = try? DeletionFS.home(home), let device = try? DeletionFS.identity(root.raw).device else {
            return .init(gaps: rule.paths)
        }
        let search = Search(rule: rule, home: home, device: device, now: now, limit: limit, stop: stop)
        var scan = CleanRuleScan()
        for template in rule.paths {
            do { try expand(template.components[...], in: root, path: home, search, &scan) } catch {
                scan.gaps.append(template)
            }
        }
        // Anywhere the rule looks may hold more.
        if scan.stoppedEarly { scan.gaps = rule.paths }
        return scan
    }

    private static func expand(
        _ components: ArraySlice<CleanTemplate.Component>, in folder: DeletionFD, path: String, _ search: Search,
        _ scan: inout CleanRuleScan
    ) throws {
        guard let component = components.first else { return }
        let rest = components.dropFirst()
        let names: [String]
        switch component {
        case .literal(let name): names = [name]
        case .placeholder(.deviceSupportVersion) where rest.isEmpty:
            return try versions(in: folder, path: path, search, &scan)
        case .placeholder(let placeholder):
            names = try DeletionFS.names(folder.raw).filter(placeholder.matches).sorted()
        }
        for name in names {
            guard !search.stop.isSet, scan.candidates.count < search.limit else {
                scan.stoppedEarly = true
                return
            }
            do {
                if rest.isEmpty {
                    let identity = try DeletionFS.entry(folder.raw, name)
                    guard let candidate = try candidate(name, identity, in: folder, path: path, search) else {
                        scan.gaps.append(search.gap(path, name))
                        continue
                    }
                    scan.candidates.append(candidate)
                } else {
                    let next = try DeletionFS.walk(folder.raw, [name], device: search.device)
                    try expand(rest, in: next, path: path + "/" + name, search, &scan)
                }
            } catch DeletionFailure.system(_, ENOENT) {
                continue  // Not there, or gone since it was listed.
            } catch { scan.gaps.append(search.gap(path, name, rest)) }
        }
    }

    /// Keeps every folder of the newest versions, whatever the device model. A folder Whole can't read a version from
    /// is returned blocked, and never counts as one of the kept.
    private static func versions(
        in folder: DeletionFD, path: String, _ search: Search, _ scan: inout CleanRuleScan
    ) throws {
        var entries: [(candidate: CleanCandidate, version: DeviceSupportVersion?)] = []
        for name in try DeletionFS.names(folder.raw).sorted() {
            guard !search.stop.isSet, scan.candidates.count + entries.count < search.limit else {
                // Without the whole list, none is known to be old.
                scan.stoppedEarly = true
                return
            }
            // Any failure here throws: an incomplete listing can't say which versions are the newest.
            let identity = try DeletionFS.entry(folder.raw, name)
            guard identity.isDirectory else {
                if !identity.isFile { scan.gaps.append(search.gap(path, name)) }
                continue
            }
            guard let candidate = try candidate(name, identity, in: folder, path: path, search) else {
                scan.gaps.append(search.gap(path, name))
                continue
            }
            entries.append((candidate, DeviceSupportVersion(folder: name)))
        }
        let kept = newest(search.rule.guards.keepNewest ?? .max, of: entries.compactMap(\.version))
        for var entry in entries {
            if let version = entry.version {
                if kept.contains(version.numbers) { entry.candidate.blocks.append(.keptNewest) }
            } else {
                entry.candidate.blocks.append(.versionUnknown)
            }
            scan.candidates.append(entry.candidate)
        }
    }

    /// Nil when the object isn't what the rule describes or the policy refuses it.
    private static func candidate(
        _ name: String, _ identity: DeletionIdentity, in folder: DeletionFD, path: String, _ search: Search
    ) throws -> CleanCandidate? {
        let rule = search.rule
        let itemPath = path + "/" + name
        // A permanent deletion is always of a folder: every Safe template names one.
        guard identity.device == search.device, identity.isDirectory || (identity.isFile && rule.disposal == .trash)
        else {
            return nil
        }
        guard (try? DeletionPolicy.relative(itemPath, home: search.home)) != nil else { return nil }
        var candidate = CleanCandidate(
            rule: rule.id, path: itemPath, device: identity.device, inode: identity.inode,
            modifiedSeconds: identity.seconds, modifiedNanoseconds: identity.nanoseconds,
            kind: identity.isDirectory ? .directory : .file)
        let info = try DeletionFS.info(folder.raw, name)
        if DeletionIdentity(info).sameObject(identity) { candidate.created = CleanCreation(info) }
        if let days = rule.guards.minimumAgeDays,
            let block = ageBlock(
                days, name, in: folder, device: search.device, now: search.now, stop: search.stop)
        {
            candidate.blocks.append(block)
        }
        return candidate
    }

    /// The object and everything below it, never following a link or entering another volume. Entries removed
    /// meanwhile are skipped; anything else unreadable throws.
    private static func visit(
        _ parent: Int32, _ name: String, device: Int32, stop: ReadStop, _ body: (stat) -> Void
    ) throws {
        guard !stop.isSet else { throw DeletionFailure.skip("stopped") }
        var info = stat()
        guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            throw DeletionFailure.system("fstatat", errno)
        }
        guard info.st_dev == device else { throw DeletionFailure.skip("mount point") }
        body(info)
        guard info.st_mode & S_IFMT == S_IFDIR else { return }
        // Opening an iCloud-only folder would download it.
        guard info.st_flags & UInt32(SF_DATALESS) == 0 else { throw DeletionFailure.skip("not downloaded") }
        let directory = try DeletionFD(openat(parent, name, DeletionFS.directoryFlags))
        guard try DeletionFS.identity(directory.raw).sameObject(DeletionIdentity(info)) else {
            throw DeletionFailure.skip("directory changed")
        }
        for child in try DeletionFS.names(directory.raw) {
            do { try visit(directory.raw, child, device: device, stop: stop, body) } catch DeletionFailure.system(
                _, ENOENT)
            {}
        }
    }

    // MARK: - Information

    private static let trash = CleanTemplate(components: [.literal(".Trash")])

    /// Where Docker and what replaces it are usually installed. Only looked for, never opened or run: its command is
    /// rarely root-owned and may talk to another computer, so Whole can't ask it for a size (#48).
    static let dockerPaths = [
        "/Applications/Docker.app", "/Applications/OrbStack.app", "/usr/local/bin/docker", "/opt/homebrew/bin/docker",
    ]
    static let dockerHomePaths = [".docker/bin/docker", ".orbstack/bin/docker"]

    /// Allocated bytes, hard links once. A missing folder takes none; one that can't be read in full is nil.
    private static func total(of template: CleanTemplate, home: String, stop: ReadStop) -> UInt64? {
        let parts = template.components.compactMap { if case .literal(let name) = $0 { name } else { nil } }
        guard let name = parts.last, let root = try? DeletionFS.home(home),
            let device = try? DeletionFS.identity(root.raw).device
        else { return nil }
        var bytes: UInt64 = 0
        var links = Set<UInt64>()
        do {
            let parent = try DeletionFS.walk(root.raw, Array(parts.dropLast()), device: device)
            guard try DeletionFS.entry(parent.raw, name).isDirectory else { return nil }
            try visit(parent.raw, name, device: device, stop: stop) { info in
                if info.st_mode & S_IFMT != S_IFDIR, info.st_nlink > 1, !links.insert(info.st_ino).inserted { return }
                bytes += UInt64(max(info.st_blocks, 0)) * 512
            }
            return bytes
        } catch DeletionFailure.system(_, ENOENT) { return 0 } catch { return nil }
    }

    /// Counts only a list whose every device has one clear state. Sizes are simctl's own, all or none.
    private static func unavailableSimulators(_ output: Data?) -> CleanInformation {
        guard let output, let list = try? JSONDecoder().decode(SimulatorList.self, from: output) else {
            return .init(reason: .readFailed)
        }
        let devices = list.devices.values.flatMap { $0 }
        guard Set(devices.map(\.udid)).count == devices.count, devices.allSatisfy({ $0.isAvailable != nil }) else {
            return .init(reason: .readFailed)
        }
        return sum(devices.filter { $0.isAvailable == false }.map(\.dataPathSize))
    }

    /// None installed is said, not shown as 0 bytes.
    private static func simulatorRuntimes(_ reading: OwningToolReading) -> CleanInformation {
        switch reading {
        case .missing: return .init(reason: .toolMissing)
        case .failed: return .init(reason: .readFailed)
        case .data(let data):
            guard let list = try? JSONDecoder().decode(SimulatorRuntimeList.self, from: data) else {
                return .init(reason: .readFailed)
            }
            return list.sizes.isEmpty ? .init(count: 0, reason: .notFound) : sum(list.sizes)
        }
    }

    private static func sum(_ sizes: [UInt64?]) -> CleanInformation {
        var bytes: UInt64 = 0
        for size in sizes {
            guard let size, case (let sum, false) = bytes.addingReportingOverflow(size) else {
                return .init(count: sizes.count, reason: .notReported)
            }
            bytes = sum
        }
        return .init(count: sizes.count, bytes: bytes)
    }
}

extension DispatchQueue {
    /// Runs blocking `work` here, off the cooperative pool. Cancelling the task sets the stop it should check.
    func stoppable<Value: Sendable>(_ work: @escaping @Sendable (ReadStop) -> Value) async -> Value {
        let stop = ReadStop()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in async { continuation.resume(returning: work(stop)) } }
        } onCancel: {
            stop.set()
        }
    }
}
