import Carbon.HIToolbox
import WholeKit

/// A global keyboard shortcut, through Carbon's `RegisterEventHotKey`: it fires while any app is in front, and needs no
/// Accessibility permission (an event tap would). The system delivers the press on the main thread through the
/// application's event dispatcher; nothing polls, so a registered hotkey costs nothing until it's pressed.
///
/// One handler is installed for the app, the first time a hotkey registers, and kept. Each hotkey unregisters when
/// it's released or `unregister()` is called.
final class HotKey {
    private var ref: EventHotKeyRef?
    private let id: UInt32

    private static var actions: [UInt32: () -> Void] = [:]
    private static var nextID: UInt32 = 1
    private static var handler: EventHandlerRef?
    /// "WHLE": tells Whole's hotkeys apart from any other code in the process.
    private static let signature: OSType = 0x5748_4C45

    /// Why a shortcut couldn't be registered.
    enum Failure: Error, Equatable {
        /// Another app registered it for itself (`eventHotKeyExistsErr`).
        case taken
        case failed(OSStatus)
    }

    /// Registers `shortcut`; `action` runs on the main actor each time it's pressed.
    init(_ shortcut: CaptureShortcut, action: @escaping () -> Void) throws(Failure) {
        try Self.installHandler()
        id = Self.nextID
        Self.nextID += 1
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            UInt32(shortcut.keyCode), shortcut.modifiers.carbonFlags, EventHotKeyID(signature: Self.signature, id: id),
            GetEventDispatcherTarget(), 0, &ref)
        guard status == noErr, let ref else {
            throw status == eventHotKeyExistsErr ? .taken : .failed(status)
        }
        self.ref = ref
        Self.actions[id] = action
    }

    func unregister() {
        guard let ref else { return }
        UnregisterEventHotKey(ref)
        self.ref = nil
        Self.actions[id] = nil
    }

    deinit {
        // A hotkey is created and released on the main actor (the app target's default isolation).
        MainActor.assumeIsolated { unregister() }
    }

    private static func installHandler() throws(Failure) {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(
            GetEventDispatcherTarget(),
            { _, event, _ in
                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(
                    event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                    MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
                guard status == noErr, hotKeyID.signature == HotKey.signature else {
                    return OSStatus(eventNotHandledErr)
                }
                // Carbon dispatches on the main thread.
                MainActor.assumeIsolated { HotKey.actions[hotKeyID.id]?() }
                return noErr
            }, 1, &spec, nil, &handler)
        guard status == noErr, handler != nil else {
            handler = nil
            throw .failed(status)
        }
    }
}

/// The Mac's own keyboard shortcuts that are on (System Settings › Keyboard › Keyboard Shortcuts: Mission Control,
/// screenshots, Spotlight, input sources…), which macOS takes before any app's hotkey. Read when the shortcut
/// recorder checks a combination.
enum SystemShortcuts {
    static func enabled() -> Set<CaptureShortcut> {
        var unmanaged: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&unmanaged) == noErr, let array = unmanaged?.takeRetainedValue() as? [[String: Any]]
        else { return [] }
        var shortcuts: Set<CaptureShortcut> = []
        for entry in array {
            guard (entry[kHISymbolicHotKeyEnabled as String] as? Bool) == true,
                let code = (entry[kHISymbolicHotKeyCode as String] as? NSNumber)?.intValue,
                let flags = (entry[kHISymbolicHotKeyModifiers as String] as? NSNumber)?.uint32Value,
                (0..<0xFFFF).contains(code)
            else { continue }
            shortcuts.insert(
                CaptureShortcut(keyCode: UInt16(code), modifiers: CaptureShortcut.Modifiers(carbonFlags: flags)))
        }
        return shortcuts
    }
}

/// Names a key in the current keyboard layout (`UCKeyTranslate`), so the shortcut reads as the keyboard is labeled:
/// on an AZERTY Mac the key in the US layout's A place shows as Q.
enum KeyboardLayout {
    static func name(of keyCode: UInt16) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
            let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        return data.withUnsafeBytes { bytes -> String? in
            guard let layout = bytes.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            var deadKeys: UInt32 = 0
            var length = 0
            var characters = [UniChar](repeating: 0, count: 4)
            let status = UCKeyTranslate(
                layout, keyCode, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeys, characters.count, &length, &characters)
            guard status == noErr, length > 0 else { return nil }
            return String(utf16CodeUnits: characters, count: length)
        }
    }
}

extension CaptureShortcut {
    /// The keycaps in the current keyboard layout.
    var localKeys: [String] { keys(layout: KeyboardLayout.name(of:)) }
    /// `⌃⇧⌘O` in the current keyboard layout.
    var localDisplay: String { display(layout: KeyboardLayout.name(of:)) }
}
