import Foundation
import Observation
import ReaderAudio
import ReaderModels
import UIKit

/// What a voice test measured. Saved as JSON so that it can be shared or fetched with a Mac.
struct VoiceTestReport: Codable, Equatable {
    struct Sample: Codable, Equatable, Identifiable {
        var id: Int
        var text: String
        var file: String
        /// Length of the audio and the time it took to make, in seconds.
        var duration: Double
        var renderTime: Double
        var wordCount: Int
        /// Nil if the recognizer was not available or understood nothing.
        var heard: String?
        var errors: Int?
        var differences: [WordComparison.Difference] = []
        var loudness: Double
        var issues: [AudioCheck.Issue]
    }
    struct VoiceResult: Codable, Equatable, Identifiable {
        var id: String
        var name: String
        /// Time until the first short sentence is done, with nothing loaded before.
        var startTime: Double
        /// Highest memory use of the whole app while rendering, in MB.
        var peakMemory: Double
        /// `ProcessInfo.ThermalState` after rendering.
        var thermalState: Int
        var samples: [Sample]
        var error: String?

        /// Seconds of audio made per second.
        var speed: Double? {
            let time = samples.reduce(0) { $0 + $1.renderTime }
            return time > 0 ? samples.reduce(0) { $0 + $1.duration } / time : nil
        }
        /// Share of words the recognizer did not understand as written.
        var errorRate: Double? {
            let checked = samples.filter { $0.errors != nil }
            let words = checked.reduce(0) { $0 + $1.wordCount }
            return words > 0 ? Double(checked.reduce(0) { $0 + ($1.errors ?? 0) }) / Double(words) : nil
        }
    }

    enum State: String, Codable { case running, cancelled, complete }

    var date: Date
    var device: String
    var system: String
    var language: String
    var isTranscribed: Bool
    var state = State.running
    /// The voice being tested.
    var current: String?
    var voices: [VoiceResult]
}

/// Lets voices read fixed sentences, and measures speed, memory, and how well the result is understood.
@Observable
@MainActor
final class VoiceTest {
    typealias Transcribe = @MainActor (URL) async -> String?

    private(set) var report: VoiceTestReport?
    private(set) var progress: Double?
    private(set) var currentVoice: String?
    private var task: Task<Void, Never>?

    var isRunning: Bool { task != nil }

    private let directory: URL
    private let renderer: any PartRendering
    private let makeTranscribe: @MainActor (String) async -> Transcribe?
    var reportURL: URL { directory.appendingPathComponent("report.json") }

    init(
        directory: URL, renderer: any PartRendering,
        transcriber: @escaping @MainActor (String) async -> Transcribe? = Transcriber.make
    ) {
        self.directory = directory
        self.renderer = renderer
        makeTranscribe = transcriber
        report = (try? Data(contentsOf: reportURL)).flatMap {
            try? JSONDecoder.report.decode(VoiceTestReport.self, from: $0)
        }
    }

    /// The default voice and the best one of the other kind, or all. Only voices that run on this device.
    static func voices(for language: String, all: Bool, preferred: String?) -> [Voice] {
        let voices = AppVoices.voices(for: language).filter { !AppVoices.isRemote($0.id) }
        let preferred = voices.contains { $0.id == preferred } ? preferred : nil
        guard !all, let first = AppVoices.best(for: language, preferred: preferred) else { return voices }
        let isNeural = AppVoices.isNeural(first.id)
        let other =
            isNeural
            ? VoiceCatalog.best(for: language, preferred: nil)
            : voices.first { AppVoices.isNeural($0.id) }
        return [first] + (other.map { [$0] } ?? [])
    }

    func start(language: String, voices: [Voice]) {
        guard task == nil, !voices.isEmpty else { return }
        progress = 0
        task = Task {
            // The display going off would suspend the app and spoil the timing.
            UIApplication.shared.isIdleTimerDisabled = true
            await run(language: language, voices: voices)
            UIApplication.shared.isIdleTimerDisabled = false
            progress = nil
            currentVoice = nil
            task = nil
        }
    }

    func cancel() { task?.cancel() }

    func audioURL(_ sample: VoiceTestReport.Sample) -> URL? {
        let url = directory.appendingPathComponent(sample.file)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    // MARK: Running

    private func run(language: String, voices: [Voice]) async {
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var excluded = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? excluded.setResourceValues(values)

        report = nil
        let transcribe = await makeTranscribe(language)
        report = VoiceTestReport(
            date: .now, device: Self.deviceModel, system: UIDevice.current.systemVersion, language: language,
            isTranscribed: transcribe != nil, voices: [])
        for (index, voice) in voices.enumerated() {
            guard !Task.isCancelled else { return finish(.cancelled) }
            currentVoice = AppVoices.name(voice)
            report?.current = voice.id
            save()
            var result = VoiceTestReport.VoiceResult(
                id: voice.id, name: AppVoices.name(voice), startTime: 0, peakMemory: 0, thermalState: 0, samples: [])
            do {
                try await test(voice, language: language, number: index, transcribe: transcribe, result: &result) {
                    self.progress = (Double(index) + $0) / Double(voices.count)
                }
            } catch {
                // Half a result would not be comparable.
                if Task.isCancelled { return finish(.cancelled) }
                result.error = error.localizedDescription
            }
            report?.voices.append(result)
            save()
        }
        finish(.complete)
    }

    private func test(
        _ voice: Voice, language: String, number: Int, transcribe: Transcribe?,
        result: inout VoiceTestReport.VoiceResult, onProgress: (Double) -> Void
    ) async throws {
        let sentences = Self.sentences(language)
        let steps = Double(sentences.count * (transcribe == nil ? 1 : 2))
        await (renderer as? SpeechRenderer)?.supertonic?.unload()
        let memory = MemoryPeak()
        defer { memory.stop() }
        let warmUp = directory.appendingPathComponent("start.m4a")
        defer { try? FileManager.default.removeItem(at: warmUp) }
        result.startTime = try await render(
            language.hasPrefix("de") ? "Guten Morgen." : "Good morning.", language, voice, to: warmUp)

        // All sentences first, so that the recognizer neither slows the voice down nor counts as its memory.
        for (index, text) in sentences.enumerated() {
            let file = "\(number)-\(index).m4a"
            let url = directory.appendingPathComponent(file)
            let time = try await render(text, language, voice, to: url)
            let check = try await Task.detached { try AudioCheck(url: url) }.value
            let words = WordComparison(expected: text, heard: "", language: language).wordCount
            result.samples.append(
                .init(
                    id: index, text: text, file: file, duration: check.duration, renderTime: time, wordCount: words,
                    loudness: check.loudness, issues: check.issues))
            onProgress(Double(index + 1) / steps)
        }
        result.peakMemory = memory.stop()
        result.thermalState = ProcessInfo.processInfo.thermalState.rawValue

        guard let transcribe else { return }
        for index in result.samples.indices {
            try Task.checkCancellation()
            let sample = result.samples[index]
            if let heard = await transcribe(directory.appendingPathComponent(sample.file)) {
                let comparison = WordComparison(expected: sample.text, heard: heard, language: language)
                result.samples[index].heard = heard
                result.samples[index].errors = comparison.errors
                result.samples[index].differences = comparison.differences
            }
            onProgress(Double(sentences.count + index + 1) / steps)
        }
        try Task.checkCancellation()
    }

    /// Renders the way audiobooks are made. Returns the seconds it took.
    private func render(_ text: String, _ language: String, _ voice: Voice, to url: URL) async throws -> Double {
        let chapter = ChapterText(spineIndex: 0, blocks: [TextBlock(index: 0, text: text)])
        guard let part = SpeechPlanner(bookLanguage: language, rules: []).parts(for: chapter).first else { return 0 }
        let clock = ContinuousClock(), start = clock.now
        _ = try await renderer.render(part, voiceId: voice.id, rate: 1, to: url)
        return (clock.now - start) / .seconds(1)
    }

    private func finish(_ state: VoiceTestReport.State) {
        report?.state = state
        report?.current = nil
        save()
    }

    private func save() {
        guard let report, let data = try? JSONEncoder.report.encode(report) else { return }
        try? data.write(to: reportURL, options: .atomic)
    }

    private static var deviceModel: String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    // MARK: Sentences

    /// Umlauts, dialogue, numbers, compounds, old spelling, and one paragraph as it appears in books.
    static func sentences(_ language: String) -> [String] {
        guard language.hasPrefix("de") else {
            return [
                "It was late in the evening when she crossed the bridge into the old town.",
                "“Why didn't you tell me?” he shouted, and slammed the door behind him.",
                "The lighthouse keeper thought about the weather through the whole rough voyage.",
                "Nobody could remember who had planted the three crooked apple trees by the river.",
                "The flat was on the fourth floor, and in winter the wind blew through every crack. Even so, she loved the narrow room with its view over the roofs. In the mornings she sat at the window, drank her coffee, and watched the city wake up. Sometimes a neighbour waved to her, and sometimes only the snow fell silently into the yard.",
            ]
        }
        return [
            "Es war spät am Abend, als sie über die Brücke in die alte Stadt kam.",
            "Der Müller grüßte freundlich und fragte, ob die Überfahrt heute noch möglich sei.",
            "„Warum hast du mir nichts gesagt?“, rief er und schlug die Tür hinter sich zu.",
            "Am 3. März 1912 fuhr der Zug um 14:35 Uhr nach Köln ab.",
            "Die Geschwindigkeitsbeschränkung auf der Donaubrücke ärgerte vor allem die Taxifahrer.",
            "Er wußte, daß der Schlüssel quer über dem Schloß lag.",
            "Als Gregor Samsa eines Morgens aus unruhigen Träumen erwachte, fand er sich in seinem Bett zu einem ungeheueren Ungeziefer verwandelt.",
            "Die Wohnung lag im vierten Stock, und im Winter zog der Wind durch alle Ritzen. Trotzdem liebte sie das schmale Zimmer mit dem Blick über die Dächer. Morgens saß sie am Fenster, trank ihren Kaffee und sah zu, wie die Stadt erwachte. Manchmal winkte ihr ein Nachbar zu, manchmal fiel nur der Schnee lautlos in den Hof.",
        ]
    }

    // MARK: Launch from a Mac

    /// `-voicetest de` runs the test right after the start, `-voicetest-all YES` with all voices.
    static var launchLanguage: String? {
        UserDefaults.standard.string(forKey: "voicetest").flatMap { ["de", "en"].contains($0) ? $0 : nil }
    }
    static var launchesAll: Bool { UserDefaults.standard.bool(forKey: "voicetest-all") }
}

/// Watches the app's memory footprint, the number iOS uses to decide when to end an app.
@MainActor
private final class MemoryPeak {
    private var peak = 0.0
    private var task: Task<Void, Never>?

    init() {
        task = Task { [weak self] in
            while !Task.isCancelled {
                self?.sample()
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }
    @discardableResult func stop() -> Double {
        sample()
        task?.cancel()
        return peak
    }
    private func sample() {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<natural_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        if status == KERN_SUCCESS { peak = max(peak, Double(info.phys_footprint) / 1_000_000) }
    }
}

extension JSONEncoder {
    fileprivate static var report: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}
extension JSONDecoder {
    fileprivate static var report: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
