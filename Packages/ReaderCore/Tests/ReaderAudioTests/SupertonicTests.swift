import Foundation
import ReaderModels
import ReaderText
import Testing

@testable import ReaderAudio

private let voices = URL(filePath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("../../../../App/Voices/Supertonic").standardizedFileURL

@Suite struct SupertonicTextTests {
    private func chunks(_ text: String) -> [String] {
        SupertonicText.chunks(SpokenForm.tokens(text, language: "de")).map {
            $0.map(\.spoken).joined(separator: " ")
        }
    }

    @Test func keepsShortSentencesWhole() {
        #expect(chunks("Er ging nach Hause, denn es war spät.") == ["Er ging nach Hause, denn es war spät."])
        #expect(chunks("").isEmpty)
    }

    @Test func cutsLongSentencesAtPunctuation() {
        let text =
            "Als Gregor Samsa eines Morgens aus unruhigen Träumen erwachte, fand er sich in seinem Bett zu einem ungeheueren Ungeziefer verwandelt."
        let result = chunks(text)
        #expect(result.count == 2)
        #expect(result.first?.hasSuffix("erwachte,") == true)
        #expect(result.joined(separator: " ") == text)
    }

    @Test func neverExceedsTheLimit() {
        let texts = [
            String(repeating: "Überdrüssig grübelnd übte Jürgen ", count: 30), String(repeating: "ü", count: 900),
            "Siehe https://example.com/" + String(repeating: "pfad/", count: 60) + " und mehr.",
        ]
        for text in texts {
            for chunk in chunks(text) {
                let prompt = SupertonicText.prompt(SupertonicText.ended(chunk, with: ","), language: "de")
                #expect(prompt.unicodeScalars.count <= 128)
            }
        }
    }

    @Test func writesPlainPunctuation() {
        #expect(SupertonicText.prompt("»Ja« – sagte sie", language: "en") == "<en>\"Ja\" - sagte sie.</en>")
        #expect(SupertonicText.ended("„Komm!“", with: ".") == "„Komm!“")
    }

    @Test func offersVoicesForSupportedLanguagesOnly() {
        #expect(SupertonicRenderer.voices(for: "de-AT").count == 10)
        #expect(SupertonicRenderer.voices(for: "la").isEmpty)
    }

    @Test func missingVoicesAreReported() async throws {
        #expect(SupertonicRenderer(directory: URL(filePath: "/nonexistent")) == nil)
        let part = SpeechPart(
            index: 0,
            segments: [.init(blockIndex: 0, range: TextSpan(start: 0, end: 2), text: "Ja", language: "de")])
        await #expect(throws: SpeechError.self) {
            _ = try await SpeechRenderer(supertonic: nil)
                .render(part, voiceId: "supertonic.F1", rate: 1, to: URL(filePath: "/tmp/never.m4a"))
        }
    }

    @Test func matchesPausesWithPunctuation() {
        // 1 s of tone, 0.5 s of silence, 1 s of tone.
        let tone = (0..<44_100).map { sin(Float($0) * 0.05) * 0.3 }
        let samples = tone + [Float](repeating: 0, count: 22_050) + tone
        let starts = WordEstimate.starts(of: ["Guten", "Morgen,", "Herr", "Müller"], in: samples, sampleRate: 44_100)
        #expect(starts.count == 4 && starts[0] < 0.02)
        #expect(abs(starts[2] - 1.5) < 0.03)
        #expect(zip(starts, starts.dropFirst()).allSatisfy { $0 < $1 })
    }
}

/// Uses the real model. Skipped if `scripts/fetch_voices.sh` has not been run.
@Suite(.serialized, .enabled(if: SupertonicRenderer(directory: voices) != nil, "voices not downloaded"))
struct SupertonicRendererTests {
    private func render(_ text: String, language: String = "de", voice: String = "F3", rate: Double = 1) async throws
        -> (RenderedPart, TestAudio)
    {
        let directory = try TemporaryDirectory()
        let chapter = ChapterText(spineIndex: 0, blocks: [TextBlock(index: 0, text: text)])
        let part = try #require(SpeechPlanner(bookLanguage: language, rules: []).parts(for: chapter).first)
        let renderer = SpeechRenderer(supertonic: SupertonicRenderer(directory: voices))
        let url = directory.file("a.m4a")
        let rendered = try await renderer.render(part, voiceId: "supertonic." + voice, rate: rate, to: url)
        #expect(try directory.contents() == ["a.m4a"])
        return (rendered, try TestAudio(url))
    }

    @Test func rendersGermanWithWordMarks() async throws {
        let text = "Der Müller sagte: „Guten Morgen“, und ging am 3. März. Dann läuteten die Glocken."
        let (rendered, audio) = try await render(text)
        #expect(audio.sampleRate == 44_100 && audio.channels == 1)
        #expect(abs(audio.duration - rendered.duration) < 0.1 && (4...12).contains(audio.duration))
        #expect(audio.level(from: 0, to: audio.duration) > 0.01)
        let words = rendered.marks.map { substring(text, $0.range) }
        #expect(
            words == [
                "Der", "Müller", "sagte", "Guten", "Morgen", "und", "ging", "am", "3", "März", "Dann", "läuteten",
                "die", "Glocken",
            ])
        #expect(zip(rendered.marks, rendered.marks.dropFirst()).allSatisfy { $0.time <= $1.time })
        // The second sentence starts right after a silent pause.
        let dann = rendered.marks[10].time
        #expect(audio.level(from: dann - 0.2, to: dann - 0.06) < 0.004)
        #expect(audio.level(from: dann, to: dann + 0.3) > 0.01)
    }

    @Test func rateChangesTheLength() async throws {
        let text = "Es war spät am Abend, als sie über die Brücke in die alte Stadt kam."
        let normal = try await render(text).0.duration, fast = try await render(text, rate: 1.3).0.duration
        #expect((1.15...1.4).contains(normal / fast))
        #expect(try await render(text).0.duration == normal, "same input, same audio")
    }

    @Test func readsUnknownLanguagesAndLongSentences() async throws {
        #expect(try await render("Gallia est omnis divisa in partes tres.", language: "la").0.duration > 1.5)
        let long = String(repeating: "und dann ging er weiter durch den dunklen Wald ", count: 12) + "."
        #expect(try await render(long, voice: "M1").0.duration > 25)
    }
}
