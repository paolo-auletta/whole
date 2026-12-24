import Foundation
import Observation
import WholeKit

/// Shared by Settings and the status item. Only deliberate preference changes write defaults or notify the item.
@Observable final class MenuBarSettingsModel {
    static let shared = MenuBarSettingsModel()
    var popover: PopoverSettings {
        didSet { if popover != oldValue { popover.save(to: defaults) } }
    }
    private(set) var settings: MenuBarActivitySettings
    @ObservationIgnored let status: MenuBarActivitySettingsBox
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored var onChange: () -> Void = {}

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        popover = PopoverSettings(defaults: defaults)
        let settings = MenuBarActivitySettings(defaults: defaults)
        self.settings = settings
        status = MenuBarActivitySettingsBox(settings)
    }

    func update(_ settings: MenuBarActivitySettings) {
        guard settings != self.settings else { return }
        self.settings = settings
        settings.save(to: defaults)
        status.update(settings)
        onChange()
    }
}
