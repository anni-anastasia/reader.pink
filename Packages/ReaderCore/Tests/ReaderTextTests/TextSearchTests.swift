import Foundation
import ReaderModels
import ReaderText
import Testing

@Suite struct TextSearchTests {
    private func found(_ query: String, in text: String) -> [String] {
        TextSearch(query: query).ranges(in: text).map(text.slice)
    }

    @Test(arguments: [
        ("strasse", "Die Straße lang", "Straße"),
        ("STRAßE", "Die Strasse lang", "Strasse"),
        ("uber", "Er ging über Land", "über"),
        ("ueber", "Er ging Über Land", "Über"),
        ("über", "Er ging uber Land", "uber"),
        ("über", "Er ging ueber Land", "ueber"),
        ("Goethe", "Johann Göthe lebte", "Göthe"),
        ("maerchen", "Ein Märchen", "Märchen"),
        ("ueber", "Er ging u\u{308}ber Land", "u\u{308}ber"),
        ("uber", "Er ging u\u{308}ber Land", "u\u{308}ber"),
        ("cafe", "Im CAFÉ dort", "CAFÉ"),
        ("cafe", "Im cafe\u{301} dort", "cafe\u{301}"),
        ("it's", "Yes, it’s me", "it’s"),
        ("\"ja\"", "Er: „Ja“ sagte", "„Ja“"),
        ("\"ja\"", "Er: »Ja« sagte", "»Ja«"),
        ("1914-1918", "von 1914–1918 war", "1914–1918"),
        ("z. b.", "Es ist z.\u{A0}B. so", "z.\u{A0}B."),
        ("neue zeile", "Eine neue\n Zeile hier", "neue\n Zeile"),
        ("donaudampf", "Die Donau\u{AD}dampf\u{AD}fahrt", "Donau\u{AD}dampf"),
        ("ja...", "Na ja… gut", "ja…"),
        ("😀 da", "Oh 👩‍👧 😀 da", "😀 da"),
        ("ab", "aab", "ab"),
        ("  Haus ", "Ein Haus.", "Haus"),
        ("москва", "Город Москва", "Москва"),
    ])
    func forgiving(query: String, text: String, match: String) { #expect(found(query, in: text) == [match]) }

    @Test func noFalsePositives() {
        #expect(found("ueber", in: "uber").isEmpty)
        #expect(found("haus", in: "Hau s").isEmpty)
        #expect(found("", in: "Text").isEmpty)
        #expect(found("  ", in: "Te xt").isEmpty)
        #expect(found("\u{AD}", in: "Te\u{AD}xt").isEmpty)
        #expect(found("x", in: "").isEmpty)
    }

    @Test func repeatedMatches() {
        #expect(
            TextSearch(query: "aa").ranges(in: "aaaaa") == [TextSpan(start: 0, end: 2), TextSpan(start: 2, end: 4)])
        #expect(found("s", in: "ß") == ["ß"])
        #expect(found("ü", in: "Tür für Büro") == ["ü", "ü", "ü"])
    }

    @Test func hitsHaveLocatorsAndSnippets() {
        let long = "😀 " + germanProse + "\n" + germanProse
        let chapter = chapter(
            [TextBlock(index: 3, text: "Kein Treffer"), TextBlock(index: 7, text: long)], spineIndex: 4)
        let hits = TextSearch(query: "tur ins").hits(in: chapter, limit: 10)
        #expect(hits.count == 2)
        #expect(Set(hits.map(\.id)).count == 2)
        for hit in hits {
            #expect(hit.locator == Locator(spineIndex: 4, blockIndex: 7, offset: hit.range.start))
            #expect(long.slice(hit.range) == "Tür ins")
            #expect(hit.snippet.slice(hit.snippetMatch) == "Tür ins")
            #expect(hit.snippet.hasPrefix("…") && hit.snippet.hasSuffix("…"))
            #expect(hit.snippet.utf16.count <= 7 + 80 + 2)
            #expect(long.contains(" " + hit.snippet.dropFirst().dropLast() + " "))
        }
        #expect(TextSearch(query: "e").hits(in: chapter, limit: 5).count == 5)
        #expect(TextSearch(query: "e").hits(in: chapter, limit: 0).isEmpty)
    }

    @Test func snippetAtEdgesAndInLongWords() {
        let short = TextSearch(query: "haus").hits(in: chapter("Haus"), limit: 1).first
        #expect(short?.snippet == "Haus")
        #expect(short?.snippetMatch == TextSpan(start: 0, end: 4))
        let emoji = String(repeating: "😀", count: 61)
        for text in [emoji + "x" + emoji, "a" + emoji + "x" + emoji] {
            let hit = TextSearch(query: "x").hits(in: chapter(text), limit: 1).first
            #expect(hit?.snippet.contains("\u{FFFD}") == false)
            #expect(hit.map { $0.snippet.slice($0.snippetMatch) } == "x")
        }
    }

    @Test func largeTextIsNotQuadratic() {
        let text = String(repeating: germanProse + " ", count: 1_000_000 / germanProse.count)
        let clock = ContinuousClock()
        var count = 0
        let time = clock.measure { count = TextSearch(query: "ueber alle berge").ranges(in: text).count }
        #expect(count == 0)
        // Debug build; release is far below.
        #expect(time < .seconds(10))
    }
}
