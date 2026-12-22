import Observation
import ReaderEPUB
import ReaderModels
import ReaderStore
import ReaderText
import SwiftUI

/// State of one open book. All modes read and write `locator`.
@Observable
@MainActor
final class ReaderModel {
    let book: Book
    let epub: EPUBBook
    let web: BookWebController
    private let library: LibraryRepository

    private(set) var locator: Locator
    private(set) var progress: Double
    private(set) var pageIndex = 0
    private(set) var pageCount = 1
    private(set) var bookmarks: [Bookmark] = []
    private(set) var highlights: [Highlight] = []
    var showsChrome = true
    var editingHighlight: Highlight?
    var externalLink: URL?
    /// Position to return to after following a link or a search result.
    private(set) var returnLocator: Locator?

    private var chapters: [Int: ParsedChapter] = [:]
    private var saveTask: Task<Void, Never>?

    init(book: Book, epub: EPUBBook, library: LibraryRepository) {
        self.book = book
        self.epub = epub
        self.library = library
        locator = epub.package.spine.indices.contains(book.spineIndex) ? book.locator : .start
        progress = book.progress
        web = BookWebController(book: epub)
        web.onPosition = { [weak self] in self?.positionChanged(spine: $0, block: $1, offset: $2) }
        web.onTap = { [weak self] in self?.tapped($0) }
        web.onOverscroll = { [weak self] in self?.changeChapter($0) }
        web.onExternalLink = { [weak self] in self?.externalLink = $0 }
        web.onInternalLink = { [weak self] url in Task { await self?.follow(url) } }
        web.onLoaded = { [weak self] in self?.pageLoaded() }
        web.webView.onHighlight = { [weak self] in Task { await self?.highlightSelection(editNote: false) } }
        web.webView.onNote = { [weak self] in Task { await self?.highlightSelection(editNote: true) } }
    }

    func start() async {
        await reloadMarks()
        go(to: locator)
    }

    // MARK: Text

    /// Parsed off the main actor and cached around the current position.
    func chapter(_ index: Int) async -> ParsedChapter? {
        if let cached = chapters[index] { return cached }
        let epub = epub
        let parsed = await Task.detached(priority: .userInitiated) { try? epub.chapter(index) }.value
        if chapters.count > 6 { chapters = chapters.filter { abs($0.key - index) <= 2 } }
        chapters[index] = parsed
        return parsed
    }

    var chapterTitle: String { epub.chapterTitle(spineIndex: locator.spineIndex) ?? book.title }

    // MARK: Navigation

    func go(to target: Locator, remember: Bool = false) {
        if remember { returnLocator = locator }
        locator = target
        web.load(
            spine: target.spineIndex, target: .position(block: target.blockIndex, offset: target.offset),
            hasNextChapter: nextSpine(from: target.spineIndex, direction: 1) != nil)
    }

    func goBack() {
        guard let target = returnLocator else { return }
        returnLocator = nil
        go(to: target)
    }

    func go(toProgress value: Double) {
        let position = epub.position(atProgress: value)
        returnLocator = locator
        web.load(
            spine: position.spineIndex, target: .fraction(position.fraction),
            hasNextChapter: nextSpine(from: position.spineIndex, direction: 1) != nil)
    }

    func go(to entry: TOCEntry) async {
        var block = 0
        if let fragment = entry.fragment { block = await chapter(entry.spineIndex)?.anchors[fragment] ?? 0 }
        go(to: Locator(spineIndex: entry.spineIndex, blockIndex: block))
    }

    func show(_ hit: SearchHit) async {
        go(to: hit.locator, remember: true)
        // Mark the match once the chapter is on screen.
        for _ in 0..<100 where !(web.isReady && web.spineIndex == hit.locator.spineIndex) {
            try? await Task.sleep(for: .milliseconds(30))
        }
        await web.showFound(block: hit.locator.blockIndex, range: hit.range)
    }

    private func follow(_ url: URL) async {
        guard let index = epub.spineIndex(for: url) else { return }
        let block =
            await url.fragment(percentEncoded: false).asyncFlatMap { await self.chapter(index)?.anchors[$0] } ?? 0
        go(to: Locator(spineIndex: index, blockIndex: block), remember: true)
    }

    func advance(_ direction: Int) {
        Task {
            if await !web.advance(direction, animated: !UIAccessibility.isReduceMotionEnabled) {
                changeChapter(direction)
            }
        }
    }

    func nextSpine(from index: Int, direction: Int) -> Int? {
        var i = index + direction
        while epub.package.spine.indices.contains(i) {
            if epub.package.spine[i].isLinear { return i }
            i += direction
        }
        return nil
    }

    private func changeChapter(_ direction: Int) {
        guard let current = web.spineIndex, let next = nextSpine(from: current, direction: direction) else { return }
        web.load(
            spine: next, target: direction > 0 ? .position(block: 0, offset: 0) : .end,
            hasNextChapter: nextSpine(from: next, direction: 1) != nil)
    }

    private func tapped(_ tap: BookWebController.Tap) {
        switch tap {
        case .previous: advance(-1)
        case .next: advance(1)
        case .center: withAnimation(.easeInOut(duration: 0.2)) { showsChrome.toggle() }
        case .nextChapter: changeChapter(1)
        case .highlight(let id): editingHighlight = highlights.first { $0.id == id }
        }
    }

    // MARK: Position

    private func positionChanged(spine: Int, block: Int, offset: Int) {
        locator = Locator(spineIndex: spine, blockIndex: block, offset: offset)
        pageIndex = web.pageIndex
        pageCount = web.pages
        saveTask?.cancel()
        saveTask = Task {
            let before = await chapter(spine)?.text.blocks.prefix(block).reduce(0) { $0 + $1.text.utf16.count } ?? 0
            guard !Task.isCancelled else { return }
            progress = epub.progress(spineIndex: spine, lengthBefore: before + offset)
            // The last page starts before the end of the text; count it as finished.
            if nextSpine(from: spine, direction: 1) == nil, web.pageIndex >= web.pages - 1 { progress = 1 }
            try? await library.savePosition(bookId: book.id, locator: locator, progress: progress)
        }
    }

    private func pageLoaded() {
        pageIndex = web.pageIndex
        pageCount = web.pages
        Task { await showHighlights() }
    }

    // MARK: Bookmarks and highlights

    private func reloadMarks() async {
        bookmarks = (try? await library.bookmarks(bookId: book.id)) ?? []
        highlights = (try? await library.highlights(bookId: book.id)) ?? []
    }
    private func showHighlights() async {
        await web.setHighlights(highlights.filter { $0.spineIndex == web.spineIndex })
    }

    var currentBookmark: Bookmark? { bookmarks.first { $0.locator == locator } }

    func toggleBookmark() async {
        if let existing = currentBookmark {
            try? await library.deleteBookmark(id: existing.id)
        } else {
            let text =
                await chapter(locator.spineIndex)?.text.blocks.first { $0.index == locator.blockIndex }?.text ?? ""
            let start = min(locator.offset, text.utf16.count)
            let snippet = String(decoding: Array(text.utf16.dropFirst(start).prefix(120)), as: UTF16.self)
            try? await library.add(Bookmark(bookId: book.id, locator: locator, snippet: snippet))
        }
        await reloadMarks()
    }
    func delete(_ bookmark: Bookmark) async {
        try? await library.deleteBookmark(id: bookmark.id)
        await reloadMarks()
    }

    private func highlightSelection(editNote: Bool) async {
        guard let s = await web.selection(), let spine = web.spineIndex else { return }
        let highlight = Highlight(
            bookId: book.id, spineIndex: spine, startBlock: s.startBlock, startOffset: s.startOffset,
            endBlock: s.endBlock, endOffset: s.endOffset, text: s.text)
        await web.clearSelection()
        await save(highlight)
        if editNote { editingHighlight = highlight }
    }
    func save(_ highlight: Highlight) async {
        try? await library.save(highlight)
        await reloadMarks()
        await showHighlights()
    }
    func delete(_ highlight: Highlight) async {
        try? await library.deleteHighlight(id: highlight.id)
        await reloadMarks()
        await showHighlights()
    }

    // MARK: Search

    func search(_ query: String, found: @MainActor ([SearchHit]) -> Void) async {
        let search = TextSearch(query: query)
        var total = 0
        for index in epub.package.spine.indices {
            let epub = epub
            let hits = await Task.detached(priority: .userInitiated) {
                (try? epub.chapter(index)).map { search.hits(in: $0.text, limit: 100) } ?? []
            }.value
            guard !Task.isCancelled else { return }
            total += hits.count
            if !hits.isEmpty { found(hits) }
            if total >= 500 { return }
        }
    }
}

extension Optional where Wrapped: Sendable {
    @MainActor func asyncFlatMap<T: Sendable>(_ transform: @MainActor (Wrapped) async -> T?) async -> T? {
        guard let value = self else { return nil }
        return await transform(value)
    }
}
