import AppKit

/// Generic prompts contain no paths. The separate folder action explicitly includes one selected path.
enum AgentPrompt: CaseIterable {
    case disk, health, network, awake

    var question: String {
        switch self {
        case .disk: "What’s filling my disk?"
        case .health: "Why is my Mac slow?"
        case .network: "What’s wrong with my internet?"
        case .awake: "Keep my Mac awake"
        }
    }

    var detail: String {
        switch self {
        case .disk: "Finds what’s taking up space and helps you clean it up."
        case .health: "Checks the processor, memory, heat and disk, and explains what it finds."
        case .network: "Tests Wi-Fi, DNS and latency, and says what to fix first."
        case .awake: "Asks for how long, then turns on Keep Awake."
        }
    }

    /// What someone asks standing on one folder: what it is, what's big in it, what can go. It looks first even with
    /// Full access, which was given for the disk's cleanup, and ends in an offer, so "go" is enough. The path is quoted
    /// as data, with any quotes and line breaks in it escaped.
    static func investigation(folder: String) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        guard folder.hasPrefix("/"), folder != "/", let data = try? encoder.encode(folder) else { return nil }
        return """
            Use the whole-clean skill to look into this one folder on my Mac: \(String(decoding: data, as: UTF8.self))
            Tell me in a few lines what it’s for, what takes the most space in it, and what I could delete: how much \
            each thing frees and what I’d lose. Stay in this folder. Look first and delete nothing yet, even if you \
            have full access. Once I say which ones, delete them yourself. \
            If the skill is unavailable, use whole disk analyze and only look.
            """
    }

    func text(fullAccess: Bool) -> String {
        switch self {
        case .disk where fullAccess:
            """
            Use the whole-clean skill to clean up this Mac’s disk with Whole. You have full access for this cleanup: \
            find what’s worth deleting and delete it yourself, without asking me first. That includes emptying the Trash, \
            quitting apps that are in the way and starting Docker. Ask me only if you have a genuine question, and only \
            after you’ve done everything else. Then tell me what you deleted and how much space it freed. \
            If the skill is unavailable, delete nothing and tell me what you’d clean.
            """
        case .disk:
            """
            Use the whole-clean skill to find out what’s filling this Mac’s disk with Whole, and what’s worth deleting. \
            If the skill is unavailable, use whole disk --json for the saved overview and whole disk analyze for focused scans. \
            Look first and delete nothing yet. Then give me a short numbered list: what would go, how much space it frees \
            and what I’d lose. Once I say which ones, delete them yourself, without asking me again or giving me commands to run.
            """
        case .health:
            """
            Use the whole skill to check how this Mac is doing right now with Whole. \
            Tell me what’s slowing it down, if anything, and what I could do about it. Don’t quit any app without asking.
            """
        case .network:
            """
            Use the whole-network skill to diagnose this Mac’s internet connection with Whole. \
            Tell me what’s wrong, if anything, and what to fix first. Ask me before running a speed test.
            """
        case .awake:
            """
            Use the whole-awake skill to keep this Mac awake with Whole. \
            Ask me for how long, and whether to keep it awake with the lid closed too.
            """
        }
    }

    @MainActor func copy(to pasteboard: NSPasteboard, fullAccess: Bool) -> Bool {
        pasteboard.clearContents()
        return pasteboard.setString(text(fullAccess: fullAccess), forType: .string)
    }
}
