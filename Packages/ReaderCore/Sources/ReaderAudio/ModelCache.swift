import Foundation

/// Core ML keeps compiled copies of the voices in the app's caches, over 50 MB per set. It finds them by the path of the
/// app, which changes with every update, and never removes the old ones.
public enum ModelCache {
    static let key = "modelCache.appPath"

    /// Must run before the first model is loaded. After an update, the voices have to be compiled again anyway, so
    /// nothing is lost.
    /// - Parameter caches: The app's own directory in Library/Caches.
    public static func removeStale(in caches: URL, appPath: String, defaults: UserDefaults) {
        guard defaults.string(forKey: key) != appPath else { return }
        do {
            try FileManager.default.removeItem(at: caches.appendingPathComponent("com.apple.e5rt.e5bundlecache"))
        } catch CocoaError.fileNoSuchFile {
        } catch {
            return  // Tried again at the next launch.
        }
        defaults.set(appPath, forKey: key)
    }
}
