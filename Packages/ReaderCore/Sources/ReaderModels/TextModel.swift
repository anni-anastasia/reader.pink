import Foundation

/// Half-open range of UTF-16 code units inside one block's text. UTF-16 because JavaScript, NSString,
/// and AVSpeechSynthesizer all count that way, so no conversion happens at any boundary.
public struct TextRange: Codable, Hashable, Sendable {
    public var start: Int
    public var end: Int
    public var length: Int { end - start }

    public init(start: Int, end: Int) {
        self.start = start
        self.end = max(start, end)
    }

    public func contains(_ offset: Int) -> Bool { offset >= start && offset < end }
}

/// A position in a book, shared by every reading mode and by audio.
public struct Locator: Codable, Hashable, Sendable, Comparable {
    public var spineIndex: Int
    public var blockIndex: Int
    /// UTF-16 offset in the block's text.
    public var offset: Int

    public init(spineIndex: Int, blockIndex: Int = 0, offset: Int = 0) {
        self.spineIndex = spineIndex
        self.blockIndex = blockIndex
        self.offset = offset
    }

    public static let start = Locator(spineIndex: 0)

    public static func < (a: Locator, b: Locator) -> Bool {
        (a.spineIndex, a.blockIndex, a.offset) < (b.spineIndex, b.blockIndex, b.offset)
    }
}

public enum BlockKind: String, Codable, Sendable { case heading, paragraph, preformatted }

/// A passage marked with `xml:lang`/`lang` that differs from its surroundings.
public struct LanguageRun: Codable, Hashable, Sendable {
    public var range: TextRange
    public var language: String
    public init(range: TextRange, language: String) {
        self.range = range
        self.language = language
    }
}

/// One paragraph-like run of text. `text` equals the rendered DOM text of `[data-b="index"]` exactly
/// (`<br>` counts as one "\n"), so offsets are valid in all modes.
public struct TextBlock: Codable, Hashable, Sendable, Identifiable {
    public var index: Int
    public var text: String
    public var kind: BlockKind
    /// Explicit language of the block, or nil for the book's language.
    public var language: String?
    public var languageRuns: [LanguageRun]
    /// Text that is shown but not spoken or flashed (footnote references).
    public var silentRanges: [TextRange]
    public var id: Int { index }

    public init(
        index: Int, text: String, kind: BlockKind = .paragraph, language: String? = nil,
        languageRuns: [LanguageRun] = [], silentRanges: [TextRange] = []
    ) {
        self.index = index
        self.text = text
        self.kind = kind
        self.language = language
        self.languageRuns = languageRuns
        self.silentRanges = silentRanges
    }
}

public struct ChapterText: Codable, Hashable, Sendable {
    public var spineIndex: Int
    public var title: String?
    public var blocks: [TextBlock]
    public init(spineIndex: Int, title: String? = nil, blocks: [TextBlock]) {
        self.spineIndex = spineIndex
        self.title = title
        self.blocks = blocks
    }
    public var utf16Length: Int { blocks.reduce(0) { $0 + $1.text.utf16.count } }
}

/// When a stretch of text is spoken within an audio part.
public struct SpokenMark: Codable, Hashable, Sendable {
    /// Seconds from the start of the part.
    public var time: Double
    public var blockIndex: Int
    public var range: TextRange
    public init(time: Double, blockIndex: Int, range: TextRange) {
        self.time = time
        self.blockIndex = blockIndex
        self.range = range
    }
}

/// A per-book pronunciation correction, applied to whole words before speech.
public struct PronunciationRule: Codable, Hashable, Sendable, Identifiable {
    public var id: EntityID
    public var bookId: EntityID
    public var word: String
    public var replacement: String
    public init(id: EntityID = ULID.generate(), bookId: EntityID, word: String, replacement: String) {
        self.id = id
        self.bookId = bookId
        self.word = word
        self.replacement = replacement
    }
}
