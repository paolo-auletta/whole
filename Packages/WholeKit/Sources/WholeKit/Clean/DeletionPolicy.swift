import Foundation

/// Code, never rule data. Comparisons deliberately ignore case and Unicode normalization even on sensitive APFS.
enum DeletionPolicy {
    static let never = [
        "Library/CloudStorage", ".ssh", ".gnupg", "Library/Accounts", "Library/Calendars", "Library/Safari",
        "Library/Application Support/AddressBook", "Library/Application Support/com.apple.TCC",
        "Library/Group Containers/group.com.apple.notes", "Documents", "Desktop", "Pictures", "Photos", "Music",
        "Movies",
        "Library/Mail", "Library/Messages", "Library/Keychains", "Library/Mobile Documents",
        "Library/Preferences", "Library/HTTPStorages", "Library/Photos",
        "Library/Application Support/MobileSync", "Library/Application Support/Whole",
        "Library/Application Support/WholeDev", "Library/Application Support/WholeAstraTools",
        "Library/Containers/com.docker.docker", "Library/Containers/com.apple.Virtualization.VirtualMachine",
        "Library/Group Containers/group.com.docker", "Parallels", "Virtual Machines.localized",
        "Virtual Machines", "VirtualBox VMs", "Library/VirtualMachines",
        "Library/Containers/com.utmapp.UTM", "Library/Containers/com.parallels.desktop.console",
        "Library/Application Support/VMware Fusion", ".claude", ".codex", ".cursor", ".gemini", ".aider",
        ".config/claude",
        ".copilot", ".continue", ".windsurf", ".opencode", ".openclaw", ".config/opencode",
        ".local/share/opencode", ".local/share/claude", ".local/share/codex", ".Trash",
    ]
    static let bare = [
        "Library", "Applications", "Downloads", "Library/Caches", "Library/Logs", ".cache", "Library/Developer",
    ]
    static let vmSuffixes = [".pvm", ".vmwarevm", ".utm", ".vmdk", ".vdi", ".qcow2", ".hdd", ".photoslibrary"]

    /// The lists above as they're compared, folded once: every entry of a plan's folders is checked.
    private static let neverKeys = never.map { $0.split(separator: "/").map { key(String($0)) } }
    private static let bareKeys = Set(bare.map(key))

    /// ASCII is already NFC and folds to its lowercase, so only other names pay for Unicode: this runs for every
    /// component of every file a plan measures.
    static func key(_ value: String) -> String {
        value.utf8.allSatisfy { $0 < 0x80 } ? value.lowercased() : unicodeKey(value)
    }

    static func unicodeKey(_ value: String) -> String {
        value.precomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive], locale: nil)
    }

    private static func hasControlCharacter(_ path: String) -> Bool {
        var ascii = true
        for byte in path.utf8 {
            if byte < 0x20 || byte == 0x7F { return true }
            if byte >= 0x80 { ascii = false }
        }
        return !ascii && path.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    static func components(_ path: String) throws -> [String] {
        guard path.utf8.first == 47, !hasControlCharacter(path) else { throw DeletionFailure.skip("invalid path") }
        if path == "/" { return [] }
        let components = path.utf8.dropFirst().split(separator: 47, omittingEmptySubsequences: false)
        guard !components.contains(where: { $0.isEmpty }) else { throw DeletionFailure.skip("empty path component") }
        let parts = components.map { String(decoding: $0, as: UTF8.self) }
        guard !parts.contains(where: { $0 == "." || $0 == ".." }) else {
            throw DeletionFailure.skip("relative path component")
        }
        return parts
    }

    static func relative(_ path: String, home: String, checkingBundleAncestors: Bool = true) throws -> [String] {
        let parts = try components(path)
        let root = try components(home)
        // Exact spelling for the opened root. Policy comparisons below are deliberately more conservative.
        guard parts.starts(with: root), parts.count > root.count else {
            throw DeletionFailure.skip("outside home or bare root")
        }
        let relative = Array(parts.dropFirst(root.count))
        let folded = relative.map(key)
        guard !folded.contains(where: { $0 == "preferences" || $0 == "httpstorages" }) else {
            throw DeletionFailure.skip("Never path")
        }
        guard !folded.contains(where: { part in vmSuffixes.contains(where: part.hasSuffix) }),
            !checkingBundleAncestors || !folded.dropLast().contains(where: { $0.hasSuffix(".app") })
        else { throw DeletionFailure.skip("bundle or virtual machine") }
        for denied in neverKeys {
            // Reject ancestors too: deleting Library would also delete its Never children.
            if folded.starts(with: denied) || denied.starts(with: folded) {
                throw DeletionFailure.skip("Never path")
            }
        }
        guard !bareKeys.contains(folded.joined(separator: "/")) else {
            throw DeletionFailure.skip("bare root")
        }
        return relative
    }
}

enum DeletionFailure: Error {
    case skip(String)
    case system(String, Int32)
    case interrupted

    /// For results and logs. Any other error is left out: its text could hold a path.
    static func text(_ error: any Error) -> String {
        error is DeletionFailure ? String(describing: error) : "unexpected error"
    }
}
