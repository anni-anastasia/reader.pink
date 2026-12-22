import AVFoundation
import Foundation

public struct ImportedTrack: Hashable, Sendable {
    public var title: String
    public var fileURL: URL
    /// Seconds into the file.
    public var start: Double
    public var duration: Double
    public init(title: String, fileURL: URL, start: Double, duration: Double) {
        self.title = title
        self.fileURL = fileURL
        self.start = start
        self.duration = duration
    }
}

public struct ImportedAudiobook: Sendable {
    public var title: String
    /// Empty if unknown.
    public var author: String
    /// Encoded image data as found in the file.
    public var cover: Data?
    public var tracks: [ImportedTrack]
    public init(title: String, author: String, cover: Data?, tracks: [ImportedTrack]) {
        self.title = title
        self.author = author
        self.cover = cover
        self.tracks = tracks
    }
}

public enum AudiobookImportError: Error {
    /// DRM, such as Audible files.
    case protectedContent
    /// File name of a file that isn't playable audio.
    case unsupported(String)
    case empty
}

public enum AudiobookReader {
    public static let supportedExtensions: Set<String> = ["m4b", "m4a", "mp3", "aac", "wav", "flac", "caf"]
    private static let protectedExtensions: Set<String> = ["aax", "aaxc", "aa", "m4p"]

    /// Reads titles, chapters, and cover. One bad file fails the import, so that no chapter goes missing unnoticed.
    /// Security-scoped access to `urls` is the caller's job.
    public static func read(urls: [URL]) async throws -> ImportedAudiobook {
        guard !urls.isEmpty else { throw AudiobookImportError.empty }
        var files: [SourceFile] = []
        for url in urls {
            try Task.checkCancellation()
            files.append(try await SourceFile.read(url))
        }
        let ordered = order(files)
        guard let first = ordered.first else { throw AudiobookImportError.empty }
        func firstValue<T>(_ value: (SourceFile) -> T?) -> T? { ordered.lazy.compactMap(value).first }

        let title: String
        if ordered.count == 1 {
            title = first.title ?? first.album ?? first.baseName
        } else {
            let folder = first.url.deletingLastPathComponent().lastPathComponent
            title = firstValue(\.album) ?? (folder.isEmpty || folder == "/" ? first.baseName : folder)
        }
        return ImportedAudiobook(
            title: title, author: firstValue(\.author) ?? "", cover: firstValue(\.cover), tracks: tracks(of: ordered)
        )
    }

    // MARK: - Pure logic

    /// By disc and track number if every file has a distinct one, otherwise by name the way Finder sorts.
    static func order(_ files: [SourceFile]) -> [SourceFile] {
        let numbers = files.compactMap { file in file.track.map { [file.disc ?? 1, $0] } }
        let discs = files.compactMap(\.disc).count
        let isConsistent = Set(numbers).count == files.count && (discs == 0 || discs == files.count)
        return files.sorted { a, b in
            if isConsistent { return (a.disc ?? 1, a.track ?? 0) < (b.disc ?? 1, b.track ?? 0) }
            return a.url.lastPathComponent.localizedStandardCompare(b.url.lastPathComponent) == .orderedAscending
        }
    }

    private static func tracks(of files: [SourceFile]) -> [ImportedTrack] {
        // Some rippers put the book title into every file. File names tell such files apart.
        let titles = files.compactMap(\.title)
        let titlesAreDistinct = files.count == 1 || Set(titles).count == titles.count
        return files.flatMap { file -> [ImportedTrack] in
            guard file.chapters.count > 1 || (files.count == 1 && !file.chapters.isEmpty) else {
                let title = (titlesAreDistinct ? file.title : nil) ?? file.baseName
                return [ImportedTrack(title: title, fileURL: file.url, start: 0, duration: file.duration)]
            }
            return file.chapters.enumerated().map { index, chapter in
                let next = index + 1 < file.chapters.count ? file.chapters[index + 1].start : file.duration
                return ImportedTrack(
                    title: chapter.title ?? "\(index + 1)", fileURL: file.url, start: chapter.start,
                    duration: next - chapter.start
                )
            }
        }
    }

    /// Sorts chapters and drops empty ones. The first is moved to 0, so tracks cover the file without gaps.
    static func normalized(_ chapters: [SourceFile.Chapter], duration: Double) -> [SourceFile.Chapter] {
        var result: [SourceFile.Chapter] = []
        for chapter in chapters.sorted(by: { $0.start < $1.start })
        where chapter.start.isFinite && chapter.start < duration - 0.05 {
            // Of two chapters at the same place, the later one has the audio.
            if let last = result.last, chapter.start - last.start < 0.05 { result.removeLast() }
            result.append(chapter)
        }
        if !result.isEmpty { result[0].start = 0 }
        return result
    }

    static func isProtected(_ url: URL) -> Bool { protectedExtensions.contains(url.pathExtension.lowercased()) }
}

/// What one audio file says about itself.
struct SourceFile: Sendable {
    struct Chapter: Sendable, Equatable {
        var title: String?
        var start: Double
    }

    var url: URL
    var duration: Double
    var title: String?
    var album: String?
    var author: String?
    var cover: Data?
    var disc: Int?
    var track: Int?
    var chapters: [Chapter] = []

    var baseName: String { url.deletingPathExtension().lastPathComponent }

    static func read(_ url: URL) async throws -> SourceFile {
        let name = url.lastPathComponent
        if AudiobookReader.isProtected(url) { throw AudiobookImportError.protectedContent }
        guard AudiobookReader.supportedExtensions.contains(url.pathExtension.lowercased()) else {
            throw AudiobookImportError.unsupported(name)
        }
        // Without precise timing, MP3 durations and seek positions are estimates.
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        do {
            if try await asset.load(.hasProtectedContent) { throw AudiobookImportError.protectedContent }
            let audio = try await asset.loadTracks(withMediaType: .audio)
            let duration = try await asset.load(.duration).seconds
            guard !audio.isEmpty, duration.isFinite, duration > 0 else {
                throw AudiobookImportError.unsupported(name)
            }
            return try await describe(asset, url: url, duration: duration)
        } catch let error as AudiobookImportError {
            throw error
        } catch {
            try Task.checkCancellation()
            throw AudiobookImportError.unsupported(name)
        }
    }

    private static func describe(_ asset: AVURLAsset, url: URL, duration: Double) async throws -> SourceFile {
        let common = try await asset.load(.commonMetadata)
        let all = try await asset.load(.metadata)
        var file = SourceFile(url: url, duration: duration)
        file.title = await text(in: common, [.commonIdentifierTitle])
        file.album = await text(in: common, [.commonIdentifierAlbumName])
        // The album artist is the author where the artist is the narrator.
        file.author = await text(in: all, [.iTunesMetadataAlbumArtist, .id3MetadataBand])
        if file.author == nil {
            file.author = await text(
                in: common,
                [
                    .commonIdentifierArtist, .commonIdentifierAuthor, .commonIdentifierCreator,
                ])
        }
        for item in AVMetadataItem.metadataItems(from: common, filteredByIdentifier: .commonIdentifierArtwork) {
            if let data = try? await item.load(.dataValue), !data.isEmpty {
                file.cover = data
                break
            }
        }
        file.track = await number(in: all, [.iTunesMetadataTrackNumber, .id3MetadataTrackNumber])
        file.disc = await number(in: all, [.iTunesMetadataDiscNumber, .id3MetadataPartOfASet])
        file.chapters = AudiobookReader.normalized(await chapters(of: asset), duration: duration)
        return file
    }

    /// Broken chapter data is not worth failing for, the file then is one track.
    private static func chapters(of asset: AVURLAsset) async -> [Chapter] {
        let languages = Locale.preferredLanguages + ["de", "en"]
        var groups = (try? await asset.loadChapterMetadataGroups(bestMatchingPreferredLanguages: languages)) ?? []
        if groups.isEmpty {
            for locale in (try? await asset.load(.availableChapterLocales)) ?? [] where groups.isEmpty {
                groups =
                    (try? await asset.loadChapterMetadataGroups(
                        withTitleLocale: locale, containingItemsWithCommonKeys: []
                    )) ?? []
            }
        }
        var chapters: [Chapter] = []
        for group in groups {
            let title = await text(in: group.items, [.commonIdentifierTitle])
            chapters.append(Chapter(title: title, start: max(0, group.timeRange.start.seconds)))
        }
        return chapters
    }

    private static func text(in items: [AVMetadataItem], _ identifiers: [AVMetadataIdentifier]) async -> String? {
        for identifier in identifiers {
            for item in AVMetadataItem.metadataItems(from: items, filteredByIdentifier: identifier) {
                let value = (try? await item.load(.stringValue))?.trimmingCharacters(in: .whitespacesAndNewlines)
                if let value, !value.isEmpty { return value }
            }
        }
        return nil
    }

    private static func number(in items: [AVMetadataItem], _ identifiers: [AVMetadataIdentifier]) async -> Int? {
        for identifier in identifiers {
            for item in AVMetadataItem.metadataItems(from: items, filteredByIdentifier: identifier) {
                let string = try? await item.load(.stringValue)
                let data = try? await item.load(.dataValue)
                let number = try? await item.load(.numberValue)
                if let value = parseNumber(string: string, data: data) ?? number?.intValue, value > 0 { return value }
            }
        }
        return nil
    }

    /// ID3 has "3" or "3/12". iTunes has big-endian 16-bit words: 0, number, count.
    static func parseNumber(string: String?, data: Data?) -> Int? {
        if let string, let first = string.split(separator: "/").first,
            let value = Int(first.trimmingCharacters(in: .whitespaces))
        {
            return value
        }
        guard let data, data.count >= 4 else { return nil }
        let bytes = [UInt8](data)
        return Int(bytes[2]) << 8 | Int(bytes[3])
    }
}
