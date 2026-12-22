import ReaderAudio
import ReaderModels
import SwiftUI

struct AudiobooksView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var items: [Audiobook]?
    @State private var showsImporter = false
    @State private var deleting: Audiobook?

    var body: some View {
        List(items ?? []) { item in
            NavigationLink {
                AudiobookDetailView(audiobookId: item.id)
            } label: {
                HStack(spacing: 12) {
                    CoverView(url: env.files.cover(item), title: "", symbol: "headphones")
                        .frame(width: 56, height: 56).clipShape(.rect(cornerRadius: 8))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: item.title).font(.headline).lineLimit(2)
                        Text(verbatim: item.author).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        GenerationStatusView(audiobook: item)
                    }
                }
            }
            .swipeActions { Button("common.delete", role: .destructive) { deleting = item } }
        }
        .overlay {
            if items?.isEmpty == true {
                ContentUnavailableView {
                    Label("audio.empty.title", systemImage: "headphones")
                } description: {
                    Text("audio.empty.message")
                } actions: {
                    Button("audio.import") { showsImporter = true }.buttonStyle(.borderedProminent)
                }
            }
        }
        .navigationTitle("tab.audio")
        .toolbar { Button("audio.import", systemImage: "plus") { showsImporter = true } }
        .fileImporter(isPresented: $showsImporter, allowedContentTypes: ImportTypes.all, allowsMultipleSelection: true)
        {
            if case .success(let urls) = $0 { Task { await env.importFiles(urls) } }
        }
        .confirmationDialog(
            "audio.delete.title", isPresented: .isPresent($deleting), titleVisibility: .visible, presenting: deleting
        ) { item in
            Button("common.delete", role: .destructive) { Task { await env.delete(item) } }
        }
        .task(id: env.revision) { items = (try? await env.audio.audiobooks()) ?? [] }
    }
}

struct GenerationStatusView: View {
    @Environment(AppEnvironment.self) private var env
    let audiobook: Audiobook

    var body: some View {
        if let error = env.generation.errors[audiobook.id] {
            Text(verbatim: error).font(.caption).foregroundStyle(.red)
        } else if env.generation.isActive(audiobook.id) {
            ProgressView(value: env.generation.progress[audiobook.id] ?? 0) { Text("audio.generating").font(.caption) }
        }
    }
}

struct AudiobookDetailView: View {
    @Environment(AppEnvironment.self) private var env
    let audiobookId: EntityID
    @State private var item: Audiobook?
    @State private var tracks: [AudioTrack] = []
    @State private var books: [Book] = []
    @State private var size = 0
    @State private var exported: ExportedFiles?
    @State private var exportProgress: Double?
    @State private var showsPlayer = false

    private struct ExportedFiles: Identifiable {
        let id = UUID()
        let urls: [URL]
    }

    var body: some View {
        List {
            if let item {
                Section {
                    Button("player.play", systemImage: "play.fill") { play(item, track: nil) }
                        .disabled(!tracks.contains(where: \.isReady))
                    if item.kind == .generated {
                        GenerationStatusView(audiobook: item)
                        if env.generation.isActive(item.id) {
                            Button("audio.pauseGeneration", systemImage: "pause") { env.generation.pause(item.id) }
                        } else if tracks.contains(where: { !$0.isReady }) {
                            Button("audio.resumeGeneration", systemImage: "arrow.clockwise") {
                                env.generation.resume(item.id)
                            }
                        }
                        if let exportProgress {
                            ProgressView(value: exportProgress) { Text("audio.exporting") }
                        } else {
                            Button("audio.export", systemImage: "square.and.arrow.up") { export(item) }
                                .disabled(!tracks.contains(where: \.isReady))
                        }
                    } else {
                        Picker("audio.linkedBook", selection: link(item)) {
                            Text("audio.linkedBook.none").tag(EntityID?.none)
                            ForEach(books) { Text(verbatim: $0.title).tag(EntityID?.some($0.id)) }
                        }
                    }
                    if size > 0 {
                        LabeledContent("audio.size") {
                            Text(verbatim: size.formatted(.byteCount(style: .file))).monospacedDigit()
                        }
                    }
                }
                Section("player.chapters") {
                    ForEach(tracks) { track in
                        Button {
                            play(item, track: track.index)
                        } label: {
                            HStack {
                                Text(verbatim: track.title)
                                Spacer()
                                if track.isReady {
                                    Text(verbatim: formatDuration(track.duration)).font(.caption.monospacedDigit())
                                } else {
                                    Image(systemName: "hourglass").accessibilityLabel(Text("audio.notReady"))
                                }
                            }
                        }
                        .disabled(!track.isReady)
                        .swipeActions {
                            if item.kind == .generated, item.bookId != nil, track.isReady {
                                Button("audio.regenerate", systemImage: "arrow.clockwise") {
                                    Task {
                                        if env.player.track?.id == track.id { env.player.close() }
                                        await env.perform { try await env.generation.regenerate(track) }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(Text(verbatim: item?.title ?? ""))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showsPlayer) { PlayerView() }
        .sheet(item: $exported, onDismiss: AppFiles.removeExports) { ShareSheet(urls: $0.urls) }
        .task(id: env.revision) {
            item = try? await env.audio.audiobook(id: audiobookId)
            tracks = (try? await env.audio.tracks(audiobookId: audiobookId)) ?? []
            books = (try? await env.library.books()) ?? []
            let (files, id) = (env.files, audiobookId)
            size = await Task.detached { files.audioSize(id) }.value
        }
    }

    private func play(_ item: Audiobook, track: Int?) {
        Task {
            let ready = await env.player.open(item)
            if let track { await env.player.select(track) } else if ready { env.player.play() }
            showsPlayer = true
        }
    }

    private func link(_ item: Audiobook) -> Binding<EntityID?> {
        Binding(get: { item.bookId }) { id in
            Task { await env.perform { try await env.audio.link(id: item.id, bookId: id) } }
        }
    }

    private func export(_ item: Audiobook) {
        exportProgress = 0
        Task {
            await env.perform {
                defer { exportProgress = nil }
                defer { if exported == nil { AppFiles.removeExports() } }
                let directory = AppFiles.exports
                AppFiles.removeExports()
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let ready = tracks.filter(\.isReady)
                var urls: [URL] = []
                for (i, track) in ready.enumerated() {
                    let parts = try await env.audio.parts(trackId: track.id)
                    let safe = track.title.components(separatedBy: CharacterSet(charactersIn: "/\\:?*\"<>|\n")).joined(
                        separator: " ")
                    let url = directory.appendingPathComponent(
                        String(format: "%03d ", track.index + 1) + safe.prefix(80) + ".m4a")
                    try await AudioComposer.export(
                        parts: parts.map { env.files.audioDirectory(item.id).appendingPathComponent($0.fileName) },
                        title: track.title, album: item.title, author: item.author, trackNumber: track.index + 1,
                        trackCount: tracks.count, to: url)
                    urls.append(url)
                    exportProgress = Double(i + 1) / Double(ready.count)
                }
                exported = ExportedFiles(urls: urls)
            }
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let urls: [URL]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: urls, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
