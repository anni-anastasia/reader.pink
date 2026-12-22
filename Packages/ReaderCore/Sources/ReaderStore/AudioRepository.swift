import Foundation
import GRDB
import ReaderModels

public struct AudioRepository: Sendable {
    let db: AppDatabase
    public init(_ db: AppDatabase) { self.db = db }

    public func audiobooks() async throws -> [Audiobook] {
        try await db.writer.read {
            try Audiobook.fetchAll(
                $0, sql: "SELECT * FROM audiobook ORDER BY COALESCE(lastPlayedAt, createdAt) DESC, id DESC")
        }
    }
    public func audiobook(id: EntityID) async throws -> Audiobook? {
        try await db.writer.read { try Audiobook.fetchOne($0, key: id) }
    }
    public func audiobooks(bookId: EntityID) async throws -> [Audiobook] {
        try await db.writer.read {
            try Audiobook.filter(Column("bookId") == bookId).order(Column("createdAt").desc).fetchAll($0)
        }
    }

    public func add(_ audiobook: Audiobook, tracks: [AudioTrack]) async throws {
        try await db.writer.write { db in
            try audiobook.insert(db)
            for track in tracks { try track.insert(db) }
        }
    }
    public func delete(id: EntityID) async throws {
        _ = try await db.writer.write { try Audiobook.deleteOne($0, key: id) }
    }
    public func link(id: EntityID, bookId: EntityID?) async throws {
        try await db.writer.write {
            try $0.execute(sql: "UPDATE audiobook SET bookId = ? WHERE id = ?", arguments: [bookId, id])
        }
    }
    public func savePosition(id: EntityID, trackIndex: Int, position: Double) async throws {
        try await db.writer.write {
            try $0.execute(
                sql: "UPDATE audiobook SET trackIndex = ?, position = ?, lastPlayedAt = ? WHERE id = ?",
                arguments: [trackIndex, position, DateCoding.string(Date()), id])
        }
    }

    public func tracks(audiobookId: EntityID) async throws -> [AudioTrack] {
        try await db.writer.read {
            try AudioTrack.filter(Column("audiobookId") == audiobookId).order(Column("index")).fetchAll($0)
        }
    }
    public func parts(trackId: EntityID) async throws -> [AudioPart] {
        try await db.writer.read {
            try AudioPart.filter(Column("trackId") == trackId).order(Column("index")).fetchAll($0)
        }
    }

    public func setPartCount(trackId: EntityID, count: Int) async throws {
        try await db.writer.write {
            try $0.execute(sql: "UPDATE audioTrack SET partCount = ? WHERE id = ?", arguments: [count, trackId])
        }
    }

    /// Records a finished part and marks the track ready once all its parts exist. Returns whether it is ready.
    @discardableResult
    public func complete(_ part: AudioPart) async throws -> Bool {
        try await db.writer.write { db in
            // The audiobook may have been deleted while this part was rendering.
            guard let track = try AudioTrack.fetchOne(db, key: part.trackId) else { return false }
            try db.execute(
                sql: "DELETE FROM audioPart WHERE trackId = ? AND \"index\" = ?", arguments: [part.trackId, part.index])
            try part.insert(db)
            let done = try AudioPart.filter(Column("trackId") == part.trackId).fetchAll(db)
            let ready = track.partCount > 0 && done.count >= track.partCount
            try db.execute(
                sql: "UPDATE audioTrack SET duration = ?, isReady = ? WHERE id = ?",
                arguments: [done.reduce(0) { $0 + $1.duration }, ready, part.trackId])
            return ready
        }
    }

    /// Discards generated audio of a track, for regenerating with changed pronunciation or voice.
    public func resetTrack(id: EntityID) async throws {
        try await db.writer.write { db in
            try AudioPart.filter(Column("trackId") == id).deleteAll(db)
            try db.execute(
                sql: "UPDATE audioTrack SET partCount = 0, duration = 0, isReady = 0 WHERE id = ?", arguments: [id])
        }
    }

    /// Removes a track that turned out to have nothing to speak, closing the gap in the numbering.
    public func removeTrack(id: EntityID) async throws {
        try await db.writer.write { db in
            guard let track = try AudioTrack.fetchOne(db, key: id) else { return }
            try track.delete(db)
            let later =
                try AudioTrack
                .filter(Column("audiobookId") == track.audiobookId && Column("index") > track.index)
                .order(Column("index")).fetchAll(db)
            for var other in later {
                other.index -= 1
                try other.update(db)
            }
            try db.execute(
                sql: "UPDATE audiobook SET trackIndex = trackIndex - 1 WHERE id = ? AND trackIndex > ?",
                arguments: [track.audiobookId, track.index])
        }
    }
}
