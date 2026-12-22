import Foundation
import ReaderModels

/// Text prepared for speech, with a way back to the original offsets.
public struct SpeakableText: Sendable {
    public var text: String

    /// A stretch of `text`. Replacements map as a whole, everything else unit by unit through `origin`.
    private struct Segment: Sendable {
        var start: Int
        var end: Int
        var source: Range<Int>
        var isReplacement: Bool
    }

    private let segments: [Segment]
    /// Original offset of every UTF-16 unit that is neither silent nor invisible.
    private let origin: [Int]
    private let fallback: Int

    /// Maps a UTF-16 range in `text` back to the range it came from in the original block text.
    public func originalRange(for spoken: TextSpan) -> TextSpan {
        guard let lastSegment = segments.last else { return TextSpan(start: fallback, end: fallback) }
        let start = min(max(spoken.start, 0), lastSegment.end)
        let end = min(max(spoken.end, start), lastSegment.end)
        if start == lastSegment.end {
            let last = originalUnits(at: start - 1).end
            return TextSpan(start: last, end: last)
        }
        let first = originalUnits(at: start)
        if start == end {
            return first.isReplacement
                ? TextSpan(start: first.start, end: first.end) : TextSpan(start: first.start, end: first.start)
        }
        return TextSpan(start: first.start, end: originalUnits(at: end - 1).end)
    }

    /// Takes `range` of the block, drops silent ranges, applies whole-word pronunciation rules.
    public init(block: TextBlock, range: TextSpan, rules: [PronunciationRule]) {
        // Soft hyphens go too: they would hide words from the rules and can trip up voices.
        let audible = AudibleText(block: block, range: range, dropInvisible: true)
        let units = audible.units.map { Unit.isNewline($0) ? 0x20 : $0 }

        var output: [UInt16] = []
        var segments: [Segment] = []
        func append(_ new: some Collection<UInt16>, from source: Range<Int>, isReplacement: Bool) {
            guard !new.isEmpty else { return }
            let start = output.count
            output.append(contentsOf: new)
            segments.append(
                Segment(start: start, end: output.count, source: source, isReplacement: isReplacement))
        }
        var position = 0
        for match in Self.matches(of: rules, in: units) {
            append(
                units[position..<match.range.lowerBound], from: position..<match.range.lowerBound,
                isReplacement: false)
            let replacement = match.replacement.utf16.map { Unit.isNewline($0) ? 0x20 : $0 }
            append(replacement, from: match.range, isReplacement: true)
            position = match.range.upperBound
        }
        append(units[position...], from: position..<units.count, isReplacement: false)

        text = String(decoding: output, as: UTF16.self)
        self.segments = segments
        origin = audible.origin
        fallback = range.start
    }

    private func originalUnits(at offset: Int) -> (start: Int, end: Int, isReplacement: Bool) {
        var low = 0
        var high = segments.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if segments[middle].start <= offset { low = middle } else { high = middle - 1 }
        }
        let segment = segments[low]
        if segment.isReplacement {
            return (origin[segment.source.lowerBound], origin[segment.source.upperBound - 1] + 1, true)
        }
        let source = origin[segment.source.lowerBound + offset - segment.start]
        return (source, source + 1, false)
    }

    /// Non-overlapping whole-word matches in text order. Longer rules claim their words first.
    private static func matches(
        of rules: [PronunciationRule], in units: [UInt16]
    ) -> [(range: Range<Int>, replacement: String)] {
        let candidates =
            rules
            .map { (word: $0.word.trimmingCharacters(in: .whitespacesAndNewlines), replacement: $0.replacement) }
            .filter { !$0.word.isEmpty }
            .enumerated()
            .sorted { ($1.element.word.utf16.count, $0.offset) < ($0.element.word.utf16.count, $1.offset) }
        guard !candidates.isEmpty, !units.isEmpty else { return [] }

        let text = units.string(0..<units.count) as NSString
        var claimed = [Bool](repeating: false, count: units.count)
        var result: [(range: Range<Int>, replacement: String)] = []
        for (_, rule) in candidates {
            var from = 0
            while from < units.count {
                // Not literal, so composed and decomposed umlauts are equal.
                let rest = NSRange(location: from, length: units.count - from)
                let found = text.range(of: rule.word, options: [], range: rest)
                guard found.location != NSNotFound, found.length > 0 else { break }
                let range = found.location..<(found.location + found.length)
                if isWholeWord(range, in: units), !claimed[range].contains(true) {
                    for i in range { claimed[i] = true }
                    result.append((range, rule.replacement))
                    from = range.upperBound
                } else {
                    from = range.lowerBound + 1
                }
            }
        }
        return result.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    private static func isWholeWord(_ range: Range<Int>, in units: [UInt16]) -> Bool {
        let (start, end) = (range.lowerBound, range.upperBound)
        if start > 0, Unit.isWord(units[start]), Unit.isWord(units[start - 1]) { return false }
        if end < units.count, Unit.isWord(units[end - 1]), Unit.isWord(units[end]) { return false }
        return true
    }
}
