import Foundation

/// Where a path may be named. Only the name of a top-level item in Downloads may cross IPC, in a live plan (#36):
/// anything deeper, or below another protected root, shows the closest folder that may. Logs and results name neither.
struct CleanPrivacy: Sendable {
    private let home: String
    private let downloads: String
    private let derivedData: String
    private let folders: Set<String>
    private let containers: Set<String>
    private let suffixes: [String]

    init(home: String) {
        let roots = ProtectedRoots.standard(home: home)
        self.home = home
        derivedData = DeletionPolicy.key(home + "/Library/Developer/Xcode/DerivedData/")
        downloads = DeletionPolicy.key(home + "/Downloads")
        folders = Set(roots.folders.map(DeletionPolicy.key))
        containers = Set(roots.containersOf.map(DeletionPolicy.key))
        suffixes = roots.nameSuffixes.map(DeletionPolicy.key)
    }

    static func shown(_ path: String, home: String) -> (path: String, redacted: Bool) {
        CleanPrivacy(home: home).shown(path)
    }

    func shown(_ path: String) -> (path: String, redacted: Bool) {
        guard let (root, below) = split(path) else { return (path, false) }
        guard DeletionPolicy.key(root) == downloads, let item = below.first else { return (root, !below.isEmpty) }
        return (root + "/" + item, below.count > 1)
    }

    /// Whether it names something below a protected root. A path outside home is one Whole knows nothing about.
    func isPrivate(_ path: String) -> Bool {
        guard path.hasPrefix("/") else { return false }  // Not a path, such as a simulator's id.
        guard path.hasPrefix(home + "/") else { return true }
        // Legacy records may predate project-name redaction. Include nested products and alternate spellings.
        let key = DeletionPolicy.key(path)
        if key.hasPrefix(derivedData), let name = key.dropFirst(derivedData.count).split(separator: "/").first,
            CleanTemplate.Placeholder.derivedDataProject.matches(String(name))
        {
            return true
        }
        return split(path).map { !$0.below.isEmpty } ?? false
    }

    /// The outermost protected root at or above a path in the home folder, and the names below it.
    private func split(_ path: String) -> (root: String, below: ArraySlice<Substring>)? {
        var root = home
        var parent = DeletionPolicy.key(home)
        var rest = path.dropFirst(home.count).split(separator: "/")[...]
        while let name = rest.popFirst() {
            root += "/" + name
            let key = DeletionPolicy.key(root)
            if folders.contains(key) || containers.contains(parent)
                || suffixes.contains(where: DeletionPolicy.key(String(name)).hasSuffix)
            {
                return (root, rest)
            }
            parent = key
        }
        return nil
    }
}

/// One object on disk and every rule that matched it. Stays in the app: it holds full paths and contents.
struct CleanObject: Sendable {
    struct Block: Sendable, Equatable {
        let reason: CleanPlanItem.Reason
        var app: String?

        init(_ reason: CleanPlanItem.Reason, app: String? = nil) {
            self.reason = reason
            self.app = app
        }

        init(match block: CleanBlock) {
            switch block {
            case .appRunning(let app): self.init(.appRunning, app: app)
            case .processUnknown(let app): self.init(.processUnknown, app: app)
            case .runningInside: self.init(.appRunning)
            case .tooRecent: self.init(.tooRecent)
            case .keptNewest: self.init(.keptNewest)
            case .ageUnknown, .versionUnknown: self.init(.guardUnknown)
            }
        }

        /// Which of several to show: the user's own choice, then what the user can act on.
        static let order: [CleanPlanItem.Reason] = [
            .dismissed, .appRunning, .processUnknown, .ownerUnknown, .guardUnknown, .tooRecent, .keptNewest,
            .otherVolume, .refused, .incomplete, .tooLarge, .trashUnavailable, .containsKept,
        ]
    }

    /// The one it's attributed to first: the strictest, then in catalog order. A run repeats every rule's guards.
    private(set) var rules: [CleanRule]
    let candidate: CleanCandidate
    /// Folded, for comparisons.
    let key: String
    var tier: CleanRule.Tier
    var blocks: [Block]
    var size: DeletionExamination?
    /// A complete snapshot, taken for every Review directory that could be executed.
    var contents: [DeletionItem.ContentsEntry]? { size?.contents }

    init(_ candidate: CleanCandidate, rule: CleanRule) {
        rules = [rule]
        self.candidate = candidate
        key = DeletionPolicy.key(candidate.path)
        tier = rule.tier
        blocks = candidate.blocks.map(Block.init(match:))
    }

    /// The same object matched again: the stricter tier and every block win.
    mutating func join(_ other: CleanObject) {
        rules = other.tier == .review && tier == .safe ? other.rules + rules : rules + other.rules
        if other.tier == .review { tier = .review }
        blocks += other.blocks
    }

    var rule: CleanRule { rules[0] }
    /// Project names are private even for Safe build output outside protected roots.
    var privateRecord: Bool {
        rules.contains { rule in
            rule.privateNames || rule.paths.contains { $0.placeholders.contains(.derivedDataProject) }
        }
    }
    var isDirectory: Bool { candidate.kind == .directory }
    var bytes: DeletionExamination.Bytes? { size?.total }
    /// The block to show. Nil for an eligible object.
    var block: Block? { Block.order.lazy.compactMap { r in blocks.first { $0.reason == r } }.first ?? blocks.first }

    mutating func block(_ reason: CleanPlanItem.Reason) { blocks.append(Block(reason)) }

    /// What the chokepoint takes. A Review item never counts as regenerating there: that flag would let a directory's
    /// contents change after the snapshot.
    func deletionItem(planID: String?, itemID: String? = nil) -> DeletionItem {
        var item = DeletionItem(
            path: candidate.path, device: candidate.device, inode: candidate.inode,
            modifiedSeconds: candidate.modifiedSeconds, modifiedNanoseconds: candidate.modifiedNanoseconds,
            kind: candidate.kind, regenerates: tier == .safe, estimatedBytes: bytes?.reclaimable,
            disposal: tier == .safe ? .permanently : .trash, contents: contents, planID: planID, rule: rule.id,
            itemID: itemID, privateLabel: privateRecord ? rule.name + " item" : nil)
        if let size { item.entryLimit = size.entryLimit }
        if isDirectory && !item.isFrozen { item.cacheStamp = size?.cacheStamp }
        return item
    }

    /// The paths of the folders this is in, folded, closest first.
    static func ancestors(of key: String) -> some Sequence<String> {
        sequence(
            state: key,
            next: { key -> String? in
                guard let slash = key.lastIndex(of: "/"), slash != key.startIndex else { return nil }
                key = String(key[..<slash])
                return key
            })
    }
}

extension CleanPlanItem.Group {
    init(_ group: CleanRule.Group) { self.init(id: group.id, name: group.name, symbol: group.symbol) }
}

extension CleanPlanItem.Tier {
    init(_ tier: CleanRule.Tier) { self = tier == .safe ? .safe : .review }
}

extension CleanPlanItem.Disposal {
    init(_ disposal: CleanRule.Disposal) {
        self =
            switch disposal {
            case .delete: .delete
            case .trash: .trash
            case .reportOnly: .reportOnly
            }
    }
}

extension CleanPlanItem {
    init(
        rule: CleanRule, target: CleanTarget, tier: CleanRule.Tier, disposal: Disposal,
        bytes: DeletionExamination.Bytes?, authorization: Authorization, reason: Reason?
    ) {
        id = ""
        self.target = target
        description = rule.name
        group = Group(rule.group)
        self.rule = rule.id
        source = .rule
        self.tier = Tier(tier)
        regenerates = rule.regenerates
        self.disposal = disposal
        explanation = Explanation(
            why: rule.explanation.why, afterRemoval: rule.explanation.afterRemoval, unknown: rule.explanation.unknown,
            whyNotActing: rule.explanation.whyNotActing, guidance: rule.explanation.guidance,
            commands: rule.explanation.commands)
        selected = reason == nil
        self.authorization = authorization
        self.reason = reason
        nested = []
        reclaimableBytes = bytes?.reclaimable
        apparentBytes = bytes?.apparent
    }

    init(_ object: CleanObject, home: String, ticked: Bool) {
        let shown = CleanPrivacy.shown(object.candidate.path, home: home)
        let block = object.block
        let candidate = object.candidate
        self.init(
            rule: object.rule,
            target: .file(
                .init(
                    path: shown.path, pathRedacted: shown.redacted, device: candidate.device, inode: candidate.inode,
                    kind: candidate.kind.rawValue, modifiedSeconds: candidate.modifiedSeconds,
                    modifiedNanoseconds: candidate.modifiedNanoseconds)),
            tier: object.tier, disposal: object.tier == .safe ? .delete : .trash, bytes: object.bytes,
            authorization: block != nil ? .none : object.tier == .safe ? .automatic : .approval,
            reason: block?.reason ?? (ticked ? nil : .notTicked))
        reasonApp = block?.app
        modifiedAt = object.size?.newest ?? candidate.modifiedAt
    }
}

extension CleanCandidate {
    fileprivate var modifiedAt: Date { Date(timeIntervalSince1970: TimeInterval(modifiedSeconds)) }
}
