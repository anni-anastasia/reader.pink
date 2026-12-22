import AVFAudio
import Foundation
import ReaderModels
import Synchronization

/// The audio of one utterance as mono samples, plus where its words begin.
struct SpokenAudio: Sendable {
    struct Word: Sendable, Equatable {
        /// UTF-16 range in the utterance's text.
        var range: TextSpan
        var frame: Int
    }
    /// A word marker as it came in.
    struct Marker: Sendable {
        var range: TextSpan
        /// Frames received before the marker.
        var arrival: Int
        /// The marker's own position in frames, relative to a start the API does not tell.
        var offset: Int
    }

    var samples: [Float] = []
    var sampleRate: Double = 0
    var markers: [Marker] = []
}

/// Collects the callbacks of one utterance and ends exactly once: with audio, an error, or cancellation.
///
/// What `AVSpeechSynthesizer.write` really does (macOS 27, checked by hand):
/// - An empty buffer does not mean the end. Long texts are synthesised in chunks and each ends with one.
///   `didFinish` is the end, and comes after the last buffer.
/// - Callbacks come on the main thread in 256-frame buffers, so they only copy.
/// - `stopSpeaking` has no effect while writing. Releasing the synthesiser stops it.
final class UtteranceRun: NSObject, AVSpeechSynthesizerDelegate, Sendable {
    private struct State {
        var audio = SpokenAudio()
        var bytesPerFrame = 4
        var endsWithEmptyBuffer = false
        var idleTicks = 0
        var result: Result<SpokenAudio, any Error>?
        var waiter: CheckedContinuation<SpokenAudio, any Error>?
    }
    private let state = Mutex(State())
    private static let tick = 0.1
    /// Used only if `didFinish` never comes after an empty buffer.
    private static let quietEnd = 3.0

    // MARK: Callbacks

    func receive(_ buffer: AVAudioBuffer) {
        guard let buffer = buffer as? AVAudioPCMBuffer else {
            finish(.failure(SpeechError.synthesisFailed("Unexpected buffer format")))
            return
        }
        let samples = Self.monoSamples(buffer)
        let rate = buffer.format.sampleRate
        let bytesPerFrame = Int(buffer.format.streamDescription.pointee.mBytesPerFrame)
        let isValid = state.withLock { state in
            guard state.result == nil else { return true }
            state.idleTicks = 0
            state.endsWithEmptyBuffer = buffer.frameLength == 0
            guard buffer.frameLength > 0 else { return true }
            guard let samples, state.audio.samples.isEmpty || state.audio.sampleRate == rate else { return false }
            state.audio.sampleRate = rate
            state.bytesPerFrame = max(1, bytesPerFrame)
            state.audio.samples += samples
            return true
        }
        if !isValid { finish(.failure(SpeechError.synthesisFailed("Unexpected buffer format"))) }
    }

    func receive(_ markers: [AVSpeechSynthesisMarker]) {
        state.withLock { state in
            guard state.result == nil else { return }
            state.idleTicks = 0
            for marker in markers where marker.mark == .word && marker.textRange.location != NSNotFound {
                let range = marker.textRange
                state.audio.markers.append(
                    .init(
                        range: TextSpan(start: range.location, end: range.location + range.length),
                        arrival: state.audio.samples.count,
                        offset: Int(clamping: marker.byteSampleOffset)
                    ))
            }
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) { complete() }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        finish(.failure(SpeechError.synthesisFailed("Speech was interrupted")))
    }

    /// Successful end.
    func complete() {
        finish(
            .success(
                state.withLock { state in
                    var audio = state.audio
                    // Markers come in bytes, and can come before the first buffer tells the format.
                    for index in audio.markers.indices { audio.markers[index].offset /= state.bytesPerFrame }
                    return audio
                }))
    }

    /// The first call wins, later ones do nothing.
    func finish(_ result: Result<SpokenAudio, any Error>) {
        let waiter = state.withLock { state -> CheckedContinuation<SpokenAudio, any Error>? in
            guard state.result == nil else { return nil }
            state.result = result
            state.audio = SpokenAudio()
            defer { state.waiter = nil }
            return state.waiter
        }
        waiter?.resume(with: result)
    }

    // MARK: Waiting

    /// Call once. Throws `timedOut` after `idleTimeout` seconds without any callback.
    func audio(idleTimeout: Double) async throws -> SpokenAudio {
        let watchdog = Task { [weak self] in
            // Counting ticks instead of comparing clocks: time spent suspended must not count as idle.
            while !Task.isCancelled {
                try await Task.sleep(for: .seconds(Self.tick))
                guard let self, self.checkIdle(timeout: idleTimeout) else { return }
            }
        }
        defer { watchdog.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let result = state.withLock { state -> Result<SpokenAudio, any Error>? in
                    if state.result == nil { state.waiter = continuation }
                    return state.result
                }
                if let result { continuation.resume(with: result) }
            }
        } onCancel: {
            finish(.failure(CancellationError()))
        }
    }

    /// False once the run is over.
    private func checkIdle(timeout: Double) -> Bool {
        let (isOver, idle, endsWithEmptyBuffer) = state.withLock { state in
            state.idleTicks += 1
            return (state.result != nil, Double(state.idleTicks) * Self.tick, state.endsWithEmptyBuffer)
        }
        if isOver { return false }
        if endsWithEmptyBuffer, idle >= min(Self.quietEnd, timeout) {
            complete()
            return false
        }
        if idle >= timeout {
            finish(.failure(SpeechError.timedOut))
            return false
        }
        return true
    }

    /// The first channel as floats, or nil for a sample format that is neither float nor integer PCM.
    static func monoSamples(_ buffer: AVAudioPCMBuffer) -> [Float]? {
        let count = Int(buffer.frameLength)
        let stride = buffer.stride
        if let data = buffer.floatChannelData {
            // The usual case, on the main thread, some thousand times a second: no work per sample.
            if stride == 1 { return Array(UnsafeBufferPointer(start: data[0], count: count)) }
            return (0..<count).map { data[0][$0 * stride] }
        }
        if let data = buffer.int16ChannelData { return (0..<count).map { Float(data[0][$0 * stride]) / 32_768 } }
        if let data = buffer.int32ChannelData {
            return (0..<count).map { Float(data[0][$0 * stride]) / 2_147_483_648 }
        }
        return nil
    }
}

/// Source of speech, replaceable in tests.
@MainActor
protocol SpeechDriver: Sendable {
    func start(_ text: String, voiceId: String, rate: Float, run: UtteranceRun)
    func stop()
}

@MainActor
final class SystemSpeechDriver: SpeechDriver {
    private var synthesizer: AVSpeechSynthesizer?

    func start(_ text: String, voiceId: String, rate: Float, run: UtteranceRun) {
        guard let voice = AVSpeechSynthesisVoice(identifier: voiceId) else {
            run.finish(.failure(SpeechError.synthesisFailed("Voice \(voiceId) is not installed")))
            return
        }
        let synthesizer = self.synthesizer ?? AVSpeechSynthesizer()
        self.synthesizer = synthesizer
        synthesizer.delegate = run
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.rate = rate
        // @Sendable keeps the closures off the main actor: nothing documents the callbacks' thread.
        let onBuffer: @Sendable (AVAudioBuffer) -> Void = { run.receive($0) }
        let onMarkers: @Sendable ([AVSpeechSynthesisMarker]) -> Void = { run.receive($0) }
        synthesizer.write(utterance, toBufferCallback: onBuffer, toMarkerCallback: onMarkers)
    }

    func stop() {
        synthesizer?.stopSpeaking(at: .immediate)
        synthesizer = nil
    }
}

enum WordTiming {
    /// Turns raw markers into usable word starts, or returns [] if they can't be trusted.
    ///
    /// A marker arrives just before the audio it belongs to, so the arrival position is right to a few
    /// hundredths of a second, also in long texts, where the markers' own offsets restart at arbitrary points.
    /// Offsets are exact though, so they are used where they agree with the arrival. If a voice delivers all
    /// markers at once, only the offsets are left, and they have to make sense by themselves.
    static func words(from audio: SpokenAudio, text: String) -> [SpokenAudio.Word] {
        let total = audio.samples.count
        let markers = audio.markers
        guard total > 0, audio.sampleRate > 0, let first = markers.first, let last = markers.last else { return [] }
        let tolerance = Int(audio.sampleRate * 0.15)
        let arrivedAtOnce = markers.count > 1 && last.arrival - first.arrival < total / 10
        let frames: [Int]
        if arrivedAtOnce {
            let offsets = markers.map(\.offset)
            let ascends = zip(offsets, offsets.dropFirst()).allSatisfy { $0 <= $1 }
            guard ascends, let end = offsets.last, end < total, end >= total / 10 else { return [] }
            frames = offsets
        } else {
            frames = markers.map { abs($0.offset - $0.arrival) <= tolerance ? $0.offset : $0.arrival }
        }

        let string = text as NSString
        var words: [SpokenAudio.Word] = []
        var previousFrame = 0
        for (index, marker) in markers.enumerated() {
            // Ranges can run into the next word ("there, Dr." followed by "Dr."), so end them there.
            let next = index + 1 < markers.count ? markers[index + 1].range.start : string.length
            let limit = next > marker.range.start ? next : string.length
            guard let range = clean(marker.range, limit: limit, in: string) else { continue }
            if let previous = words.last, range.start < previous.range.end { continue }
            previousFrame = min(max(previousFrame, frames[index]), total - 1)
            words.append(.init(range: range, frame: previousFrame))
        }
        return words
    }

    /// `range` without the punctuation around the word.
    static func clean(_ range: TextSpan, limit: Int, in text: NSString) -> TextSpan? {
        let isWordCharacter = { (offset: Int) -> Bool in
            // Halves of surrogate pairs count as part of a word.
            Unicode.Scalar(text.character(at: offset)).map(CharacterSet.alphanumerics.contains) ?? true
        }
        var start = max(0, range.start)
        var end = min(range.end, limit, text.length)
        while start < end, !isWordCharacter(start) { start += 1 }
        while end > start, !isWordCharacter(end - 1) { end -= 1 }
        return start < end ? TextSpan(start: start, end: end) : nil
    }
}
