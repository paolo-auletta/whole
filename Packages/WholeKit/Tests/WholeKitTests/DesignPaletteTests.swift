import Testing

@testable import WholeKit

/// Every color that paints text reads on every surface it can sit on, in light and dark (docs/design/README.md,
/// "Color"). The app's `WholeColors` takes its text steps from `DesignPalette`, so these are the values it draws.
@Suite struct DesignPaletteTests {
    @Test func contrastMatchesWCAG() {
        #expect(DesignPalette.contrast(0x000000, 0xffffff).rounded() == 21)
        #expect(DesignPalette.contrast(0x777777, 0xffffff) > 4.47 && DesignPalette.contrast(0x777777, 0xffffff) < 4.49)
        #expect(DesignPalette.contrast(0x123456, 0x123456) == 1)
        #expect(DesignPalette.composite(0x000000, alpha: 0.5, over: 0xffffff) == 0x808080)
    }

    @Test func textColorsReadOnEverySurface() {
        for (name, step) in DesignPalette.textColors {
            for surface in DesignPalette.surfaces {
                let light = DesignPalette.contrast(step.light, surface.step.light)
                let dark = DesignPalette.contrast(step.dark, surface.step.dark)
                #expect(light >= DesignPalette.textContrast, "\(name) on the light \(surface.name): \(light)")
                #expect(dark >= DesignPalette.textContrast, "\(name) on the dark \(surface.name): \(dark)")
            }
        }
    }

    /// The system's primary ink is text at full contrast; its secondary one, macOS's own, reads at the quieter
    /// threshold at least (about 4:1 on a light window, 5:1 on a dark one).
    @Test func inksReadOnEverySurface() {
        for surface in DesignPalette.surfaces {
            for (ink, threshold) in [
                (DesignPalette.primaryInk, DesignPalette.textContrast),
                (DesignPalette.secondaryInk, DesignPalette.quietContrast),
            ] {
                let light = DesignPalette.composite(0x000000, alpha: ink.light, over: surface.step.light)
                let dark = DesignPalette.composite(0xffffff, alpha: ink.dark, over: surface.step.dark)
                #expect(DesignPalette.contrast(light, surface.step.light) >= threshold, "light \(surface.name)")
                #expect(DesignPalette.contrast(dark, surface.step.dark) >= threshold, "dark \(surface.name)")
            }
        }
    }

    /// A disabled label (the secondary ink) stays readable at the quieter threshold on a fill over every surface, as
    /// well as on the bare glass a disabled capsule shows (`inksReadOnEverySurface`).
    @Test func disabledControlsStayReadable() {
        for surface in DesignPalette.surfaces {
            let lightFill = DesignPalette.composite(
                0x000000, alpha: DesignPalette.controlFill, over: surface.step.light)
            let darkFill = DesignPalette.composite(0xffffff, alpha: DesignPalette.controlFill, over: surface.step.dark)
            let lightInk = DesignPalette.composite(0x000000, alpha: DesignPalette.secondaryInk.light, over: lightFill)
            let darkInk = DesignPalette.composite(0xffffff, alpha: DesignPalette.secondaryInk.dark, over: darkFill)
            let light = DesignPalette.contrast(lightInk, lightFill)
            let dark = DesignPalette.contrast(darkInk, darkFill)
            #expect(light >= DesignPalette.quietContrast, "disabled on the light \(surface.name): \(light)")
            #expect(dark >= DesignPalette.quietContrast, "disabled on the dark \(surface.name): \(dark)")
        }
    }

    /// A primary capsule's label, the window's color on the text color at 88 %, reads as text on every surface.
    @Test func contrastCapsuleLabelReads() {
        for surface in DesignPalette.surfaces {
            let lightFill = DesignPalette.composite(
                0x000000, alpha: DesignPalette.contrastFill, over: surface.step.light)
            let darkFill = DesignPalette.composite(0xffffff, alpha: DesignPalette.contrastFill, over: surface.step.dark)
            let light = DesignPalette.contrast(DesignPalette.window.step.light, lightFill)
            let dark = DesignPalette.contrast(DesignPalette.window.step.dark, darkFill)
            #expect(light >= DesignPalette.textContrast, "primary capsule on the light \(surface.name): \(light)")
            #expect(dark >= DesignPalette.textContrast, "primary capsule on the dark \(surface.name): \(dark)")
        }
    }

    /// The focus ring, the text color at 30 %, reads at `focusRingContrast` (2:1) against a selected row (the control
    /// fill) on every surface: neutral and quiet, and still a visible ring. It's below `quietContrast` on purpose (the
    /// selected fill marks the row; the ring only says the list has focus): at 30 % it's about 2.05:1 on light glass,
    /// its weakest, and 2.6:1 on a dark window.
    @Test func focusRingIsVisible() {
        for surface in DesignPalette.surfaces {
            let lightRow = DesignPalette.composite(0x000000, alpha: DesignPalette.controlFill, over: surface.step.light)
            let darkRow = DesignPalette.composite(0xffffff, alpha: DesignPalette.controlFill, over: surface.step.dark)
            let lightRing = DesignPalette.composite(0x000000, alpha: DesignPalette.focusRing, over: lightRow)
            let darkRing = DesignPalette.composite(0xffffff, alpha: DesignPalette.focusRing, over: darkRow)
            let light = DesignPalette.contrast(lightRing, lightRow)
            let dark = DesignPalette.contrast(darkRing, darkRow)
            #expect(light >= DesignPalette.focusRingContrast, "focus ring on the light \(surface.name): \(light)")
            #expect(dark >= DesignPalette.focusRingContrast, "focus ring on the dark \(surface.name): \(dark)")
        }
    }
}
