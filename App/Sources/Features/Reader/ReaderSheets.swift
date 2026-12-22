import ReaderEPUB
import ReaderModels
import ReaderText
import SwiftUI

struct ContentsView: View {
    private enum Part: String, CaseIterable { case toc, bookmarks, highlights }
    @Environment(\.dismiss) private var dismiss
    let model: ReaderModel
    @State private var part: Part = .toc

    var body: some View {
        NavigationStack {
            List {
                switch part {
                case .toc:
                    ForEach(Array(model.epub.package.toc.enumerated()), id: \.offset) { _, entry in
                        Button {
                            Task { await model.go(to: entry) }
                            dismiss()
                        } label: {
                            Text(verbatim: entry.title)
                                .fontWeight(entry.spineIndex == model.locator.spineIndex ? .semibold : .regular)
                                .padding(.leading, CGFloat(min(entry.level, 4)) * Spacing.m)
                        }
                    }
                case .bookmarks:
                    ForEach(model.bookmarks) { item in
                        jump(item.locator, item.snippet)
                            .swipeActions {
                                Button("common.delete", role: .destructive) { Task { await model.delete(item) } }
                            }
                    }
                case .highlights:
                    ForEach(model.highlights) { item in
                        jump(item.locator, item.text, note: item.note)
                            .listRowBackground(item.color.color.opacity(0.18))
                            .swipeActions {
                                Button("common.delete", role: .destructive) { Task { await model.delete(item) } }
                            }
                    }
                }
            }
            .buttonStyle(.plain)
            .overlay {
                switch part {
                case .toc where model.epub.package.toc.isEmpty:
                    EmptyStateView(
                        title: "contents.toc.empty", message: "contents.toc.empty.message", systemImage: "list.bullet")
                case .bookmarks where model.bookmarks.isEmpty:
                    EmptyStateView(
                        title: "contents.bookmarks.empty", message: "contents.bookmarks.empty.message",
                        systemImage: "bookmark")
                case .highlights where model.highlights.isEmpty:
                    EmptyStateView(
                        title: "contents.highlights.empty", message: "contents.highlights.empty.message",
                        systemImage: "highlighter")
                default: EmptyView()
                }
            }
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("reader.contents", selection: $part) {
                        ForEach(Part.allCases, id: \.self) {
                            Text(verbatim: localized("contents.\($0.rawValue)")).tag($0)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                ToolbarItem(placement: .confirmationAction) { Button("common.done") { dismiss() } }
            }
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func jump(_ locator: Locator, _ text: String, note: String = "") -> some View {
        Button {
            model.go(to: locator, remember: true)
            dismiss()
        } label: {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text(verbatim: text).lineLimit(3)
                if !note.isEmpty {
                    Label {
                        Text(verbatim: note)
                    } icon: {
                        Image(systemName: "note.text")
                    }.font(.callout)
                }
                Text(verbatim: model.epub.chapterTitle(spineIndex: locator.spineIndex) ?? "")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

extension HighlightColor {
    var color: Color {
        switch self {
        case .yellow: .yellow
        case .green: .green
        case .blue: .cyan
        case .pink: .pink
        }
    }
}

struct HighlightEditor: View {
    @Environment(\.dismiss) private var dismiss
    let model: ReaderModel
    @State var highlight: Highlight

    var body: some View {
        NavigationStack {
            Form {
                Text(verbatim: highlight.text).lineLimit(4).foregroundStyle(.secondary)
                HStack {
                    ForEach(HighlightColor.allCases, id: \.self) { color in
                        Button {
                            highlight.color = color
                        } label: {
                            Circle().fill(color.color).frame(width: 34, height: 34)
                                .overlay { if highlight.color == color { Image(systemName: "checkmark").bold() } }
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .accessibilityLabel(Text(verbatim: localized("color.\(color.rawValue)")))
                        .accessibilityAddTraits(highlight.color == color ? .isSelected : [])
                    }
                }
                .buttonStyle(.plain)
                TextField("highlight.note", text: $highlight.note, axis: .vertical).lineLimit(3...8)
                Button("common.delete", role: .destructive) {
                    Task { await model.delete(highlight) }
                    dismiss()
                }
            }
            .navigationTitle("reader.highlight")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("common.cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("common.save") {
                        Task { await model.save(highlight) }
                        dismiss()
                    }
                }
            }
        }
    }
}

struct StyleView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        @Bindable var settings = env.settings
        Form {
            Section {
                HStack {
                    ForEach(ReaderTheme.allCases) { theme in
                        let palette = theme.palette(scheme)
                        Button {
                            settings.style.theme = theme
                        } label: {
                            Text(verbatim: "Aa").font(.title3)
                                .foregroundStyle(palette.textColor)
                                .frame(maxWidth: .infinity, minHeight: 48)
                                .background(palette.backgroundColor, in: .rect(cornerRadius: 10))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 10).strokeBorder(
                                        settings.style.theme == theme ? Color.accentColor : .gray.opacity(0.3),
                                        lineWidth: settings.style.theme == theme ? 3 : 1)
                                }
                        }
                        .accessibilityLabel(Text(verbatim: localized("theme.\(theme.rawValue)")))
                        .accessibilityAddTraits(settings.style.theme == theme ? .isSelected : [])
                    }
                }
                .buttonStyle(.plain)
            }
            Section {
                Picker("style.font", selection: $settings.style.font) {
                    ForEach(ReaderFont.allCases) { Text(verbatim: $0.name).tag($0) }
                }
                Stepper(value: $settings.style.fontSize, in: 70...220, step: 7) {
                    LabeledContent("style.fontSize", value: "\(Int(settings.style.fontSize)) %")
                }
                Stepper(value: $settings.style.lineHeight, in: 1.2...2.2, step: 0.1) {
                    LabeledContent(
                        "style.lineHeight",
                        value: settings.style.lineHeight.formatted(.number.precision(.fractionLength(1))))
                }
                Stepper(value: $settings.style.margin, in: 8...64, step: 8) {
                    LabeledContent("style.margin", value: "\(Int(settings.style.margin))")
                }
            }
            Section {
                Toggle("style.justify", isOn: $settings.style.justify)
                Toggle("style.hyphenate", isOn: $settings.style.hyphenate)
            }
        }
    }
}

struct BookSearchView: View {
    @Environment(\.dismiss) private var dismiss
    let model: ReaderModel
    @State private var query = ""
    @State private var hits: [SearchHit] = []
    @State private var isSearching = false

    var body: some View {
        NavigationStack {
            List(hits) { hit in
                Button {
                    Task { await model.show(hit) }
                    dismiss()
                } label: {
                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        Text(snippet(hit)).lineLimit(3)
                        Text(verbatim: model.epub.chapterTitle(spineIndex: hit.locator.spineIndex) ?? "")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
            }
            .overlay {
                if hits.isEmpty, query.count > 1 {
                    if isSearching { ProgressView() } else { ContentUnavailableView.search(text: query) }
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always))
            .navigationTitle("reader.search")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("common.done") { dismiss() } }
            .task(id: query) {
                hits = []
                guard query.trimmingCharacters(in: .whitespaces).count > 1 else { return }
                isSearching = true
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                await model.search(query) { hits += $0 }
                if !Task.isCancelled { isSearching = false }
            }
        }
    }

    private func snippet(_ hit: SearchHit) -> AttributedString {
        var text = AttributedString(hit.snippet)
        let range = NSRange(location: hit.snippetMatch.start, length: hit.snippetMatch.length)
        if let r = Range(range, in: hit.snippet), let a = Range(r, in: text) {
            text[a].font = .body.bold()
            text[a].foregroundColor = .accentColor
        }
        return text
    }
}
