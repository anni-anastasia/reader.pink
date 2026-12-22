import Foundation
import ReaderModels
import ReaderText
import ZIPFoundation

public enum EPUBError: Error, Equatable, Sendable {
    case notAnEPUB, drmProtected, damaged, noReadableContent, tooLarge
}

/// Unpacks and validates an EPUB. A failed import leaves nothing behind.
public struct EPUBImporter: Sendable {
    private static let maxUnpackedSize: UInt64 = 2_000_000_000
    /// Font obfuscation is not DRM; affected fonts fall back to the reader's own.
    private static let fontAlgorithms: Set<String> = [
        "http://www.idpf.org/2008/embedding", "http://ns.adobe.com/pdf/enc#rc",
    ]

    /// Directory that holds one subdirectory per book id.
    public let booksDirectory: URL
    public init(booksDirectory: URL) { self.booksDirectory = booksDirectory }

    /// Blocking; call off the main actor.
    public func importBook(from source: URL) throws -> Book {
        let fm = FileManager.default
        let id = ULID.generate()
        try fm.createDirectory(at: booksDirectory, withIntermediateDirectories: true)
        let staging = booksDirectory.appendingPathComponent(".import-\(id)", isDirectory: true)
        defer { try? fm.removeItem(at: staging) }
        let content = staging.appendingPathComponent(EPUBBook.contentDirectory, isDirectory: true)
        try unpack(source, to: content)

        let files = BookFiles(root: content)
        try checkDRM(files)
        var package = try PackageReader(files: files).read()

        // One pass over all chapters: lengths for progress plus a sample from the middle for language detection.
        var sample = TextSample()
        for i in package.spine.indices {
            try Task.checkCancellation()
            guard let data = files.data(at: package.spine[i].path) else { throw EPUBError.damaged }
            let chapter = ChapterParser.parse(data, spineIndex: i, title: nil, language: "")
            package.spine[i].length = chapter.text.utf16Length
            if package.spine[i].title == nil {
                package.spine[i].title = chapter.text.title.map { String($0.prefix(120)) }
            }
            for block in chapter.text.blocks { sample.add(block.text) }
        }

        let title = package.title.isEmpty ? source.deletingPathExtension().lastPathComponent : package.title
        var coverFile: String?
        if let path = package.coverPath, let data = files.data(at: path) {
            let name = "cover." + ((path as NSString).pathExtension.lowercased())
            try data.write(to: staging.appendingPathComponent(name))
            coverFile = name
        }
        try JSONEncoder().encode(package).write(to: staging.appendingPathComponent(EPUBBook.indexFile))
        try fm.moveItem(at: staging, to: booksDirectory.appendingPathComponent(id, isDirectory: true))
        return Book(
            id: id, title: title, author: package.author,
            language: LanguageDetector.resolve(declared: package.declaredLanguage, sample: sample.text),
            coverFile: coverFile)
    }

    private func unpack(_ source: URL, to target: URL) throws {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        if fm.fileExists(atPath: source.path, isDirectory: &isDirectory), isDirectory.boolValue {
            // Apple Books stores some EPUBs as folders.
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: source, to: target)
            return
        }
        let archive: Archive
        do {
            archive = try Archive(url: source, accessMode: .read, pathEncoding: nil)
        } catch {
            throw EPUBError.notAnEPUB
        }
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        var total: UInt64 = 0
        for entry in archive where entry.type == .file {
            try Task.checkCancellation()
            total += entry.uncompressedSize
            guard total < Self.maxUnpackedSize else { throw EPUBError.tooLarge }
            // Normalizing removes `..`, so an entry can never be written outside `target`.
            let parts = BookFiles.normalize(entry.path)
            guard !parts.isEmpty else { continue }
            let url = parts.reduce(target) { $0.appendingPathComponent($1) }
            do {
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                _ = try archive.extract(entry, to: url)
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                continue  // Duplicate entry name: keep the first.
            } catch let error as CocoaError where error.code == .fileWriteOutOfSpace {
                throw error
            } catch {
                throw EPUBError.damaged
            }
        }
    }

    private func checkDRM(_ files: BookFiles) throws {
        guard let data = files.data(at: "META-INF/encryption.xml") else { return }
        let methods = MarkupParser.parse(data, mode: .xml).descendants("encrypteddata")
            .compactMap { $0.first("encryptionmethod")?.attribute("algorithm")?.lowercased() }
        if methods.contains(where: { !Self.fontAlgorithms.contains($0) }) { throw EPUBError.drmProtected }
    }
}

/// Snippets spread evenly over a text of unknown length, so that license pages or a foreign preface don't decide the
/// language of the book.
struct TextSample {
    private var snippets: [String] = []
    private var stride = 1
    private var seen = 0
    var text: String { snippets.joined(separator: "\n") }

    mutating func add(_ block: String) {
        defer { seen += 1 }
        guard seen % stride == 0 else { return }
        snippets.append(String(block.prefix(200)))
        if snippets.count >= 128 {
            snippets = snippets.enumerated().filter { $0.offset % 2 == 0 }.map(\.element)
            stride *= 2
        }
    }
}
