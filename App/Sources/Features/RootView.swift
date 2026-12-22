import ReaderAudio
import ReaderStore
import SwiftUI

struct RootView: View {
    enum Tab: String { case library, audio, settings }

    @Environment(AppEnvironment.self) private var env
    @State private var tab: Tab = .library
    @State private var showsPlayer = false
    @State private var showsVoiceTest = VoiceTest.launchLanguage != nil
    @Environment(\.scenePhase) private var phase

    var body: some View {
        @Bindable var env = env
        TabView(selection: $tab) {
            NavigationStack { LibraryView().safeAreaInset(edge: .bottom) { miniPlayer } }
                .tabItem { Label("tab.library", systemImage: "books.vertical") }
                .tag(Tab.library)
            NavigationStack { AudiobooksView().safeAreaInset(edge: .bottom) { miniPlayer } }
                .tabItem { Label("tab.audio", systemImage: "headphones") }
                .tag(Tab.audio)
            NavigationStack { SettingsView() }
                .tabItem { Label("tab.settings", systemImage: "gearshape") }
                .tag(Tab.settings)
        }
        .sheet(isPresented: $showsPlayer) { PlayerView() }
        .sheet(isPresented: $showsVoiceTest) {
            NavigationStack {
                VoiceTestView(launch: VoiceTest.launchLanguage.map { ($0, VoiceTest.launchesAll) })
            }
        }
        .onOpenURL { url in Task { await env.importFiles([url]) } }
        .overlay {
            if env.isImporting {
                ProgressView("import.running").padding(Spacing.l).background(
                    .regularMaterial, in: .rect(cornerRadius: 16))
            }
        }
        .alert(item: $env.alert) { alert in
            Alert(title: Text(verbatim: alert.title), message: Text(verbatim: alert.message))
        }
        .onChange(of: phase) {
            if phase == .active { env.generation.resumeAll() }
            // Suspended time would count as rendering time.
            if phase == .background { env.voiceTest.cancel() }
        }
        .task {
            #if DEBUG
                await DebugLaunch.importIfRequested(env: env)
            #endif
            env.generation.resumeAll()
        }
    }

    @ViewBuilder private var miniPlayer: some View {
        if env.player.audiobook != nil { MiniPlayerView { showsPlayer = true } }
    }
}

#if DEBUG
    /// Used by the UI tests: `-debug.import /path/book.epub` starts with an empty library and imports the book.
    enum DebugLaunch {
        static var importPath: String? { UserDefaults.standard.string(forKey: "debug.import") }

        @MainActor static func environment() throws -> AppEnvironment {
            let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let defaults = UserDefaults(suiteName: base.lastPathComponent) ?? .standard
            return AppEnvironment(
                database: try .open(at: base.appendingPathComponent("store.sqlite")), files: AppFiles(base: base),
                settings: ReaderSettings(defaults: defaults), renderer: AppVoices.renderer, defaults: defaults)
        }
        @MainActor static func importIfRequested(env: AppEnvironment) async {
            guard let importPath else { return }
            await env.importFiles([URL(fileURLWithPath: importPath)])
        }
    }
#endif
