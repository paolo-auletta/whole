import CoreGraphics

/// The smooth line of a trend's chart: a cubic through every reading that never rises above or falls below the two
/// readings it's between, so smoothing never draws a peak that wasn't read (Fritsch and Carlson's monotone cubic).
public enum ChartCurve {
    /// The curve's slope at each point, for points in order of `x`. Flat at a peak and a dip.
    public static func slopes(_ points: [CGPoint]) -> [CGFloat] {
        guard points.count > 1 else { return points.map { _ in 0 } }
        let steps = zip(points, points.dropFirst()).map { a, b in b.x > a.x ? (b.y - a.y) / (b.x - a.x) : 0 }
        return points.indices.map { index in
            guard index > 0 else { return steps[0] }
            guard index < steps.count else { return steps[index - 1] }
            let (before, after) = (steps[index - 1], steps[index])
            guard before * after > 0 else { return 0 }
            // At most three times the gentler side's: enough to keep both sides monotone.
            let mean = (before + after) / 2
            let limit = 3 * min(abs(before), abs(after))
            return min(max(mean, -limit), limit)
        }
    }
}
