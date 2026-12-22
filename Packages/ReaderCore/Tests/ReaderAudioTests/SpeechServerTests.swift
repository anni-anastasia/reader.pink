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

    /// The model can't read "Kapitel 1", but always gets "Kapitel eins" right.
    @Test func chapterNumbersAreWrittenOut() throws {
        let blocks = SpeechBlock.blocks(for: try part([TextBlock(index: 0, text: "Kapitel 1", kind: .heading)]))
        #expect(blocks.map(\.text) == ["Kapitel eins."])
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
        #expect(ServerRenderer.fault(seconds: 30, text: text) == 0)
        #expect(ServerRenderer.fault(seconds: 200, text: text) > ServerRenderer.fault(seconds: 60, text: text))
        #expect(ServerRenderer.fault(seconds: 5, text: text) > 0)
        #expect(ServerRenderer.fault(seconds: 2, text: "Ja.") == 0)
        #expect(ServerRenderer.fault(seconds: Double(text.count) / 20, text: text) > 0)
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

/// Answers like the speech server.
private final class FakeServer: Sendable {
    struct State {
        var isDown = false
        var isWebsite = false
        /// Requests that fail before the connection is back.
        var dropped = 0
        /// Answers before it works.
        var errors: [(status: Int, code: String)] = []
        var paths: [String] = []
        var seeds: [Int] = []
        var languages: [String] = []
        var running = 0
        var mostRunning = 0
        /// Seconds of audio per request, then what fits the text.
        var lengths: [Double] = []
        var key = "secret"
    }
    let state: Mutex<State>
    init(_ state: State = State()) { self.state = Mutex(state) }

    var client: SpeechServerClient {
        get throws {
            SpeechServerClient(
                server: try SpeechServer(address: "https://tts.example.com", key: "secret"),
                transport: { try await self.answer($0) }, retryDelay: 0.01)
        }
    }

    func renderer() throws -> ServerRenderer {
        let client = try client
        return ServerRenderer(server: client.server) { _ in client }
    }

    private func answer(_ request: URLRequest) async throws -> (Data, Int) {
        state.withLock {
            $0.running += 1
            $0.mostRunning = max($0.mostRunning, $0.running)
        }
        defer { state.withLock { $0.running -= 1 } }
        try await Task.sleep(for: .milliseconds(20))
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        return try state.withLock { state in
            let path = "\(request.httpMethod ?? "") \(request.url?.path ?? "")"
            state.paths.append(path)
            if state.dropped > 0 {
                state.dropped -= 1
                throw URLError(.networkConnectionLost)
            }
            if state.isDown { throw URLError(.cannotConnectToHost) }
            if state.isWebsite { return (Data("<html>".utf8), 200) }
            guard request.value(forHTTPHeaderField: "Authorization") == "Bearer " + state.key else {
                return (Self.error("invalid_api_key"), 401)
            }
            if !state.errors.isEmpty {
                let error = state.errors.removeFirst()
                return (Self.error(error.code), error.status)
            }
            switch path {
            case "GET /v1/audio/voices": return (Data(#"{"voices":["dylan"],"default":"dylan"}"#.utf8), 200)
            case "POST /v1/audio/release": return (Data("{}".utf8), 200)
            case "POST /v1/audio/speech":
                #expect(body["voice"] as? String == "eric" && body["response_format"] as? String == "wav")
                state.seeds.append(body["seed"] as? Int ?? -1)
                state.languages.append(body["language"] as? String ?? "")
                let text = body["input"] as? String ?? ""
                return (
                    wav(seconds: state.lengths.isEmpty ? Double(text.count) / 14 : state.lengths.removeFirst()), 200
                )
            default: return (Data("{}".utf8), 404)
            }
        }
    }

    private static func error(_ code: String) -> Data {
        Data(#"{"error":{"message":"Says \#(code)","type":"x","code":"\#(code)","param":null}}"#.utf8)
    }
}

@Suite struct ServerRendererTests {
    private let text = String(repeating: "Er ging langsam durch den dunklen Wald nach Hause. ", count: 4)

    @discardableResult
    private func render(_ server: FakeServer, blocks: [TextBlock]? = nil) async throws -> RenderedPart {
        let directory = try TemporaryDirectory()
        let chapter = ChapterText(spineIndex: 0, blocks: blocks ?? [TextBlock(index: 0, text: text)])
        let part = try #require(SpeechPlanner(bookLanguage: "de", rules: []).parts(for: chapter).first)
        do {
            let result = try await SpeechRenderer(supertonic: nil, server: server.renderer())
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
        let server = FakeServer()
        let result = try await render(server)
        #expect(server.state.withLock { $0.paths } == ["POST /v1/audio/speech"])
        #expect(server.state.withLock { $0.languages } == ["de"])
        #expect(result.marks.count == 36)
        #expect(result.marks.first.map { substring(text, $0.range) } == "Er")
        #expect(result.marks.last.map { substring(text, $0.range) } == "Hause")
        #expect(zip(result.marks, result.marks.dropFirst()).allSatisfy { $0.time <= $1.time })
        #expect(result.marks.allSatisfy { $0.time <= result.duration })
    }

    @Test func speaksBlocksAtOnceAndKeepsTheirOrder() async throws {
        let server = FakeServer()
        let blocks = (0..<4).map {
            TextBlock(index: $0, text: $0 % 2 == 0 ? "Der Brief" : text, kind: $0 % 2 == 0 ? .heading : .paragraph)
        }
        let result = try await render(server, blocks: blocks)
        #expect(server.state.withLock { $0.mostRunning } == 3)
        #expect(result.marks.map(\.blockIndex) == result.marks.map(\.blockIndex).sorted())
        #expect(Set(result.marks.map(\.blockIndex)) == [0, 1, 2, 3])
        #expect(zip(result.marks, result.marks.dropFirst()).allSatisfy { $0.time <= $1.time })
    }

    @Test func survivesALostConnectionAndPassingTrouble() async throws {
        let server = FakeServer(.init(dropped: 2))
        try await render(server)
        #expect(server.state.withLock { $0.seeds } == [42])
        try await render(FakeServer(.init(errors: [(503, "engine_start_failed"), (503, "studio_unreachable")])))
    }

    @Test func triesAgainWithAnotherSeedWhenTheLengthIsWrong() async throws {
        let server = FakeServer(.init(lengths: [60, 1]))
        let result = try await render(server)
        #expect(server.state.withLock { $0.seeds } == [42, 2042, 3042])
        #expect((10...20).contains(result.duration))
    }

    @Test func reportsWhatIsWrong() async throws {
        func expect(_ expected: SpeechServerError, requests: Int, _ state: FakeServer.State) async {
            let server = FakeServer(state)
            await #expect(throws: expected) { try await render(server) }
            #expect(server.state.withLock { $0.paths.count } == requests)
        }
        await expect(.unauthorized, requests: 1, .init(key: "other"))
        await expect(.unreachable, requests: 3, .init(isDown: true))
        await expect(.insufficientKey, requests: 1, .init(errors: [(403, "insufficient_key")]))
        await expect(.failed("Says unknown_voice"), requests: 1, .init(errors: [(400, "unknown_voice")]))
        await expect(.failed("Says synthesis_failed"), requests: 1, .init(errors: [(502, "synthesis_failed")]))
        await expect(.busy, requests: 1, .init(errors: [(503, "chat_active")]))
        await expect(
            .unavailable("Says studio_error"), requests: 3,
            .init(errors: [(503, "studio_error"), (503, "studio_error"), (503, "studio_error")]))
        let part = SpeechPart(
            index: 0, segments: [.init(blockIndex: 0, range: TextSpan(start: 0, end: 2), text: "Ja", language: "de")])
        await #expect(throws: SpeechServerError.notConfigured) {
            _ = try await SpeechRenderer(supertonic: nil)
                .render(part, voiceId: "unsloth.eric", rate: 1, to: URL(filePath: "/tmp/never.m4a"))
        }
        #expect(
            SpeechServerClient.Rejection(status: 502, body: Data("<html>".utf8)).asError == .unavailable("HTTP 502"))
    }

    @Test func checksAddressAndKey() async throws {
        let server = FakeServer()
        try await server.client.check()
        #expect(server.state.withLock { $0.paths } == ["GET /v1/audio/voices"])
        await #expect(throws: SpeechServerError.unauthorized) { try await FakeServer(.init(key: "x")).client.check() }
        await #expect(throws: SpeechServerError.notASpeechServer) {
            try await FakeServer(.init(errors: [(404, "")])).client.check()
        }
        // Something else that answers with a web page.
        await #expect(throws: SpeechServerError.notASpeechServer) {
            try await FakeServer(.init(isWebsite: true)).client.check()
        }
    }

    @Test func freesTheServerOnlyForItsOwnVoices() async throws {
        let server = FakeServer()
        let renderer = SpeechRenderer(supertonic: nil, server: try server.renderer())
        #expect(
            renderer.partsAtOnce(voiceId: "unsloth.eric") > 1 && renderer.partsAtOnce(voiceId: "supertonic.F1") == 1)
        await renderer.finish(voiceId: "supertonic.F1")
        #expect(server.state.withLock { $0.paths }.isEmpty)
        await renderer.finish(voiceId: "unsloth.eric")
        #expect(server.state.withLock { $0.paths } == ["POST /v1/audio/release"])
    }

    /// Speed and stability with the real server: SPEECH_SERVER=http://… SPEECH_SERVER_KEY=… SPEECH_TEXT=/file.txt
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPEECH_SERVER"] != nil), .timeLimit(.minutes(30)))
    func realServer() async throws {
        let environment = ProcessInfo.processInfo.environment
        let server = try SpeechServer(
            address: environment["SPEECH_SERVER"] ?? "", key: environment["SPEECH_SERVER_KEY"] ?? "")
        try await ServerRenderer.check(server)
        let text = try String(contentsOfFile: environment["SPEECH_TEXT"] ?? "", encoding: .utf8)
        let blocks = text.split(separator: "\n").enumerated().map {
            TextBlock(index: $0.offset, text: String($0.element))
        }
        let parts = SpeechPlanner(bookLanguage: "de", rules: []).parts(for: ChapterText(spineIndex: 0, blocks: blocks))
        let renderer = ServerRenderer(server: server)
        let directory = try TemporaryDirectory()
        let start = Date()
        let seconds = try await withThrowingTaskGroup(of: Double.self) { group in
            var (sum, running) = (0.0, 0)
            for part in parts {
                if running == renderer.partsAtOnce(voiceId: nil) {
                    sum += try await group.next() ?? 0
                    running -= 1
                }
                running += 1
                group.addTask {
                    let url = directory.file("\(part.index).m4a")
                    let result = try await renderer.render(part, voiceId: "unsloth.dylan", rate: 1, to: url)
                    #expect(zip(result.marks, result.marks.dropFirst()).allSatisfy { $0.time <= $1.time })
                    return result.duration
                }
            }
            for try await duration in group { sum += duration }
            return sum
        }
        let elapsed = Date().timeIntervalSince(start)
        print(
            "\(parts.count) parts, \(text.count) characters, \(seconds) s audio in \(elapsed) s: \(seconds / elapsed)×")
        await renderer.finish(voiceId: nil)
    }

    @Test func offersVoicesForSupportedLanguagesOnly() {
        #expect(ServerRenderer.voices(for: "de-AT").first?.id == "unsloth.dylan")
        #expect(ServerRenderer.voices(for: "de-AT").count == 9)
        #expect(ServerRenderer.voices(for: "nl").isEmpty)
        #expect(ServerRenderer.name("unsloth.uncle_fu") == "Uncle Fu")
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
