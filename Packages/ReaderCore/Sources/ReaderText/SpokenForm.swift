import Foundation
import ReaderModels

/// A written word (or several, like "z. B.") and how it is read aloud.
public struct SpokenToken: Hashable, Sendable {
    /// UTF-16 range in the written text.
    public var range: TextSpan
    public var spoken: String
    public init(range: TextSpan, spoken: String) {
        self.range = range
        self.spoken = spoken
    }
}

/// Writes out what a neural voice cannot read by itself. Apple's voices do this on their own; neural ones get
/// numbers, dates, and abbreviations wrong. German is covered in detail, other languages stay as written.
public enum SpokenForm {
    public static func tokens(_ text: String, language: String) -> [SpokenToken] {
        let words = split(text)
        let isGerman = primaryLanguage(language) == "de"
        let tokens = isGerman ? GermanSpokenForm(words: words).tokens() : words
        return tokens.map { token in
            let spoken = withoutCapitals(token.spoken)
            return SpokenToken(range: token.range, spoken: isGerman ? GermanSpelling.respelled(spoken) : spoken)
        }
    }

    private static func split(_ text: String) -> [SpokenToken] {
        var result: [SpokenToken] = []
        var start = 0, offset = 0, word = ""
        func flush() {
            if !word.isEmpty { result.append(SpokenToken(range: TextSpan(start: start, end: offset), spoken: word)) }
            word = ""
        }
        for character in text {
            if character.isWhitespace {
                flush()
            } else {
                if word.isEmpty { start = offset }
                word.append(character)
            }
            offset += character.utf16.count
        }
        flush()
        return result
    }

    /// "KAPITEL" would be spelled out. Short words and those without vowels are probably abbreviations.
    private static func withoutCapitals(_ word: String) -> String {
        let letters = word.filter(\.isLetter)
        guard letters.count >= 4, letters.allSatisfy(\.isUppercase), letters.contains(where: "AEIOUÄÖÜ".contains)
        else { return word }
        return word.lowercased().prefix { !$0.isLetter } + word.drop { !$0.isLetter }.prefix(1)
            + word.drop { !$0.isLetter }.dropFirst().lowercased()
    }
}

enum GermanSpelling {
    /// Before 1996 "ß" was also written after short vowels ("gewiß", "Haß"), which would be read as long ones.
    /// These are the short ones: "Fuß", "groß", "Spaß", "Gefäß", "ließ", and "heiß" must stay. Before a vowel
    /// ("Muße", "müßig") it is always long.
    private static let short = try? NSRegularExpression(
        pattern: "(?:"
            + [
                "\\bdaß", "(?<!s)paß", "(?:l|f|h|n|bl)aß", "(?:l|h|gr|n|p|bl)äß", "[gf]äßch", "(?<!i)eß", "(?<!e)iß",
                "(?:m|w|fl|schl|k|n|sch|g|dr)uß", "ruß(?=l)", "(?:m|k|fl|w|schl)üß", "(?:schl|g|gen)oß", "\\broß\\b",
            ].joined(separator: "|") + ")(?![aeiouäöü])", options: .caseInsensitive)

    static func respelled(_ word: String) -> String {
        var result = word
        if result.contains("ß"), let short {
            let matches = short.matches(in: word, range: NSRange(location: 0, length: word.utf16.count))
            for match in matches.reversed() {
                guard let range = Range(match.range, in: result) else { continue }
                result.replaceSubrange(range, with: result[range].replacing("ß", with: "ss"))
            }
        }
        // The voices say "ker" for "quer".
        return result.replacing("quer", with: "kwer").replacing("Quer", with: "Kwer")
    }
}

/// A word without the punctuation around it.
private struct Core {
    var before = ""
    var text: String
    var after = ""

    init(_ word: String) {
        let opening: Set<Character> = [
            "„", "“", "”", "»", "«", "‚", "‘", "›", "‹", "\"", "'", "(", "[", "–", "—", "-", "…",
        ]
        let closing: Set<Character> = opening.union([".", ",", ";", ":", "!", "?", ")", "]", "’"])
        var rest = Substring(word)
        while let first = rest.first, opening.contains(first) { before.append(rest.removeFirst()) }
        while let last = rest.last, closing.contains(last) { after.insert(rest.removeLast(), at: after.startIndex) }
        text = String(rest)
    }
    func with(_ spoken: String) -> String { before + spoken + after }
    /// For a word whose own dot is not the end of the sentence.
    func droppingDot(_ spoken: String) -> String {
        before + spoken + (after.hasPrefix(".") ? after.dropFirst() : after[...])
    }
}

private struct GermanSpokenForm {
    let words: [SpokenToken]

    func tokens() -> [SpokenToken] {
        var result: [SpokenToken] = []
        var i = 0
        while i < words.count {
            let (spoken, count) = phrase(at: i) ?? (words[i].spoken, 1)
            let range = TextSpan(start: words[i].range.start, end: words[i + count - 1].range.end)
            result.append(SpokenToken(range: range, spoken: spoken))
            i += count
        }
        return result
    }

    private func word(_ i: Int) -> String? { words.indices.contains(i) ? words[i].spoken : nil }

    private func phrase(at i: Int) -> (String, Int)? {
        abbreviation(at: i) ?? roman(at: i) ?? number(at: i) ?? symbol(at: i)
    }

    // MARK: Abbreviations

    private static let phrases: [([String], String)] = [
        (["z.", "b."], "zum Beispiel"), (["d.", "h."], "das heißt"), (["u.", "a."], "unter anderem"),
        (["z.", "t."], "zum Teil"), (["u.", "u."], "unter Umständen"), (["o.", "ä."], "oder Ähnliches"),
        (["i.", "d.", "r."], "in der Regel"), (["s.", "o."], "siehe oben"), (["s.", "u."], "siehe unten"),
        (["v.", "chr."], "vor Christus"), (["n.", "chr."], "nach Christus"), (["m.", "e."], "meines Erachtens"),
        (["u.", "s.", "w."], "und so weiter"), (["i.", "a."], "im Allgemeinen"), (["v.", "a."], "vor allem"),
    ]
    private static let single: [String: String] = [
        "dr.": "Doktor", "prof.": "Professor", "nr.": "Nummer", "st.": "Sankt", "str.": "Straße", "hr.": "Herr",
        "hrn.": "Herrn", "fr.": "Frau", "frl.": "Fräulein", "bzw.": "beziehungsweise", "usw.": "und so weiter",
        "usf.": "und so fort", "etc.": "et cetera", "ca.": "circa", "evtl.": "eventuell", "ggf.": "gegebenenfalls",
        "vgl.": "vergleiche", "sog.": "sogenannte", "mio.": "Millionen", "mrd.": "Milliarden",
        "jh.": "Jahrhundert", "jhdt.": "Jahrhundert", "kap.": "Kapitel", "bd.": "Band", "abb.": "Abbildung",
        "tel.": "Telefon", "std.": "Stunden", "inkl.": "inklusive", "exkl.": "exklusive", "geb.": "geboren",
        "gest.": "gestorben", "bspw.": "beispielsweise", "allg.": "allgemein", "hl.": "heilige",
        "hrsg.": "herausgegeben",
        "ing.": "Ingenieur", "dipl.": "Diplom", "zzgl.": "zuzüglich", "mind.": "mindestens", "insb.": "insbesondere",
    ]

    private func abbreviation(at i: Int) -> (String, Int)? {
        let first = Core(words[i].spoken)
        for (parts, spoken) in Self.phrases {
            // Written with spaces …
            var match = parts.count > 1
            for (n, part) in parts.enumerated() where match {
                guard let word = word(i + n) else { return joined(first, at: i) }
                let core = Core(word)
                match = (core.text + (core.after.hasPrefix(".") ? "." : "")).lowercased() == part
            }
            if match, let last = word(i + parts.count - 1).map(Core.init) {
                return (first.before + spoken + rest(last, at: i + parts.count - 1), parts.count)
            }
        }
        return joined(first, at: i)
    }

    /// "z.B." and everything that is a single word.
    private func joined(_ core: Core, at i: Int) -> (String, Int)? {
        guard core.after.hasPrefix(".") else { return nil }
        let key = core.text.lowercased() + "."
        for (parts, spoken) in Self.phrases where parts.joined() == key {
            return (core.before + spoken + rest(core, at: i), 1)
        }
        if let spoken = Self.single[key] { return (core.before + spoken + rest(core, at: i), 1) }
        if key == "s.", let next = word(i + 1), next.first?.isNumber == true { return (core.before + "Seite", 1) }
        if key.count > 5, key.hasSuffix("str.") { return (core.before + core.text + "aße" + rest(core, at: i), 1) }
        return nil
    }

    /// Punctuation after an abbreviation. Its dot counts only at the end of the sentence.
    private func rest(_ core: Core, at i: Int) -> String {
        guard core.after.hasPrefix(".") else { return core.after }
        return i == words.count - 1 ? core.after : String(core.after.dropFirst())
    }

    // MARK: Roman numerals

    private static let counted: Set<String> = [
        "kapitel", "band", "teil", "buch", "akt", "szene", "abschnitt", "aufzug", "auftritt", "gesang", "artikel",
    ]

    private func roman(at i: Int) -> (String, Int)? {
        let core = Core(words[i].spoken)
        guard let value = Self.romanValue(core.text) else { return nil }
        let previous = word(i - 1)
        let hasDot = core.after.hasPrefix(".")
        if words.count == 1 || previous.map({ Self.counted.contains($0.lowercased()) }) == true {
            return (core.with(German.cardinal(value)), 1)
        }
        guard let previous, previous.first?.isUppercase == true, previous.last?.isLetter == true else { return nil }
        if hasDot {
            // "Ludwig XIV." is a name. One letter at the end of a sentence may be an initial, but hardly after a name.
            let preposition = word(i - 2)?.lowercased() ?? ""
            let article =
                switch preposition {
                case "von", "mit", "unter", "bei", "zu", "nach", "seit", "aus": "dem"
                case "für", "gegen", "durch", "ohne", "um", "über", "an": "den"
                // "das Schloss Ludwigs XIV.", but not "Pius IX."
                default: previous.hasSuffix("s") && !previous.hasSuffix("us") && i > 1 ? "des" : "der"
                }
            let ending = article == "der" ? "e" : "en"
            let spoken = "\(article) \(German.ordinalStem(value).capitalizedFirst)\(ending)"
            return (core.before + spoken + rest(core, at: i), 1)
        }
        // Without a dot only what cannot be a word or an initial.
        guard core.text.count > 1 else { return nil }
        return (core.with(German.cardinal(value)), 1)
    }

    private static func romanValue(_ text: String) -> Int? {
        guard !text.isEmpty, text.allSatisfy({ "IVXL".contains($0) }) else { return nil }
        let values: [Character: Int] = ["I": 1, "V": 5, "X": 10, "L": 50]
        let digits = text.compactMap { values[$0] }
        var total = 0
        for (n, digit) in digits.enumerated() {
            total += n + 1 < digits.count && digits[n + 1] > digit ? -digit : digit
        }
        var rest = total, canonical = ""
        for (value, symbol) in [(50, "L"), (40, "XL"), (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")] {
            while rest >= value {
                canonical += symbol
                rest -= value
            }
        }
        return canonical == text ? total : nil
    }

    // MARK: Numbers

    private static let units: [String: String] = [
        "km": "Kilometer", "m": "Meter", "cm": "Zentimeter", "mm": "Millimeter", "kg": "Kilogramm", "g": "Gramm",
        "mg": "Milligramm", "l": "Liter", "ml": "Milliliter", "km/h": "Kilometer pro Stunde", "°": "Grad",
        "°C": "Grad Celsius", "%": "Prozent", "‰": "Promille", "€": "Euro", "$": "Dollar", "£": "Pfund",
        "qm": "Quadratmeter", "m²": "Quadratmeter", "km²": "Quadratkilometer", "h": "Stunden", "min": "Minuten",
        "s": "Sekunden", "kW": "Kilowatt", "PS": "P S", "MB": "Megabyte", "GB": "Gigabyte", "ha": "Hektar",
    ]
    private static let months = [
        "Januar", "Februar", "März", "April", "Mai", "Juni", "Juli", "August", "September", "Oktober", "November",
        "Dezember",
    ]

    private func number(at i: Int) -> (String, Int)? {
        let core = Core(words[i].spoken)
        for symbol in ["§§", "§", "€", "$", "£"] where core.text.hasPrefix(symbol) && core.text.count > symbol.count {
            // "€20" is read as "20 €".
            let rest = String(core.text.dropFirst(symbol.count))
            guard let value = plain(rest) else { return nil }
            return (core.with(symbol.hasPrefix("§") ? "Paragraf \(value)" : "\(value) \(Self.units[symbol] ?? "")"), 1)
        }
        guard core.text.first?.isNumber == true else { return nil }
        let next = word(i + 1).map(Core.init)

        if let time = time(core, next: next) { return time }
        if let date = date(core, at: i) { return date }
        if core.after.hasPrefix("."), core.text.count <= 3, let value = Int(core.text), i + 1 < words.count {
            // Not the last word, so the dot makes it an ordinal.
            let isDate = next.map { Self.months.contains($0.text) } == true
            return (core.droppingDot(German.ordinalStem(value) + ordinalEnding(at: i, isDate: isDate)), 1)
        }
        // "20%", "5km", "1920er", "3-mal"
        let digits = core.text.prefix { $0.isNumber || $0 == "." || $0 == "," }
        let suffix = String(core.text.dropFirst(digits.count))
        if !suffix.isEmpty {
            if let range = range(core.text) { return (core.with(range), 1) }
            guard let value = plain(String(digits)) else { return nil }
            if let unit = Self.units[suffix] { return (core.with("\(value) \(unit)"), 1) }
            if ["er", "ern", "mal", "fach", "te", "ten", "ter", "jährig", "jährige", "jährigen", "jähriger"].contains(
                suffix)
            {
                return (core.with(value + suffix), 1)
            }
            if suffix.first == "-", suffix.dropFirst().allSatisfy(\.isLetter) {
                return (core.with(value + suffix), 1)
            }
            return nil
        }

        // "12,50 Euro": twelve euros fifty.
        if core.after.isEmpty, let next, ["€", "Euro", "Mark", "Dollar", "$"].contains(next.text) {
            let parts = core.text.split(separator: ",")
            let currency = Self.units[next.text] ?? next.text
            if parts.count == 2, parts[1].count == 2, let whole = plain(String(parts[0])), let cents = Int(parts[1]) {
                let tail = cents == 0 ? "" : " " + German.cardinal(cents)
                return ("\(core.before)\(whole == "eins" ? "ein" : whole) \(currency)\(tail)\(next.after)", 2)
            }
        }
        guard var spoken = plain(core.text) else { return nil }
        if core.after.isEmpty, let next {
            if let unit = Self.units[next.text] {
                if spoken == "eins" { spoken = "ein" }
                return ("\(core.before)\(spoken) \(unit)\(next.after)", 2)
            }
            if spoken == "eins", next.text.first?.isLetter == true, next.text != "und" { spoken = "ein" }
        }
        return (core.with(spoken), 1)
    }

    /// "14:35 Uhr", "9.05 Uhr", "14:35"
    private func time(_ core: Core, next: Core?) -> (String, Int)? {
        let isClock = next?.text == "Uhr" && core.after.isEmpty
        let separator: Character = core.text.contains(":") ? ":" : "."
        let parts = core.text.split(separator: separator, omittingEmptySubsequences: false)
        guard let hour = Int(parts[0]), hour <= 24 else { return nil }
        if parts.count == 1 {
            guard isClock else { return nil }
            return (core.before + (hour == 1 ? "ein" : German.cardinal(hour)), 1)
        }
        guard parts.count == 2, parts[1].count == 2, let minute = Int(parts[1]), minute < 60,
            isClock || separator == ":"
        else { return nil }
        let spoken =
            "\(hour == 1 ? "ein" : German.cardinal(hour)) Uhr" + (minute == 0 ? "" : " \(German.cardinal(minute))")
        return isClock ? (core.before + spoken + (next?.after ?? ""), 2) : (core.with(spoken), 1)
    }

    /// "3.4.1912"
    private func date(_ core: Core, at i: Int) -> (String, Int)? {
        let parts = core.text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, let day = Int(parts[0]), let month = Int(parts[1]), (1...31).contains(day),
            (1...12).contains(month), parts[1].count <= 2,
            parts[2].count == 4 || parts[2].count == 2 || parts[2].isEmpty
        else { return nil }
        let year = parts[2].isEmpty ? "" : " " + (Int(parts[2]).map(German.year) ?? "")
        let ending = ordinalEnding(at: i, isDate: true)
        return (core.with("\(German.ordinalStem(day))\(ending) \(Self.months[month - 1])\(year)"), 1)
    }

    /// "am dritten März", "der dritte März", "Dritter März"
    private func ordinalEnding(at i: Int, isDate: Bool) -> String {
        guard let previous = word(i - 1)?.lowercased() else { return isDate ? "er" : "e" }
        if ["der", "die", "das", "eine"].contains(previous) { return "e" }
        if ["ein", "kein", "sein", "ihr", "mein"].contains(previous) { return "er" }
        if [
            "am", "im", "vom", "zum", "beim", "dem", "den", "des", "einem", "einen", "einer", "zur", "bis", "ab",
            "seit",
        ]
        .contains(previous) {
            return "en"
        }
        return isDate && previous.last?.isLetter == true && previous.last != "," ? "en" : "e"
    }

    /// "1914–1918", "10-12"
    private func range(_ text: String) -> String? {
        let parts = text.split(whereSeparator: { "–-—".contains($0) }).map(String.init)
        guard parts.count == 2, let from = plain(parts[0]), let to = plain(parts[1]) else { return nil }
        return "\(from) bis \(to)"
    }

    private func symbol(at i: Int) -> (String, Int)? {
        let core = Core(words[i].spoken)
        let spoken: String? =
            switch core.text {
            case "&", "+": "und"
            case "§": "Paragraf"
            case "§§": "Paragrafen"
            case "=": "gleich"
            case "%": "Prozent"
            case "€": "Euro"
            case "½": "einhalb"
            case "¼": "ein Viertel"
            case "¾": "drei Viertel"
            default: nil
            }
        return spoken.map { (core.with($0), 1) }
    }

    /// "1888", "3.500", "12,5", "007"
    private func plain(_ text: String) -> String? {
        let parts = text.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        guard parts.count <= 2, let first = parts.first, !first.isEmpty else { return nil }
        var whole = first
        if whole.contains(".") {
            let groups = whole.split(separator: ".", omittingEmptySubsequences: false)
            guard groups.dropFirst().allSatisfy({ $0.count == 3 }), groups[0].count <= 3 else { return nil }
            whole = groups.joined()
        }
        guard whole.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        func digits(_ text: String) -> String {
            text.compactMap(\.wholeNumberValue).map(German.cardinal).joined(separator: " ")
        }
        var spoken: String
        if whole.count > 1 && whole.hasPrefix("0") || whole.count > 12 {
            spoken = digits(whole)
        } else {
            guard let value = Int(whole) else { return nil }
            spoken = first.contains(".") ? German.cardinal(value) : German.year(value)
        }
        if parts.count == 2 {
            guard !parts[1].isEmpty, parts[1].allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            spoken += " Komma " + digits(parts[1])
        }
        return spoken
    }
}

enum German {
    private static let small = [
        "null", "eins", "zwei", "drei", "vier", "fünf", "sechs", "sieben", "acht", "neun", "zehn", "elf", "zwölf",
        "dreizehn", "vierzehn", "fünfzehn", "sechzehn", "siebzehn", "achtzehn", "neunzehn",
    ]
    private static let tens = [
        "", "", "zwanzig", "dreißig", "vierzig", "fünfzig", "sechzig", "siebzig", "achtzig", "neunzig",
    ]

    static func cardinal(_ value: Int) -> String {
        switch value {
        case ..<20: return small[max(0, value)]
        case ..<100:
            let unit = value % 10
            return (unit == 0 ? "" : (unit == 1 ? "ein" : small[unit]) + "und") + tens[value / 10]
        case ..<1000: return joined(value, 100, "hundert")
        case ..<1_000_000: return joined(value, 1000, "tausend")
        case ..<1_000_000_000: return large(value, 1_000_000, "Million", "Millionen")
        default: return large(value, 1_000_000_000, "Milliarde", "Milliarden")
        }
    }

    /// 1100...1999 are read in hundreds, as years are.
    static func year(_ value: Int) -> String {
        guard (1100...1999).contains(value) else { return cardinal(value) }
        return small[value / 100] + "hundert" + (value % 100 == 0 ? "" : cardinal(value % 100))
    }

    /// Without its ending: "dritt", "einundzwanzigst".
    static func ordinalStem(_ value: Int) -> String {
        let rest = value % 100
        guard (1..<20).contains(rest) else { return cardinal(value) + "st" }
        let stem =
            switch rest {
            case 1: "erst"
            case 3: "dritt"
            case 7: "siebt"
            case 8: "acht"
            default: small[rest] + "t"
            }
        return value > 100 ? cardinal(value - rest) + stem : stem
    }

    private static func joined(_ value: Int, _ size: Int, _ name: String) -> String {
        let count = value / size, rest = value % size
        let head = count == 1 ? "ein" : cardinal(count).replacingSuffix("eins", "ein")
        return head + name + (rest == 0 ? "" : cardinal(rest))
    }

    private static func large(_ value: Int, _ size: Int, _ one: String, _ many: String) -> String {
        let count = value / size, rest = value % size
        let head = count == 1 ? "eine \(one)" : "\(cardinal(count).replacingSuffix("eins", "eine")) \(many)"
        return head + (rest == 0 ? "" : " " + cardinal(rest))
    }
}

extension String {
    fileprivate func replacingSuffix(_ suffix: String, _ new: String) -> String {
        hasSuffix(suffix) ? dropLast(suffix.count) + new : self
    }
    fileprivate var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
