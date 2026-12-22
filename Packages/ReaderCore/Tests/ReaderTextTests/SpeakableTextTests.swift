import Foundation
import ReaderModels
import ReaderText
import Testing

@Suite struct SpeakableTextTests {
    private func rule(_ word: String, _ replacement: String) -> PronunciationRule {
        PronunciationRule(bookId: "book", word: word, replacement: replacement)
    }

    private func speak(_ text: String, silent: [TextSpan] = [], _ rules: [PronunciationRule] = []) -> SpeakableText {
        SpeakableText(
            block: TextBlock(index: 0, text: text, silentRanges: silent),
            range: TextSpan(start: 0, end: text.utf16.count), rules: rules)
    }

    @Test func plainTextMapsExactly() {
        let text = "Grüße 😀 an alle"
        let spoken = speak(text)
        #expect(spoken.text == text)
        for start in 0...text.utf16.count {
            for end in start...text.utf16.count {
                let span = TextSpan(start: start, end: end)
                #expect(spoken.originalRange(for: span) == span)
            }
        }
    }

    @Test func subrangeIsOffset() {
        let text = "Erster Satz. Zweiter Hermione."
        let range = text.span(of: "Zweiter Hermione.")
        let spoken = SpeakableText(
            block: TextBlock(index: 0, text: text), range: range, rules: [rule("Hermione", "Hörmeini")])
        #expect(spoken.text == "Zweiter Hörmeini.")
        #expect(text.slice(spoken.originalRange(for: spoken.text.span(of: "Zweiter"))) == "Zweiter")
        #expect(text.slice(spoken.originalRange(for: spoken.text.span(of: "meini"))) == "Hermione")
        #expect(text.slice(spoken.originalRange(for: spoken.text.span(of: "."))) == ".")
    }

    @Test func replacementMapsToWholeWord() {
        let text = "Der Xi sagt: Xi!"
        let spoken = speak(text, [rule("Xi", "Schi Ping")])
        #expect(spoken.text == "Der Schi Ping sagt: Schi Ping!")
        #expect(spoken.originalRange(for: spoken.text.span(of: "Ping")) == text.span(of: "Xi"))
        #expect(text.slice(spoken.originalRange(for: spoken.text.span(of: "r Sch"))) == "r Xi")
        #expect(text.slice(spoken.originalRange(for: spoken.text.span(of: "ing sagt"))) == "Xi sagt")
        #expect(text.slice(spoken.originalRange(for: spoken.text.span(of: "sagt"))) == "sagt")
        #expect(text.slice(spoken.originalRange(for: spoken.text.span(of: "!"))) == "!")
    }

    @Test func onlyWholeWordsAndCaseSensitive() {
        let rules = [rule("Rom", "Rohm")]
        #expect(
            speak("Rom Roman rom Ärom Romü Rom-Reise (Rom)", rules).text
                == "Rohm Roman rom Ärom Romü Rohm-Reise (Rohm)")
        #expect(speak("Über über", [rule("Über", "Uber")]).text == "Uber über")
        #expect(speak("U\u{308}ber", [rule("Über", "X")]).text == "X")
    }

    @Test func longestRuleFirstWithoutCascade() {
        let rules = [rule("York", "Jork"), rule("New York", "Nju York"), rule("Nju", "FALSCH")]
        #expect(speak("New York und York", rules).text == "Nju York und Jork")
        #expect(speak("New\nYork", rules).text == "Nju York")
    }

    @Test func dropsSilentRanges() {
        let text = "Goethe12 schrieb3 viel."
        let spoken = speak(
            text, silent: [text.span(of: "3"), text.span(of: "12")], [rule("Goethe", "Göte")])
        #expect(spoken.text == "Göte schrieb viel.")
        #expect(text.slice(spoken.originalRange(for: spoken.text.span(of: "Göte"))) == "Goethe")
        #expect(text.slice(spoken.originalRange(for: spoken.text.span(of: "schrieb"))) == "schrieb")
        #expect(text.slice(spoken.originalRange(for: spoken.text.span(of: "viel"))) == "viel")
    }

    @Test func newlinesAndSoftHyphens() {
        let text = "Eine\nDonau\u{AD}dampf Fahrt"
        let spoken = speak(text)
        #expect(spoken.text == "Eine Donaudampf Fahrt")
        #expect(text.slice(spoken.originalRange(for: spoken.text.span(of: "Donaudampf"))) == "Donau\u{AD}dampf")
        #expect(text.slice(spoken.originalRange(for: spoken.text.span(of: "Fahrt"))) == "Fahrt")
    }

    @Test func degenerateInput() {
        #expect(speak("").text.isEmpty)
        #expect(speak("").originalRange(for: TextSpan(start: 0, end: 5)) == TextSpan(start: 0, end: 0))
        #expect(speak("1", silent: [TextSpan(start: 0, end: 1)]).text.isEmpty)
        #expect(speak("a b", [rule("", "x"), rule(" ", "y")]).text == "a b")
        let removed = speak("a b c", [rule("b", "")])
        #expect(removed.text == "a  c")
        #expect(removed.originalRange(for: TextSpan(start: 3, end: 4)) == TextSpan(start: 4, end: 5))
        #expect(speak("ab").originalRange(for: TextSpan(start: 1, end: 99)) == TextSpan(start: 1, end: 2))
    }
}
