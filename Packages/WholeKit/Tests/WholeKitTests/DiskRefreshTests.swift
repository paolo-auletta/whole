import Foundation
import Testing
import WholeKit

@Suite struct DiskRefreshTests {
    @Test(arguments: [UInt64(1_000_000_000), 3_000_000_000])
    func sustainedChangesInEitherDirection(_ changed: UInt64) {
        let now = ContinuousClock.now
        var policy = DiskRefreshPolicy()
        policy.reset(available: 2_000_000_000, afterScan: false, now: now)
        let due1 = policy.due(available: changed, watched: true, now: now)
        #expect(!due1)
        let due2 = policy.due(available: 2_999_999_999, watched: true, now: now + .seconds(10))
        #expect(!due2)
        let due3 = policy.due(available: changed, watched: true, now: now + .seconds(20))
        #expect(!due3)
        let due4 = policy.due(available: changed, watched: true, now: now + .seconds(35))
        #expect(due4)
        policy.reset(available: changed, afterScan: true, now: now + .seconds(36))
        let due5 = policy.due(available: 0, watched: true, now: now + .seconds(40))
        #expect(!due5)
        let due6 = policy.due(available: 0, watched: true, now: now + .seconds(335))
        #expect(!due6)
        let due7 = policy.due(available: 0, watched: true, now: now + .seconds(336))
        #expect(due7)
    }

    @Test func refreshesLessOftenWhileNobodyLooks() {
        let now = ContinuousClock.now
        var policy = DiskRefreshPolicy()
        policy.reset(available: 5_000_000_000, afterScan: true, now: now)
        let first = policy.due(available: 0, watched: false, now: now + .seconds(60))
        #expect(!first)
        let hidden = policy.due(available: 0, watched: false, now: now + .seconds(1_000))
        #expect(!hidden)
        // Opening the page doesn't wait any longer: the change is old by then.
        let shown = policy.due(available: 0, watched: true, now: now + .seconds(1_001))
        #expect(shown)
        let later = policy.due(available: 0, watched: false, now: now + .seconds(1_800))
        #expect(later)
    }

    @Test func missingBaselineIsNotZero() {
        let now = ContinuousClock.now
        var policy = DiskRefreshPolicy()
        let due8 = policy.due(available: UInt64.max, watched: true, now: now)
        #expect(!due8)
        let due9 = policy.due(available: UInt64.max, watched: true, now: now + .seconds(60))
        #expect(!due9)
        let due10 = policy.due(available: 0, watched: true, now: now + .seconds(90))
        #expect(!due10)
        let due11 = policy.due(available: 0, watched: true, now: now + .seconds(120))
        #expect(due11)
    }

    @Test func fixedRequestOnly() async {
        let service = DiskRescanService { .started }
        let method = DiskRescanService.method
        #expect(
            await service.respond(to: method, params: .object([:])) == .data(.object(["state": .string("started")])))
        let bad = await service.respond(to: method, params: .object(["path": .string("/")]))
        guard case .failure(let error) = bad else {
            Issue.record("Accepted a caller path")
            return
        }
        #expect(error.code == .usage)
    }
}
