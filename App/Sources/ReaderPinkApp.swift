import SwiftUI

@main
struct ReaderPinkApp: App {
    @State private var accent = AccentStore()
    private let environment: Result<AppEnvironment, any Error>

    init() {
        environment = Result { try AppEnvironment.live() }
        // Background handlers must be registered before launch finishes.
        if case .success(let env) = environment { env.generation.registerBackgroundTask() }
    }

    var body: some Scene {
        WindowGroup {
            switch environment {
            case .success(let env):
                RootView()
                    .environment(env)
                    .environment(accent)
                    .tint(accent.color)
            case .failure(let error):
                ContentUnavailableView {
                    Label("startup.failed.title", systemImage: "exclamationmark.triangle")
                } description: {
                    Text("startup.failed.message")
                    Text(error.localizedDescription).font(.footnote)
                }
            }
        }
    }
}
