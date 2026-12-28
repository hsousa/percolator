import Foundation
import Markdown

/// Which transcript links, images and code spans name a file (#477, ADR 0004). A file opens in the session's preview tab
/// (links, code spans) or shows inline (images); the daemon decides what may be read, so nothing here touches the
/// filesystem. Paths are as `files.read` takes them: workspace-relative, absolute or `~/…`. Mirrors the daemon's
/// `TouchedPaths` (no `..`, no `~user`, `path:line[:column]` names the file).
enum TranscriptFileLinks {
    /// What a rewritten link or image points at: `percolator-file:<percent-encoded path>`.
    static let scheme = "percolator-file"
    /// A longer path is never a file (`PATH_MAX`, as the daemon).
    static let maxPathBytes = 4096

    /// File extensions a scheme-less link destination's first component may end in and still be a file (`build.sh`, not
    /// a host `tool.sh/install`). Extensions that are also common member names (`console.log`, `mutex.lock`,
    /// `event.key`, `rect.h`) are left out.
    static let knownExtensions: Set<String> = [
        "md", "markdown", "mdx", "txt", "rtf", "pdf", "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "svg", "tif", "tiff",
        "bmp", "ico", "json", "jsonl", "yaml", "yml", "toml", "xml", "plist", "csv", "tsv", "html", "htm", "css", "scss",
        "js", "mjs", "cjs", "ts", "tsx", "jsx", "swift", "hpp", "cpp", "rs", "go", "py", "rb", "java",
        "kt", "kts", "sh", "zsh", "bash", "fish", "sql", "proto", "graphql", "gradle", "entitlements", "xcconfig",
        "strings", "xcstrings", "ipynb", "diff", "patch", "zip", "mov", "mp4", "wav", "mp3", "docx", "xlsx", "pptx",
    ]

    /// Last labels of a host name: a scheme-less destination starting with such a name (`example.com/guide`) is a web
    /// link written without `https://`, never a file.
    static let webDomains: Set<String> = [
        "com", "org", "net", "io", "dev", "app", "ai", "co", "edu", "gov", "me", "us", "uk", "de", "fr", "ca", "info", "sh",
    ]

    // MARK: Paths

    /// The file a markdown link or image destination names (raw source text or a URL string), else nil: web and other
    /// schemes, fragments or queries alone, web hosts without a scheme, and paths the daemon would never read. A
    /// `:line[:column]` suffix names the file.
    static func path(ofDestination raw: String) -> String? {
        let destination = raw.trimmingCharacters(in: .whitespaces)
        guard !destination.isEmpty, destination.first != "?" else { return nil }
        if let colon = destination.firstIndex(of: ":"), let scheme = scheme(destination[..<colon]),
           destination[destination.index(after: colon)...].firstMatch(of: lineAfterColon) == nil {
            let rest = destination[destination.index(after: colon)...]
            switch scheme {
            case Self.scheme: return validated(decoded(String(rest)))
            case "file": return fileURLPath(rest)
            default: return nil
            }
        }
        var path = Substring(destination)
        if let hash = path.firstIndex(of: "#") { path = path[..<hash] }
        if let suffix = path.firstMatch(of: lineSuffix) { path = path[..<suffix.range.lowerBound] }
        guard !looksLikeWebHost(path) else { return nil }
        return validated(decoded(String(path)))
    }

    /// `www.…` or `name.<web domain>` as the first component.
    private static func looksLikeWebHost(_ path: Substring) -> Bool {
        let first = path.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
        guard !path.hasPrefix("/"), !path.hasPrefix("~"), first.contains(".") else { return false }
        if first.lowercased().hasPrefix("www.") { return true }
        let labels = first.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, labels.allSatisfy({ !$0.isEmpty }), let last = labels.last?.lowercased() else { return false }
        // `build.sh` alone is a file; `tool.sh/install` a host.
        return webDomains.contains(last) && (path.contains("/") || !knownExtensions.contains(last))
    }

    /// The file a clicked link names (`path(ofDestination:)` over the URL as written).
    static func path(ofLink url: URL) -> String? {
        path(ofDestination: url.absoluteString)
    }

    /// `percolator-file:` URL for `path`; nil for a path that isn't a file.
    static func url(forPath path: String) -> URL? {
        guard validated(path) == path, let encoded = path.addingPercentEncoding(withAllowedCharacters: pathAllowed) else { return nil }
        return URL(string: "\(scheme):\(encoded)")
    }

    /// The file an inline code span names: no spaces, not a URL, a `/` and a last component with an extension; a
    /// `:line[:column]` suffix is dropped. A bare name (`TranscriptTable.swift`, `README.md`) never links (#821): it
    /// rarely sits at the workspace root, so its root-relative link opens "file not found".
    static func codeSpanPath(_ code: String) -> String? {
        var text = Substring(code.trimmingCharacters(in: .whitespaces))
        guard !text.isEmpty, !text.contains("://"), !text.contains(where: { $0.isWhitespace || forbidden.contains($0) }),
              text.first != "-" else { return nil }
        if let suffix = text.firstMatch(of: lineSuffix) { text = text[..<suffix.range.lowerBound] }
        let path = String(text)
        guard path.contains("/"), !path.hasSuffix("/"), let last = path.split(separator: "/").last,
              let dot = last.lastIndex(of: "."), dot != last.startIndex else { return nil }
        let name = last[..<dot]
        let ext = last[last.index(after: dot)...]
        guard !name.hasPrefix("."), (1...10).contains(ext.count), ext.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
              ext.contains(where: \.isLetter) else { return nil }
        return validated(path)
    }

    /// Images in one source line whose destination is a file (counted without a parse).
    static func fileImages(inLine line: some StringProtocol) -> Int {
        guard line.contains("![") else { return 0 }
        return String(line).matches(of: imageTarget).count { match in
            path(ofDestination: String(match.output.1 ?? match.output.2 ?? "")) != nil
        }
    }

    /// The files `markdown` draws as pictures, as written: by the renderer's own parse, so an image that only shows its alt
    /// text (in a link, a list item, a table) is none.
    static func imagePaths(in markdown: String) -> Set<String> {
        guard markdown.contains("![") else { return [] }
        return Set(AgentMarkdown.parse(rewrite(markdown), imageScheme: scheme).compactMap { block in
            if case .image(let path, _) = block { path } else { nil }
        })
    }

    /// The `files` (absolute) that `paths` (as written) name. The workspace root and home aren't known here: a relative or
    /// `~/` path is the one file ending in its components; none when several do.
    static func files(_ files: Set<String>, namedBy paths: Set<String>) -> Set<String> {
        Set(paths.compactMap { path in
            if path.hasPrefix("/") { return files.contains(path) ? path : nil }
            var parts = path.split(separator: "/")
            while parts.first == "." || parts.first == "~" { parts.removeFirst() }
            let ending = "/" + parts.joined(separator: "/")
            let matches = files.filter { $0.hasSuffix(ending) }
            return parts.isEmpty || matches.count != 1 ? nil : matches.first
        })
    }

    // MARK: Rewrite

    /// `markdown` with every file link and image pointing at `percolator-file:` and every file code span wrapped in such a
    /// link (code already inside a link stays as it is). A local path written with bare spaces counts too
    /// (`linkingSpacedPaths`). Text with nothing to rewrite comes back unchanged.
    static func rewrite(_ markdown: String) -> String {
        guard markdown.contains("`") || markdown.contains("](") else { return markdown }
        let normalised = markdown.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let text = linkingSpacedPaths(normalised)
        var collector = EditCollector()
        collector.visit(Document(parsing: text))
        guard !collector.edits.isEmpty else { return markdown }
        var bytes = Array(text.utf8)
        let offsets = SourceOffsets(bytes)
        let resolved = collector.edits.compactMap { edit in offsets.range(edit.range).map { ($0, edit.replacement) } }
        // From the end, so earlier offsets hold; overlapping edits (never expected) are skipped.
        var floor = Int.max
        for (range, replacement) in resolved.sorted(by: { $0.0.lowerBound > $1.0.lowerBound }) where range.upperBound <= floor {
            let new: [UInt8]
            switch replacement {
            case .text(let string): new = Array(string.utf8)
            case .wrapLink(let url): new = Array("[".utf8) + bytes[range] + Array("](\(url))".utf8)
            case .linkTail(let url):
                // Only an inline or reference link's `](…)`/`][…]` tail; an autolink (`<file:///…>`) stays as written (its
                // click still opens the file).
                guard range.lowerBound < bytes.count, bytes[range.lowerBound] == UInt8(ascii: "]") else { continue }
                new = Array("](\(url))".utf8)
            }
            bytes.replaceSubrange(range, with: new)
            floor = range.lowerBound
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    struct Edit {
        enum Replacement {
            case text(String)
            /// `[<the range's source>](url)`.
            case wrapLink(String)
            /// `](url)` over a link's tail, when the range starts at its closing bracket.
            case linkTail(String)
        }
        var range: SourceRange
        var replacement: Replacement
    }

    /// Edits for one document: a file link's `](destination "title")` tail, a file image whole, a file code span wrapped.
    struct EditCollector: MarkupWalker {
        var edits: [Edit] = []

        mutating func visitLink(_ link: Markdown.Link) {
            if let destination = link.destination, let path = TranscriptFileLinks.path(ofDestination: destination),
               let url = TranscriptFileLinks.url(forPath: path), let range = link.range {
                // The tail starts at the closing bracket: after the last child, or right after `[` for an empty label.
                let tailStart = link.children.reversed().lazy.compactMap(\.range).first?.upperBound
                    ?? SourceLocation(line: range.lowerBound.line, column: range.lowerBound.column + 1, source: nil)
                edits.append(Edit(range: tailStart..<range.upperBound, replacement: .linkTail(url.absoluteString)))
            }
            descendInto(link)
        }

        mutating func visitImage(_ image: Markdown.Image) {
            if let source = image.source, let path = TranscriptFileLinks.path(ofDestination: source),
               let url = TranscriptFileLinks.url(forPath: path), let range = image.range {
                edits.append(Edit(range: range, replacement: .text("![\(escapedAlt(image.plainText))](\(url.absoluteString))")))
            }
        }

        mutating func visitInlineCode(_ code: InlineCode) {
            guard !Self.isInsideLink(code), let path = TranscriptFileLinks.codeSpanPath(code.code),
                  let url = TranscriptFileLinks.url(forPath: path), let range = code.range else { return }
            edits.append(Edit(range: range, replacement: .wrapLink(url.absoluteString)))
        }

        private static func isInsideLink(_ markup: any Markup) -> Bool {
            var parent = markup.parent
            while let current = parent {
                if current is Markdown.Link || current is Markdown.Image { return true }
                parent = current.parent
            }
            return false
        }

        private func escapedAlt(_ alt: String) -> String {
            alt.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "[", with: "\\[")
                .replacingOccurrences(of: "]", with: "\\]").replacingOccurrences(of: "\n", with: " ")
        }
    }

    // MARK: Helpers

    /// A destination's scheme, lowercased; nil when the text before the colon isn't one (`Main.swift:12`, `C:`).
    private static func scheme(_ candidate: Substring) -> String? {
        guard let first = candidate.first, first.isASCII, first.isLetter, candidate.count > 1,
              candidate.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "+" || $0 == "-") }) else { return nil }
        return candidate.lowercased()
    }

    /// `file://[localhost]/path`'s path; any other host is another machine's file.
    private static func fileURLPath(_ rest: Substring) -> String? {
        guard rest.hasPrefix("//") else { return nil }
        let authorityAndPath = rest.dropFirst(2)
        let slash = authorityAndPath.firstIndex(of: "/") ?? authorityAndPath.endIndex
        let host = authorityAndPath[..<slash].lowercased()
        guard host.isEmpty || host == "localhost" else { return nil }
        var path = authorityAndPath[slash...]
        if let end = path.firstIndex(where: { $0 == "#" || $0 == "?" }) { path = path[..<end] }
        return validated(decoded(String(path)))
    }

    private static func decoded(_ text: String) -> String { text.removingPercentEncoding ?? text }

    /// `path` when the daemon could read it: not empty or `/`, no NUL or line break, no `..`, `~` only as `~/`.
    private static func validated(_ path: String) -> String? {
        guard !path.isEmpty, path != "/", path.utf8.count <= maxPathBytes,
              !path.contains(where: { $0 == "\0" || $0.isNewline }),
              !path.split(separator: "/").contains("..") else { return nil }
        if path.hasPrefix("~"), !path.hasPrefix("~/") { return nil }
        if path == "~/" { return nil }
        return path
    }

    /// UTF-8 offsets of a parse's source locations (1-based line and byte column).
    struct SourceOffsets {
        private let lineStarts: [Int]
        private let count: Int

        init(_ bytes: [UInt8]) {
            var starts = [0]
            for (index, byte) in bytes.enumerated() where byte == UInt8(ascii: "\n") { starts.append(index + 1) }
            lineStarts = starts
            count = bytes.count
        }

        func range(_ range: SourceRange) -> Range<Int>? {
            guard let lower = offset(range.lowerBound), let upper = offset(range.upperBound), lower <= upper else { return nil }
            return lower..<upper
        }

        private func offset(_ location: SourceLocation) -> Int? {
            guard location.line >= 1, location.line <= lineStarts.count else { return nil }
            let offset = lineStarts[location.line - 1] + location.column - 1
            return offset <= count ? offset : nil
        }
    }

    /// URL path characters left as they are; parentheses are encoded so a markdown destination stays balanced.
    private static let pathAllowed: CharacterSet = {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "()%#?")
        return allowed
    }()

    private static let forbidden: Set<Character> = ["(", ")", "[", "]", "{", "}", "<", ">", "\"", "'", "`", ",", ";", "|", "$", "*", "?", "!", "=", "&", "\\"]
    nonisolated(unsafe) private static let lineSuffix = #/:\d+(?::\d+)?$/#
    /// What follows `Makefile:` in `Makefile:12`: a line, not a scheme's body.
    nonisolated(unsafe) private static let lineAfterColon = #/^\d+(?::\d+)?(?:#.*)?$/#
    nonisolated(unsafe) private static let imageTarget = #/!\[[^\]\n]*\]\((?:<([^>\n]+)>|([^)\s]+))/#
}
