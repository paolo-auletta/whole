import CoreGraphics
import Testing

@testable import WholeKit

struct WindowGridTests {
    @Test(arguments: [200.0, 720, 736, 860, 960, 2200])
    func columnFitsAndCenters(width: Double) {
        let grid = WindowGrid(width: width)
        #expect(grid.column <= WindowGrid.maxColumn)
        #expect(grid.side >= WindowGrid.margin)
        #expect(abs(grid.column + 2 * grid.side - width) < 0.001)
    }

    @Test func theColumnStopsAtItsWidest() {
        #expect(WindowGrid(width: 720).column == 664)
        #expect(WindowGrid(width: 1140).column == 720)
        #expect(WindowGrid(width: 1140).side == 210)
    }

    @Test func fixedWindowFitsVisibleScreenAndRegainsPreferredSize() {
        let preferred = CGSize(width: 1140, height: 760)
        let saved = CGRect(origin: .zero, size: preferred)
        for screen in [
            CGRect(x: -1024, y: 30, width: 1024, height: 665), CGRect(x: 0, y: 85, width: 1280, height: 722),
        ] {
            let frame = WindowGrid.fittedFrame(saved, preferred: preferred, visible: screen)
            #expect(screen.contains(frame))
            #expect(frame.width == min(screen.width, preferred.width))
            #expect(frame.height == screen.height)
            let large = CGRect(x: 0, y: 0, width: 1710, height: 1050)
            let restored = WindowGrid.fittedFrame(frame, preferred: preferred, visible: large)
            #expect(large.contains(restored) && restored.size == preferred)
        }
        #expect(WindowGrid.fittedFrame(saved, preferred: preferred, visible: .zero) == saved)
        let large = CGRect(x: 0, y: 0, width: 1710, height: 1050)
        let alreadyFitting = CGRect(x: 240, y: 180, width: 1140, height: 760)
        #expect(WindowGrid.fittedFrame(alreadyFitting, preferred: preferred, visible: large) == alreadyFitting)
        let oversized = CGRect(x: 120, y: 50, width: 1400, height: 900)
        let shrunk = WindowGrid.fittedFrame(oversized, preferred: preferred, visible: large)
        #expect(shrunk.minX == oversized.minX && shrunk.maxY == oversized.maxY && shrunk.size == preferred)
    }

    @Test func degenerateWidths() {
        #expect(WindowGrid(width: -10).column == 0)
        #expect(WindowGrid(width: 0).side == 0)
        #expect(WindowGrid(width: .nan).column == 0)
        #expect(WindowGrid(width: .infinity).column == 0)
    }
}
