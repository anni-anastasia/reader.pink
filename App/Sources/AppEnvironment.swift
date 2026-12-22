import Foundation
import Observation
import ReaderAudio
import ReaderEPUB
import ReaderModels
import ReaderStore

/// Composition root: owns the database, files, player, and audiobook generation.
@Observable
@MainActor
final class AppEnvironment {
    let library: LibraryRepository
    let audio: AudioRepository
    let files: AppFiles
    let settings: ReaderSettings
    let player: PlayerController
    let generation: GenerationController
    let voiceTest: VoiceTest
    let speechServer: SpeechServerStore

    /// Bumped whenever books or audiobooks change, so lists reload via `.task(id:)`.
    private(set) var revision = 0
    var alert: AppAlert?
    var isImporting = false

    init(
        database: AppDatabase, files: AppFiles, settings: ReaderSettings, renderer: any PartRendering,
        defaults: UserDefaults = .standard
    ) {
        library = LibraryRepository(database)
        audio = AudioRepository(database)
        self.files = files
        self.settings = settings
        speechServer = SpeechServerStore(defaults: defaults, renderer: AppVoices.renderer.server)
        player = PlayerController(audio: audio, files: files, defaults: defaults)
        generation = GenerationController(
            library: library, audio: audio, files: files, settings: settings, renderer: renderer,
            defaults: defaults)
        voiceTest = VoiceTest(directory: files.base.appendingPathComponent("voicetest"), renderer: renderer)
        generation.onChange = { [weak self] in
            self?.dataDidChange()
            Task { await self?.player.refreshTracks() }
        }
    }

    static func live() throws -> AppEnvironment {
        #if DEBUG
            if DebugLaunch.importPath != nil { return try DebugLaunch.environment() }
        #endif
        // Before anything loads a voice.
        if let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first,
            let bundleId = Bundle.main.bundleIdentifier
        {
            ModelCache.removeStale(
                in: caches.appendingPathComponent(bundleId), appPath: Bundle.main.bundlePath, defaults: .standard)
        }
        AppFiles.removeExports()
        let base = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        ).appendingPathComponent("reader.pink", isDirectory: true)
        return AppEnvironment(
            database: try AppDatabase.open(at: base.appendingPathComponent("store.sqlite")),
            files: AppFiles(base: base), settings: ReaderSettings(), renderer: AppVoices.renderer)
    }

    func dataDidChange() { revision += 1 }

    // MARK: Import

    /// Imports any mix of EPUBs, audio files, and folders. Audio selected together becomes one audiobook.
    func importFiles(_ urls: [URL]) async {
        isImporting = true
        defer { isImporting = false; dataDidChange() }
        let scoped = urls.filter { $0.startAccessingSecurityScopedResource() }
        defer { scoped.forEach { $0.stopAccessingSecurityScopedResource() } }

        var failures: [String] = []
        var audioFiles: [URL] = []
        for url in urls {
            if AppFiles.isEPUB(url) {
                do { try await importEPUB(url) } catch { failures.append(describe(error, url)) }
            } else if AppFiles.isDirectory(url) {
                let content = AppFiles.contents(of: url)
                for epub in content.epubs {
                    do { try await importEPUB(epub) } catch { failures.append(describe(error, epub)) }
                }
                if !content.audio.isEmpty {
                    do { try await importAudio(content.audio) } catch { failures.append(describe(error, url)) }
                } else if content.epubs.isEmpty {
                    failures.append(describe(AudiobookImportError.empty, url))
                }
            } else {
                audioFiles.append(url)
            }
        }
        if !audioFiles.isEmpty {
            do { try await importAudio(audioFiles) } catch { failures.append(describe(error, audioFiles[0])) }
        }
        if !failures.isEmpty {
            alert = AppAlert(title: localized("import.failed"), message: failures.joined(separator: "\n\n"))
        }
    }

    private func importEPUB(_ url: URL) async throws {
        let importer = EPUBImporter(booksDirectory: files.books)
        let book = try await Task.detached(priority: .userInitiated) { try importer.importBook(from: url) }.value
        do { try await library.add(book) } catch {
            files.removeBook(book.id)
            throw error
        }
    }

    private func importAudio(_ urls: [URL]) async throws {
        let id = ULID.generate()
        let directory = files.audioDirectory(id)
        do {
            let source = try await AudiobookReader.read(urls: urls)
            var names: [URL: String] = [:]
            for track in source.tracks where names[track.fileURL] == nil {
                names[track.fileURL] = "\(names.count).\(track.fileURL.pathExtension.lowercased())"
            }
            let copies = names
            try await Task.detached(priority: .userInitiated) {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                for (url, name) in copies {
                    try FileManager.default.copyItem(at: url, to: directory.appendingPathComponent(name))
                }
                if let cover = source.cover { try cover.write(to: directory.appendingPathComponent("cover")) }
            }.value
            let books = try await library.books()
            let match = books.first { $0.title.localizedCaseInsensitiveCompare(source.title) == .orderedSame }
            try await audio.add(
                Audiobook(
                    id: id, bookId: match?.id, kind: .imported, title: source.title, author: source.author,
                    coverFile: source.cover == nil ? nil : "cover"),
                tracks: source.tracks.enumerated().map { index, track in
                    AudioTrack(
                        audiobookId: id, index: index, title: track.title, fileName: names[track.fileURL],
                        start: track.start, duration: track.duration, isReady: true)
                })
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    private func describe(_ error: any Error, _ url: URL) -> String {
        let key =
            switch error {
            case EPUBError.drmProtected, AudiobookImportError.protectedContent: "import.error.drm"
            case EPUBError.notAnEPUB, AudiobookImportError.unsupported: "import.error.unsupported"
            case EPUBError.damaged, EPUBError.noReadableContent: "import.error.damaged"
            case EPUBError.tooLarge: "import.error.tooLarge"
            case AudiobookImportError.empty: "import.error.empty"
            default: ""
            }
        return "\(url.lastPathComponent): \(key.isEmpty ? error.localizedDescription : localized(key))"
    }

    // MARK: Delete

    func delete(_ book: Book) async {
        await perform {
            // Generated audio cannot be regenerated or finished without its book, but finished chapters stay playable.
            for item in try await self.audio.audiobooks(bookId: book.id) where item.kind == .generated {
                self.generation.pause(item.id)
            }
            try await self.library.deleteBook(id: book.id)
            self.files.removeBook(book.id)
        }
    }

    func delete(_ audiobook: Audiobook) async {
        await perform {
            self.generation.pause(audiobook.id)
            if self.player.audiobook?.id == audiobook.id { self.player.close() }
            try await self.audio.delete(id: audiobook.id)
            self.files.removeAudio(audiobook.id)
        }
    }

    /// Runs a store operation, shows any error, and refreshes lists.
    func perform(_ work: @MainActor () async throws -> Void) async {
        do { try await work() } catch {
            alert = AppAlert(title: localized("error.title"), message: error.localizedDescription)
        }
        dataDidChange()
    }

    func openBook(_ book: Book) throws -> EPUBBook {
        try EPUBBook(directory: files.bookDirectory(book.id), language: book.effectiveLanguage)
    }
}

struct AppAlert: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

/// Where books and audio live on disk.
struct AppFiles: Sendable {
    let base: URL
    var books: URL { base.appendingPathComponent("books", isDirectory: true) }
    var audio: URL { base.appendingPathComponent("audio", isDirectory: true) }

    var generationLog: URL { base.appendingPathComponent("generation.log") }

    func bookDirectory(_ id: EntityID) -> URL { books.appendingPathComponent(id, isDirectory: true) }
    func audioDirectory(_ id: EntityID) -> URL { audio.appendingPathComponent(id, isDirectory: true) }
    func cover(_ book: Book) -> URL? { book.coverFile.map { bookDirectory(book.id).appendingPathComponent($0) } }
    func cover(_ audiobook: Audiobook) -> URL? {
        audiobook.coverFile.map { audioDirectory(audiobook.id).appendingPathComponent($0) }
    }
    func removeBook(_ id: EntityID) { try? FileManager.default.removeItem(at: bookDirectory(id)) }
    func removeAudio(_ id: EntityID) { try? FileManager.default.removeItem(at: audioDirectory(id)) }

    /// Bytes on disk, including the cover.
    func audioSize(_ id: EntityID) -> Int {
        let content = try? FileManager.default.contentsOfDirectory(
            at: audioDirectory(id), includingPropertiesForKeys: [.fileSizeKey])
        return (content ?? []).reduce(0) {
            $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }

    /// Copies for the share sheet. They are as large as the audiobook, so they go as soon as it closes.
    static var exports: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("export", isDirectory: true)
    }
    static func removeExports() { try? FileManager.default.removeItem(at: exports) }

    static func isEPUB(_ url: URL) -> Bool { url.pathExtension.lowercased() == "epub" }
    static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }
    static func contents(of folder: URL) -> (epubs: [URL], audio: [URL]) {
        var epubs: [URL] = [], audio: [URL] = []
        let walker = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        while let url = walker?.nextObject() as? URL {
            if isEPUB(url) {
                epubs.append(url)
                walker?.skipDescendants()
            } else if AudiobookReader.supportedExtensions.contains(url.pathExtension.lowercased()) {
                audio.append(url)
            }
        }
        return (epubs, audio)
    }
}
