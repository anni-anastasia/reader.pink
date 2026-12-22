import Foundation
import Observation
import ReaderAudio
import Security

/// The speech server the user has entered. The address is a normal setting, the API key lives in the keychain.
@Observable
@MainActor
final class SpeechServerStore {
    enum StoreError: Error { case keychain }
    private static let addressKey = "speech.server.address"

    private(set) var server: SpeechServer? { didSet { renderer.server = server } }
    private let defaults: UserDefaults
    private let renderer: ServerRenderer

    init(defaults: UserDefaults, renderer: ServerRenderer) {
        self.defaults = defaults
        self.renderer = renderer
        server = defaults.string(forKey: Self.addressKey).flatMap { address in
            Keychain.read(address).flatMap { try? SpeechServer(address: address, key: $0) }
        }
        renderer.server = server
    }

    func save(_ new: SpeechServer) throws {
        let address = new.url.absoluteString
        guard Keychain.write(new.key, for: address) else { throw StoreError.keychain }
        if let old = server?.url.absoluteString, old != address { Keychain.delete(old) }
        defaults.set(address, forKey: Self.addressKey)
        server = new
    }

    func remove() {
        if let server { Keychain.delete(server.url.absoluteString) }
        defaults.removeObject(forKey: Self.addressKey)
        server = nil
    }
}

/// One password per server address. Not synced, not in backups for other devices, and readable while the device is
/// locked, because audiobooks are also generated in the background.
private enum Keychain {
    private static func query(_ address: String) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword, kSecAttrService: "pink.reader.app.speech-server",
            kSecAttrAccount: address,
        ]
    }

    static func read(_ address: String) -> String? {
        var result: CFTypeRef?
        let query = query(address).merging([kSecReturnData: true]) { $1 }
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return (result as? Data).map { String(decoding: $0, as: UTF8.self) }
    }

    static func write(_ secret: String, for address: String) -> Bool {
        delete(address)
        let item = query(address).merging([
            kSecValueData: Data(secret.utf8), kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]) { $1 }
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func delete(_ address: String) { SecItemDelete(query(address) as CFDictionary) }
}

extension SpeechServerError: @retroactive LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .notConfigured: localized("server.error.notConfigured")
        case .unreachable: localized("server.error.unreachable")
        case .unauthorized: localized("server.error.unauthorized")
        case .busy: localized("server.error.busy")
        case .insufficientKey: localized("server.error.insufficientKey")
        case .notASpeechServer: localized("server.error.notASpeechServer")
        case .unavailable(let message), .failed(let message): localized("server.error.failed", message)
        }
    }
}
