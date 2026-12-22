import Foundation
import NaturalLanguage

public enum LanguageDetector {
    /// Most likely language of the sample as a BCP-47 tag, with a confidence of 0...1.
    public static func detect(sample: String) -> (language: String, confidence: Double)? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(String(sample.prefix(20_000)))
        guard let best = recognizer.languageHypotheses(withMaximum: 1).first, best.key != .undetermined else {
            return nil
        }
        return (best.key.rawValue, best.value)
    }

    /// The language to use for a book: what it declares, unless that is missing or clearly wrong.
    public static func resolve(declared: String?, sample: String) -> String {
        guard let declared = declared.flatMap(normalize) else {
            return votes(sample).max { $0.value < $1.value }?.key ?? detect(sample: sample)?.language ?? "en"
        }
        guard sample.count >= 400 else { return declared }
        let votes = votes(sample)
        let total = votes.values.reduce(0, +)
        let support = votes.filter { comparable($0.key) == comparable(declared) }.values.reduce(0, +)
        guard total > 0, let best = votes.max(by: { $0.value < $1.value }),
            best.value > total * 0.8, support < total * 0.1
        else { return declared }
        return best.key
    }

    /// Confidence per language, summed over passages of the sample. The recognizer gives one confident answer even for
    /// mixed text, and not always the language most of it is in.
    private static func votes(_ sample: String) -> [String: Double] {
        var votes: [String: Double] = [:]
        var passage = ""
        func count() {
            if let found = detect(sample: passage) { votes[found.language, default: 0] += found.confidence }
            passage = ""
        }
        for line in sample.split(whereSeparator: \.isNewline) {
            passage += line + "\n"
            if passage.utf16.count >= 200 { count() }
        }
        if votes.isEmpty { count() }
        return votes
    }

    /// A clean BCP-47 tag, or nil when the declaration says nothing usable.
    static func normalize(_ declared: String) -> String? {
        let cleaned =
            declared.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { " ,;.@/()".contains($0) || $0.isNewline }).first ?? ""
        let subtags = cleaned.split(whereSeparator: { $0 == "-" || $0 == "_" }).map(String.init)
        guard let first = subtags.first, let primary = primaryCode(first.lowercased()) else { return nil }

        var result = [primary]
        for subtag in subtags.dropFirst() {
            let isLetters = subtag.allSatisfy { $0.isASCII && $0.isLetter }
            let isDigits = subtag.allSatisfy { $0.isASCII && $0.isNumber }
            switch subtag.count {
            case 4 where isLetters: result.append(subtag.capitalized)
            case 2 where isLetters, 3 where isDigits: result.append(subtag.uppercased())
            case 4 where isDigits: result.append(subtag)
            default: return result.joined(separator: "-")
            }
        }
        return result.joined(separator: "-")
    }

    private static func primaryCode(_ code: String) -> String? {
        if let known = aliases[code] { return known }
        guard (2...3).contains(code.count), !["und", "mul", "zxx", "mis"].contains(code) else { return nil }
        let language = Locale.LanguageCode(code)
        guard language.isISOLanguage else { return nil }
        return language.identifier(.alpha2) ?? code
    }

    /// Norwegian is declared as "no" but detected as "nb".
    private static func comparable(_ tag: String) -> String {
        let primary = primaryLanguage(tag)
        return primary == "nb" || primary == "nn" ? "no" : primary
    }

    /// Bibliographic ISO 639-2 codes and language names seen in the wild.
    private static let aliases: [String: String] = [
        "ger": "de", "deu": "de", "german": "de", "deutsch": "de", "allemand": "de",
        "eng": "en", "english": "en", "englisch": "en", "anglais": "en",
        "fre": "fr", "fra": "fr", "french": "fr", "französisch": "fr", "français": "fr", "francais": "fr",
        "spanish": "es", "spanisch": "es", "español": "es", "espanol": "es",
        "italian": "it", "italienisch": "it", "italiano": "it",
        "dut": "nl", "nld": "nl", "dutch": "nl", "niederländisch": "nl", "nederlands": "nl",
        "portuguese": "pt", "portugiesisch": "pt", "português": "pt",
        "russian": "ru", "russisch": "ru", "polish": "pl", "polnisch": "pl",
        "chi": "zh", "cze": "cs", "gre": "el", "per": "fa", "rum": "ro", "slo": "sk", "ice": "is", "alb": "sq",
        "arm": "hy", "baq": "eu", "geo": "ka", "mac": "mk", "may": "ms", "wel": "cy", "bur": "my", "tib": "bo",
    ]
}
