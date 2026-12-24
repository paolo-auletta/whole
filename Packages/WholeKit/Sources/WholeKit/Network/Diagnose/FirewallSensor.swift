import Foundation

/// The application firewall's state for `whole net diagnose`. macOS 15 and later keep no readable preferences file for
/// it (`/Library/Preferences/com.apple.alf.plist` is gone), and there's no API, so it's read the way Apple documents
/// for admins: `socketfilterfw`'s getters, which need no root and change nothing. A fixed absolute path and fixed
/// arguments, run through `ChildProcess` (no shell, no inherited descriptors, killed at `timeout`), about 4 ms.
public enum FirewallSensor {
    public static let tool = "/usr/libexec/ApplicationFirewall/socketfilterfw"
    public static let arguments = ["--getglobalstate", "--getstealthmode", "--getblockall"]
    public static let timeout: Duration = .seconds(2)
    /// The most output read (its three lines are about 120 bytes).
    public static let outputLimit = 16_384

    /// One `socketfilterfw` at a time: a child stuck past SIGKILL keeps the slot until its reaper has reaped it.
    private static let slot = ChildProcess.Slot()

    public struct Calls: Sendable {
        /// The tool's output, nil when it couldn't run or failed.
        public var output: @Sendable () -> String?

        public init(output: @escaping @Sendable () -> String?) {
            self.output = output
        }

        public static let live = Calls(output: {
            ChildProcess.output(tool, arguments, timeout: timeout, limit: outputLimit, slot: slot)
                .map { String(decoding: $0, as: UTF8.self) }
        })
    }

    /// Reads the getters' lines: `Firewall is enabled. (State = 1)` (2: block all), `Firewall stealth mode is on`,
    /// `Firewall has block all state set to disabled.` (older releases: `Stealth mode enabled`, `Block all
    /// DISABLED!`). Nil when none of them is there.
    public static func parse(_ output: String) -> NetworkDiagnosis.Firewall? {
        var firewall = NetworkDiagnosis.Firewall(enabled: nil, stealthMode: nil, blockAll: nil)
        /// `disabled` and `off` before `enabled` and `on`: the first contains the second.
        func state(_ line: String) -> Bool? {
            if line.contains("disabled") || line.hasSuffix(" off") || line.contains(" off ") { return false }
            if line.contains("enabled") || line.hasSuffix(" on") || line.contains(" on ") { return true }
            return nil
        }
        for raw in output.split(whereSeparator: \.isNewline) {
            let line = raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .!"))
            if line.contains("stealth") {
                firewall.stealthMode = state(line) ?? firewall.stealthMode
            } else if line.contains("block all") {
                firewall.blockAll = state(line) ?? firewall.blockAll
            } else if line.contains("firewall is") || line.contains("state =") {
                if let range = line.range(of: "state = "),
                    let value = Int(line[range.upperBound...].prefix { $0.isNumber })
                {
                    firewall.enabled = value >= 1
                    if value == 2 { firewall.blockAll = true }
                } else {
                    firewall.enabled = state(line) ?? firewall.enabled
                }
            }
        }
        return firewall == NetworkDiagnosis.Firewall(enabled: nil, stealthMode: nil, blockAll: nil) ? nil : firewall
    }
}
