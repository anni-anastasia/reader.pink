import CoreFoundation
import Foundation

/// Finds places where an overlong word can be broken. Works on UTF-16 units of the original text, which may
/// contain soft hyphens. Not Sendable (holds a CFLocale); create one per use.
struct Hyphenator {
    private static let minimumLetters = 4
    private let locale: CFLocale?
    private let isGerman: Bool

    init(language: String) {
        let primary = primaryLanguage(language)
        isGerman = primary == "de"
        locale = [language, primary].lazy
            .filter { !$0.isEmpty }
            .map { Locale(identifier: $0) as CFLocale }
            .first { CFStringIsHyphenationAvailableForLocale($0) }
    }

    /// Splits `range` into consecutive pieces of at most `limit` visible characters (not
    /// counting punctuation around the word) where that is possible.
    /// `addsHyphen` tells whether a piece needs a "-" that is not in the text.
    func pieces(
        of range: Range<Int>, in units: [UInt16], limit: Int
    ) -> [(range: Range<Int>, addsHyphen: Bool)] {
        guard range.count > limit else { return [(range, false)] }
        let letters = Self.visibleCharacters(of: range, in: units)
        guard let first = letters.firstIndex(where: \.isWord), let last = letters.lastIndex(where: \.isWord),
            last - first >= limit, let split = bestSplit(Array(letters[first...last]), units)
        else { return [(range, false)] }
        return pieces(of: range.lowerBound..<split.offset, in: units, limit: limit).enumeratedLast { piece, isLast in
            (piece.range, isLast ? split.addsHyphen : piece.addsHyphen)
        } + pieces(of: split.offset..<range.upperBound, in: units, limit: limit)
    }

    /// A visible character and its offset in the text.
    private struct Letter {
        var character: Character
        var offset: Int
        var isWord: Bool { character.isLetter || character.isNumber }
    }

    private static func visibleCharacters(of range: Range<Int>, in units: [UInt16]) -> [Letter] {
        var letters: [Letter] = []
        var offset = range.lowerBound
        for character in units.string(range) {
            let isInvisible = character.utf16.allSatisfy(Unit.isInvisible)
            if !isInvisible { letters.append(Letter(character: character, offset: offset)) }
            offset += character.utf16.count
        }
        return letters
    }

    private func bestSplit(
        _ letters: [Letter], _ units: [UInt16]
    ) -> (offset: Int, addsHyphen: Bool)? {
        // wordCount[i]: letters and digits before index i.
        var wordCount = [0]
        for letter in letters { wordCount.append((wordCount.last ?? 0) + (letter.isWord ? 1 : 0)) }
        let total = wordCount.last ?? 0
        let middle = Double(letters.count) / 2
        func isAllowed(_ i: Int) -> Bool {
            i > 0 && i < letters.count && wordCount[i] >= Self.minimumLetters
                && total - wordCount[i] >= Self.minimumLetters
        }
        func nearest(_ candidates: [Int], penalty: (Int) -> Double = { _ in 0 }) -> Int? {
            candidates.filter(isAllowed).min {
                abs(Double($0) - middle) + penalty($0) < abs(Double($1) - middle) + penalty($1)
            }
        }

        // 1. Hyphens, slashes and the like that are already there.
        let separators: Set<Character> = ["-", "\u{2010}", "\u{2011}", "–", "/", "_", "@", "."]
        let existing = letters.indices.filter { $0 > 0 && separators.contains(letters[$0 - 1].character) }
        if let split = nearest(existing) { return (letters[split].offset, false) }
        // Numbers and addresses must not get hyphens that change their meaning.
        let isPlainWord = letters.allSatisfy {
            $0.character.isLetter || ["-", "\u{2010}", "\u{2011}", "’", "'"].contains($0.character)
        }
        guard isPlainWord else { return nil }

        // 2. Soft hyphens set by the publisher.
        let soft = letters.indices.filter { $0 > 0 && units[letters[$0].offset - 1] == Unit.softHyphen }
        if let split = nearest(soft) { return (letters[split].offset, true) }

        // 3. The system's hyphenation patterns.
        let points = hyphenationPoints(letters.map(\.character))
        let word = letters.map(\.character)
        let split = nearest(points) { point in
            isGerman ? germanPenalty(word, at: point, points: points) : 0
        }
        if let split { return (letters[split].offset, true) }

        // 4. Between a vowel and a consonant near the middle, or simply in the middle.
        let vowels = Set("aeiouyäöüáéíóúàèìòùâêîôû")
        let open = letters.indices.filter { i in
            guard i > 0, i + 1 < word.count else { return false }
            let around = [word[i - 1], word[i], word[i + 1]].map { vowels.contains($0.lowercased().first ?? $0) }
            return around == [true, false, true]
        }
        guard let split = nearest(open) ?? nearest(Array(letters.indices)) else { return nil }
        return (letters[split].offset, true)
    }

    /// Steers German splits to the joints of compounds: "Geschwindigkeits-begrenzung", "fahrts-gesellschaft"
    /// rather than "Geschwindig-keitsbegrenzung", "fahrtsge-sellschaft". In characters of distance.
    private func germanPenalty(_ word: [Character], at point: Int, points: [Int]) -> Double {
        let previous = points.last { $0 < point } ?? 0
        let before = String(word[previous..<point]).lowercased()
        let after = String(word[point...].prefix(6)).lowercased()
        if ["ungs", "heits", "keits", "schafts", "tions", "täts"].contains(where: before.hasSuffix) { return -5 }
        if ["ge", "be", "ver", "er", "ent", "zer", "un"].contains(before) { return 4 }
        if ["heit", "keit", "schaft", "lich", "los", "sung", "rung", "tung", "gung"].contains(where: after.hasPrefix) {
            return 4
        }
        return before.count >= 3 && before.hasSuffix("s") ? -2 : 0
    }

    /// Ascending character indices where the system would break the word.
    private func hyphenationPoints(_ word: [Character]) -> [Int] {
        guard let locale else { return [] }
        let string = String(word) as CFString
        let length = CFStringGetLength(string)
        var characterIndex: [Int: Int] = [:]
        var offset = 0
        for (i, character) in word.enumerated() {
            characterIndex[offset] = i
            offset += character.utf16.count
        }
        var points: [Int] = []
        var before = length
        while before > 0 {
            let location = CFStringGetHyphenationLocationBeforeIndex(
                string, before, CFRange(location: 0, length: length), 0, locale, nil)
            guard location > 0, location < before else { break }
            if let index = characterIndex[location] { points.append(index) }
            before = location
        }
        return points.reversed()
    }
}

extension Array {
    fileprivate func enumeratedLast(_ transform: (Element, Bool) -> Element) -> [Element] {
        enumerated().map { transform($0.element, $0.offset == count - 1) }
    }
}
