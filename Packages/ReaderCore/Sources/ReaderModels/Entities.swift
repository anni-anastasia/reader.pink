import Foundation

public struct Book: Codable, Hashable, Sendable, Identifiable {
    public var id: EntityID
    public var title: String
    public var author: String
    /// BCP-47 language found at import (metadata, corrected by detection).
    public var language: String
    /// User override, wins over `language`.
    public var languageOverride: String?
    /// File name of the cover inside the book's directory.
    public var coverFile: String?
    /// Voice chosen for this book, or nil for the per-language default.
    public var voiceId: String?
    public var spineIndex: Int
    public var blockIndex: Int
    public var offset: Int
    /// 0...1 over the whole book.
    public var progress: Double
    public var addedAt: Date
    public var lastOpenedAt: Date?

    public init(
        id: EntityID = ULID.generate(), title: String, author: String = "", language: String = "en",
        languageOverride: String? = nil, coverFile: String? = nil, voiceId: String? = nil,
        locator: Locator = .start, progress: Double = 0, addedAt: Date = Date(), lastOpenedAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.author = author
        self.language = language
        self.languageOverride = languageOverride
        self.coverFile = coverFile
        self.voiceId = voiceId
        self.spineIndex = locator.spineIndex
        self.blockIndex = locator.blockIndex
        self.offset = locator.offset
        self.progress = progress
        self.addedAt = addedAt
        self.lastOpenedAt = lastOpenedAt
    }

    public var effectiveLanguage: String { languageOverride ?? language }
    public var locator: Locator {
        get { Locator(spineIndex: spineIndex, blockIndex: blockIndex, offset: offset) }
        set { (spineIndex, blockIndex, offset) = (newValue.spineIndex, newValue.blockIndex, newValue.offset) }
    }
}

public struct Bookmark: Codable, Hashable, Sendable, Identifiable {
    public var id: EntityID
    public var bookId: EntityID
    public var spineIndex: Int
    public var blockIndex: Int
    public var offset: Int
    public var snippet: String
    public var createdAt: Date

    public init(
        id: EntityID = ULID.generate(), bookId: EntityID, locator: Locator, snippet: String, createdAt: Date = Date()
    ) {
        self.id = id
        self.bookId = bookId
        self.spineIndex = locator.spineIndex
        self.blockIndex = locator.blockIndex
        self.offset = locator.offset
        self.snippet = snippet
        self.createdAt = createdAt
    }
    public var locator: Locator { Locator(spineIndex: spineIndex, blockIndex: blockIndex, offset: offset) }
}

public enum HighlightColor: String, Codable, Sendable, CaseIterable { case yellow, green, blue, pink }

public struct Highlight: Codable, Hashable, Sendable, Identifiable {
    public var id: EntityID
    public var bookId: EntityID
    public var spineIndex: Int
    public var startBlock: Int
    public var startOffset: Int
    public var endBlock: Int
    public var endOffset: Int
    public var text: String
    public var note: String
    public var color: HighlightColor
    public var createdAt: Date

    public init(
        id: EntityID = ULID.generate(), bookId: EntityID, spineIndex: Int, startBlock: Int, startOffset: Int,
        endBlock: Int, endOffset: Int, text: String, note: String = "", color: HighlightColor = .yellow,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.bookId = bookId
        self.spineIndex = spineIndex
        self.startBlock = startBlock
        self.startOffset = startOffset
        self.endBlock = endBlock
        self.endOffset = endOffset
        self.text = text
        self.note = note
        self.color = color
        self.createdAt = createdAt
    }
    public var locator: Locator { Locator(spineIndex: spineIndex, blockIndex: startBlock, offset: startOffset) }
}

public struct BookCollection: Codable, Hashable, Sendable, Identifiable {
    public var id: EntityID
    public var name: String
    public var createdAt: Date
    public init(id: EntityID = ULID.generate(), name: String, createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
    }
}

public enum AudiobookKind: String, Codable, Sendable { case generated, imported }

public struct Audiobook: Codable, Hashable, Sendable, Identifiable {
    public var id: EntityID
    /// The EPUB this belongs to. Always set for generated audiobooks, optional for imported ones.
    public var bookId: EntityID?
    public var kind: AudiobookKind
    public var title: String
    public var author: String
    public var coverFile: String?
    public var voiceId: String?
    public var speechRate: Double
    public var trackIndex: Int
    /// Seconds into the current track.
    public var position: Double
    public var createdAt: Date
    public var lastPlayedAt: Date?

    public init(
        id: EntityID = ULID.generate(), bookId: EntityID? = nil, kind: AudiobookKind, title: String,
        author: String = "", coverFile: String? = nil, voiceId: String? = nil, speechRate: Double = 1,
        trackIndex: Int = 0, position: Double = 0, createdAt: Date = Date(), lastPlayedAt: Date? = nil
    ) {
        self.id = id
        self.bookId = bookId
        self.kind = kind
        self.title = title
        self.author = author
        self.coverFile = coverFile
        self.voiceId = voiceId
        self.speechRate = speechRate
        self.trackIndex = trackIndex
        self.position = position
        self.createdAt = createdAt
        self.lastPlayedAt = lastPlayedAt
    }
}

/// One chapter of an audiobook.
/// Imported: a window (`start`, `duration`) of `fileName`. Generated: the concatenation of its `AudioPart`s.
public struct AudioTrack: Codable, Hashable, Sendable, Identifiable {
    public var id: EntityID
    public var audiobookId: EntityID
    public var index: Int
    public var title: String
    public var spineIndex: Int?
    public var fileName: String?
    public var start: Double
    public var duration: Double
    /// Generated tracks: number of parts needed; 0 until planned. Imported tracks: 0.
    public var partCount: Int
    public var isReady: Bool

    public init(
        id: EntityID = ULID.generate(), audiobookId: EntityID, index: Int, title: String, spineIndex: Int? = nil,
        fileName: String? = nil, start: Double = 0, duration: Double = 0, partCount: Int = 0, isReady: Bool = false
    ) {
        self.id = id
        self.audiobookId = audiobookId
        self.index = index
        self.title = title
        self.spineIndex = spineIndex
        self.fileName = fileName
        self.start = start
        self.duration = duration
        self.partCount = partCount
        self.isReady = isReady
    }
}

/// A finished few-minute piece of a generated track. Parts are what makes generation resumable.
public struct AudioPart: Codable, Hashable, Sendable, Identifiable {
    public var id: EntityID
    public var trackId: EntityID
    public var index: Int
    public var fileName: String
    public var duration: Double
    public var marks: [SpokenMark]

    public init(
        id: EntityID = ULID.generate(), trackId: EntityID, index: Int, fileName: String, duration: Double,
        marks: [SpokenMark]
    ) {
        self.id = id
        self.trackId = trackId
        self.index = index
        self.fileName = fileName
        self.duration = duration
        self.marks = marks
    }
}
