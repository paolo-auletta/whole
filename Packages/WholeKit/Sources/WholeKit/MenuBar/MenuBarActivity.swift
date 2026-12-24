import Foundation

/// The menu bar's activities and acknowledgement state. No reads, timers or UI framework dependencies.
public struct MenuBarActivity: Sendable {
    public enum Kind: Int, CaseIterable, Sendable {
        case disk, speed, awake

        public var symbol: String {
            switch self {
            case .disk: "internaldrive"
            case .speed: "network"
            case .awake: "cup.and.heat.waves"
            }
        }

        public var name: String {
            switch self {
            case .disk: "Disk scan"
            case .speed: "Speed test"
            case .awake: "Keep awake"
            }
        }
    }

    public struct Chip: Equatable, Sendable {
        public let kind: Kind
        public let text: String
        public let symbols: [String]
        private let accessibilityValue: String
        /// A finished group shares one label, but each activity stays identifiable to VoiceOver.
        public private(set) var completed: [Kind] = []
        public var symbol: String { kind.symbol }
        public var accessibilityText: String {
            if !completed.isEmpty {
                return completed.map { "\($0.name), Done" }.joined(separator: ", ")
            }
            if kind == .speed {
                return
                    "\(kind.name), \(accessibilityValue.replacingOccurrences(of: "↓", with: "download").replacingOccurrences(of: "↑", with: "upload"))"
            }
            return "\(kind.name), \(accessibilityValue == "∞" ? "until stopped" : accessibilityValue)"
        }

        public init(kind: Kind, text: String, symbols: [String]? = nil, accessibilityValue: String? = nil) {
            self.kind = kind
            self.text = text
            self.symbols = symbols ?? [kind.symbol]
            self.accessibilityValue = accessibilityValue ?? text
            if text == "Done" { completed = [kind] }
        }

        public func styled(_ show: MenuBarActivitySettings.Show) -> Chip {
            if !completed.isEmpty { return finishing(completed, show: show) }
            switch show {
            case .iconAndValue: return self
            case .iconOnly: return Chip(kind: kind, text: "", accessibilityValue: accessibilityValue)
            case .valueOnly: return Chip(kind: kind, text: text, symbols: [], accessibilityValue: accessibilityValue)
            }
        }

        fileprivate func finishing(_ kinds: [Kind], show: MenuBarActivitySettings.Show) -> Chip {
            var icons = show == .valueOnly ? [] : kinds.map(\.symbol)
            if show == .iconOnly { icons.append("checkmark") }
            var group = Chip(kind: kind, text: show == .iconOnly ? "" : "Done", symbols: icons)
            group.completed = kinds
            return group
        }
    }

    public enum State: Equatable, Sendable {
        case inactive
        case running(String)
        case finished
    }

    private var states: [Kind: State] = [:]
    private var done: Set<Kind> = []
    private var speedText: String?
    private var speedShownAt: TimeInterval?
    public private(set) var popoverOpen = false
    public private(set) var diskVisible = false

    public init() {}

    /// Called at the event, so finishing on screen is acknowledged even if the user closes it immediately after.
    public mutating func update(_ kind: Kind, state: State, now: TimeInterval) {
        let previous = states[kind]
        if case .running = state {
            done.remove(kind)
        } else if state == .finished, case .running = previous {
            if !popoverOpen && !(kind == .disk && diskVisible) { done.insert(kind) }
        } else if state == .inactive {
            done.remove(kind)
        }
        states[kind] = state
        if kind == .speed {
            if case .running(let text) = state {
                if speedShownAt == nil || now - (speedShownAt ?? now) >= 1 {
                    speedText = text
                    speedShownAt = now
                }
            } else {
                speedText = nil
                speedShownAt = nil
            }
        }
    }

    /// `background`: a refresh the user didn't start. It shows nothing, and leaves an earlier scan's Done as it is.
    public mutating func updateDisk(
        phase: DiskAnalyzerSession.Phase, fraction: Double?, background: Bool = false, now: TimeInterval
    ) {
        guard !background else { return }
        let running = phase == .scanning || phase == .summarizing
        update(
            .disk, state: running ? .running(Self.percent(fraction)) : phase == .finished ? .finished : .inactive,
            now: now)
    }

    public mutating func updateSpeed(_ snapshot: SpeedTestCoordinator.Snapshot, now: TimeInterval) {
        let state: State
        if let progress = snapshot.progress {
            state = .running(Self.rates(progress))
        } else if snapshot.failure == nil && !snapshot.stopping && snapshot.last != nil {
            state = .finished
        } else {
            state = .inactive
        }
        update(.speed, state: state, now: now)
    }

    public mutating func updateAwake(_ snapshot: KeepAwakeCoordinator.Snapshot, at date: Date, now: TimeInterval) {
        let state: State
        if let session = snapshot.session {
            state = .running(Self.timeLeft(endsAt: session.endsAt, now: date))
        } else {
            state = snapshot.expired ? .finished : .inactive
        }
        update(.awake, state: state, now: now)
    }

    /// Existing clock ticks can deliver a final rate that arrived inside the one-second throttle window.
    public mutating func tick(now: TimeInterval) {
        if case .running = states[.speed], let state = states[.speed] {
            update(.speed, state: state, now: now)
        }
    }

    public mutating func setVisibility(popoverOpen: Bool, diskVisible: Bool) {
        self.popoverOpen = popoverOpen
        self.diskVisible = diskVisible
        if popoverOpen {
            done.removeAll()
        } else if diskVisible {
            done.remove(.disk)
        }
    }

    public var chips: [Chip] {
        return Kind.allCases.compactMap { kind in
            if done.contains(kind) { return Chip(kind: kind, text: "Done") }
            guard case .running(let text) = states[kind] else { return nil }
            return Chip(kind: kind, text: kind == .speed ? speedText ?? text : text)
        }
    }

    public func chips(settings: MenuBarActivitySettings) -> [Chip] {
        Self.style(chips, settings: settings)
    }

    public static func style(_ chips: [Chip], settings: MenuBarActivitySettings) -> [Chip] {
        guard settings.position != .hidden else { return [] }
        // Keep live readings together. A second finish adds its symbol before the same trailing Done.
        var result = chips.filter { $0.completed.isEmpty }.map { $0.styled(settings.show) }
        if let first = chips.first(where: { !$0.completed.isEmpty }) {
            result.append(first.finishing(chips.flatMap(\.completed), show: settings.show))
        }
        return result
    }

    /// Whether two styled rows draw the same image: in Value mode the activities behind Done can change without it.
    public static func looksSame(_ chips: [Chip], _ other: [Chip]) -> Bool {
        chips.elementsEqual(other) { $0.text == $1.text && $0.symbols == $1.symbols }
    }

    public static func percent(_ fraction: Double?) -> String {
        guard let fraction, fraction.isFinite else { return MonitorFormat.missing }
        return "\(Int((min(max(fraction, 0), 1) * 100).rounded(.down)))%"
    }

    /// Whole Mbps keep small fluctuations from changing the title. Missing rates remain missing.
    public static func rates(_ progress: SpeedTestProgress) -> String {
        func rate(_ value: Int64?) -> String {
            guard let value, value >= 0 else { return MonitorFormat.missing }
            if value > 0 && value < 500_000 { return "<1" }
            return "\(Int((Double(value) / 1e6).rounded()))"
        }
        let download = "↓ \(rate(progress.downloadBitsPerSecond))"
        return progress.phase == .upload
            ? "\(download) ↑ \(rate(progress.uploadBitsPerSecond)) Mbps" : "\(download) Mbps"
    }

    public static func timeLeft(endsAt: Date?, now: Date) -> String {
        guard let endsAt else { return "∞" }
        let seconds = endsAt.timeIntervalSince(now)
        guard seconds.isFinite, seconds >= 60 else { return "<1m" }
        let minutes = Int(min(seconds / 60, Double(AwakeDuration.maximum)).rounded(.down))
        return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
    }
}
