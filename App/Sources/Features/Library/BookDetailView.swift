import ReaderAudio
import ReaderModels
import SwiftUI

/// Book settings: metadata, language, voice, collections, pronunciation, audiobook.
struct BookDetailView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State var book: Book
    @State private var collections: [BookCollection] = []
    @State private var memberships: Set<EntityID> = []
    @State private var rules: [PronunciationRule] = []
    @State private var audiobooks: [Audiobook] = []
    @State private var word = ""
    @State private var replacement = ""
    @State private var showsGenerate = false

    private static let languages = [
        "de", "de-AT", "de-CH", "en", "en-GB", "fr", "es", "it", "nl", "pt", "pl", "sv", "da",
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("book.title", text: $book.title)
                    TextField("book.author", text: $book.author)
                    Picker("book.language", selection: $book.languageOverride) {
                        Text(verbatim: localized("book.language.auto", languageName(book.language))).tag(String?.none)
                        ForEach(Self.languages, id: \.self) { Text(verbatim: languageName($0)).tag(String?.some($0)) }
                    }
                }
                Section("audio.title") {
                    ForEach(audiobooks) { item in
                        NavigationLink {
                            AudiobookDetailView(audiobookId: item.id)
                        } label: {
                            Label {
                                Text(
                                    verbatim: item.voiceId.flatMap { id in
                                        VoiceCatalog.all().first { $0.id == id }?.name
                                    } ?? item.title)
                            } icon: {
                                Image(systemName: item.kind == .generated ? "waveform" : "headphones")
                            }
                        }
                    }
                    Button("audio.generate", systemImage: "waveform.badge.plus") { showsGenerate = true }
                }
                if !collections.isEmpty {
                    Section("library.collections") {
                        ForEach(collections) { item in
                            Toggle(isOn: membership(item.id)) { Text(verbatim: item.name) }
                        }
                    }
                }
                Section {
                    ForEach(rules) { rule in
                        LabeledContent {
                            Text(verbatim: rule.replacement)
                        } label: {
                            Text(verbatim: rule.word)
                        }
                    }
                    .onDelete { offsets in
                        let ids = offsets.map { rules[$0].id }
                        Task {
                            await env.perform {
                                for id in ids { try await env.library.deletePronunciationRule(id: id) }
                            }
                        }
                    }
                    TextField("pronunciation.word", text: $word).autocorrectionDisabled()
                    TextField("pronunciation.replacement", text: $replacement).autocorrectionDisabled()
                    Button("common.add") {
                        let rule = PronunciationRule(
                            bookId: book.id, word: word.trimmingCharacters(in: .whitespaces),
                            replacement: replacement.trimmingCharacters(in: .whitespaces))
                        (word, replacement) = ("", "")
                        Task { await env.perform { try await env.library.save(rule) } }
                    }
                    .disabled(
                        word.trimmingCharacters(in: .whitespaces).isEmpty
                            || replacement.trimmingCharacters(in: .whitespaces).isEmpty)
                } header: {
                    Text("pronunciation.title")
                } footer: {
                    Text("pronunciation.footer")
                }
            }
            .navigationTitle("library.details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button("common.done") {
                    let edited = book
                    Task { await env.perform { try await env.library.updateDetails(of: edited) } }
                    dismiss()
                }
            }
            .sheet(isPresented: $showsGenerate) { GenerateView(book: book) }
            .task(id: env.revision) {
                collections = (try? await env.library.collections()) ?? []
                memberships = (try? await env.library.collectionIds(bookId: book.id)) ?? []
                rules = (try? await env.library.pronunciationRules(bookId: book.id)) ?? []
                audiobooks = (try? await env.audio.audiobooks(bookId: book.id)) ?? []
            }
        }
    }

    private func membership(_ id: EntityID) -> Binding<Bool> {
        Binding {
            memberships.contains(id)
        } set: { isMember in
            if isMember { memberships.insert(id) } else { memberships.remove(id) }
            Task {
                await env.perform {
                    try await env.library.setMembership(bookId: book.id, collectionId: id, isMember: isMember)
                }
            }
        }
    }
}
