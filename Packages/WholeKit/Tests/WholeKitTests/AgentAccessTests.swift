import Foundation
import Testing

@testable import WholeKit

@Suite struct AgentAccessTests {
    private func scratch() throws -> UserDefaults {
        let name = "AgentAccessTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func startsSupervisedAndWarns() throws {
        let settings = AgentAccessSettings(defaults: try scratch())
        #expect(settings == .init(access: .supervised, skipsWarning: false))
        #expect(settings.mustConfirm(.full))
        #expect(!settings.mustConfirm(.supervised))
    }

    @Test(arguments: [AgentAccess.supervised, .full], [true, false])
    func persists(access: AgentAccess, skipsWarning: Bool) throws {
        let defaults = try scratch()
        let settings = AgentAccessSettings(access: access, skipsWarning: skipsWarning)
        settings.save(to: defaults)
        #expect(AgentAccessSettings(defaults: defaults) == settings)
    }

    @Test func unknownValueIsSupervised() throws {
        let defaults = try scratch()
        defaults.set("everything", forKey: AgentAccessSettings.accessKey)
        #expect(AgentAccessSettings(defaults: defaults).access == .supervised)
    }

    @Test func warnsAgainUnlessToldNotTo() {
        #expect(!AgentAccessSettings(access: .supervised, skipsWarning: true).mustConfirm(.full))
        #expect(!AgentAccessSettings(access: .full).mustConfirm(.full))
    }
}
