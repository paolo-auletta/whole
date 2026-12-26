import Foundation
import Testing

@testable import WholeKit

struct ReleaseCheckTests {
    @Test func numericVersions() {
        #expect(ReleaseCheck.newer("0.10.0", than: "0.9.9"))
        #expect(ReleaseCheck.newer("1.0.0", than: "0.99.99"))
        for tag in ["0.1.0", "0.0.9", "0.2.0-beta", "1.0", "1.00.0", "1.0.0/foo", "1.-1.0", "v2.0.0"] {
            #expect(!ReleaseCheck.newer(tag, than: "0.1.0"))
        }
    }

    @Test func stableDownloadsOnly() throws {
        let valid =
            #"{"tag_name":"v1.2.3","draft":false,"prerelease":false,"assets":[{"name":"Whole.zip"},{"name":"Whole.dmg"}]}"#
        #expect(try ReleaseCheck.version(from: Data(valid.utf8)) == "1.2.3")
        for field in ["Whole.zip", "Whole.dmg", "v1.2.3", "draft", "prerelease", "false"] {
            let bad = valid.replacingOccurrences(of: field, with: field == "false" ? "true" : "missing")
            #expect(throws: (any Error).self) { try ReleaseCheck.version(from: Data(bad.utf8)) }
        }
    }

    @Test func automaticCadence() {
        let now = Date()
        #expect(ReleaseCheck.due(lastAttempt: nil, succeeded: false, now: now))
        for (success, interval) in [(true, 86400.0), (false, 3600.0)] {
            #expect(!ReleaseCheck.due(lastAttempt: now, succeeded: success, now: now + interval - 1))
            #expect(ReleaseCheck.due(lastAttempt: now, succeeded: success, now: now + interval))
            #expect(ReleaseCheck.due(lastAttempt: now, succeeded: success, now: now - 1))
        }
    }
}
