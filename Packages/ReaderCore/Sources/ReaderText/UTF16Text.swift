import Foundation
import ReaderModels

/// Classification of UTF-16 code units. Surrogates belong to no class.
enum Unit {
    static let softHyphen: UInt16 = 0xAD

    static func isNewline(_ u: UInt16) -> Bool {
        (0x0A...0x0D).contains(u) || u == 0x85 || u == 0x2028 || u == 0x2029
    }

    static func isSpace(_ u: UInt16) -> Bool {
        switch u {
        case 0x20, 0x09...0x0D, 0x85, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000: true
        default: false
        }
    }

    /// Invisible characters that are never displayed or spoken.
    static func isInvisible(_ u: UInt16) -> Bool {
        u == softHyphen || u == 0x200B || u == 0x2060 || u == 0xFEFF
    }

    static func isQuote(_ u: UInt16) -> Bool {
        switch u {
        case 0x22, 0x27, 0xAB, 0xBB, 0x2018...0x201F, 0x2039, 0x203A, 0x300C...0x300F: true
        default: false
        }
    }

    static func isOpenBracket(_ u: UInt16) -> Bool { u == 0x28 || u == 0x5B || u == 0x7B }
    static func isCloseBracket(_ u: UInt16) -> Bool { u == 0x29 || u == 0x5D || u == 0x7D }
    static func isDigit(_ u: UInt16) -> Bool { (0x30...0x39).contains(u) }
    static func isDash(_ u: UInt16) -> Bool { (0x2012...0x2015).contains(u) }
    static func isHyphen(_ u: UInt16) -> Bool { u == 0x2D || u == 0x2010 }
    static let period: UInt16 = 0x2E
    static let ellipsis: UInt16 = 0x2026

    static func isTerminator(_ u: UInt16) -> Bool { u == period || u == 0x21 || u == 0x3F || u == ellipsis }

    static func isLetter(_ u: UInt16) -> Bool {
        if u < 0x80 { return (0x41...0x5A).contains(u) || (0x61...0x7A).contains(u) }
        guard let scalar = Unicode.Scalar(u) else { return false }
        return scalar.properties.isAlphabetic
    }

    /// Letters, digits and combining marks.
    static func isWord(_ u: UInt16) -> Bool {
        if u < 0x80 { return isDigit(u) || isLetter(u) }
        guard let scalar = Unicode.Scalar(u) else { return false }
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .decimalNumber, .letterNumber, .otherNumber: return true
        default: return scalar.properties.isAlphabetic
        }
    }

    static func isUppercase(_ u: UInt16) -> Bool {
        if u < 0x80 { return (0x41...0x5A).contains(u) }
        return Unicode.Scalar(u)?.properties.isUppercase ?? false
    }

    static func isLowercase(_ u: UInt16) -> Bool {
        if u < 0x80 { return (0x61...0x7A).contains(u) }
        return Unicode.Scalar(u)?.properties.isLowercase ?? false
    }

    static func isLowSurrogate(_ u: UInt16) -> Bool { (0xDC00...0xDFFF).contains(u) }
}

extension Array where Element == UInt16 {
    func string(_ range: Range<Int>) -> String { String(decoding: self[range], as: UTF16.self) }
}

/// Part of a block's text with the silent ranges taken out. `origin[i]` is where `units[i]` came from.
struct AudibleText {
    var units: [UInt16] = []
    var origin: [Int] = []

    init(block: TextBlock, range: TextSpan? = nil, dropInvisible: Bool) {
        let source = Array(block.text.utf16)
        let start = Swift.min(Swift.max(range?.start ?? 0, 0), source.count)
        let end = Swift.min(Swift.max(range?.end ?? source.count, start), source.count)
        let silent = block.silentRanges.filter { $0.length > 0 }.sorted { $0.start < $1.start }
        units.reserveCapacity(end - start)
        origin.reserveCapacity(end - start)
        var next = 0
        var silentUntil = 0
        for i in start..<end {
            while next < silent.count, silent[next].start <= i {
                silentUntil = Swift.max(silentUntil, silent[next].end)
                next += 1
            }
            if i < silentUntil || (dropInvisible && Unit.isInvisible(source[i])) { continue }
            units.append(source[i])
            origin.append(i)
        }
    }

    /// The original range behind a non-empty range of `units`.
    func original(_ range: Range<Int>) -> TextSpan {
        guard let first = range.first, let last = range.last, last < origin.count else {
            return TextSpan(start: 0, end: 0)
        }
        return TextSpan(start: origin[first], end: origin[last] + 1)
    }
}

/// Lowercased primary subtag of a language tag: "de-AT" → "de".
func primaryLanguage(_ tag: String) -> String {
    tag.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map { $0.lowercased() } ?? ""
}
