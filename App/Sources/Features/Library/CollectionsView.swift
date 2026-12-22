import ReaderModels
import SwiftUI

struct CollectionsView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var collections: [BookCollection] = []
    @State private var name = ""
    @State private var renaming: BookCollection?
    @State private var newName = ""

    var body: some View {
        NavigationStack {
            List {
                HStack {
                    TextField("collection.new", text: $name).onSubmit(add)
                    Button("common.add", action: add).disabled(trimmed(name).isEmpty)
                }
                ForEach(collections) { item in
                    Text(verbatim: item.name)
                        .swipeActions {
                            Button("common.delete", role: .destructive) {
                                Task { await env.perform { try await env.library.deleteCollection(id: item.id) } }
                            }
                            Button("common.rename") {
                                newName = item.name
                                renaming = item
                            }
                        }
                }
            }
            .navigationTitle("library.collections")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("common.done") { dismiss() } }
            .alert("common.rename", isPresented: .isPresent($renaming), presenting: renaming) { item in
                TextField("collection.new", text: $newName)
                Button("common.save") {
                    var copy = item
                    copy.name = trimmed(newName)
                    guard !copy.name.isEmpty else { return }
                    Task { await env.perform { try await env.library.save(copy) } }
                }
                Button("common.cancel", role: .cancel) {}
            }
            .task(id: env.revision) { collections = (try? await env.library.collections()) ?? [] }
        }
    }

    private func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func add() {
        let value = trimmed(name)
        guard !value.isEmpty else { return }
        name = ""
        Task { await env.perform { try await env.library.save(BookCollection(name: value)) } }
    }
}
