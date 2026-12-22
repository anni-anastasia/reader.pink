import Foundation
import ReaderModels

/// Address and API key of an Unsloth Studio server that speaks for the app.
public struct SpeechServer: Hashable, Sendable {
    public enum AddressError: Error { case invalid, insecure }

    public let url: URL
    public let key: String

    /// Accepts what people type: "tts.example.com", "https://tts.example.com/v1/", "192.168.1.5:8888". Without a scheme,
    /// local addresses get http and others https. Plain http to the internet is refused, it would expose the key.
    public init(address: String, key: String) throws {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasScheme = address.contains("://")
        guard var parts = URLComponents(string: hasScheme ? address : "https://" + address),
            let host = parts.host, !host.isEmpty, let scheme = parts.scheme?.lowercased(),
            ["http", "https"].contains(scheme)
        else { throw AddressError.invalid }
        let isLocal = Self.isLocal(host)
        parts.scheme = hasScheme ? scheme : isLocal ? "http" : "https"
        if parts.scheme == "http", !isLocal { throw AddressError.insecure }
        (parts.user, parts.password, parts.query, parts.fragment) = (nil, nil, nil, nil)
        var path = parts.path
        while path.hasSuffix("/") { path.removeLast() }
        if path.hasSuffix("/v1") { path.removeLast(3) }
        parts.path = path
        guard let url = parts.url else { throw AddressError.invalid }
        self.url = url
        self.key = key.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func isLocal(_ host: String) -> Bool {
        let host = host.lowercased()
        if host == "localhost" || host.hasSuffix(".local") || host == "[::1]" || host == "::1" { return true }
        let numbers = host.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
        guard numbers.count == 4, let a = numbers[0], let b = numbers[1], numbers[2] != nil, numbers[3] != nil
        else { return false }
        return a == 10 || a == 127 || (a == 192 && b == 168) || (a == 172 && (16...31).contains(b))
            || (a == 169 && b == 254)
    }
}

public enum SpeechServerError: Error, Equatable {
    case notConfigured
    case unreachable
    case unauthorized
    /// Someone is using another model on the server.
    case busy
    /// The server's own words.
    case failed(String)
}

/// Talks to Unsloth Studio. The server works on one request at a time and holds one model at a time.
struct SpeechServerClient: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, Int)

    static let model = "audio-cpp/audio.cpp-gguf/Qwen3-TTS-12Hz-1.7B-CustomVoice-GGUF"
    static let variant = "Q8_0"

    let server: SpeechServer
    var transport: Transport = Self.network
    /// Seconds between attempts while the server is busy, and how often to try.
    var retryDelay = 5.0
    var busyAttempts = 24

    // MARK: Requests

    /// The active model, or nil.
    func activeModel() async throws -> String? {
        struct Status: Decodable { var active_model: String? }
        return try decode(Status.self, from: try await send("api/inference/status", timeout: 15)).active_model
    }

    /// Loads the speech model. Another model has to go first, because both don't fit into graphics memory. The server
    /// refuses that while it is answering a chat, so this waits.
    func prepare() async throws {
        struct Unload: Encodable { var model_path: String }
        struct Load: Encodable { var model_path = SpeechServerClient.model, gguf_variant = SpeechServerClient.variant }
        for attempt in 1... {
            let active = try await activeModel()
            if active == Self.model { return }
            do {
                if let active { _ = try await send("api/inference/unload", Unload(model_path: active), timeout: 60) }
                _ = try await send("api/inference/load", Load(), timeout: 600)
                return
            } catch let error as Rejection where error.isBusy {
                if attempt >= busyAttempts { throw SpeechServerError.busy }
                try await Task.sleep(for: .seconds(retryDelay))
            }
        }
    }

    /// One block of text as a WAV file. `maxSeconds` cuts the audio off, should the model not find an end.
    func speak(_ text: String, voice: String, language: String?, seed: Int, maxSeconds: Double) async throws -> Data {
        struct Request: Encodable {
            struct Message: Encodable { var role = "user", content: String }
            struct Options: Encodable { var voice: String, max_tokens: Int }
            var messages: [Message]
            var audio_language: String?
            var seed: Int
            /// Books don't belong into the server's history.
            var persist = false
            var audio_options: Options
        }
        struct Response: Decodable {
            struct Audio: Decodable { var data: Data }
            var model: String
            var audio: Audio
        }
        let request = Request(
            messages: [.init(content: text)], audio_language: language, seed: seed,
            // The model writes 12.5 frames per second.
            audio_options: .init(voice: voice, max_tokens: Int((maxSeconds * 12.5).rounded(.up))))
        let response = try decode(
            Response.self, from: try await send("v1/audio/generate", request, timeout: 600))
        // The server speaks with whatever speech model is loaded, and does not mention it otherwise.
        guard response.model == Self.model else { throw Rejection(status: 400, body: "No model loaded") }
        return response.audio.data
    }

    // MARK: Plumbing

    /// An error status and what the server said about it.
    struct Rejection: Error {
        var status: Int
        var body: String

        /// The readable part. "/v1" answers {"error": {"message"}}, "/api" {"detail"}.
        var message: String {
            struct Answer: Decodable {
                struct Details: Decodable { var message: String? }
                var error: Details?
                var detail: String?
            }
            let answer = try? JSONDecoder().decode(Answer.self, from: Data(body.utf8))
            return String((answer?.error?.message ?? answer?.detail ?? "HTTP \(status)").prefix(200))
        }
        var isBusy: Bool { status == 409 || body.contains("out_of_memory") }
        /// The speech model is gone or the server is in trouble. Both can pass; a wrong request does not.
        var canPass: Bool {
            isBusy || status >= 500 || status == 429 || body.localizedCaseInsensitiveContains("no model loaded")
                || body.contains("not an audio model")
        }
    }

    private func send(_ path: String, timeout: Double) async throws -> Data {
        try await perform(URLRequest(url: server.url.appendingPathComponent(path), timeoutInterval: timeout))
    }

    private func send(_ path: String, _ body: some Encodable, timeout: Double) async throws -> Data {
        var request = URLRequest(url: server.url.appendingPathComponent(path), timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return try await perform(request)
    }

    private func perform(_ request: URLRequest) async throws -> Data {
        var request = request
        request.setValue("Bearer " + server.key, forHTTPHeaderField: "Authorization")
        let data: Data, status: Int
        do {
            (data, status) = try await transport(request)
        } catch {
            try Task.checkCancellation()
            throw error is URLError ? SpeechServerError.unreachable : error
        }
        switch status {
        case 200..<300: return data
        case 401, 403: throw SpeechServerError.unauthorized
        default: throw Rejection(status: status, body: String(decoding: data.prefix(5000), as: UTF8.self))
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw SpeechServerError.failed("Unexpected answer")
        }
    }

    /// No cookies, no cache, and no redirects: those could carry the key to another server.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 900
        return URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }()

    private static let network: Transport = { request in
        let (data, response) = try await session.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest
        ) async -> URLRequest? { nil }
    }
}
