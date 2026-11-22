import Foundation
import PercolatorProtocol

/// The rows this client picked in the palette (#865), most recent first, each with its decayed use count
/// (`SlashCommandUse`: +1 a pick, halving every 14 days). Feeds the empty state's Recent section and the matcher's usage
/// ranking. Per client (the app persists `encoded()`), never on the wire.
public struct PaletteRecents: Equatable, Sendable {
    public struct Entry: Codable, Hashable, Sendable {
        public let id: String
        public let use: SlashCommandUse

        public init(id: String, use: SlashCommandUse) {
            self.id = id
            self.use = use
        }
    }

    /// Entries kept; the oldest pick goes first.
    public static let maxEntries = 100
    /// The longest item id kept (ids are short: a prefix and a qualified id or path).
    public static let maxIDBytes = 2_048

    public private(set) var entries: [Entry]

    public init(entries: [Entry] = []) {
        var seen = Set<String>()
        self.entries = Array(entries.filter { Self.keeps($0.id) && seen.insert($0.id).inserted }.prefix(Self.maxEntries))
    }

    /// Decodes what `encoded()` wrote; anything unreadable is dropped (a bad entry alone, garbage as a whole).
    public init(data: Data?) {
        guard let data, let list = try? PercolatorJSON.decoder().decode([Lossy].self, from: data) else {
            self.init()
            return
        }
        self.init(entries: list.compactMap(\.entry))
    }

    public func encoded() -> Data {
        (try? PercolatorJSON.encoder().encode(entries)) ?? Data("[]".utf8)
    }

    public var ids: [String] { entries.map(\.id) }

    /// A pick of `id` at `now`: first in the list, its count one higher.
    public mutating func record(_ id: String, at now: Date) {
        guard Self.keeps(id) else { return }
        let previous = entries.first { $0.id == id }?.use
        entries.removeAll { $0.id == id }
        entries.insert(Entry(id: id, use: .recorded(previous, at: now)), at: 0)
        if entries.count > Self.maxEntries { entries.removeLast(entries.count - Self.maxEntries) }
    }

    /// Each id's decayed count at `now`, for `PaletteMatcher`'s usage ranking.
    public func usage(at now: Date) -> [String: Double] {
        Dictionary(entries.map { ($0.id, $0.use.score(at: now)) }, uniquingKeysWith: { first, _ in first })
    }

    private static func keeps(_ id: String) -> Bool { !id.isEmpty && id.utf8.count <= maxIDBytes }

    /// One stored entry, nil when unreadable.
    private struct Lossy: Decodable {
        let entry: Entry?

        init(from decoder: any Decoder) throws {
            entry = try? Entry(from: decoder)
        }
    }
}
