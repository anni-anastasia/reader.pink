import Foundation
import ReaderModels

/// An imported book, ready to read. Stateless apart from its files; callers cache parsed chapters.
public struct EPUBBook: Sendable {
    /// URL scheme used to serve book files to the web view.
    public static let scheme = "reader-book"
    static let indexFile = "package.json"
    static let contentDirectory = "content"

    public let directory: URL
    public let package: EPUBPackage
    public let language: String
    private let files: BookFiles

    /// - Parameter language: the effective book language (user override included).
    public init(directory: URL, language: String) throws {
        self.directory = directory
        self.language = language
        self.files = BookFiles(root: directory.appendingPathComponent(Self.contentDirectory, isDirectory: true))
        let data = try Data(contentsOf: directory.appendingPathComponent(Self.indexFile))
        self.package = try JSONDecoder().decode(EPUBPackage.self, from: data)
    }

    public func chapter(_ spineIndex: Int) throws -> ParsedChapter {
        guard package.spine.indices.contains(spineIndex) else { throw EPUBError.damaged }
        let item = package.spine[spineIndex]
        guard let data = files.data(at: item.path) else { throw EPUBError.damaged }
        return ChapterParser.parse(data, spineIndex: spineIndex, title: item.title, language: language)
    }

    /// Resource (image, stylesheet, font) by path inside the book. Stylesheets are adapted to scale with the reader.
    public func resource(_ path: String) -> Data? {
        guard let data = files.data(at: path) else { return nil }
        guard path.lowercased().hasSuffix(".css") else { return data }
        // Lossy decoding only affects the rare non-ASCII comment or font name.
        return Data(PublisherCSS.scalable(String(decoding: data, as: UTF8.self)).utf8)
    }

    public func url(forSpine index: Int) -> URL? {
        guard package.spine.indices.contains(index) else { return nil }
        var parts = URLComponents()
        parts.scheme = Self.scheme
        parts.host = "book"
        parts.path = "/" + package.spine[index].path
        return parts.url
    }

    public func spineIndex(for url: URL) -> Int? {
        guard url.scheme == Self.scheme else { return nil }
        let path = BookFiles.normalize(url.path(percentEncoded: false)).joined(separator: "/")
        return package.spine.firstIndex { $0.path.caseInsensitiveCompare(path) == .orderedSame }
    }

    // MARK: Progress

    public var totalLength: Int { max(1, package.spine.reduce(0) { $0 + ($1.isLinear ? $1.length : 0) }) }

    /// 0...1 for a position, given how many UTF-16 units precede it in its chapter.
    public func progress(spineIndex: Int, lengthBefore: Int) -> Double {
        let earlier = package.spine.prefix(spineIndex).reduce(0) { $0 + ($1.isLinear ? $1.length : 0) }
        let own = package.spine.indices.contains(spineIndex) && package.spine[spineIndex].isLinear ? lengthBefore : 0
        return min(1, max(0, Double(earlier + own) / Double(totalLength)))
    }

    /// The chapter and share of it (0...1) at an overall progress; used by the scrubber.
    public func position(atProgress value: Double) -> (spineIndex: Int, fraction: Double) {
        var remaining = Int(min(1, max(0, value)) * Double(totalLength))
        var last = 0
        for (i, item) in package.spine.enumerated() where item.isLinear && item.length > 0 {
            last = i
            if remaining < item.length { return (i, Double(remaining) / Double(item.length)) }
            remaining -= item.length
        }
        return (last, 1)
    }

    /// Title of the chapter a spine item belongs to: its first TOC entry, or the last one before it.
    public func chapterTitle(spineIndex: Int) -> String? {
        package.toc.first { $0.spineIndex == spineIndex }?.title
            ?? package.toc.last { $0.spineIndex < spineIndex }?.title ?? package.spine[safe: spineIndex]?.title
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
