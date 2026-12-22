import AVFAudio
import Foundation

public enum VoiceQuality: Int, Codable, Sendable, Comparable {
    case basic, enhanced, premium

    public static func < (a: VoiceQuality, b: VoiceQuality) -> Bool { a.rawValue < b.rawValue }
}

public struct Voice: Identifiable, Hashable, Sendable {
    /// `AVSpeechSynthesisVoice.identifier`.
    public var id: String
    public var name: String
    /// BCP-47.
    public var language: String
    public var quality: VoiceQuality

    public init(id: String, name: String, language: String, quality: VoiceQuality) {
        self.id = id
        self.name = name
        self.language = language
        self.quality = quality
    }
}

public enum VoiceCatalog {
    /// Installed voices without the novelty ones (Bells, Zarvox, …).
    public static func all() -> [Voice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { !$0.voiceTraits.contains(.isNoveltyVoice) }
            .map(Voice.init(system:))
    }

    /// Voices of the same primary language: exact region first, then best quality first.
    public static func voices(for language: String) -> [Voice] { voices(for: language, in: all()) }

    /// `preferred` if it is installed and speaks `language`, otherwise the best installed voice.
    public static func best(for language: String, preferred: String?) -> Voice? {
        best(for: language, preferred: preferred, in: all())
    }

    public static func isInstalled(_ id: String) -> Bool { AVSpeechSynthesisVoice(identifier: id) != nil }

    // MARK: - Pure logic

    static func voices(for language: String, in all: [Voice]) -> [Voice] {
        let region = LanguageTag.region(language)
        func rank(_ voice: Voice) -> (Int, Int, Int, Int, String, String) {
            (
                LanguageTag.region(voice.language) == region ? 0 : 1, -voice.quality.rawValue, tier(voice),
                // The system reports the same quality for both, and replaces one by the other on its own.
                voice.id.contains(".super-compact.") ? 1 : 0, voice.name, voice.id
            )
        }
        return all.filter { LanguageTag.samePrimary($0.language, language) }.sorted { rank($0) < rank($1) }
    }

    static func best(for language: String, preferred: String?, in all: [Voice]) -> Voice? {
        let candidates = voices(for: language, in: all)
        if let preferred, let voice = candidates.first(where: { $0.id == preferred }) { return voice }
        // `min` keeps the first of equal elements, so the order of `voices(for:)` decides within a tier.
        return candidates.min { tier($0) < tier($1) }
    }

    private static let eloquenceNames: Set<String> = [
        "Eddy", "Flo", "Grandma", "Grandpa", "Reed", "Rocko", "Sandy", "Shelley",
    ]

    /// 0 natural, 1 old robotic Mac voices (Fred, Ralph, …), 2 Eloquence.
    private static func tier(_ voice: Voice) -> Int {
        if voice.id.contains(".eloquence.") { return 2 }
        if let first = voice.name.split(separator: " ").first, eloquenceNames.contains(String(first)) { return 2 }
        return voice.id.hasPrefix("com.apple.speech.synthesis.voice.") ? 1 : 0
    }
}

extension Voice {
    init(system voice: AVSpeechSynthesisVoice) {
        let quality: VoiceQuality =
            switch voice.quality {
            case .premium: .premium
            case .enhanced: .enhanced
            default: .basic
            }
        self.init(id: voice.identifier, name: voice.name, language: voice.language, quality: quality)
    }
}

enum LanguageTag {
    /// "de" for "de-AT", "de_DE", and "deu".
    static func primary(_ tag: String) -> String {
        let code = Locale.Language(identifier: tag).languageCode
        let primary = (code?.identifier(.alpha2) ?? code?.identifier ?? tag).lowercased()
        return primary == "no" ? "nb" : primary
    }

    static func samePrimary(_ a: String, _ b: String) -> Bool { primary(a) == primary(b) }

    /// The tag's region, or the most likely one ("en" → "US").
    static func region(_ tag: String) -> String? {
        let language = Locale.Language(identifier: tag)
        return language.region?.identifier
            ?? Locale.Language(identifier: language.maximalIdentifier).region?.identifier
    }
}
