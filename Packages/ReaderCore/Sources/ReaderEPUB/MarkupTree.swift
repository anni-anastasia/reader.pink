import Foundation

/// A node of the tolerant markup tree. Text nodes have an empty name.
final class MarkupNode {
    let name: String
    var attributes: [String: String]
    var children: [MarkupNode] = []
    var text: String
    weak var parent: MarkupNode?

    init(name: String, attributes: [String: String] = [:], text: String = "") {
        self.name = name
        self.attributes = attributes
        self.text = text
    }

    var isText: Bool { name.isEmpty }
    /// Name without namespace prefix (`dc:title` → `title`).
    var localName: String { name.split(separator: ":").last.map(String.init) ?? name }

    /// Attribute by local name, ignoring any namespace prefix.
    func attribute(_ local: String) -> String? {
        attributes[local] ?? attributes.first { $0.key.hasSuffix(":\(local)") }?.value
    }

    /// All text below this node with whitespace collapsed.
    var collapsedText: String {
        var out = ""
        var stack = [self]
        while let node = stack.popLast() {
            if node.isText { out += node.text } else if node.name == "br" { out += " " }
            stack.append(contentsOf: node.children.reversed())
        }
        return out.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    func descendants(_ local: String) -> [MarkupNode] {
        var found: [MarkupNode] = []
        var stack: [MarkupNode] = Array(children.reversed())
        while let node = stack.popLast() {
            if node.localName == local { found.append(node) }
            stack.append(contentsOf: node.children.reversed())
        }
        return found
    }

    func first(_ local: String) -> MarkupNode? { descendants(local).first }
}

/// Parses XHTML, HTML, and XML without ever failing. Real-world EPUBs contain undeclared entities, unclosed tags,
/// and wrong encodings, all of which make `XMLParser` give up on the whole chapter.
struct MarkupParser {
    enum Mode { case html, xml }

    private static let voidTags: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr",
    ]
    private static let closesParagraph: Set<String> = [
        "p", "div", "ul", "ol", "dl", "table", "blockquote", "pre", "h1", "h2", "h3", "h4", "h5", "h6", "hr",
        "section", "article", "aside", "header", "footer", "figure",
    ]
    private static let maxDepth = 200

    private let mode: Mode
    private let input: [UInt8]
    private var pos = 0

    private init(_ string: String, mode: Mode) {
        self.mode = mode
        self.input = Array(string.utf8)
    }

    static func parse(_ string: String, mode: Mode) -> MarkupNode {
        var parser = MarkupParser(string, mode: mode)
        return parser.run()
    }

    static func parse(_ data: Data, mode: Mode) -> MarkupNode {
        parse(TextDecoding.string(from: data), mode: mode)
    }

    private mutating func run() -> MarkupNode {
        let root = MarkupNode(name: "#root")
        var stack = [root]

        func append(_ node: MarkupNode) {
            guard let top = stack.last else { return }
            node.parent = top
            top.children.append(node)
        }

        while pos < input.count {
            if input[pos] != UInt8(ascii: "<") {
                let start = pos
                while pos < input.count, input[pos] != UInt8(ascii: "<") { pos += 1 }
                append(MarkupNode(name: "", text: Entities.decode(slice(start, pos))))
                continue
            }
            if hasPrefix("<!--") {
                pos += 4
                skip(past: "-->")
            } else if hasPrefix("<![CDATA[") {
                pos += 9
                let start = pos
                skip(past: "]]>")
                let closed = pos >= 3 && slice(max(start, pos - 3), pos) == "]]>"
                append(MarkupNode(name: "", text: slice(start, closed ? pos - 3 : pos)))
            } else if hasPrefix("<!") {
                skipDeclaration()
            } else if hasPrefix("<?") {
                skip(past: "?>")
            } else if hasPrefix("</") {
                pos += 2
                let name = readName()
                skip(past: ">")
                if let index = stack.lastIndex(where: { $0.name == name }), index > 0 {
                    stack.removeSubrange(index...)
                }
            } else if pos + 1 < input.count, Self.isNameStart(input[pos + 1]) {
                pos += 1
                let name = readName()
                let (attributes, selfClosing) = readAttributes()
                if mode == .html { autoClose(for: name, stack: &stack) }
                let node = MarkupNode(name: name, attributes: attributes)
                append(node)
                if selfClosing || (mode == .html && Self.voidTags.contains(name)) { continue }
                if mode == .html, name == "script" || name == "style" {
                    let start = pos
                    let end = find("</\(name)", from: pos, ignoringCase: true) ?? input.count
                    node.children = [MarkupNode(name: "", text: slice(start, end))]
                    pos = end
                    skip(past: ">")
                } else if stack.count < Self.maxDepth {
                    stack.append(node)
                }
            } else {
                append(MarkupNode(name: "", text: "<"))
                pos += 1
            }
        }
        return root
    }

    private func autoClose(for name: String, stack: inout [MarkupNode]) {
        if Self.closesParagraph.contains(name), stack.last?.name == "p" { stack.removeLast() }
        if name == "li", stack.last?.name == "li" { stack.removeLast() }
        if name == "dt" || name == "dd", let top = stack.last?.name, top == "dt" || top == "dd" { stack.removeLast() }
        if name == "td" || name == "th", let top = stack.last?.name, top == "td" || top == "th" { stack.removeLast() }
    }

    // MARK: Scanning

    private static func isNameStart(_ c: UInt8) -> Bool {
        (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 || c >= 128
    }
    private static func isSpace(_ c: UInt8) -> Bool { c == 32 || (c >= 9 && c <= 13) }

    private func slice(_ a: Int, _ b: Int) -> String { String(decoding: input[a..<max(a, b)], as: UTF8.self) }

    private func hasPrefix(_ prefix: String) -> Bool {
        let bytes = prefix.utf8
        return pos + bytes.count <= input.count && input[pos..<(pos + bytes.count)].elementsEqual(bytes)
    }

    private func find(_ needle: String, from: Int, ignoringCase: Bool = false) -> Int? {
        let bytes = Array(needle.utf8)
        guard from + bytes.count <= input.count else { return nil }
        for i in from...(input.count - bytes.count) {
            var matches = true
            for j in 0..<bytes.count {
                var c = input[i + j]
                if ignoringCase, c >= 65, c <= 90 { c += 32 }
                if c != bytes[j] { matches = false; break }
            }
            if matches { return i }
        }
        return nil
    }

    private mutating func skip(past needle: String) {
        pos = find(needle, from: pos).map { $0 + needle.utf8.count } ?? input.count
    }

    /// Skips `<!DOCTYPE …>` including an internal subset in brackets.
    private mutating func skipDeclaration() {
        var depth = 0
        while pos < input.count {
            let c = input[pos]
            pos += 1
            if c == UInt8(ascii: "[") { depth += 1 }
            if c == UInt8(ascii: "]") { depth -= 1 }
            if c == UInt8(ascii: ">"), depth <= 0 { return }
        }
    }

    private mutating func readName() -> String {
        let start = pos
        while pos < input.count {
            let c = input[pos]
            if Self.isSpace(c) || c == UInt8(ascii: ">") || c == UInt8(ascii: "/") || c == UInt8(ascii: "=") { break }
            pos += 1
        }
        return slice(start, pos).lowercased()
    }

    private mutating func readAttributes() -> ([String: String], Bool) {
        var result: [String: String] = [:]
        while pos < input.count {
            let c = input[pos]
            if Self.isSpace(c) { pos += 1; continue }
            if c == UInt8(ascii: ">") { pos += 1; return (result, false) }
            if c == UInt8(ascii: "/") {
                pos += 1
                if pos < input.count, input[pos] == UInt8(ascii: ">") { pos += 1; return (result, true) }
                continue
            }
            let name = readName()
            if name.isEmpty { pos += 1; continue }
            while pos < input.count, Self.isSpace(input[pos]) { pos += 1 }
            var value = ""
            if pos < input.count, input[pos] == UInt8(ascii: "=") {
                pos += 1
                while pos < input.count, Self.isSpace(input[pos]) { pos += 1 }
                if pos < input.count, input[pos] == UInt8(ascii: "\"") || input[pos] == UInt8(ascii: "'") {
                    let quote = input[pos]
                    pos += 1
                    let start = pos
                    while pos < input.count, input[pos] != quote { pos += 1 }
                    value = slice(start, pos)
                    pos = min(pos + 1, input.count)
                } else {
                    let start = pos
                    while pos < input.count, !Self.isSpace(input[pos]), input[pos] != UInt8(ascii: ">") { pos += 1 }
                    value = slice(start, pos)
                }
            }
            if result[name] == nil { result[name] = Entities.decode(value) }
        }
        return (result, false)
    }
}

enum Entities {
    /// U+00A0...U+00FF in order.
    private static let latin1 =
        "nbsp iexcl cent pound curren yen brvbar sect uml copy ordf laquo not shy reg macr deg plusmn sup2 sup3 acute micro para middot cedil sup1 ordm raquo frac14 frac12 frac34 iquest Agrave Aacute Acirc Atilde Auml Aring AElig Ccedil Egrave Eacute Ecirc Euml Igrave Iacute Icirc Iuml ETH Ntilde Ograve Oacute Ocirc Otilde Ouml times Oslash Ugrave Uacute Ucirc Uuml Yacute THORN szlig agrave aacute acirc atilde auml aring aelig ccedil egrave eacute ecirc euml igrave iacute icirc iuml eth ntilde ograve oacute ocirc otilde ouml divide oslash ugrave uacute ucirc uuml yacute thorn yuml"
    private static let table: [String: String] = {
        var t: [String: String] = [
            "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "OElig": "Œ", "oelig": "œ", "Scaron": "Š",
            "scaron": "š", "Yuml": "Ÿ", "fnof": "ƒ", "circ": "ˆ", "tilde": "˜", "ensp": "\u{2002}",
            "emsp": "\u{2003}", "thinsp": "\u{2009}", "zwnj": "\u{200C}", "zwj": "\u{200D}", "lrm": "\u{200E}",
            "rlm": "\u{200F}", "ndash": "–", "mdash": "—", "lsquo": "‘", "rsquo": "’", "sbquo": "‚", "ldquo": "“",
            "rdquo": "”", "bdquo": "„", "dagger": "†", "Dagger": "‡", "bull": "•", "hellip": "…", "permil": "‰",
            "prime": "′", "Prime": "″", "lsaquo": "‹", "rsaquo": "›", "euro": "€", "trade": "™", "larr": "←",
            "uarr": "↑", "rarr": "→", "darr": "↓", "harr": "↔", "minus": "−", "infin": "∞", "ne": "≠", "le": "≤",
            "ge": "≥", "asymp": "≈", "radic": "√", "sum": "∑", "part": "∂", "int": "∫", "deg": "°", "alpha": "α",
            "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ε", "lambda": "λ", "mu": "μ", "pi": "π",
            "sigma": "σ", "omega": "ω", "Delta": "Δ", "Sigma": "Σ", "Omega": "Ω", "loz": "◊", "hearts": "♥",
            "spades": "♠", "clubs": "♣", "diams": "♦",
        ]
        for (i, name) in latin1.split(separator: " ").enumerated() {
            if let scalar = Unicode.Scalar(UInt32(0xA0 + i)) { t[String(name)] = String(Character(scalar)) }
        }
        return t
    }()

    static func decode(_ s: String) -> String {
        guard s.utf8.contains(UInt8(ascii: "&")) else { return s }
        var out = ""
        var rest = Substring(s)
        while let amp = rest.firstIndex(of: "&") {
            out += rest[..<amp]
            let tail = rest[rest.index(after: amp)...]
            if let semi = tail.prefix(12).firstIndex(of: ";"), let value = resolve(tail[..<semi]) {
                out += value
                rest = tail[tail.index(after: semi)...]
            } else {
                out += "&"
                rest = tail
            }
        }
        return out + rest
    }

    private static func resolve(_ name: Substring) -> String? {
        guard name.first == "#" else { return table[String(name)] }
        let digits = name.dropFirst()
        let code =
            digits.first == "x" || digits.first == "X"
            ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
        guard let code else { return nil }
        // Windows-1252 code points written as numeric references (&#150; for an en dash) are common in old files.
        if (0x80...0x9F).contains(code),
            let fixed = String(data: Data([UInt8(code)]), encoding: .windowsCP1252)
        {
            return fixed
        }
        return Unicode.Scalar(code).map { String(Character($0)) } ?? "\u{FFFD}"
    }
}

enum TextDecoding {
    /// BOM, then valid UTF-8, then the declared encoding, then Windows-1252. Valid UTF-8 beats the declaration
    /// because a wrong declaration on a UTF-8 file is far more common than the reverse.
    static func string(from data: Data) -> String {
        let raw: String
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            raw = String(data: data, encoding: .utf16) ?? ""
        } else if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            raw = String(decoding: data.dropFirst(3), as: UTF8.self)
        } else if let utf8 = String(data: data, encoding: .utf8) {
            raw = utf8
        } else {
            raw =
                declaredEncoding(in: data).flatMap { String(data: data, encoding: $0) }
                ?? String(data: data, encoding: .windowsCP1252)
                ?? String(decoding: data, as: UTF8.self)
        }
        return raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    private static func declaredEncoding(in data: Data) -> String.Encoding? {
        let head = String(decoding: data.prefix(1024), as: UTF8.self)
        guard
            let match = head.firstMatch(of: #/(?:encoding|charset)\s*=\s*["']?([A-Za-z0-9_\-]+)/#),
            case let name = String(match.1).lowercased(), name != "utf-8"
        else { return nil }
        // Browsers treat ISO-8859-1 as Windows-1252; curly quotes and dashes depend on it.
        if name == "iso-8859-1" || name == "latin1" || name == "us-ascii" { return .windowsCP1252 }
        let cf = CFStringConvertIANACharSetNameToEncoding(name as CFString)
        guard cf != kCFStringEncodingInvalidId else { return nil }
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
    }
}
