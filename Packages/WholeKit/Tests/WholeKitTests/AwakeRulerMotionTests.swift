import Foundation
import Testing

@testable import WholeKit

struct AwakeRulerMotionTests {
    private static let pitch = 8.0

    /// A swipe at a steady speed (points a second) and the momentum the system sends after it. Returns the end time.
    @discardableResult
    private func swipe(
        _ motion: inout AwakeRulerMotion, speed: Double, for length: Double = 0.15, momentum: Bool = true,
        from start: Double = 0
    ) -> Double {
        let frame = 1.0 / 60
        var time = start
        motion.touch(at: time)
        while time < start + length {
            time += frame
            motion.scroll(by: speed * frame, pitch: Self.pitch, at: time, momentum: false)
        }
        motion.endScroll(momentum: false)
        var speed = speed
        while momentum, abs(speed) > 5 {
            time += frame
            speed *= exp(-4 * frame)
            motion.scroll(by: speed * frame, pitch: Self.pitch, at: time, momentum: true)
            motion.advance(by: motion.needsFrames ? frame : 0)
        }
        if momentum { motion.endScroll(momentum: true) }
        return time
    }

    private func rest(_ motion: inout AwakeRulerMotion) -> Int {
        for _ in 0..<1200 where motion.needsFrames { motion.advance(by: 1.0 / 120) }
        #expect(motion.phase == .resting)
        return motion.minutes
    }

    @Test func slowScrollFollowsTheFingersPointForPoint() {
        var motion = AwakeRulerMotion(minutes: 60)
        motion.touch(at: 0)
        for index in 1...40 {
            motion.scroll(by: 1, pitch: Self.pitch, at: Double(index) / 60, momentum: false)
        }
        #expect(abs(motion.position - 85) < 0.001)
        #expect(motion.minutes == 85)
    }

    @Test func fasterAndLongerSwipesGoFurther() {
        func travel(_ speed: Double, _ length: Double = 0.15) -> Int {
            var motion = AwakeRulerMotion(minutes: 60)
            swipe(&motion, speed: speed, for: length)
            return rest(&motion) - 60
        }
        let (slow, medium, fast) = (travel(200), travel(1000), travel(3000))
        #expect(slow > 0 && medium > 4 * slow)
        // More than the speed alone gives.
        #expect(fast > 3 * medium)
        #expect(travel(1000, 0.4) > medium)
    }

    @Test func repeatedFastSwipesBuildUp() {
        var motion = AwakeRulerMotion(minutes: 5)
        var time = 0.0
        var travels: [Double] = []
        for _ in 0..<4 {
            let start = motion.position
            time = swipe(&motion, speed: 2500, for: 0.7, momentum: false, from: time + 0.1)
            travels.append(motion.position - start)
        }
        #expect(travels[3] > 2 * travels[0], "\(travels)")
    }

    @Test func aFlickNeverJumpsOrTurnsBack() {
        var motion = AwakeRulerMotion(minutes: 60)
        let frame = 1.0 / 60
        var (time, speed, last, step) = (0.0, 1500.0, 60.0, 0.0)
        motion.touch(at: 0)
        for index in 0..<240 {
            time += frame
            if index >= 10 { speed *= exp(-4 * frame) }
            if index == 10 { motion.endScroll(momentum: false) }
            // The frame clock takes over from the event that hands over to it, a frame later.
            let gliding = motion.needsFrames
            motion.scroll(by: speed * frame, pitch: Self.pitch, at: time, momentum: index >= 10)
            if gliding { motion.advance(by: frame) }
            let moved = motion.position - last
            #expect(moved > -0.05)
            // Once coasting it only slows down.
            if index > 12 { #expect(moved <= step + 0.1, "\(index)") }
            (last, step) = (motion.position, moved)
        }
        #expect(motion.phase == .resting)
        #expect(motion.minutes.isMultiple(of: 5))
    }

    @Test func touchingCatchesAMovingRuler() {
        var motion = AwakeRulerMotion(minutes: 600)
        motion.grab()
        motion.release(velocity: 2000, pitch: Self.pitch)
        for _ in 0..<10 { motion.advance(by: 1.0 / 60) }
        let caught = motion.position
        motion.touch(at: 1)
        motion.advance(by: 1.0 / 60)
        #expect(motion.position == caught && motion.velocity == 0)
        // Momentum still arriving from before a drag is dropped.
        motion.grab()
        motion.scroll(by: 50, pitch: Self.pitch, at: 1.1, momentum: true)
        #expect(motion.position == caught)
    }

    @Test func dragGlidesOnAndRestsOnAMark() {
        var motion = AwakeRulerMotion(minutes: 60)
        motion.grab()
        motion.drag(to: 16, pitch: Self.pitch)
        #expect(motion.position == 70)
        motion.release(velocity: 0, pitch: Self.pitch)
        #expect(rest(&motion) == 70)
        motion.grab()
        motion.release(velocity: 800, pitch: Self.pitch)
        // 800 points a second is 500 minutes a second: about 167 more at its rate.
        let end = rest(&motion)
        #expect((235...240).contains(end))
    }

    @Test func endsGiveThenSpringBack() {
        for (start, points, end) in [(10, -400.0, 5), (10070, 400.0, 10080)] {
            var motion = AwakeRulerMotion(minutes: start)
            motion.grab()
            motion.drag(to: points, pitch: Self.pitch)
            #expect(abs(motion.position - Double(end)) < 35)
            #expect(motion.minutes == end)
            motion.release(velocity: points * 5, pitch: Self.pitch)
            #expect(rest(&motion) == end)
        }
    }

    @Test func exactLengthsStayExact() {
        var motion = AwakeRulerMotion(minutes: 58)
        #expect(motion.minutes == 58)
        #expect(motion.mark(after: 1) == 60 && motion.mark(after: -1) == 55)
        motion.go(to: 59)
        #expect(motion.phase == .resting && motion.position == 59)
        motion.go(to: 0)
        #expect(motion.minutes == 1)
    }

    @Test func aWheelsNotchesShowAtOnceAndAddUp() {
        var motion = AwakeRulerMotion(minutes: 60)
        motion.go(to: motion.mark(after: 1), eased: true)
        motion.advance(by: 1.0 / 60)
        #expect(motion.minutes == 65 && motion.position < 65)
        motion.go(to: motion.mark(after: 2), eased: true)
        #expect(rest(&motion) == 75)
    }

    @Test func touchingWithoutMovingKeepsAnExactLength() {
        var motion = AwakeRulerMotion(minutes: 58)
        motion.touch(at: 0)
        #expect(motion.minutes == 58)
        motion.endScroll(momentum: false)
        #expect(motion.phase == .resting && motion.minutes == 58)
        motion.grab()
        motion.release(velocity: 0, pitch: Self.pitch)
        #expect(motion.phase == .resting && motion.minutes == 58)
        // Catching a moving ruler does rest it on a mark.
        motion.grab()
        motion.release(velocity: 0, pitch: Self.pitch)
        motion.grab()
        motion.drag(to: 4, pitch: Self.pitch)
        motion.release(velocity: 0, pitch: Self.pitch)
        #expect(rest(&motion) == 60)
    }

    @Test func reducedMotionStopsAtOnce() {
        var motion = AwakeRulerMotion(minutes: 60)
        motion.reduced = true
        motion.grab()
        motion.drag(to: 17, pitch: Self.pitch)
        motion.release(velocity: 3000, pitch: Self.pitch)
        #expect(motion.phase == .resting && motion.minutes == 70)
        // The trackpad's momentum doesn't carry it on either.
        swipe(&motion, speed: 200, for: 0.1)
        let stopped = motion.minutes
        motion.scroll(by: 40, pitch: Self.pitch, at: 9, momentum: true)
        #expect(motion.phase == .resting && motion.minutes == stopped && stopped < 90)
    }
}
