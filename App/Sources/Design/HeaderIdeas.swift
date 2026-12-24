import AppKit
import SwiftUI
import WholeKit

// The new window (`Layouts.swift`), which Release always shows. A Debug window can still flip to the one it replaced,
// with the switch at its top right.

enum HeaderIdea: String, CaseIterable {
    case now, new

    var label: String { rawValue.capitalized }
    var isLayout: Bool { self != .now }
}

@Observable final class HeaderIdeas {
    static let shared = HeaderIdeas()
    private static let key = "WholeHeaderIdea"
    var idea: HeaderIdea {
        didSet { UserDefaults.standard.set(idea.rawValue, forKey: Self.key) }
    }

    private init() {
        #if DEBUG
            idea = UserDefaults.standard.string(forKey: Self.key).flatMap(HeaderIdea.init) ?? .new
        #else
            idea = .new
        #endif
    }
}

/// A page's opening: what's true of it now, in one line.
enum PageHead {
    struct Words: Equatable {
        /// What matters, then the words around it: `87.3 GB` `available of 494.4 GB`.
        var lead: String
        var rest: String
        /// Between them.
        var keys: [String] = []
        /// The digits roll by it.
        var number: Double?
        var low = false
    }

    static let size: CGFloat = 28
    static let font = Font.system(size: size, weight: .semibold, design: .rounded)

    /// What matters in the text's color, the rest quieter.
    struct Sentence: View {
        let words: Words
        var font = PageHead.font
        var gap: CGFloat = 7

        /// A low disk's "available" is part of the warning, so it takes the figure's color; what follows stays quiet.
        private var rest: AttributedString {
            var rest = AttributedString(words.rest)
            if words.low, let label = rest.range(of: "available") {
                rest[label].foregroundColor = WholeColors.warningText
            }
            return rest
        }

        var body: some View {
            HStack(alignment: .firstTextBaseline, spacing: gap) {
                if !words.lead.isEmpty {
                    Text(words.lead)
                        .foregroundStyle(words.low ? WholeColors.warningText : .primary)
                        .contentTransition(.numericText(value: words.number ?? 0))
                        .liveAnimation(words.lead)
                        // Rolls while it says the same thing. About something else, it switches: rolling would show
                        // sizes that are neither's.
                        .id(words.rest)
                        .transition(.identity)
                }
                if !words.keys.isEmpty { HeadKeys(keys: words.keys) }
                if !words.rest.isEmpty { Text(rest).foregroundStyle(.secondary) }
            }
            .font(font)
            .monospacedDigit()
            .lineLimit(1)
        }
    }
}

/// A shortcut's keys among a header's words, as tall as its capitals need.
private struct HeadKeys: View {
    let keys: [String]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(keys.enumerated()), id: \.offset) { key in
                Text(key.element)
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                    .frame(width: 30, height: 30)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(WholeFill.selected))
            }
        }
        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 10 }
    }
}

#if DEBUG
    /// Flips between the layouts in the running window.
    struct HeaderIdeaSwitch: View {
        var body: some View {
            @Bindable var ideas = HeaderIdeas.shared
            if !StatusItemController.hidden {
                SegmentedControl(
                    items: HeaderIdea.allCases.map { .init(value: $0, title: $0.label) }, selection: $ideas.idea,
                    label: "Layout"
                )
                .padding(12)
            }
        }
    }
#endif
