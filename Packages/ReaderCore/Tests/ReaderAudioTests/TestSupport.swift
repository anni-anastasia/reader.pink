import AVFAudio
import Foundation
import ReaderModels

@testable import ReaderAudio

// By name, because macOS replaces "super-compact" voices by "compact" ones, with new identifiers, at any time.
let anna = voiceId(named: "Anna", language: "de-DE")
let samantha = voiceId(named: "Samantha", language: "en-US")

private func voiceId(named name: String, language: String) -> String {
    VoiceCatalog.voices(for: language).first { $0.name.hasPrefix(name) && $0.language == language }?.id
        ?? "missing voice \(name)"
}

/// A directory that is removed when the value goes away.
final class TemporaryDirectory: Sendable {
    let url: URL
    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("ReaderAudio-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }

    func file(_ name: String) -> URL { url.appendingPathComponent(name) }
    /// Including hidden files.
    func contents() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: url.path).sorted() }
}

struct TestAudio {
    var samples: [Float]
    var sampleRate: Double
    var channels: Int
    var duration: Double { Double(samples.count) / sampleRate }

    init(_ url: URL) throws {
        let file = try AVAudioFile(forReading: url)
        sampleRate = file.processingFormat.sampleRate
        channels = Int(file.processingFormat.channelCount)
        samples = []
        while file.framePosition < file.length,
            let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 65_536)
        {
            try file.read(into: buffer)
            guard buffer.frameLength > 0, let data = buffer.floatChannelData else { break }
            samples += UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength))
        }
    }

    func level(from start: Double, to end: Double) -> Float {
        let low = max(0, Int(start * sampleRate)), high = min(samples.count, Int(end * sampleRate))
        guard low < high else { return 0 }
        return (samples[low..<high].reduce(0) { $0 + $1 * $1 } / Float(high - low)).squareRoot()
    }
}

func substring(_ text: String, _ span: TextSpan) -> String {
    (text as NSString).substring(with: NSRange(location: span.start, length: span.length))
}

/// The span of the first occurrence of `part`.
func span(of part: String, in text: String) -> TextSpan {
    let range = (text as NSString).range(of: part)
    return TextSpan(start: range.location, end: range.location + range.length)
}
