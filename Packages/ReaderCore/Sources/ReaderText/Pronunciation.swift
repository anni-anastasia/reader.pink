import Foundation
import ReaderModels

/// Text prepared for speech, with a way back to the original offsets.
public struct SpeakableText: Sendable {
    public var text: String
    /// Maps a UTF-16 range in `text` back to the range it came from in the original block text.
    public func originalRange(for spoken: TextRange) -> TextRange { spoken }

    /// Takes `range` of the block, drops silent ranges, applies whole-word pronunciation rules.
    public init(block: TextBlock, range: TextRange, rules: [PronunciationRule]) {
        // STUB: replaced by the real implementation.
        let u = block.text as NSString
        text = u.substring(with: NSRange(location: range.start, length: range.length))
    }
}
