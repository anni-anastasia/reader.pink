import ReaderModels
import SwiftUI

/// Opens the book, then shows the reader or an error.
struct ReaderView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    let book: Book
    @State private var model: ReaderModel?
    @State private var failed = false

    var body: some View {
        Group {
            if let model {
                ReaderScreen(model: model)
            } else if failed {
                ContentUnavailableView {
                    Label("reader.failed", systemImage: "exclamationmark.triangle")
                } actions: {
                    Button("common.close") { dismiss() }
                }
            } else {
                ProgressView()
            }
        }
        .task {
            guard model == nil else { return }
            do {
                // The list may hold an outdated position.
                let current = try await env.library.book(id: book.id) ?? book
                model = ReaderModel(book: current, epub: try env.openBook(current), library: env.library)
            } catch { failed = true }
        }
    }
}

private struct ReaderScreen: View {
    private enum Sheet: String, Identifiable {
        case contents, style, search, player, generate
        var id: Self { self }
    }

    @Environment(AppEnvironment.self) private var env
    @Environment(AccentStore.self) private var accent
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Bindable var model: ReaderModel
    @State private var sheet: Sheet?
    @State private var showsRSVP = false
    @State private var audiobooks: [Audiobook] = []
    @State private var scrub: Double?

    private var palette: ReaderTheme.Palette { env.settings.style.theme.palette(scheme) }

    var body: some View {
        ZStack {
            palette.backgroundColor.ignoresSafeArea()
            VStack(spacing: 0) {
                Text(verbatim: model.chapterTitle)
                    .font(.caption).lineLimit(1).frame(height: 24).padding(.horizontal, Spacing.xl)
                BookPageView(controller: model.web)
                Text(verbatim: footer).font(.caption.monospacedDigit()).frame(height: 24)
            }
            .foregroundStyle(palette.textColor.opacity(0.55))
        }
        .safeAreaInset(edge: .top, spacing: 0) { Color.clear.frame(height: 0) }
        .overlay(alignment: .top) { if model.showsChrome { topBar.transition(.opacity) } }
        .overlay(alignment: .bottom) { if model.showsChrome { bottomBar.transition(.opacity) } }
        .statusBarHidden(!model.showsChrome)
        .persistentSystemOverlays(model.showsChrome ? .automatic : .hidden)
        .task {
            applyStyle()
            await model.start()
        }
        .task(id: env.revision) { audiobooks = (try? await env.audio.audiobooks(bookId: model.book.id)) ?? [] }
        .onChange(of: env.settings.style) { applyStyle() }
        .onChange(of: scheme) { applyStyle() }
        .onChange(of: env.player.spoken) { _, spoken in follow(spoken) }
        .sheet(item: $sheet) { item in
            switch item {
            case .contents: ContentsView(model: model)
            case .style: StyleView().presentationDetents([.medium, .large])
            case .search: BookSearchView(model: model)
            case .player: PlayerView()
            case .generate: GenerateView(book: model.book)
            }
        }
        .sheet(item: $model.editingHighlight) {
            HighlightEditor(model: model, highlight: $0).presentationDetents([.medium])
        }
        .fullScreenCover(isPresented: $showsRSVP) {
            RSVPView(model: model) { model.go(to: $0) }
        }
        .confirmationDialog(
            "reader.openLink", isPresented: .isPresent($model.externalLink), titleVisibility: .visible,
            presenting: model.externalLink
        ) { url in
            Button("reader.openLink.confirm") { openURL(url) }
        } message: {
            Text(verbatim: $0.absoluteString)
        }
    }

    private var footer: String {
        let percent = model.progress.formatted(.percent.precision(.fractionLength(0)))
        return env.settings.style.mode == .paged
            ? "\(model.pageIndex + 1) / \(model.pageCount)  ·  \(percent)" : percent
    }

    private func applyStyle() { model.web.apply(style: env.settings.style, palette: palette, accent: accent.hex) }

    private func follow(_ spoken: PlayerController.Spoken?) {
        guard let spoken, spoken.bookId == model.book.id else {
            Task { await model.web.showSpoken(nil) }
            return
        }
        if model.web.spineIndex != spoken.spineIndex {
            model.go(
                to: Locator(
                    spineIndex: spoken.spineIndex, blockIndex: spoken.mark.blockIndex, offset: spoken.mark.range.start))
        } else {
            Task { await model.web.showSpoken((spoken.mark.blockIndex, spoken.mark.range)) }
        }
    }

    private var topBar: some View {
        HStack(spacing: Spacing.l) {
            Button("common.close", systemImage: "chevron.down") { dismiss() }
            Spacer()
            Button("reader.search", systemImage: "magnifyingglass") { sheet = .search }
            Button("reader.bookmark", systemImage: model.currentBookmark == nil ? "bookmark" : "bookmark.fill") {
                Task { await model.toggleBookmark() }
            }
            Button("reader.contents", systemImage: "list.bullet") { sheet = .contents }
        }
        .labelStyle(.iconOnly).font(.title3)
        .padding(.horizontal, Spacing.m).padding(.vertical, 12)
        .background(.regularMaterial)
    }

    private var bottomBar: some View {
        VStack(spacing: 12) {
            if model.returnLocator != nil {
                Button("reader.goBack", systemImage: "arrow.uturn.backward") { model.goBack() }
                    .buttonStyle(.bordered).controlSize(.small)
            }
            Slider(value: Binding(get: { scrub ?? model.progress }, set: { scrub = $0 })) {
                Text("reader.progress")
            } onEditingChanged: { editing in
                if !editing, let value = scrub {
                    model.go(toProgress: value)
                    scrub = nil
                }
            }
            HStack {
                Menu {
                    @Bindable var settings = env.settings
                    Picker("reader.mode", selection: $settings.style.mode) {
                        ForEach(ReadingMode.allCases) { mode in
                            Label {
                                Text(verbatim: localized("mode.\(mode.rawValue)"))
                            } icon: {
                                Image(systemName: mode.symbol)
                            }
                            .tag(mode)
                        }
                    }
                } label: {
                    Label("reader.mode", systemImage: env.settings.style.mode.symbol)
                }
                Spacer()
                Button("reader.style", systemImage: "textformat.size") { sheet = .style }
                Spacer()
                Button("rsvp.title", systemImage: "bolt.fill") {
                    env.player.pause()
                    showsRSVP = true
                }
                Spacer()
                Button("audio.listen", systemImage: "headphones", action: listen)
            }
            .labelStyle(.iconOnly).font(.title2)
        }
        .padding(.horizontal, Spacing.l).padding(.vertical, 14)
        .background(.regularMaterial)
    }

    /// Continues the book's audio at the page being read, or offers to generate it.
    private func listen() {
        if let playing = env.player.audiobook, playing.bookId == model.book.id {
            sheet = .player
            return
        }
        guard let item = audiobooks.first else {
            sheet = .generate
            return
        }
        let locator = model.locator
        Task {
            let started = await env.player.open(item, at: item.kind == .generated ? locator : nil)
            if started { env.player.play() }
            sheet = .player
        }
    }
}
