import Foundation

/// The global shortcut that starts a quick capture (copy text from the screen): a key, by its virtual key code (the
/// key's place on the keyboard, as Carbon's `RegisterEventHotKey` takes it), and the modifiers held with it.
/// Persisted as JSON in the defaults (`QuickCaptureSettings`). The default is ⌃⇧⌘O.
public struct CaptureShortcut: Sendable, Equatable, Hashable, Codable {
    /// A virtual key code (`kVK_*` in Carbon's `Events.h`).
    public var keyCode: UInt16
    public var modifiers: Modifiers

    public init(keyCode: UInt16, modifiers: Modifiers) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    /// ⌃⇧⌘O: three modifiers, so it takes nothing an app is likely to use (⌘⇧O is Open Quickly in Xcode and others).
    public static let `default` = CaptureShortcut(keyCode: KeyCode.o, modifiers: [.control, .shift, .command])

    /// The modifier keys, in the order macOS prints them: ⌃ ⌥ ⇧ ⌘.
    public struct Modifiers: OptionSet, Sendable, Hashable, Codable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }

        public static let control = Modifiers(rawValue: 1 << 0)
        public static let option = Modifiers(rawValue: 1 << 1)
        public static let shift = Modifiers(rawValue: 1 << 2)
        public static let command = Modifiers(rawValue: 1 << 3)

        /// Each modifier with its symbol, in the order macOS prints them.
        public static let ordered: [(Modifiers, String)] = [
            (.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘"),
        ]

        /// From AppKit's `NSEvent.ModifierFlags` raw value (device-independent bits only): ⇧ 1<<17, ⌃ 1<<18, ⌥ 1<<19,
        /// ⌘ 1<<20. Caps Lock, Fn and the rest are left out.
        public init(cocoaFlags flags: UInt) {
            var modifiers: Modifiers = []
            if flags & (1 << 17) != 0 { modifiers.insert(.shift) }
            if flags & (1 << 18) != 0 { modifiers.insert(.control) }
            if flags & (1 << 19) != 0 { modifiers.insert(.option) }
            if flags & (1 << 20) != 0 { modifiers.insert(.command) }
            self = modifiers
        }

        /// Carbon's modifier mask for `RegisterEventHotKey` and the symbolic hotkeys: `cmdKey` 0x100, `shiftKey`
        /// 0x200, `optionKey` 0x800, `controlKey` 0x1000.
        public var carbonFlags: UInt32 {
            var flags: UInt32 = 0
            if contains(.command) { flags |= 0x100 }
            if contains(.shift) { flags |= 0x200 }
            if contains(.option) { flags |= 0x800 }
            if contains(.control) { flags |= 0x1000 }
            return flags
        }

        /// From Carbon's modifier mask (the reverse of `carbonFlags`).
        public init(carbonFlags flags: UInt32) {
            var modifiers: Modifiers = []
            if flags & 0x100 != 0 { modifiers.insert(.command) }
            if flags & 0x200 != 0 { modifiers.insert(.shift) }
            if flags & 0x800 != 0 { modifiers.insert(.option) }
            if flags & 0x1000 != 0 { modifiers.insert(.control) }
            self = modifiers
        }

        /// The symbols of the modifiers held, in macOS's order.
        public var symbols: [String] { Self.ordered.filter { contains($0.0) }.map(\.1) }
    }

    /// The keycaps to show, modifiers first in macOS's order, then the key: `["⌃", "⇧", "⌘", "O"]`. `layout` names a
    /// key in the current keyboard layout (the app's `UCKeyTranslate`); a key it can't name falls back to the US
    /// layout's name, and special keys (arrows, F-keys, Space) always use their own.
    public func keys(layout: (UInt16) -> String? = { _ in nil }) -> [String] {
        modifiers.symbols + [Self.keyName(keyCode, layout: layout)]
    }

    /// The shortcut as one string, `⌃⇧⌘O`, as menus print it.
    public func display(layout: (UInt16) -> String? = { _ in nil }) -> String {
        keys(layout: layout).joined()
    }

    /// A key's name: special keys by their symbol or word, the rest from `layout` (uppercased) or the US layout.
    public static func keyName(_ keyCode: UInt16, layout: (UInt16) -> String? = { _ in nil }) -> String {
        if let special = KeyCode.special[keyCode] { return special }
        if let name = layout(keyCode)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
            name.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) })
        {
            return name.uppercased()
        }
        return KeyCode.ansi[keyCode] ?? "#\(keyCode)"
    }

    /// Whether a key could be the shortcut's key at all: not a modifier key itself.
    public static func isModifierKey(_ keyCode: UInt16) -> Bool { KeyCode.modifierKeys.contains(keyCode) }
}

// MARK: - Validation

extension CaptureShortcut {
    /// Why a combination can't be the shortcut, or `nil` when it can.
    public enum Problem: Sendable, Equatable {
        /// Only modifiers so far, or a modifier key alone.
        case noKey
        /// Without ⌃ or ⌥, and not ⌘ with another modifier: it would take a key from every app (⌘C, a letter typed
        /// with ⇧). F-keys may stand alone.
        case needsModifier
        /// A shortcut macOS or every app relies on (⌘Q, ⌘Tab, the screenshot keys) or one the Mac has turned on in
        /// System Settings › Keyboard › Keyboard Shortcuts (`systemShortcuts`).
        case reserved

        /// What the recorder says, in a sentence.
        public var message: String {
            switch self {
            case .noKey: "Add a key to the modifiers."
            case .needsModifier: "Include ⌃ or ⌥, or ⌘ with another modifier."
            case .reserved: "macOS uses this shortcut. Choose another."
            }
        }
    }

    /// Checks this combination as a global shortcut. `systemShortcuts` are the Mac's enabled symbolic hotkeys (the
    /// app reads them with `CopySymbolicHotKeys`), which macOS takes before any app.
    public func problem(systemShortcuts: Set<CaptureShortcut> = []) -> Problem? {
        if Self.isModifierKey(keyCode) { return .noKey }
        if isReserved(systemShortcuts: systemShortcuts) { return .reserved }
        if KeyCode.functionKeys.contains(keyCode) { return nil }
        let strong = modifiers.contains(.control) || modifiers.contains(.option)
        let commandAndMore = modifiers.contains(.command) && modifiers.symbols.count >= 2
        return (strong || commandAndMore) ? nil : .needsModifier
    }

    private func isReserved(systemShortcuts: Set<CaptureShortcut>) -> Bool {
        Self.reserved.contains(self) || systemShortcuts.contains(self)
    }

    /// Shortcuts no global hotkey may take, whatever System Settings says: quitting and switching apps, Force Quit,
    /// Lock Screen, Spotlight's and the screenshot keys.
    public static let reserved: Set<CaptureShortcut> = [
        CaptureShortcut(keyCode: KeyCode.q, modifiers: [.command]),
        CaptureShortcut(keyCode: KeyCode.tab, modifiers: [.command]),
        CaptureShortcut(keyCode: KeyCode.tab, modifiers: [.command, .shift]),
        CaptureShortcut(keyCode: KeyCode.space, modifiers: [.command]),
        CaptureShortcut(keyCode: KeyCode.space, modifiers: [.control]),
        CaptureShortcut(keyCode: KeyCode.space, modifiers: [.command, .option]),
        CaptureShortcut(keyCode: KeyCode.escape, modifiers: [.command, .option]),
        CaptureShortcut(keyCode: KeyCode.q, modifiers: [.control, .command]),
        CaptureShortcut(keyCode: KeyCode.three, modifiers: [.command, .shift]),
        CaptureShortcut(keyCode: KeyCode.four, modifiers: [.command, .shift]),
        CaptureShortcut(keyCode: KeyCode.five, modifiers: [.command, .shift]),
        CaptureShortcut(keyCode: KeyCode.three, modifiers: [.control, .command, .shift]),
        CaptureShortcut(keyCode: KeyCode.four, modifiers: [.control, .command, .shift]),
    ]
}

// MARK: - Key codes

/// Virtual key codes (`kVK_*` from Carbon's `Events.h`) the shortcut model needs, and the US layout's names.
public enum KeyCode {
    public static let a: UInt16 = 0x00
    public static let o: UInt16 = 0x1F
    public static let q: UInt16 = 0x0C
    public static let three: UInt16 = 0x14
    public static let four: UInt16 = 0x15
    public static let five: UInt16 = 0x17
    public static let `return`: UInt16 = 0x24
    public static let tab: UInt16 = 0x30
    public static let space: UInt16 = 0x31
    public static let delete: UInt16 = 0x33
    public static let escape: UInt16 = 0x35
    public static let forwardDelete: UInt16 = 0x75

    /// ⌘, ⇧, Caps Lock, ⌥, ⌃ (left and right) and Fn.
    static let modifierKeys: Set<UInt16> = [0x36, 0x37, 0x38, 0x39, 0x3A, 0x3B, 0x3C, 0x3D, 0x3E, 0x3F]

    /// F1 to F20.
    static let functionKeys: Set<UInt16> = Set(functionKeyNames.keys)

    private static let functionKeyNames: [UInt16: String] = [
        0x7A: "F1", 0x78: "F2", 0x63: "F3", 0x76: "F4", 0x60: "F5", 0x61: "F6", 0x62: "F7", 0x64: "F8", 0x65: "F9",
        0x6D: "F10", 0x67: "F11", 0x6F: "F12", 0x69: "F13", 0x6B: "F14", 0x71: "F15", 0x6A: "F16", 0x40: "F17",
        0x4F: "F18", 0x50: "F19", 0x5A: "F20",
    ]

    /// Keys named the same in every layout: by symbol, or a word where macOS's menus use one.
    static let special: [UInt16: String] = functionKeyNames.merging([
        `return`: "↩", tab: "⇥", space: "Space", delete: "⌫", escape: "esc", forwardDelete: "⌦",
        0x4C: "⌤", 0x7B: "←", 0x7C: "→", 0x7D: "↓", 0x7E: "↑", 0x73: "↖", 0x77: "↘", 0x74: "⇞", 0x79: "⇟",
        0x47: "⌧",
    ]) { first, _ in first }

    /// The US ANSI layout's key names, the fallback when the current layout can't name a key.
    static let ansi: [UInt16: String] = [
        0x00: "A", 0x0B: "B", 0x08: "C", 0x02: "D", 0x0E: "E", 0x03: "F", 0x05: "G", 0x04: "H", 0x22: "I", 0x26: "J",
        0x28: "K", 0x25: "L", 0x2E: "M", 0x2D: "N", 0x1F: "O", 0x23: "P", 0x0C: "Q", 0x0F: "R", 0x01: "S", 0x11: "T",
        0x20: "U", 0x09: "V", 0x0D: "W", 0x07: "X", 0x10: "Y", 0x06: "Z",
        0x1D: "0", 0x12: "1", 0x13: "2", 0x14: "3", 0x15: "4", 0x17: "5", 0x16: "6", 0x1A: "7", 0x1C: "8", 0x19: "9",
        0x1B: "-", 0x18: "=", 0x21: "[", 0x1E: "]", 0x2A: "\\", 0x29: ";", 0x27: "'", 0x2B: ",", 0x2F: ".",
        0x2C: "/", 0x32: "`", 0x0A: "§",
        0x52: "0", 0x53: "1", 0x54: "2", 0x55: "3", 0x56: "4", 0x57: "5", 0x58: "6", 0x59: "7", 0x5B: "8", 0x5C: "9",
        0x41: ".", 0x43: "*", 0x45: "+", 0x4B: "/", 0x4E: "-", 0x51: "=",
    ]
}

// MARK: - Recording

/// What the shortcut recorder does with a key pressed while it records (Settings › Quick Capture): esc alone cancels,
/// ⌫ or ⌦ alone puts the default back, a combination that passes `CaptureShortcut.problem` becomes the shortcut, and
/// anything else is refused with its reason while recording goes on. Modifier keys alone only update what's held.
public enum ShortcutRecording {
    public enum Outcome: Sendable, Equatable {
        case cancel
        case reset
        case accept(CaptureShortcut)
        case reject(CaptureShortcut.Problem)
    }

    public static func outcome(
        keyCode: UInt16, modifiers: CaptureShortcut.Modifiers, systemShortcuts: Set<CaptureShortcut> = []
    ) -> Outcome {
        if modifiers.isEmpty, keyCode == KeyCode.escape { return .cancel }
        if modifiers.isEmpty, keyCode == KeyCode.delete || keyCode == KeyCode.forwardDelete { return .reset }
        let shortcut = CaptureShortcut(keyCode: keyCode, modifiers: modifiers)
        if let problem = shortcut.problem(systemShortcuts: systemShortcuts) { return .reject(problem) }
        return .accept(shortcut)
    }
}
