import AVFAudio
import Foundation
import ReaderModels
import Testing

@testable import ReaderAudio

/// Synthesises with the voices of this Mac, straight into files. Nothing is played.
@Suite(.serialized) struct SpeechRendererTests {
    private let renderer = SystemSpeechRenderer()

    private func part(_ blocks: [TextBlock], language: String, rules: [PronunciationRule] = []) throws -> SpeechPart {
        let chapter = ChapterText(spineIndex: 0, blocks: blocks)
        return try #require(SpeechPlanner(bookLanguage: language, rules: rules).parts(for: chapter).first)
    }

    private func check(_ rendered: RenderedPart, _ part: SpeechPart, _ url: URL) throws -> TestAudio {
        let audio = try TestAudio(url)
        #expect(abs(audio.duration - rendered.duration) < 0.1)
        #expect(audio.channels == 1)
        #expect(audio.level(from: 0, to: audio.duration) > 0.01)
        #expect(zip(rendered.marks, rendered.marks.dropFirst()).allSatisfy { $0.time <= $1.time })
        #expect(rendered.marks.allSatisfy { $0.time >= 0 && $0.time < rendered.duration })
        for segment in part.segments {
            #expect(
                rendered.marks.contains {
                    $0.blockIndex == segment.blockIndex && $0.range.start >= segment.range.start
                        && $0.range.end <= segment.range.end
                })
        }
        return audio
    }

    @Test func rendersGermanWithWordMarks() async throws {
        let directory = try TemporaryDirectory()
        let url = directory.file("part.m4a")
        let text = "Der Müller sagte: „Guten Morgen“, und ging. Dann läuteten die Glocken."
        let part = try part(
            [TextBlock(index: 0, text: "Kapitel Eins", kind: .heading), TextBlock(index: 1, text: text)], language: "de"
        )
        let rendered = try await renderer.render(part, voiceId: anna, rate: 1, to: url)
        let audio = try check(rendered, part, url)
        #expect(audio.sampleRate == 22_050)
        #expect(try directory.contents() == ["part.m4a"])

        let words = rendered.marks.filter { $0.blockIndex == 1 }.map { substring(text, $0.range) }
        #expect(
            words == [
                "Der", "Müller", "sagte", "Guten", "Morgen", "und", "ging", "Dann", "läuteten", "die", "Glocken",
            ])
        // The pause after the heading is silent, and the text starts right after it.
        let start = try #require(rendered.marks.first { $0.blockIndex == 1 }).time
        #expect(audio.level(from: start - 0.7, to: start - 0.1) < 0.002)
        #expect(audio.level(from: start, to: start + 0.3) > 0.01)
        // "und" follows a comma: its mark is within 60 ms of where the pause ends.
        let und = try #require(rendered.marks.first { substring(text, $0.range) == "und" && $0.blockIndex == 1 }).time
        let before = audio.level(from: und - 0.16, to: und - 0.06), after = audio.level(from: und, to: und + 0.12)
        #expect(after > before * 4, "\(before) before, \(after) after")
    }

    @Test func mapsMarksThroughPronunciationRules() async throws {
        let directory = try TemporaryDirectory()
        let text = "Yesterday Siobhan met the old captain."
        let rule = PronunciationRule(bookId: "b", word: "Siobhan", replacement: "Shi vawn")
        let part = try part([TextBlock(index: 7, text: text)], language: "en", rules: [rule])
        let url = directory.file("en.m4a")
        let rendered = try await renderer.render(part, voiceId: samantha, rate: 1, to: url)
        _ = try check(rendered, part, url)
        let marked = rendered.marks.map { substring(text, $0.range) }.joined(separator: " ")
        #expect(marked == "Yesterday Siobhan met the old captain")
    }

    @Test func switchesVoicesWithinAPart() async throws {
        let directory = try TemporaryDirectory()
        let text = "Er sagte: „Good morning, my dear friend“, und ging nach Hause."
        let run = LanguageRun(range: span(of: "Good morning, my dear friend", in: text), language: "en-US")
        let part = try part([TextBlock(index: 0, text: text, languageRuns: [run])], language: "de")
        // Eddy synthesises at 16 kHz, Samantha at 22.05 kHz: this also covers conversion.
        for voice in [anna, "com.apple.eloquence.de-DE.Eddy"] {
            let url = directory.file("mixed.m4a")
            let rendered = try await renderer.render(part, voiceId: voice, rate: 1, to: url)
            _ = try check(rendered, part, url)
            let words = rendered.marks.map { substring(text, $0.range) }
            #expect(words.contains("dear"))
            #expect(words.contains("Hause"))
        }
        #expect(try directory.contents() == ["mixed.m4a"])
    }

    @Test func rateIsASpeedFactor() async throws {
        let directory = try TemporaryDirectory()
        let part = try part(
            [
                TextBlock(
                    index: 0,
                    text: "Als der alte Mann am frühen Morgen über die Brücke ging, "
                        + "läuteten die Glocken der Kirche.")
            ], language: "de")
        let normal = try await renderer.render(part, voiceId: anna, rate: 1, to: directory.file("1.m4a"))
        let fast = try await renderer.render(part, voiceId: anna, rate: 1.5, to: directory.file("2.m4a"))
        let factor = (normal.duration - 0.5) / (fast.duration - 0.5)
        #expect(abs(factor - 1.5) < 0.15)
        #expect(SpeechRate.utteranceRate(speed: 1) == AVSpeechUtteranceDefaultSpeechRate)
        #expect(SpeechRate.utteranceRate(speed: 99) == 1)
        #expect(abs(SpeechRate.utteranceRate(speed: 0.01) - 0.1) < 0.001)
    }

    @Test func measuresSpeed() async throws {
        let directory = try TemporaryDirectory()
        let sentence = "Als der alte Mann am frühen Morgen über die Brücke ging, läuteten die Glocken."
        let text = Array(repeating: sentence, count: 25).joined(separator: " ")
        let part = try part([TextBlock(index: 0, text: text)], language: "de")
        let start = ContinuousClock.now
        let rendered = try await renderer.render(part, voiceId: anna, rate: 1, to: directory.file("long.m4a"))
        let elapsed = (ContinuousClock.now - start) / .seconds(1)
        let bytes = try Data(contentsOf: directory.file("long.m4a")).count
        print(
            "SPEED \(rendered.duration) s audio in \(elapsed) s = \(rendered.duration / elapsed)x, \(bytes) bytes, "
                + "\(rendered.marks.count) marks, \(part.segments.count) segments")
        _ = try check(rendered, part, directory.file("long.m4a"))
        #expect(rendered.duration > 60)
    }

    @Test func cancellationStopsAndCleansUp() async throws {
        let directory = try TemporaryDirectory()
        let old = Data("old".utf8)
        try old.write(to: directory.file("part.m4a"))
        let text = Array(repeating: "Das ist ein ziemlich langer Satz ohne Ende.", count: 200).joined(separator: " ")
        let part = SpeechPart(
            index: 0,
            segments: [
                SpeechSegment(
                    blockIndex: 0, range: TextSpan(start: 0, end: text.utf16.count), text: text, language: "de"
                )
            ])
        let task = Task { [renderer] in
            try await renderer.render(part, voiceId: anna, rate: 1, to: directory.file("part.m4a"))
        }
        while try directory.contents().count < 2 { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(200))
        let start = ContinuousClock.now
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(ContinuousClock.now - start < .seconds(1))
        #expect(try directory.contents() == ["part.m4a"])
        #expect(try Data(contentsOf: directory.file("part.m4a")) == old, "the existing file is untouched")
    }

    @Test func reportsMissingVoices() async throws {
        let directory = try TemporaryDirectory()
        let segment = SpeechSegment(blockIndex: 0, range: TextSpan(start: 0, end: 3), text: "abc", language: "tlh")
        let part = SpeechPart(index: 0, segments: [segment])
        let error = await #expect(throws: SpeechError.self) {
            try await renderer.render(part, voiceId: nil, rate: 1, to: directory.file("x.m4a"))
        }
        if case .noVoice(let language)? = error { #expect(language == "tlh") } else { Issue.record("\(error as Any)") }
        // An explicitly chosen voice reads it anyway.
        let voices = try SystemSpeechRenderer.voices(for: part, preferred: anna, installed: VoiceCatalog.all())
        #expect(voices.voice(for: "tlh").id == anna)
    }

    @Test func reportsWriteErrors() async throws {
        let part = try part([TextBlock(index: 0, text: "Hallo.")], language: "de")
        let error = await #expect(throws: SpeechError.self) {
            try await renderer.render(part, voiceId: anna, rate: 1, to: URL(filePath: "/nonexistent/x.m4a"))
        }
        if case .writeFailed? = error {} else { Issue.record("\(error as Any)") }
    }

    @Test(arguments: [AVAudioCommonFormat.pcmFormatInt16, .pcmFormatFloat32, .pcmFormatInt32])
    func readsAllSampleFormats(format: AVAudioCommonFormat) async throws {
        let directory = try TemporaryDirectory()
        let part = try part([TextBlock(index: 0, text: "Hallo Welt.")], language: "de")
        let renderer = SystemSpeechRenderer(idleTimeout: 2) { FakeDriver(format: format) }
        let url = directory.file("x.m4a")
        let rendered = try await renderer.render(part, voiceId: anna, rate: 1, to: url)
        let audio = try TestAudio(url)
        #expect(abs(rendered.duration - 1.5) < 0.001, "1 s of audio and the paragraph pause")
        #expect(abs(audio.level(from: 0.2, to: 0.8) - 0.5) < 0.05)
        #expect(rendered.marks == [SpokenMark(time: 0, blockIndex: 0, range: TextSpan(start: 0, end: 11))])
    }

    @Test func timesOutIfNothingComes() async throws {
        let directory = try TemporaryDirectory()
        let part = try part([TextBlock(index: 0, text: "Hallo Welt.")], language: "de")
        let renderer = SystemSpeechRenderer(idleTimeout: 0.3) { FakeDriver(format: nil) }
        let error = await #expect(throws: SpeechError.self) {
            try await renderer.render(part, voiceId: anna, rate: 1, to: directory.file("x.m4a"))
        }
        if case .timedOut? = error {} else { Issue.record("\(error as Any)") }
        #expect(try directory.contents().isEmpty)
    }
}

/// Sends one second of a constant 0.5 and ends twice, or never calls back.
@MainActor
private final class FakeDriver: SpeechDriver {
    let format: AVAudioCommonFormat?
    init(format: AVAudioCommonFormat?) { self.format = format }

    func start(_ text: String, voiceId: String, rate: Float, run: UtteranceRun) {
        guard let format,
            let audioFormat = AVAudioFormat(commonFormat: format, sampleRate: 22_050, channels: 1, interleaved: true),
            let buffer = AVAudioPCMBuffer(pcmFormat: audioFormat, frameCapacity: 22_050),
            let empty = AVAudioPCMBuffer(pcmFormat: audioFormat, frameCapacity: 1)
        else { return }
        buffer.frameLength = 22_050
        for index in 0..<22_050 {
            buffer.floatChannelData?[0][index] = 0.5
            buffer.int16ChannelData?[0][index] = 16_384
            buffer.int32ChannelData?[0][index] = 1_073_741_824
        }
        run.receive(buffer)
        run.receive(empty)
        run.complete()
        run.complete()
        run.receive(buffer)
        run.finish(.failure(SpeechError.timedOut))
    }

    func stop() {}
}

@Suite struct WordTimingTests {
    private let text = "eins zwei drei"
    private let ranges = [TextSpan(start: 0, end: 4), TextSpan(start: 5, end: 9), TextSpan(start: 10, end: 14)]

    private func frames(_ markers: [(arrival: Int, offset: Int)]) -> [Int] {
        var audio = SpokenAudio(samples: [Float](repeating: 0, count: 30_000), sampleRate: 10_000)
        audio.markers = zip(ranges, markers).map { .init(range: $0, arrival: $1.arrival, offset: $1.offset) }
        return WordTiming.words(from: audio, text: text).map(\.frame)
    }

    @Test func prefersExactOffsetsNearTheArrival() {
        #expect(frames([(100, 0), (9_900, 10_000), (19_900, 20_000)]) == [0, 10_000, 20_000])
    }

    @Test func survivesRestartingOffsets() {
        #expect(frames([(100, 0), (9_900, 10_000), (19_900, 0)]) == [0, 10_000, 19_900])
    }

    @Test func usesOffsetsIfAllMarkersComeAtOnce() {
        #expect(frames([(0, 0), (0, 10_000), (0, 20_000)]) == [0, 10_000, 20_000])
        #expect(frames([(0, 0), (0, 0), (0, 0)]) == [])
        #expect(frames([(0, 0), (0, 20_000), (0, 10_000)]) == [])
        #expect(frames([(0, 0), (0, 10_000), (0, 40_000)]) == [])
        #expect(frames([]) == [])
    }

    @Test func cleansOverlappingRanges() {
        var audio = SpokenAudio(samples: [Float](repeating: 0, count: 30_000), sampleRate: 10_000)
        // As reported by Samantha for this text.
        audio.markers = [(0, 5), (6, 16), (11, 16), (17, 22)].enumerated().map { index, range in
            .init(range: TextSpan(start: range.0, end: range.1), arrival: index * 5_000, offset: index * 5_000)
        }
        let text = "Hello there, Dr. Smith"
        let words = WordTiming.words(from: audio, text: text).map { substring(text, $0.range) }
        #expect(words == ["Hello", "there", "Dr", "Smith"])
    }
}
