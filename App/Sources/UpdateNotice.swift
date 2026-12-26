import SwiftUI
import WholeKit

@Observable
final class UpdateNotice: NSObject {
    static let shared = UpdateNotice()
    private let defaults = UserDefaults.standard
    var showWindow: () -> Void = {}
    var restart: (URL) -> Void = { _ in }
    var presented = false
    private(set) var checking = false
    private(set) var installing = false
    private(set) var error: String?
    private(set) var available: UpdateRelease?
    private var dismissed: String?
    private(set) var automatic = true

    override private init() {
        super.init()
        automatic = !defaults.bool(forKey: "DisableUpdateChecks")
        dismissed = defaults.string(forKey: "DismissedUpdate")
        if let data = defaults.data(forKey: "ReleaseNotes"), let release = try? UpdateRelease.decode(data),
            ReleaseCheck.newer(release.version)
        {
            available = release
        }
    }

    var notice: String? { automatic && available?.version != dismissed ? available?.version : nil }

    func present() {
        guard !installing else { return }
        error = nil
        presented = true
        showWindow()
    }

    func later() {
        if let available {
            dismissed = available.version
            defaults.set(dismissed, forKey: "DismissedUpdate")
        }
        presented = false
    }

    @objc func toggleChecks(_ sender: NSMenuItem) {
        automatic.toggle()
        sender.state = automatic ? .on : .off
        defaults.set(!automatic, forKey: "DisableUpdateChecks")
        if automatic { checkIfDue() }
    }

    func checkIfDue() {
        guard automatic, !presented,
            ReleaseCheck.due(
                lastAttempt: defaults.object(forKey: "LastUpdateAttempt") as? Date,
                succeeded: defaults.bool(forKey: "UpdateCheckSucceeded"), now: Date())
        else { return }
        check()
    }

    @objc func checkNow(_ sender: NSMenuItem) {
        guard !installing else { return }
        present()
        check()
    }

    func check() {
        guard !checking, !installing else { return }
        checking = true
        error = nil
        defaults.set(Date(), forKey: "LastUpdateAttempt")
        defaults.set(false, forKey: "UpdateCheckSucceeded")
        Task {
            defer { checking = false }
            do {
                let release = try await ReleaseCheck.latest()
                defaults.set(try JSONEncoder().encode(release), forKey: "ReleaseNotes")
                defaults.set(release.version, forKey: "LatestRelease")
                defaults.set(true, forKey: "UpdateCheckSucceeded")
                available = ReleaseCheck.newer(release.version) ? release : nil
            } catch {
                self.error = "Couldn’t check GitHub for updates. Please try again."
            }
        }
    }

    func install() {
        guard !checking, !installing, let available else { return }
        installing = true
        error = nil
        let bundle = Bundle.main.bundleURL
        Task {
            do {
                try await ReleaseInstaller.install(available.version, at: bundle)
                restart(bundle)
            } catch {
                installing = false
                self.error =
                    (error as? ReleaseInstaller.Failure)?.message ?? "Couldn’t verify the update. Please try again."
            }
        }
    }
}

struct UpdateSummary: View {
    let release: UpdateRelease

    var body: some View {
        VStack(alignment: .leading, spacing: WholeMetrics.inset) {
            HStack(spacing: WholeMetrics.boxGap) {
                Image(nsImage: NSApp.applicationIconImage).resizable()
                    .frame(width: WholeMetrics.barHeight, height: WholeMetrics.barHeight)
                VStack(alignment: .leading, spacing: WholeMetrics.rowGap) {
                    Text("Whole \(release.version)").font(WholeType.value)
                    Text("Installed version \(Whole.version)").font(WholeType.label).foregroundStyle(.secondary)
                }
            }
            ForEach(release.changes.indices, id: \.self) { i in
                HStack(alignment: .firstTextBaseline, spacing: WholeMetrics.boxGap) {
                    Image(systemName: "checkmark").font(WholeType.strong).foregroundStyle(.secondary)
                    Text(verbatim: release.changes[i]).font(WholeType.body).fixedSize(horizontal: false, vertical: true)
                }
            }
            if !release.authors.isEmpty {
                let names = release.authors.prefix(3).map { "@" + $0 }.joined(separator: ", ")
                let more = release.authors.count > 3 ? " +\(release.authors.count - 3)" : ""
                Text(verbatim: "Commits by " + names + more).font(WholeType.label).foregroundStyle(.secondary)
            }
        }
    }
}

struct UpdateSheet: View {
    let updates: UpdateNotice

    var body: some View {
        VStack(alignment: .leading, spacing: WholeMetrics.inset) {
            if updates.checking {
                Text("Checking for updates…").font(WholeType.headline)
            } else if let release = updates.available {
                UpdateSummary(release: release)
                Divider()
                Text(
                    updates.installing
                        ? "Downloading and verifying Whole…" : "Whole will restart. Any Keep Awake session will end."
                )
                .font(WholeType.label).foregroundStyle(.secondary)
            } else if updates.error == nil {
                Text("Whole \(Whole.version) is up to date").font(WholeType.headline)
            }
            if let error = updates.error { Text(error).font(WholeType.body) }
            HStack(spacing: WholeMetrics.boxGap) {
                Spacer()
                if updates.available != nil && !updates.checking {
                    Button("Not Now", action: updates.later).buttonStyle(.capsule(.quiet)).keyboardShortcut(
                        .cancelAction)
                    Button("Update", action: updates.install).buttonStyle(.capsule(.primary)).keyboardShortcut(
                        .defaultAction)
                } else {
                    Button("Close") { updates.presented = false }.buttonStyle(.capsule(.secondary)).keyboardShortcut(
                        .cancelAction)
                    if updates.error != nil {
                        Button("Try Again", action: updates.check).buttonStyle(.capsule(.primary))
                    }
                }
            }.disabled(updates.installing)
        }
        .frame(width: PanelGrid.width, alignment: .leading)
        .padding(WholeMetrics.barBottom)
        .observeWholeAppearance()
    }
}
