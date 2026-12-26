import SwiftUI
import WholeKit

@Observable
final class UpdateNotice: NSObject {
    static let shared = UpdateNotice()
    private let defaults = UserDefaults.standard
    private var checking = false
    private var wantsResult = false
    private(set) var available: String?
    private var dismissed: String?
    private(set) var automatic = true

    override private init() {
        super.init()
        automatic = !defaults.bool(forKey: "DisableUpdateChecks")
        dismissed = defaults.string(forKey: "DismissedUpdate")
        if let version = defaults.string(forKey: "LatestRelease"), ReleaseCheck.newer(version) {
            available = version
        }
    }

    var notice: String? { automatic && available != dismissed ? available : nil }

    func dismiss() {
        dismissed = available
        defaults.set(dismissed, forKey: "DismissedUpdate")
    }

    @objc func toggleChecks(_ sender: NSMenuItem) {
        automatic.toggle()
        sender.state = automatic ? .on : .off
        defaults.set(!automatic, forKey: "DisableUpdateChecks")
        if automatic { checkIfDue() }
    }

    func checkIfDue() {
        guard automatic,
            ReleaseCheck.due(
                lastAttempt: defaults.object(forKey: "LastUpdateAttempt") as? Date,
                succeeded: defaults.bool(forKey: "UpdateCheckSucceeded"), now: Date())
        else { return }
        check()
    }

    @objc func checkNow(_ sender: NSMenuItem) {
        wantsResult = true
        check()
    }

    private func check() {
        guard !checking else { return }
        checking = true
        defaults.set(Date(), forKey: "LastUpdateAttempt")
        defaults.set(false, forKey: "UpdateCheckSucceeded")
        Task {
            let version = try? await ReleaseCheck.latest()
            if let version {
                defaults.set(version, forKey: "LatestRelease")
                defaults.set(true, forKey: "UpdateCheckSucceeded")
                available = ReleaseCheck.newer(version) ? version : nil
            }
            checking = false
            guard wantsResult else { return }
            wantsResult = false
            let alert = NSAlert()
            if version == nil {
                alert.messageText = "Couldn’t check for updates"
                alert.informativeText = "Whole couldn’t verify the latest release on GitHub. Try again later."
            } else if let available {
                alert.messageText = "Whole \(available) is available"
                alert.informativeText =
                    "You’re using Whole \(Whole.version). Open the download page for update instructions."
                alert.addButton(withTitle: "View Update")
                alert.addButton(withTitle: "Later")
                if alert.runModal() == .alertFirstButtonReturn { openDownload() }
                return
            } else {
                alert.messageText = "Whole is up to date"
                alert.informativeText = "You’re using Whole \(Whole.version)."
            }
            alert.runModal()
        }
    }

    func openDownload() {
        NSWorkspace.shared.open(URL(string: "https://whole.paolo.sh/download")!)
    }
}

struct UpdateRow: View {
    let version: String
    let open: () -> Void
    let dismiss: () -> Void

    var body: some View {
        PanelFooter {
            Text("Whole \(version) available").font(WholeType.label)
        } action: {
            HStack(spacing: WholeMetrics.rowGap) {
                Button("View Update", action: open).buttonStyle(.inline).font(WholeType.label)
                Button(action: dismiss) { Image(systemName: "xmark") }
                    .buttonStyle(.inlineQuietCircle)
                    .accessibilityLabel("Dismiss version \(version)")
            }
        }
    }
}
