import Foundation
import ReaderModels

public struct SearchHit: Hashable, Sendable, Identifiable {
    public let locator: Locator
    public let range: TextSpan
    public let snippet: String
    /// Where the match is inside `snippet`, in UTF-16.
    public let snippetMatch: TextSpan
    public var id: String { "\(locator.spineIndex)-\(locator.blockIndex)-\(range.start)-\(range.end)" }
}

/// Forgiving full-text search. Text and query are folded to plain lowercase letters; every folded unit
/// remembers the original range it came from. Umlauts keep a code of their own so that they can match both
/// "u" and "ue".
public struct TextSearch: Sendable {
    private static let contextLength = 40
    private let pattern: [UInt16]

    public init(query: String) {
        var units = FoldedText(Array(query.utf16)).units
        while units.last == 0x20 { units.removeLast() }
        if units.first == 0x20 { units.removeFirst() }
        pattern = units
    }

    public func hits(in chapter: ChapterText, limit: Int) -> [SearchHit] {
        guard !pattern.isEmpty, limit > 0 else { return [] }
        var hits: [SearchHit] = []
        for block in chapter.blocks {
            let units = Array(block.text.utf16)
            for range in ranges(in: units, limit: limit - hits.count) {
                let (snippet, match) = Self.snippet(for: range, in: units)
                hits.append(
                    SearchHit(
                        locator: Locator(
                            spineIndex: chapter.spineIndex, blockIndex: block.index, offset: range.start),
                        range: range, snippet: snippet, snippetMatch: match))
            }
            if hits.count >= limit { break }
        }
        return hits
    }

    public func ranges(in text: String) -> [TextSpan] { ranges(in: Array(text.utf16), limit: .max) }

    private func ranges(in units: [UInt16], limit: Int) -> [TextSpan] {
        guard let first = pattern.first, !units.isEmpty else { return [] }
        let text = FoldedText(units)
        var result: [TextSpan] = []
        text.units.withUnsafeBufferPointer { folded in
            pattern.withUnsafeBufferPointer { pattern in
                let firstBase = Folding.base(of: first)
                var i = 0
                while i < folded.count, result.count < limit {
                    let unit = folded[i]
                    guard unit == firstBase || Folding.base(of: unit) == firstBase,
                        let end = Self.match(pattern, 0, folded, i)
                    else {
                        i += 1
                        continue
                    }
                    let range = TextSpan(start: Int(text.starts[i]), end: Int(text.ends[end - 1]))
                    // Two hits inside one "ß" or "…" are the same hit.
                    if range.start >= result.last?.end ?? 0 { result.append(range) }
                    i = end
                }
            }
        }
        return result
    }

    /// End of a match of `pattern[p...]` at `text[t...]`, or nil.
    private static func match(
        _ pattern: UnsafeBufferPointer<UInt16>, _ patternStart: Int, _ text: UnsafeBufferPointer<UInt16>,
        _ textStart: Int
    ) -> Int? {
        var (p, t) = (patternStart, textStart)
        while p < pattern.count {
            guard t < text.count else { return nil }
            let (wanted, unit) = (pattern[p], text[t])
            let wantedBase = Folding.base(of: wanted)
            guard wantedBase == Folding.base(of: unit) else { return nil }
            // "ue" in the query for "ü" in the text, and the other way round.
            if unit != wantedBase, wanted == wantedBase, p + 1 < pattern.count, pattern[p + 1] == Folding.e,
                let end = match(pattern, p + 2, text, t + 1)
            {
                return end
            }
            if wanted != wantedBase, unit == wantedBase, t + 1 < text.count, text[t + 1] == Folding.e,
                let end = match(pattern, p + 1, text, t + 2)
            {
                return end
            }
            p += 1
            t += 1
        }
        return t
    }

    private static func snippet(for range: TextSpan, in units: [UInt16]) -> (String, TextSpan) {
        var start = max(0, range.start - contextLength)
        if start > 0, !Unit.isSpace(units[start - 1]) {
            // Move to the next word, unless the match sits in one very long word.
            if let space = units[start..<range.start].firstIndex(where: Unit.isSpace) { start = space }
        }
        while start < range.start, Unit.isSpace(units[start]) { start += 1 }
        if start > 0, Unit.isLowSurrogate(units[start]) { start -= 1 }

        var end = min(units.count, range.end + contextLength)
        if end < units.count, !Unit.isSpace(units[end]) {
            if let space = units[range.end..<end].lastIndex(where: Unit.isSpace) { end = space }
        }
        while end > range.end, Unit.isSpace(units[end - 1]) { end -= 1 }
        if end < units.count, Unit.isLowSurrogate(units[end]) { end += 1 }

        let prefix: [UInt16] = start > 0 ? [Unit.ellipsis] : []
        let suffix: [UInt16] = end < units.count ? [Unit.ellipsis] : []
        let body = units[start..<end].map { Unit.isNewline($0) ? 0x20 : $0 }
        let shift = prefix.count - start
        let match = TextSpan(start: range.start + shift, end: range.end + shift)
        return (String(decoding: prefix + body + suffix, as: UTF16.self), match)
    }
}

/// Text reduced for comparison, with the original range of every unit.
private struct FoldedText {
    var units: [UInt16] = []
    var starts: [Int32] = []
    var ends: [Int32] = []

    init(_ source: [UInt16]) {
        units.reserveCapacity(source.count + 16)
        starts.reserveCapacity(source.count + 16)
        ends.reserveCapacity(source.count + 16)
        let table = Folding.table
        for (i, unit) in source.enumerated() {
            let folded = Int(unit) < table.count ? table[Int(unit)] : Folding.highUnit(unit)
            let (start, end) = (Int32(i), Int32(i + 1))
            switch folded {
            case Folding.ignored:
                continue
            case Folding.mark:
                guard let last = units.last else { continue }
                ends[ends.count - 1] = end
                // Decomposed umlaut.
                if unit == 0x308, let umlaut = Folding.umlaut(of: last) { units[units.count - 1] = umlaut }
            case Folding.expands:
                for part in Folding.expansions[unit] ?? [] { append(part, start, end) }
            case 0x20 where units.last == 0x20:
                ends[ends.count - 1] = end
            default:
                append(folded, start, end)
            }
        }
    }

    private mutating func append(_ unit: UInt16, _ start: Int32, _ end: Int32) {
        units.append(unit)
        starts.append(start)
        ends.append(end)
    }
}

private enum Folding {
    // Results with a special meaning, taken from the private use area.
    static let ignored: UInt16 = 0xE000
    static let mark: UInt16 = 0xE001
    static let expands: UInt16 = 0xE002
    static let umlautA: UInt16 = 0xE003
    static let umlautO: UInt16 = 0xE004
    static let umlautU: UInt16 = 0xE005
    static let e: UInt16 = 0x65

    static let expansions: [UInt16: [UInt16]] = [
        0xDF: "ss", 0x1E9E: "ss", 0xC6: "ae", 0xE6: "ae", 0x152: "oe", 0x153: "oe", 0x2026: "...",
        0xFB00: "ff", 0xFB01: "fi", 0xFB02: "fl", 0xFB03: "ffi", 0xFB04: "ffl", 0xFB05: "st", 0xFB06: "st",
    ].mapValues { (value: String) in Array(value.utf16) }

    @inline(__always)
    static func base(of unit: UInt16) -> UInt16 {
        switch unit {
        case umlautA: 0x61
        case umlautO: 0x6F
        case umlautU: 0x75
        default: unit
        }
    }

    static func umlaut(of unit: UInt16) -> UInt16? {
        switch unit {
        case 0x61: umlautA
        case 0x6F: umlautO
        case 0x75: umlautU
        default: nil
        }
    }

    /// Units beyond the table: CJK, surrogates, ligatures, variation selectors.
    static func highUnit(_ unit: UInt16) -> UInt16 {
        switch unit {
        case 0xE000...0xF8FF: 0xFFFD
        case 0xFB00...0xFB06: expands
        case 0xFE00...0xFE0F: mark
        case 0xFEFF: ignored
        default: unit
        }
    }

    /// One entry per unit up to the end of the punctuation and symbol blocks; built once.
    static let table: [UInt16] = (0..<0x3001).map { fold(UInt16($0)) }

    private static func fold(_ unit: UInt16) -> UInt16 {
        if Unit.isSpace(unit) { return 0x20 }
        if Unit.isInvisible(unit) || (0x200C...0x200F).contains(unit) { return ignored }
        if expansions[unit] != nil { return expands }
        switch unit {
        case 0xC4, 0xE4: return umlautA
        case 0xD6, 0xF6: return umlautO
        case 0xDC, 0xFC: return umlautU
        case 0xAB, 0xBB, 0x201C...0x201F, 0x2033: return 0x22
        case 0x60, 0xB4, 0x2B9, 0x2BC, 0x2018...0x201B, 0x2032, 0x2039, 0x203A: return 0x27
        case 0x2010...0x2015, 0x2212: return 0x2D
        case 0xD8, 0xF8: return 0x6F
        case 0x141, 0x142: return 0x6C
        case 0x110, 0x111: return 0x64
        case 0x131: return 0x69
        default: break
        }
        guard let scalar = Unicode.Scalar(unit) else { return unit }
        if scalar.properties.generalCategory == .nonspacingMark { return mark }
        if unit < 0x80 { return Unit.isUppercase(unit) ? unit + 0x20 : unit }
        // Base letter of the decomposition, lowercased.
        let decomposed = String(scalar).decomposedStringWithCanonicalMapping.unicodeScalars.first ?? scalar
        let lowered = decomposed.properties.lowercaseMapping.utf16
        return lowered.first ?? unit
    }
}
