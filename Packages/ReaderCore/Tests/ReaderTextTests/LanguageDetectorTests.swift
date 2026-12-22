import ReaderText
import Testing

@Suite struct LanguageDetectorTests {
    @Test func detects() {
        #expect(LanguageDetector.detect(sample: germanProse)?.language == "de")
        #expect(LanguageDetector.detect(sample: englishProse)?.language == "en")
        #expect((LanguageDetector.detect(sample: germanProse)?.confidence ?? 0) > 0.95)
        #expect(LanguageDetector.detect(sample: "") == nil)
    }

    @Test(arguments: [
        ("ger", "de"), ("deu", "de"), ("GER", "de"), ("German", "de"), ("deutsch", "de"), ("eng", "en"),
        ("de_AT", "de-AT"), ("de-ch", "de-CH"), ("EN-us", "en-US"), (" de ", "de"), ("zh-hant-tw", "zh-Hant-TW"),
        ("English (US)", "en"), ("fre", "fr"), ("ita", "it"), ("de-DE-1996", "de-DE-1996"),
    ])
    func normalises(declared: String, expected: String) {
        #expect(LanguageDetector.resolve(declared: declared, sample: "") == expected)
    }

    @Test(arguments: [nil, "", " ", "und", "UND", "mul", "??", "x-none", "unbekannt"] as [String?])
    func missingFallsBackToDetection(declared: String?) {
        #expect(LanguageDetector.resolve(declared: declared, sample: germanProse) == "de")
        #expect(LanguageDetector.resolve(declared: declared, sample: "") == "en")
    }

    @Test func contradiction() {
        #expect(germanProse.count >= 400)
        #expect(LanguageDetector.resolve(declared: "en-US", sample: germanProse) == "de")
        #expect(LanguageDetector.resolve(declared: "de", sample: englishProse) == "en")
        #expect(LanguageDetector.resolve(declared: "de-AT", sample: germanProse) == "de-AT")
        // Too little text to overrule the publisher.
        #expect(LanguageDetector.resolve(declared: "en", sample: String(germanProse.prefix(399))) == "en")
    }
}
