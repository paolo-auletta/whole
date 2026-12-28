import Testing
import WholeKit

struct AwakeRulerTests {
    @Test func manualEntry() {
        for text in ["335", "5:35", "5h35", "5 h 35 min", "5h35m"] {
            #expect(AwakeRuler.parse(text) == 335)
        }
        for text in ["", "0", "1:60", "1:", "168:01", "∞", "1::5", "9999999999999999999999:10"] {
            #expect(AwakeRuler.parse(text) == nil)
        }
        for minutes in [1, 59, 60, 61, 1440, 10079, 10080] {
            #expect(AwakeRuler.parse(AwakeRuler.label(minutes)) == minutes)
        }
    }

    @Test func dragPreservesMinuteOffsetAndClamps() {
        #expect(AwakeRuler.dragged(from: 58, by: 0.49) == 58)
        #expect(AwakeRuler.dragged(from: 58, by: 0.5) == 63)
        #expect(AwakeRuler.dragged(from: 63, by: -1) == 58)
        #expect(AwakeRuler.dragged(from: 4, by: -1) == 1)
        #expect(AwakeRuler.dragged(from: 10079, by: 2) == 10080)
    }
}
