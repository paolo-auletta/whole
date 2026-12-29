import Foundation

/// How the duration ruler moves: under the fingers point for point, on with their momentum, then to rest on a mark.
///
/// Distances come in points of the ruler's travel, positive toward more time, and times in seconds on any one clock.
/// Pure: the view feeds it events and a frame clock, and draws `position`.
public struct AwakeRulerMotion: Sendable, Equatable {
    public enum Phase: Sendable, Equatable {
        case resting
        /// Held by a drag or by fingers on the trackpad.
        case held
        /// Moved by the trackpad's own momentum events.
        case coasting
        /// Slowing down by itself, at `rate`, so that it stops right on `target`.
        case gliding(target: Double, rate: Double)
        /// On a critically damped spring to `target`.
        case settling(target: Double)
    }

    /// The minutes under the marker, between marks while it moves. Past an end it gives less and less.
    public var position: Double { Self.banded(raw) }
    /// Minutes per second, smoothed.
    public private(set) var velocity = 0.0
    public private(set) var phase = Phase.resting

    private var raw: Double
    /// The exact length it came to rest on, which may be off the marks (typed, or by the arrow keys).
    private var rest: Int
    private var grabbedAt = 0.0
    private var lastEvent: Double?
    /// The fingers' own speed, in points per second, and for how long they've kept it up.
    private var speed = 0.0
    private var run = 0.0
    /// The rest of this momentum is dropped: the ruler is already coming to rest.
    private var spent = false
    /// Touched at rest and not moved since: letting go leaves an exact length (58 min) as it was.
    private var untouched = false
    /// Settling to a length that was asked for, which shows at once.
    private var asked = false

    public static let step = Double(AwakeRuler.minutesPerTick)
    public static let range = step...Double(AwakeDuration.maximum)
    /// Reduce Motion: it still follows the fingers, but comes to rest at once.
    public var reduced = false

    public init(minutes: Int) {
        raw = Double(minutes)
        rest = minutes
    }

    public var isMoving: Bool { phase != .resting }
    /// Whether a frame clock has anything to do: held or coasting, the events move it.
    public var needsFrames: Bool {
        switch phase {
        case .gliding, .settling: true
        case .resting, .held, .coasting: false
        }
    }

    /// The length to show and start with: the mark nearest the marker, or the exact one it's resting on or going to.
    public var minutes: Int {
        switch phase {
        case .resting: rest
        case .held where untouched: rest
        case .settling(let target) where asked || abs(target - raw) < Self.step / 2: Int(target)
        default: Int(Self.mark(raw))
        }
    }

    // MARK: Trackpad

    /// Fingers touched down: they catch a moving ruler where it is. A quick next swipe keeps the run going.
    public mutating func touch(at time: Double) {
        if let lastEvent, time - lastEvent > Self.runGap { run = 0 }
        hold()
        velocity = 0
        speed = 0
        lastEvent = time
        spent = false
    }

    public mutating func scroll(by points: Double, pitch: Double, at time: Double, momentum: Bool) {
        if momentum {
            guard !spent, !reduced else { return }
            phase = .coasting
        } else if phase != .held {
            touch(at: time)
        }
        if points != 0 { untouched = false }
        let interval = min(max(time - (lastEvent ?? time), 1.0 / 240), 0.1)
        lastEvent = time
        let smoothing = 1 - exp(-interval / 0.04)
        speed += (abs(points) / interval - speed) * smoothing
        run = speed > Self.fast.lowerBound ? run + interval : max(0, run - interval)
        let distance = points * Self.gain(speed: speed, run: run) / pitch * Self.step
        // The system's momentum is smooth already; the fingers aren't.
        velocity += (distance / interval - velocity) * (momentum ? 1 - exp(-interval / 0.015) : smoothing)
        raw += distance
        guard momentum else { return }
        if !Self.range.contains(raw) {
            spent = true
            settle()
        } else if abs(velocity) < Self.landingSpeed {
            // The end of a flick would stop anywhere: aim it at the mark it's heading for.
            spent = true
            glide(rate: Self.momentumRate)
        }
    }

    /// The fingers left, or the momentum ran out. Momentum that follows takes over from here.
    public mutating func endScroll(momentum: Bool) {
        if momentum {
            guard !spent else { return }
            spent = true
        }
        settle()
    }

    // MARK: Drag

    public mutating func grab() {
        hold()
        velocity = 0
        grabbedAt = raw
        spent = true
    }

    public mutating func drag(to points: Double, pitch: Double) {
        if points != 0 { untouched = false }
        raw = grabbedAt + points / pitch * Self.step
    }

    public mutating func release(velocity points: Double, pitch: Double) {
        velocity = points / pitch * Self.step
        if Self.range.contains(raw) { glide(rate: Self.deceleration) } else { settle() }
    }

    // MARK: Steps

    private mutating func hold() {
        if phase != .held { untouched = phase == .resting }
        phase = .held
    }

    /// Goes to an exact length: at once from the keyboard, VoiceOver or a typed one, and on the spring for a wheel's
    /// notch (`eased`), keeping the speed it has.
    public mutating func go(to minutes: Int, eased: Bool = false) {
        rest = min(max(1, minutes), AwakeDuration.maximum)
        spent = true
        run = 0
        guard eased, !reduced else { return finish(at: Double(rest)) }
        phase = .settling(target: Double(rest))
        asked = true
    }

    /// Where steps count from: the length it's going to, else the one shown.
    public var destination: Int {
        if case .settling(let target) = phase { return Int(target) }
        return minutes
    }

    /// The next mark in a direction, from `destination`. Between marks the first step lands on one.
    public func mark(after count: Int) -> Int {
        let start = Double(destination) / Self.step
        let base = count > 0 ? start.rounded(.down) : start.rounded(.up)
        return Int(min(max((base + Double(count)) * Self.step, Self.range.lowerBound), Self.range.upperBound))
    }

    // MARK: Frames

    public mutating func advance(by interval: Double) {
        let time = min(max(interval, 0), 0.05)
        switch phase {
        case .resting, .held, .coasting: return
        case .gliding(let target, let rate):
            raw = target + (raw - target) * exp(-rate * time)
            velocity = (target - raw) * rate
            if !Self.range.contains(raw) { settle() } else if abs(raw - target) < 0.1 { finish(at: target) }
        case .settling(let target):
            // The critically damped spring's exact solution, so the frame rate doesn't change its path.
            let omega = 2 * Double.pi / Self.response
            let offset = raw - target
            let drive = velocity + omega * offset
            let decay = exp(-omega * time)
            raw = target + (offset + drive * time) * decay
            velocity = (drive - omega * (offset + drive * time)) * decay
            if abs(raw - target) < 0.02, abs(velocity) < 1 { finish(at: target) }
        }
    }

    private mutating func settle() {
        if untouched { return finish(at: Double(rest)) }
        if reduced { return finish(at: Self.mark(raw)) }
        asked = false
        phase = .settling(target: Self.mark(raw + velocity * Self.projection))
    }

    /// Slows down at about `rate`, a touch more or less so that it stops on a mark. Heading past an end, it keeps the
    /// plain rate and springs back from there.
    private mutating func glide(rate: Double) {
        let distance = velocity / rate
        guard !reduced, abs(distance) > 1.5 * Self.step else { return settle() }
        let landing = raw + distance
        guard Self.range.contains(landing) else { return phase = .gliding(target: landing, rate: rate) }
        let target = Self.mark(landing)
        phase = .gliding(target: target, rate: velocity / (target - raw))
    }

    private mutating func finish(at target: Double) {
        raw = target
        rest = Int(target)
        velocity = 0
        untouched = false
        asked = false
        phase = .resting
    }

    // MARK: Feel

    /// The spring's response, in seconds.
    static let response = 0.3
    /// How a released drag slows down, per second: between UIScrollView's normal (2) and fast (10) rates.
    static let deceleration = 3.0
    /// About how the trackpad's momentum slows down near its end.
    static let momentumRate = 4.0
    /// Below this (minutes a second: ten marks) a flick is aimed at its mark.
    static let landingSpeed = 50.0
    /// Aims a slow release a little ahead, so the spring carries on forward instead of turning back.
    static let projection = 0.05
    /// Points a second: up to the first the ruler moves with the fingers, at the second the gain is full.
    static let fast = 700.0...4000.0
    static let runGap = 0.5

    /// How far the ruler goes for each point of the fingers' travel. Slow is always one for one, for precision. A
    /// faster swipe goes up to twice as far, and swiping fast for longer builds up to six times, to cross days.
    static func gain(speed: Double, run: Double) -> Double {
        let quick = smooth((speed - fast.lowerBound) / (fast.upperBound - fast.lowerBound))
        return 1 + quick * (1 + 4 * smooth((run - 0.8) / 2.2))
    }

    private static func smooth(_ share: Double) -> Double {
        let x = min(max(share, 0), 1)
        return x * x * (3 - 2 * x)
    }

    private static func mark(_ minutes: Double) -> Double {
        min(max((minutes / step).rounded() * step, range.lowerBound), range.upperBound)
    }

    /// Past an end, the distance shown grows ever more slowly, up to six marks. One minute is a real length, so
    /// the short end starts there.
    private static func banded(_ raw: Double) -> Double {
        let room = 6 * step
        func give(_ over: Double) -> Double { over * room * 0.55 / (room + 0.55 * over) }
        if raw < 1 { return 1 - give(1 - raw) }
        if raw > range.upperBound { return range.upperBound + give(raw - range.upperBound) }
        return raw
    }
}
