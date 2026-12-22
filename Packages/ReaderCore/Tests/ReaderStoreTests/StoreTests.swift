import Foundation
import ReaderModels
import Testing

@testable import ReaderStore

@Suite struct LibraryTests {
    let db: AppDatabase
    let library: LibraryRepository
    let audio: AudioRepository
    init() throws {
        db = try .inMemory()
        library = LibraryRepository(db)
        audio = AudioRepository(db)
    }

    @Test func bookRoundTripsAndPositionSurvivesDetailEdits() async throws {
        let book = Book(title: "Straße", author: "Ä", language: "de")
        try await library.add(book)
        let locator = Locator(spineIndex: 3, blockIndex: 7, offset: 42)
        try await library.savePosition(bookId: book.id, locator: locator, progress: 0.4)
        var stale = book
        stale.languageOverride = "de-AT"
        try await library.updateDetails(of: stale)
        let loaded = try #require(try await library.book(id: book.id))
        #expect(loaded.locator == locator)
        #expect(loaded.progress == 0.4)
        #expect(loaded.effectiveLanguage == "de-AT")
        #expect(loaded.lastOpenedAt != nil)
    }

    @Test func deletingABookRemovesAttachmentsButKeepsAudio() async throws {
        let book = Book(title: "B")
        try await library.add(book)
        try await library.add(Bookmark(bookId: book.id, locator: .start, snippet: "s"))
        try await library.save(
            Highlight(
                bookId: book.id, spineIndex: 0, startBlock: 0, startOffset: 0, endBlock: 1, endOffset: 4, text: "x"))
        let imported = Audiobook(bookId: book.id, kind: .imported, title: "A")
        try await audio.add(imported, tracks: [])
        try await library.deleteBook(id: book.id)
        #expect(try await library.bookmarks(bookId: book.id).isEmpty)
        #expect(try await library.highlights(bookId: book.id).isEmpty)
        let kept = try #require(try await audio.audiobook(id: imported.id))
        #expect(kept.bookId == nil)
    }

    @Test func collectionsFilterBooks() async throws {
        let a = Book(title: "A"), b = Book(title: "B")
        try await library.add(a)
        try await library.add(b)
        let shelf = BookCollection(name: "Krimis")
        try await library.save(shelf)
        try await library.setMembership(bookId: a.id, collectionId: shelf.id, isMember: true)
        try await library.setMembership(bookId: a.id, collectionId: shelf.id, isMember: true)
        #expect(try await library.books(in: shelf.id).map(\.id) == [a.id])
        #expect(try await library.books().count == 2)
        try await library.setMembership(bookId: a.id, collectionId: shelf.id, isMember: false)
        #expect(try await library.books(in: shelf.id).isEmpty)
    }

    @Test func pronunciationRuleReplacesSameWord() async throws {
        let book = Book(title: "A")
        try await library.add(book)
        try await library.save(PronunciationRule(bookId: book.id, word: "Nara", replacement: "Naara"))
        try await library.save(PronunciationRule(bookId: book.id, word: "Nara", replacement: "Nahra"))
        #expect(try await library.pronunciationRules(bookId: book.id).map(\.replacement) == ["Nahra"])
    }

    @Test func trackBecomesReadyWhenAllPartsExist() async throws {
        let book = Audiobook(kind: .generated, title: "A")
        let track = AudioTrack(audiobookId: book.id, index: 0, title: "1", spineIndex: 0)
        try await audio.add(book, tracks: [track])
        try await audio.setPartCount(trackId: track.id, count: 2)
        let mark = SpokenMark(time: 0.5, blockIndex: 1, range: TextSpan(start: 2, end: 5))
        func part(_ i: Int) -> AudioPart {
            AudioPart(trackId: track.id, index: i, fileName: "\(i)", duration: 10, marks: [mark])
        }
        #expect(try await audio.complete(part(0)) == false)
        #expect(try await audio.complete(part(0)) == false)
        #expect(try await audio.complete(part(1)))
        #expect(try await audio.tracks(audiobookId: book.id).first?.duration == 20)
        #expect(try await audio.parts(trackId: track.id).first?.marks == [mark])
        try await audio.delete(id: book.id)
        #expect(try await audio.complete(part(1)) == false)
    }

    @Test func removingATrackClosesTheGap() async throws {
        let book = Audiobook(kind: .generated, title: "A", trackIndex: 2)
        let tracks = (0..<4).map { AudioTrack(audiobookId: book.id, index: $0, title: "\($0)") }
        try await audio.add(book, tracks: tracks)
        try await audio.removeTrack(id: tracks[1].id)
        let left = try await audio.tracks(audiobookId: book.id)
        #expect(left.map(\.index) == [0, 1, 2])
        #expect(left.map(\.title) == ["0", "2", "3"])
        #expect(try await audio.audiobook(id: book.id)?.trackIndex == 1)
    }

    @Test func fileStoreReopens() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("store.sqlite")
        let book = Book(title: "Persistent")
        try await LibraryRepository(try .open(at: url)).add(book)
        #expect(try await LibraryRepository(try .open(at: url)).books().map(\.title) == ["Persistent"])
    }
}
