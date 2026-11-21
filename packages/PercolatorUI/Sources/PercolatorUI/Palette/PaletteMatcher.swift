import Foundation

/// How a query matched a text, best first. `all` = empty query (everything, nothing emphasised).
public enum PaletteMatchTier: Int, Comparable, Sendable {
    case exact, prefix, boundary, substring, subsequence, all
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// A match: its tier and the character offsets of the text to emphasise (none for an empty query or a keyword match).
public struct PaletteMatch: Equatable, Sendable {
    public let tier: PaletteMatchTier
    public let offsets: [Int]

    public init(tier: PaletteMatchTier, offsets: [Int]) {
        self.tier = tier
        self.offsets = offsets
    }
}

/// The one matcher of the palette and the slash popover: case-insensitive tiers (exact, prefix, word boundary,
/// substring, subsequence), then usage within a tier.
public enum PaletteMatcher {
    /// A longer query matches nothing (keeps matching cheap however much is typed).
    public static let maxQueryLength = 128

    /// What a word boundary follows in the palette (the slash popover passes its own, `SlashPopoverRules.boundaries`).
    public static let boundaries: Set<String> = [" ", "/", ".", ":", "-", "_"]

    /// `query` in `text`; nil = no match. Works on per-Character lowercased strings, so a multi-scalar lowercase can't
    /// shift offsets.
    public static func match(_ query: String, in text: String, boundaries: Set<String> = boundaries) -> PaletteMatch? {
        guard query.count <= maxQueryLength else { return nil }
        let needle = query.map { $0.lowercased() }
        guard !needle.isEmpty else { return PaletteMatch(tier: .all, offsets: []) }
        let hay = text.map { $0.lowercased() }
        guard needle.count <= hay.count else { return nil }
        if hay == needle { return PaletteMatch(tier: .exact, offsets: Array(hay.indices)) }
        let run = { (start: Int) in Array(start..<(start + needle.count)) }
        let starts = (0...(hay.count - needle.count)).filter { start in
            hay[start] == needle[0] && hay[start..<(start + needle.count)].elementsEqual(needle)
        }
        if starts.first == 0 { return PaletteMatch(tier: .prefix, offsets: run(0)) }
        if let start = starts.first(where: { boundaries.contains(hay[$0 - 1]) }) {
            return PaletteMatch(tier: .boundary, offsets: run(start))
        }
        if let start = starts.first { return PaletteMatch(tier: .substring, offsets: run(start)) }
        var offsets: [Int] = []
        var next = 0
        for (offset, char) in hay.enumerated() where next < needle.count && char == needle[next] {
            offsets.append(offset)
            next += 1
        }
        return next == needle.count ? PaletteMatch(tier: .subsequence, offsets: offsets) : nil
    }

    /// `query` against a title and its keywords: the title's match (keeps its emphasis); only when the title doesn't
    /// match, the best keyword tier, no offsets (nothing of the title to emphasise).
    public static func match(_ query: String, title: String, keywords: [String]) -> PaletteMatch? {
        if let titled = match(query, in: title) { return titled }
        return keywords.compactMap { match(query, in: $0)?.tier }.min().map { PaletteMatch(tier: $0, offsets: []) }
    }

    /// The usage score that ranks: missing, non-positive or non-finite = unused (0).
    public static func score(_ value: Double?) -> Double {
        guard let value, value.isFinite, value > 0 else { return 0 }
        return value
    }

    /// The matching `items`, best first: tier, then usage (`usage[key ?? title]`), then their given order.
    public static func ranked<T>(
        _ items: [T], query: String, usage: [String: Double] = [:], keywords: (T) -> [String] = { _ in [] },
        key: (T) -> String? = { _ in nil }, title: (T) -> String
    ) -> [(element: T, match: PaletteMatch)] {
        let matched = items.enumerated().compactMap { index, item -> (Int, T, PaletteMatch, Double)? in
            let name = title(item)
            guard let found = match(query, title: name, keywords: keywords(item)) else { return nil }
            return (index, item, found, score(usage[key(item) ?? name]))
        }
        return matched.sorted { lhs, rhs in
            if lhs.2.tier != rhs.2.tier { return lhs.2.tier < rhs.2.tier }
            if lhs.3 != rhs.3 { return lhs.3 > rhs.3 }
            return lhs.0 < rhs.0
        }.map { ($0.1, $0.2) }
    }
}
