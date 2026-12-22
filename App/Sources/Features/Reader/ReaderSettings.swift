import Observation
import ReaderText
import SwiftUI

enum ReadingMode: String, Codable, CaseIterable, Identifiable {
    case paged, scroll, focus
    var id: Self { self }
    var symbol: String {
        switch self {
        case .paged: "book.pages"
        case .scroll: "scroll"
        case .focus: "text.alignleft"
        }
    }
}

enum ReaderTheme: String, Codable, CaseIterable, Identifiable {
    case system, light, sepia, gray, black
    var id: Self { self }

    struct Palette: Equatable {
        var background: UInt32
        var text: UInt32
        var isDark: Bool
        var backgroundColor: Color { Color(hex: background) }
        var textColor: Color { Color(hex: text) }
    }

    func palette(_ scheme: ColorScheme) -> Palette {
        switch self {
        case .system:
            scheme == .dark ? ReaderTheme.gray.palette(scheme) : ReaderTheme.light.palette(scheme)
        case .light: Palette(background: 0xFFFFFF, text: 0x1A1A1A, isDark: false)
        case .sepia: Palette(background: 0xF8F0E0, text: 0x3D3020, isDark: false)
        case .gray: Palette(background: 0x1E1E20, text: 0xD6D6D8, isDark: true)
        case .black: Palette(background: 0x000000, text: 0xBEBEC2, isDark: true)
        }
    }
}

enum ReaderFont: String, Codable, CaseIterable, Identifiable {
    case publisher, newYork, georgia, palatino, system, avenir
    var id: Self { self }
    var css: String? {
        switch self {
        case .publisher: nil
        case .newYork: "ui-serif, 'New York', serif"
        case .georgia: "Georgia, serif"
        case .palatino: "Palatino, 'Palatino Linotype', serif"
        case .system: "-apple-system, system-ui, sans-serif"
        case .avenir: "'Avenir Next', sans-serif"
        }
    }
    var name: String {
        switch self {
        case .publisher: localized("font.publisher")
        case .newYork: "New York"
        case .georgia: "Georgia"
        case .palatino: "Palatino"
        case .system: "San Francisco"
        case .avenir: "Avenir Next"
        }
    }
}

struct ReaderStyle: Codable, Equatable {
    var mode: ReadingMode = .paged
    var theme: ReaderTheme = .system
    var font: ReaderFont = .newYork
    /// Percent of the body text size.
    var fontSize: Double = 112
    var lineHeight: Double = 1.5
    var margin: Double = 24
    var justify = true
    var hyphenate = true

    /// App rules use !important because publisher styles are kept and often set sizes and colors on every paragraph.
    func css(palette: ReaderTheme.Palette, accent: UInt32, size: CGSize) -> String {
        let text = Self.hex(palette.text)
        let background = Self.hex(palette.background)
        let highlightAlpha = palette.isDark ? 0.38 : 0.45
        let family =
            font.css.map { "body, body *:not(code):not(pre):not(kbd):not(samp) { font-family: \($0) !important; }" }
            ?? ""
        let hyphens = hyphenate ? "auto" : "manual"
        let align = justify ? "justify" : "start"
        let layout: String
        switch mode {
        case .paged:
            layout = """
                html { height: \(size.height)px !important; width: \(size.width)px !important; }
                body { height: \(size.height)px !important; width: \(size.width)px !important;
                  padding: 12px \(margin)px !important; column-width: \(size.width - 2 * margin)px !important;
                  column-gap: \(2 * margin)px !important; column-fill: auto !important; }
                img { max-height: \(size.height - 32)px !important; }
                """
        case .scroll, .focus:
            let vertical = mode == .focus ? size.height * 0.4 : 24
            layout = "body { padding: \(vertical)px \(margin)px !important; }"
        }
        return """
            :root { color-scheme: \(palette.isDark ? "dark" : "light"); }
            html { margin: 0 !important; padding: 0 !important; background: \(background) !important;
              -webkit-text-size-adjust: none; font-size: \(17 * fontSize / 100)px !important; }
            body { margin: 0 !important; box-sizing: border-box !important; max-width: none !important;
              background: \(background) !important; color: \(text) !important; font-size: 1rem !important;
              line-height: \(lineHeight) !important; overflow-wrap: break-word; border: 0 !important;
              -webkit-hyphens: \(hyphens) !important; hyphens: \(hyphens) !important; }
            body * { color: inherit !important; background-color: transparent !important; line-height: inherit !important;
              max-width: 100%; }
            p, li, dd, blockquote { text-align: \(align); orphans: 2; widows: 2; }
            h1, h2, h3, h4, h5, h6 { text-align: start; line-height: 1.25 !important; -webkit-hyphens: manual !important;
              hyphens: manual !important; break-after: avoid; }
            a { color: \(Self.hex(accent)) !important; text-decoration: none; }
            img { max-width: 100% !important; height: auto; object-fit: contain; break-inside: avoid; }
            .reader-image img { display: block; margin: 0 auto !important; width: 100% !important;
              height: \(max(100, size.height - 32))px !important; }
            pre { white-space: pre-wrap; }
            table { font-size: 0.85em; }
            \(family)
            \(layout)
            #reader-footer { margin: 48px 0 24px; padding: 16px; text-align: center !important; border-radius: 14px;
              color: \(Self.hex(accent)) !important; background: \(text)14 !important; font: 600 17px -apple-system !important; }
            .reader-focus .rb { opacity: 0.22; transition: opacity 0.25s; }
            .reader-focus .rb.reader-current { opacity: 1; }
            ::highlight(reader-yellow) { background-color: rgba(255, 204, 0, \(highlightAlpha)); }
            ::highlight(reader-green) { background-color: rgba(52, 199, 89, \(highlightAlpha)); }
            ::highlight(reader-blue) { background-color: rgba(50, 173, 230, \(highlightAlpha)); }
            ::highlight(reader-pink) { background-color: rgba(255, 45, 120, \(highlightAlpha)); }
            ::highlight(reader-spoken) { background-color: \(Self.hex(accent))55; }
            ::highlight(reader-found) { background-color: rgba(255, 149, 0, 0.6); }
            """
    }

    static func hex(_ value: UInt32) -> String { "#" + String(format: "%06x", value) }
}

/// Reading preferences shared by all books. Persisted as JSON so new fields fall back to defaults together.
@Observable
@MainActor
final class ReaderSettings {
    private let defaults: UserDefaults
    var style: ReaderStyle { didSet { store(style, "reader.style") } }
    var rsvp: RSVPSettings { didSet { store(rsvp, "reader.rsvp") } }
    /// Primary language code → voice id.
    var voices: [String: String] { didSet { store(voices, "speech.voices") } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        func load<T: Decodable>(_ key: String, _ fallback: T) -> T {
            defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) } ?? fallback
        }
        style = load("reader.style", ReaderStyle())
        rsvp = load("reader.rsvp", RSVPSettings())
        voices = load("speech.voices", [:])
    }

    private func store<T: Encodable>(_ value: T, _ key: String) {
        defaults.set(try? JSONEncoder().encode(value), forKey: key)
    }
}
