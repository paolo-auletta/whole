import Foundation
import Testing

@testable import WholeKit

struct AgentSkillsTests {
    private let home = URL(filePath: "/Users/someone")

    private func installed(_ paths: String...) -> [AgentSkills] {
        let known = Set(paths.map { home.appending(path: $0).path })
        return AgentSkills.installed(home: home) { known.contains($0.path) }
    }

    @Test func onlyAgentsSetUpHere() {
        #expect(installed().isEmpty)
        // Skills alone don't make an agent: the folder is shared with others.
        #expect(installed(".agents/skills/whole/SKILL.md").isEmpty)
        #expect(installed(".codex").map(\.agent) == [.codex])
        #expect(installed(".gemini", ".grok", ".cursor").map(\.agent) == [.gemini, .grok, .cursor])
    }

    @Test func countsWhatEachHas() {
        let all = AgentSkills.shipped.map { ".claude/skills/\($0)/SKILL.md" }
        let found = AgentSkills.installed(home: home) { url in
            ([".claude", ".codex", ".agents/skills/whole/SKILL.md"] + all).contains {
                home.appending(path: $0).path == url.path
            }
        }
        #expect(found.map(\.count) == [4, 1])
        #expect(found.map(\.isComplete) == [true, false])
    }

    /// The list is the folder the app bundles.
    @Test func shippedMatchesTheSkillsFolder() throws {
        let skills = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../../../../Skills").standardized
        let names = try FileManager.default.contentsOfDirectory(atPath: skills.path).filter { !$0.hasPrefix(".") }
        #expect(names.sorted() == AgentSkills.shipped)
    }
}
