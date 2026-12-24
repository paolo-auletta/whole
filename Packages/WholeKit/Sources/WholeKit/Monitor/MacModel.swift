import Foundation
import IOKit
import SystemConfiguration

/// The Mac's model, for the Monitor popover's header: its marketing name ("Mac mini") and an SF Symbol for it. The
/// header shows the computer's own name when it has one (`title(computerName:)`), with the model's symbol.
public struct MacModel: Sendable, Equatable {
    public var name: String
    public var symbol: String

    public init(name: String, symbol: String) {
        self.name = name
        self.symbol = symbol
    }

    /// From the device tree's product name (`Mac mini (2024)`): the year in parentheses is dropped. Without one (an
    /// Intel Mac, a VM) it's just "Mac".
    public init(productName: String?) {
        let trimmed = productName.map { name in
            (name.range(of: " (").map { String(name[..<$0.lowerBound]) } ?? name)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let name = trimmed.flatMap { $0.isEmpty ? nil : $0 } ?? "Mac"
        self.name = name
        symbol = Self.symbol(for: name)
    }

    /// This Mac, read once.
    public static let current = MacModel(productName: readProductName())

    /// The header's title: the computer's name as set in System Settings ("Alex’s MacBook Air (2)"), or this model's
    /// name when there's none or it's blank.
    public func title(computerName: String?) -> String {
        let trimmed = computerName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? name : trimmed
    }

    /// This Mac's header title, read now: the user can rename the Mac while the app runs, so read it once per panel,
    /// not once per launch.
    public static func currentTitle() -> String {
        current.title(computerName: readComputerName())
    }

    /// The user-visible computer name (System Settings > General > Sharing), from configd's dynamic store: a quick
    /// local IPC call. Not `Host.current().localizedName`, which reads the same name but first resolves the host's
    /// names and addresses, a lookup that can block on the network.
    private static func readComputerName() -> String? {
        SCDynamicStoreCopyComputerName(nil, nil) as String?
    }

    static func symbol(for name: String) -> String {
        if name.hasPrefix("MacBook") { return "laptopcomputer" }
        if name.hasPrefix("Mac mini") { return "macmini" }
        if name.hasPrefix("Mac Studio") { return "macstudio" }
        if name.hasPrefix("Mac Pro") { return "macpro.gen3" }
        return "desktopcomputer"
    }

    /// `IODeviceTree:/product`'s `product-name`, a NUL-terminated string. Apple silicon only.
    private static func readProductName() -> String? {
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/product")
        guard entry != 0 else { return nil }
        defer { IOObjectRelease(entry) }
        guard
            let data = IORegistryEntryCreateCFProperty(entry, "product-name" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? Data
        else { return nil }
        return String(decoding: data.prefix { $0 != 0 }, as: UTF8.self)
    }
}
