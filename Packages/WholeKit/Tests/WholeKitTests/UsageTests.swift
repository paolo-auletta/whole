import Foundation
import Synchronization
import Testing

@testable import WholeKit

@Suite struct UsageTests {
    static func defaults(_ name: String = UUID().uuidString) -> UserDefaults { UserDefaults(suiteName: name)! }

    @Test func nothingIsCountedUntilTheUserShares() {
        let defaults = Self.defaults()
        let usage = UsageRecorder(defaults: defaults)
        #expect(usage.choice == .undecided)
        usage.opened()
        usage.used(.quickClean)
        usage.ran("status")
        #expect(usage.today == nil)
        #expect(defaults.data(forKey: UsageRecorder.logKey) == nil)
        usage.choose(.declined)
        usage.used(.quickClean)
        #expect(usage.today == nil)
    }

    @Test func sharingCountsAndSurvivesARelaunch() {
        let defaults = Self.defaults()
        let usage = UsageRecorder(defaults: defaults)
        usage.choose(.sharing)
        usage.opened()
        usage.opened()
        usage.used(.quickClean)
        usage.used(.quickClean)
        usage.ran("status")
        let today = UsageRecorder(defaults: defaults).today
        #expect(today?.activeDays == 1)
        #expect(today?.count(.quickClean) == 2)
        #expect(today?.count(.speedTest) == 0)
        #expect(today?.commands == ["status": 1])
    }

    @Test func turningItOffDeletesWhatWasCounted() {
        let defaults = Self.defaults()
        let usage = UsageRecorder(defaults: defaults)
        usage.choose(.sharing)
        usage.used(.diskScan)
        usage.choose(.declined)
        #expect(defaults.data(forKey: UsageRecorder.logKey) == nil)
        usage.choose(.sharing)
        #expect(usage.today?.count(.diskScan) == 0)
    }

    @Test func aReportLooksBackSevenDays() {
        var log = UsageLog(since: 100)
        for day in [100, 108, 110, 114] { log.opened(on: day) }
        log.used(.keepAwake, on: 110)
        log.used(.keepAwake, on: 114)
        let report = log.report(on: 114)
        #expect(report.activeDays == 3)
        #expect(report.weeks == 2)
        #expect(report.count(.keepAwake) == 1)
        // Older days are gone, not only left out, once no message can still need them.
        log.opened(on: 122)
        #expect(log.days.keys.sorted() == [110, 114, 122])
        // A clock set back never gives a negative age.
        #expect(log.report(on: 90).weeks == 0)
    }

    @Test func commandsAreListedMostUsedFirst() {
        let report = UsageReport(day: "", weeks: 0, activeDays: 0, features: [:], commands: ["b": 1, "a": 1, "c": 5])
        #expect(report.commandNames == ["c", "a", "b"])
        #expect(report.commandCount == 7)
    }

    /// The message is the promise: a new field has to be added to what the user sees too (`UsageMessage`).
    @Test func theMessageHasOnlyTheFieldsShown() throws {
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(UsageReport.example)) as? [String: Any]
        #expect(json?.keys.sorted() == ["activeDays", "commands", "day", "features", "version", "weeks"])
    }

    @Test func theRouterReportsOnlyCommandsItKnows() async {
        struct Echo: IPCHandler {
            func respond(to method: String, params: JSONValue) async -> IPCReply { .unsupported(method) }
        }
        let usage = UsageRecorder(defaults: Self.defaults())
        usage.choose(.sharing)
        let router = IPCRouter([("status", Echo())], onRequest: { usage.ran($0) })
        _ = await router.respond(to: "status", params: .null)
        _ = await router.respond(to: "/Users/me/secret", params: .null)
        #expect(usage.today?.commands == ["status": 1])
    }

    // MARK: Sending

    final class Clock: Sendable {
        let days = Mutex(0)
        func advance(_ count: Int) { days.withLock { $0 += count } }
        var now: Date { Date(timeIntervalSince1970: 1_798_000_000 + 86400 * Double(days.withLock { $0 })) }
    }

    /// A recorder that shares, used on its first day, and what its sender delivered with `status`.
    static func sharing() -> (UsageRecorder, Clock) {
        let clock = Clock()
        let usage = UsageRecorder(defaults: defaults(), now: { clock.now })
        usage.choose(.sharing)
        usage.opened()
        usage.used(.quickClean)
        return (usage, clock)
    }

    static func send(_ usage: UsageRecorder, status: Int) async -> [String] {
        let days = Mutex<[String]>([])
        await UsageSender { request in
            let report = try JSONDecoder().decode(UsageReport.self, from: request.httpBody ?? Data())
            days.withLock { $0.append(report.day) }
            return status
        }.sendPending(from: usage)
        return days.withLock { $0 }
    }

    @Test func aDayIsSentOnceAndOnlyWhenItsOver() async {
        let (usage, clock) = Self.sharing()
        #expect(await Self.send(usage, status: 204).isEmpty)
        clock.advance(1)
        #expect(await Self.send(usage, status: 204).count == 1)
        #expect(await Self.send(usage, status: 204).isEmpty)
        // Whole ran but wasn't used: still a message, so sharing Macs can be told from active ones.
        usage.ran()
        clock.advance(1)
        #expect(usage.pending.first?.activeDays == 1)
        #expect(usage.pending.first?.features == [:])
        #expect(await Self.send(usage, status: 204).count == 1)
    }

    @Test func aFailedDayIsTriedAgainAndGivenUpAfterAWeek() async {
        let (usage, clock) = Self.sharing()
        clock.advance(1)
        usage.ran()
        clock.advance(1)
        // It stops at the first failure.
        #expect(await Self.send(usage, status: 500).count == 1)
        #expect(usage.pending.count == 2)
        clock.advance(6)
        #expect(usage.pending.count == 1)
        clock.advance(1)
        #expect(usage.pending.isEmpty)
    }

    @Test func aRefusedMessageDoesntBlockTheNext() async {
        let (usage, clock) = Self.sharing()
        clock.advance(1)
        usage.ran()
        clock.advance(1)
        #expect(await Self.send(usage, status: 400).count == 2)
        #expect(usage.pending.isEmpty)
    }

    @Test func turningItOffSendsNothingMore() async {
        let (usage, clock) = Self.sharing()
        clock.advance(1)
        usage.choose(.declined)
        #expect(await Self.send(usage, status: 204).isEmpty)
        usage.choose(.sharing)
        #expect(usage.pending.isEmpty)
    }

    @Test func daysHaveTheirGregorianNames() {
        let noon = Date(timeIntervalSince1970: 1_798_372_800)
        #expect(UsageLog.name(of: UsageLog.day(of: noon, in: .gmt)) == "2026-12-27")
        // Already tomorrow there.
        #expect(UsageLog.name(of: UsageLog.day(of: noon, in: TimeZone(secondsFromGMT: 13 * 3600)!)) == "2026-12-28")
    }

    /// What the site reads: names and counts, and nothing in the headers either.
    @Test func theRequestIsTheMessageAndNoMore() throws {
        let request = try UsageSender.request(.example, to: UsageSender.address)
        #expect(
            String(decoding: request.httpBody ?? Data(), as: UTF8.self)
                == #"{"activeDays":4,"commands":{"disk.status":1,"status":4},"day":"2026-12-27","features":{"diskScan":1,"#
                + #""keepAwake":3,"quickCapture":6,"quickClean":2,"speedTest":1},"version":"\#(Whole.version)","weeks":3}"#
        )
        #expect(request.allHTTPHeaderFields?.keys.sorted() == ["Accept-Language", "Content-Type", "User-Agent"])
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "Whole")
    }
}
