import Foundation
import ReaderModels
import Synchronization
import Testing

@testable import ReaderAudio

@Suite struct SpeechServerTests {
    private func url(_ address: String) throws -> String {
        try SpeechServer(address: address, key: " k\n").url.absoluteString
    }

    @Test func understandsWhatPeopleType() throws {
        #expect(try url(" tts.example.com ") == "https://tts.example.com")
        #expect(try url("https://tts.example.com/v1/") == "https://tts.example.com")
        #expect(try url("https://example.com/studio/") == "https://example.com/studio")
        #expect(try url("192.168.1.5:8888") == "http://192.168.1.5:8888")
        #expect(try url("http://studio.local:8888") == "http://studio.local:8888")
        #expect(try url("https://user:pass@example.com?a=b#c") == "https://example.com")
        #expect(try SpeechServer(address: "a.de", key: " k\n").key == "k")
    }

    @Test func refusesBadAddresses() {
        for address in ["", "  ", "ftp://example.com", "https://", "file:///etc/hosts"] {
            #expect(throws: SpeechServer.AddressError.invalid) { try url(address) }
        }
        // The key would be readable on the way.
        for address in ["http://example.com", "http://172.32.0.1", "http://192.168.1.5.example.com"] {
            #expect(throws: SpeechServer.AddressError.insecure) { try url(address) }
        }
    }
}

@Suite struct SpeechBlockTests {
    private func part(_ blocks: [TextBlock]) throws -> SpeechPart {
        try #require(
            SpeechPlanner(bookLanguage: "de", rules: []).parts(for: ChapterText(spineIndex: 0, blocks: blocks)).first)
    }

    @Test func groupsSentencesUpToTheLimit() throws {
        let text = String(repeating: "Er ging langsam durch den dunklen Wald nach Hause. ", count: 30)
        let blocks = SpeechBlock.blocks(for: try part([TextBlock(index: 0, text: text)]))
        #expect(blocks.count == 3)
        #expect(blocks.allSatisfy { $0.text.count <= SpeechBlock.limit })
        #expect(blocks.map(\.text).joined(separator: " ") == text.trimmingCharacters(in: .whitespaces))
    }

    @Test func headingsStandAloneAndEndWithADot() throws {
        let blocks = SpeechBlock.blocks(
            for: try part([
                TextBlock(index: 0, text: "Der Brief", kind: .heading), TextBlock(index: 1, text: "Es war spät."),
            ]))
        #expect(blocks.map(\.text) == ["Der Brief.", "Es war spät."])
        #expect(blocks.map(\.pauseAfter) == [SpeechPlanner.headingPause, SpeechPlanner.paragraphPause])
    }

    @Test func foreignWordsStayInTheirSentence() throws {
        let text = "Er sagte good morning und ging."
        let run = LanguageRun(range: span(of: "good morning", in: text), language: "en")
        let blocks = SpeechBlock.blocks(for: try part([TextBlock(index: 0, text: text, languageRuns: [run])]))
        #expect(blocks.count == 1 && blocks.first?.language == "de" && blocks.first?.text == text)
        #expect(Set(blocks.flatMap { $0.sentences.joined().map(\.segment) }) == [0, 1, 2])
    }

    @Test func cutsEndlessSentences() throws {
        let text = String(repeating: "und dann ging er weiter, immer weiter ", count: 60) + "fort."
        let blocks = SpeechBlock.blocks(for: try part([TextBlock(index: 0, text: text)]))
        #expect(blocks.count > 2 && blocks.allSatisfy { $0.text.count <= SpeechBlock.limit + 1 })
        #expect(blocks.dropLast().allSatisfy { $0.text.hasSuffix(",") })
    }

    @Test func readsWAVAndRefusesOthers() throws {
        let audio = try WAVAudio(wav(seconds: 0.5))
        #expect(audio.sampleRate == 24_000 && audio.samples.count == 12_000)
        #expect((0.2...0.4).contains(audio.samples.max() ?? 0))
        #expect(throws: SpeechServerError.self) { try WAVAudio(Data("ID3 not a wav file at all".utf8)) }
        #expect(throws: SpeechServerError.self) { try WAVAudio(wav(seconds: 0.5).prefix(30)) }
    }

    @Test func noticesAudioThatCannotBeTheText() {
        let text = String(repeating: "Er ging heim. ", count: 30)
        #expect(UnslothRenderer.fault(seconds: 30, text: text) == 0)
        #expect(UnslothRenderer.fault(seconds: 200, text: text) > UnslothRenderer.fault(seconds: 60, text: text))
        #expect(UnslothRenderer.fault(seconds: 5, text: text) > 0)
        #expect(UnslothRenderer.fault(seconds: 2, text: "Ja.") == 0)
        #expect(UnslothRenderer.fault(seconds: UnslothRenderer.maxSeconds(text), text: text) > 0)
    }

    @Test func sentencesAreMatchedWithLongPauses() {
        // The second sentence has a pause inside that is not written, but the longer one ends the first sentence.
        func tone(_ seconds: Double) -> [Float] { (0..<Int(seconds * 24_000)).map { sin(Float($0) * 0.05) * 0.3 } }
        func silence(_ seconds: Double) -> [Float] { [Float](repeating: 0, count: Int(seconds * 24_000)) }
        let samples = tone(1) + silence(0.6) + tone(1) + silence(0.2) + tone(1)
        let starts = WordEstimate.starts(
            ofSentences: [["Guten", "Morgen."], ["Heute", "scheint", "wieder", "Sonne."]], in: samples,
            sampleRate: 24_000)
        #expect(starts.map(\.count) == [2, 4])
        #expect(abs(starts[1][0] - 1.6) < 0.03)
    }
}

/// Answers like Unsloth Studio, which holds one model at a time.
private final class FakeStudio: Sendable {
    struct State {
        var active: String?
        var isChatting = false
        var isDown = false
        /// Requests that fail before the connection is back.
        var dropped = 0
        var calls: [String] = []
        var seeds: [Int] = []
        /// Seconds of audio per request, then what fits the text.
        var lengths: [Double] = []
        var key = "secret"
    }
    let state: Mutex<State>
    init(_ state: State) { self.state = Mutex(state) }

    var calls: [String] { state.withLock { $0.calls } }

    func renderer() throws -> UnslothRenderer {
        UnslothRenderer(server: try SpeechServer(address: "https://tts.example.com", key: "secret")) { server in
            SpeechServerClient(
                server: server, transport: { try self.answer($0) }, retryDelay: 0.01, busyAttempts: 3)
        }
    }

    private func answer(_ request: URLRequest) throws -> (Data, Int) {
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        return try state.withLock { state in
            let path = request.url?.path ?? ""
            state.calls.append(path.split(separator: "/").last.map(String.init) ?? "")
            if state.dropped > 0 {
                state.dropped -= 1
                throw URLError(.networkConnectionLost)
            }
            if state.isDown { throw URLError(.cannotConnectToHost) }
            guard request.value(forHTTPHeaderField: "Authorization") == "Bearer " + state.key else {
                return (Data(#"{"detail":"Not authenticated"}"#.utf8), 401)
            }
            switch path {
            case "/api/inference/status":
                return (
                    try JSONSerialization.data(withJSONObject: ["active_model": state.active as Any? ?? NSNull()]), 200
                )
            case "/api/inference/unload":
                if state.isChatting { return (Data(#"{"detail":"active_generations"}"#.utf8), 409) }
                #expect(body["model_path"] as? String == state.active)
                state.active = nil
                return (Data("{}".utf8), 200)
            case "/api/inference/load":
                if state.active != nil { return (Data(#"{"detail":"out_of_memory"}"#.utf8), 400) }
                state.active = body["model_path"] as? String
                return (Data("{}".utf8), 200)
            case "/v1/audio/generate":
                guard state.active == SpeechServerClient.model else {
                    return (Data(#"{"error":{"message":"No model loaded.","code":null}}"#.utf8), 400)
                }
                #expect(body["persist"] as? Bool == false && body["audio_language"] as? String == "de")
                #expect((body["audio_options"] as? [String: Any])?["voice"] as? String == "eric")
                state.seeds.append(body["seed"] as? Int ?? -1)
                let text = (body["messages"] as? [[String: Any]])?.first?["content"] as? String ?? ""
                let seconds = state.lengths.isEmpty ? Double(text.count) / 14 : state.lengths.removeFirst()
                let audio = ["data": wav(seconds: seconds).base64EncodedString(), "format": "wav"]
                return (
                    try JSONSerialization.data(withJSONObject: ["model": SpeechServerClient.model, "audio": audio]), 200
                )
            default: return (Data("{}".utf8), 404)
            }
        }
    }
}

@Suite struct UnslothRendererTests {
    private let text = String(repeating: "Er ging langsam durch den dunklen Wald nach Hause. ", count: 4)

    @discardableResult
    private func render(_ studio: FakeStudio) async throws -> RenderedPart {
        let directory = try TemporaryDirectory()
        let chapter = ChapterText(spineIndex: 0, blocks: [TextBlock(index: 0, text: text)])
        let part = try #require(SpeechPlanner(bookLanguage: "de", rules: []).parts(for: chapter).first)
        do {
            let result = try await SpeechRenderer(supertonic: nil, unsloth: studio.renderer())
                .render(part, voiceId: "unsloth.eric", rate: 1, to: directory.file("a.m4a"))
            #expect(try directory.contents() == ["a.m4a"])
            #expect(abs(try TestAudio(directory.file("a.m4a")).duration - result.duration) < 0.1)
            return result
        } catch {
            #expect(try directory.contents().isEmpty)
            throw error
        }
    }

    @Test func marksEveryWord() async throws {
        let studio = FakeStudio(.init(active: SpeechServerClient.model))
        let result = try await render(studio)
        #expect(studio.calls == ["generate"])
        #expect(result.marks.count == 36)
        #expect(result.marks.first.map { substring(text, $0.range) } == "Er")
        #expect(result.marks.last.map { substring(text, $0.range) } == "Hause")
        #expect(zip(result.marks, result.marks.dropFirst()).allSatisfy { $0.time <= $1.time })
        #expect(result.marks.allSatisfy { $0.time <= result.duration })
    }

    @Test func replacesAnotherModel() async throws {
        let studio = FakeStudio(.init(active: "unsloth/chat"))
        try await render(studio)
        #expect(studio.calls == ["generate", "status", "unload", "load", "generate"])
    }

    @Test func survivesALostConnection() async throws {
        let studio = FakeStudio(.init(active: SpeechServerClient.model, dropped: 2))
        try await render(studio)
        #expect(studio.state.withLock { $0.seeds } == [42])
    }

    @Test func neverInterruptsAChat() async throws {
        let studio = FakeStudio(.init(active: "unsloth/chat", isChatting: true))
        await #expect(throws: SpeechServerError.busy) { try await render(studio) }
        #expect(!studio.calls.contains("load"))
        #expect(studio.state.withLock { $0.active } == "unsloth/chat")
    }

    @Test func triesAgainWithAnotherSeedWhenTheLengthIsWrong() async throws {
        let studio = FakeStudio(.init(active: SpeechServerClient.model, lengths: [60, 1]))
        let result = try await render(studio)
        #expect(studio.state.withLock { $0.seeds } == [42, 1042, 2042])
        #expect((10...20).contains(result.duration))
    }

    @Test func reportsWhatIsWrong() async throws {
        await #expect(throws: SpeechServerError.unauthorized) { try await render(FakeStudio(.init(key: "other"))) }
        await #expect(throws: SpeechServerError.unreachable) { try await render(FakeStudio(.init(isDown: true))) }
        let part = SpeechPart(
            index: 0, segments: [.init(blockIndex: 0, range: TextSpan(start: 0, end: 2), text: "Ja", language: "de")])
        await #expect(throws: SpeechServerError.notConfigured) {
            _ = try await SpeechRenderer(supertonic: nil)
                .render(part, voiceId: "unsloth.eric", rate: 1, to: URL(filePath: "/tmp/never.m4a"))
        }
        #expect(
            SpeechServerClient.Rejection(status: 400, body: #"{"error":{"message":"Bad text"}}"#).message == "Bad text")
        #expect(SpeechServerClient.Rejection(status: 502, body: "<html>").message == "HTTP 502")
    }

    @Test func offersVoicesForSupportedLanguagesOnly() {
        #expect(UnslothRenderer.voices(for: "de-AT").count == 9)
        #expect(UnslothRenderer.voices(for: "nl").isEmpty)
        #expect(UnslothRenderer.name("unsloth.uncle_fu") == "Uncle Fu")
    }
}

/// Four tones with pauses in between, 24 kHz.
private func wav(seconds: Double) -> Data {
    let count = Int(seconds * 24_000)
    func bytes<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
    var data = Data("RIFF".utf8) + bytes(UInt32(36 + count * 2)) + Data("WAVEfmt ".utf8) + bytes(UInt32(16))
    data += bytes(UInt16(1)) + bytes(UInt16(1)) + bytes(UInt32(24_000)) + bytes(UInt32(48_000))
    data += bytes(UInt16(2)) + bytes(UInt16(16)) + Data("data".utf8) + bytes(UInt32(count * 2))
    let samples = (0..<count).map { i -> Int16 in
        let position = Double(i) / Double(count) * 4
        return position - position.rounded(.down) > 0.88 ? 0 : Int16(sin(Double(i) * 0.05) * 9_000)
    }
    return data + samples.withUnsafeBytes { Data($0) }
}
