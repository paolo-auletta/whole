import Testing
import WholeKit

@Suite struct CPULoadTests {
    @Test func loadIsBusyShareOfElapsedTicks() {
        let old = CPUTicks(user: 100, system: 50, idle: 800, nice: 50)
        let new = CPUTicks(user: 160, system: 70, idle: 900, nice: 70)
        // busy = 60 + 20 + 20 = 100, idle = 100
        #expect(CPUTicks.load(from: old, to: new) == 0.5)
    }

    @Test func loadSurvivesCounterWrap() {
        let old = CPUTicks(user: .max - 9, system: 0, idle: .max - 29, nice: 0)
        let new = CPUTicks(user: 10, system: 0, idle: 10, nice: 0)
        // user advanced 20 ticks across the wrap, idle 40.
        #expect(CPUTicks.load(from: old, to: new) == 20.0 / 60.0)
    }

    @Test func loadIsNilWhenNoTicksElapsed() {
        let ticks = CPUTicks(user: 1, system: 2, idle: 3, nice: 4)
        #expect(CPUTicks.load(from: ticks, to: ticks) == nil)
    }

    @Test func fullyIdleAndFullyBusy() {
        let zero = CPUTicks(user: 0, system: 0, idle: 0, nice: 0)
        #expect(CPUTicks.load(from: zero, to: CPUTicks(user: 0, system: 0, idle: 10, nice: 0)) == 0)
        #expect(CPUTicks.load(from: zero, to: CPUTicks(user: 5, system: 5, idle: 0, nice: 0)) == 1)
    }

    @Test func resetStartsANewBaseline() {
        var sensor = CPULoadSensor()
        _ = sensor.sample()
        sensor.reset()
        #expect(sensor.sample() == nil)  // Only a baseline, like the first call.
    }

    @Test func sensorReadsTheHost() {
        var sensor = CPULoadSensor()
        #expect(sensor.sample() == nil)  // First call only primes.
        if let load = sensor.sample() {  // Nil if no tick elapsed in between.
            #expect((0...1).contains(load))
        }
    }
}
