import Foundation
import ReaderModels
import ReaderText

/// Neural voices that ship with the app and work offline, in the foreground and the background.
public final class SupertonicRenderer: PartRendering {
    /// Voice identifiers are "supertonic.F1" … "supertonic.M5".
    public static let prefix = "supertonic."
    private static let voices = ["F1", "F2", "F3", "F4", "F5", "M1", "M2", "M3", "M4", "M5"]
    private static let languages: Set<String> = [
        "en", "ko", "ja", "ar", "bg", "cs", "da", "de", "el", "es", "et", "fi", "fr", "hi", "hr", "hu", "id", "it",
        "lt", "lv", "nl", "pl", "pt", "ro", "ru", "sk", "sl", "sv", "tr", "uk", "vi",
    ]

    /// Faster than this, words get lost: 2.6 % errors at 1.3, 5 % at 1.5, 18 % at 1.6.
    public static let rates = 0.7...1.3

    private let model: SupertonicModel

    /// `directory` holds the files fetched by `scripts/fetch_voices.sh`. Nil if they are missing.
    public init?(directory: URL) {
        guard FileManager.default.fileExists(atPath: directory.appendingPathComponent("unicode_indexer.json").path)
        else { return nil }
        model = SupertonicModel(directory: directory)
    }

    public static func voices(for language: String) -> [Voice] {
        guard languages.contains(LanguageTag.primary(language)) else { return [] }
        return voices.map { Voice(id: prefix + $0, name: $0, language: language, quality: .premium) }
    }

    /// Frees the memory of the models. They load again when needed.
    public func unload() async { await model.unload() }

    public func render(_ part: SpeechPart, voiceId: String?, rate: Double, to url: URL) async throws -> RenderedPart {
        try await PartWriter.write(to: url, sampleRate: SupertonicModel.sampleRate) { writer in
            var marks: [SpokenMark] = []
            var hasAudio = false
            for segment in part.segments {
                try Task.checkCancellation()
                let (samples, words) = try await self.speak(segment, voiceId: voiceId ?? "", rate: rate)
                marks += segment.marks(for: words, startingAt: writer.time)
                hasAudio = hasAudio || !samples.isEmpty
                try writer.append(samples, sampleRate: SupertonicModel.sampleRate)
                try writer.appendSilence(seconds: segment.pauseAfter)
            }
            guard hasAudio else { throw SpeechError.synthesisFailed("The voice produced no audio") }
            return marks
        }
    }

    private func speak(
        _ segment: SpeechSegment, voiceId: String, rate: Double
    ) async throws -> (samples: [Float], words: [(range: TextSpan, time: Double)]) {
        let name = voiceId.hasPrefix(Self.prefix) ? String(voiceId.dropFirst(Self.prefix.count)) : ""
        let voice = Self.voices.contains(name) ? name : Self.voices[0]
        let primary = LanguageTag.primary(segment.language)
        // "na" lets the model read text in a language it was not trained on.
        let language = Self.languages.contains(primary) ? primary : "na"
        let rate = min(max(rate, Self.rates.lowerBound), Self.rates.upperBound)
        var samples: [Float] = []
        var words: [(range: TextSpan, time: Double)] = []
        let chunks = SupertonicText.chunks(SpokenForm.tokens(segment.text, language: segment.language))
        for (i, chunk) in chunks.enumerated() {
            try Task.checkCancellation()
            let isLast = i == chunks.count - 1
            let text = chunk.map(\.spoken).joined(separator: " ")
            guard text.contains(where: { $0.isLetter || $0.isNumber }) else { continue }
            // A dot in the middle of a sentence would lower the voice.
            let audio = Self.trimmed(
                try await model.speak(
                    isLast ? text : SupertonicText.ended(text, with: ","), language: language, voice: voice, speed: rate
                ),
                pause: isLast ? 0.2 : 0.12)
            let start = Double(samples.count) / SupertonicModel.sampleRate
            let times = WordEstimate.starts(
                of: chunk.map(\.spoken), in: audio, sampleRate: SupertonicModel.sampleRate)
            words += zip(chunk, times).compactMap { word, time in
                WordTiming.clean(word.range, limit: word.range.end, in: segment.text as NSString)
                    .map { ($0, start + time) }
            }
            samples += audio
        }
        return (samples, words)
    }

    /// The model surrounds speech with silence of varying length. Pauses are up to the planner.
    static func trimmed(
        _ samples: [Float], sampleRate rate: Double = SupertonicModel.sampleRate, pause: Double
    ) -> [Float] {
        let speech = WordEstimate.stretches(in: samples, sampleRate: rate)
        guard let first = speech.first, let last = speech.last else { return [] }
        let start = max(0, Int((first.lowerBound - 0.04) * rate)), wanted = Int((last.upperBound + pause) * rate)
        var result = Array(samples[start..<min(samples.count, wanted)])
        // No clicks where the model is cut off or padded.
        let fade = min(Int(rate / 100), result.count)
        for i in 0..<fade {
            result[i] *= Float(i) / Float(fade)
            result[result.count - 1 - i] *= Float(i) / Float(fade)
        }
        return result + [Float](repeating: 0, count: max(0, wanted - samples.count))
    }
}

/// Picks the engine a voice belongs to.
public final class SpeechRenderer: PartRendering {
    public let supertonic: SupertonicRenderer?
    public let server: ServerRenderer
    private let system = SystemSpeechRenderer()

    public init(supertonic: SupertonicRenderer?, server: ServerRenderer = ServerRenderer()) {
        self.supertonic = supertonic
        self.server = server
    }

    public func render(_ part: SpeechPart, voiceId: String?, rate: Double, to url: URL) async throws -> RenderedPart {
        if isRemote(voiceId) {
            return try await server.render(part, voiceId: voiceId, rate: rate, to: url)
        }
        guard let voiceId, voiceId.hasPrefix(SupertonicRenderer.prefix) else {
            return try await system.render(part, voiceId: voiceId, rate: rate, to: url)
        }
        guard let supertonic else { throw SpeechError.noVoice(language: part.segments.first?.language ?? "") }
        return try await supertonic.render(part, voiceId: voiceId, rate: rate, to: url)
    }

    public func partsAtOnce(voiceId: String?) -> Int { isRemote(voiceId) ? server.partsAtOnce(voiceId: voiceId) : 1 }
    public func finish(voiceId: String?) async { if isRemote(voiceId) { await server.finish(voiceId: voiceId) } }

    private func isRemote(_ voiceId: String?) -> Bool { voiceId?.hasPrefix(ServerRenderer.prefix) ?? false }
}
