import AVFAudio
import Foundation
import ReaderText

/// Compares what a speech recognizer heard with what a voice should have said.
public struct WordComparison: Equatable, Sendable {
    public struct Difference: Equatable, Sendable, Codable {
        /// Empty for words that were added.
        public var expected: String
        /// Empty for words that were left out.
        public var heard: String
    }
    public var wordCount: Int
    /// Wrong, missing, and added words.
    public var errors: Int
    public var differences: [Difference]

    /// Case, punctuation, "ß", digits, and words split or joined differently do not count.
    public init(expected: String, heard: String, language: String) {
        let a = Self.words(expected, language), b = Self.words(heard, language)
        // cost[i][j]: fewest errors between the first i expected and the first j heard words.
        struct Step { var cost: Int, i: Int, j: Int }
        var table = [[Step]](
            repeating: [Step](repeating: Step(cost: 0, i: 0, j: 0), count: b.count + 1), count: a.count + 1)
        for i in 0...a.count {
            for j in 0...b.count where i + j > 0 {
                var options: [Step] = []
                func option(_ di: Int, _ dj: Int, _ cost: Int) {
                    options.append(Step(cost: table[i - di][j - dj].cost + cost, i: i - di, j: j - dj))
                }
                if i > 0, j > 0 { option(1, 1, a[i - 1] == b[j - 1] ? 0 : 1) }
                if i > 0 { option(1, 0, 1) }
                if j > 0 { option(0, 1, 1) }
                if i > 0, j > 1, a[i - 1] == b[j - 2] + b[j - 1] { option(1, 2, 0) }
                if i > 1, j > 0, a[i - 2] + a[i - 1] == b[j - 1] { option(2, 1, 0) }
                table[i][j] = options.min { $0.cost < $1.cost } ?? Step(cost: 0, i: 0, j: 0)
            }
        }
        var found: [Difference] = []
        var i = a.count, j = b.count
        while i + j > 0 {
            let step = table[i][j]
            if table[step.i][step.j].cost < step.cost {
                found.append(
                    Difference(
                        expected: a[step.i..<i].joined(separator: " "), heard: b[step.j..<j].joined(separator: " ")))
            }
            (i, j) = (step.i, step.j)
        }
        wordCount = a.count
        errors = table[a.count][b.count].cost
        differences = found.reversed()
    }

    private static func words(_ text: String, _ language: String) -> [String] {
        // Recognizers write "14:35 Uhr", so both sides are written out.
        SpokenForm.tokens(text, language: language).map(\.spoken).joined(separator: " ")
            .lowercased().replacing("ß", with: "ss")
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
}

/// Faults in an audio file that can be measured without knowing what it says.
public struct AudioCheck: Equatable, Sendable {
    public enum Issue: String, Codable, Sendable, CaseIterable { case silent, clipped, longPause }

    public var duration: Double
    /// Average level in dB below full scale.
    public var loudness: Double
    public var issues: [Issue]

    public init(url: URL) throws {
        let file = try AVAudioFile(forReading: url)
        var samples: [Float] = []
        while file.framePosition < file.length,
            let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 65_536)
        {
            try file.read(into: buffer)
            guard buffer.frameLength > 0, let data = buffer.floatChannelData else { break }
            samples += UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength))
        }
        self.init(samples: samples, sampleRate: file.processingFormat.sampleRate)
    }

    init(samples: [Float], sampleRate: Double) {
        duration = Double(samples.count) / sampleRate
        let power = samples.reduce(0.0) { $0 + Double($1 * $1) } / Double(max(1, samples.count))
        loudness = 10 * log10(max(power, 1e-10))
        let speech = loudness < -55 ? [] : WordEstimate.stretches(in: samples, sampleRate: sampleRate)
        issues = []
        if speech.isEmpty { issues.append(.silent) }
        // Single peaks at full scale are inaudible.
        if samples.lazy.filter({ abs($0) >= 0.999 }).count > Int(sampleRate / 1000) { issues.append(.clipped) }
        // The planner never puts more than 0.9 s between sentences.
        let hasGap = zip(speech, speech.dropFirst()).contains { $1.lowerBound - $0.upperBound > 1.5 }
        if hasGap { issues.append(.longPause) }
    }
}
