import Foundation
import Testing
import WholeKit

@Test func popoverAlwaysHasMonitorAndRestoresOnlyVisibleTabs() {
    let name = "dev.whole.tests.popover.\(UUID())"
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }
    var settings = PopoverSettings(defaults: defaults)
    #expect(settings.sections == [.monitor, .network, .awake])
    for network in [true, false] {
        for awake in [true, false] {
            settings.network = network
            settings.awake = awake
            settings.save(to: defaults)
            let saved = PopoverSettings(defaults: defaults)
            #expect(saved.sections.first == .monitor)
            #expect(saved.sections.count == 1 + (network ? 1 : 0) + (awake ? 1 : 0))
            #expect(saved.restored(.network) == (network ? .network : .monitor))
            #expect(saved.restored(.awake) == (awake ? .awake : .monitor))
        }
    }
}
