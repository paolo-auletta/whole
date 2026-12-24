import CoreGraphics
import Testing

@testable import WholeKit

struct ChartCurveTests {
    /// The cubic between two points, as the chart draws it.
    private func values(_ points: [CGPoint], _ index: Int) -> [CGFloat] {
        let slopes = ChartCurve.slopes(points)
        let (a, b) = (points[index], points[index + 1])
        let third = (b.x - a.x) / 3
        let (p, q) = (a.y + third * slopes[index], b.y - third * slopes[index + 1])
        return stride(from: 0, through: 1, by: 0.02).map { t in
            let s = 1 - t
            return s * s * s * a.y + 3 * s * s * t * p + 3 * s * t * t * q + t * t * t * b.y
        }
    }

    @Test func staysBetweenItsReadings() {
        // Uneven spacing too: readings come 3 s apart, then 1 s apart while a trend is open.
        let points = [(0, 5), (3, 5), (6, 40), (7, 41), (8, 2), (11, 2), (12, 90), (15, 30), (18, 29)]
            .map { CGPoint(x: $0.0, y: $0.1) }
        for index in points.indices.dropLast() {
            let (low, high) = (min(points[index].y, points[index + 1].y), max(points[index].y, points[index + 1].y))
            #expect(values(points, index).allSatisfy { $0 >= low - 1e-9 && $0 <= high + 1e-9 })
        }
    }

    @Test func flatAtPeaksAndStraightOnALine() {
        #expect(ChartCurve.slopes([.init(x: 0, y: 0), .init(x: 1, y: 4), .init(x: 2, y: 1)])[1] == 0)
        #expect(ChartCurve.slopes([.init(x: 0, y: 0), .init(x: 1, y: 2), .init(x: 3, y: 6)]) == [2, 2, 2])
    }

    @Test func shortAndRepeatedPoints() {
        #expect(ChartCurve.slopes([]) == [])
        #expect(ChartCurve.slopes([.init(x: 1, y: 3)]) == [0])
        #expect(ChartCurve.slopes([.init(x: 1, y: 3), .init(x: 1, y: 9)]) == [0, 0])
    }
}
