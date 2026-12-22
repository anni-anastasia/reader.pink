import Foundation
import ReaderAudio

/// All voices the app offers: the neural ones that ship with it, those installed in iOS, and those of the user's server.
@MainActor
enum AppVoices {
    /// Shared, so that a preview does not load the models a second time.
    static let renderer = SpeechRenderer(
        supertonic: Bundle.main.url(forResource: "Supertonic", withExtension: nil)
            .flatMap { SupertonicRenderer(directory: $0) })

    /// The neural voices were compared with Apple's for these languages only. Elsewhere Apple's come first.
    private static let preferred: Set<String> = ["de", "en"]

    /// These need a connection to the user's speech server.
    static func isRemote(_ id: String) -> Bool { id.hasPrefix(UnslothRenderer.prefix) }
    /// Voices that ship with the app.
    static func isNeural(_ id: String) -> Bool { id.hasPrefix(SupertonicRenderer.prefix) }

    static func voices(for language: String) -> [Voice] {
        local(language) + (renderer.unsloth.server == nil ? [] : UnslothRenderer.voices(for: language))
    }

    private static func local(_ language: String) -> [Voice] {
        let neural = renderer.supertonic == nil ? [] : SupertonicRenderer.voices(for: language)
        let system = VoiceCatalog.voices(for: language)
        return preferred.contains(String(language.prefix(2))) ? neural + system : system + neural
    }

    /// `id` if it speaks `language`, otherwise the best voice for it. Text only goes to a server if the user picks
    /// one of its voices.
    static func best(for language: String, preferred id: String?) -> Voice? {
        if let id, let voice = voices(for: language).first(where: { $0.id == id }) { return voice }
        let all = local(language)
        guard let first = all.first, !isNeural(first.id) else { return all.first }
        return VoiceCatalog.best(for: language, preferred: nil)
    }

    static func rates(_ id: String?) -> ClosedRange<Double> {
        guard let id else { return 0.7...1.6 }
        return isRemote(id) ? UnslothRenderer.rates : isNeural(id) ? SupertonicRenderer.rates : 0.7...1.6
    }

    static func name(_ id: String) -> String? {
        if isRemote(id) { return UnslothRenderer.name(id) }
        guard isNeural(id) else { return VoiceCatalog.all().first { $0.id == id }?.name }
        let name = id.dropFirst(SupertonicRenderer.prefix.count)
        return localized(name.hasPrefix("F") ? "voice.female" : "voice.male", Int(name.dropFirst()) ?? 0)
    }
    static func name(_ voice: Voice) -> String { name(voice.id) ?? voice.name }

    static func detail(_ voice: Voice) -> String {
        let kind =
            isRemote(voice.id)
            ? "voice.server" : isNeural(voice.id) ? "voice.neural" : "voice.quality.\(voice.quality.rawValue)"
        return "\(languageName(voice.language)) · \(localized(kind))"
    }
}
