/// Where Quick Clean's one list is open. The popover and the Disk page share the list, its ticks and its run, so what's
/// done in one happens in the other, but each opens and closes on its own: the list ends only with the last of them.
public struct CleanPlaces: Sendable, Equatable {
    public enum Place: Sendable, Hashable {
        case popover, page
    }

    /// What a place has to ask for as it opens.
    public enum Need: Sendable, Equatable {
        /// It joins what's there.
        case nothing
        case start
        case again
    }

    public private(set) var open: Set<Place>
    /// Each place's visit, which ends when it closes or leaves view (`leftView`): a press of **Clean** in one counts only
    /// in that visit (`CleanPress`), even if the place comes back or the other keeps the list.
    private var visits: [Place: UInt64] = [:]

    public init(_ open: Set<Place> = []) { self.open = open }

    public mutating func open(_ place: Place, _ state: CleanReviewState) -> Need {
        switch state {
        case .closed:
            for other in open where other != place { endVisit(other) }
            open = [place]
            return .start
        case .loading, .ready(_, expired: false), .running:
            open.insert(place)
            return .nothing
        case .ready, .failed:
            open.insert(place)
            return .again
        case .finished:
            // The other one's result was there to be read, and this is another list.
            for other in open where other != place { endVisit(other) }
            open = [place]
            return .again
        }
    }

    /// Whether the list goes too: nobody has it open. A run is never left halfway, so it closes nothing.
    public mutating func close(_ place: Place, _ state: CleanReviewState) -> Bool {
        if case .running = state { return false }
        guard open.remove(place) != nil else { return false }
        endVisit(place)
        return open.isEmpty
    }

    /// The list is gone, whoever ended it.
    public mutating func ended() {
        for place in open { endVisit(place) }
        open = []
    }

    /// `place` is out of view (another page or tab), though its list stays open: its visit ends.
    public mutating func leftView(_ place: Place) {
        if open.contains(place) { endVisit(place) }
    }

    private mutating func endVisit(_ place: Place) { visits[place, default: 0] &+= 1 }

    /// The visit `place` is in.
    public func visit(_ place: Place) -> UInt64 { visits[place] ?? 0 }
}
