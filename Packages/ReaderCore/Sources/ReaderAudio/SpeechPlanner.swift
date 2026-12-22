import Foundation
import ReaderModels
import ReaderText

/// One utterance: a sentence, or the part of a sentence that is in one language.
public struct SpeechSegment: Hashable, Sendable {
    public var blockIndex: Int
    /// Where the segment comes from in the block's original text.
    public var range: TextSpan
    /// What is spoken (silent ranges dropped, pronunciation rules applied).
    public var text: String
    public var language: String
    /// Seconds of silence after the segment.
    public var pauseAfter: Double
    private var speakable: SpeakableText?

    /// Without `speakable`, `text` is assumed to be the block's text in `range`.
    public init(
        blockIndex: Int, range: TextSpan, text: String, language: String, pauseAfter: Double = 0,
        speakable: SpeakableText? = nil
    ) {
        self.blockIndex = blockIndex
        self.range = range
        self.text = text
        self.language = language
        self.pauseAfter = pauseAfter
        self.speakable = speakable
    }

    /// Maps a UTF-16 range in `text` to the block's original text, always inside `range`.
    public func originalRange(for spoken: TextSpan) -> TextSpan {
        let mapped: TextSpan
        if let speakable {
            mapped = speakable.originalRange(for: spoken)
        } else if text.utf16.count == range.length {
            mapped = TextSpan(start: range.start + spoken.start, end: range.start + spoken.end)
        } else {
            return range
        }
        let start = min(max(mapped.start, range.start), range.end)
        return TextSpan(start: start, end: min(max(mapped.end, start), range.end))
    }

    // `speakable` is derived from the other values and is not Hashable.
    public static func == (a: SpeechSegment, b: SpeechSegment) -> Bool {
        a.blockIndex == b.blockIndex && a.range == b.range && a.text == b.text && a.language == b.language
            && a.pauseAfter == b.pauseAfter
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(blockIndex)
        hasher.combine(range)
        hasher.combine(text)
        hasher.combine(language)
        hasher.combine(pauseAfter)
    }
}

/// What goes into one audio file.
public struct SpeechPart: Sendable {
    public var index: Int
    public var segments: [SpeechSegment]
    public init(index: Int, segments: [SpeechSegment]) {
        self.index = index
        self.segments = segments
    }
}

/// Cuts a chapter into parts and utterances. Same input, same output: resuming a half-finished
/// audiobook relies on part N always covering the same text.
public struct SpeechPlanner: Sendable {
    // Apple's voices already end each utterance with about 0.2 s of silence.
    static let sentencePause = 0.15
    static let paragraphPause = 0.5
    static let headingPause = 0.9

    private let bookLanguage: String
    private let rules: [PronunciationRule]

    public init(bookLanguage: String, rules: [PronunciationRule]) {
        self.bookLanguage = bookLanguage
        self.rules = rules
    }

    /// `targetLength` is in UTF-16 units of spoken text. A part is only longer than that if it is one sentence.
    public func parts(for chapter: ChapterText, targetLength: Int = 2000) -> [SpeechPart] {
        let target = max(1, targetLength)
        var parts: [SpeechPart] = []
        var current: [SpeechSegment] = []
        var length = 0

        func flush() {
            guard !current.isEmpty else { return }
            parts.append(SpeechPart(index: parts.count, segments: current))
            current = []
            length = 0
        }
        func append(_ segments: [SpeechSegment]) {
            current += segments
            length += Self.length(of: segments)
        }

        for block in chapter.blocks {
            let sentences = sentences(of: block)
            let blockLength = sentences.reduce(0) { $0 + Self.length(of: $1) }
            if length + blockLength > target { flush() }
            if blockLength <= target {
                append(sentences.flatMap { $0 })
            } else {
                for sentence in sentences {
                    if length + Self.length(of: sentence) > target { flush() }
                    append(sentence)
                }
                // Continue after an oversized block with a fresh part, at a block boundary.
                if length > target / 2 { flush() }
            }
        }
        flush()
        return parts
    }

    private static func length(of segments: [SpeechSegment]) -> Int {
        segments.reduce(0) { $0 + $1.text.utf16.count }
    }

    /// The block's segments grouped by sentence. Sentences with nothing to say are left out.
    private func sentences(of block: TextBlock) -> [[SpeechSegment]] {
        let language = block.language ?? bookLanguage
        let text = block.text as NSString
        var result: [[SpeechSegment]] = []
        for sentence in SentenceSplitter(language: language).sentences(in: block.text) {
            var segments: [SpeechSegment] = []
            for run in Self.runs(in: sentence, of: block, language: language) {
                guard let range = Self.trimmed(run.range, in: text) else { continue }
                let speakable = SpeakableText(block: block, range: range, rules: rules)
                guard Self.isPronounceable(speakable.text) else { continue }
                segments.append(
                    SpeechSegment(
                        blockIndex: block.index, range: range, text: speakable.text, language: run.language,
                        speakable: speakable
                    ))
            }
            guard !segments.isEmpty else { continue }
            segments[segments.count - 1].pauseAfter = Self.sentencePause
            result.append(segments)
        }
        if var last = result.popLast() {
            last[last.count - 1].pauseAfter = block.kind == .heading ? Self.headingPause : Self.paragraphPause
            result.append(last)
        }
        return result
    }

    /// Splits `sentence` where the language changes. Of nested runs the shortest (innermost) wins, and a
    /// run in the same primary language ("en-GB" in "en") does not interrupt the sentence.
    static func runs(in sentence: TextSpan, of block: TextBlock, language: String) -> [LanguageRun] {
        var cuts: Set<Int> = [sentence.start, sentence.end]
        for run in block.languageRuns {
            for offset in [run.range.start, run.range.end] where sentence.contains(offset) { cuts.insert(offset) }
        }
        let sorted = cuts.sorted()
        var result: [LanguageRun] = []
        for (start, end) in zip(sorted, sorted.dropFirst()) {
            let inner =
                block.languageRuns
                .filter { $0.range.start <= start && $0.range.end >= end }
                .min { $0.range.length < $1.range.length }?.language ?? language
            let spoken = LanguageTag.samePrimary(inner, language) ? language : inner
            if let last = result.last, LanguageTag.samePrimary(last.language, spoken) {
                result[result.count - 1].range.end = end
            } else {
                result.append(LanguageRun(range: TextSpan(start: start, end: end), language: spoken))
            }
        }
        return result
    }

    private static func trimmed(_ range: TextSpan, in text: NSString) -> TextSpan? {
        let whitespace = CharacterSet.whitespacesAndNewlines
        func isSpace(_ offset: Int) -> Bool {
            Unicode.Scalar(text.character(at: offset)).map(whitespace.contains) ?? false
        }
        var start = max(0, range.start)
        var end = min(text.length, range.end)
        while start < end, isSpace(start) { start += 1 }
        while end > start, isSpace(end - 1) { end -= 1 }
        return start < end ? TextSpan(start: start, end: end) : nil
    }

    private static func isPronounceable(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0.properties.isAlphabetic || $0.properties.numericType != nil }
    }
}
