import Foundation
import GRDB
import ReaderModels

public struct AppDatabase: Sendable {
    let writer: any DatabaseWriter

    private init(_ writer: any DatabaseWriter) throws {
        self.writer = writer
        try Migrations.make().migrate(writer)
    }

    /// File-backed store (WAL). Readable after first unlock so audio can save its position on the lock screen.
    public static func open(at url: URL) throws -> AppDatabase {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let pool = try DatabasePool(path: url.path)
        #if os(iOS)
            try? fm.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path)
        #endif
        return try AppDatabase(pool)
    }

    /// In-memory store for tests and previews.
    public static func inMemory() throws -> AppDatabase { try AppDatabase(try DatabaseQueue()) }
}

enum Migrations {
    static func make() -> DatabaseMigrator {
        var m = DatabaseMigrator()
        // Never edit a shipped migration. Add v2, v3, … plus a test migrating from the previous version.
        m.registerMigration("v1") { db in try db.execute(sql: v1) }
        return m
    }

    private static let v1 = """
        CREATE TABLE book (
          id TEXT PRIMARY KEY NOT NULL,
          title TEXT NOT NULL,
          author TEXT NOT NULL,
          language TEXT NOT NULL,
          languageOverride TEXT,
          coverFile TEXT,
          voiceId TEXT,
          spineIndex INTEGER NOT NULL,
          blockIndex INTEGER NOT NULL,
          offset INTEGER NOT NULL,
          progress REAL NOT NULL,
          addedAt TEXT NOT NULL,
          lastOpenedAt TEXT
        );
        CREATE TABLE bookmark (
          id TEXT PRIMARY KEY NOT NULL,
          bookId TEXT NOT NULL REFERENCES book(id) ON DELETE CASCADE,
          spineIndex INTEGER NOT NULL,
          blockIndex INTEGER NOT NULL,
          offset INTEGER NOT NULL,
          snippet TEXT NOT NULL,
          createdAt TEXT NOT NULL
        );
        CREATE INDEX bookmark_book ON bookmark(bookId);
        CREATE TABLE highlight (
          id TEXT PRIMARY KEY NOT NULL,
          bookId TEXT NOT NULL REFERENCES book(id) ON DELETE CASCADE,
          spineIndex INTEGER NOT NULL,
          startBlock INTEGER NOT NULL,
          startOffset INTEGER NOT NULL,
          endBlock INTEGER NOT NULL,
          endOffset INTEGER NOT NULL,
          text TEXT NOT NULL,
          note TEXT NOT NULL,
          color TEXT NOT NULL,
          createdAt TEXT NOT NULL
        );
        CREATE INDEX highlight_book ON highlight(bookId);
        CREATE TABLE bookCollection (
          id TEXT PRIMARY KEY NOT NULL,
          name TEXT NOT NULL,
          createdAt TEXT NOT NULL
        );
        CREATE TABLE collectionBook (
          collectionId TEXT NOT NULL REFERENCES bookCollection(id) ON DELETE CASCADE,
          bookId TEXT NOT NULL REFERENCES book(id) ON DELETE CASCADE,
          PRIMARY KEY (collectionId, bookId)
        );
        CREATE TABLE pronunciationRule (
          id TEXT PRIMARY KEY NOT NULL,
          bookId TEXT NOT NULL REFERENCES book(id) ON DELETE CASCADE,
          word TEXT NOT NULL,
          replacement TEXT NOT NULL,
          UNIQUE (bookId, word)
        );
        CREATE TABLE audiobook (
          id TEXT PRIMARY KEY NOT NULL,
          bookId TEXT REFERENCES book(id) ON DELETE SET NULL,
          kind TEXT NOT NULL,
          title TEXT NOT NULL,
          author TEXT NOT NULL,
          coverFile TEXT,
          voiceId TEXT,
          speechRate REAL NOT NULL,
          trackIndex INTEGER NOT NULL,
          position REAL NOT NULL,
          createdAt TEXT NOT NULL,
          lastPlayedAt TEXT
        );
        CREATE TABLE audioTrack (
          id TEXT PRIMARY KEY NOT NULL,
          audiobookId TEXT NOT NULL REFERENCES audiobook(id) ON DELETE CASCADE,
          "index" INTEGER NOT NULL,
          title TEXT NOT NULL,
          spineIndex INTEGER,
          fileName TEXT,
          start REAL NOT NULL,
          duration REAL NOT NULL,
          partCount INTEGER NOT NULL,
          isReady INTEGER NOT NULL,
          UNIQUE (audiobookId, "index")
        );
        CREATE TABLE audioPart (
          id TEXT PRIMARY KEY NOT NULL,
          trackId TEXT NOT NULL REFERENCES audioTrack(id) ON DELETE CASCADE,
          "index" INTEGER NOT NULL,
          fileName TEXT NOT NULL,
          duration REAL NOT NULL,
          marks TEXT NOT NULL,
          UNIQUE (trackId, "index")
        );
        """
}

enum StoreDates {
    /// Same text format as `DateCoding` (ISO-8601 UTC, milliseconds), so text order is time order.
    static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'"
        return f
    }()
}

protocol StoreRecord: FetchableRecord, PersistableRecord {}
extension StoreRecord {
    public static func databaseDateEncodingStrategy(for column: String) -> DatabaseDateEncodingStrategy {
        .formatted(StoreDates.formatter)
    }
    public static func databaseDateDecodingStrategy(for column: String) -> DatabaseDateDecodingStrategy {
        .formatted(StoreDates.formatter)
    }
}

extension Book: StoreRecord { public static let databaseTableName = "book" }
extension Bookmark: StoreRecord { public static let databaseTableName = "bookmark" }
extension Highlight: StoreRecord { public static let databaseTableName = "highlight" }
extension BookCollection: StoreRecord { public static let databaseTableName = "bookCollection" }
extension PronunciationRule: StoreRecord { public static let databaseTableName = "pronunciationRule" }
extension Audiobook: StoreRecord { public static let databaseTableName = "audiobook" }
extension AudioTrack: StoreRecord { public static let databaseTableName = "audioTrack" }
extension AudioPart: StoreRecord { public static let databaseTableName = "audioPart" }
