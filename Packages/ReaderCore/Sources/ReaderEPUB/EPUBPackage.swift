import Foundation

public struct SpineItem: Codable, Hashable, Sendable {
    /// Path relative to the unpacked book, percent-decoded.
    public var path: String
    /// False for material outside the reading order (footnote pages, answers).
    public var isLinear: Bool
    public var title: String?
    /// UTF-16 length of the text, used for progress.
    public var length: Int
}

public struct TOCEntry: Codable, Hashable, Sendable {
    public var title: String
    public var spineIndex: Int
    public var fragment: String?
    public var level: Int
}

public struct EPUBPackage: Codable, Hashable, Sendable {
    public var title: String
    public var author: String
    public var declaredLanguage: String?
    public var spine: [SpineItem]
    public var toc: [TOCEntry]
    public var coverPath: String?
}

/// Reads container.xml, the package document, and the table of contents from an unpacked EPUB.
struct PackageReader {
    let files: BookFiles

    func read() throws -> EPUBPackage {
        guard let container = files.data(at: "META-INF/container.xml"),
            let opfPath = MarkupParser.parse(container, mode: .xml).descendants("rootfile")
                .compactMap({ $0.attribute("full-path") }).first,
            let opfData = files.data(at: opfPath)
        else { throw EPUBError.notAnEPUB }
        let opf = MarkupParser.parse(opfData, mode: .xml)
        let base = (opfPath as NSString).deletingLastPathComponent

        struct Item { var path: String; var type: String; var properties: String }
        var manifest: [String: Item] = [:]
        for node in opf.first("manifest")?.descendants("item") ?? [] {
            guard let id = node.attribute("id"), let href = node.attribute("href") else { continue }
            manifest[id] = Item(
                path: BookFiles.resolve(href, relativeTo: base).path,
                type: node.attribute("media-type")?.lowercased() ?? "", properties: node.attribute("properties") ?? "")
        }

        var spine: [SpineItem] = []
        for node in opf.first("spine")?.descendants("itemref") ?? [] {
            guard let id = node.attribute("idref"), let item = manifest[id],
                item.type.contains("html") || item.path.lowercased().hasSuffix("html")
                    || item.path.lowercased().hasSuffix(".htm"),
                files.exists(item.path), !spine.contains(where: { $0.path == item.path })
            else { continue }
            spine.append(SpineItem(path: item.path, isLinear: node.attribute("linear") != "no", title: nil, length: 0))
        }
        guard !spine.isEmpty else { throw EPUBError.noReadableContent }
        if !spine.contains(where: \.isLinear) { for i in spine.indices { spine[i].isLinear = true } }

        let metadata = opf.first("metadata")
        let creators = metadata?.descendants("creator") ?? []
        let authors = creators.filter { ($0.attribute("role") ?? "aut") == "aut" }
        let author = (authors.isEmpty ? creators : authors).map(\.collapsedText).filter { !$0.isEmpty }

        // Cover: EPUB 3 property, then EPUB 2 meta, then an image that is named like a cover.
        let coverId = metadata?.descendants("meta").first { $0.attribute("name")?.lowercased() == "cover" }?
            .attribute("content")
        let images = manifest.values.filter { $0.type.hasPrefix("image/") && !$0.type.contains("svg") }
        let cover =
            images.first { $0.properties.contains("cover-image") }
            ?? coverId.flatMap { manifest[$0] }.flatMap { $0.type.hasPrefix("image/") ? $0 : nil }
            ?? images.filter { ($0.path as NSString).lastPathComponent.lowercased().contains("cover") }
            .min { $0.path < $1.path }

        let index = Dictionary(spine.enumerated().map { ($1.path.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
        var toc: [TOCEntry] = []
        if let nav = manifest.values.first(where: {
            $0.properties.split(separator: " ").contains("nav")
        }), let data = files.data(at: nav.path) {
            toc = navigation(MarkupParser.parse(data, mode: .html), path: nav.path, index: index)
        }
        if toc.isEmpty {
            let ncx =
                opf.first("spine")?.attribute("toc").flatMap { manifest[$0] }
                ?? manifest.values.first { $0.type.contains("ncx") }
            if let ncx, let data = files.data(at: ncx.path) {
                let map = MarkupParser.parse(data, mode: .xml).first("navmap")
                toc = map.map { ncxEntries($0, level: 0, path: ncx.path, index: index) } ?? []
            }
        }
        for entry in toc where spine[entry.spineIndex].title == nil { spine[entry.spineIndex].title = entry.title }

        return EPUBPackage(
            title: metadata?.first("title")?.collapsedText ?? "", author: author.joined(separator: ", "),
            declaredLanguage: metadata?.first("language")?.collapsedText, spine: spine, toc: toc,
            coverPath: cover?.path)
    }

    private func entry(title: String, href: String, level: Int, path: String, index: [String: Int]) -> TOCEntry? {
        let target = BookFiles.resolve(href, relativeTo: (path as NSString).deletingLastPathComponent)
        guard !title.isEmpty, let spineIndex = index[target.path.lowercased()] else { return nil }
        return TOCEntry(title: title, spineIndex: spineIndex, fragment: target.fragment, level: level)
    }

    private func navigation(_ root: MarkupNode, path: String, index: [String: Int]) -> [TOCEntry] {
        let navs = root.descendants("nav")
        let nav = navs.first { ($0.attributes["epub:type"] ?? "").split(separator: " ").contains("toc") } ?? navs.first
        var result: [TOCEntry] = []
        func visit(_ node: MarkupNode, level: Int) {
            for child in node.children {
                if child.name == "a", let href = child.attributes["href"] {
                    if let e = entry(title: child.collapsedText, href: href, level: level, path: path, index: index) {
                        result.append(e)
                    }
                } else {
                    visit(child, level: child.name == "ol" ? level + 1 : level)
                }
            }
        }
        if let nav { visit(nav, level: -1) }
        return result.map {
            var e = $0; e.level = max(0, e.level); return e
        }
    }

    private func ncxEntries(_ node: MarkupNode, level: Int, path: String, index: [String: Int]) -> [TOCEntry] {
        node.children.filter { $0.localName == "navpoint" }.flatMap { point -> [TOCEntry] in
            let title = point.children.first { $0.localName == "navlabel" }?.collapsedText ?? ""
            let href = point.children.first { $0.localName == "content" }?.attribute("src") ?? ""
            let own = entry(title: title, href: href, level: level, path: path, index: index)
            return (own.map { [$0] } ?? []) + ncxEntries(point, level: level + 1, path: path, index: index)
        }
    }
}
