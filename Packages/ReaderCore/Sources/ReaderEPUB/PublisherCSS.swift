import Foundation

/// Makes publisher font sizes follow the reader's text size setting.
enum PublisherCSS {
    /// Turns absolute font sizes (px, pt, keywords …) into `rem`. Everything else stays as it is.
    static func scalable(_ css: String) -> String {
        var result = ""
        var rest = css[...]
        while let match = rest.firstMatch(of: /(?i)(font(?:-size)?)\s*:\s*([^;{}]*)/) {
            result += rest[..<match.2.startIndex]
            result += value(String(match.2), isSize: match.1.count > 4)
            rest = rest[match.range.upperBound...]
        }
        return result + rest
    }

    private static func value(_ value: String, isSize: Bool) -> String {
        if let match = value.firstMatch(of: /(?i)(?:^|\s)(\d*\.?\d+)(px|pt|pc|cm|mm|in)\b/),
            let number = Double(match.1), let unit = pixels[match.2.lowercased()]
        {
            return value.replacingCharacters(in: match.1.startIndex..<match.2.endIndex, with: rem(number * unit / 16))
        }
        guard isSize, let match = value.firstMatch(of: /^[a-zA-Z-]+/), let size = keywords[match.0.lowercased()]
        else { return value }
        return value.replacingCharacters(in: match.range, with: rem(size))
    }

    private static func rem(_ value: Double) -> String {
        String(format: "%.4grem", locale: Locale(identifier: "en_US_POSIX"), value)
    }
    private static let pixels = ["px": 1, "pt": 4.0 / 3, "pc": 16, "cm": 96 / 2.54, "mm": 9.6 / 2.54, "in": 96]
    private static let keywords = [
        "xx-small": 0.5625, "x-small": 0.625, "small": 0.8125, "medium": 1, "large": 1.125, "x-large": 1.5,
        "xx-large": 2,
    ]
}
