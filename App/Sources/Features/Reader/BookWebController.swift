import ReaderEPUB
import ReaderModels
import SwiftUI
import WebKit

/// Serves the open book to the web view: spine documents as sanitized XHTML, everything else as stored.
final class BookSchemeHandler: NSObject, WKURLSchemeHandler {
    private let book: EPUBBook
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]

    init(book: EPUBBook) { self.book = book }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        let key = ObjectIdentifier(urlSchemeTask)
        let book = book
        guard let url = urlSchemeTask.request.url else { return }
        tasks[key] = Task { @MainActor [weak self] in
            let loaded = await Task.detached(priority: .userInitiated) { () -> (Data, String)? in
                if let index = book.spineIndex(for: url) {
                    return (try? book.chapter(index)).map { (Data($0.html.utf8), "application/xhtml+xml") }
                }
                let path = url.path(percentEncoded: false)
                return book.resource(path).map { ($0, Self.mimeType(path)) }
            }.value
            // A stopped task must never be called again; WebKit raises an exception.
            guard let self, !Task.isCancelled, self.tasks.removeValue(forKey: key) != nil else { return }
            guard let (data, type) = loaded else {
                urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
                return
            }
            urlSchemeTask.didReceive(
                URLResponse(url: url, mimeType: type, expectedContentLength: data.count, textEncodingName: "utf-8"))
            urlSchemeTask.didReceive(data)
            urlSchemeTask.didFinish()
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        tasks.removeValue(forKey: ObjectIdentifier(urlSchemeTask))?.cancel()
    }

    nonisolated static func mimeType(_ path: String) -> String {
        switch (path as NSString).pathExtension.lowercased() {
        case "css": "text/css"
        case "jpg", "jpeg": "image/jpeg"
        case "png": "image/png"
        case "gif": "image/gif"
        case "webp": "image/webp"
        case "svg": "image/svg+xml"
        case "ttf": "font/ttf"
        case "otf": "font/otf"
        case "woff": "font/woff"
        case "woff2": "font/woff2"
        default: "application/octet-stream"
        }
    }
}

struct TextSelection: Equatable {
    var startBlock: Int, startOffset: Int, endBlock: Int, endOffset: Int
    var text: String
}

/// Web view with the reader's own entries in the text selection menu.
final class ReaderWebView: WKWebView {
    var onHighlight: (() -> Void)?
    var onNote: (() -> Void)?

    override func buildMenu(with builder: any UIMenuBuilder) {
        super.buildMenu(with: builder)
        let highlight = UIAction(title: localized("reader.highlight"), image: UIImage(systemName: "highlighter")) {
            [weak self] _ in self?.onHighlight?()
        }
        let note = UIAction(title: localized("reader.addNote"), image: UIImage(systemName: "note.text")) {
            [weak self] _ in self?.onNote?()
        }
        builder.insertChild(UIMenu(options: .displayInline, children: [highlight, note]), atStartOfMenu: .root)
    }
}

/// Owns the web view that shows one chapter at a time and translates between scroll positions and `Locator`s.
@MainActor
final class BookWebController: NSObject {
    enum Target: Equatable {
        case position(block: Int, offset: Int)
        case fraction(Double)
        case end
    }
    enum Tap { case previous, next, center, highlight(EntityID), nextChapter }

    static let world = WKContentWorld.world(name: "reader")

    let webView: ReaderWebView
    private(set) var spineIndex: Int?
    private(set) var isReady = false
    /// Current page and page count (paged mode), or screens (scroll mode).
    private(set) var pages = 1

    var onPosition: ((_ spine: Int, _ block: Int, _ offset: Int) -> Void)?
    var onTap: ((Tap) -> Void)?
    /// +1 / -1: the reader pulled past the end or start of the chapter.
    var onOverscroll: ((Int) -> Void)?
    var onInternalLink: ((URL) -> Void)?
    var onExternalLink: ((URL) -> Void)?
    var onLoaded: (() -> Void)?

    private let book: EPUBBook
    private var pending: (target: Target, generation: Int)?
    private var generation = 0
    private var style = ReaderStyle()
    private var palette = ReaderTheme.light.palette(.light)
    private var accent: UInt32 = 0xFF388F
    private var size: CGSize = .zero
    private var extent: CGFloat = 0
    /// Size of the publisher's body text relative to the root size, measured on the last long chapter.
    private var fontRatio = 1.0
    private var lastPosition = (block: 0, offset: 0)
    private var hasNextChapter = true
    private var layoutTask: Task<Void, Never>?

    init(book: EPUBBook) {
        self.book = book
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.setURLSchemeHandler(BookSchemeHandler(book: book), forURLScheme: EPUBBook.scheme)
        if let url = Bundle.main.url(forResource: "reader", withExtension: "js"),
            let source = try? String(contentsOf: url, encoding: .utf8)
        {
            config.userContentController.addUserScript(
                WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: Self.world))
        }
        webView = ReaderWebView(frame: .zero, configuration: config)
        super.init()
        webView.navigationDelegate = self
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.allowsLinkPreview = false
        webView.scrollView.delegate = self
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.showsHorizontalScrollIndicator = false
        webView.accessibilityIdentifier = "book.page"
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        tap.delegate = self
        webView.addGestureRecognizer(tap)
    }

    // MARK: Loading

    func load(spine: Int, target: Target, hasNextChapter: Bool) {
        self.hasNextChapter = hasNextChapter
        generation += 1
        pending = (target, generation)
        if spine == spineIndex, isReady {
            layout()
            return
        }
        spineIndex = spine
        isReady = false
        webView.alpha = 0
        if let url = book.url(forSpine: spine) { webView.load(URLRequest(url: url)) }
    }

    func apply(style: ReaderStyle, palette: ReaderTheme.Palette, accent: UInt32) {
        guard (style, palette, accent) != (self.style, self.palette, self.accent) else { return }
        (self.style, self.palette, self.accent) = (style, palette, accent)
        relayout()
    }

    func resize(_ newSize: CGSize) {
        guard newSize.width > 50, newSize.height > 50, newSize != size else { return }
        size = newSize
        relayout()
    }

    private func relayout() {
        guard isReady else { return }
        if pending == nil {
            pending = (.position(block: lastPosition.block, offset: lastPosition.offset), generation)
        }
        layout()
    }

    /// Applies style, waits for WebKit to publish the new content size, then scrolls to the pending target.
    private func layout() {
        guard size.width > 0 else { return }
        layoutTask?.cancel()
        layoutTask = Task {
            let paged = style.mode == .paged
            let config: [String: Any] = [
                "paged": paged, "focus": style.mode == .focus, "width": size.width, "height": size.height,
                "fontRatio": fontRatio,
                "css": style.css(palette: palette, accent: accent, size: size),
                "nextLabel": hasNextChapter ? localized("reader.nextChapter") : "",
            ]
            let result = await call("return await Reader.configure(config)", ["config": config]) as? [String: Any]
            guard !Task.isCancelled else { return }
            extent = (result?["extent"] as? NSNumber).map { CGFloat($0.doubleValue) } ?? size.height
            fontRatio = (result?["fontRatio"] as? NSNumber)?.doubleValue ?? fontRatio
            let scroll = webView.scrollView
            scroll.isPagingEnabled = paged
            scroll.alwaysBounceHorizontal = paged
            scroll.alwaysBounceVertical = !paged
            scroll.showsVerticalScrollIndicator = !paged
            for _ in 0..<40 {
                let current = paged ? scroll.contentSize.width : scroll.contentSize.height
                if abs(current - extent) <= (paged ? size.width / 2 : 4) { break }
                try? await Task.sleep(for: .milliseconds(16))
                guard !Task.isCancelled else { return }
            }
            // WebKit leaves out the trailing margin of the last column, so the last page could not align without this.
            scroll.contentInset.right = paged ? max(0, extent - scroll.contentSize.width) : 0
            pages = max(1, Int((extent / (paged ? size.width : size.height)).rounded(.up)))
            await restore()
        }
    }

    private func restore() async {
        let target = pending?.target ?? .position(block: lastPosition.block, offset: lastPosition.offset)
        var axis: CGFloat = 0
        switch target {
        case .position(let block, let offset):
            axis = await measure("return Reader.position(b, o)", ["b": block, "o": offset]) ?? 0
        case .fraction(let value):
            axis = extent * min(0.9999, max(0, value))
            if style.mode == .paged { axis = (axis / size.width).rounded(.down) * size.width }
        case .end:
            axis = .greatestFiniteMagnitude
        }
        guard !Task.isCancelled else { return }
        pending = nil
        scroll(to: axis, animated: false)
        isReady = true
        if style.mode == .focus {
            if case .position(let block, _) = target { await setFocus(block: block, animated: false) }
        }
        UIView.animate(withDuration: 0.15) { self.webView.alpha = 1 }
        onLoaded?()
        if case .position(let block, let offset) = target {
            // Keep the exact position: re-measuring would drift backwards to the top of the page on every relayout.
            lastPosition = (block, offset)
            if let spineIndex { onPosition?(spineIndex, block, offset) }
        } else {
            await reportPosition()
        }
    }

    // MARK: Moving

    private var axisOffset: CGFloat {
        style.mode == .paged ? webView.scrollView.contentOffset.x : webView.scrollView.contentOffset.y
    }
    private var maxAxis: CGFloat { max(0, extent - (style.mode == .paged ? size.width : size.height)) }
    var pageIndex: Int {
        let length = style.mode == .paged ? size.width : size.height
        return length > 0 ? min(pages - 1, max(0, Int((axisOffset / length).rounded()))) : 0
    }

    private func scroll(to axis: CGFloat, animated: Bool) {
        let clamped = min(maxAxis, max(0, axis))
        let point = style.mode == .paged ? CGPoint(x: clamped, y: 0) : CGPoint(x: 0, y: clamped)
        webView.scrollView.setContentOffset(point, animated: animated)
    }

    /// Moves one page, screen, or paragraph. Returns false at the chapter's edge.
    func advance(_ direction: Int, animated: Bool) async -> Bool {
        guard isReady else { return true }
        switch style.mode {
        case .paged, .scroll:
            let step = style.mode == .paged ? size.width : size.height * 0.88
            let base = style.mode == .paged ? CGFloat(pageIndex) * size.width : axisOffset
            let target = base + CGFloat(direction) * step
            if direction > 0, axisOffset >= maxAxis - 2 { return false }
            if direction < 0, axisOffset <= 2 { return false }
            scroll(to: target, animated: animated)
            if !animated { await reportPosition() }
            return true
        case .focus:
            return await setFocus(block: lastPosition.block + direction, animated: animated)
        }
    }

    @discardableResult
    private func setFocus(block: Int, animated: Bool) async -> Bool {
        guard let y = await measure("return Reader.focus(b)", ["b": block]) else { return false }
        lastPosition = (block, 0)
        scroll(to: y, animated: animated)
        if let spineIndex { onPosition?(spineIndex, block, 0) }
        return true
    }

    private func reportPosition() async {
        guard isReady, let spine = spineIndex else { return }
        if style.mode == .focus {
            let center = axisOffset + size.height / 2
            if let block = await measure("return Reader.blockAtCenter(y)", ["y": center]) {
                await call("Reader.focus(b)", ["b": Int(block)])
                lastPosition = (Int(block), 0)
            }
        } else if let found = await call("return Reader.locate(a)", ["a": axisOffset]) as? [String: Any],
            let block = found["block"] as? Int, let offset = found["offset"] as? Int
        {
            guard spine == spineIndex else { return }
            lastPosition = (block, offset)
        }
        onPosition?(spine, lastPosition.block, lastPosition.offset)
    }

    // MARK: Marks

    func setHighlights(_ highlights: [Highlight]) async {
        let list = highlights.map { h -> [String: Any] in
            [
                "id": h.id, "startBlock": h.startBlock, "startOffset": h.startOffset, "endBlock": h.endBlock,
                "endOffset": h.endOffset, "color": h.color.rawValue,
            ]
        }
        await call("Reader.setHighlights(list)", ["list": list])
    }

    /// Marks spoken text and brings it on screen if needed.
    func showSpoken(_ mark: (block: Int, range: TextSpan)?) async {
        guard isReady else { return }
        guard let mark else {
            await call("Reader.mark('reader-spoken', null)")
            return
        }
        let result = await call(
            "return Reader.mark('reader-spoken', b, s, e)",
            ["b": mark.block, "s": mark.range.start, "e": mark.range.end])
        guard let place = result as? [String: Double], !webView.scrollView.isDragging else { return }
        switch style.mode {
        case .paged:
            if let page = place["page"], abs(page - axisOffset) > 2 {
                scroll(to: page, animated: true)
                lastPosition = (mark.block, mark.range.start)
            }
        case .scroll:
            if let top = place["top"], let bottom = place["bottom"],
                top < axisOffset + 20 || bottom > axisOffset + size.height * 0.8
            {
                scroll(to: top - size.height * 0.25, animated: true)
            }
        case .focus:
            if lastPosition.block != mark.block { await setFocus(block: mark.block, animated: true) }
        }
    }

    func showFound(block: Int, range: TextSpan) async {
        await call("Reader.mark('reader-found', b, s, e)", ["b": block, "s": range.start, "e": range.end])
        try? await Task.sleep(for: .seconds(2.5))
        await call("Reader.mark('reader-found', null)")
    }

    func selection() async -> TextSelection? {
        guard let s = await call("return Reader.selection()") as? [String: Any],
            let sb = s["startBlock"] as? Int, let so = s["startOffset"] as? Int, let eb = s["endBlock"] as? Int,
            let eo = s["endOffset"] as? Int, let text = s["text"] as? String
        else { return nil }
        return TextSelection(startBlock: sb, startOffset: so, endBlock: eb, endOffset: eo, text: text)
    }
    func clearSelection() async { await call("Reader.clearSelection()") }

    // MARK: JavaScript

    @discardableResult
    func call(_ body: String, _ arguments: [String: Any] = [:]) async -> Any? {
        await withCheckedContinuation { (continuation: CheckedContinuation<UncheckedBox, Never>) in
            webView.callAsyncJavaScript(body, arguments: arguments, in: nil, in: Self.world) { result in
                switch result {
                case .success(let value): continuation.resume(returning: UncheckedBox(value: value))
                case .failure(let error):
                    #if DEBUG
                        print("reader.js: \(body): \((error as NSError).userInfo)")
                    #endif
                    continuation.resume(returning: UncheckedBox(value: nil))
                }
            }
        }.value
    }
    private func measure(_ body: String, _ arguments: [String: Any]) async -> CGFloat? {
        (await call(body, arguments) as? NSNumber).map { CGFloat($0.doubleValue) }
    }

    /// Plist values created by WebKit and only ever used on the main actor.
    private struct UncheckedBox: @unchecked Sendable { let value: Any? }
}

extension BookWebController: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isReady = false
        layout()
    }

    func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        if action.navigationType == .other, url.scheme == EPUBBook.scheme { return .allow }
        if action.navigationType == .linkActivated {
            if url.scheme == EPUBBook.scheme {
                onInternalLink?(url)
            } else if ["http", "https", "mailto"].contains(url.scheme ?? "") {
                onExternalLink?(url)
            }
        }
        return .cancel
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // iOS reclaims web processes under memory pressure; without this the page stays blank.
        guard let spine = spineIndex else { return }
        spineIndex = nil
        load(
            spine: spine, target: .position(block: lastPosition.block, offset: lastPosition.offset),
            hasNextChapter: hasNextChapter)
    }
}

extension BookWebController: UIScrollViewDelegate, UIGestureRecognizerDelegate {
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { nil }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { Task { await reportPosition() } }
    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        if style.mode != .focus { Task { await reportPosition() } }
    }
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        let over = axisOffset > maxAxis ? axisOffset - maxAxis : min(0, axisOffset)
        let threshold: CGFloat = style.mode == .paged ? 36 : 80
        if over > threshold { onOverscroll?(1) } else if over < -threshold { onOverscroll?(-1) }
        if !decelerate { Task { await reportPosition() } }
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool { true }

    @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
        let point = recognizer.location(in: webView)
        Task {
            guard isReady, await selection() == nil else { return }
            let hit = await call("return Reader.hitTest(x, y)", ["x": point.x, "y": point.y]) as? [String: Any]
            if hit?["link"] != nil { return }
            if hit?["next"] != nil { onTap?(.nextChapter); return }
            if let id = hit?["highlight"] as? String { onTap?(.highlight(id)); return }
            let x = point.x / max(1, size.width)
            if style.mode == .scroll {
                onTap?(.center)
            } else {
                onTap?(x < 0.28 ? .previous : x > 0.72 ? .next : .center)
            }
        }
    }
}

struct BookPageView: UIViewRepresentable {
    let controller: BookWebController

    /// Reports size changes; SwiftUI does not call `updateUIView` for them.
    final class Container: UIView {
        var onLayout: ((CGSize) -> Void)?
        override func layoutSubviews() {
            super.layoutSubviews()
            subviews.first?.frame = bounds
            onLayout?(bounds.size)
        }
    }

    func makeUIView(context: Context) -> Container {
        let view = Container()
        view.addSubview(controller.webView)
        view.onLayout = { [weak controller] in controller?.resize($0) }
        return view
    }
    func updateUIView(_ view: Container, context: Context) {}
}
