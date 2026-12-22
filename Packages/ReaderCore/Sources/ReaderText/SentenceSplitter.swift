import Foundation
import ReaderModels

/// Splits block text into sentences. Ranges are UTF-16, ascending, and exclude surrounding whitespace.
public struct SentenceSplitter: Sendable {
    public let language: String
    public init(language: String) { self.language = language }

    public func sentences(in text: String) -> [TextRange] {
        // STUB: replaced by the real implementation.
        text.isEmpty ? [] : [TextRange(start: 0, end: text.utf16.count)]
    }
}
