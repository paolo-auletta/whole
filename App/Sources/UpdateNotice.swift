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

    var version: String? { available?.version }
    /// After Not Now a version keeps only its icon, everywhere the button was; the next version gets the button again.
    var quiet: Bool { version != nil && version == dismissed }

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

/// Keep Whole’s existing button fills, hit targets and keyboard shortcuts.
struct UpdateButtonStyle<Base: ButtonStyle>: ButtonStyle {
    let base: Base

    func makeBody(configuration: Configuration) -> some View {
        base.makeBody(configuration: configuration)
            .scaleEffect(configuration.isPressed ? WholeMotion.pressScale : 1)
            .wholeAnimation(
                configuration.isPressed ? WholeMotion.hover : WholeMotion.facePress, value: configuration.isPressed)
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
                    Text("Update Whole").font(WholeType.value)
                    HStack(spacing: WholeMetrics.edgeInset) {
                        Text(verbatim: Whole.version).foregroundStyle(.secondary)
                        DrawnSymbol(name: "arrow.right").font(WholeType.chevron).foregroundStyle(.secondary)
                        Text(verbatim: release.version)
                    }
                    .font(WholeType.label).monospacedDigit()
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("From version \(Whole.version) to \(release.version)")
                }
            }
            ForEach(release.changes.indices, id: \.self) { i in
                HStack(alignment: .firstTextBaseline, spacing: WholeMetrics.boxGap) {
                    DrawnSymbol(name: "checkmark").font(WholeType.strong).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var entered = false

    var body: some View {
        VStack(alignment: .leading, spacing: WholeMetrics.inset) {
            if updates.checking {
                Text("Checking for updates…").font(WholeType.headline)
            } else if let release = updates.available {
                UpdateSummary(release: release)
                Divider()
                HStack(spacing: WholeMetrics.edgeInset) {
                    if updates.installing {
                        ProgressView().controlSize(.small).accessibilityHidden(true)
                    }
                    Text(
                        updates.installing
                            ? "Downloading and verifying Whole…"
                            : "Whole will restart. Any Keep Awake session will end."
                    )
                    .contentTransition(.opacity)
                }
                .font(WholeType.label).foregroundStyle(.secondary)
                .wholeAnimation(WholeMotion.step, value: updates.installing)
            } else if updates.error == nil {
                Text("Whole \(Whole.version) is up to date").font(WholeType.headline)
            }
            if let error = updates.error { Text(error).font(WholeType.body) }
            HStack(spacing: WholeMetrics.boxGap) {
                Spacer()
                if updates.available != nil && !updates.checking {
                    Button("Not Now", action: updates.later)
                        .buttonStyle(UpdateButtonStyle(base: .capsule(.quiet)))
                        .keyboardShortcut(.cancelAction)
                    Button("Update", action: updates.install)
                        .buttonStyle(UpdateButtonStyle(base: .capsule(.primary)))
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Close") { updates.presented = false }
                        .buttonStyle(UpdateButtonStyle(base: .capsule(.secondary)))
                        .keyboardShortcut(.cancelAction)
                    if updates.error != nil {
                        Button("Try Again", action: updates.check)
                            .buttonStyle(UpdateButtonStyle(base: .capsule(.primary)))
                    }
                }
            }
            .disabled(updates.installing)
            .scaleEffect(
                entered || reduceMotion || WholeMotion.isReduced ? 1 : WholeMotion.welcomeScale, anchor: .trailing
            )
            .wholeAnimation(WholeMotion.filterIn(0), value: entered)
            .onAppear { entered = true }
        }
        .frame(width: PanelGrid.width, alignment: .leading)
        .padding(WholeMetrics.barBottom)
        .observeWholeAppearance()
    }
}
