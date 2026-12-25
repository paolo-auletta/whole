import Foundation

/// What the writing system says about a line, with no word lists: how wide its characters are and whether its words
/// are separated by spaces.
enum CaptureScript {
    /// Chinese characters, kana and their punctuation: a wrapped line continues with no space. Korean uses spaces.
    static func isUnspaced(_ character: Character) -> Bool {
        guard let value = character.unicodeScalars.first?.value else { return false }
        switch value {
        case 0x2E80...0x312F, 0x3190...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF01...0xFFEF,
            0x20000...0x3FFFF:
            return true
        default: return false
        }
    }

    /// Two columns in a monospaced font: the unspaced scripts, Korean and emoji.
    static func isWide(_ character: Character) -> Bool {
        guard let value = character.unicodeScalars.first?.value else { return false }
        switch value {
        case 0x1100...0x115F, 0x3130...0x318F, 0xAC00...0xD7A3, 0x1F300...0x1FAFF: return true
        case 0xFF61...0xFFDC, 0xFFE8...0xFFEF: return false  // Halfwidth forms.
        default: return isUnspaced(character)
        }
    }

    /// Korean, Arabic, Hebrew, Hindi, Thai and others have no capital letters to mark where a sentence starts.
    static func isCaseless(_ character: Character) -> Bool {
        character.isLetter && !character.isUppercase && !character.isLowercase
    }

    static func isMostlyCaseless(_ text: String) -> Bool {
        let letters = text.filter(\.isLetter)
        return letters.filter(isCaseless).count * 2 > letters.count
    }

    /// Commands start with a small Latin letter. Text that starts any other way isn't one.
    static func startsLowercase(_ text: String) -> Bool {
        guard let first = text.first(where: \.isLetter) else { return true }
        return first.isASCII && first.isLowercase
    }

    static func columns<S: StringProtocol>(_ text: S) -> Int { text.reduce(0) { $0 + (isWide($1) ? 2 : 1) } }

    static func isMostlyWide(_ text: String) -> Bool {
        let visible = text.filter { !$0.isWhitespace }
        return visible.filter(isWide).count * 2 > visible.count
    }

    static func isMostlyUnspaced(_ text: String) -> Bool {
        let visible = text.filter { !$0.isWhitespace }
        return visible.filter(isUnspaced).count * 2 > visible.count
    }
}
