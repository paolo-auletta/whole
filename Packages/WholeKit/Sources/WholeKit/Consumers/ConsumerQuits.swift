/// A drawer row's quit, as its note says it (docs/design/README.md, "Consumers drawer").
public enum ConsumerQuitState: Sendable, Equatable {
    case quitting, quit, stillRunning
    /// The request went out and Whole couldn't tell what came of it (`requestSent`, or an outcome it doesn't know).
    case asked
    case refused, notQuit

    public init(_ outcome: QuitOutcome) {
        switch outcome {
        case .terminated: self = .quit
        case .stillRunning: self = .stillRunning
        case .requestSent, .unknown: self = .asked
        case .refused: self = .refused
        case .targetChanged, .expired, .cancelled: self = .notQuit
        }
    }

    /// The row's note, and what VoiceOver announces after the app's name.
    public var note: String {
        switch self {
        case .quitting: "quitting…"
        case .quit: "quit"
        case .stillRunning: "still running"
        case .asked: "asked to quit"
        case .refused: "refused"
        case .notQuit: "not quit"
        }
    }

    /// No Quit while it's under way or done; the others may be asked again.
    public var isFinal: Bool { self == .quitting || self == .quit }
}

/// The drawer's quits, each bound to the launch it was asked of (`QuitLaunch`), never to its row alone: a row's id is
/// its bundle, which stays the same when the app quits and opens again, so a relaunched app must neither show an
/// outcome that was the last launch's nor lose its Quit to one. Pure state: the drawer's model holds one.
public struct ConsumerQuits: Sendable, Equatable {
    private struct Entry: Sendable, Equatable {
        var launch: QuitLaunch
        var state: ConsumerQuitState
    }

    private var entries: [String: Entry] = [:]

    public init() {}

    /// The outcome to show on `row`: only one asked of the launch the row names now.
    public func state(of row: Consumer) -> ConsumerQuitState? {
        guard let entry = entries[row.id], let launch = row.launch, launch == entry.launch else { return nil }
        return entry.state
    }

    /// Whether `row` offers Quit: it names a launch, and no quit of that launch is under way or done.
    public func offersQuit(_ row: Consumer) -> Bool {
        row.quittable && !(state(of: row)?.isFinal ?? false)
    }

    /// Starts a quit of `row` as it is now, for the launch the user's Quit was shown for: that launch's target, marked
    /// `quitting`. Nil (nothing starts) when the row offers no Quit, or names another launch now.
    public mutating func begin(_ row: Consumer, launch: QuitLaunch) -> QuitTarget? {
        guard offersQuit(row), let target = row.target, target.launch == launch else { return nil }
        entries[row.id] = Entry(launch: launch, state: .quitting)
        return target
    }

    /// A quit's outcome, for the row and the launch it was asked of. It's kept only while the row's entry is still that
    /// launch's: a result that comes after the row was dropped, or after it moved to another launch (and maybe a quit
    /// of that one began), is ignored. True when it was kept.
    @discardableResult
    public mutating func finish(_ rowID: String, launch: QuitLaunch, outcome: QuitOutcome) -> Bool {
        guard entries[rowID]?.launch == launch else { return false }
        entries[rowID]?.state = ConsumerQuitState(outcome)
        return true
    }

    /// `finish(_:launch:outcome:)`, and what VoiceOver announces for it (`TextEdit: quit`), from the rows shown now.
    /// Nil, so nothing is announced, unless the outcome was kept and its row, as shown now, still names that launch: a
    /// result that comes after a reading showed the app relaunched (or dropped its row, or left it with no launch) is
    /// never spoken over what's on screen.
    public mutating func finish(
        _ rowID: String, launch: QuitLaunch, outcome: QuitOutcome, shown rows: [Consumer]
    ) -> String? {
        guard finish(rowID, launch: launch, outcome: outcome),
            let row = rows.first(where: { $0.id == rowID }), row.launch == launch
        else { return nil }
        return "\(row.name): \(ConsumerQuitState(outcome).note)"
    }

    /// The rows shown now. An outcome stays while its row does, unless the row names another launch now. A row naming
    /// no launch for now (its process couldn't be read, or another copy runs) keeps it, shown again only if that same
    /// launch comes back.
    public mutating func keep(_ rows: [Consumer]) {
        let byID = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        entries = entries.filter { id, entry in
            guard let row = byID[id] else { return false }
            return row.launch == nil || row.launch == entry.launch
        }
    }
}

/// Whether a row's Quit shows under the pointer, bound to the launch the pointer arrived on. When the row's app changes
/// launch under the pointer (it quit, opened again, and a reading came), Quit hides, and comes back only when the
/// pointer leaves the row and comes back: a click meant for the app that was there never goes to the one that replaced
/// it.
public struct QuitHover: Sendable, Equatable {
    /// The launch the pointer arrived on, while it's over the row.
    public private(set) var armed: QuitLaunch?

    public init() {}

    /// The pointer entered (`inside`) or left the row, which names `launch` now.
    public mutating func pointer(inside: Bool, launch: QuitLaunch?) {
        armed = inside ? launch : nil
    }

    /// Whether Quit shows for a row that names `launch` now.
    public func shows(_ launch: QuitLaunch?) -> Bool {
        launch != nil && armed == launch
    }
}
