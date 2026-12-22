import SwiftUI

struct RootView: View {
    enum Tab: String { case library, audio, settings }

    @Environment(AppEnvironment.self) private var env
    @State private var tab: Tab = .library
    @State private var showsPlayer = false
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
        .onChange(of: phase) { if phase == .active { env.generation.resumeAll() } }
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
    /// Debug-only launch arguments for simulator proofs, e.g. `-debug.import /path/book.epub -debug.open YES`.
    enum DebugLaunch {
        static var opensFirstBook: Bool { UserDefaults.standard.bool(forKey: "debug.open") }
        @MainActor static func importIfRequested(env: AppEnvironment) async {
            guard let path = UserDefaults.standard.string(forKey: "debug.import"),
                (try? await env.library.books().isEmpty) == true
            else { return }
            await env.importFiles([URL(fileURLWithPath: path)])
        }
    }
#endif
