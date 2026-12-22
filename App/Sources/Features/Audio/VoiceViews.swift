import AVFoundation
import Observation
import ReaderAudio
import ReaderModels
import SwiftUI

/// Speaks a short sample in a given voice.
@Observable
@MainActor
final class VoicePreview {
    private let synthesizer = AVSpeechSynthesizer()

    func play(_ voice: Voice) {
        synthesizer.stopSpeaking(at: .immediate)
        let isGerman = voice.language.hasPrefix("de")
        let text =
            isGerman
            ? "Es war spät am Abend, als sie über die Brücke in die alte Stadt kam."
            : voice.language.hasPrefix("en")
                ? "It was late in the evening when she crossed the bridge into the old town." : voice.name
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(identifier: voice.id)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        synthesizer.speak(utterance)
    }
    func stop() { synthesizer.stopSpeaking(at: .immediate) }
}

struct VoicePicker: View {
    let language: String
    @Binding var selection: String?
    @State private var voices: [Voice] = []
    @State private var preview = VoicePreview()

    var body: some View {
        Group {
            ForEach(voices) { voice in
                HStack {
                    Button {
                        selection = voice.id
                    } label: {
                        HStack {
                            Image(systemName: selection == voice.id ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(Color.accentColor)
                            VStack(alignment: .leading) {
                                Text(verbatim: voice.name)
                                Text(
                                    verbatim:
                                        "\(languageName(voice.language)) · \(localized("voice.quality.\(voice.quality.rawValue)"))"
                                )
                                .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .contentShape(.rect)
                    }
                    .accessibilityAddTraits(selection == voice.id ? .isSelected : [])
                    Button("voice.preview", systemImage: "speaker.wave.2") { preview.play(voice) }
                        .labelStyle(.iconOnly).foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
            }
            if voices.isEmpty { Text("voice.none").foregroundStyle(.secondary) }
            if !voices.contains(where: { $0.quality > .basic }) {
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    Label("voice.better.title", systemImage: "sparkles").font(.subheadline.bold())
                    Text("voice.better.message").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .task(id: language) { reload() }
        // Voices may have been downloaded in Settings in the meantime.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            reload()
        }
        .onDisappear { preview.stop() }
    }

    private func reload() {
        voices = VoiceCatalog.voices(for: language)
        selection = VoiceCatalog.best(for: language, preferred: selection)?.id
    }
}

struct GenerateView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    let book: Book
    @State private var voiceId: String?
    @State private var rate = 1.0
    @State private var isStarting = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("book.language", value: languageName(book.effectiveLanguage))
                    Stepper(value: $rate, in: 0.7...1.6, step: 0.1) {
                        LabeledContent(
                            "generate.rate", value: "\(rate.formatted(.number.precision(.fractionLength(1))))×")
                    }
                } footer: {
                    Text("generate.footer")
                }
                Section("voice.title") { VoicePicker(language: book.effectiveLanguage, selection: $voiceId) }
            }
            .navigationTitle("audio.generate")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("common.cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("generate.start", action: start).disabled(voiceId == nil || isStarting)
                }
            }
            .onAppear {
                if voiceId == nil {
                    voiceId = book.voiceId ?? env.settings.voices[String(book.effectiveLanguage.prefix(2))]
                }
            }
        }
    }

    private func start() {
        guard let voice = VoiceCatalog.best(for: book.effectiveLanguage, preferred: voiceId) else { return }
        isStarting = true
        Task {
            await env.perform {
                try await env.generation.create(book: book, voice: voice, rate: rate)
                var edited = book
                edited.voiceId = voice.id
                try await env.library.updateDetails(of: edited)
            }
            dismiss()
        }
    }
}
