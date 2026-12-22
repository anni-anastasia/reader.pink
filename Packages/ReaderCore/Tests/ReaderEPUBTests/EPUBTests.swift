import Foundation
import ReaderModels
import Testing
import ZIPFoundation

@testable import ReaderEPUB

/// Rebuilds block texts from generated XHTML the way the web view's DOM walker does, using Foundation's strict
/// XML parser. This proves both that the page is well formed and that offsets agree.
private final class DOMText: NSObject, XMLParserDelegate {
    var texts: [Int: String] = [:]
    private var stack: [Int?] = []
    static func read(_ html: String) throws -> [Int: String] {
        let me = DOMText()
        let parser = XMLParser(data: Data(html.utf8))
        parser.delegate = me
        guard parser.parse() else { throw parser.parserError ?? CocoaError(.coderInvalidValue) }
        return me.texts
    }
    func parser(
        _ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
        attributes: [String: String] = [:]
    ) {
        stack.append(attributes["data-b"].flatMap(Int.init) ?? stack.last ?? nil)
        if name == "br", let block = stack.last ?? nil { texts[block, default: ""] += "\n" }
    }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        stack.removeLast()
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if let block = stack.last ?? nil { texts[block, default: ""] += string }
    }
}

private func parse(_ body: String, language: String = "de") throws -> ParsedChapter {
    let source = "<html xmlns:epub=\"x\"><head><title>T</title></head><body>\(body)</body></html>"
    let chapter = ChapterParser.parse(Data(source.utf8), spineIndex: 0, title: nil, language: language)
    let dom = try DOMText.read(chapter.html)
    #expect(dom.count == chapter.text.blocks.count)
    for block in chapter.text.blocks { #expect(dom[block.index] == block.text) }
    return chapter
}

@Suite struct ChapterParserTests {
    @Test func normalizesWhitespaceAcrossInlineTags() throws {
        let c = try parse("<h1> Erstes\n Kapitel </h1><p>\n  Ein <em> kursives </em>\n Wort.  </p>")
        #expect(c.text.blocks.map(\.text) == ["Erstes Kapitel", "Ein kursives Wort."])
        #expect(c.text.blocks[0].kind == .heading)
        #expect(c.text.title == "Erstes Kapitel")
    }

    @Test func mixedInlineAndBlockContent() throws {
        let c = try parse("<div>Vor <b>dem</b><p>Absatz</p>danach</div><a href='x.html'><div>Link</div></a>")
        #expect(c.text.blocks.map(\.text) == ["Vor dem", "Absatz", "danach", "Link"])
    }

    @Test func entitiesBreaksAndNoBreakSpace() throws {
        let c = try parse(
            "<p>z.&nbsp;B. &bdquo;Gr&uuml;&szlig;e&ldquo; &#8211; &#x1F600; a &amp; b &lt;c&gt;<br/>neu &#150; alt</p>")
        #expect(c.text.blocks[0].text == "z.\u{A0}B. „Grüße“ – 😀 a & b <c>\nneu – alt")
    }

    @Test func survivesBrokenMarkup() throws {
        let c = try parse("<p>Eins<p>Zwei <b>fett</p><p class=x id=a id=b>Drei & <i>vier</b></p></div><p>1 < 2")
        #expect(c.text.blocks.map(\.text) == ["Eins", "Zwei fett", "Drei & vier", "1 < 2"])
        _ = try parse("")
        _ = try parse("<p>\u{0}\u{1}Steuer\u{FFFF}zeichen</p>")
    }

    @Test func preservesPreformattedText() throws {
        #expect(try parse("<pre>\na  b\n  c</pre>").text.blocks[0].text == "\na  b\n  c")
    }

    @Test func dropsScriptsRemoteImagesAndPageNumbers() throws {
        let c = try parse(
            "<script>alert(1)</script><p onclick='x()'>Text<span epub:type='pagebreak'>12</span> weiter"
                + "<img src='https://evil.example/t.gif'/><a href='javascript:x()'>a</a></p>")
        #expect(c.text.blocks[0].text == "Text weitera")
        for bad in ["alert", "onclick", "evil", "javascript"] { #expect(!c.html.contains(bad)) }
    }

    @Test func marksNoteReferencesSilent() throws {
        let c = try parse(
            "<p>Satz.<sup><a href='#n1'>1</a></sup> E=mc<sup>2</sup> <a epub:type='noteref' href='#n'>*</a></p>")
        let block = c.text.blocks[0]
        let u = block.text as NSString
        #expect(
            Set(block.silentRanges.map { u.substring(with: NSRange(location: $0.start, length: $0.length)) }) == [
                "1", "*",
            ])
    }

    @Test func recordsLanguageRunsAndAnchors() throws {
        let c = try parse(
            "<p id='p1'>Er sagte <i lang='en'>good night</i>.</p><p xml:lang='fr'>Oui.</p><a id='end'/><p>Z</p>")
        let run = try #require(c.text.blocks[0].languageRuns.first)
        #expect(run.language == "en")
        #expect(
            (c.text.blocks[0].text as NSString).substring(
                with: NSRange(location: run.range.start, length: run.range.length)) == "good night")
        #expect(c.text.blocks[1].language == "fr")
        #expect(c.anchors["p1"] == 0)
        #expect(c.anchors["end"] == 2)
    }

    @Test func svgCoverBecomesImage() throws {
        let c = try parse("<svg viewBox='0 0 1 1'><image xlink:href='../cover.jpg'/></svg>")
        #expect(c.html.contains("<img src=\"../cover.jpg\""))
        #expect(c.text.blocks.isEmpty)
    }

    @Test func legacyEncodings() throws {
        let source = "<?xml version='1.0' encoding='ISO-8859-1'?><html><body><p>„Über Straßen“ – Ä</p></body></html>"
        let data = try #require(source.data(using: .windowsCP1252))
        let utf16 = try #require(source.data(using: .utf16))
        for d in [data, utf16] {
            let c = ChapterParser.parse(d, spineIndex: 0, title: nil, language: "de")
            #expect(c.text.blocks[0].text == "„Über Straßen“ – Ä")
        }
    }
}

/// Builds small EPUBs in memory.
struct Fixture {
    var files: [(String, String)] = []

    static func book(
        version: Int = 3, language: String? = "de", chapters: [String], extra: [(String, String)] = []
    ) -> Fixture {
        var manifest = "", spine = "", nav = "", points = ""
        var files: [(String, String)] = []
        for (i, body) in chapters.enumerated() {
            let name = "Kapitel \(i + 1).xhtml"
            let href = name.replacingOccurrences(of: " ", with: "%20")
            files.append(("OEBPS/Text/\(name)", "<html><body>\(body)</body></html>"))
            manifest += "<item id='c\(i)' href='Text/\(href)' media-type='application/xhtml+xml'/>"
            spine += "<itemref idref='c\(i)'/>"
            nav +=
                "<li><a href='Text/\(href)'>Kapitel &amp; \(i + 1)</a><ol><li><a href='Text/\(href)#s'>Teil</a></li></ol></li>"
            points +=
                "<navPoint><navLabel><text>Kapitel &amp; \(i + 1)</text></navLabel><content src='Text/\(href)'/></navPoint>"
        }
        if version == 3 {
            manifest += "<item id='nav' properties='nav' href='nav.xhtml' media-type='application/xhtml+xml'/>"
            files.append(
                (
                    "OEBPS/nav.xhtml",
                    "<html><body><nav epub:type='landmarks'><ol><li><a href='x'>No</a></li></ol></nav><nav epub:type='toc'><h1>Inhalt</h1><ol>\(nav)</ol></nav></body></html>"
                ))
        } else {
            manifest += "<item id='ncx' href='toc.ncx' media-type='application/x-dtbncx+xml'/>"
            files.append(("OEBPS/toc.ncx", "<ncx><navMap>\(points)</navMap></ncx>"))
        }
        let lang = language.map { "<dc:language>\($0)</dc:language>" } ?? ""
        files.append(
            (
                "OEBPS/content.opf",
                "<?xml version='1.0'?><package version='\(version).0'><metadata xmlns:dc='d'><dc:title>Die Straße</dc:title><dc:creator>Jörg Müller</dc:creator>\(lang)<meta name='cover' content='cov'/></metadata><manifest>\(manifest)<item id='cov' href='Images/Cover.jpg' media-type='image/jpeg'/></manifest><spine toc='ncx'>\(spine)</spine></package>"
            ))
        files.append(("OEBPS/images/cover.jpg", "JPEG"))
        files.append(
            (
                "META-INF/container.xml",
                "<container><rootfiles><rootfile full-path='OEBPS/content.opf'/></rootfiles></container>"
            ))
        return Fixture(files: files + extra)
    }

    func write(to url: URL) throws {
        let archive = try Archive(url: url, accessMode: .create)
        for (path, text) in files {
            let data = Data(text.utf8)
            try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count)) { position, size in
                data.subdata(in: Int(position)..<Int(position) + size)
            }
        }
    }
}

@Suite final class ImporterTests {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("epub-\(UUID().uuidString)")
    var source: URL { dir.appendingPathComponent("in.epub") }
    var importer: EPUBImporter { EPUBImporter(booksDirectory: dir.appendingPathComponent("books")) }

    init() throws { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: dir) }

    @Test(arguments: [2, 3]) func importsBothVersions(version: Int) throws {
        try Fixture.book(version: version, chapters: ["<p>Hallo Welt</p>", "<h2 id='s'>Zwei</h2>"]).write(to: source)
        let book = try importer.importBook(from: source)
        #expect(book.title == "Die Straße")
        #expect(book.author == "Jörg Müller")
        #expect(book.language == "de")
        #expect(book.coverFile == "cover.jpg")
        let open = try EPUBBook(directory: importer.booksDirectory.appendingPathComponent(book.id), language: "de")
        #expect(open.package.spine.map(\.length) == [10, 4])
        #expect(open.package.toc.first?.title == "Kapitel & 1")
        #expect(open.package.toc.count == (version == 3 ? 4 : 2))
        #expect(open.chapterTitle(spineIndex: 1) == "Kapitel & 2")
        let url = try #require(open.url(forSpine: 1))
        #expect(open.spineIndex(for: url) == 1)
        #expect(open.progress(spineIndex: 1, lengthBefore: 4) == 1)
        #expect(open.position(atProgress: 0.8).spineIndex == 1)
        #expect(open.resource("OEBPS/Images/Cover.jpg") == Data("JPEG".utf8))
        #expect(open.resource("../../in.epub") == nil)
    }

    @Test func detectsLanguageWhenMissing() throws {
        let text = "<p>Der alte Mann ging langsam über die Straße und dachte an seine Kindheit im Dorf.</p>"
        try Fixture.book(language: nil, chapters: [String(repeating: text, count: 8)]).write(to: source)
        #expect(try importer.importBook(from: source).language.hasPrefix("de"))
    }

    @Test func englishLicenseDoesNotOverruleAGermanBook() throws {
        let german = "<p>Der alte Mann ging langsam über die Straße und dachte an seine Kindheit im Dorf.</p>"
        let license = "<p>You may copy it, give it away or re-use it under the terms of the license included.</p>"
        let body = String(repeating: german, count: 200)
        try Fixture.book(chapters: [String(repeating: license, count: 5) + body, String(repeating: license, count: 60)])
            .write(to: source)
        #expect(try importer.importBook(from: source).language == "de")
    }

    @Test func rejectsDRMButNotObfuscatedFonts() throws {
        func encryption(_ algorithm: String) -> (String, String) {
            (
                "META-INF/encryption.xml",
                "<encryption><enc:EncryptedData><enc:EncryptionMethod Algorithm='\(algorithm)'/></enc:EncryptedData></encryption>"
            )
        }
        try Fixture.book(chapters: ["<p>x</p>"], extra: [encryption("http://www.w3.org/2001/04/xmlenc#aes128-cbc")])
            .write(to: source)
        #expect(throws: EPUBError.drmProtected) { try importer.importBook(from: source) }
        try FileManager.default.removeItem(at: source)
        try Fixture.book(chapters: ["<p>x</p>"], extra: [encryption("http://www.idpf.org/2008/embedding")]).write(
            to: source)
        #expect(throws: Never.self) { try importer.importBook(from: source) }
    }

    @Test func garbageFailsCleanly() throws {
        try Data("not a zip".utf8).write(to: source)
        #expect(throws: EPUBError.notAnEPUB) { try importer.importBook(from: source) }
        try FileManager.default.removeItem(at: source)
        try Fixture(files: [("hello.txt", "x")]).write(to: source)
        #expect(throws: EPUBError.notAnEPUB) { try importer.importBook(from: source) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: importer.booksDirectory.path).isEmpty)
    }

    @Test func zipEntriesCannotEscape() throws {
        try Fixture.book(chapters: ["<p>x</p>"], extra: [("../../../escaped.txt", "x")]).write(to: source)
        _ = try importer.importBook(from: source)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("escaped.txt").path))
        #expect(
            !FileManager.default.fileExists(atPath: importer.booksDirectory.appendingPathComponent("escaped.txt").path))
    }
}

@Test(arguments: [
    ("p{font-size:12px;color:#123}", "p{font-size:0.75rem;color:#123}"),
    ("p { FONT-SIZE : 12pt !important }", "p { FONT-SIZE : 1rem !important }"),
    ("a{font: italic 16px/20px Georgia}", "a{font: italic 1rem/20px Georgia}"),
    ("b{font-size:medium} i{font-size:1.2em}", "b{font-size:1rem} i{font-size:1.2em}"),
    ("@font-face{font-family:x12px;src:url(a12px.ttf)}", "@font-face{font-family:x12px;src:url(a12px.ttf)}"),
]) func publisherFontSizesBecomeRelative(css: String, expected: String) {
    #expect(PublisherCSS.scalable(css) == expected)
}

/// Optional check with real books: `READER_BOOKS=/folder swift test --filter realBooks`.
@Test(.enabled(if: ProcessInfo.processInfo.environment["READER_BOOKS"] != nil))
func realBooksParseConsistently() throws {
    let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["READER_BOOKS"] ?? "")
    let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: out) }
    for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    where file.pathExtension == "epub" {
        let start = Date()
        let book = try EPUBImporter(booksDirectory: out).importBook(from: file)
        let open = try EPUBBook(directory: out.appendingPathComponent(book.id), language: book.language)
        print(
            "BOOK", file.lastPathComponent, "|", book.title, "|", book.author, "|", book.language, "| cover",
            book.coverFile ?? "-", "| spine", open.package.spine.count, "toc", open.package.toc.count, "chars",
            open.totalLength, "| \(Date().timeIntervalSince(start)) s")
        for index in open.package.spine.indices {
            let chapter = try open.chapter(index)
            let dom = try DOMText.read(chapter.html)
            #expect(chapter.text.blocks.allSatisfy { dom[$0.index] == $0.text }, "\(file.lastPathComponent) \(index)")
        }
    }
}
