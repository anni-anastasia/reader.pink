import Foundation
import ReaderModels

/// Address and API key of the user's own server that speaks for the app.
public struct SpeechServer: Hashable, Sendable {
    public enum AddressError: Error { case invalid, insecure }

    public let url: URL
    public let key: String

    /// Accepts what people type: "tts.example.com", "https://tts.example.com/v1/", "192.168.1.5:8890". Without a scheme,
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
    /// The key is valid, but may not switch models.
    case insufficientKey
    /// Something answers at the address, but no speech server.
    case notASpeechServer
    /// A chat on the server didn't end in time.
    case busy
    /// Trouble on the server that may pass, in its own words.
    case unavailable(String)
    /// Trying again won't help. The server's own words.
    case failed(String)

    /// Whether the same request may work later.
    public var canPass: Bool {
        switch self {
        case .unreachable, .busy, .unavailable: true
        case .notConfigured, .unauthorized, .insufficientKey, .notASpeechServer, .failed: false
        }
    }
}

/// Talks to the speech server. It speaks eight texts at a time, lets further requests wait, and takes care of its
/// models by itself.
struct SpeechServerClient: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, Int)

    let server: SpeechServer
    var transport: Transport = Self.network
    /// Seconds until the second attempt; later ones wait longer.
    var retryDelay = 5.0

    // MARK: Requests

    /// Checks address and key without starting anything on the server.
    func check() async throws {
        struct Voices: Decodable { var voices: [String] }
        do {
            let data = try await perform(request("v1/audio/voices", timeout: 20))
            guard (try? JSONDecoder().decode(Voices.self, from: data)) != nil else {
                throw SpeechServerError.notASpeechServer
            }
        } catch let error as Rejection {
            throw error.status == 404 ? SpeechServerError.notASpeechServer : error.asError
        }
    }

    /// One block of text as a WAV file.
    func speak(_ text: String, voice: String, language: String, seed: Int) async throws -> Data {
        struct Body: Encodable {
            var input: String, voice: String, language: String, seed: Int
            var response_format = "wav"
        }
        // The server itself waits up to ten minutes for a chat to end.
        var request = request("v1/audio/speech", timeout: 900)
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(Body(input: text, voice: voice, language: language, seed: seed))
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return try await perform(request)
    }

    /// Frees the graphics memory for chats. Without it, the server does so after a minute.
    func release() async throws {
        var request = request("v1/audio/release", timeout: 20)
        request.httpMethod = "POST"
        _ = try await perform(request)
    }

    // MARK: Plumbing

    /// An error status and what the server said about it.
    struct Rejection: Error {
        var status: Int
        var code: String?
        var message: String

        init(status: Int, body: Data) {
            struct Answer: Decodable {
                struct Details: Decodable { var message: String?, code: String? }
                var error: Details
            }
            let details = (try? JSONDecoder().decode(Answer.self, from: body))?.error
            self.status = status
            code = details?.code
            message = String((details?.message ?? "HTTP \(status)").prefix(200))
        }

        var asError: SpeechServerError {
            switch (status, code) {
            case (_, "chat_active"), (_, "busy"): .busy
            // The server has already tried this text several times.
            case (_, "synthesis_failed"): .failed(message)
            case (500..., _), (429, _): .unavailable(message)
            default: .failed(message)
            }
        }
    }

    private func request(_ path: String, timeout: Double) -> URLRequest {
        URLRequest(url: server.url.appendingPathComponent(path), timeoutInterval: timeout)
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
        case 401: throw SpeechServerError.unauthorized
        case 403: throw SpeechServerError.insufficientKey
        default: throw Rejection(status: status, body: data)
        }
    }

    /// No cookies, no cache, and no redirects: those could carry the key to another server.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 1200
        // The default is 4 on iOS, half of what the server speaks at once.
        configuration.httpMaximumConnectionsPerHost = 32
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
