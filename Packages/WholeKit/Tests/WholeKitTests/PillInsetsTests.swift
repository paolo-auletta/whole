import CoreGraphics
import Testing

@testable import WholeKit

struct PillInsetsTests {
    /// The post's own button: a 24 pt line with 8 pt above and below, 16 pt at the sides.
    private func sample(radius: CGFloat) -> PillInsets {
        PillInsets(height: 40, radius: radius, padding: 16)
    }

    @Test func textGetsBackHalfOfWhatTheCurveTakes() {
        #expect(abs(sample(radius: .infinity).inset(.text) - 18.15) < 0.01)
        #expect(sample(radius: 0).inset(.text) == 16)
        // Small corners take little: by the square of the radius.
        #expect(abs(sample(radius: 10).inset(.text) - 16.54) < 0.01)
    }

    @Test func bothEndsLookTheSame() {
        let insets = sample(radius: .infinity)
        #expect(insets.inset(.text) - insets.inset(.icon(24)) == 2)
        // A small icon is never closer to the end than to the top.
        #expect(insets.inset(.icon(2)) == 19)
    }

    @Test func anIconIsAsFarFromTheTextAsFromTheTop() {
        #expect(sample(radius: .infinity).gap(beside: 24) == 7)
        #expect(sample(radius: .infinity).gap(beside: 60) == 0)
        #expect(sample(radius: .infinity).gap(beside: 10) == 9)
    }

    @Test func somethingWithItsOwnInsetGetsNone() {
        #expect(sample(radius: 20).inset(.flush) == 0)
    }

    @Test func aRoundCornerTakesAllAtItsSideAndNothingPastIt() {
        #expect(PillInsets.cut(at: 0, radius: 17) == 17)
        #expect(abs(PillInsets.cut(at: 1.5, radius: 17) - 10.02) < 0.01)
        #expect(PillInsets.cut(at: 17, radius: 17) == 0)
        #expect(PillInsets.cut(at: 40, radius: 17) == 0)
        #expect(PillInsets.cut(at: 0, radius: 0) == 0)
    }
}
