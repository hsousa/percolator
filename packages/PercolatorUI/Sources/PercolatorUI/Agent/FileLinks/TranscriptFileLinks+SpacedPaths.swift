import Foundation
import Markdown
import PercolatorProtocol

/// Local paths written with bare spaces (#1664, `SpacedLinkDestination`).
extension TranscriptFileLinks {
    /// `text` with every such destination (its title dropped) replaced by the file's `percolator-file:` URL, which parses.
    /// A replacement stays only where the new parse has a link or image, so code, HTML and a link around another link
    /// stay as written. Parses only when a destination qualifies.
    static func linkingSpacedPaths(_ text: String) -> String {
        var targets: [SpacedTarget] = []
        for spaced in SpacedLinkDestination.all(in: text) where spaced.range.lowerBound >= targets.last?.range.upperBound ?? 0 {
            if let target = SpacedTarget(spaced) { targets.append(target) }
        }
        guard !targets.isEmpty else { return text }
        let linked = replacing(targets, in: text)
        var collector = LinkEndCollector()
        collector.visit(Document(parsing: linked))
        let offsets = SourceOffsets(Array(linked.utf8))
        let images = Set(collector.images.compactMap { offsets.range($0)?.upperBound })
        let links = Set(collector.links.compactMap { offsets.range($0)?.upperBound })
        var shift = 0
        let parsed = targets.filter { target in
            shift += target.url.utf8.count - target.range.count
            let end = target.range.upperBound + shift + 1
            return images.contains(end) || (!target.onlyAsImage && links.contains(end))
        }
        return parsed.count == targets.count ? linked : replacing(parsed, in: text)
    }

    private static func replacing(_ targets: [SpacedTarget], in text: String) -> String {
        var bytes = Array(text.utf8)
        for target in targets.reversed() { bytes.replaceSubrange(target.range, with: Array(target.url.utf8)) }
        return String(decoding: bytes, as: UTF8.self)
    }

    private struct SpacedTarget {
        var range: Range<Int>
        var url: String
        /// A bare name (`my shot.png`): in a link's parentheses it may as well be prose (`[1](see notes.md)`).
        var onlyAsImage: Bool

        /// Nil unless a file with an extension. Prose and code in parentheses must not link (`[i](req, res.json)`), so a
        /// relative path needs a known extension, no comma, and a first component without spaces.
        init?(_ spaced: SpacedLinkDestination) {
            let destination = spaced.destination
            let isRooted = ["/", "~/", "./", "file://"].contains { destination.lowercased().hasPrefix($0) }
            guard isRooted || !destination.contains("://"), let path = TranscriptFileLinks.path(ofDestination: destination),
                  let last = path.split(separator: "/").last, let dot = last.lastIndex(of: "."), dot != last.startIndex else { return nil }
            let ext = last[last.index(after: dot)...]
            guard (1...12).contains(ext.count), ext.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
                  ext.contains(where: \.isLetter), let url = TranscriptFileLinks.url(forPath: path) else { return nil }
            let isBareName = !path.contains("/")
            if !isRooted {
                guard TranscriptFileLinks.knownExtensions.contains(ext.lowercased()), !path.contains(","),
                      isBareName || path.prefix(while: { $0 != "/" }).allSatisfy({ !$0.isWhitespace }) else { return nil }
            }
            range = spaced.range
            self.url = url.absoluteString
            onlyAsImage = isBareName
        }
    }

    private struct LinkEndCollector: MarkupWalker {
        var links: [SourceRange] = []
        var images: [SourceRange] = []

        mutating func visitLink(_ link: Markdown.Link) {
            if let range = link.range { links.append(range) }
            descendInto(link)
        }

        mutating func visitImage(_ image: Markdown.Image) {
            if let range = image.range { images.append(range) }
            descendInto(image)
        }
    }
}
