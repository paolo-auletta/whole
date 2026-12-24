/// One actionable judgment from a status snapshot, with a stable identifier and a read-only next command.
public struct StatusFinding: Sendable, Equatable, Codable {
    /// Stable kebab-case identifier. Consumers ignore identifiers they do not recognize.
    public var id: String
    public var severity: Severity
    /// One short sentence; wording is not a stable API.
    public var detail: String
    /// Omitted when no command helps.
    public var next: String?

    public init(id: String, severity: Severity, detail: String, next: String? = nil) {
        self.id = id
        self.severity = severity
        self.detail = detail
        self.next = next
    }

    /// Extensible: readers treat an unfamiliar severity as warning.
    public enum Severity: String, Sendable, Equatable, Codable {
        case warning
        case critical

        public init(from decoder: any Decoder) throws {
            self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .warning
        }
    }
}

/// Pure judgments from existing status readings, without system calls or inferred missing values.
public enum StatusFindings {
    /// Critical first, then the fixed identifier order: memory, thermal, disk, Full Disk Access.
    public static func evaluate(_ snapshot: StatusSnapshot) -> [StatusFinding] {
        var findings: [StatusFinding] = []
        switch snapshot.memory?.pressure {
        case .warning:
            findings.append(
                .init(
                    id: "memory-pressure", severity: .warning, detail: "Memory is under pressure.",
                    next: "whole sys consumers --resource memory --json"))
        case .critical:
            findings.append(
                .init(
                    id: "memory-pressure", severity: .critical, detail: "Memory pressure is critical.",
                    next: "whole sys consumers --resource memory --json"))
        default: break
        }
        let reasons = snapshot.sampling?.reasons ?? []
        if reasons.contains("thermalCritical") {
            findings.append(
                .init(
                    id: "thermal-pressure", severity: .critical, detail: "macOS reports critical thermal pressure.",
                    next: "whole sys consumers --resource cpu --json"))
        } else if reasons.contains("thermalSerious") {
            findings.append(
                .init(
                    id: "thermal-pressure", severity: .warning, detail: "macOS reports serious thermal pressure.",
                    next: "whole sys consumers --resource cpu --json"))
        }
        if let available = snapshot.disk?.availableBytes, let total = snapshot.disk?.totalBytes, total > 0 {
            // Integer comparisons preserve strict boundaries, including large and non-divisible volume sizes.
            func below(_ divisor: UInt64) -> Bool {
                available < total / divisor || (available == total / divisor && total % divisor != 0)
            }
            if below(10) {
                let critical = below(20)
                findings.append(
                    .init(
                        id: "disk-low", severity: critical ? .critical : .warning,
                        detail: critical
                            ? "Less than 5% of the startup disk is free."
                            : "Less than 10% of the startup disk is free.",
                        next: "whole disk --json"))
            }
        }
        if snapshot.permissions.fullDiskAccess == .denied || snapshot.permissions.fullDiskAccess == .partial {
            findings.append(
                .init(
                    id: "full-disk-access", severity: .warning, detail: "Whole cannot read all protected folders.",
                    next: "whole doctor --json"))
        }
        // Filtering keeps the declared identifier order within each severity.
        return findings.filter { $0.severity == .critical } + findings.filter { $0.severity == .warning }
    }
}
