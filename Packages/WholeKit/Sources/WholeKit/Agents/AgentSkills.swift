import Foundation

/// Which coding agents on this Mac can use Whole's skills. It only looks for the files `make install` links
/// (scripts/install.sh): it reads no skill and changes nothing.
public struct AgentSkills: Sendable, Equatable, Identifiable {
    public enum Agent: String, CaseIterable, Sendable {
        case claudeCode
        case codex

        public var name: String {
            switch self {
            case .claudeCode: "Claude Code"
            case .codex: "Codex"
            }
        }

        /// The folder an agent keeps in the home once it's been used there.
        var home: String {
            switch self {
            case .claudeCode: ".claude"
            case .codex: ".codex"
            }
        }

        var skills: String {
            switch self {
            case .claudeCode: ".claude/skills"
            case .codex: ".agents/skills"
            }
        }
    }

    public static let shipped = ["whole", "whole-awake", "whole-clean", "whole-network"]

    public let agent: Agent
    /// How many of `shipped` it has.
    public let count: Int

    public var id: Agent { agent }
    public var isComplete: Bool { count == Self.shipped.count }

    /// The agents set up in `home`, with what each has. `exists` follows links, so one to a Whole that's gone counts as
    /// missing.
    public static func installed(
        home: URL, exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    ) -> [AgentSkills] {
        Agent.allCases.filter { exists(home.appending(path: $0.home)) }.map { agent in
            let folder = home.appending(path: agent.skills)
            return AgentSkills(
                agent: agent, count: shipped.count { exists(folder.appending(path: "\($0)/SKILL.md")) })
        }
    }
}
