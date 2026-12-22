import ReaderAudio
import SwiftUI

/// Address and API key of the user's own speech server.
struct SpeechServerView: View {
    private enum Status: Equatable { case none, testing, connected, failed(String) }

    @Environment(AppEnvironment.self) private var env
    @State private var address = ""
    @State private var key = ""
    @State private var status = Status.none

    var body: some View {
        Form {
            Section {
                TextField("server.address", text: $address, prompt: Text(verbatim: "http://my-server.local:8890"))
                    .keyboardType(.URL).textContentType(.URL)
                SecureField("server.key", text: $key)
            } footer: {
                Text("server.footer")
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            Section {
                Button("server.save", action: save)
                    .disabled(address.isEmpty || key.isEmpty || status == .testing)
                if env.speechServer.server != nil {
                    Button("server.remove", role: .destructive) {
                        env.speechServer.remove()
                        (address, key, status) = ("", "", .none)
                    }
                    .disabled(status == .testing)
                }
            } footer: {
                switch status {
                case .none: EmptyView()
                case .testing: ProgressView()
                case .connected: Label("server.connected", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                case .failed(let message): Text(verbatim: message).foregroundStyle(.red)
                }
            }
        }
        .navigationTitle("server.title")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard address.isEmpty, let server = env.speechServer.server else { return }
            (address, key) = (server.url.absoluteString, server.key)
        }
    }

    /// Saves first: the server may be switched off right now.
    private func save() {
        do {
            let server = try SpeechServer(address: address, key: key)
            try env.speechServer.save(server)
            address = server.url.absoluteString
            status = .testing
            Task {
                do {
                    try await ServerRenderer.check(server)
                    status = .connected
                } catch {
                    status = .failed(error.localizedDescription)
                }
            }
        } catch SpeechServer.AddressError.insecure {
            status = .failed(localized("server.error.insecure"))
        } catch SpeechServerStore.StoreError.keychain {
            status = .failed(localized("server.error.keychain"))
        } catch {
            status = .failed(localized("server.error.invalid"))
        }
    }
}
