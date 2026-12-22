import Foundation
import NaturalLanguage
import ReaderModels

/// Splits block text into sentences. Ranges are UTF-16, ascending, and exclude surrounding whitespace.
///
/// NLTokenizer and a simple "terminator, space, capital" rule propose boundaries; both make mistakes with
/// abbreviations, ordinals and initials, so every proposal is checked against the words around it.
public struct SentenceSplitter: Sendable {
    public let language: String
    public init(language: String) { self.language = language }

    public func sentences(in text: String) -> [TextSpan] {
        let units = Array(text.utf16)
        guard !units.isEmpty else { return [] }
        let scanner = BoundaryScanner(units: units, language: primaryLanguage(language))
        var starts = scanner.proposedStarts()
        starts += tokenizerStarts(in: text)

        var accepted: Set<Int> = []
        for start in starts {
            if let boundary = scanner.validated(start) { accepted.insert(boundary) }
        }
        accepted.insert(units.count)

        var result: [TextSpan] = []
        var start = 0
        for end in accepted.sorted() where end > start {
            defer { start = end }
            guard let span = scanner.trimmed(start..<end) else { continue }
            // A stray "!" or "…" belongs to the sentence before it.
            if let last = result.last, !scanner.hasContent(span), !scanner.hasNewline(in: last.end..<span.start) {
                result[result.count - 1].end = span.end
            } else {
                result.append(span)
            }
        }
        return result
    }

    private func tokenizerStarts(in text: String) -> [Int] {
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        tokenizer.setLanguage(NLLanguage(rawValue: primaryLanguage(language)))
        var starts: [Int] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            starts.append(range.lowerBound.utf16Offset(in: text))
            return true
        }
        return starts
    }
}

private struct BoundaryScanner {
    let units: [UInt16]
    let language: String
    /// False for texts written entirely in lowercase, where case says nothing about sentences.
    let caseIsMeaningful: Bool

    init(units: [UInt16], language: String) {
        self.units = units
        self.language = language
        caseIsMeaningful = units.contains(where: Unit.isUppercase)
    }

    // MARK: Proposals

    /// Starts after every newline, and after every terminator followed by space and something not lowercase.
    func proposedStarts() -> [Int] {
        var starts: [Int] = []
        var i = 0
        while i < units.count {
            guard Unit.isSpace(units[i]) else {
                i += 1
                continue
            }
            let gap = i
            var newline = false
            while i < units.count, Unit.isSpace(units[i]) {
                newline = newline || Unit.isNewline(units[i])
                i += 1
            }
            if i == units.count { break }
            if newline {
                starts.append(i)
                continue
            }
            let core = skipClosers(before: gap)
            guard core > 0, Unit.isTerminator(units[core - 1]) else { continue }
            let word = wordStart(from: i)
            guard word < units.count, Unit.isUppercase(units[word]) else { continue }
            // "Ich … Karl …" is hesitation; only a clear opener or a closed quote starts anew.
            if isEllipsis(endingAt: core), core == gap, !isStarter(at: word) { continue }
            starts.append(i)
        }
        return starts
    }

    // MARK: Validation

    /// The corrected start of a sentence near `proposal`, or nil if no sentence starts there.
    func validated(_ proposal: Int) -> Int? {
        guard proposal > 0, proposal < units.count else { return nil }
        var start = proposal
        // An opening quote left at the end of the previous sentence.
        while start > 0, isOpener(at: start - 1), !Unit.isSpace(units[start]) { start -= 1 }
        // Closing quotes pushed into the next one.
        if start == proposal {
            while start < units.count, isCloser(at: start) { start += 1 }
        }
        var next = start
        while next < units.count, Unit.isSpace(units[next]) { next += 1 }
        while next < units.count, isDetachedCloser(at: next) {
            next += 1
            while next < units.count, Unit.isSpace(units[next]) { next += 1 }
        }
        guard next < units.count else { return nil }
        var gap = next
        while gap > 0, Unit.isSpace(units[gap - 1]) { gap -= 1 }
        guard gap > 0 else { return nil }
        if hasNewline(in: gap..<next) { return next }
        return joins(gap: gap, next: next) ? nil : next
    }

    /// Whether the text before `gap` and from `next` on belongs to one sentence.
    private func joins(gap: Int, next: Int) -> Bool {
        let first = units[next]
        if first == 0x2C || first == 0x3B || first == 0x3A { return true }
        let word = wordStart(from: next)
        guard word < units.count else { return false }
        if caseIsMeaningful, Unit.isLowercase(units[word]), !Unit.isOpenBracket(first) { return true }

        let core = skipClosers(before: gap)
        guard core == gap, units[core - 1] == Unit.period, !isEllipsis(endingAt: core) else { return false }
        let beforeDot = core - 1
        let startsWithDigit = Unit.isDigit(units[word])
        let starter = isStarter(at: word)

        if let kind = abbreviation(endingAt: beforeDot) {
            switch kind {
            case .always: return true
            case .unlessStarter: return !starter
            case .unlessCapital: return !Unit.isUppercase(units[word])
            case .beforeNumber: if startsWithDigit { return true }
            }
        }
        // Inside a spaced abbreviation: "z. |B.", "u. |U.", "n. |Chr."
        let end = wordEnd(at: word)
        let maxLength = Unit.isLowercase(units[beforeDot > 0 ? beforeDot - 1 : 0]) ? 3 : 1
        if isSingleLetter(beforeDot - 1), (1...maxLength).contains(end - word), !starter, end < units.count,
            units[end] == Unit.period
        {
            return true
        }
        if isInitial(endingAt: beforeDot) { return !starter }
        return isOrdinal(endingAt: beforeDot, word: word, starter: starter)
    }

    /// Looks up the longest dotted sequence before the dot: "z. B", "i. d. R", "usw".
    private func abbreviation(endingAt end: Int) -> Abbreviations.Kind? {
        var start = letterRunStart(before: end)
        guard start < end else { return nil }
        var key = units.string(start..<end).lowercased()
        let lastWord = key
        // "F. Scott Fitzgerald" is an initial, "S. 12 f." is not.
        let isCapitalLetter = end - start == 1 && Unit.isUppercase(units[start])
        var best =
            isCapitalLetter && !Unit.isDigit(units[wordStart(from: end + 1)...].first ?? 0)
            ? nil : Abbreviations.kind(of: key)
        for _ in 0..<3 {
            var dot = start
            if dot > 0, Unit.isSpace(units[dot - 1]), !Unit.isNewline(units[dot - 1]) { dot -= 1 }
            guard dot > 0, units[dot - 1] == Unit.period else { break }
            let previous = letterRunStart(before: dot - 1)
            guard previous < dot - 1, dot - 1 - previous <= 3 else { break }
            key = units.string(previous..<(dot - 1)).lowercased() + "." + key
            start = previous
            if let kind = Abbreviations.kind(of: key) { best = kind }
        }
        // "Hauptstr. 5", "Berliner Str."
        if best == nil, lastWord.hasSuffix("str"), lastWord.count > 5 { best = .unlessStarter }
        return best
    }

    private func isSingleLetter(_ i: Int) -> Bool {
        guard i >= 0, i < units.count, Unit.isLetter(units[i]) else { return false }
        return (i == 0 || !Unit.isWord(units[i - 1])) && (i + 1 == units.count || !Unit.isWord(units[i + 1]))
    }

    private func isInitial(endingAt end: Int) -> Bool {
        guard end > 0, Unit.isUppercase(units[end - 1]) else { return false }
        if end >= 2, Unit.isWord(units[end - 2]) { return false }
        // "It was I." is a sentence.
        return !(language == "en" && units[end - 1] == 0x49)
    }

    private func isOrdinal(endingAt end: Int, word: Int, starter: Bool) -> Bool {
        var start = end
        while start > 0, Unit.isWord(units[start - 1]) { start -= 1 }
        guard start < end else { return false }
        let token = units[start..<end]
        let isNumber = token.allSatisfy(Unit.isDigit)
        guard (isNumber && token.count <= 2) || isRomanNumeral(token) else { return false }
        // "1. Der Anfang": a numbered line.
        var lead = start
        while lead > 0, Unit.isSpace(units[lead - 1]), !Unit.isNewline(units[lead - 1]) { lead -= 1 }
        if lead == 0 || Unit.isNewline(units[lead - 1]) { return true }

        guard Abbreviations.dottedOrdinalLanguages.contains(language), !starter else { return false }
        if Unit.isDigit(units[word]) { return true }
        if Abbreviations.ordinalFollowers.contains(lowercasedWord(at: word)) { return true }
        if Unit.isDash(units[lead - 1]) { return false }
        let previous = letterRunStart(before: lead)
        return Abbreviations.ordinalLeads.contains(units.string(previous..<lead).lowercased())
    }

    private func isRomanNumeral(_ token: ArraySlice<UInt16>) -> Bool {
        // I V X L C D M
        token.count >= 2 && token.allSatisfy { [0x49, 0x56, 0x58, 0x4C, 0x43, 0x44, 0x4D].contains($0) }
    }

    // MARK: Words

    private func letterRunStart(before end: Int) -> Int {
        var start = end
        while start > 0, Unit.isLetter(units[start - 1]) { start -= 1 }
        return start
    }

    private func wordEnd(at start: Int) -> Int {
        var end = start
        while end < units.count, Unit.isLetter(units[end]) { end += 1 }
        return end
    }

    private func lowercasedWord(at start: Int) -> String { units.string(start..<wordEnd(at: start)).lowercased() }

    /// Skips quotes, brackets and dashes in front of a word.
    private func wordStart(from start: Int) -> Int {
        var i = start
        while i < units.count,
            Unit.isQuote(units[i]) || Unit.isOpenBracket(units[i]) || Unit.isDash(units[i])
                || Unit.isInvisible(units[i]) || Unit.isSpace(units[i]) && !Unit.isNewline(units[i])
        {
            i += 1
        }
        return i
    }

    private func isStarter(at word: Int) -> Bool {
        let end = wordEnd(at: word)
        guard end > word, Unit.isUppercase(units[word]) else { return false }
        // "J. A. Smith": the A is an initial.
        if end < units.count, units[end] == Unit.period, end - word == 1 { return false }
        return Abbreviations.starters.contains(units.string(word..<end).lowercased())
    }

    private func isEllipsis(endingAt end: Int) -> Bool {
        guard end > 0 else { return false }
        if units[end - 1] == Unit.ellipsis { return true }
        return end >= 2 && units[end - 1] == Unit.period && units[end - 2] == Unit.period
    }

    // MARK: Quotes

    /// Direction is judged by position, because „…“, “…”, »…« and «…» reuse the same characters.
    private func isCloser(at i: Int) -> Bool {
        let u = units[i]
        if Unit.isCloseBracket(u) { return true }
        guard Unit.isQuote(u) else { return false }
        guard i > 0, !Unit.isSpace(units[i - 1]) else { return isDetachedCloser(at: i) }
        var after = i + 1
        while after < units.count, Unit.isQuote(units[after]) || Unit.isCloseBracket(units[after]) { after += 1 }
        return after == units.count || !Unit.isWord(units[after])
    }

    private func isOpener(at i: Int) -> Bool {
        let u = units[i]
        guard Unit.isQuote(u) || Unit.isOpenBracket(u) else { return false }
        guard i > 0 else { return true }
        return Unit.isSpace(units[i - 1]) || isOpener(at: i - 1)
    }

    /// A quote with space on both sides, as in French « Oui ! ».
    private func isDetachedCloser(at i: Int) -> Bool {
        guard Unit.isQuote(units[i]) else { return false }
        if language == "fr", units[i] == 0xAB { return false }
        guard i > 0, Unit.isSpace(units[i - 1]), !Unit.isNewline(units[i - 1]) else { return false }
        return i + 1 == units.count || Unit.isSpace(units[i + 1])
    }

    private func skipClosers(before end: Int) -> Int {
        var i = end
        while i > 0, Unit.isQuote(units[i - 1]) || Unit.isCloseBracket(units[i - 1]) { i -= 1 }
        return i
    }

    // MARK: Spans

    func trimmed(_ range: Range<Int>) -> TextSpan? {
        var (start, end) = (range.lowerBound, range.upperBound)
        while start < end, Unit.isSpace(units[start]) { start += 1 }
        while end > start, Unit.isSpace(units[end - 1]) { end -= 1 }
        return start < end ? TextSpan(start: start, end: end) : nil
    }

    func hasNewline(in range: Range<Int>) -> Bool { units[range].contains(where: Unit.isNewline) }

    /// Letters, digits or surrogates (emoji), i.e. more than punctuation.
    func hasContent(_ span: TextSpan) -> Bool {
        units[span.start..<span.end].contains { Unit.isWord($0) || (0xD800...0xDFFF).contains($0) }
    }
}
