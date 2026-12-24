import CoreGraphics
import Testing

@testable import WholeKit

struct DockIconPolicyTests {
    private func window(
        _ kind: DockIconPolicy.Window.Kind = .standard, open: Bool = true, normal: Bool = true,
        size: CGSize = CGSize(width: 860, height: 560)
    ) -> DockIconPolicy.Window {
        DockIconPolicy.Window(kind: kind, isOpen: open, isNormalLevel: normal, size: size)
    }

    @Test func noWindowsMeansNoDockIcon() {
        #expect(!DockIconPolicy.showsDockIcon([]))
    }

    @Test func anOpenStandardWindowShowsTheDockIcon() {
        #expect(DockIconPolicy.showsDockIcon([window()]))
    }

    @Test func theMenuBarItemAndItsPanelDontCount() {
        let menuBar = [
            window(.statusBar, size: CGSize(width: 90, height: 24)), window(.panel, normal: false), window(.borderless),
        ]
        #expect(!DockIconPolicy.showsDockIcon(menuBar))
        #expect(DockIconPolicy.showsDockIcon(menuBar + [window()]))
    }

    @Test func onlyStandardWindowsCountWhateverTheirSizeAndLevel() {
        // A normal-level panel or a large status-bar or borderless window is still not one the user works in.
        for kind in [DockIconPolicy.Window.Kind.panel, .statusBar, .borderless] {
            #expect(!DockIconPolicy.showsDockIcon([window(kind, size: CGSize(width: 800, height: 600))]))
        }
    }

    @Test func aClosedWindowDoesntCountButAMinimizedOneDoes() {
        // `isOpen` is true for a window on screen or minimized: the Dock tile has to bring a minimized one back.
        #expect(!DockIconPolicy.showsDockIcon([window(open: false)]))
        #expect(DockIconPolicy.showsDockIcon([window(open: true)]))
    }

    @Test func tinyAndFloatingWindowsDontCount() {
        #expect(!DockIconPolicy.showsDockIcon([window(size: CGSize(width: 99, height: 400))]))
        #expect(!DockIconPolicy.showsDockIcon([window(size: CGSize(width: 400, height: 40))]))
        #expect(DockIconPolicy.showsDockIcon([window(size: CGSize(width: 100, height: 100))]))
        #expect(!DockIconPolicy.showsDockIcon([window(normal: false)]))
    }

    @Test func theIconStaysUntilTheLastRealWindowCloses() {
        let main = window()
        let settings = window(size: CGSize(width: 500, height: 400))
        #expect(DockIconPolicy.showsDockIcon([main, window(.panel)]))
        #expect(DockIconPolicy.showsDockIcon([window(open: false), settings]))
        #expect(!DockIconPolicy.showsDockIcon([window(open: false), window(open: false), window(.panel)]))
    }
}
