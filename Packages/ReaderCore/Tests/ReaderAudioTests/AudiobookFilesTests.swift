import AVFoundation
import Foundation
import Testing

@testable import ReaderAudio

private let fixtures = URL(filePath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")

@Suite struct AudiobookReaderTests {
    @Test func readsChaptersOfAnM4B() async throws {
        let url = fixtures.appendingPathComponent("kapitel.m4b")
        let book = try await AudiobookReader.read(urls: [url])
        #expect(book.title == "Die Verwandlung")
        #expect(book.author == "Franz Kafka")
        #expect(book.cover?.starts(with: [0x89, 0x50, 0x4E, 0x47]) == true)
        #expect(book.tracks.map(\.title) == ["Kapitel 1: Früh übt sich", "Kapitel 2: Große Äpfel", "Schluß – „Ende“"])
        #expect(book.tracks.allSatisfy { $0.fileURL == url })
        for (track, expected) in zip(book.tracks, [(0, 2), (2, 1.5), (3.5, 2.5)]) {
            #expect(abs(track.start - expected.0) < 0.05)
            #expect(abs(track.duration - expected.1) < 0.15)
        }
    }

    @Test func readsAFolderOfMP3sInTrackOrder() async throws {
        // The files are named 3, 2, 1 for tracks 1, 2, 3.
        let urls = ["1", "2", "3"].map { fixtures.appendingPathComponent("mp3/\($0).mp3") }
        let book = try await AudiobookReader.read(urls: urls)
        #expect(book.title == "Märchen")
        #expect(book.author == "Gebrüder Grimm")
        #expect(book.cover != nil)
        #expect(book.tracks.map(\.title) == ["Zoë kommt", "Übermut", "Am Ende"])
        #expect(book.tracks.map(\.fileURL.lastPathComponent) == ["3.mp3", "2.mp3", "1.mp3"])
        #expect(book.tracks.allSatisfy { $0.start == 0 && abs($0.duration - 1) < 0.15 })
    }

    @Test func expandsChaptersAmongSeveralFiles() async throws {
        let urls = ["mp3/3.mp3", "kapitel.m4b"].map { fixtures.appendingPathComponent($0) }
        let book = try await AudiobookReader.read(urls: urls)
        // Only one has a track number, so names decide.
        #expect(book.tracks.map(\.title).first == "Zoë kommt")
        #expect(book.tracks.count == 4)
    }

    @Test func fallsBackToNames() async throws {
        let directory = try TemporaryDirectory()
        let folder = directory.file("Mein Hörbuch")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let urls = ["Teil 10", "Teil 2", "Teil 1"].map { folder.appendingPathComponent("\($0).wav") }
        for url in urls { try writeTone(to: url) }
        let book = try await AudiobookReader.read(urls: urls)
        #expect(book.title == "Mein Hörbuch")
        #expect(book.author == "")
        #expect(book.cover == nil)
        #expect(book.tracks.map(\.title) == ["Teil 1", "Teil 2", "Teil 10"])
        #expect(try await AudiobookReader.read(urls: [urls[0]]).title == "Teil 10")
    }

    @Test(arguments: ["garbage.mp3", "garbage.m4b", "garbage.wav", "garbage.flac", "empty.m4a", "text.txt"])
    func rejectsGarbage(name: String) async throws {
        let directory = try TemporaryDirectory()
        let data = name.hasPrefix("empty") ? Data() : Data((0..<5000).map { UInt8(truncatingIfNeeded: $0 * 31 % 97) })
        try data.write(to: directory.file(name))
        let error = await #expect(throws: AudiobookImportError.self) {
            try await AudiobookReader.read(urls: [directory.file(name)])
        }
        if case .unsupported(name)? = error {} else { Issue.record("\(error as Any)") }
    }

    @Test func rejectsProtectedAndMissing() async throws {
        let audible = await #expect(throws: AudiobookImportError.self) {
            try await AudiobookReader.read(urls: [URL(filePath: "/tmp/book.AAX")])
        }
        if case .protectedContent? = audible {} else { Issue.record("\(audible as Any)") }
        let empty = await #expect(throws: AudiobookImportError.self) { try await AudiobookReader.read(urls: []) }
        if case .empty? = empty {} else { Issue.record("\(empty as Any)") }
    }

    @Test func ordersFiles() {
        func file(_ name: String, _ disc: Int?, _ track: Int?) -> SourceFile {
            SourceFile(url: URL(filePath: "/\(name)"), duration: 1, disc: disc, track: track)
        }
        func names(_ files: [SourceFile]) -> [String] { AudiobookReader.order(files).map(\.url.lastPathComponent) }
        #expect(names([file("a", 2, 1), file("b", 1, 2), file("c", 1, 1)]) == ["c", "b", "a"])
        #expect(names([file("c", nil, 1), file("b", nil, 1), file("a", nil, 2)]) == ["a", "b", "c"], "duplicates")
        #expect(names([file("b", nil, 1), file("a", nil, nil)]) == ["a", "b"], "incomplete")
        #expect(names([file("b", 1, 1), file("a", nil, 2)]) == ["a", "b"], "disc on one file only")
    }

    @Test func normalizesChapters() {
        let chapters = [(5.0, "b"), (0.4, "a"), (5.01, "c"), (12, "outside")]
            .map { SourceFile.Chapter(title: $0.1, start: $0.0) }
        let result = AudiobookReader.normalized(chapters, duration: 10)
        #expect(result.map(\.title) == ["a", "c"])
        #expect(result.map(\.start) == [0, 5.01])
    }

    @Test func parsesTrackNumbers() {
        #expect(SourceFile.parseNumber(string: "3/12", data: nil) == 3)
        #expect(SourceFile.parseNumber(string: nil, data: Data([0, 0, 1, 2, 0, 9, 0, 0])) == 258)
        #expect(SourceFile.parseNumber(string: "x", data: nil) == nil)
    }
}

@Suite struct AudioComposerTests {
    @Test func joinsWithoutGaps() async throws {
        let directory = try TemporaryDirectory()
        let parts = (0..<3).map { directory.file("\($0).m4a") }
        for url in parts { try writeTone(to: url) }
        let joined = try await AudioComposer.asset(parts: parts)
        #expect(abs(joined.duration.seconds - 3) < 0.01)

        let url = directory.file("export.m4a")
        try await AudioComposer.export(
            parts: parts, title: "Früh", album: "Hörbuch", author: "Käthe", trackNumber: 2, trackCount: 300, to: url
        )
        #expect(try directory.contents() == ["0.m4a", "1.m4a", "2.m4a", "export.m4a"])
        let file = try await SourceFile.read(url)
        #expect(file.title == "Früh")
        #expect(file.album == "Hörbuch")
        #expect(file.author == "Käthe")
        #expect(file.track == 2)
        #expect(abs(file.duration - 3) < 0.05)

        // The tone goes on across the joints.
        let audio = try TestAudio(url)
        #expect(abs(audio.duration - 3) < 0.1)
        let levels = stride(from: 0.05, to: 2.9, by: 0.01).map { audio.level(from: $0, to: $0 + 0.01) }
        #expect((levels.min() ?? 0) > 0.1, "min \(levels.min() ?? 0)")
    }

    /// The voices speak at 22.05, 24, and 44.1 kHz.
    @Test(arguments: [22_050.0, 24_000, 44_100]) func exportKeepsTheQuality(sampleRate: Double) async throws {
        let directory = try TemporaryDirectory()
        let parts = (0..<4).map { directory.file("\($0).m4a") }
        var random = GaussianNoise(seed: 1)
        for url in parts {
            _ = try await PartWriter.write(to: url, sampleRate: sampleRate) {
                try $0.append((0..<Int(5 * sampleRate)).map { _ in random.next() * 0.1 }, sampleRate: sampleRate)
                return []
            }
        }
        let url = directory.file("export.m4a")
        try await AudioComposer.export(
            parts: parts, title: "", album: "", author: "", trackNumber: 1, trackCount: 1, to: url
        )
        let audio = try TestAudio(url)
        #expect(audio.sampleRate == sampleRate && audio.channels == 1 && abs(audio.duration - 20) < 0.01)
        func rate(_ url: URL) async throws -> Float {
            try await AVURLAsset(url: url).loadTracks(withMediaType: .audio)[0].load(.estimatedDataRate)
        }
        let (before, after) = (try await rate(parts[0]), try await rate(url))
        #expect((55_000...75_000).contains(before) && abs(after / before - 1) < 0.1, "\(before) → \(after) bit/s")
    }

    @Test func joinsDifferentFormats() async throws {
        let directory = try TemporaryDirectory()
        let parts = [directory.file("a.m4a"), directory.file("b.m4a")]
        try writeTone(to: parts[0], sampleRate: 22_050)
        try writeTone(to: parts[1], sampleRate: 16_000)
        let url = directory.file("export.m4a")
        try await AudioComposer.export(
            parts: parts, title: "", album: "", author: "", trackNumber: 1, trackCount: 1, to: url
        )
        let audio = try TestAudio(url)
        #expect(abs(audio.duration - 2) < 0.1)
        #expect(audio.level(from: 1.2, to: 1.8) > 0.1)
    }

    @Test func rejectsMissingParts() async throws {
        let directory = try TemporaryDirectory()
        await #expect(throws: (any Error).self) { _ = try await AudioComposer.asset(parts: []) }
        await #expect(throws: (any Error).self) {
            try await AudioComposer.export(
                parts: [directory.file("missing.m4a")], title: "", album: "", author: "", trackNumber: 1,
                trackCount: 1, to: directory.file("x.m4a")
            )
        }
        #expect(try directory.contents().isEmpty)
    }
}

/// One second of a 441 Hz tone.
private func writeTone(to url: URL, sampleRate: Double = 22_050) throws {
    let isAAC = url.pathExtension == "m4a"
    let settings: [String: Any] = [
        AVFormatIDKey: isAAC ? kAudioFormatMPEG4AAC : kAudioFormatLinearPCM,
        AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1,
    ]
    let file = try AVAudioFile(forWriting: url, settings: settings)
    let count = AVAudioFrameCount(sampleRate)
    guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: count),
        let data = buffer.floatChannelData
    else { throw CocoaError(.fileWriteUnknown) }
    buffer.frameLength = count
    for index in 0..<Int(count) { data[0][index] = 0.5 * sin(Float(index) * 2 * .pi * 441 / Float(sampleRate)) }
    try file.write(from: buffer)
    file.close()
}
