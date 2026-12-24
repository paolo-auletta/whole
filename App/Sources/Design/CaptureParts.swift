import AppKit
import SwiftUI
import WholeKit

// The design system's quick capture parts (docs/design/README.md, "Quick capture"): the toast after a capture, and the
// shortcut recorder in Settings. The overlay itself is AppKit (`CaptureOverlayView`), drawn from `WholeColors`'
// capture tokens.

/// What the capture's toast says.
enum CaptureToastContent: Equatable {
    /// Text was found and copied: the preview, and Copy as Markdown / Copy as Text for headings, lists and tables.
    case copied(CaptureResult)
    /// The selection had no text.
    case noText
    /// Screen Recording isn't allowed: where to allow it, and a button that opens it.
    case needsPermission
    /// The capture or the recognition failed.
    case failed
    /// Still reading, after `WholeMotion.captureReadingDelay` (the first recognition after an install can take
    /// seconds while macOS prepares its text model). Replaced by the result.
    case reading

    /// How long it stays (the pointer over it holds it).
    var life: Duration {
        switch self {
        case .copied: WholeMotion.captureToastLife
        case .noText, .failed: WholeMotion.captureNoticeLife
        case .needsPermission: WholeMotion.captureActionLife
        case .reading: .seconds(60)
        }
    }

    /// What VoiceOver announces as it appears.
    var announcement: String {
        switch self {
        case .copied(let result): "Text copied: \(CapturedText.preview(result.copied, limit: 120))"
        case .noText: "No text found"
        case .needsPermission: "Allow Screen Recording in System Settings to copy text from the screen."
        case .failed: "Couldn’t read the screen"
        case .reading: "Reading text"
        }
    }

    /// A second line under the title: only the permission's, which says where to go.
    var hasDetail: Bool { self == .needsPermission }
}

/// The capture's toast, its state and actions, shared by the panel (`CaptureToastController`) and the view.
@Observable final class CaptureToastModel {
    var content: CaptureToastContent
    @ObservationIgnored var toggleFormat: () -> Void = {}
    @ObservationIgnored var openSettings: () -> Void = {}

    /// Quick Capture's shortcut, to say under the copied text; nil when the user just used it.
    @ObservationIgnored private let hint: [String]?

    init(_ content: CaptureToastContent, hint: [String]? = nil) {
        self.content = content
        self.hint = hint
    }

    var hintKeys: [String]? {
        if case .copied = content { hint } else { nil }
    }

    /// A second line under the title.
    var hasDetail: Bool { content.hasDetail || hintKeys != nil }
}

/// The toast after a quick capture, at the top of the capture's screen (`CaptureToastPlacement`): a symbol, one line
/// (the copied text's first words, truncated at the tail, or a short notice) and, when there's something to do, a
/// `.pill` (Copy as Markdown, which flips to Copy as Text; Open Settings…). On its own glass, a capsule, or the
/// panel's corners when it has a second line; the panel draws the glass. The pill keeps the width of its longer
/// label, so flipping it doesn't move the toast.
struct CaptureToastView: View {
    let model: CaptureToastModel

    /// Between the symbol, the words and the pill.
    static let gap: CGFloat = 10

    var body: some View {
        HStack(spacing: Self.gap) {
            symbol
                .font(WholeType.title)
                .frame(width: WholeMetrics.captureToastSymbol)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: WholeMetrics.lineGap) {
                Text(title)
                    .font(WholeType.body)
                    .foregroundStyle(model.content == .failed ? WholeColors.errorText : Color.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if model.content.hasDetail {
                    Text("Privacy & Security › Screen & System Audio Recording")
                        .font(WholeType.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                if let keys = model.hintKeys {
                    HStack(spacing: WholeMetrics.boxGap) {
                        Keycap(keys)
                        Text("does this from any app").font(WholeType.caption).foregroundStyle(.secondary)
                    }
                    .padding(.top, WholeMetrics.lineGap)
                    .accessibilityElement(children: .combine)
                }
            }
            action.fixedSize()
        }
        .padding(WholeMetrics.captureToastPadding)
        // A pill sits as far from the capsule's end as from its top and bottom, so their curves run together.
        .padding(
            .trailing, hasAction ? WholeMetrics.captureToastPadding.top - WholeMetrics.captureToastPadding.trailing : 0
        )
        .frame(maxWidth: WholeMetrics.captureToastWidth, alignment: .leading)
        .fixedSize()
        .accessibilityElement(children: .contain)
    }

    private var title: String {
        switch model.content {
        case .copied(let result): CapturedText.preview(result.copied)
        case .noText: "No text found"
        case .needsPermission: "Allow Screen Recording to copy text"
        case .failed: "Couldn’t read the screen"
        case .reading: "Reading text…"
        }
    }

    @ViewBuilder private var symbol: some View {
        switch model.content {
        case .copied: Image(systemName: "doc.on.clipboard").foregroundStyle(.secondary)
        case .noText, .reading: Image(systemName: "text.viewfinder").foregroundStyle(.secondary)
        case .needsPermission: Image(systemName: "rectangle.dashed.badge.record").foregroundStyle(.secondary)
        case .failed: Image(systemName: "exclamationmark.circle").foregroundStyle(WholeColors.error)
        }
    }

    private var hasAction: Bool {
        switch model.content {
        case .copied(let result): result.canToggle
        case .needsPermission: true
        case .noText, .failed, .reading: false
        }
    }

    @ViewBuilder private var action: some View {
        switch model.content {
        case .copied(let result) where result.canToggle:
            Button(action: model.toggleFormat) {
                // Both labels laid out, one shown: the pill keeps the longer one's width.
                ZStack {
                    ForEach(["Copy as Markdown", "Copy as Text"], id: \.self) { label in
                        Text(label).opacity(label == result.actionTitle ? 1 : 0)
                    }
                }
                .wholeAnimation(WholeMotion.swap, value: result.isMarkdown)
            }
            .buttonStyle(.pill)
            .accessibilityLabel(result.actionTitle)
        case .needsPermission:
            Button("Open Settings…", action: model.openSettings).buttonStyle(.pill)
        default:
            EmptyView()
        }
    }
}

/// The quick capture shortcut in Settings, and how it's changed: the shortcut's `Keycap`s on a secondary capsule. A
/// click starts recording: the capsule turns primary and shows the modifiers held so far (or Type Shortcut), and the
/// next combination becomes the shortcut (`ShortcutRecording`: esc cancels, ⌫ puts the default back). A click while
/// recording cancels. The row around it says what to press, or why a combination was refused.
struct ShortcutRecorder: View {
    /// The shortcut's keycaps (`CaptureShortcut.localKeys`).
    let keys: [String]
    let recording: Bool
    /// The modifiers held while recording, as symbols.
    let held: [String]
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: WholeMetrics.lineGap * 2) {
                if recording {
                    Text(held.isEmpty ? "Type Shortcut" : held.joined())
                } else {
                    ShortcutKeys(keys: keys)
                }
            }
        }
        .buttonStyle(.capsule(recording ? .primary : .secondary))
        .fixedSize()
        .accessibilityLabel(recording ? "Recording shortcut" : "Shortcut")
        .accessibilityValue(recording ? held.joined() : keys.joined())
        .accessibilityHint(
            recording
                ? "Press the new shortcut. Escape cancels, Delete restores the default." : "Records a new shortcut.")
    }
}
