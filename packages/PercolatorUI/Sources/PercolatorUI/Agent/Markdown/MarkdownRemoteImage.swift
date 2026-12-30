import Foundation
import Markdown

/// An http(s) image of a panel's Markdown (#1663, ADR 0071), as a block of its own.
struct MarkdownRemoteImage: Hashable, Sendable {
    var url: URL
    /// Nil: the author gave none.
    var alt: String?
    /// Where it leads when it is a link's whole content.
    var link: URL?
    /// The size the author gave (`<img>` only), in points; either may be missing.
    var width: Double?
    var height: Double?
    /// As a prose row's: its indent and quote bar.
    var leading = 0.0
    var quoteBar: Double?

    /// What stands in for it where images aren't drawn: its alt text and host, linked to where it leads or its address.
    var text: AttributedString {
        let host = url.host(percentEncoded: true) ?? url.absoluteString
        var text = AttributedString(alt.map { "\($0) (\(host))" } ?? host)
        text.link = link ?? url
        return text
    }

    /// A Markdown image, an `<img>` tag, or a link holding nothing else but some.
    static func images(in markup: any Markup) -> [MarkdownRemoteImage]? {
        switch markup {
        case let image as Markdown.Image:
            guard let source = AgentMarkdown.remoteImageSource(image.source) else { return nil }
            return [MarkdownRemoteImage(url: source.url, alt: alt(image.plainText))]
        case let html as InlineHTML:
            guard let tag = HTMLImageTag(html.rawHTML), let image = MarkdownRemoteImage(tag) else { return nil }
            return [image]
        case let anchor as Markdown.Link:
            guard let link = anchor.destination.flatMap(URL.init(string:)) else { return nil }
            var images: [MarkdownRemoteImage] = []
            for child in anchor.children {
                if child is SoftBreak || child is LineBreak || (child as? Markdown.Text)?.string.allSatisfy(\.isWhitespace) == true { continue }
                guard !(child is Markdown.Link), let found = Self.images(in: child) else { return nil }
                images += found
            }
            for index in images.indices { images[index].link = link }
            return images.isEmpty ? nil : images
        default: return nil
        }
    }

    fileprivate static func alt(_ text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}

extension MarkdownRemoteImage {
    /// Nil: its `src` isn't an http(s) address.
    init?(_ tag: HTMLImageTag) {
        guard let source = AgentMarkdown.remoteImageSource(tag["src"]?.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        self.init(url: source.url, alt: tag["alt"].flatMap(Self.alt), width: Self.points(tag["width"]), height: Self.points(tag["height"]))
    }

    /// `640` or `640px`; a share of the page (`50%`) or anything else says nothing.
    private static func points(_ value: String?) -> Double? {
        guard var value = value?.trimmingCharacters(in: .whitespaces).lowercased() else { return nil }
        if value.hasSuffix("px") { value.removeLast(2) }
        guard let points = Double(value), points >= 1, points <= 10_000 else { return nil }
        return points
    }
}

/// An HTML `<img …>` tag's attributes: the one piece of HTML a panel's Markdown reads (ADR 0071).
struct HTMLImageTag: Equatable {
    /// A longer tag stays text.
    static let maxBytes = 16 << 10
    /// After so many tags that don't end, the rest of a block is text: each was read up to `maxBytes`.
    static let maxUnended = 8

    private var attributes: [String: String] = [:]

    /// By lowercase name, its entities decoded.
    subscript(name: String) -> String? { attributes[name] }

    /// `text` is one tag and nothing else.
    init?(_ text: String) {
        guard let (tag, end) = Self.read(text, at: text.startIndex), end == text.endIndex else { return nil }
        self = tag
    }

    private init() {}

    /// A block of HTML as its text and the tags in it, in order; a comment is text.
    enum Piece: Equatable {
        case text(String)
        case tag(HTMLImageTag, source: String)
    }

    static func pieces(of html: String) -> [Piece] {
        var pieces: [Piece] = []
        var start = html.startIndex
        var index = start
        var unended = 0
        while let open = html[index...].firstIndex(of: "<") {
            if html[open...].hasPrefix("<!--") {
                guard let close = html.range(of: "-->", range: open..<html.endIndex) else { break }
                index = close.upperBound
            } else if let (tag, end) = read(html, at: open) {
                if start < open { pieces.append(.text(String(html[start..<open]))) }
                pieces.append(.tag(tag, source: String(html[open..<end])))
                (start, index) = (end, end)
            } else {
                if attributesStart(html, at: open) != nil {
                    unended += 1
                    if unended == maxUnended { break }
                }
                index = html.index(after: open)
            }
        }
        if start < html.endIndex { pieces.append(.text(String(html[start...]))) }
        return pieces
    }

    /// Where the attributes of the `<img` at `start` begin; nil: another tag.
    private static func attributesStart(_ text: String, at start: String.Index) -> String.Index? {
        let name = text[start...].prefix(4)
        guard name.lowercased() == "<img", let first = text[name.endIndex...].first, first.isWhitespace || first == "/" || first == ">" else { return nil }
        return name.endIndex
    }

    /// The tag at `start` and where it ends; nil: another tag, or one that doesn't end.
    private static func read(_ text: String, at start: String.Index) -> (HTMLImageTag, String.Index)? {
        guard var index = attributesStart(text, at: start) else { return nil }
        let limit = text.utf8.index(start, offsetBy: maxBytes, limitedBy: text.endIndex) ?? text.endIndex
        var tag = HTMLImageTag()
        func skip(while matches: (Character) -> Bool) {
            while index < limit, matches(text[index]) { index = text.index(after: index) }
        }
        while true {
            skip { $0.isWhitespace || $0 == "/" }
            guard index < limit else { return nil }
            if text[index] == ">" { return (tag, text.index(after: index)) }
            let nameStart = index
            skip { !$0.isWhitespace && $0 != "=" && $0 != ">" && $0 != "/" }
            let attribute = text[nameStart..<index].lowercased()
            skip(while: \.isWhitespace)
            var value = ""
            if index < limit, text[index] == "=" {
                index = text.index(after: index)
                skip(while: \.isWhitespace)
                guard index < limit else { return nil }
                let quote = text[index]
                if quote == "\"" || quote == "'" {
                    index = text.index(after: index)
                    let valueStart = index
                    skip { $0 != quote }
                    guard index < limit else { return nil }
                    value = String(text[valueStart..<index])
                    index = text.index(after: index)
                } else {
                    let valueStart = index
                    skip { !$0.isWhitespace && $0 != ">" }
                    value = String(text[valueStart..<index])
                }
            }
            // As HTML: the first of two attributes with one name counts.
            if !attribute.isEmpty, tag.attributes[attribute] == nil { tag.attributes[attribute] = decoded(value) }
        }
    }

    private static let entities = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{A0}"]

    private static func decoded(_ value: String) -> String {
        guard value.contains("&") else { return value }
        var out = ""
        var rest = value[...]
        while let amp = rest.firstIndex(of: "&") {
            out += rest[..<amp]
            rest = rest[amp...]
            if let end = rest.prefix(12).firstIndex(of: ";"), let character = entity(rest[rest.index(after: amp)..<end]) {
                out += character
                rest = rest[rest.index(after: end)...]
            } else {
                out += "&"
                rest = rest.dropFirst()
            }
        }
        return out + rest
    }

    private static func entity(_ name: Substring) -> String? {
        if let known = entities[String(name)] { return known }
        guard name.first == "#" else { return nil }
        let digits = name.dropFirst()
        let code = digits.first?.lowercased() == "x" ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
        return code.flatMap(Unicode.Scalar.init).map { String(Character($0)) }
    }
}
