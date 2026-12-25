import Foundation
import Testing

@testable import WholeKit

/// The ASCII fast path answers as the full Unicode folding does, for every character it takes.
@Suite struct DeletionPolicyKeyTests {
    @Test func asciiFoldsAsUnicodeDoes() {
        for value in UInt8(0)..<0x80 {
            let character = String(UnicodeScalar(value))
            #expect(DeletionPolicy.key(character) == DeletionPolicy.unicodeKey(character))
        }
        for name in DeletionPolicy.never + DeletionPolicy.bare + DeletionPolicy.vmSuffixes {
            for spelling in [name, name.uppercased(), name.capitalized] {
                #expect(DeletionPolicy.key(spelling) == DeletionPolicy.unicodeKey(spelling))
            }
        }
    }

    @Test func otherNamesStillFoldInFull() {
        for name in ["\u{212A}eychains", "Pre\u{FB01}x", "STRASSE\u{00DF}", "Cafe\u{0301}", "\u{0130}cloud"] {
            #expect(DeletionPolicy.key(name) == DeletionPolicy.unicodeKey(name))
        }
        // The Kelvin sign folds to k, so this spelling of a Never folder is still refused.
        #expect(DeletionPolicy.key("\u{212A}eychains") == "keychains")
        #expect(throws: DeletionFailure.self) {
            try DeletionPolicy.relative("/Users/a/Library/\u{212A}eychains/x", home: "/Users/a")
        }
    }

    @Test func controlCharactersAreRefusedInEveryName() {
        for bad in ["a\u{0}b", "a\nb", "a\u{7F}b", "a\u{85}b", "\u{E9}\u{200E}b"] {
            #expect(throws: DeletionFailure.self) { try DeletionPolicy.components("/Users/a/" + bad) }
        }
    }
}
