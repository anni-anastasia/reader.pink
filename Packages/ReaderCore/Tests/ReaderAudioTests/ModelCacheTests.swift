import Foundation
import Testing

@testable import ReaderAudio

@Suite struct ModelCacheTests {
    @Test func removesCompiledModelsOnlyAfterTheAppHasMoved() throws {
        let directory = try TemporaryDirectory()
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let cache = directory.file("com.apple.e5rt.e5bundlecache"), other = directory.file("other")
        func fill() throws {
            for url in [cache, other] {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                try Data([1]).write(to: url.appendingPathComponent("model"))
            }
        }
        func start(_ path: String) { ModelCache.removeStale(in: directory.url, appPath: path, defaults: defaults) }

        try fill()
        start("/a/App.app")
        #expect(try directory.contents() == ["other"], "left by a version that didn't clean up")
        try fill()
        start("/a/App.app")
        #expect(try directory.contents() == ["com.apple.e5rt.e5bundlecache", "other"])
        start("/b/App.app")
        #expect(try directory.contents() == ["other"])
        // Nothing to remove is fine, too.
        start("/c/App.app")
        #expect(defaults.string(forKey: ModelCache.key) == "/c/App.app")
    }
}
