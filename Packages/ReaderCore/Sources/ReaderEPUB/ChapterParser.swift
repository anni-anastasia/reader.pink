import Foundation
import ReaderModels

public struct ParsedChapter: Sendable {
    public var text: ChapterText
    /// Complete, script-free XHTML document. Every block is wrapped in `<span class="rb" data-b="index">`.
    public var html: String
    /// Element id → index of the first block at or after it.
    public var anchors: [String: Int]
}

/// Turns one spine document into text blocks and the XHTML that is displayed. Both come from the same pass, so the
/// DOM text of `[data-b=n]` is identical to `blocks[n].text`. That identity is what lets all modes share a position.
struct ChapterParser {
    private static let blockTags: Set<String> = [
        "address", "article", "aside", "blockquote", "body", "caption", "center", "dd", "details", "div", "dl", "dt",
        "figcaption", "figure", "footer", "h1", "h2", "h3", "h4", "h5", "h6", "header", "hgroup", "hr", "li", "main",
        "nav", "ol", "p", "pre", "section", "summary", "table", "tbody", "td", "tfoot", "th", "thead", "tr", "ul",
    ]
    private static let inlineTags: Set<String> = [
        "a", "abbr", "b", "bdi", "bdo", "big", "br", "cite", "code", "del", "dfn", "em", "i", "img", "ins", "kbd",
        "mark", "q", "ruby", "rt", "rp", "s", "samp", "small", "span", "strike", "strong", "sub", "sup", "tt", "u",
        "var", "wbr",
    ]
    private static let droppedTags: Set<String> = [
        "script", "style", "iframe", "object", "embed", "audio", "video", "canvas", "form", "input", "button",
        "select", "textarea", "head", "template", "noscript", "map", "rp", "link", "meta", "title", "base",
    ]
    private static let keptAttributes: [String] = [
        "id", "class", "style", "alt", "title", "dir", "colspan", "rowspan", "start", "value", "type", "width",
        "height",
    ]
    private static let headings: Set<String> = ["h1", "h2", "h3", "h4", "h5", "h6"]

    private enum Piece {
        case raw(String)
        case text(String)
        case lineBreak
        case beginLanguage(String), endLanguage
        case beginSilent, endSilent
    }

    private var html = ""
    private var blocks: [TextBlock] = []
    private var anchors: [String: Int] = [:]

    static func parse(_ data: Data, spineIndex: Int, title: String?, language: String) -> ParsedChapter {
        let root = MarkupParser.parse(data, mode: .html)
        var parser = ChapterParser()
        let body = root.first("body")

        var head = ""
        for node in root.descendants("link") + root.descendants("style") {
            if node.name == "style" {
                head += "<style>\(escape(PublisherCSS.scalable(node.children.first?.text ?? "")))</style>\n"
            } else if node.attributes["rel"]?.lowercased().contains("stylesheet") == true,
                node.attributes["rel"]?.lowercased().contains("alternate") != true,
                let href = node.attributes["href"]
            {
                head += "<link rel=\"stylesheet\" type=\"text/css\" href=\"\(escape(href))\"/>\n"
            }
        }

        if let body {
            parser.anchor(body)
            parser.walk(body.children, kind: .paragraph, language: nil)
        } else {
            parser.walk(root.children, kind: .paragraph, language: nil)
        }

        let bodyAttributes = body.map { Self.attributes(of: $0) } ?? ""
        let document = """
            <?xml version="1.0" encoding="utf-8"?>
            <!DOCTYPE html>
            <html xmlns="http://www.w3.org/1999/xhtml" lang="\(escape(language))" xml:lang="\(escape(language))">
            <head><meta charset="utf-8"/>
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src \(EPUBBook.scheme): data:; \
            style-src \(EPUBBook.scheme): 'unsafe-inline'; font-src \(EPUBBook.scheme): data:"/>
            <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no"/>
            <title></title>
            \(head)</head>
            <body\(bodyAttributes)>\(parser.html)</body>
            </html>
            """
        let heading = parser.blocks.first { $0.kind == .heading }?.text
        return ParsedChapter(
            text: ChapterText(spineIndex: spineIndex, title: title ?? heading, blocks: parser.blocks),
            html: document, anchors: parser.anchors)
    }

    // MARK: Walking

    private mutating func anchor(_ node: MarkupNode) {
        for key in ["id", "name"] {
            if let id = node.attributes[key], anchors[id] == nil { anchors[id] = blocks.count }
        }
    }

    /// Walks block-level content, gathering consecutive inline nodes into one run each.
    private mutating func walk(_ nodes: [MarkupNode], kind: BlockKind, language: String?) {
        var run: [MarkupNode] = []
        for node in nodes {
            if Self.isBlockLevel(node) {
                flush(&run, kind: kind, language: language)
                emitBlock(node, kind: kind, language: language)
            } else {
                run.append(node)
            }
        }
        flush(&run, kind: kind, language: language)
    }

    /// A known block element, or anything that contains one (`<a><div>…</div></a>` is legal and common).
    private static func isBlockLevel(_ node: MarkupNode) -> Bool {
        if node.isText || droppedTags.contains(node.name) || node.name == "svg" { return false }
        return blockTags.contains(node.name) || node.children.contains { isBlockLevel($0) }
    }

    private mutating func emitBlock(_ node: MarkupNode, kind: BlockKind, language: String?) {
        anchor(node)
        guard !Self.isPageBreak(node), !Self.isHidden(node) else { return }
        let tag = Self.outputTag(node, fallback: "div")
        if node.name == "hr" {
            html += "<hr\(Self.attributes(of: node))/>"
            return
        }
        let childKind: BlockKind =
            Self.headings.contains(node.name) ? .heading : node.name == "pre" ? .preformatted : kind
        html += "<\(tag)\(Self.attributes(of: node))>"
        walk(node.children, kind: childKind, language: Self.language(of: node) ?? language)
        html += "</\(tag)>"
    }

    private mutating func flush(_ run: inout [MarkupNode], kind: BlockKind, language: String?) {
        defer { run.removeAll() }
        guard !run.isEmpty else { return }
        var pieces: [Piece] = []
        for node in run { collect(node, into: &pieces) }
        guard !pieces.isEmpty else { return }
        emit(pieces, kind: kind, language: language)
    }

    private mutating func collect(_ node: MarkupNode, into pieces: inout [Piece]) {
        if node.isText {
            pieces.append(.text(node.text))
            return
        }
        anchor(node)
        if node.name == "svg" {
            // Cover pages usually wrap one bitmap in SVG. Show the bitmap; drop vector drawings.
            for image in node.descendants("image") {
                if let source = image.attribute("href"), Self.isSafeSource(source) {
                    pieces.append(.raw("<img src=\"\(Self.escape(source))\" alt=\"\"/>"))
                }
            }
            return
        }
        guard !Self.droppedTags.contains(node.name), !Self.isPageBreak(node), !Self.isHidden(node) else { return }
        switch node.name {
        case "br":
            pieces.append(.lineBreak)
        case "wbr":
            pieces.append(.raw("<wbr/>"))
        case "img":
            guard let source = node.attributes["src"], Self.isSafeSource(source) else { return }
            pieces.append(.raw("<img src=\"\(Self.escape(source))\"\(Self.attributes(of: node))/>"))
        default:
            let tag = Self.outputTag(node, fallback: "span")
            let language = Self.language(of: node)
            let silent = Self.isNoteReference(node)
            var extra = ""
            if node.name == "a", let href = node.attributes["href"], !href.lowercased().hasPrefix("javascript:") {
                extra = " href=\"\(Self.escape(href))\""
            }
            pieces.append(.raw("<\(tag)\(Self.attributes(of: node))\(extra)>"))
            if let language { pieces.append(.beginLanguage(language)) }
            if silent { pieces.append(.beginSilent) }
            for child in node.children { collect(child, into: &pieces) }
            if silent { pieces.append(.endSilent) }
            if language != nil { pieces.append(.endLanguage) }
            pieces.append(.raw("</\(tag)>"))
        }
    }

    /// Normalizes whitespace over the whole run, then writes text and markup together.
    private mutating func emit(_ source: [Piece], kind: BlockKind, language: String?) {
        var pieces = source
        if kind != .preformatted {
            var lastWasSpace = true
            var lastText: Int?
            for i in pieces.indices {
                switch pieces[i] {
                case .text(let raw):
                    let collapsed = Self.collapse(raw, lastWasSpace: &lastWasSpace)
                    pieces[i] = .text(collapsed)
                    if !collapsed.isEmpty { lastText = i }
                case .lineBreak:
                    lastWasSpace = true
                    lastText = nil
                default: break
                }
            }
            if let lastText, case .text(let value) = pieces[lastText], value.hasSuffix(" ") {
                pieces[lastText] = .text(String(value.dropLast()))
            }
        }

        var text = ""
        var length = 0
        var markup = ""
        var languages: [(String, Int)] = []
        var runs: [LanguageRun] = []
        var silentStarts: [Int] = []
        var silent: [TextSpan] = []
        for piece in pieces {
            switch piece {
            case .raw(let value): markup += value
            case .text(let value):
                let clean = Self.removeControls(value)
                text += clean
                length += clean.utf16.count
                markup += Self.escape(clean)
            case .lineBreak:
                text += "\n"
                length += 1
                markup += "<br/>"
            case .beginLanguage(let value): languages.append((value, length))
            case .endLanguage:
                if let (value, start) = languages.popLast(), length > start {
                    runs.append(LanguageRun(range: TextSpan(start: start, end: length), language: value))
                }
            case .beginSilent: silentStarts.append(length)
            case .endSilent:
                if let start = silentStarts.popLast(), length > start {
                    silent.append(TextSpan(start: start, end: length))
                }
            }
        }

        guard text.contains(where: { !$0.isWhitespace }) else {
            html += markup
            return
        }
        html += "<span class=\"rb\" data-b=\"\(blocks.count)\">\(markup)</span>"
        blocks.append(
            TextBlock(
                index: blocks.count, text: text, kind: kind, language: language,
                languageRuns: runs.sorted { $0.range.start < $1.range.start }, silentRanges: silent))
    }

    // MARK: Helpers

    /// Collapses ASCII whitespace only; no-break spaces are meaningful in German typography.
    private static func collapse(_ s: String, lastWasSpace: inout Bool) -> String {
        var out = String.UnicodeScalarView()
        for scalar in s.unicodeScalars {
            if scalar == " " || scalar == "\n" || scalar == "\t" || scalar == "\r" || scalar == "\u{0C}" {
                if !lastWasSpace { out.append(" ") }
                lastWasSpace = true
            } else {
                out.append(scalar)
                lastWasSpace = false
            }
        }
        return String(out)
    }

    /// Characters that are illegal in XML would turn the whole page into a parser error.
    private static func removeControls(_ s: String) -> String {
        func legal(_ u: Unicode.Scalar) -> Bool {
            u.value >= 0x20 && u.value != 0xFFFE && u.value != 0xFFFF || u.value == 9 || u.value == 10
        }
        return s.unicodeScalars.allSatisfy(legal) ? s : String(String.UnicodeScalarView(s.unicodeScalars.filter(legal)))
    }

    static func escape(_ s: String) -> String {
        var out = ""
        for c in removeControls(s).unicodeScalars {
            switch c {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            default: out.unicodeScalars.append(c)
            }
        }
        return out
    }

    private static func outputTag(_ node: MarkupNode, fallback: String) -> String {
        if node.name == "body" || node.name == "center" { return "div" }
        return blockTags.contains(node.name) || inlineTags.contains(node.name) ? node.name : fallback
    }

    private static func attributes(of node: MarkupNode) -> String {
        var out = ""
        for key in keptAttributes {
            if let value = node.attributes[key] { out += " \(key)=\"\(escape(value))\"" }
        }
        if let language = language(of: node) { out += " lang=\"\(escape(language))\"" }
        return out
    }

    private static func language(of node: MarkupNode) -> String? {
        let value = (node.attributes["xml:lang"] ?? node.attributes["lang"])?.trimmingCharacters(in: .whitespaces)
        // Body-level declarations are often template leftovers; the book language is authoritative there.
        return node.name == "body" || value?.isEmpty != false ? nil : value
    }

    private static func isSafeSource(_ source: String) -> Bool {
        let lower = source.lowercased()
        return
            !(lower.hasPrefix("http:") || lower.hasPrefix("https:") || lower.hasPrefix("//")
            || lower.hasPrefix("javascript:") || lower.hasPrefix("file:"))
    }

    private static func semantics(_ node: MarkupNode) -> String {
        ((node.attributes["epub:type"] ?? "") + " " + (node.attributes["role"] ?? "")).lowercased()
    }
    /// Printed page numbers would otherwise appear in the middle of sentences and be read aloud.
    private static func isPageBreak(_ node: MarkupNode) -> Bool { semantics(node).contains("pagebreak") }
    private static func isHidden(_ node: MarkupNode) -> Bool { node.attributes["hidden"] != nil }

    private static func isNoteReference(_ node: MarkupNode) -> Bool {
        if semantics(node).contains("noteref") { return true }
        // Untagged footnotes: a superscript link whose text is only a number or symbol.
        guard node.name == "sup" || node.name == "a" else { return false }
        let hasLink = node.name == "a" || node.first("a") != nil
        let isRaised = node.name == "sup" || node.first("sup") != nil || node.parent?.name == "sup"
        guard hasLink, isRaised else { return false }
        let text = node.collapsedText.trimmingCharacters(in: CharacterSet(charactersIn: "[]() "))
        return !text.isEmpty && text.count <= 4 && text.allSatisfy { $0.isNumber || "*†‡§".contains($0) }
    }
}
