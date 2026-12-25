import CoreGraphics
import Foundation

/// Sentence prose uses its paragraph measure. Command invocations (shell prompts, assignments, flags/pipes/redirects,
/// repeated command prefixes, or command starts at a boundary) keep their line breaks, while measured prose
/// continuations still reflow across wrapped inline paths, flags, or numeric comparisons.
enum CaptureWrapMeasure {
    static let proseWords: Set<String> = [
        "a", "after", "all", "also", "an", "and", "any", "are", "as", "at", "be", "before", "between", "but", "by",
        "can", "during", "each", "for", "from", "has", "have", "if", "in", "into", "is", "it", "its", "may", "must",
        "not", "of", "on", "only", "or", "should", "so", "that", "the", "their", "them", "then", "these", "this",
        "those", "through", "to", "under", "was", "were", "when", "where", "which", "while", "will", "with", "without",
        "you", "your",
    ]

    /// Quote- and escape-aware lexical view of one line. Every shell-syntax and prose-word check in
    /// `CaptureWrapMeasure` reads from this single parser so quoted UI labels (`"dev | prod"`, `"dev -u prod"`,
    /// `'compact | see report.pdf'`), word-internal apostrophes (`It's`), and escaped punctuation (`\|`, `\>`)
    /// are classified consistently everywhere.
    private struct ShellToken {
        let text: String
        let quoted: Bool
        let startsQuoted: Bool
        let isRedirectOperator: Bool

        init(text: String, quoted: Bool, startsQuoted: Bool? = nil, isRedirectOperator: Bool = false) {
            self.text = text
            self.quoted = quoted
            self.startsQuoted = startsQuoted ?? quoted
            self.isRedirectOperator = isRedirectOperator
        }

        private static let slashPathPattern = #"(?:~?/|(?:\./|\.\./)|[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)"#
        private static let unquotedFilePattern = #"^[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+)*\.[A-Za-z][A-Za-z0-9]*$"#

        // Short options can cluster in either order (-9n, -n9). A negative numeric
        // comparison (-1=2) is not an option assignment.
        var isFlag: Bool {
            !startsQuoted
                && text.range(
                    of: #"^(?:--[A-Za-z][A-Za-z0-9-]*(?:=.*)?|-[A-Za-z][A-Za-z0-9]{0,2}=.*|-[A-Za-z0-9]{1,3})$"#,
                    options: .regularExpression) != nil
        }

        var isProseWord: Bool {
            guard !quoted, !isFlag else { return false }
            let cleaned = text.trimmingCharacters(in: CharacterSet.punctuationCharacters)
            return !cleaned.isEmpty && cleaned == cleaned.lowercased()
                && CaptureWrapMeasure.proseWords.contains(cleaned)
        }

        var isExecutablePath: Bool {
            if !quoted {
                return text.range(of: "^" + Self.slashPathPattern, options: .regularExpression) != nil
            }
            return text.range(of: #"^(?:~?/|(?:\./|\.\./))"#, options: .regularExpression) != nil
        }

        var isTargetPath: Bool {
            if isExecutablePath { return true }
            if quoted {
                if text.range(of: #"^[A-Za-z0-9_.-][^/\n]*/[A-Za-z0-9_.-][^/\n]*"#, options: .regularExpression) != nil
                {
                    return true
                }
                return text.range(of: #"^[A-Za-z0-9_.-][^/\n]*\.[A-Za-z][A-Za-z0-9]*$"#, options: .regularExpression)
                    != nil
            }
            return text.range(of: Self.unquotedFilePattern, options: .regularExpression) != nil
        }

        // Vision can confuse opening and closing quote glyphs. Treat a bounded
        // operand as quoted for classification only, keeping the OCR text intact.
        var redirectOperand: ShellToken {
            guard !quoted, text.count > 2, text.unicodeScalars.first?.properties.isQuotationMark == true,
                text.unicodeScalars.last?.properties.isQuotationMark == true
            else {
                return self
            }
            return ShellToken(text: String(text.dropFirst().dropLast()), quoted: true)
        }

        var isUnquotedPathOrFile: Bool {
            !quoted && isTargetPath
        }
    }

    private struct ShellLine {
        let stages: [[ShellToken]]
        let unquotedText: String
        let hasQuotedSpan: Bool

        init(_ text: String) {
            var stages: [[ShellToken]] = []
            var currentStage: [ShellToken] = []
            var current = ""
            var hasToken = false
            var wasQuoted = false
            var startsQuoted = false
            var unquoted = ""
            var hasQuotedSpan = false
            var quote: Character?
            var previous: Character?
            var index = text.startIndex

            func flushToken() {
                guard hasToken else { return }
                currentStage.append(ShellToken(text: current, quoted: wasQuoted, startsQuoted: startsQuoted))
                current = ""
                hasToken = false
                wasQuoted = false
                startsQuoted = false
            }

            while index < text.endIndex {
                let ch = text[index]
                if let active = quote {
                    if active == "\"", ch == "\\", text.index(after: index) < text.endIndex {
                        index = text.index(after: index)
                        current.append(text[index])
                    } else if ch == active {
                        quote = nil
                    } else {
                        current.append(ch)
                    }
                } else if ch == "\\", text.index(after: index) < text.endIndex {
                    if !hasToken { startsQuoted = true }
                    index = text.index(after: index)
                    current.append(text[index])
                    hasToken = true
                    wasQuoted = true
                    unquoted.append(" ")
                } else if ch.isWhitespace {
                    flushToken()
                    unquoted.append(ch)
                } else if ch == "|" {
                    flushToken()
                    stages.append(currentStage)
                    currentStage = []
                    unquoted.append(ch)
                } else if ch == ">" || ch == "<" {
                    // Unquoted POSIX redirection operators (`>>`, `<<`, `<<<`, `2>`, `2>&1`, `>`, `<`) are standalone
                    // operator tokens so attached quotes like `>>"report.txt"` or `>"out.txt"` stay separate.
                    var op = ""
                    if hasToken, !wasQuoted, current == "0" || current == "1" || current == "2" {
                        op = current
                        current = ""
                        hasToken = false
                    } else {
                        flushToken()
                    }
                    op.append(ch)
                    unquoted.append(ch)
                    var next = text.index(after: index)
                    while next < text.endIndex, text[next] == ch, op.filter({ $0 == ch }).count < 3 {
                        op.append(text[next])
                        unquoted.append(text[next])
                        index = next
                        next = text.index(after: index)
                    }
                    if next < text.endIndex, text[next] == "&" {
                        let afterAmp = text.index(after: next)
                        if afterAmp < text.endIndex, text[afterAmp].isNumber {
                            op.append("&")
                            op.append(text[afterAmp])
                            unquoted.append("&")
                            unquoted.append(text[afterAmp])
                            index = afterAmp
                        }
                    }
                    currentStage.append(
                        ShellToken(text: op, quoted: false, startsQuoted: false, isRedirectOperator: true))
                } else if Self.isQuoteOpener(at: index, in: text, previous: previous) {
                    if !hasToken { startsQuoted = true }
                    quote = ch
                    hasToken = true
                    wasQuoted = true
                    hasQuotedSpan = true
                    unquoted.append(" ")
                } else {
                    current.append(ch)
                    hasToken = true
                    unquoted.append(ch)
                }
                previous = text[index]
                index = text.index(after: index)
            }
            flushToken()
            stages.append(currentStage)
            self.stages = stages
            self.unquotedText = unquoted
            self.hasQuotedSpan = hasQuotedSpan
        }

        private static func isQuoteOpener(at index: String.Index, in text: String, previous: Character?) -> Bool {
            let ch = text[index]
            guard ch == "\"" || (ch == "'" && !(previous?.isLetter == true || previous?.isNumber == true)) else {
                return false
            }
            var scan = text.index(after: index)
            while scan < text.endIndex {
                let current = text[scan]
                if ch == "\"", current == "\\", text.index(after: scan) < text.endIndex {
                    scan = text.index(after: scan)
                } else if current == ch {
                    return true
                }
                scan = text.index(after: scan)
            }
            return false
        }

        var tokens: [ShellToken] { stages.flatMap { $0 } }
        var hasPipe: Bool { stages.count >= 2 }
        /// True when an unquoted `|` is followed immediately by a CLI option flag (`--color=auto | --color=never`),
        /// which is an inline option-choice list rather than a valid POSIX shell pipeline.
        var hasPipeToFlag: Bool { stages.dropFirst().contains { $0.first?.isFlag == true } }
        var startsUppercase: Bool { unquotedText.first(where: \.isLetter)?.isUppercase == true }
        var hasInlineFlag: Bool { tokens.contains(where: \.isFlag) }
        var hasUnquotedPathOrFile: Bool { tokens.contains(where: \.isUnquotedPathOrFile) }
        var hasClausePunctuation: Bool { CaptureWrapMeasure.hasClausePunctuation(unquotedText) }
        var endsWithSentencePunctuation: Bool {
            CaptureWrapMeasure.endsWithSentencePunctuation(unquotedText.trimmingCharacters(in: .whitespaces))
        }

        func proseWordCount(skipFirst: Bool = false) -> Int {
            tokens.dropFirst(skipFirst ? 1 : 0).filter(\.isProseWord).count
        }

        /// Unambiguous shell redirections (`<<`, `>>`, `2>`, `2>&1`, file redirects like `> results.txt`,
        /// `> logs/report.txt`, `>>"report.txt"`, `>"report"`, `>"out file.txt"`), excluding numeric/version
        /// comparisons (`< 100`, `< 4.2`, `> 1.5 GB`, `2>3.5`) and escaped/quoted angle brackets.
        var hasRedirection: Bool {
            for stage in stages {
                for (index, token) in stage.enumerated() where token.isRedirectOperator {
                    if token.text.range(of: #"(?:<<|>>|[0-9]*[<>]&[0-9])"#, options: .regularExpression) != nil {
                        return true
                    }
                    guard index + 1 < stage.count else { continue }
                    let target = stage[index + 1].redirectOperand
                    // A comparison can look exactly like a redirect, including quoted paths.
                    // Consider both operands and the surrounding clause before inferring a file.
                    if target.quoted, index > 0, stage[index - 1].quoted,
                        stage.dropFirst(index + 2).contains(where: \.isProseWord)
                            || (startsUppercase && proseWordCount() > 0)
                    {
                        continue
                    }
                    if token.text == "2>" {
                        if !target.quoted,
                            target.text.range(of: #"^\d+(?:\.\d+)?[,.;:!?)]*$"#, options: .regularExpression) != nil
                        {
                            continue
                        }
                        return true
                    }
                    if target.isTargetPath || (target.quoted && !target.text.isEmpty) { return true }
                }
            }
            return false
        }
    }

    private static func endsWithSentencePunctuation(_ text: String) -> Bool {
        guard let last = text.last, [".", "?", "!"].contains(last) else { return false }
        return !(last == "." && text.dropLast().last?.isWhitespace == true)
    }

    private static func words(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    private static func hasClausePunctuation(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        return trimmed.contains(", ") || trimmed.contains("; ") || trimmed.contains(". ")
            || trimmed.hasSuffix(",") || trimmed.hasSuffix(";")
    }

    /// Unambiguous shell prompts and environment assignments that never begin a wrapped prose line.
    static func isExplicitShellStart(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        return trimmed.range(
            of: #"^(?:\$[\s]|%[ ]|[A-Za-z0-9._-]+@[A-Za-z0-9._-]+:[^\s]*[$#%]\s|[A-Za-z_][A-Za-z0-9_]*=\S+)"#,
            options: .regularExpression) != nil
    }

    private static func endsWithProseWord(_ text: String) -> Bool {
        guard let last = words(text).last else { return false }
        let cleaned = last.trimmingCharacters(in: CharacterSet.punctuationCharacters).lowercased()
        return !cleaned.isEmpty && proseWords.contains(cleaned)
    }

    private static func hasMonospaceShift(at lineIndex: Int, in lines: [RecognizedPiece]) -> Bool {
        guard let lineAdvance = CaptureTypography.advance(of: lines[lineIndex]) else { return false }
        for neighbor in [lineIndex - 1, lineIndex + 1] where lines.indices.contains(neighbor) {
            if let neighborAdvance = CaptureTypography.advance(of: lines[neighbor]), neighborAdvance > 0,
                lineAdvance / neighborAdvance >= 1.15
            {
                return true
            }
        }
        return false
    }

    private static func isWrappedToNextLine(at lineIndex: Int, in lines: [RecognizedPiece]) -> Bool {
        guard lineIndex + 1 < lines.count else { return false }
        let bounds = lines.map(\.box).reduce(CGRect.null) { $0.union($1) }
        guard bounds.width > 0 else { return true }
        let glyphs = lines.map { $0.box.width / CGFloat(max(1, $0.text.count)) }.sorted()
        let tolerance = glyphs[(glyphs.count - 1) / 2] * CaptureThresholds.wrapEdgeGlyphs
        return CapturedText.looksWrapped(
            lines[lineIndex], next: lines[lineIndex + 1], left: bounds.minX, right: bounds.maxX - tolerance)
    }

    /// True when the lines immediately following `lineIndex` continue a wrapped lowercase prose sentence rather than
    /// following a hard line break or starting another command.
    private static func hasLowercaseSentenceContinuation(after lineIndex: Int, in lines: [RecognizedPiece]) -> Bool {
        guard isWrappedToNextLine(at: lineIndex, in: lines) else { return false }
        var sawProseSignal = false
        for idx in (lineIndex + 1)..<lines.count {
            let trimmed = lines[idx].text.trimmingCharacters(in: .whitespaces)
            let parsed = ShellLine(trimmed)
            guard !trimmed.isEmpty,
                trimmed.first?.isLowercase == true,
                !isExplicitShellStart(trimmed),
                !parsed.hasRedirection,
                !parsed.hasInlineFlag,
                !parsed.hasPipe,
                !isRepeatedCommandBoundary(lines[idx - 1], lines[idx])
            else { return false }
            if parsed.proseWordCount() >= 1 || parsed.hasClausePunctuation { sawProseSignal = true }
            if parsed.endsWithSentencePunctuation { return true }
        }
        return sawProseSignal
    }

    /// Shell pipe into a command/path target (`| tee`, `| sort`, `| uniq`), using explicit shell syntax, typography
    /// (`<pre>` monospace shift), and paragraph wrap geometry to distinguish standalone shell pipelines from inline
    /// UI alternatives inside wrapped prose (`json | csv`, `"light" | dark mode`, `summary | report.pdf`,
    /// `summary | detailed in settings.json`). Same-font lines whose unquoted arguments contain multiple prose words
    /// without flags, paths, or redirects are intentionally treated as prose rather than guessed by command names.
    private static func hasShellPipe(_ parsed: ShellLine, at lineIndex: Int, in lines: [RecognizedPiece]) -> Bool {
        let text = lines[lineIndex].text
        guard parsed.hasPipe else { return false }
        let trailingStages = parsed.stages.dropFirst()
        let startsUppercase = parsed.startsUppercase
        let hasShellTargetPathAfterPipe = trailingStages.contains { tokens in
            guard let first = tokens.first else { return false }
            if first.isExecutablePath { return true }
            guard tokens.count >= 2, !first.text.hasPrefix("-") else { return false }
            let isCommandOrPath =
                (!first.quoted
                    && first.text.range(of: #"^[a-z_][a-z0-9_-]*$"#, options: .regularExpression) != nil
                    && !proseWords.contains(first.text))
                || first.text.contains("/")
            guard isCommandOrPath else { return false }
            return tokens[1].isTargetPath
        }
        let hasCommandLikeStage =
            (!startsUppercase && hasShellTargetPathAfterPipe)
            || trailingStages.contains { tokens in
                guard let first = tokens.first else { return false }
                if first.text.range(of: #"^(?:[a-z_./~]|/)"#, options: .regularExpression) != nil {
                    return true
                }
                guard !startsUppercase, !first.text.hasPrefix("-") else { return false }
                if first.text.range(of: #"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$"#, options: .regularExpression) != nil {
                    return true
                }
                return tokens.dropFirst().contains(where: \.isFlag)
            }
        guard hasCommandLikeStage else { return false }
        if isExplicitShellStart(text)
            || hasMonospaceShift(at: lineIndex, in: lines)
        {
            return true
        }
        if startsUppercase || parsed.hasPipeToFlag { return false }
        if parsed.hasInlineFlag || hasShellTargetPathAfterPipe { return true }
        let proseCount = parsed.proseWordCount()
        if proseCount >= 2 || (proseCount >= 1 && parsed.hasClausePunctuation) { return false }
        if parsed.hasUnquotedPathOrFile { return true }
        if parsed.endsWithSentencePunctuation { return false }
        if hasLowercaseSentenceContinuation(after: lineIndex, in: lines) { return false }
        if parsed.hasQuotedSpan { return true }
        if lineIndex > 0 && lineIndex == lines.count - 1 {
            let prev = lines[lineIndex - 1].text.trimmingCharacters(in: .whitespaces)
            if !endsWithSentencePunctuation(prev), !prev.hasSuffix(":"), endsWithProseWord(prev),
                proseCount >= 1 || hasClausePunctuation(prev)
            {
                return false
            }
        }
        return true
    }

    private static func hasShellOperator(at lineIndex: Int, in lines: [RecognizedPiece], parsed: ShellLine? = nil)
        -> Bool
    {
        let line = parsed ?? ShellLine(lines[lineIndex].text)
        return line.hasRedirection || hasShellPipe(line, at: lineIndex, in: lines)
    }

    private static func hasShellOperator(_ text: String) -> Bool {
        hasShellOperator(at: 0, in: [RecognizedPiece(text: text, box: .zero)])
    }

    /// Leading path or flag token that can start either a shell command or a wrapped prose line.
    private static func startsWithPathOrFlag(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        return trimmed.range(of: #"^(?:--?[A-Za-z0-9]|(?:\./|~/|/)\S+)"#, options: .regularExpression) != nil
    }

    private static func isCommandStartToken(_ word: String) -> Bool {
        guard let first = word.first else { return false }
        if first == "$" || first == "-" || first == "/" { return true }
        if word.contains("@") && (word.hasSuffix("$") || word.hasSuffix("#") || word.hasSuffix("%")) { return true }
        return first.utf8.count == 1 && first.utf8.first.map { (97...122).contains($0) } == true
            && !proseWords.contains(word)
    }

    /// Two adjacent lines sharing a lowercase command prefix (e.g. `docker compose ...` or `git ...`).
    static func isRepeatedCommandBoundary(_ line: RecognizedPiece, _ next: RecognizedPiece) -> Bool {
        let a = words(line.text)
        let b = words(next.text)
        guard let firstA = a.first, let firstB = b.first, firstA == firstB, isCommandStartToken(firstA) else {
            return false
        }
        let parsedA = ShellLine(line.text)
        let parsedB = ShellLine(next.text)
        if let lastWord = a.last?.lowercased(), proseWords.contains(lastWord),
            parsedA.proseWordCount() >= 2, parsedB.proseWordCount() >= 2,
            !parsedA.hasInlineFlag, !parsedB.hasInlineFlag,
            !hasShellOperator(line.text), !hasShellOperator(next.text)
        {
            return false
        }
        if a.count >= 2 && b.count >= 2 && a[1] == b[1] { return true }
        return parsedA.proseWordCount() == 0 && parsedB.proseWordCount() == 0
    }

    private static func hasRepeatedCommandPrefix(_ lines: [RecognizedPiece]) -> Bool {
        guard lines.count >= 2 else { return false }
        let tokens = lines.map { words($0.text) }
        if let firstWord = tokens.first?.first, isCommandStartToken(firstWord),
            tokens.allSatisfy({ $0.first == firstWord })
        {
            if zip(lines, lines.dropFirst()).allSatisfy({ !isRepeatedCommandBoundary($0, $1) }) {
                return false
            }
            if !lines.contains(where: { endsWithSentencePunctuation($0.text) }) { return true }
            if tokens.allSatisfy({ $0.count >= 2 && $0[1] == tokens[0][1] }) { return true }
            if lines.allSatisfy({ ShellLine($0.text).proseWordCount() == 0 }) { return true }
        }
        return zip(lines, lines.dropFirst()).contains { isRepeatedCommandBoundary($0, $1) }
    }

    /// True when a line looks like a standalone command invocation rather than sentence prose.
    static func isCommandLine(_ text: String) -> Bool {
        isStandaloneCommand(at: 0, in: [RecognizedPiece(text: text, box: .zero)])
    }

    /// True when `lines[lineIndex]` looks like a standalone command invocation in the context of its paragraph.
    static func isStandaloneCommand(at lineIndex: Int, in lines: [RecognizedPiece]) -> Bool {
        let trimmed = lines[lineIndex].text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return false }
        if isExplicitShellStart(trimmed) { return true }
        let parsed = ShellLine(trimmed)
        if hasShellOperator(at: lineIndex, in: lines, parsed: parsed) { return true }
        let startsUppercase = !CaptureScript.startsLowercase(trimmed)
        let hasProse = parsed.proseWordCount(skipFirst: startsUppercase) >= 2 || parsed.hasClausePunctuation
        if parsed.hasInlineFlag && !hasProse && !parsed.hasPipeToFlag {
            if startsUppercase,
                !hasMonospaceShift(at: lineIndex, in: lines),
                hasLowercaseSentenceContinuation(after: lineIndex, in: lines)
            {
                return false
            }
            return true
        }
        if !startsUppercase {
            if startsWithPathOrFlag(trimmed) && !hasProse { return true }
            if words(trimmed).count == 1 && endsWithSentencePunctuation(trimmed) { return false }
            if (parsed.proseWordCount() == 0 || hasMonospaceShift(at: lineIndex, in: lines))
                && !parsed.hasClausePunctuation
            {
                if parsed.endsWithSentencePunctuation { return false }
                if hasLowercaseSentenceContinuation(after: lineIndex, in: lines) { return false }
                return !fillsMeasure(lines)
            }
        }
        return false
    }

    /// Lines that all run to the same edge, with several words and no shell syntax, wrap in any language: a selection
    /// can start in the middle of a sentence. Commands end wherever they end.
    private static func fillsMeasure(_ lines: [RecognizedPiece]) -> Bool {
        guard lines.count >= 3 else { return false }
        return lines.indices.dropLast().allSatisfy { index in
            words(lines[index].text).count >= 4 && !lines[index].text.contains(where: { "|<>=$`".contains($0) })
                && !ShellLine(lines[index].text).hasInlineFlag && !hasMonospaceShift(at: index, in: lines)
                && isWrappedToNextLine(at: index, in: lines)
        }
    }

    /// True when `lines[lineIndex]` is an unpunctuated multi-token lowercase command in a wider monospace `<pre>`
    /// font (such as a pipeline whose `|` glyph was dropped by OCR: `echo red sort uniq`, `echo this is a test wc`)
    /// sitting after a proportional prose prompt rather than continuing a wrapped sentence in the same font.
    private static func isUnpunctuatedLowercaseCommand(
        at lineIndex: Int, in lines: [RecognizedPiece], after previousLine: RecognizedPiece
    ) -> Bool {
        let trimmed = lines[lineIndex].text.trimmingCharacters(in: .whitespaces)
        let prevTrimmed = previousLine.text.trimmingCharacters(in: .whitespaces)
        guard trimmed.first?.isLowercase == true,
            !startsWithPathOrFlag(trimmed),
            words(trimmed).count >= 2,
            !endsWithProseWord(prevTrimmed),
            !prevTrimmed.hasSuffix("-")
        else { return false }
        let parsed = ShellLine(trimmed)
        guard !parsed.hasClausePunctuation,
            !parsed.endsWithSentencePunctuation,
            !hasLowercaseSentenceContinuation(after: lineIndex, in: lines),
            let lineAdvance = CaptureTypography.advance(of: lines[lineIndex]),
            let prevAdvance = CaptureTypography.advance(of: previousLine),
            prevAdvance > 0
        else { return false }
        return lineAdvance / prevAdvance >= 1.15
    }

    static func allowsJoin(
        at index: Int, in lines: [RecognizedPiece], inProseSentence: Bool, left: CGFloat, right: CGFloat
    ) -> Bool {
        let line = lines[index]
        let next = lines[index + 1]
        guard CapturedText.looksWrapped(line, next: next, left: left, right: right) else { return false }
        if CaptureScript.isMostlyUnspaced(line.text) { return true }
        let splitOption = CapturedText.joinsOptionPrefix(line.text, with: next.text)
        if isExplicitShellStart(line.text) || (!splitOption && isExplicitShellStart(next.text))
            || hasShellOperator(at: index, in: lines) || hasShellOperator(at: index + 1, in: lines)
            || isRepeatedCommandBoundary(line, next)
        {
            return false
        }
        let trimmedLine = line.text.trimmingCharacters(in: .whitespaces)
        if trimmedLine.hasSuffix(":") && isStandaloneCommand(at: index + 1, in: lines) { return false }
        if endsWithSentencePunctuation(trimmedLine) && isStandaloneCommand(at: index + 1, in: lines) { return false }
        if inProseSentence && !endsWithSentencePunctuation(trimmedLine) && !trimmedLine.hasSuffix(":") {
            // Inside an open prose sentence, a measured wrap overrides a wrapped inline path, flag, or UI label
            // unless the next line starts a standalone multi-token command.
            let nextParsed = ShellLine(next.text)
            let nextTokens = words(next.text)
            let nextHasProse = nextParsed.proseWordCount() >= 1 || nextParsed.hasClausePunctuation
            if nextParsed.hasInlineFlag && nextTokens.count >= 2 && !startsWithPathOrFlag(next.text)
                && (!nextHasProse || hasMonospaceShift(at: index + 1, in: lines))
            {
                return false
            }
            if isUnpunctuatedLowercaseCommand(at: index + 1, in: lines, after: line) {
                return false
            }
            return true
        }
        return !isStandaloneCommand(at: index, in: lines) && !isStandaloneCommand(at: index + 1, in: lines)
    }

    /// Chinese and Japanese have no capitals or spaces to go by: full lines, or a sentence over two of them, wrap.
    private static func isUnspacedProse(_ lines: [RecognizedPiece]) -> Bool {
        let leading = lines.dropLast()
        let right = lines.map(\.box.maxX).max() ?? 0
        return leading.allSatisfy { line in
            let glyph = line.box.width / CGFloat(max(1, line.text.count))
            return line.text.count >= 8 && CaptureScript.isMostlyUnspaced(line.text)
                && right - line.box.maxX <= glyph * 2
        } && (lines.count > 2 || lines.contains { $0.text.contains { "。！？、，".contains($0) } })
    }

    static func isProse(_ lines: [RecognizedPiece]) -> Bool {
        guard lines.count >= 2, let first = lines.first else { return false }
        if isUnspacedProse(lines) { return true }
        if isExplicitShellStart(first.text) || hasRepeatedCommandPrefix(lines) { return false }
        let endsSentence = lines.last.map { endsWithSentencePunctuation($0.text) } ?? false
        if !CaptureScript.startsLowercase(first.text) {
            if isStandaloneCommand(at: 0, in: lines) { return false }
            if endsSentence { return true }
            return zip(lines, lines.dropFirst()).contains { line, next in
                !endsWithSentencePunctuation(line.text)
                    && !line.text.trimmingCharacters(in: .whitespaces).hasSuffix(":")
                    && (CapturedText.joinsOptionPrefix(line.text, with: next.text) || !isExplicitShellStart(next.text))
                    && (next.text.first.map { $0.isLowercase || CaptureScript.isCaseless($0) } == true
                        || startsWithPathOrFlag(next.text))
            }
        }
        // Lowercase-first runs (e.g. "npm installs..." or "npm uses..." vs "brew install..." / "git clone..."):
        // reject command invocations and require prose structure plus at least one measured wrap.
        let leading = lines.dropLast()
        if leading.indices.contains(where: { isStandaloneCommand(at: $0, in: lines) }) { return false }
        let lastIndex = lines.count - 1
        let trimmedLast = lines[lastIndex].text.trimmingCharacters(in: .whitespaces)
        let lastParsed = ShellLine(trimmedLast)
        if isExplicitShellStart(trimmedLast) || hasShellOperator(at: lastIndex, in: lines, parsed: lastParsed)
            || (lastParsed.hasInlineFlag && !lastParsed.hasPipeToFlag)
            || (!endsWithSentencePunctuation(trimmedLast) && isStandaloneCommand(at: lastIndex, in: lines))
        {
            return false
        }
        let bounds = lines.map(\.box).reduce(CGRect.null) { $0.union($1) }
        let proseLength = leading.contains { line in
            words(line.text).count >= 5 || hasClausePunctuation(line.text)
        }
        let hasWrap = zip(lines, lines.dropFirst()).contains { line, next in
            CapturedText.looksWrapped(line, next: next, left: bounds.minX, right: bounds.maxX)
        }
        return proseLength && hasWrap
    }

    static func rightEdge(_ lines: [RecognizedPiece]) -> CGFloat? {
        guard !lines.isEmpty else { return nil }
        let bounds = lines.map(\.box).reduce(CGRect.null) { $0.union($1) }
        let glyphs = lines.map { $0.box.width / CGFloat(max(1, $0.text.count)) }.sorted()
        let glyph = glyphs[(glyphs.count - 1) / 2]
        if isProse(lines) { return bounds.maxX }
        guard lines.count >= 3,
            !lines.indices.contains(where: {
                isExplicitShellStart(lines[$0].text) || hasShellOperator(at: $0, in: lines)
            }),
            !hasRepeatedCommandPrefix(lines),
            !CaptureTypography.looksLikeCommand(lines[0].text),
            lines.allSatisfy({
                words($0.text).count >= 4
                    && bounds.maxX - $0.box.maxX <= glyph * CaptureThresholds.wrapEdgeGlyphs
            })
        else { return nil }
        return bounds.maxX
    }
}
