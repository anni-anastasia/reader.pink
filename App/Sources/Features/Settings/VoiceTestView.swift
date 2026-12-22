import AVFoundation
import SwiftUI

struct VoiceTestView: View {
    @Environment(AppEnvironment.self) private var env
    var launch: (language: String, all: Bool)?
    @State private var language = Locale.current.language.languageCode?.identifier == "en" ? "en" : "de"
    @State private var testsAll = false

    private var test: VoiceTest { env.voiceTest }

    var body: some View {
        List {
            Section {
                Picker("voicetest.language", selection: $language) {
                    ForEach(["de", "en"], id: \.self) { Text(verbatim: languageName($0)).tag($0) }
                }
                Picker("voicetest.voices", selection: $testsAll) {
                    Text("voicetest.voices.some").tag(false)
                    Text("voicetest.voices.all").tag(true)
                }
                if let progress = test.progress {
                    ProgressView(value: progress) { Text(verbatim: test.currentVoice ?? "") }
                    Button("common.cancel", role: .cancel) { test.cancel() }
                } else {
                    Button("voicetest.start", action: start).disabled(env.generation.isWorking)
                }
            } footer: {
                Text(env.generation.isWorking ? "voicetest.busy" : "voicetest.footer")
            }
            if let report = test.report { results(report) }
        }
        .navigationTitle("voicetest.title")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !test.isRunning, test.report != nil { ShareLink(item: test.reportURL) }
        }
        .task {
            guard let launch, !test.isRunning else { return }
            (language, testsAll) = launch
            start()
        }
    }

    private func results(_ report: VoiceTestReport) -> some View {
        Section {
            ForEach(report.voices.sorted { ($0.errorRate ?? 1) < ($1.errorRate ?? 1) }) { voice in
                NavigationLink {
                    VoiceTestResultView(voice: voice, language: report.language)
                } label: {
                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        Text(verbatim: voice.name)
                        Text(verbatim: voice.summary).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text(
                verbatim:
                    "\(languageName(report.language)) · \(report.date.formatted(date: .abbreviated, time: .shortened))")
        } footer: {
            Text(report.isTranscribed ? "voicetest.results.footer" : "voicetest.results.unavailable")
        }
    }

    private func start() {
        env.player.pause()
        test.start(
            language: language,
            voices: VoiceTest.voices(for: language, all: testsAll, preferred: env.settings.voices[language]))
    }
}

private struct VoiceTestResultView: View {
    @Environment(AppEnvironment.self) private var env
    let voice: VoiceTestReport.VoiceResult
    let language: String
    @State private var player: AVAudioPlayer?

    var body: some View {
        List {
            Section {
                if let error = voice.error { Text(verbatim: error).foregroundStyle(.red) }
                if let speed = voice.speed {
                    LabeledContent(
                        "voicetest.speed", value: "\(speed.formatted(.number.precision(.fractionLength(1))))×")
                    LabeledContent("voicetest.tenHours", value: formatDuration(36_000 / speed))
                }
                LabeledContent("voicetest.startTime", value: seconds(voice.startTime))
                if let rate = voice.errorRate { LabeledContent("voicetest.errors", value: percent(rate)) }
                LabeledContent("voicetest.memory", value: "\(Int(voice.peakMemory)) MB")
                LabeledContent("voicetest.heat", value: localized("voicetest.heat.\(voice.thermalState)"))
                Button("voicetest.useAsDefault") { env.settings.voices[language] = voice.id }
                    .disabled(env.settings.voices[language] == voice.id)
            }
            Section("voicetest.samples") {
                ForEach(voice.samples) { sample in
                    Button {
                        play(sample)
                    } label: {
                        Label {
                            description(sample)
                        } icon: {
                            Image(systemName: "play.circle")
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(env.voiceTest.audioURL(sample) == nil)
                }
            }
        }
        .navigationTitle(Text(verbatim: voice.name))
        .onDisappear { player?.stop() }
    }

    private func description(_ sample: VoiceTestReport.Sample) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Text(verbatim: sample.text)
            if !sample.differences.isEmpty {
                Text("voicetest.heard").font(.caption.bold())
                ForEach(sample.differences.indices, id: \.self) { index in
                    let item = sample.differences[index]
                    Text(
                        verbatim:
                            "\(item.expected.isEmpty ? "–" : item.expected) → \(item.heard.isEmpty ? "–" : item.heard)"
                    )
                    .font(.caption)
                }
            }
            ForEach(sample.issues, id: \.self) { issue in
                Label(LocalizedStringKey("voicetest.issue.\(issue.rawValue)"), systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
            Text(
                verbatim:
                    "\(seconds(sample.duration)) · \((sample.duration / max(sample.renderTime, 0.001)).formatted(.number.precision(.fractionLength(1))))×"
            )
            .font(.caption).foregroundStyle(.secondary)
        }
        .contentShape(.rect)
    }

    private func play(_ sample: VoiceTestReport.Sample) {
        guard let url = env.voiceTest.audioURL(sample) else { return }
        env.player.pause()
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        player = try? AVAudioPlayer(contentsOf: url)
        player?.play()
    }
    private func seconds(_ value: Double) -> String { "\(value.formatted(.number.precision(.fractionLength(1)))) s" }
}

private func percent(_ value: Double) -> String { value.formatted(.percent.precision(.fractionLength(1))) }

extension VoiceTestReport.VoiceResult {
    fileprivate var summary: String {
        if let error { return error }
        let speed = speed.map {
            localized("voicetest.summary.speed", $0.formatted(.number.precision(.fractionLength(1))))
        }
        let errors = errorRate.map { localized("voicetest.summary.errors", percent($0)) }
        return [speed, errors].compactMap { $0 }.joined(separator: " · ")
    }
}
