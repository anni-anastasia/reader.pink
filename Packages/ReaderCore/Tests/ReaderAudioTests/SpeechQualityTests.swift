import Foundation
import Testing

@testable import ReaderAudio

@Suite struct SpeechQualityTests {
    private func compare(_ expected: String, _ heard: String) -> WordComparison {
        WordComparison(expected: expected, heard: heard, language: "de")
    }

    @Test(arguments: [
        ("„Guten Morgen“, sagte er.", "guten morgen sagte er"),
        ("Er wußte, daß es groß war.", "Er wusste dass es groß war"),
        ("Am 3. März um 14:35 Uhr.", "am dritten März um vierzehn Uhr fünfunddreißig"),
        ("Die Donaubrücke ist weit weg.", "Die Donau Brücke ist weitweg"),
    ])
    func ignoresSpelling(expected: String, heard: String) {
        #expect(compare(expected, heard).errors == 0, "\(compare(expected, heard).differences)")
    }

    @Test func countsWrongMissingAndAddedWords() {
        let result = compare("Der Hund lief über die Straße", "Der Mund lief die Straße hinab")
        #expect(result.wordCount == 6 && result.errors == 3)
        #expect(
            result.differences == [
                .init(expected: "hund", heard: "mund"), .init(expected: "über", heard: ""),
                .init(expected: "", heard: "hinab"),
            ])
        #expect(compare("Ein Satz.", "").errors == 2)
        #expect(compare("", "").errors == 0)
    }

    @Test func findsAudioFaults() {
        let tone = (0..<44_100).map { sin(Float($0) * 0.05) * 0.3 }
        func issues(_ samples: [Float]) -> [AudioCheck.Issue] {
            AudioCheck(samples: samples, sampleRate: 44_100).issues
        }
        func silence(_ seconds: Double) -> [Float] { [Float](repeating: 0, count: Int(seconds * 44_100)) }
        #expect(issues(tone + silence(0.9) + tone).isEmpty)
        #expect(issues(tone + silence(2) + tone) == [.longPause])
        #expect(issues(silence(1)) == [.silent] && issues([]) == [.silent])
        #expect(issues(tone.map { max(-1, min(1, $0 * 5)) }) == [.clipped])
        #expect(abs(AudioCheck(samples: tone, sampleRate: 44_100).loudness + 13.5) < 0.2)
    }
}
