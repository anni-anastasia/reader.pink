import Foundation
import ReaderModels
import ReaderText
import Synchronization

/// Voices of Qwen3-TTS on the user's own Unsloth Studio server.
public final class UnslothRenderer: PartRendering {
    /// Voice identifiers are "unsloth.serena" etc.
    public static let prefix = "unsloth."
    /// The server silently replaces names it doesn't know by "vivian".
    private static let voices = [
        "serena", "vivian", "ryan", "aiden", "eric", "dylan", "ono_anna", "sohee", "uncle_fu",
    ]
    private static let languages: Set<String> = ["de", "en", "fr", "es", "it", "pt", "ru", "ja", "ko", "zh"]

    /// The server ignores the speed. The player can change it.
    public static let rates = 1.0...1.0

    private static let attempts = 3

    private let current: Mutex<SpeechServer?>
    private let makeClient: @Sendable (SpeechServer) -> SpeechServerClient

    /// Nil until the user has entered one.
    public var server: SpeechServer? {
        get { current.withLock { $0 } }
        set { current.withLock { $0 = newValue } }
    }

    public convenience init(server: SpeechServer? = nil) {
        self.init(server: server) { SpeechServerClient(server: $0) }
    }

    init(server: SpeechServer?, makeClient: @escaping @Sendable (SpeechServer) -> SpeechServerClient) {
        current = Mutex(server)
        self.makeClient = makeClient
    }

    public static func voices(for language: String) -> [Voice] {
        guard languages.contains(LanguageTag.primary(language)) else { return [] }
        return voices.map { Voice(id: prefix + $0, name: name($0), language: language, quality: .premium) }
    }

    /// "Uncle Fu" for "uncle_fu", with or without the prefix.
    public static func name(_ id: String) -> String {
        (id.hasPrefix(prefix) ? String(id.dropFirst(prefix.count)) : id).replacing("_", with: " ").capitalized
    }

    /// Checks address and key without disturbing what the server is doing.
    public static func check(_ server: SpeechServer) async throws {
        do {
            _ = try await SpeechServerClient(server: server).activeModel()
        } catch let error as SpeechServerClient.Rejection {
            throw SpeechServerError.failed(error.message)
        }
    }

    public func render(_ part: SpeechPart, voiceId: String?, rate: Double, to url: URL) async throws -> RenderedPart {
        guard let server else { throw SpeechServerError.notConfigured }
        let client = makeClient(server)
        let name = voiceId.map { $0.hasPrefix(Self.prefix) ? String($0.dropFirst(Self.prefix.count)) : $0 } ?? ""
        let voice = Self.voices.contains(name) ? name : Self.voices[0]
        return try await PartWriter.write(to: url, sampleRate: 24_000) { writer in
            var words = [[(range: TextSpan, time: Double)]](repeating: [], count: part.segments.count)
            var hasAudio = false
            let blocks = SpeechBlock.blocks(for: part)
            for (index, block) in blocks.enumerated() {
                try Task.checkCancellation()
                let audio = try await self.speak(block, voice: voice, client: client)
                let samples = SupertonicRenderer.trimmed(audio.samples, sampleRate: audio.sampleRate, pause: 0.1)
                let times = WordEstimate.starts(
                    ofSentences: block.sentences.map { $0.map(\.spoken) }, in: samples, sampleRate: audio.sampleRate)
                for (word, time) in zip(block.sentences.joined(), times.joined()) {
                    let text = part.segments[word.segment].text as NSString
                    guard let range = WordTiming.clean(word.range, limit: word.range.end, in: text) else { continue }
                    words[word.segment].append((range, writer.time + time))
                }
                hasAudio = hasAudio || !samples.isEmpty
                try writer.append(samples, sampleRate: audio.sampleRate)
                try writer.appendSilence(seconds: block.pauseAfter)
                RenderProgress.report?(Double(index + 1) / Double(blocks.count))
            }
            guard hasAudio else { throw SpeechError.synthesisFailed("The voice produced no audio") }
            var marks: [SpokenMark] = []
            for (segment, words) in zip(part.segments, words) {
                marks += segment.marks(for: words, startingAt: words.isEmpty ? marks.last?.time ?? 0 : 0)
            }
            return marks
        }
    }

    // MARK: One block

    /// Tries again when the model was replaced, the connection broke, or the audio can't be the text.
    private func speak(_ block: SpeechBlock, voice: String, client: SpeechServerClient) async throws -> WAVAudio {
        let text = block.text
        let primary = LanguageTag.primary(block.language)
        var best: (audio: WAVAudio, fault: Double)?
        // Always the same seeds: same text, same audio.
        for attempt in 0..<Self.attempts {
            do {
                let audio = try WAVAudio(
                    try await client.speak(
                        text, voice: voice, language: Self.languages.contains(primary) ? primary : nil,
                        seed: best == nil ? 42 : 42 + attempt * 1000, maxSeconds: Self.maxSeconds(text)))
                let fault = Self.fault(seconds: audio.duration, text: text)
                if best.map({ fault < $0.fault }) ?? true { best = (audio, fault) }
                if fault == 0 { break }
            } catch {
                try Task.checkCancellation()
                let isLast = attempt == Self.attempts - 1
                switch error {
                case let error as SpeechServerClient.Rejection:
                    guard error.canPass, !isLast else { throw SpeechServerError.failed(error.message) }
                case SpeechServerError.unreachable where !isLast:
                    // Wi-Fi may be back in a moment. If not, the next attempt says so.
                    try await Task.sleep(for: .seconds(client.retryDelay))
                    continue
                default: throw error
                }
                if attempt > 0 { try await Task.sleep(for: .seconds(client.retryDelay)) }
                do {
                    try await client.prepare()
                } catch let error as SpeechServerClient.Rejection {
                    throw SpeechServerError.failed(error.message)
                }
            }
        }
        guard let best else { throw SpeechError.synthesisFailed("The server produced no audio") }
        return best.audio
    }

    /// Below this many characters per second, the model has lost its way. Normal are 12 to 16.
    private static let slowest = 8.0, fastest = 22.0

    static func maxSeconds(_ text: String) -> Double { Double(text.count) / (slowest - 1) + 4 }

    /// 0 if the length fits the text, otherwise how far off it is.
    static func fault(seconds: Double, text: String) -> Double {
        // Pauses weigh more in short texts.
        let count = Double(text.count), slack = count < 80 ? 3.0 : 0
        let longest = count / slowest + slack, shortest = max(0.1, count / (count < 80 ? 40 : fastest))
        if seconds > longest { return seconds / longest - 1 }
        return seconds < shortest ? shortest / max(seconds, 0.01) - 1 : 0
    }
}

/// Several sentences that are spoken in one go. The model needs context to sound natural, but gets lost in long texts.
struct SpeechBlock {
    struct Word: Equatable {
        /// Index in the part's segments.
        var segment: Int
        /// In the segment's text.
        var range: TextSpan
        var spoken: String
    }
    var sentences: [[Word]]
    var language: String
    var pauseAfter: Double

    static let limit = 700
    /// A paragraph's end is a good place to stop from here on.
    private static let enough = 350

    var text: String {
        sentences.map { SupertonicText.ended($0.map(\.spoken).joined(separator: " "), with: ".") }
            .joined(separator: " ")
    }
    private var length: Int { sentences.joined().reduce(0) { $0 + $1.spoken.count + 1 } }

    static func blocks(for part: SpeechPart) -> [SpeechBlock] {
        var blocks: [SpeechBlock] = []
        for sentence in sentences(of: part) {
            if let last = blocks.last, last.length + sentence.length <= limit,
                LanguageTag.samePrimary(last.language, sentence.language),
                last.pauseAfter < SpeechPlanner.headingPause,
                last.pauseAfter < SpeechPlanner.paragraphPause || last.length < enough
            {
                blocks[blocks.count - 1].sentences += sentence.sentences
                blocks[blocks.count - 1].pauseAfter = sentence.pauseAfter
            } else {
                blocks.append(sentence)
            }
        }
        return blocks
    }

    /// Foreign words stay in their sentence: the model knows them, and a request of their own would tear it apart.
    private static func sentences(of part: SpeechPart) -> [SpeechBlock] {
        var result: [SpeechBlock] = []
        var words: [Word] = []
        var lengths: [String: Int] = [:]
        for (index, segment) in part.segments.enumerated() {
            words += SpokenForm.tokens(segment.text, language: segment.language).map {
                Word(segment: index, range: $0.range, spoken: $0.spoken)
            }
            lengths[segment.language, default: 0] += segment.text.count
            guard segment.pauseAfter > 0 || index == part.segments.count - 1 else { continue }
            let language = lengths.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? segment.language
            var pieces = pieces(of: words)
            let last = pieces.popLast()
            result += pieces.map { SpeechBlock(sentences: [$0], language: language, pauseAfter: 0.05) }
            if let last {
                result.append(SpeechBlock(sentences: [last], language: language, pauseAfter: segment.pauseAfter))
            }
            (words, lengths) = ([], [:])
        }
        return result
    }

    /// Cuts sentences longer than a block, after punctuation if there is any in the second half.
    private static func pieces(of words: [Word]) -> [[Word]] {
        var pieces: [[Word]] = []
        var rest = words[...]
        while !rest.isEmpty {
            var length = 0
            let fitting = rest.prefix {
                length += $0.spoken.count + 1
                return length <= limit
            }
            if fitting.count == rest.count {
                pieces.append(Array(rest))
                break
            }
            let mark = fitting.dropFirst(fitting.count / 2).lastIndex { $0.spoken.last.map(",;:–—".contains) ?? false }
            let end = mark.map { $0 + 1 } ?? max(fitting.endIndex, rest.startIndex + 1)
            pieces.append(Array(rest[..<end]))
            rest = rest[end...]
        }
        return pieces
    }
}

/// Samples of a 16-bit PCM WAV file, first channel only.
struct WAVAudio {
    var samples: [Float]
    var sampleRate: Double
    var duration: Double { Double(samples.count) / sampleRate }

    init(_ data: Data) throws {
        let bytes = [UInt8](data)
        func number(_ offset: Int, _ size: Int) -> Int {
            (0..<size).reduce(0) { $0 | Int(bytes[offset + $1]) << (8 * $1) }
        }
        func tag(_ offset: Int) -> String { String(decoding: bytes[offset..<offset + 4], as: UTF8.self) }
        guard bytes.count > 12, tag(0) == "RIFF", tag(8) == "WAVE" else {
            throw SpeechServerError.failed("Not a WAV file")
        }
        var (channels, rate) = (0, 0)
        var offset = 12
        while offset + 8 <= bytes.count {
            let start = offset + 8
            // Streamed files claim to be endless.
            let size = min(number(offset + 4, 4), bytes.count - start)
            if tag(offset) == "fmt ", size >= 16 {
                guard number(start, 2) == 1, number(start + 14, 2) == 16 else { break }
                (channels, rate) = (number(start + 2, 2), number(start + 4, 4))
            } else if tag(offset) == "data", channels > 0, rate > 0 {
                samples = stride(from: start, to: start + size - 2 * channels + 1, by: 2 * channels).map {
                    Float(Int16(truncatingIfNeeded: number($0, 2))) / 32_768
                }
                sampleRate = Double(rate)
                return
            }
            offset = start + size + size % 2
        }
        throw SpeechServerError.failed("Unexpected audio format")
    }
}
