import Observation
import SwiftUI
import WholeKit

/// Shared by Settings and every button that copies a prompt.
@Observable final class AgentAccessModel {
    static let shared = AgentAccessModel()
    var settings: AgentAccessSettings {
        didSet { if settings != oldValue { settings.save(to: defaults) } }
    }
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        settings = AgentAccessSettings(defaults: defaults)
    }

    var isFull: Bool { settings.access == .full }
}

/// The shared choice in Settings and Agents (docs/design/README.md, "Agent access"). Full access explains its
/// risks first (`FullAccessDialog`): the choice shows it as the dialog opens, and slides back on Cancel.
struct AgentAccessRow: View {
    var model = AgentAccessModel.shared
    var title = "Your Agent"
    @State private var asking = false
    /// Full access is picked and not confirmed yet.
    @State private var pending = false

    var body: some View {
        let shown = pending ? .full : model.settings.access
        SettingRow(symbol: "terminal", title: title) {
            Text(Self.detail(shown)).foregroundStyle(.secondary)
        } action: {
            SegmentedControl(
                items: AgentAccess.allCases.map { .init(value: $0, title: $0.title, symbol: $0.symbol) },
                selection: Binding(get: { shown }, set: choose), label: "Your agent’s access"
            )
            .fixedSize()
        }
        .sheet(isPresented: $asking) {
            FullAccessDialog { skipsWarning in
                model.settings = .init(access: .full, skipsWarning: skipsWarning)
                asking = false
            } cancel: {
                asking = false
            }
        }
        .onChange(of: asking) { if !asking { pending = false } }
    }

    private func choose(_ next: AgentAccess) {
        // A press picks a segment and its release picks it again.
        guard !asking else { return }
        if model.settings.mustConfirm(next) {
            pending = true
            asking = true
        } else {
            model.settings.access = next
        }
    }

    static func detail(_ access: AgentAccess) -> String {
        switch access {
        case .supervised: "Shows you what it would delete and waits for your OK."
        case .full: "Can delete files and empty the Trash without asking first."
        }
    }
}

extension AgentAccess {
    var symbol: String {
        switch self {
        case .supervised: "lock"
        case .full: "lock.open"
        }
    }
}

/// What full access means, before it's on. Laid out as macOS's own alert (Apple's Human Interface Guidelines, "Alerts"),
/// with a smaller symbol and a larger title than it allows: a question, one short message, Don't ask again, then Cancel and
/// the red button side by side. Esc cancels. Return does nothing, so it can't be given by accident.
struct FullAccessDialog: View {
    let confirm: (_ skipsWarning: Bool) -> Void
    let cancel: () -> Void
    @State private var skipsWarning = false

    private static let width: CGFloat = 300
    private static let inset: CGFloat = 20
    private static let gap: CGFloat = 16
    private static let bearing: CGFloat = 3

    var body: some View {
        VStack(alignment: .leading, spacing: Self.gap) {
            VStack(alignment: .leading, spacing: WholeMetrics.boxGap) {
                PillSymbol(name: AgentAccess.full.symbol, side: WholeMetrics.dialogSymbol)
                    .foregroundStyle(WholeColors.criticalText)
                    // The symbol's own margin, so it starts where the text does.
                    .padding(.leading, -Self.bearing)
                Text("Give your agent full access?").font(WholeType.headline).accessibilityAddTraits(.isHeader)
                Text(
                    "It will delete files it thinks you don’t need and empty the Trash, without asking first. "
                        + "Deleted files can’t be recovered."
                )
                .font(WholeType.body)
                .fixedSize(horizontal: false, vertical: true)
            }
            Toggle("Don’t ask again", isOn: $skipsWarning)
                .toggleStyle(.checkbox).font(WholeType.body).clickPointer()
            HStack(spacing: WholeMetrics.boxGap) {
                Button(action: cancel) { Text("Cancel").frame(maxWidth: .infinity) }
                    .buttonStyle(.capsule(.secondary)).keyboardShortcut(.cancelAction)
                Button {
                    confirm(skipsWarning)
                } label: {
                    Text("Give Access").frame(maxWidth: .infinity)
                }
                .buttonStyle(.capsule(.destructive))
            }
        }
        .padding(Self.inset)
        .frame(width: Self.width, alignment: .leading)
        .focusEffectDisabled()
    }
}
