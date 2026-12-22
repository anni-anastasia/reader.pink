import SwiftUI

struct SettingsView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(AccentStore.self) private var accent

    var body: some View {
        @Bindable var accent = accent
        List {
            Section("settings.appearance") {
                ColorPicker("settings.accentColor", selection: $accent.color, supportsOpacity: false)
                Button("settings.accentColor.reset") { accent.reset() }
            }
            Section("settings.reading") {
                NavigationLink("reader.style") { StyleView().navigationTitle("reader.style") }
                NavigationLink("rsvp.title") { RSVPSettingsView().navigationTitle("rsvp.title") }
            }
            Section("voice.defaults") {
                ForEach(["de", "en"], id: \.self) { language in
                    NavigationLink {
                        List { VoicePicker(language: language, selection: voice(language)) }
                            .navigationTitle(Text(verbatim: languageName(language)))
                    } label: {
                        Text(verbatim: languageName(language))
                    }
                }
                NavigationLink {
                    SpeechServerView()
                } label: {
                    // An empty value would leave the row without an accessibility label.
                    if let host = env.speechServer.server?.url.host() {
                        LabeledContent("server.title", value: host)
                    } else {
                        Text("server.title")
                    }
                }
                NavigationLink("voicetest.title") { VoiceTestView() }
            }
            Section("settings.about") {
                NavigationLink("settings.licenses") { LicensesView() }
                LabeledContent("settings.version", value: Bundle.main.versionString)
                Text("settings.privacy.note").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("tab.settings")
    }

    private func voice(_ language: String) -> Binding<String?> {
        Binding(get: { env.settings.voices[language] }, set: { env.settings.voices[language] = $0 })
    }
}

struct LicenseNotice: Identifiable {
    let id: String
    let text: String
}

enum Acknowledgements {
    /// Every `Acknowledgements/*.txt` in the bundle (MIT requires the notice in distributed copies).
    static func load(bundle: Bundle = .main) -> [LicenseNotice] {
        (bundle.urls(forResourcesWithExtension: "txt", subdirectory: nil) ?? [])
            .compactMap { url in
                (try? String(contentsOf: url, encoding: .utf8)).map {
                    LicenseNotice(id: url.deletingPathExtension().lastPathComponent, text: $0)
                }
            }
            .sorted { $0.id.localizedCaseInsensitiveCompare($1.id) == .orderedAscending }
    }
}

struct LicensesView: View {
    private let notices = Acknowledgements.load()

    var body: some View {
        List(notices) { notice in
            NavigationLink {
                ScrollView { Text(verbatim: notice.text).font(.footnote.monospaced()).padding(Spacing.m) }
                    .navigationTitle(Text(verbatim: notice.id))
                    .navigationBarTitleDisplayMode(.inline)
            } label: {
                Text(verbatim: notice.id)
            }
        }
        .navigationTitle("settings.licenses")
    }
}

extension Bundle {
    var versionString: String {
        let version = infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }
}
