import AVFoundation
import Observation
import ReaderAudio
import ReaderModels
import SwiftUI

/// Speaks a short sample in a given voice.
@Observable
@MainActor
final class VoicePreview {
    private(set) var loading: String?
    private(set) var error: String?
    private let synthesizer = AVSpeechSynthesizer()
    private var player: AVAudioPlayer?
    private var task: Task<Void, Never>?

    func play(_ voice: Voice) {
        stop()
        let isGerman = voice.language.hasPrefix("de")
        let text =
            isGerman
            ? "Es war spät am Abend, als sie über die Brücke in die alte Stadt kam."
            : voice.language.hasPrefix("en")
                ? "It was late in the evening when she crossed the bridge into the old town." : AppVoices.name(voice)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        guard AppVoices.isNeural(voice.id) || AppVoices.isRemote(voice.id) else {
            let utterance = AVSpeechUtterance(string: text)
            utterance.voice = AVSpeechSynthesisVoice(identifier: voice.id)
            synthesizer.speak(utterance)
            return
        }
        loading = voice.id
        task = Task {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).m4a")
            defer { try? FileManager.default.removeItem(at: url) }
            let segment = SpeechSegment(
                blockIndex: 0, range: TextSpan(start: 0, end: text.utf16.count), text: text, language: voice.language)
            do {
                _ = try await AppVoices.renderer.render(
                    SpeechPart(index: 0, segments: [segment]), voiceId: voice.id, rate: 1, to: url)
                guard !Task.isCancelled else { return }
                player = try AVAudioPlayer(data: try Data(contentsOf: url))
                player?.play()
            } catch {
                guard !Task.isCancelled else { return }
                self.error = GenerationController.describe(error)
            }
            loading = nil
        }
    }

    func stop() {
        task?.cancel()
        loading = nil
        error = nil
        player?.stop()
        synthesizer.stopSpeaking(at: .immediate)
    }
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
                                Text(verbatim: AppVoices.name(voice))
                                Text(verbatim: AppVoices.detail(voice))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .contentShape(.rect)
                    }
                    .accessibilityAddTraits(selection == voice.id ? .isSelected : [])
                    if preview.loading == voice.id {
                        ProgressView()
                    } else {
                        Button("voice.preview", systemImage: "speaker.wave.2") { preview.play(voice) }
                            .labelStyle(.iconOnly).foregroundStyle(Color.accentColor)
                    }
                }
                .buttonStyle(.plain)
            }
            if let error = preview.error { Text(verbatim: error).font(.footnote).foregroundStyle(.red) }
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
        voices = AppVoices.voices(for: language)
        selection = AppVoices.best(for: language, preferred: selection)?.id
    }
}

struct GenerateView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    let book: Book
    @State private var voiceId: String?
    @State private var rate = 1.0
    @State private var isStarting = false
    private var isRemote: Bool { voiceId.map(AppVoices.isRemote) == true }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("book.language", value: languageName(book.effectiveLanguage))
                    if !isRemote {
                        Stepper(value: $rate, in: AppVoices.rates(voiceId), step: 0.1) {
                            LabeledContent(
                                "generate.rate", value: "\(rate.formatted(.number.precision(.fractionLength(1))))×")
                        }
                    }
                } footer: {
                    Text(isRemote ? "generate.footer.server" : "generate.footer")
                }
                Section("voice.title") { VoicePicker(language: book.effectiveLanguage, selection: $voiceId) }
            }
            .navigationTitle("audio.title")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("common.cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("generate.start", action: start).disabled(voiceId == nil || isStarting)
                }
            }
            .onChange(of: voiceId) {
                let rates = AppVoices.rates(voiceId)
                rate = min(max(rate, rates.lowerBound), rates.upperBound)
            }
            .onAppear {
                if voiceId == nil {
                    voiceId = book.voiceId ?? env.settings.voices[String(book.effectiveLanguage.prefix(2))]
                }
            }
        }
    }

    private func start() {
        guard let voice = AppVoices.best(for: book.effectiveLanguage, preferred: voiceId) else { return }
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
