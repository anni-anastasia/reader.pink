import Observation
import SwiftUI

enum Spacing {
    static let xs: CGFloat = 4
    static let s: CGFloat = 8
    static let m: CGFloat = 16
    static let l: CGFloat = 24
    static let xl: CGFloat = 40
}

extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255)
    }
}

/// User-pickable accent color. Default pink; persisted as RGB in UserDefaults.
@Observable
@MainActor
final class AccentStore {
    static let defaultHex: UInt32 = 0xFF388F
    private static let key = "appearance.accentHex"
    private let defaults: UserDefaults

    private(set) var hex: UInt32 { didSet { defaults.set(Int(hex), forKey: Self.key) } }

    var color: Color {
        get { Color(hex: hex) }
        set {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            UIColor(newValue).getRed(&r, green: &g, blue: &b, alpha: &a)
            func byte(_ v: CGFloat) -> UInt32 { UInt32((min(1, max(0, v)) * 255).rounded()) }
            hex = byte(r) << 16 | byte(g) << 8 | byte(b)
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        hex = (defaults.object(forKey: Self.key) as? Int).map { UInt32(clamping: $0) } ?? Self.defaultHex
    }

    func reset() { hex = Self.defaultHex }
}

/// Looks up a localization key that is only known at runtime (enum raw values).
/// Never write `Text("prefix.\(value)")` for this: interpolation turns the key into a format string.
func localized(_ key: String) -> String {
    Bundle.main.localizedString(forKey: key, value: nil, table: nil)
}
/// Same, with format arguments.
func localized(_ key: String, _ arguments: any CVarArg...) -> String {
    String(format: localized(key), locale: .current, arguments: arguments)
}

func formatDuration(_ seconds: Double) -> String {
    let total = max(0, Int(seconds.isFinite ? seconds : 0))
    let (h, m, s) = (total / 3600, total / 60 % 60, total % 60)
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
}

func languageName(_ code: String) -> String { Locale.current.localizedString(forIdentifier: code) ?? code }

/// Empty list state: hint text + icon.
struct EmptyStateView: View {
    let title: LocalizedStringKey
    let message: LocalizedStringKey
    let systemImage: String

    var body: some View {
        ContentUnavailableView(title, systemImage: systemImage, description: Text(message))
    }
}

/// Cover image, or a generated one with the title.
struct CoverView: View {
    let url: URL?
    let title: String
    var symbol = "book.closed"
    var contentMode = ContentMode.fill
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: contentMode)
            } else {
                LinearGradient(
                    colors: [Color.accentColor.opacity(0.75), Color.accentColor.opacity(0.4)], startPoint: .top,
                    endPoint: .bottom)
                VStack(spacing: Spacing.s) {
                    Image(systemName: symbol)
                    Text(title).font(.caption.bold()).lineLimit(4).multilineTextAlignment(.center)
                }
                .foregroundStyle(.white).padding(Spacing.s)
            }
        }
        .task(id: url) {
            guard let url else { image = nil; return }
            image = await Task.detached { Self.thumbnail(url) }.value
        }
        .accessibilityHidden(true)
    }

    /// Covers can be several thousand pixels wide; decode only what a grid cell needs.
    private nonisolated static func thumbnail(_ url: URL) -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 700,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        return UIImage(cgImage: image)
    }
}
