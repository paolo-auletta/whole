import Foundation

/// The bullet or number that starts a list item. Chinese and Japanese write no space after it (`1.準備`, `・準備`), and
/// have markers of their own.
struct CaptureMarker {
    var text: String
    var number: Int?
    /// What follows it, without the space between them.
    var content: String
    /// A character that's only ever a bullet, not a hyphen or an asterisk.
    var isBullet: Bool

    private static let bullets: Set<Character> = ["•", "◦", "▪", "‣", "⁃", "●", "○", "■", "□", "・", "·"]
    private static let dashes: Set<Character> = ["-", "+", "*", "–", "−"]
    private static let stops: Set<Character> = [".", ")", "．", "）", "、"]

    init?(_ line: String) {
        let line = line.trimmingCharacters(in: .whitespaces)
        guard let first = line.first else { return nil }
        var rest = line[...]
        if Self.bullets.contains(first) || Self.dashes.contains(first) {
            rest = rest.dropFirst()
        } else {
            let digits = line.prefix { ("0"..."9").contains($0) }
            guard (1...9).contains(digits.count), let stop = line.dropFirst(digits.count).first,
                Self.stops.contains(stop)
            else { return nil }
            number = Int(digits)
            rest = rest.dropFirst(digits.count + 1)
        }
        guard Self.separates(rest), !Self.dashes.contains(first) || rest.first?.isWhitespace == true else { return nil }
        isBullet = Self.bullets.contains(first)
        text = String(line[..<rest.startIndex])
        content = rest.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `source` with a list's first `1.` back where Vision read `I.` or `l.`: some fonts draw them alike, and only a
    /// `1.` comes right above a `2.`.
    static func restoringFirstNumber(_ source: CaptureDocumentInput) -> CaptureDocumentInput {
        var input = source
        let lines = source.paragraphs.flatMap(\.lines)
        let seconds = lines.filter { CaptureMarker($0.text)?.number == 2 }
        for line in lines where ["I", "l", "|"].contains(line.text.prefix(1)) {
            let fixed = "1" + line.text.dropFirst()
            guard CaptureMarker(fixed)?.number == 1,
                seconds.contains(where: {
                    abs($0.box.minX - line.box.minX) <= CaptureThresholds.parentIndentTolerance
                        && $0.box.maxY <= line.box.midY && line.box.minY - $0.box.maxY <= line.box.height * 2
                })
            else { continue }
            for paragraph in input.paragraphs.indices {
                guard let index = input.paragraphs[paragraph].lines.firstIndex(of: line) else { continue }
                input.paragraphs[paragraph].lines[index].text = fixed
                input.paragraphs[paragraph].transcript = nil
            }
        }
        return input
    }

    /// Whether what follows a marker is an item: a space, or text in a script that writes none or whose narrow space
    /// Vision can miss (`1.전원`). `1.Next` stays text.
    static func separates(_ rest: Substring) -> Bool {
        rest.first.map { $0.isWhitespace || CaptureScript.isUnspaced($0) || CaptureScript.isCaseless($0) } == true
    }
}
