import ReaderModels
import Testing

@testable import ReaderAudio

@Suite struct SpeechPlannerTests {
    private func parts(
        _ blocks: [TextBlock], language: String = "de", rules: [PronunciationRule] = [], target: Int = 2000
    ) -> [SpeechPart] {
        SpeechPlanner(bookLanguage: language, rules: rules)
            .parts(for: ChapterText(spineIndex: 0, blocks: blocks), targetLength: target)
    }

    @Test func splitsGermanSentences() {
        let text = "Der Hof lag still. Niemand rief!  Oder doch?"
        let segments = parts([
            TextBlock(index: 3, text: "Früher", kind: .heading), TextBlock(index: 4, text: text),
        ]).flatMap(\.segments)
        #expect(segments.map(\.text) == ["Früher", "Der Hof lag still.", "Niemand rief!", "Oder doch?"])
        #expect(segments.map(\.blockIndex) == [3, 4, 4, 4])
        #expect(segments.dropFirst().map { substring(text, $0.range) } == segments.dropFirst().map(\.text))
        #expect(segments.allSatisfy { $0.language == "de" })
        #expect(segments[0].pauseAfter > segments[3].pauseAfter)
        #expect(segments[3].pauseAfter > segments[1].pauseAfter)
        #expect(segments[1].pauseAfter > 0)
    }

    @Test func splitsAtLanguageRuns() {
        let text = "Er sagte: „Good morning, my dear friend“, und ging."
        let english = span(of: "Good morning, my dear friend", in: text)
        let block = TextBlock(index: 0, text: text, languageRuns: [LanguageRun(range: english, language: "en")])
        let segments = parts([block]).flatMap(\.segments)
        #expect(segments.map(\.language) == ["de", "en", "de"])
        #expect(segments[1].range == english)
        #expect(segments[1].text == "Good morning, my dear friend")
        #expect(segments[0].pauseAfter == 0 && segments[1].pauseAfter == 0)
    }

    @Test func handlesNestedRunsAndSameLanguage() {
        let text = "aaaa bbbb cccc dddd"
        let block = TextBlock(
            index: 0, text: text,
            languageRuns: [
                LanguageRun(range: TextSpan(start: 5, end: 100), language: "en"),
                LanguageRun(range: TextSpan(start: 10, end: 14), language: "fr"),
            ])
        let all = TextSpan(start: 0, end: text.utf16.count)
        #expect(SpeechPlanner.runs(in: all, of: block, language: "de").map(\.language) == ["de", "en", "fr", "en"])
        let british = TextBlock(
            index: 0, text: text,
            languageRuns: [
                LanguageRun(range: TextSpan(start: 5, end: 9), language: "en-GB")
            ])
        #expect(SpeechPlanner.runs(in: all, of: british, language: "en") == [LanguageRun(range: all, language: "en")])
    }

    @Test func usesTheBlockLanguage() {
        let blocks = [TextBlock(index: 0, text: "Good evening.", language: "en"), TextBlock(index: 1, text: "Hallo.")]
        #expect(parts(blocks).flatMap(\.segments).map(\.language) == ["en", "de"])
    }

    @Test func skipsWhatCannotBeSpoken() {
        let blocks = ["", "* * *", "—", " \n ", "Text.", "…"].enumerated().map { TextBlock(index: $0, text: $1) }
        #expect(parts(blocks).flatMap(\.segments).map(\.text) == ["Text."])
        #expect(parts([]).isEmpty)
        #expect(parts([TextBlock(index: 0, text: "***")]).isEmpty)
    }

    @Test func appliesRulesAndSilentRanges() {
        let text = "Herr Nguyen¹ lacht laut."
        let rule = PronunciationRule(bookId: "b", word: "Nguyen", replacement: "Nujen")
        let block = TextBlock(index: 0, text: text, silentRanges: [span(of: "¹", in: text)])
        let segments = parts([block], rules: [rule]).flatMap(\.segments)
        #expect(segments.map(\.text) == ["Herr Nujen lacht laut."])
        let original = segments[0].originalRange(for: span(of: "lacht", in: segments[0].text))
        #expect(substring(text, original) == "lacht")
        #expect(substring(text, segments[0].originalRange(for: span(of: "Nujen", in: segments[0].text))) == "Nguyen")
    }

    @Test func breaksPartsAtBlocks() {
        let blocks = (0..<20).map { TextBlock(index: $0, text: "Das ist Absatz Nummer \($0). Er hat zwei Sätze.") }
        let result = parts(blocks, target: 200)
        #expect(result.count > 3)
        #expect(result.map(\.index) == Array(0..<result.count))
        for part in result {
            #expect(part.segments.reduce(0) { $0 + $1.text.utf16.count } <= 200)
        }
        // No block is in two parts, and nothing is lost.
        let perPart = result.map { Set($0.segments.map(\.blockIndex)) }
        #expect(perPart.reduce(0) { $0 + $1.count } == 20)
    }

    @Test func breaksLongBlocksBetweenSentences() {
        let sentence = "Der alte Mann ging langsam über die Brücke."
        let text = Array(repeating: sentence, count: 30).joined(separator: " ")
        let result = parts([TextBlock(index: 0, text: text)], target: 300)
        #expect(result.count > 3)
        let segments = result.flatMap(\.segments)
        #expect(segments.count == 30)
        #expect(segments.allSatisfy { $0.text == sentence })
        // A single sentence is never cut, however small the target.
        #expect(parts([TextBlock(index: 0, text: sentence)], target: 5).flatMap(\.segments).map(\.text) == [sentence])
    }

    @Test func isDeterministic() {
        let text = "Er sagte: Good morning. Dann ging er. Und kam wieder."
        let blocks = (0..<40).map {
            TextBlock(
                index: $0, text: text,
                languageRuns: [
                    LanguageRun(range: span(of: "Good morning", in: text), language: "en")
                ])
        }
        let first = parts(blocks, target: 500), second = parts(blocks, target: 500)
        #expect(first.map(\.segments) == second.map(\.segments))
        #expect(first.count > 1)
    }
}
