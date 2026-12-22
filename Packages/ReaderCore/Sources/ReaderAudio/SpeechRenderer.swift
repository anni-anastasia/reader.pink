import AVFAudio
import Foundation
import ReaderModels

public enum SpeechError: Error {
    case noVoice(language: String)
    case synthesisFailed(String)
    case timedOut
    case writeFailed(String)
}

public struct RenderedPart: Sendable {
    /// Seconds.
    public let duration: Double
    /// Ascending in time, at least one per segment.
    public let marks: [SpokenMark]
    public init(duration: Double, marks: [SpokenMark]) {
        self.duration = duration
        self.marks = marks
    }
}

/// Slow renderers report here how much of a part is done (0...1). iOS stops background work that seems stuck.
public enum RenderProgress {
    @TaskLocal public static var report: (@Sendable (Double) -> Void)?
}

public protocol PartRendering: Sendable {
    func render(_ part: SpeechPart, voiceId: String?, rate: Double, to url: URL) async throws -> RenderedPart
    /// How many parts of a book to render at the same time.
    func partsAtOnce(voiceId: String?) -> Int
    /// There is nothing left to render for now.
    func finish(voiceId: String?) async
}

extension PartRendering {
    public func partsAtOnce(voiceId: String?) -> Int { 1 }
    public func finish(voiceId: String?) async {}
}

/// Renders parts with the system voices into mono AAC files.
///
/// The app's main run loop must be running, because the system delivers synthesised audio there.
public final class SystemSpeechRenderer: PartRendering {
    private let idleTimeout: Double
    private let makeDriver: @MainActor @Sendable () -> any SpeechDriver

    public convenience init() {
        self.init(idleTimeout: 30) { SystemSpeechDriver() }
    }

    init(idleTimeout: Double, makeDriver: @escaping @MainActor @Sendable () -> any SpeechDriver) {
        self.idleTimeout = idleTimeout
        self.makeDriver = makeDriver
    }

    /// `voiceId` speaks the segments in its own language. Others get the best voice for their language, or
    /// the voice that speaks most of the part if none is installed. `rate` is a speed factor, 1.0 = normal.
    public func render(
        _ part: SpeechPart, voiceId: String?, rate: Double, to url: URL
    ) async throws -> RenderedPart {
        try Task.checkCancellation()
        let voices = try Self.voices(for: part, preferred: voiceId, installed: VoiceCatalog.all())
        let driver = await makeDriver()
        do {
            let result = try await PartWriter.write(to: url, sampleRate: voices.sampleRate) { writer in
                let marks = try await self.speak(part, voices: voices, rate: rate, driver: driver, writer: writer)
                await driver.stop()
                return marks
            }
            return result
        } catch {
            await driver.stop()
            throw error
        }
    }

    private func speak(
        _ part: SpeechPart, voices: PartVoices, rate: Double, driver: any SpeechDriver, writer: PartWriter
    ) async throws -> [SpokenMark] {
        let utteranceRate = SpeechRate.utteranceRate(speed: rate)
        var marks: [SpokenMark] = []
        var hasAudio = false
        for segment in part.segments {
            try Task.checkCancellation()
            let run = UtteranceRun()
            await driver.start(
                segment.text, voiceId: voices.voice(for: segment.language).id, rate: utteranceRate, run: run
            )
            let audio = try await run.audio(idleTimeout: idleTimeout)
            let words = WordTiming.words(from: audio, text: segment.text)
                .map { (range: $0.range, time: Double($0.frame) / audio.sampleRate) }
            marks += segment.marks(for: words, startingAt: writer.time)
            // A voice may have nothing to say for a script it doesn't know. That must not block the book.
            if !audio.samples.isEmpty {
                hasAudio = true
                try writer.append(audio.samples, sampleRate: audio.sampleRate)
            }
            try writer.appendSilence(seconds: segment.pauseAfter)
        }
        guard hasAudio else { throw SpeechError.synthesisFailed("The voice produced no audio") }
        return marks
    }

    // MARK: - Voices

    struct PartVoices {
        var byLanguage: [String: Voice]
        var main: Voice
        func voice(for language: String) -> Voice { byLanguage[language] ?? main }

        /// Native rate of the main voice, the others are converted to it.
        var sampleRate: Double {
            let rate = AVSpeechSynthesisVoice(identifier: main.id)?.audioFileSettings[AVSampleRateKey] as? Double
            return rate.flatMap { (8000...48_000).contains($0) ? $0 : nil } ?? 22_050
        }
    }

    static func voices(for part: SpeechPart, preferred: String?, installed: [Voice]) throws -> PartVoices {
        var lengths: [String: Int] = [:]
        for segment in part.segments { lengths[segment.language, default: 0] += segment.text.utf16.count }
        // Ties are broken by name to stay deterministic.
        let languages = lengths.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map(\.key)
        guard let mainLanguage = languages.first else { throw SpeechError.synthesisFailed("Nothing to speak") }
        var byLanguage: [String: Voice] = [:]
        for language in languages {
            byLanguage[language] = VoiceCatalog.best(for: language, preferred: preferred, in: installed)
        }
        let main =
            byLanguage[mainLanguage] ?? installed.first { $0.id == preferred }
            ?? languages.lazy.compactMap { byLanguage[$0] }.first
        guard let main else { throw SpeechError.noVoice(language: mainLanguage) }
        return PartVoices(byLanguage: byLanguage, main: main)
    }
}

enum SpeechRate {
    /// Measured speed factors of `AVSpeechUtterance.rate`, equal for Anna and Samantha. The scale is far from
    /// linear: 0.6 is already 1.6 times as fast as the default 0.5.
    private static let curve: [(speed: Double, rate: Double)] = [
        (0.67, 0.1), (0.715, 0.2), (0.83, 0.3), (0.91, 0.4), (1, 0.5), (1.29, 0.55), (1.59, 0.6), (1.83, 0.65),
        (2.11, 0.7), (2.8, 0.8), (3.5, 0.9), (4.03, 1),
    ]

    static func utteranceRate(speed: Double) -> Float {
        guard speed.isFinite, speed != 1 else { return AVSpeechUtteranceDefaultSpeechRate }
        for (low, high) in zip(curve, curve.dropFirst()) where speed <= high.speed {
            let fraction = max(0, (speed - low.speed) / (high.speed - low.speed))
            return Float(low.rate + fraction * (high.rate - low.rate))
        }
        return AVSpeechUtteranceMaximumSpeechRate
    }
}

extension SpeechSegment {
    /// One mark per word, or one for the whole segment without usable words. Times are in seconds from the
    /// segment's start.
    func marks(for words: [(range: TextSpan, time: Double)], startingAt start: Double) -> [SpokenMark] {
        var marks: [SpokenMark] = []
        for word in words {
            let original = originalRange(for: word.range)
            // Several spoken words can stand for one written word.
            guard original.length > 0, original.start >= (marks.last?.range.end ?? 0) else { continue }
            marks.append(SpokenMark(time: start + word.time, blockIndex: blockIndex, range: original))
        }
        return marks.isEmpty ? [SpokenMark(time: start, blockIndex: blockIndex, range: range)] : marks
    }
}

/// Appends mono samples to an AAC file. Time is counted in frames written, so it doesn't drift.
final class PartWriter {
    /// `url` only ever holds a complete file: audio goes to a hidden temporary file beside it, which is renamed at
    /// the end and removed on failure or cancellation. `body` returns the marks.
    static func write(
        to url: URL, sampleRate: Double, _ body: (PartWriter) async throws -> [SpokenMark]
    ) async throws -> RenderedPart {
        let temporary = url.deletingLastPathComponent()
            .appendingPathComponent(".\(UUID().uuidString).partial.m4a")
        do {
            let writer = try PartWriter(url: temporary, sampleRate: sampleRate)
            let marks = try await body(writer)
            let duration = writer.time
            writer.close()
            try Task.checkCancellation()
            try AtomicFile.move(temporary, to: url)
            return RenderedPart(duration: duration, marks: marks)
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }

    private let file: AVAudioFile
    private let format: AVAudioFormat
    private var frames = 0

    var time: Double { Double(frames) / format.sampleRate }

    /// Mono AAC with 64 kbps, about 30 MB per hour. docs/PLAN.md compares other formats.
    static func settings(sampleRate: Double) -> [String: Any] {
        [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            // The encoder rejects 64 kbps at low sample rates.
            AVEncoderBitRateKey: sampleRate >= 22_050 ? 64_000 : Int(sampleRate * 2),
        ]
    }

    init(url: URL, sampleRate: Double) throws {
        do {
            file = try AVAudioFile(
                forWriting: url, settings: Self.settings(sampleRate: sampleRate), commonFormat: .pcmFormatFloat32,
                interleaved: false
            )
        } catch {
            throw SpeechError.writeFailed(error.localizedDescription)
        }
        format = file.processingFormat
    }

    func append(_ samples: [Float], sampleRate: Double) throws {
        guard !samples.isEmpty else { return }
        if sampleRate == format.sampleRate {
            try write(Self.buffer(samples, format: format))
        } else {
            try write(convert(samples, from: sampleRate))
        }
    }

    func appendSilence(seconds: Double) throws {
        let count = Int((max(0, seconds) * format.sampleRate).rounded())
        try append([Float](repeating: 0, count: count), sampleRate: format.sampleRate)
    }

    /// Finishes the file; without it the header is incomplete.
    func close() { file.close() }

    private func write(_ buffer: AVAudioPCMBuffer) throws {
        do {
            try file.write(from: buffer)
        } catch {
            throw SpeechError.writeFailed(error.localizedDescription)
        }
        frames += Int(buffer.frameLength)
    }

    private func convert(_ samples: [Float], from sampleRate: Double) throws -> AVAudioPCMBuffer {
        let capacity = AVAudioFrameCount(Double(samples.count) * format.sampleRate / sampleRate) + 1024
        guard let source = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
            let converter = AVAudioConverter(from: source, to: format),
            let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity)
        else { throw SpeechError.synthesisFailed("Cannot convert from \(sampleRate) Hz") }
        let input = try Self.buffer(samples, format: source)
        // The converter calls the block synchronously, on this thread.
        nonisolated(unsafe) var pending: AVAudioPCMBuffer? = input
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            defer { pending = nil }
            status.pointee = pending == nil ? .endOfStream : .haveData
            return pending
        }
        if let error { throw SpeechError.synthesisFailed(error.localizedDescription) }
        return output
    }

    private static func buffer(_ samples: [Float], format: AVAudioFormat) throws -> AVAudioPCMBuffer {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
            let channel = buffer.floatChannelData?[0]
        else { throw SpeechError.synthesisFailed("Cannot allocate an audio buffer") }
        samples.withUnsafeBufferPointer { source in
            guard let base = source.baseAddress else { return }
            channel.update(from: base, count: source.count)
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        return buffer
    }
}

enum AtomicFile {
    /// Replaces `destination` in one step (`rename(2)`). Both must be on the same volume.
    static func move(_ source: URL, to destination: URL) throws {
        let status = source.withUnsafeFileSystemRepresentation { from in
            destination.withUnsafeFileSystemRepresentation { to -> Int32 in
                guard let from, let to else { return EINVAL }
                return rename(from, to) == 0 ? 0 : errno
            }
        }
        if status != 0 { throw SpeechError.writeFailed(String(cString: strerror(status))) }
    }
}
