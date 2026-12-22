import Foundation
import ReaderModels
import ReaderText
import Testing

@Suite struct RSVPTests {
    private func settings(_ change: (inout RSVPSettings) -> Void = { _ in }) -> RSVPSettings {
        var settings = RSVPSettings()
        change(&settings)
        return settings
    }

    /// Builds frames and verifies every one of them against the original text.
    private func frames(
        _ chapter: ChapterText, _ settings: RSVPSettings = RSVPSettings(), language: String = "de"
    ) -> [RSVPFrame] {
        let frames = RSVPEngine(settings: settings, language: language).frames(for: chapter)
        for (previous, next) in zip(frames, frames.dropFirst()) {
            #expect(previous.locator < next.locator)
            #expect(previous.sentenceStart <= next.sentenceStart)
            if previous.locator.blockIndex == next.locator.blockIndex {
                #expect(previous.range.end <= next.range.start)
            }
        }
        for frame in frames {
            guard let block = chapter.blocks.first(where: { $0.index == frame.locator.blockIndex }) else {
                Issue.record("unknown block")
                continue
            }
            #expect(frame.locator.offset == frame.range.start)
            #expect(frame.sentenceStart <= frame.locator)
            #expect(frame.duration > 0)
            #expect(frame.text.indices.contains(frame.text.index(frame.text.startIndex, offsetBy: frame.focusIndex)))
            var original = ""
            let units = Array(block.text.utf16)[frame.range.start..<frame.range.end]
            for (offset, unit) in zip(frame.range.start..., units)
            where !block.silentRanges.contains(where: { $0.contains(offset) }) && unit != 0xAD {
                original += String(decoding: [unit], as: UTF16.self)
            }
            if !block.text.utf16.contains(where: { (0xD800...0xDFFF).contains($0) }) {
                let normalized = String(original.map { $0.isWhitespace ? " " : $0 })
                #expect(frame.text == normalized || frame.text == normalized + "-")
            }
        }
        return frames
    }

    private func texts(_ text: String, _ settings: RSVPSettings = RSVPSettings(), language: String = "de") -> [String] {
        frames(chapter(text), settings, language: language).map(\.text)
    }

    // MARK: Words

    @Test func plainWords() {
        #expect(texts("Er ging nach Hause.") == ["Er", "ging", "nach", "Hause."])
        #expect(texts("").isEmpty)
        #expect(texts(" \n ").isEmpty)
        #expect(texts("Über\u{A0}Öl\nÄrger") == ["Über", "Öl", "Ärger"])
    }

    @Test func lonePunctuationAttaches() {
        #expect(texts("Er kam – endlich – an …") == ["Er", "kam –", "endlich –", "an …"])
        #expect(texts("– Komm her") == ["– Komm", "her"])
        #expect(texts("* * *") == ["* * *"])
        #expect(texts("Haus—Garten, 1914–1918") == ["Haus—", "Garten,", "1914–1918"])
    }

    @Test func surrogates() {
        let text = "😀 Hallo 👩‍👧 Welt"
        let result = frames(chapter(text))
        #expect(result.map(\.text) == ["😀", "Hallo", "👩‍👧", "Welt"])
        #expect(result.map { text.slice($0.range) } == result.map(\.text))
    }

    @Test func silentRangesAreSkipped() {
        let text = "Das Ende.12 Neuer Anfang 3 hier"
        let block = TextBlock(index: 0, text: text, silentRanges: [text.span(of: "12"), text.span(of: "3")])
        let result = frames(chapter([block]))
        #expect(result.map(\.text) == ["Das", "Ende.", "Neuer", "Anfang", "hier"])
        #expect(result.map { text.slice($0.range) } == ["Das", "Ende.", "Neuer", "Anfang", "hier"])
        #expect(result[2].sentenceStart.offset == text.span(of: "Neuer").start)
        #expect(frames(chapter([TextBlock(index: 0, text: "1", silentRanges: [TextSpan(start: 0, end: 1)])])).isEmpty)
    }

    // MARK: Long words

    @Test func splitsLongGermanWords() {
        let result = texts("Die Donaudampfschifffahrtsgesellschaft.")
        #expect(result == ["Die", "Donaudampfschiff-", "fahrts-", "gesellschaft."])
        for word in ["Überwältigungsmöglichkeiten", "Rechtsschutzversicherungsgesellschaften"] {
            let pieces = texts("»\(word)«,")
            #expect(pieces.count > 1)
            #expect(pieces.dropLast().allSatisfy { $0.hasSuffix("-") })
            for piece in pieces {
                let letters = piece.filter(\.isLetter).count
                #expect((4...16).contains(letters))
            }
            #expect(pieces.joined().replacingOccurrences(of: "-", with: "") == "»\(word)«,")
        }
        #expect(texts("Geschwindigkeitsbegrenzung") == ["Geschwindigkeits-", "begrenzung"])
        #expect(texts("Sechzehnbuchstab.") == ["Sechzehnbuchstab."])
    }

    @Test func prefersExistingAndSoftHyphens() {
        #expect(texts("Mathematik-Wettbewerb") == ["Mathematik-", "Wettbewerb"])
        #expect(texts("Donau\u{AD}dampfschiffahrt") == ["Donau-", "dampfschiffahrt"])
        #expect(texts("Do\u{AD}nau") == ["Donau"])
    }

    @Test func splitsWithoutHyphenationPatterns() {
        let pieces = texts("Donaudampfschifffahrtsgesellschaft", language: "tlh")
        #expect(pieces.count > 1)
        #expect(pieces.allSatisfy { $0.filter(\.isLetter).count >= 4 })
        #expect(texts("12345678901234567890", language: "tlh") == ["12345678901234567890"])
    }

    @Test func usesTheLanguageOfTheRun() {
        let word = "internationalization"
        let text = "Wort \(word)"
        let run = LanguageRun(range: text.span(of: word), language: "en")
        let withRun = frames(chapter([TextBlock(index: 0, text: text, languageRuns: [run])])).map(\.text)
        #expect(withRun == texts(text, language: "en"))
        let block = TextBlock(index: 0, text: text, language: "en")
        #expect(frames(chapter([block])).map(\.text) == withRun)
    }

    // MARK: Chunks

    @Test func chunksStayInsideSentences() {
        let text = "Er ging nach Hause. Sie blieb, wo sie war."
        let result = frames(chapter(text), settings { $0.chunkSize = 3 })
        #expect(result.map(\.text) == ["Er ging nach", "Hause.", "Sie blieb,", "wo sie war."])
        #expect(texts(text, settings { $0.chunkSize = 9 }) == result.map(\.text))
        #expect(texts("a b", settings { $0.chunkSize = 0 }) == ["a", "b"])
        let long = texts("Die Donaudampfschifffahrtsgesellschaft war da", settings { $0.chunkSize = 2 })
        #expect(long == ["Die", "Donaudampfschiff-", "fahrts-", "gesellschaft war", "da"])
    }

    // MARK: Focus

    @Test(arguments: [
        ("a", "a"), ("ab", "b"), ("Hause", "a"), ("»Hause«", "a"), ("Fenster", "n"), ("(„Fenster", "n"),
        ("Bibliothek", "l"), ("…", "…"), ("l'eau", "e"),
    ])
    func focusLetter(word: String, letter: Character) {
        let frame = frames(chapter(word)).first
        #expect(frame.map { Array($0.text)[$0.focusIndex] } == letter)
    }

    // MARK: Timing

    @Test func punctuationPauses() {
        let result = frames(chapter("Er kam, sah z. B. Rom. Dann ging er."))
        #expect(result.map(\.text) == ["Er", "kam,", "sah", "z.", "B.", "Rom.", "Dann", "ging", "er."])
        let plain = result[0].duration
        #expect(result[1].duration > plain * 1.4)
        #expect(result[3].duration == plain)
        #expect(result[4].duration == plain)
        #expect(result[5].duration > plain * 2)
        #expect(result[8].duration > result[5].duration)
        #expect(result.map(\.endsParagraph) == [Bool](repeating: false, count: 8) + [true])

        let heading = frames(chapter([TextBlock(index: 0, text: "Kapitel", kind: .heading)]))
        let paragraph = frames(chapter("Kapitel"))
        #expect(heading[0].duration > paragraph[0].duration)

        let even = frames(chapter("Er kam, sah. Ja."), settings { $0.punctuationPauses = false })
        #expect(even.allSatisfy { abs($0.duration - 0.2) < 1e-9 })
        let quoted = frames(chapter("»Halt!« rief er. (Ja,) gut."))
        #expect(quoted[0].duration > plain * 1.4 && quoted[0].duration < plain * 2)
        #expect(quoted[3].duration > plain * 1.4)
    }

    @Test func longWordsTakeLonger() {
        let result = frames(chapter("Bibliothekar ging los"))
        #expect(result[0].duration > result[1].duration)
    }

    @Test(arguments: [("de", 300), ("en", 300), ("de", 600), ("en", 150)])
    func averageSpeedStaysNearSetting(language: String, speed: Int) {
        let text = language == "de" ? germanProse : englishProse
        let words = text.split(whereSeparator: \.isWhitespace).count
        let result = frames(chapter(text), settings { $0.wordsPerMinute = speed }, language: language)
        let actual = Double(words) / (result.reduce(0) { $0 + $1.duration } / 60)
        #expect(abs(actual / Double(speed) - 1) < 0.08, "\(language): \(actual) instead of \(speed)")
    }

    @Test func speedIsClamped() {
        func duration(_ speed: Int) -> Double {
            frames(chapter("Er ging"), settings { $0.wordsPerMinute = speed })[0].duration
        }
        #expect(duration(0) == duration(100))
        #expect(duration(-5) == duration(100))
        #expect(duration(99_999) == duration(1000))
    }

    @Test func ramp() {
        let engine = RSVPEngine(settings: RSVPSettings(), language: "de")
        let factors = (0...14).map(engine.rampFactor(framesSinceStart:))
        #expect(factors[0] > 1.5)
        #expect(zip(factors, factors.dropFirst()).allSatisfy { $0 >= $1 })
        #expect(factors[12] == 1 && factors[14] == 1)
        let steady = RSVPEngine(settings: settings { $0.rampUp = false }, language: "de")
        #expect(steady.rampFactor(framesSinceStart: 0) == 1)
    }

    // MARK: Navigation

    @Test func findsFrames() {
        let chapter = chapter(
            [TextBlock(index: 1, text: "Eins zwei. Drei vier fünf."), TextBlock(index: 3, text: "Sechs sieben")],
            spineIndex: 2)
        let result = frames(chapter)
        for (index, frame) in result.enumerated() {
            #expect(RSVPEngine.frameIndex(at: frame.locator, in: result) == index)
        }
        func index(_ spine: Int, _ block: Int, _ offset: Int) -> Int {
            RSVPEngine.frameIndex(at: Locator(spineIndex: spine, blockIndex: block, offset: offset), in: result)
        }
        #expect(index(2, 1, 6) == 1)
        #expect(index(0, 0, 0) == 0)
        #expect(index(2, 2, 0) == 4)
        #expect(index(9, 0, 0) == 6)
        #expect(RSVPEngine.frameIndex(at: .start, in: []) == 0)

        #expect((0...6).map { RSVPEngine.sentenceStartIndex(before: $0, in: result) } == [0, 0, 0, 0, 2, 2, 2])
        #expect(RSVPEngine.sentenceStartIndex(before: 99, in: result) == 2)
        #expect(RSVPEngine.sentenceStartIndex(before: -1, in: result) == 0)
        #expect(RSVPEngine.sentenceStartIndex(before: 3, in: []) == 0)
    }

    @Test func settingsRoundTrip() throws {
        let value = settings { $0.wordsPerMinute = 420 }
        #expect(try JSONDecoder().decode(RSVPSettings.self, from: JSONEncoder().encode(value)) == value)
    }
}
