import Foundation
import ReaderModels
import ReaderText
import Testing

@Suite struct SentenceSplitterTests {
    /// Splits and checks the invariants every result must satisfy.
    private func split(_ text: String, _ language: String = "de") -> [String] {
        let spans = SentenceSplitter(language: language).sentences(in: text)
        let units = Array(text.utf16)
        var covered = [Bool](repeating: false, count: units.count)
        var previousEnd = 0
        for span in spans {
            #expect(span.start >= previousEnd && span.end > span.start && span.end <= units.count)
            previousEnd = span.end
            for i in span.start..<min(span.end, units.count) { covered[i] = true }
            let sentence = text.slice(span)
            #expect(sentence == sentence.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        for (unit, isCovered) in zip(units, covered) where !isCovered {
            #expect(Unicode.Scalar(unit)?.properties.isWhitespace == true, "uncovered text in \(text)")
        }
        return spans.map(text.slice)
    }

    @Test(arguments: [
        "Es gibt z. B. Äpfel und Birnen.",
        "Es gibt z.\u{A0}B. Äpfel und Birnen.",
        "Es gibt z.\u{202F}B. Äpfel und Birnen.",
        "Es gibt z.B. Äpfel und Birnen.",
        "Das heißt, d. h. Karl kommt u. U. Montag.",
        "Er traf u. a. Maria und Karl.",
        "Wir trafen Prof. Dr. Klein und Hr. Meier in der Berliner Str. 5.",
        "Siehe Bd. 3, S. 12 und Nr. 5 bzw. Kapitel 7.",
        "Es waren ca. 300 Leute, evtl. Touristen, vgl. Anhang.",
        "Er wohnt in St. Pölten bei Fr. Huber.",
        "Der Umsatz stieg auf 3 Mio. Euro.",
        "Am 3. Oktober feiern wir.",
        "3. Oktober 1990",
        "Er kam am 21. und 22. Mai.",
        "Es geschah im 19. Jahrhundert, am 1. Januar.",
        "Ludwig XIV. war König.",
        "Der Hof Ludwigs XIV. war prächtig.",
        "1. Der Anfang",
        "Im 2. Jh. n. Chr. begann alles.",
        "J. R. R. Tolkien schrieb Bücher.",
        "»Wirklich?«, fragte er.",
        "»Halt!« rief sie laut.",
        "Ich … ich weiß nicht.",
        "Ich … Karl … wir gehen.",
        "Das kostet 3.50 Euro auf www.example.com heute.",
    ])
    func keepsGermanSentenceWhole(text: String) { #expect(split(text) == [text]) }

    @Test(arguments: [
        "Mr. Smith met Mrs. Jones and Dr. Brown.",
        "He lives at St. John's, e.g. Room 5, i.e. Upstairs.",
        "It was Batman vs. Superman, No. 5.",
        "J. R. R. Tolkien wrote books.",
        "F. Scott Fitzgerald and J. A. Smith met.",
        "The U.S. President spoke.",
        "Apples, pears, etc. are fruit.",
        "\"Really?\" she asked.",
    ])
    func keepsEnglishSentenceWhole(text: String) { #expect(split(text, "en") == [text]) }

    @Test(arguments: [
        ["Er kaufte Äpfel, Birnen usw.", "Dann ging er."],
        ["Das war 1945.", "Berlin brannte."],
        ["Er war 21.", "Dann starb er."],
        ["Er lebte bis 14 n. Chr.", "Danach kam Tiberius."],
        ["Es war kalt!", "Wirklich?", "Ja."],
        ["»Komm her!«", "Er ging."],
        ["„Nein.“", "„Doch!“"],
        ["\"Komm.\"", "\"Nein.\"", "Sie schwieg."],
        ["»Ich weiß nicht …«", "Dann schwieg er."],
        ["Er schwieg …", "Und nun?"],
        ["(Er ging.)", "Sie blieb."],
        ["Das ist, was ich mag.", "Karl nicht."],
        ["😀 Ja!", "👩‍👩‍👧 Nein."],
        ["Übermut tut gut.", "Ärger nicht.", "Öl schon."],
    ])
    func splitsGerman(sentences: [String]) { #expect(split(sentences.joined(separator: " ")) == sentences) }

    @Test(arguments: [
        ["He bought apples, pears, etc.", "Then he left."],
        ["No.", "I won't."],
        ["He lives in the U.S.", "He likes it."],
        ["At last it was 5 p.m.", "John left."],
        ["It was I.", "John knew."],
        ["He was 21.", "Mary was not."],
        ["“Yes.”", "He nodded."],
        ["He closed the tab.", "Nothing happened."],
    ])
    func splitsEnglish(sentences: [String]) { #expect(split(sentences.joined(separator: " "), "en") == sentences) }

    @Test func splitsAtNewlines() {
        #expect(
            split("Über allen Gipfeln\nist Ruh,\n\n in allen Wipfeln ") == [
                "Über allen Gipfeln", "ist Ruh,", "in allen Wipfeln",
            ])
        #expect(split("Prof.\nDr.") == ["Prof.", "Dr."])
    }

    @Test func handlesDegenerateText() {
        #expect(split("").isEmpty)
        #expect(split(" \n\u{A0}").isEmpty)
        #expect(split("…") == ["…"])
        #expect(split("* * *") == ["* * *"])
        #expect(split(".") == ["."])
        #expect(split("“") == ["“"])
        #expect(split("Wort") == ["Wort"])
        #expect(
            split("alles klein. ganz ohne große. wirklich.").joined(separator: " ")
                == "alles klein. ganz ohne große. wirklich.")
    }

    /// Random mixtures of the awkward characters must never break the invariants.
    @Test func survivesRandomText() {
        var generator = SeededGenerator(state: 42)
        let parts = [
            "z.", "B.", " ", "\u{A0}", "\n", "„", "“", "»", "«", "\"", ".", "!", "…", "Er", "er", "3", "XIV", "(",
            ")", "😀", "–", ",", "\u{AD}", "ü", "’", "  ", "Dr",
        ]
        for round in 0..<600 {
            let text = (0..<(round % 25)).map { _ in parts.randomElement(using: &generator) ?? "" }.joined()
            _ = split(text, round.isMultiple(of: 2) ? "de" : "fr")
        }
    }
}

struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state ^ (state >> 29)
    }
}
