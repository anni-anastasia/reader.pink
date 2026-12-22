import Foundation
import ReaderModels

extension String {
    func slice(_ range: TextSpan) -> String {
        (self as NSString).substring(with: NSRange(location: range.start, length: range.length))
    }

    func span(of part: String) -> TextSpan {
        let range = (self as NSString).range(of: part, options: .literal)
        return TextSpan(start: range.location, end: range.location + range.length)
    }
}

func chapter(_ blocks: [TextBlock], spineIndex: Int = 0) -> ChapterText {
    ChapterText(spineIndex: spineIndex, blocks: blocks)
}

func chapter(_ text: String) -> ChapterText { chapter([TextBlock(index: 0, text: text)]) }

/// Ordinary prose for timing and detection.
let germanProse = """
    Der alte Mann saß am Fenster und blickte auf die Straße hinaus. Es regnete seit dem frühen Morgen, und die \
    Menschen eilten mit gesenkten Köpfen an den Häusern vorbei. Niemand sah zu ihm herauf. Er dachte an den Sommer, \
    in dem er das Haus gekauft hatte, an den Garten, die Kinder und das Lachen, das längst verklungen war. Damals \
    schien alles möglich. Jetzt aber war die Wohnung still, nur die Uhr tickte, und irgendwo im Treppenhaus fiel \
    eine Tür ins Schloss. Er stand auf, nahm seinen Mantel vom Haken und beschloss, doch noch einmal hinauszugehen.
    """
let englishProse = """
    The old man sat by the window and looked out at the street. It had been raining since the early morning, and \
    people hurried past the houses with their heads bent low. Nobody looked up at him. He thought of the summer in \
    which he had bought the house, of the garden, the children and the laughter that had faded long ago. Back then \
    everything had seemed possible. Now the flat was quiet, only the clock was ticking, and somewhere in the hall a \
    door fell shut. He got up, took his coat from the hook and decided to go out once more after all.
    """
