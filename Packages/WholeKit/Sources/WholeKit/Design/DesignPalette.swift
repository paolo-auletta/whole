import Foundation

/// The colors of Whole's design system that paint text, and the surfaces that text sits on, as sRGB values: the app's
/// `WholeColors` reads its text steps from here, so the contrast test (`DesignPaletteTests`) checks the very values the
/// app draws (docs/design/README.md, "Color").
///
/// The app's tokens are SwiftUI colors, which a test can't resolve; these are the plain numbers behind them. A text
/// color is light and dark steps (`Step`); a surface is what's under the text in each appearance. Glass is
/// translucent, so its surface is an estimate on the dark side of what was measured (`glass`), leaving room for a
/// wallpaper behind it.
public enum DesignPalette {
    /// A color's light and dark steps, `0xRRGGBB`.
    public struct Step: Sendable, Equatable {
        public let light: UInt32
        public let dark: UInt32

        public init(light: UInt32, dark: UInt32) {
            self.light = light
            self.dark = dark
        }
    }

    /// A surface text sits on, in each appearance.
    public struct Surface: Sendable, Equatable {
        public let name: String
        public let step: Step
    }

    // MARK: Hues

    // macOS's own system colors a step softer: 75 % of their chroma, and a fifth of the way to one lightness (Oklab), so
    // the yellow doesn't glare and the hues still read apart. At the system's strength the small ticks looked neon;
    // at 75 % opacity the warm ones turned brown on dark. The disk bar alone keeps the system's.
    public static let red = Step(light: 0xe95e57, dark: 0xea645e)
    public static let orange = Step(light: 0xe89354, dark: 0xe99859)
    public static let yellow = Step(light: 0xe8c356, dark: 0xe9cc5a)
    public static let green = Step(light: 0x5ebd6d, dark: 0x60c66f)
    public static let blue = Step(light: 0x438ee6, dark: 0x4796e7)
    /// From `systemIndigo` 35 % toward `systemPurple`.
    public static let violet = Step(light: 0x8b66d9, dark: 0x9a7be4)

    // MARK: Text colors

    /// The purgeable amount as text: a deeper green than the bar's in light mode.
    public static let purgeableText = Step(light: 0x187533, dark: 0x30d158)
    /// A warning as text (memory pressure, a permission's hint, a low disk's headline): a deeper step of the warning
    /// orange (the system's, `#ff8d28` light), which reads at about 2.3:1 on a pale panel.
    public static let warningText = Step(light: 0xb63e00, dark: 0xff9230)
    /// Something critical as text: a step of the system's red (`#ff383c` light, `#ff4245` dark), deeper on
    /// light and lighter on dark.
    public static let criticalText = Step(light: 0xc41e24, dark: 0xff7a75)

    /// Every color that paints text, by name: each must read at `textContrast` on every surface.
    public static let textColors: [(name: String, step: Step)] = [
        ("purgeableText", purgeableText), ("warningText", warningText), ("criticalText", criticalText),
    ]

    // MARK: Inks

    /// The system's label inks (`labelColor`, `secondaryLabelColor`), as the alpha of black (light) and white (dark)
    /// macOS 27 draws them at. Text is primary or secondary: tertiary reads at about 2:1, so it's for glyphs
    /// (chevrons, an info symbol), never words.
    public static let primaryInk = (light: 0.847, dark: 0.847)
    public static let secondaryInk = (light: 0.498, dark: 0.549)

    /// The selected fill (`WholeFill.selected`, the text color at 8 %): a selected row's. The focus ring and a disabled
    /// label are tested against it as well as against the bare surfaces (a capsule's glass is one of them, `glass`).
    public static let controlFill = 0.08
    /// The keyboard focus ring (`WholeColors.focus`): the text color at this opacity. Quiet on purpose: the selected
    /// fill already marks the row, and the ring only says the list has the keyboard's focus, so it sits below WCAG's
    /// 3:1 for non-text parts, at `focusRingContrast` (about 2:1) against a selected row on every surface. 45 %, the
    /// least that reached 3:1, read too hard next to the monochrome rows.
    public static let focusRing = 0.30
    /// A primary capsule's fill at rest (`WholeFill.contrast`, the text color at 88 %), whose label is the window's
    /// own color (`WholeColors.onContrast`).
    public static let contrastFill = 0.88

    // MARK: Surfaces

    /// The window's background (`windowBackgroundColor`): white and `#1e1e1e` on macOS 27.
    public static let window = Surface(name: "window", step: Step(light: 0xffffff, dark: 0x1e1e1e))
    /// A quiet box on the window (`quietBox()`: the surface fill, the text color at 4.5 %).
    public static let quietBox = Surface(
        name: "quiet box",
        step: Step(
            light: composite(0x000000, alpha: 0.045, over: 0xffffff),
            dark: composite(0xffffff, alpha: 0.045, over: 0x1e1e1e)))
    /// The popover's and the window bar's glass: measured at about `#f6f6f6` and `#2b2e2f` over a plain window; set
    /// darker in light mode and lighter in dark mode, for a wallpaper behind it.
    public static let glass = Surface(name: "glass", step: Step(light: 0xe6e6e6, dark: 0x333333))

    public static let surfaces = [window, quietBox, glass]

    // MARK: Thresholds

    /// The least contrast for text (WCAG AA for normal text).
    public static let textContrast = 4.5
    /// The least contrast for a control's label that's disabled, or a secondary ink macOS sets (WCAG AA for large
    /// text and UI parts): readable, though quieter than text.
    public static let quietContrast = 3.0
    /// The least contrast for the keyboard focus ring against a selected row (`focusRing`): a deliberate step below
    /// `quietContrast`, since the selection's fill is what marks the row and the ring is a quiet second cue.
    public static let focusRingContrast = 2.0

    // MARK: Math

    /// WCAG's contrast ratio between two opaque colors, 1 to 21.
    public static func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        let (la, lb) = (luminance(a), luminance(b))
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    /// WCAG's relative luminance of an sRGB color.
    public static func luminance(_ color: UInt32) -> Double {
        func linear(_ shift: UInt32) -> Double {
            let channel = Double((color >> shift) & 0xff) / 255
            return channel <= 0.04045 ? channel / 12.92 : ((channel + 0.055) / 1.055).pow(2.4)
        }
        return 0.2126 * linear(16) + 0.7152 * linear(8) + 0.0722 * linear(0)
    }

    /// `ink` at `alpha` over the opaque `background`, as the color the eye gets.
    public static func composite(_ ink: UInt32, alpha: Double, over background: UInt32) -> UInt32 {
        func channel(_ shift: UInt32) -> UInt32 {
            let top = Double((ink >> shift) & 0xff)
            let bottom = Double((background >> shift) & 0xff)
            return UInt32((top * alpha + bottom * (1 - alpha)).rounded()) << shift
        }
        return channel(16) | channel(8) | channel(0)
    }
}

extension Double {
    fileprivate func pow(_ exponent: Double) -> Double { Foundation.pow(self, exponent) }
}
