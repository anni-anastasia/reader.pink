import Foundation
import ReaderText

enum SupertonicText {
    /// Longest chunk in Unicode scalars after `clean`. The model reads 128, including "<de>…</de>" and a final dot.
    static let limit = 116

    static func prompt(_ text: String, language: String) -> String {
        "<\(language)>\(ended(clean(text), with: "."))</\(language)>"
    }

    /// The spelling the model was trained on: decomposed letters and plain punctuation.
    static func clean(_ text: String) -> String {
        var result = ""
        for scalar in text.decomposedStringWithCompatibilityMapping.unicodeScalars {
            switch scalar {
            case "–", "—", "‑", "‐", "−": result += "-"
            case "„", "“", "”", "»", "«": result += "\""
            case "‚", "‘", "’", "›", "‹", "´", "`": result += "'"
            case "_", "[", "]", "|", "/", "#", "→", "←", "\\", "<", ">", "*", "~": result += " "
            case "ẞ": result += "ß"
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func ended(_ text: String, with mark: String) -> String {
        guard let last = text.last(where: { !"\"')}“”»«‘’›‹".contains($0) }) else { return text }
        return ".!?;:,-–—…".contains(last) ? text : text + mark
    }

    /// Groups words into chunks the model can read. Sentences stay whole if they fit; longer ones are cut at
    /// punctuation if possible, into chunks of similar length.
    static func chunks(_ words: [SpokenToken]) -> [[SpokenToken]] {
        let words = words.flatMap(split)
        let lengths = words.map { clean($0.spoken).unicodeScalars.count + 1 }
        let total = lengths.reduce(0, +)
        guard total > limit else { return words.isEmpty ? [] : [words] }
        let ideal = Double(total) / (Double(total) / Double(limit)).rounded(.up)

        // Cheapest way to cut before each word.
        var best = [(cost: Double, from: Int)](repeating: (.infinity, 0), count: words.count + 1)
        best[0].cost = 0
        for end in 1...words.count {
            var length = 0
            for start in stride(from: end - 1, through: 0, by: -1) {
                length += lengths[start]
                if length > limit { break }
                let uneven = abs(Double(length) - ideal) / ideal
                let cost =
                    best[start].cost + 1 + uneven * uneven * 2 + (end == words.count ? 0 : cut(words, before: end))
                if cost < best[end].cost { best[end] = (cost, start) }
            }
        }
        var result: [[SpokenToken]] = []
        var end = words.count
        while end > 0 {
            result.insert(Array(words[best[end].from..<end]), at: 0)
            end = best[end].from
        }
        return result
    }

    /// How much a pause before word `i` hurts.
    private static func cut(_ words: [SpokenToken], before i: Int) -> Double {
        let last = words[i - 1].spoken.last { !"\"'“”»«‘’›‹)".contains($0) } ?? " "
        if ".!?;:–—…".contains(last) || "–—".contains(words[i].spoken.first ?? " ") { return 0 }
        if last == "," { return 0.3 }
        return ["und", "oder", "aber", "and", "or", "but"].contains(words[i].spoken.lowercased()) ? 1.5 : 3
    }

    /// Web addresses and the like may be longer than a whole chunk.
    private static func split(_ word: SpokenToken) -> [SpokenToken] {
        guard clean(word.spoken).unicodeScalars.count >= limit else { return [word] }
        var rest = Substring(word.spoken)
        var parts: [SpokenToken] = []
        while !rest.isEmpty {
            // Even if every character decomposes into several scalars this stays below the limit.
            parts.append(SpokenToken(range: word.range, spoken: String(rest.prefix(30))))
            rest = rest.dropFirst(30)
        }
        return parts
    }
}

/// The model does not report when it says which word, so this is estimated: the time spent speaking is shared out by
/// word length, and pauses are matched with punctuation.
enum WordEstimate {
    /// Start of each word in seconds.
    static func starts(of words: [String], in samples: [Float], sampleRate: Double) -> [Double] {
        let duration = Double(samples.count) / sampleRate
        let speech = stretches(in: samples, sampleRate: sampleRate)
        guard let first = speech.first, let last = speech.last, !words.isEmpty else {
            return words.indices.map { duration * Double($0) / Double(max(1, words.count)) }
        }
        let weights = words.map(weight)
        var before: [Double] = [0]
        for weight in weights { before.append(before[before.count - 1] + weight) }

        // Fixed points: (weight spoken so far, time the last word ends, time the next one starts).
        var anchors: [(weight: Double, end: Double, start: Double)] = [(0, first.lowerBound, first.lowerBound)]
        let spoken = speech.reduce(0) { $0 + $1.upperBound - $1.lowerBound }
        let perWeight = spoken / max(before[words.count], 0.001)
        var word = 1
        var spokenBefore = 0.0
        for (stretch, next) in zip(speech, speech.dropFirst()) {
            spokenBefore += stretch.upperBound - stretch.lowerBound
            let candidates = (word..<max(word, words.count)).filter { endsInPause(words[$0 - 1]) }
            func distance(_ i: Int) -> Double { abs(before[i] * perWeight - spokenBefore) }
            guard let match = candidates.min(by: { distance($0) < distance($1) }), distance(match) < 0.6 else {
                continue
            }
            anchors.append((before[match], stretch.upperBound, next.lowerBound))
            word = match + 1
        }
        anchors.append((before[words.count], last.upperBound, last.upperBound))

        var segment = 0
        return words.indices.map { i in
            while segment + 2 < anchors.count, before[i] >= anchors[segment + 1].weight { segment += 1 }
            let from = anchors[segment], to = anchors[segment + 1]
            let fraction = (before[i] - from.weight) / max(to.weight - from.weight, 0.001)
            return from.start + fraction * (to.end - from.start)
        }
    }

    private static func endsInPause(_ word: String) -> Bool { word.last.map { !$0.isLetter && !$0.isNumber } ?? false }

    /// Vowel groups take most of the time.
    private static func weight(_ word: String) -> Double {
        var weight = 0.6, inVowel = false
        for character in word.lowercased() {
            let isVowel = "aeiouyäöüáéíóúàèìòùâêîôû".contains(character)
            if isVowel, !inVowel { weight += 1.6 } else if character.isLetter || character.isNumber { weight += 0.6 }
            inVowel = isVowel
        }
        return weight
    }

    /// Where there is sound, in seconds. Gaps under 90 ms belong to the word (stops like "t").
    static func stretches(in samples: [Float], sampleRate: Double) -> [Range<Double>] {
        let window = Int(sampleRate / 100)
        guard samples.count >= window else { return [] }
        let levels = stride(from: 0, to: samples.count - window + 1, by: window).map { start in
            sqrt(samples[start..<start + window].reduce(0) { $0 + $1 * $1 } / Float(window))
        }
        let threshold = max(0.0015, (levels.max() ?? 0) * 0.03)
        var result: [Range<Double>] = []
        for (i, level) in levels.enumerated() where level > threshold {
            let start = Double(i) / 100, end = Double(i + 1) / 100
            if let last = result.last, start - last.upperBound < 0.09 {
                result[result.count - 1] = last.lowerBound..<end
            } else {
                result.append(start..<end)
            }
        }
        // Clicks and breaths.
        return result.count > 1 ? result.filter { $0.upperBound - $0.lowerBound > 0.03 } : result
    }
}
