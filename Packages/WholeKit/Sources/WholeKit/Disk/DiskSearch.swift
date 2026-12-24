import Foundation

/// Shared by the page search fields. Short tokens are literal. Longer ones also accept a
/// transposition or a compact abbreviation, so "xocde" and "drvd" find Xcode and DerivedData.
public struct SearchTerms: Sendable {
    private let words: [[UInt8]]
    private static let locale = Locale(identifier: "en_US_POSIX")
    public init(_ text: String) {
        words = Self.fold(text).split(whereSeparator: \.isWhitespace).map { Array($0.utf8) }
    }
    public var isEmpty: Bool { words.isEmpty }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: locale)
    }
    public func matches(_ text: String) -> Bool { rank(text) != nil }

    fileprivate func rank(_ text: String) -> Int? {
        var text = text
        return text.withUTF8 { rank($0) }
    }

    /// Score while comparing so a common one-letter search doesn't allocate and fold millions of filenames.
    fileprivate func rank(_ raw: UnsafeBufferPointer<UInt8>) -> Int? {
        if raw.contains(where: { $0 >= 128 }) {
            var folded = Self.fold(String(decoding: raw, as: UTF8.self))
            return folded.withUTF8 { matchWords($0, fuzzy: false) }
        }
        return matchWords(raw, fuzzy: true)
    }

    private func matchWords(_ text: UnsafeBufferPointer<UInt8>, fuzzy: Bool) -> Int? {
        func lower(_ i: Int) -> UInt8 {
            let b = text[i]
            return b >= 65 && b <= 90 ? b + 32 : b
        }
        // Exact name, prefix, substring, then abbreviation or adjacent transposition.
        func score(_ word: [UInt8]) -> Int? {
            guard word.count <= text.count else { return nil }
            var abbreviation = false
            for start in 0...(text.count - word.count) where lower(start) == word[0] {
                var j = 1
                while j < word.count && lower(start + j) == word[j] { j += 1 }
                if j == word.count { return start > 0 ? 2 : (word.count == text.count ? 0 : 1) }
                guard fuzzy, !abbreviation, word.count >= 3 else { continue }
                if word.count >= 4, j + 1 < word.count, lower(start + j) == word[j + 1],
                    lower(start + j + 1) == word[j],
                    ((j + 2)..<word.count).allSatisfy({ lower(start + $0) == word[$0] })
                {
                    abbreviation = true
                    continue
                }
                let end = min(text.count, start + word.count + min(6, word.count))
                for i in (start + j)..<end where lower(i) == word[j] {
                    j += 1
                    if j == word.count { abbreviation = true; break }
                }
            }
            return abbreviation ? 3 : nil
        }
        var rank = 0
        for word in words {
            guard let part = score(word) else { return nil }
            rank = max(rank, part)
        }
        return rank
    }
}

/// A worker's UI-only filename index. Compress independent blocks while the scan is already reading
/// the names. No second walk, per-file String storage, snapshot format change or IPC output.
struct DiskFileNames: Sendable, Equatable {
    // A worker appends one folder at a time. Remember its ID once per block so opening a
    // folder doesn't decompress every filename on the volume.
    private struct Block: Sendable, Equatable {
        let data: Data
        let parents: [UInt32]
    }
    /// The size kept for another hard link to a file whose bytes are already in some folder's total.
    static let countedElsewhere = UInt64.max
    private var blocks: [Block] = []
    private var parents: [UInt32] = []
    private var tail: [UInt8] = []

    mutating func append(parent: Int, bytes: UInt64, name: UnsafePointer<CChar>) {
        if parents.last != UInt32(parent) { parents.append(UInt32(parent)) }
        withUnsafeBytes(of: UInt32(parent)) { tail.append(contentsOf: $0) }
        withUnsafeBytes(of: bytes) { tail.append(contentsOf: $0) }
        tail.append(contentsOf: UnsafeRawBufferPointer(start: name, count: strlen(name) + 1))
        if tail.count >= 256 * 1024, let data = try? (Data(tail) as NSData).compressed(using: .lz4) {
            blocks.append(Block(data: data as Data, parents: parents))
            parents = []
            tail.removeAll(keepingCapacity: true)
        }
    }

    /// Which of `folders` have a name in here, without decompressing any.
    func folders(among folders: Set<Int>) -> Set<Int> {
        var found: Set<Int> = []
        func look(_ ids: [UInt32]) {
            for id in ids where folders.contains(Int(id)) { found.insert(Int(id)) }
        }
        for block in blocks { look(block.parents) }
        look(parents)
        return found
    }

    func visit(in folder: Int? = nil, _ body: (Int, UInt64, UnsafeBufferPointer<UInt8>) -> Void) throws {
        func read(_ buffer: UnsafeRawBufferPointer) {
            var offset = 0
            let raw = buffer.bindMemory(to: UInt8.self)
            while offset + 12 < buffer.count {
                let parent = buffer.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
                let size = buffer.loadUnaligned(fromByteOffset: offset + 4, as: UInt64.self)
                offset += 12
                guard let end = raw[offset...].firstIndex(of: 0) else { return }
                if folder == nil || folder == Int(parent) {
                    body(Int(parent), size, .init(rebasing: raw[offset..<end]))
                }
                offset = end + 1
            }
        }
        for block in blocks {
            try Task.checkCancellation()
            if let folder, !block.parents.contains(UInt32(folder)) { continue }
            let data = try (block.data as NSData).decompressed(using: .lz4) as Data
            data.withUnsafeBytes(read)
        }
        if let folder, !parents.contains(UInt32(folder)) { return }
        tail.withUnsafeBytes(read)
    }
}

#if DEBUG
    extension DiskScanResult {
        /// Sample names for the Gallery's synthetic scan. Sizes are part of the existing folder totals.
        public mutating func setExampleFiles(_ files: [(folder: String, name: String, bytes: UInt64)]) {
            var names = DiskFileNames()
            for file in files {
                guard let parent = tree.folders.firstIndex(where: { $0.name == file.folder }) else { continue }
                file.name.withCString { names.append(parent: parent, bytes: file.bytes, name: $0) }
            }
            fileNames = [names]
        }
    }
#endif

public struct DiskFilter: Hashable, Sendable {
    public let category: DiskCategory?
    public let text: String
    public init(category: DiskCategory?, text: String) {
        self.category = category
        self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    public var active: Bool { category != nil || !text.isEmpty }
}

public struct DiskSearchResults: Sendable {
    public struct Hit: Sendable {
        public let name: String
        public let parent: String
        public let bytes: UInt64?
        public let mix: DiskCategoryTotals
        /// Another hard link to a file counted where the scan first found it. Its bytes are 0, as in its folder's total.
        public let isExtraLink: Bool
        /// Files below a folder; nil for a file, when only one category is counted, or when it couldn't be listed.
        public let files: Int?
        /// Whether browsing it shows anything: a subfolder, or files whose names are known.
        public let opens: Bool
        /// Everything below it was read.
        public let isReadable: Bool
        public let isProtected: Bool
        fileprivate let folder: Int?
        public var isFolder: Bool { folder != nil }
        public var path: String { parent + (parent.hasSuffix("/") ? "" : "/") + name }
    }
    public let hits: [Hit]
    public let total: Int
    public let largestBytes: UInt64
    /// A saved scan has sizes and counts, but no individual filenames.
    public let unnamedFiles: Int
    public let unnamedBytes: UInt64
    public let unnamedMix: DiskCategoryTotals

    fileprivate init(
        hits: [Hit], total: Int, unnamedFiles: Int = 0, unnamedBytes: UInt64 = 0, unnamedCategory: DiskCategory? = nil
    ) {
        unnamedMix = unnamedCategory.map { DiskCategoryTotals($0, unnamedBytes) } ?? DiskCategoryTotals()
        self.hits = hits
        self.total = total
        self.unnamedFiles = unnamedFiles
        self.unnamedBytes = unnamedBytes
        largestBytes = max(unnamedBytes, hits.compactMap(\.bytes).max() ?? 0)
    }
}

extension DiskBrowser {
    /// Search names in the original snapshot, independent of the current folder and visible row limit.
    /// A mixed folder qualifies when it contains space in the category, even if its own files are unrelated.
    @concurrent public func results(for filter: DiskFilter, limit: Int = 4096) async throws -> DiskSearchResults {
        let terms = SearchTerms(filter.text)
        guard !terms.isEmpty, limit > 0 else { return .init(hits: [], total: 0) }
        return try matches(terms: terms, category: filter.category, parent: nil, limit: limit)
    }

    /// The column beside a search lists direct children, regardless of the search words.
    /// Use the original scan throughout: category projections renumber folders and omit the filename index.
    @concurrent public func contents(
        of hit: DiskSearchResults.Hit, category: DiskCategory?, limit: Int = 4096
    ) async throws -> DiskSearchResults? {
        guard let index = hit.folder, result.tree.folders.indices.contains(index),
            result.tree.path(of: index).utf8.elementsEqual(hit.path.utf8), limit > 0
        else { return nil }
        let folder = result.tree.folders[index]
        guard !folder.isProtected, !folder.listingFailed else { return nil }
        return try matches(terms: nil, category: category, parent: index, limit: limit)
    }

    private func matches(
        terms: SearchTerms?, category: DiskCategory?, parent container: Int?, limit: Int
    ) throws -> DiskSearchResults {
        let source = result.tree.folders
        struct Candidate {
            let name: String
            let parent: Int
            let bytes: UInt64?
            let folder: Int?
            let rank: Int
            let isExtraLink: Bool

            static func before(_ a: Self, _ b: Self) -> Bool {
                if a.rank != b.rank { return a.rank < b.rank }
                let left = a.bytes ?? 0, right = b.bytes ?? 0
                if left != right { return left > right }
                if a.name != b.name { return a.name < b.name }
                return a.parent < b.parent
            }
        }
        var best: [Candidate] = []
        var total = 0
        var cutoff: Candidate?
        func collect(
            _ name: @autoclosure () -> String, _ parent: Int, _ bytes: UInt64?, folder: Int?, rank: Int,
            isExtraLink: Bool = false
        ) {
            total += 1
            if let cutoff, rank > cutoff.rank || (rank == cutoff.rank && (bytes ?? 0) < (cutoff.bytes ?? 0)) { return }
            let candidate = Candidate(
                name: name(), parent: parent, bytes: bytes, folder: folder, rank: rank, isExtraLink: isExtraLink)
            best.append(candidate)
            // Bound temporary storage without dropping exact hits found late in a broad search.
            if best.count / 2 >= limit {
                best.sort(by: Candidate.before)
                best.removeLast(best.count - limit)
                cutoff = best.last
            }
        }
        func consider(_ i: Int) {
            let folder = source[i]
            guard let parent = folder.parent, let rank = terms == nil ? 0 : terms?.rank(folder.name) else { return }
            let bytes = category.map { categories.totals(of: i)[$0] } ?? folder.allocatedBytes
            if let category, bytes == 0, categories.category(of: i) != category { return }
            collect(folder.name, parent, folder.listingFailed ? nil : bytes, folder: i, rank: rank)
        }
        if let container {
            for (offset, i) in source[container].children.enumerated() {
                if offset & 4095 == 0 { try Task.checkCancellation() }
                consider(i)
            }
        } else {
            for i in source.indices.dropFirst() {
                if i & 4095 == 0 { try Task.checkCancellation() }
                consider(i)
            }
        }
        var unnamed = (allocatedBytes: UInt64(0), files: 0)
        let includeFiles = container.map { category == nil || categories.category(of: $0) == category } ?? true
        if includeFiles {
            if let container { unnamed = result.tree.filesHere(at: container) }
            for worker in result.fileNames ?? [] {
                try Task.checkCancellation()
                try worker.visit(in: container) { parent, bytes, raw in
                    guard !source[parent].isProtected,
                        category == nil || categories.category(of: parent) == category,
                        let rank = terms == nil ? 0 : terms?.rank(raw)
                    else { return }
                    let extra = bytes == DiskFileNames.countedElsewhere
                    collect(
                        String(decoding: raw, as: UTF8.self), parent, extra ? 0 : bytes, folder: nil, rank: rank,
                        isExtraLink: extra)
                    // What no name accounts for stays: the folder itself, or a file whose name couldn't be kept.
                    if container != nil, !extra {
                        unnamed.allocatedBytes -= min(bytes, unnamed.allocatedBytes)
                        unnamed.files -= min(1, unnamed.files)
                    }
                }
            }
        }
        try Task.checkCancellation()
        best.sort(by: Candidate.before)
        let commonPath = container.map { result.tree.path(of: $0) }
        let shown = Set(best.prefix(limit).compactMap(\.folder))
        let named = (result.fileNames ?? []).reduce(into: Set<Int>()) { $0.formUnion($1.folders(among: shown)) }
        let hits = best.prefix(limit).map { item in
            let mix: DiskCategoryTotals
            if let folder = item.folder, category == nil {
                mix = categories.totals(of: folder)
            } else {
                mix = DiskCategoryTotals(category ?? categories.category(of: item.parent), item.bytes ?? 0)
            }
            let node = item.folder.map { source[$0] }
            return DiskSearchResults.Hit(
                name: item.name, parent: commonPath ?? result.tree.path(of: item.parent),
                bytes: item.bytes, mix: mix, isExtraLink: item.isExtraLink,
                files: category == nil && item.bytes != nil ? node?.files : nil,
                opens: item.folder.map { hasContents($0, named: named, in: category) } ?? false,
                isReadable: item.folder.map { complete[$0] } ?? true, isProtected: node?.isProtected ?? false,
                folder: item.folder)
        }
        return .init(
            hits: hits, total: total, unnamedFiles: unnamed.files, unnamedBytes: unnamed.allocatedBytes,
            unnamedCategory: container.map { categories.category(of: $0) })
    }

    /// Without it, a folder of files this scan has no names for opened on a count and nothing to do.
    private func hasContents(_ index: Int, named: Set<Int>, in category: DiskCategory?) -> Bool {
        let folder = result.tree.folders[index]
        guard !folder.isProtected, !folder.listingFailed else { return false }
        func belongs(_ i: Int) -> Bool { category == nil || categories.category(of: i) == category }
        if folder.children.contains(where: { i in
            belongs(i) || category.map { categories.totals(of: i)[$0] > 0 } ?? false
        }) {
            return true
        }
        return named.contains(index) && belongs(index)
    }

    /// Category browsing keeps the path to each hit and only the relevant bytes of mixed ancestors.
    @concurrent public func filtered(by category: DiskCategory) async throws -> DiskBrowser {
        let source = result.tree.folders
        var keep = [Bool](repeating: false, count: source.count)
        keep[0] = true
        for i in source.indices {
            if i & 4095 == 0 { try Task.checkCancellation() }
            if categories.category(of: i) == category { keep[i] = true }
        }
        var indices = [Int](repeating: 0, count: source.count)
        for i in source.indices.reversed() where keep[i] {
            if let parent = source[i].parent { keep[parent] = true }
        }
        var nodes: [DiskFolder] = []
        for i in source.indices where keep[i] {
            if i & 4095 == 0 { try Task.checkCancellation() }
            var node = source[i]
            let own = categories.category(of: i) == category ? result.tree.filesHere(at: i) : (0, 0)
            node.allocatedBytes = own.0
            node.files = own.1
            node.clonedFiles = 0
            node.children = []
            node.parent = node.parent.map { indices[$0] }
            indices[i] = nodes.count
            nodes.append(node)
        }
        for i in nodes.indices.dropFirst().reversed() {
            if i & 4095 == 0 { try Task.checkCancellation() }
            let parent = nodes[i].parent!
            nodes[parent].children.append(i)
            nodes[parent].allocatedBytes += nodes[i].allocatedBytes
            nodes[parent].files += nodes[i].files
        }
        try Task.checkCancellation()
        let projected = DiskScanResult(
            root: result.root, tree: DiskTree(folders: nodes), folders: nodes.count,
            scannedAt: result.scannedAt, duration: result.duration)
        var browser = DiskBrowser(result: projected, rowLimit: 500, home: home)
        // Skip a chain of containing folders, leaving its full path on the breadcrumb.
        var center = 0
        while nodes[center].children.count == 1, let child = nodes[center].children.first,
            !nodes[child].children.isEmpty, nodes[center].allocatedBytes == nodes[child].allocatedBytes,
            nodes[center].files == nodes[child].files
        {
            center = child
        }
        if center != 0 { browser.open(descendant: center) }
        return browser
    }
}
