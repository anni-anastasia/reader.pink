import Testing

@testable import ReaderAudio

@Suite struct VoicesTests {
    private let installed = [
        Voice(id: "com.apple.eloquence.de-DE.Eddy", name: "Eddy", language: "de-DE", quality: .basic),
        Voice(id: "de.at", name: "Theresa", language: "de-AT", quality: .premium),
        Voice(id: "de.basic", name: "Anna", language: "de-DE", quality: .basic),
        Voice(id: "de.enhanced", name: "Petra", language: "de-DE", quality: .enhanced),
        Voice(id: "com.apple.speech.synthesis.voice.Fred", name: "Fred", language: "en-US", quality: .basic),
        Voice(id: "en.us", name: "Samantha", language: "en-US", quality: .basic),
        Voice(id: "en.gb", name: "Daniel", language: "en-GB", quality: .basic),
        Voice(id: "com.apple.eloquence.fi-FI.Flo", name: "Flo", language: "fi-FI", quality: .basic),
    ]

    @Test func ordersByRegionThenQuality() {
        let ids = VoiceCatalog.voices(for: "de-DE", in: installed).map(\.id)
        #expect(ids == ["de.enhanced", "de.basic", "com.apple.eloquence.de-DE.Eddy", "de.at"])
        #expect(VoiceCatalog.voices(for: "de-AT", in: installed).first?.id == "de.at")
        #expect(VoiceCatalog.voices(for: "xx", in: installed).isEmpty)
    }

    @Test func choosesTheBestVoice() {
        func best(_ language: String, _ preferred: String? = nil) -> String? {
            VoiceCatalog.best(for: language, preferred: preferred, in: installed)?.id
        }
        #expect(best("de") == "de.enhanced")
        #expect(best("de_DE") == "de.enhanced")
        #expect(best("deu") == "de.enhanced")
        #expect(best("de", "de.basic") == "de.basic")
        #expect(best("de-AT", "com.apple.eloquence.de-DE.Eddy") == "com.apple.eloquence.de-DE.Eddy")
        #expect(best("de", "en.gb") == "de.enhanced", "preferred voice speaks another language")
        #expect(best("de", "gone") == "de.enhanced")
        #expect(best("en") == "en.us", "neither Fred nor a British voice")
        #expect(best("en-GB") == "en.gb")
        #expect(best("fi") == "com.apple.eloquence.fi-FI.Flo", "Eloquence if there is nothing else")
        #expect(best("ja") == nil)
    }

    @Test func prefersCompactToSuperCompact() {
        let voices = ["super-compact", "compact"].map {
            Voice(id: "com.apple.voice.\($0).en-US.Ava", name: "Ava", language: "en-US", quality: .basic)
        }
        #expect(VoiceCatalog.best(for: "en", preferred: nil, in: voices)?.id == voices[1].id)
    }

    @Test func readsTheSystemVoices() {
        let all = VoiceCatalog.all()
        #expect(!all.contains { ["Bells", "Zarvox", "Bad News"].contains($0.name) })
        #expect(Set(all.map(\.id)).count == all.count)
        // Which voice is best depends on what is installed at the moment.
        #expect(VoiceCatalog.best(for: "de", preferred: nil)?.id.contains("eloquence") == false)
        #expect(VoiceCatalog.best(for: "de", preferred: anna)?.id == anna)
        #expect(VoiceCatalog.best(for: "en", preferred: anna)?.language == "en-US")
        #expect(VoiceCatalog.isInstalled(anna))
        #expect(!VoiceCatalog.isInstalled("com.example.nobody"))
    }
}
