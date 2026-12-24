import Testing

@testable import WholeKit

struct SweepSelectionTests {
    @Test func everyRowOnTheWayTurnsToWhatTheFirstTurnedTo() throws {
        let sweep = try #require(SweepSelection([true, true, false, true], from: 0))
        #expect(!sweep.value)
        #expect(sweep.rows(to: 0) == [false, true, false, true])
        #expect(sweep.rows(to: 3) == [false, false, false, false])
    }

    @Test func goingBackRestoresTheOthers() throws {
        let sweep = try #require(SweepSelection([false, true, false], from: 2))
        #expect(sweep.rows(to: 0) == [true, true, true])
        #expect(sweep.rows(to: 2) == [false, true, true])
    }

    @Test func thePointerPastTheListStaysOnItsEnds() throws {
        let sweep = try #require(SweepSelection([true, true], from: 1))
        #expect(sweep.rows(to: 9) == [true, false])
        #expect(sweep.rows(to: -3) == [false, false])
        #expect(SweepSelection([], from: 0) == nil)
    }
}

@Test func foldedRowPreservesMixedSelectionOutsideSweep() throws {
    let drag = try #require(ItemSweep([["a"], ["b", "c"]], excluded: ["b"], from: 0))
    #expect(drag.excluded(to: 0) == ["a", "b"])
    #expect(drag.excluded(to: 1) == ["a", "b", "c"])
    #expect(drag.excluded(to: 0) == ["a", "b"])
}
