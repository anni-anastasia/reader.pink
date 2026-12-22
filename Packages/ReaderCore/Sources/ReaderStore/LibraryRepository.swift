import Foundation
import GRDB
import ReaderModels

/// Books and everything a reader attaches to them.
public struct LibraryRepository: Sendable {
    let db: AppDatabase
    public init(_ db: AppDatabase) { self.db = db }

    // MARK: Books

    public func add(_ book: Book) async throws { try await db.writer.write { try book.insert($0) } }

    public func book(id: EntityID) async throws -> Book? {
        try await db.writer.read { try Book.fetchOne($0, key: id) }
    }

    /// Most recently opened first, then most recently added.
    public func books(in collectionId: EntityID? = nil) async throws -> [Book] {
        try await db.writer.read { db in
            let filter =
                collectionId == nil ? "" : "WHERE id IN (SELECT bookId FROM collectionBook WHERE collectionId = ?)"
            return try Book.fetchAll(
                db, sql: "SELECT * FROM book \(filter) ORDER BY COALESCE(lastOpenedAt, addedAt) DESC, id DESC",
                arguments: collectionId.map { [$0] } ?? [])
        }
    }

    /// Saves title, author, language, and voice. Never touches the reading position, which the reader saves
    /// concurrently.
    public func updateDetails(of book: Book) async throws {
        try await db.writer.write {
            try book.update($0, columns: ["title", "author", "languageOverride", "voiceId"])
        }
    }

    public func savePosition(bookId: EntityID, locator: Locator, progress: Double) async throws {
        try await db.writer.write { db in
            try db.execute(
                sql: """
                    UPDATE book SET spineIndex = ?, blockIndex = ?, offset = ?, progress = ?, lastOpenedAt = ?
                    WHERE id = ?
                    """,
                arguments: [
                    locator.spineIndex, locator.blockIndex, locator.offset, progress,
                    DateCoding.string(Date()), bookId,
                ])
        }
    }

    public func deleteBook(id: EntityID) async throws {
        _ = try await db.writer.write { try Book.deleteOne($0, key: id) }
    }

    // MARK: Bookmarks and highlights

    public func bookmarks(bookId: EntityID) async throws -> [Bookmark] {
        try await db.writer.read {
            try Bookmark.filter(Column("bookId") == bookId)
                .order(Column("spineIndex"), Column("blockIndex"), Column("offset")).fetchAll($0)
        }
    }
    public func add(_ bookmark: Bookmark) async throws { try await db.writer.write { try bookmark.insert($0) } }
    public func deleteBookmark(id: EntityID) async throws {
        _ = try await db.writer.write { try Bookmark.deleteOne($0, key: id) }
    }

    public func highlights(bookId: EntityID) async throws -> [Highlight] {
        try await db.writer.read {
            try Highlight.filter(Column("bookId") == bookId)
                .order(Column("spineIndex"), Column("startBlock"), Column("startOffset")).fetchAll($0)
        }
    }
    /// Inserts or updates.
    public func save(_ highlight: Highlight) async throws { try await db.writer.write { try highlight.save($0) } }
    public func deleteHighlight(id: EntityID) async throws {
        _ = try await db.writer.write { try Highlight.deleteOne($0, key: id) }
    }

    // MARK: Collections

    public func collections() async throws -> [BookCollection] {
        try await db.writer.read {
            try BookCollection.order(Column("name").collating(.localizedCaseInsensitiveCompare)).fetchAll($0)
        }
    }
    /// Inserts or renames.
    public func save(_ collection: BookCollection) async throws {
        try await db.writer.write { try collection.save($0) }
    }
    public func deleteCollection(id: EntityID) async throws {
        _ = try await db.writer.write { try BookCollection.deleteOne($0, key: id) }
    }
    public func collectionIds(bookId: EntityID) async throws -> Set<EntityID> {
        try await db.writer.read {
            Set(
                try String.fetchAll(
                    $0, sql: "SELECT collectionId FROM collectionBook WHERE bookId = ?", arguments: [bookId]))
        }
    }
    public func setMembership(bookId: EntityID, collectionId: EntityID, isMember: Bool) async throws {
        try await db.writer.write { db in
            try db.execute(
                sql: isMember
                    ? "INSERT OR IGNORE INTO collectionBook (bookId, collectionId) VALUES (?, ?)"
                    : "DELETE FROM collectionBook WHERE bookId = ? AND collectionId = ?",
                arguments: [bookId, collectionId])
        }
    }

    // MARK: Pronunciation

    public func pronunciationRules(bookId: EntityID) async throws -> [PronunciationRule] {
        try await db.writer.read {
            try PronunciationRule.filter(Column("bookId") == bookId).order(Column("word")).fetchAll($0)
        }
    }
    /// Replaces an existing rule for the same word.
    public func save(_ rule: PronunciationRule) async throws {
        try await db.writer.write { db in
            try PronunciationRule
                .filter(Column("bookId") == rule.bookId && Column("word") == rule.word && Column("id") != rule.id)
                .deleteAll(db)
            try rule.save(db)
        }
    }
    public func deletePronunciationRule(id: EntityID) async throws {
        _ = try await db.writer.write { try PronunciationRule.deleteOne($0, key: id) }
    }
}
