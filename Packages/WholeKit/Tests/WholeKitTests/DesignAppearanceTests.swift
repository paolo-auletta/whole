import Foundation
import Testing

@testable import WholeKit

struct DesignAppearanceTests {
    @Test func defaults() {
        #expect(CornerMetrics().style == .squircle)
        #expect(SurfaceStyle.allCases == [.glass, .classic])
        #expect(SurfaceStyle(rawValue: "glass") == .glass)
        #expect(SurfaceStyle(rawValue: "classic") == .classic)
        #expect(SurfaceStyle.glass.title == "Liquid Glass")
        #expect(SurfaceStyle.classic.title == "Classic")
        #expect(AppearanceMode.allCases == [.system, .light, .dark])
        #expect(AppearanceMode(rawValue: "dark") == .dark)
    }
    @Test(arguments: CornerStyle.allCases) func concentric(style: CornerStyle) {
        let metrics = CornerMetrics(style)
        #expect(metrics.panel == (style == .squircle ? 18 : 12))
        #expect(style == .squircle || metrics.card == 6 && metrics.row == 4)
        #expect(metrics.panel - metrics.edgeInset == metrics.card)
        #expect(metrics.control + metrics.barPadding == metrics.bar)
        #expect(metrics.compactRow == metrics.card)
        #expect(max(4, metrics.control - metrics.shortcutPaddingTrailing) == metrics.keycap)
        #expect(metrics.control - metrics.segmentInset == metrics.segmentInner)
        #expect(CornerMetrics.concentric(outer: 2, inset: 6) == 4)
        #expect(CornerMetrics.concentric(outer: 2, inset: 6, minimum: 1) == 1)
    }
}
