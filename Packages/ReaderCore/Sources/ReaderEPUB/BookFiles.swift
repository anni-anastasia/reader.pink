import Foundation

/// Read access to an unpacked book. Paths never escape `root`.
struct BookFiles: Sendable {
    let root: URL

    func url(for path: String) -> URL? {
        let parts = Self.normalize(path)
        guard !parts.isEmpty else { return nil }
        let exact = parts.reduce(root) { $0.appendingPathComponent($1) }
        if FileManager.default.fileExists(atPath: exact.path) { return exact }
        // Files authored on case-insensitive systems often reference `Images/x.jpg` as `images/X.jpg`.
        var current = root
        for part in parts {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: current.path),
                let match = names.first(where: { $0.caseInsensitiveCompare(part) == .orderedSame })
            else { return nil }
            current = current.appendingPathComponent(match)
        }
        return current
    }

    func exists(_ path: String) -> Bool { url(for: path) != nil }
    func data(at path: String) -> Data? { url(for: path).flatMap { try? Data(contentsOf: $0) } }

    /// Splits a path into components, resolving `.` and `..` without going above the root.
    static func normalize(_ path: String) -> [String] {
        var out: [String] = []
        for part in path.split(whereSeparator: { $0 == "/" || $0 == "\\" }) {
            if part == "." { continue }
            if part == ".." { _ = out.popLast() } else { out.append(String(part)) }
        }
        return out
    }

    /// Resolves an href against a directory inside the book.
    static func resolve(_ href: String, relativeTo directory: String) -> (path: String, fragment: String?) {
        let halves = href.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let raw = halves.first ?? ""
        let path = raw.removingPercentEncoding ?? raw
        let fragment = halves.count > 1 ? halves[1].removingPercentEncoding ?? halves[1] : nil
        let full = path.hasPrefix("/") ? path : directory + "/" + path
        return (normalize(full).joined(separator: "/"), fragment?.isEmpty == false ? fragment : nil)
    }
}
