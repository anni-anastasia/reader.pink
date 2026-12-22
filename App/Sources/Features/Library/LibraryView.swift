import ReaderModels
import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var books: [Book]?
    @State private var collections: [BookCollection] = []
    @State private var collectionId: EntityID?
    @State private var query = ""
    @State private var showsImporter = false
    @State private var openBook: Book?
    @State private var detailBook: Book?
    @State private var deleting: Book?
    @State private var showsCollections = false

    private var visible: [Book] {
        let all = books ?? []
        return query.isEmpty
            ? all
            : all.filter { "\($0.title) \($0.author)".localizedStandardContains(query) }
    }

    var body: some View {
        ScrollView {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 104, maximum: 180), spacing: Spacing.m)], spacing: Spacing.l
            ) {
                ForEach(visible) { book in
                    Button {
                        openBook = book
                    } label: {
                        BookCell(book: book, cover: env.files.cover(book))
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("library.details", systemImage: "info.circle") { detailBook = book }
                        Button("common.delete", systemImage: "trash", role: .destructive) { deleting = book }
                    }
                }
            }
            .padding(Spacing.m)
        }
        .overlay {
            if let books, books.isEmpty {
                if collectionId == nil {
                    ContentUnavailableView {
                        Label("library.empty.title", systemImage: "books.vertical")
                    } description: {
                        Text("library.empty.message")
                    } actions: {
                        Button("library.import") { showsImporter = true }.buttonStyle(.borderedProminent)
                    }
                } else {
                    EmptyStateView(
                        title: "collection.empty.title", message: "collection.empty.message", systemImage: "folder")
                }
            } else if books != nil, visible.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .navigationTitle(
            collections.first { $0.id == collectionId }.map { Text(verbatim: $0.name) } ?? Text("tab.library")
        )
        .searchable(text: $query)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Menu {
                    Picker("library.collections", selection: $collectionId) {
                        Text("library.allBooks").tag(EntityID?.none)
                        ForEach(collections) { Text(verbatim: $0.name).tag(EntityID?.some($0.id)) }
                    }
                    Divider()
                    Button("collection.manage", systemImage: "folder.badge.gearshape") { showsCollections = true }
                } label: {
                    Label("library.collections", systemImage: "folder")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("library.import", systemImage: "plus") { showsImporter = true }
            }
        }
        .fileImporter(
            isPresented: $showsImporter, allowedContentTypes: ImportTypes.all, allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result { Task { await env.importFiles(urls) } }
        }
        .fullScreenCover(item: $openBook, onDismiss: { env.dataDidChange() }) { ReaderView(book: $0) }
        .sheet(item: $detailBook) { BookDetailView(book: $0) }
        .sheet(isPresented: $showsCollections) { CollectionsView() }
        .confirmationDialog(
            "library.delete.title", isPresented: .isPresent($deleting), titleVisibility: .visible, presenting: deleting
        ) { book in
            Button("common.delete", role: .destructive) { Task { await env.delete(book) } }
        } message: { _ in
            Text("library.delete.message")
        }
        .task(id: "\(env.revision)|\(collectionId ?? "")") { await reload() }
    }

    private func reload() async {
        do {
            collections = try await env.library.collections()
            if let id = collectionId, !collections.contains(where: { $0.id == id }) { collectionId = nil }
            books = try await env.library.books(in: collectionId)
            #if DEBUG
                if DebugLaunch.opensFirstBook, openBook == nil { openBook = books?.first }
            #endif
        } catch {
            env.alert = AppAlert(title: localized("error.title"), message: error.localizedDescription)
        }
    }
}

enum ImportTypes {
    static let all: [UTType] =
        [.epub, .audio, .folder, .mp3, .mpeg4Audio] + ["m4b", "aax", "aa"].compactMap { UTType(filenameExtension: $0) }
}

extension Binding where Value == Bool {
    /// True while an optional is set; setting false clears it.
    static func isPresent<T: Sendable>(_ value: Binding<T?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }
}

private struct BookCell: View {
    let book: Book
    let cover: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Color.clear.aspectRatio(2 / 3, contentMode: .fit)
                .overlay { CoverView(url: cover, title: book.title) }
                .clipShape(.rect(cornerRadius: 8))
                .shadow(color: .black.opacity(0.2), radius: 4, y: 2)
            Text(verbatim: book.title).font(.subheadline.weight(.semibold)).lineLimit(2)
            Text(verbatim: book.author).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            if book.progress > 0 {
                ProgressView(value: book.progress).accessibilityLabel(Text("library.progress"))
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}
