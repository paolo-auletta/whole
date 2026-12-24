/// Selecting rows by dragging over them, as in Photos: what the first row turns to, every row up to the pointer turns
/// to, and going back gives the others what they had.
public struct SweepSelection: Sendable, Equatable {
    /// Each row's state before the drag.
    private let before: [Bool]
    private let start: Int
    /// What the first row turned to.
    public let value: Bool

    /// Nil when there's no row there.
    public init?(_ rows: [Bool], from start: Int) {
        guard rows.indices.contains(start) else { return nil }
        before = rows
        self.start = start
        value = !rows[start]
    }

    fileprivate func range(to index: Int) -> ClosedRange<Int> {
        let end = min(max(index, 0), before.count - 1)
        return min(start, end)...max(start, end)
    }

    /// Every row's state with the pointer on row `index`, held to the list.
    public func rows(to index: Int) -> [Bool] {
        let swept = range(to: index)
        return before.indices.map { swept.contains($0) ? value : before[$0] }
    }
}

/// A folded row may be partly selected on the other surface. Preserve its individual items on retreat.
public struct ItemSweep: Sendable {
    private let groups: [Set<String>]
    private let before: Set<String>
    private let sweep: SweepSelection

    public init?(_ groups: [Set<String>], excluded: Set<String>, from start: Int) {
        guard let sweep = SweepSelection(groups.map { excluded.isDisjoint(with: $0) }, from: start) else { return nil }
        self.groups = groups
        before = excluded
        self.sweep = sweep
    }

    public func excluded(to index: Int) -> Set<String> {
        var result = before
        for group in groups[sweep.range(to: index)] {
            if sweep.value { result.subtract(group) } else { result.formUnion(group) }
        }
        return result
    }
}
