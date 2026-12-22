import Foundation
import ReaderModels

public struct RSVPSettings: Codable, Hashable, Sendable {
    /// 100...1000 when used.
    public var wordsPerMinute: Int = 300
    /// Words shown at once, 1...3.
    public var chunkSize: Int = 1
    public var punctuationPauses: Bool = true
    public var rampUp: Bool = true
    /// Longer words are shown in pieces. At least 8 when used.
    public var maxWordLength: Int = 16
    public init() {}
}

public struct RSVPFrame: Hashable, Sendable {
    public let text: String
    /// Where the frame starts.
    public let locator: Locator
    public let range: TextSpan
    /// Character index in `text` of the letter that stays in place on screen.
    public let focusIndex: Int
    /// Seconds, without ramp.
    public let duration: Double
    public let sentenceStart: Locator
    public let endsParagraph: Bool
}

public struct RSVPEngine: Sendable {
    private let settings: RSVPSettings
    private let language: String

    public init(settings: RSVPSettings, language: String) {
        self.settings = settings
        self.language = language
    }

    // MARK: Frames

    public func frames(for chapter: ChapterText) -> [RSVPFrame] {
        var hyphenators: [String: Hyphenator] = [:]
        var frames: [RSVPFrame] = []
        for block in chapter.blocks {
            appendFrames(of: block, spineIndex: chapter.spineIndex, hyphenators: &hyphenators, to: &frames)
        }
        return frames
    }

    private func appendFrames(
        of block: TextBlock, spineIndex: Int, hyphenators: inout [String: Hyphenator], to frames: inout [RSVPFrame]
    ) {
        let text = AudibleText(block: block, dropInvisible: false)
        guard !text.units.isEmpty else { return }
        let blockLanguage = block.language ?? language
        let sentences = SentenceSplitter(language: blockLanguage).sentences(in: text.units.string(0..<text.units.count))

        for (index, sentence) in sentences.enumerated() {
            var tokens: [Token] = []
            for word in words(in: sentence, of: text.units) {
                let offset = text.origin[word.lowerBound]
                let run = block.languageRuns.last { $0.range.contains(offset) }
                let wordLanguage = run?.language ?? blockLanguage
                let hyphenator = hyphenators[wordLanguage] ?? Hyphenator(language: wordLanguage)
                hyphenators[wordLanguage] = hyphenator
                tokens += pieces(of: word, in: text.units, hyphenator: hyphenator)
            }
            let start = Locator(
                spineIndex: spineIndex, blockIndex: block.index, offset: text.origin[sentence.start])
            let isLastSentence = index == sentences.count - 1
            let chunks = chunks(of: tokens)
            for (chunkIndex, chunk) in chunks.enumerated() {
                guard let first = chunk.first, let last = chunk.last else { continue }
                let endsSentence = chunkIndex == chunks.count - 1
                let endsParagraph = endsSentence && isLastSentence
                let range = text.original(first.range.lowerBound..<last.range.upperBound)
                let (shown, focus) = display(chunk)
                var beats = chunk.reduce(0) { $0 + $1.beats }
                if settings.punctuationPauses {
                    beats =
                        beats * Self.pauseCompensation
                        + pause(
                            after: last, endsSentence: endsSentence, endsParagraph: endsParagraph, kind: block.kind)
                }
                frames.append(
                    RSVPFrame(
                        text: shown,
                        locator: Locator(spineIndex: spineIndex, blockIndex: block.index, offset: range.start),
                        range: range, focusIndex: focus, duration: beats * secondsPerWord,
                        sentenceStart: start, endsParagraph: endsParagraph))
            }
        }
    }

    /// Something shown without a break: a word with its punctuation, or a piece of a long word.
    private struct Token {
        var range: Range<Int>
        var text: String
        /// Time to read it, in words, without pauses.
        var beats: Double
        /// More of the same word follows.
        var continues = false
        /// No space between this and the next token ("Wort—Wort").
        var gluesToNext = false
    }

    /// Splits at whitespace and after dashes between letters. Lone punctuation joins the word before it, or the
    /// word after it at the start of a sentence.
    private func words(in sentence: TextSpan, of units: [UInt16]) -> [Range<Int>] {
        var raw: [Range<Int>] = []
        var start = sentence.start
        for i in sentence.start...sentence.end {
            if i == sentence.end || Unit.isSpace(units[i]) {
                if start < i { raw.append(start..<i) }
                start = i + 1
            } else if i > start, i + 1 < sentence.end, Unit.isDash(units[i]) || units[i] == Unit.ellipsis,
                Unit.isLetter(units[i - 1]), Unit.isLetter(units[i + 1])
            {
                raw.append(start..<(i + 1))
                start = i + 1
            }
        }
        var words: [Range<Int>] = []
        var lead: Int?
        for range in raw {
            if Self.hasContent(units.string(range)) {
                words.append((lead ?? range.lowerBound)..<range.upperBound)
                lead = nil
            } else if let last = words.last {
                words[words.count - 1] = last.lowerBound..<range.upperBound
            } else {
                lead = lead ?? range.lowerBound
            }
        }
        // A sentence of nothing but punctuation, such as "* * *".
        if let lead { words.append(lead..<sentence.end) }
        return words
    }

    private static func hasContent(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            scalar.properties.isAlphabetic || scalar.properties.numericType != nil
                || scalar.properties.generalCategory == .otherSymbol
        }
    }

    private func pieces(of word: Range<Int>, in units: [UInt16], hyphenator: Hyphenator) -> [Token] {
        let limit = max(settings.maxWordLength, 8)
        // Only the word itself is split; attached punctuation (" –") stays with the last piece.
        var pieces = hyphenator.pieces(of: wordRange(in: word, units: units), in: units, limit: limit)
        if !pieces.isEmpty {
            pieces[0].range = word.lowerBound..<pieces[0].range.upperBound
            let last = pieces.count - 1
            pieces[last].range = pieces[last].range.lowerBound..<word.upperBound
        }
        let glues = word.upperBound < units.count && !Unit.isSpace(units[word.upperBound])
        return pieces.enumerated().map { index, piece in
            let isLast = index == pieces.count - 1
            var text = Self.visible(units[piece.range])
            if piece.addsHyphen { text += "-" }
            return Token(
                range: piece.range, text: text, beats: beats(for: text) * (pieces.count > 1 ? 0.85 : 1),
                continues: !isLast, gluesToNext: isLast && glues)
        }
    }

    /// The part between spaces that has the letters.
    private func wordRange(in range: Range<Int>, units: [UInt16]) -> Range<Int> {
        var start = range.lowerBound
        for i in range.lowerBound...range.upperBound where i == range.upperBound || Unit.isSpace(units[i]) {
            if start < i, Self.hasContent(units.string(start..<i)) { return start..<i }
            start = i + 1
        }
        return range
    }

    private static func visible(_ units: ArraySlice<UInt16>) -> String {
        let shown = units.compactMap { unit -> UInt16? in
            Unit.isInvisible(unit) ? nil : Unit.isSpace(unit) ? 0x20 : unit
        }
        return String(decoding: shown, as: UTF16.self)
    }

    /// Groups the tokens of one sentence. A chunk also ends at a clause pause and after a piece of a long word.
    private func chunks(of tokens: [Token]) -> [[Token]] {
        let size = min(max(settings.chunkSize, 1), 3)
        let maxLength = max(settings.maxWordLength, 8) * 2
        var chunks: [[Token]] = []
        var current: [Token] = []
        var length = 0
        for token in tokens {
            let tokenLength = token.text.count
            if !current.isEmpty, token.continues || length + tokenLength > maxLength {
                chunks.append(current)
                current = []
                length = 0
            }
            current.append(token)
            length += tokenLength + 1
            if current.count == size || token.continues || Self.endsClause(token.text) {
                chunks.append(current)
                current = []
                length = 0
            }
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }

    // MARK: Timing

    /// Pauses add about this much time to ordinary prose; words get shorter so the average stays at the set speed.
    private static let pauseCompensation = 0.85

    private var secondsPerWord: Double { 60 / Double(min(max(settings.wordsPerMinute, 100), 1000)) }

    private func beats(for text: String) -> Double {
        // Digits are read out as words, so they count double.
        let letters = text.reduce(0) { $0 + ($1.isNumber ? 2 : $1.isLetter ? 1 : 0) }
        return letters <= 8 ? 1 : min(1 + 0.05 * Double(letters - 8), 1.6)
    }

    private func pause(
        after token: Token, endsSentence: Bool, endsParagraph: Bool, kind: BlockKind
    ) -> Double {
        if endsParagraph { return kind == .heading ? 2.5 : 1.8 }
        if token.continues { return 0 }
        // A line of verse may end without punctuation.
        if endsSentence { return Self.lastMark(of: token.text).map(Self.sentenceMarks.contains) == true ? 1.2 : 0.5 }
        return Self.endsClause(token.text) ? 0.5 : 0
    }

    private static let sentenceMarks: Set<Character> = [".", "!", "?", "…", ":"]
    /// No dot: inside a sentence it belongs to an abbreviation or ordinal.
    private static let clauseMarks: Set<Character> = [",", ";", ":", "–", "—", "…", "!", "?"]
    private static let closers: Set<Character> = [
        "\"", "'", "“", "”", "„", "‘", "’", "‚", "«", "»", "‹", "›", ")", "]", "}", " ",
    ]

    /// The last character that is not a closing quote or bracket.
    private static func lastMark(of text: String) -> Character? { text.last { !closers.contains($0) } }
    private static func endsClause(_ text: String) -> Bool {
        lastMark(of: text).map(clauseMarks.contains) ?? false
    }

    /// Factor for the duration of a frame after pressing play: starts at 2 and eases to 1 over 12 frames.
    public func rampFactor(framesSinceStart: Int) -> Double {
        let length = 12.0
        let position = Double(max(framesSinceStart, 0))
        guard settings.rampUp, position < length else { return 1 }
        let rest = 1 - position / length
        return 1 + rest * rest
    }

    // MARK: Display

    private func display(_ chunk: [Token]) -> (text: String, focus: Int) {
        var text = ""
        for (index, token) in chunk.enumerated() {
            text += token.text
            if index < chunk.count - 1, !token.gluesToNext { text += " " }
        }
        return (text, Self.focusIndex(of: Array(text)))
    }

    /// The optimal recognition point: slightly left of the middle of the word, counted in letters. In a chunk it
    /// is the one of the word around the middle.
    static func focusIndex(of text: [Character]) -> Int {
        var words: [[Int]] = [[]]
        for (index, character) in text.enumerated() {
            if character.isWhitespace {
                words.append([])
            } else if character.isLetter || character.isNumber {
                words[words.count - 1].append(index)
            }
        }
        words.removeAll(where: \.isEmpty)
        let middle = text.count / 2
        guard let word = words.last(where: { ($0.first ?? 0) <= middle }) ?? words.first else { return 0 }
        let position =
            switch word.count {
            case ...1: 0
            case 2...5: 1
            case 6...9: 2
            case 10...13: 3
            default: 4
            }
        return word[position]
    }

    // MARK: Navigation

    /// The last frame starting at or before `locator`, clamped to the first frame. 0 if there are no frames.
    public static func frameIndex(at locator: Locator, in frames: [RSVPFrame]) -> Int {
        var low = 0
        var high = frames.count
        while low < high {
            let middle = (low + high) / 2
            if frames[middle].locator <= locator { low = middle + 1 } else { high = middle }
        }
        return max(low - 1, 0)
    }

    /// First frame of the current sentence, or of the previous one if at most one frame into the current.
    public static func sentenceStartIndex(before index: Int, in frames: [RSVPFrame]) -> Int {
        guard !frames.isEmpty else { return 0 }
        func start(of index: Int) -> Int {
            var first = index
            while first > 0, frames[first - 1].sentenceStart == frames[index].sentenceStart { first -= 1 }
            return first
        }
        let current = min(max(index, 0), frames.count - 1)
        let first = start(of: current)
        return current - first <= 1 && first > 0 ? start(of: first - 1) : first
    }
}
