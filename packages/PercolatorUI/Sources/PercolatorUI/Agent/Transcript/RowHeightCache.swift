/// Measured row heights, keyed by item id, content version and width (rounded to whole points). A row whose content
/// changed misses until it is measured again; a width change misses everything.
///
/// `TranscriptItem.contentVersion` hashes the row, so it costs a pass over its content: callers on a hot path
/// compute it once per item per update and use the `forID:version:` overloads.
struct RowHeightCache {
    static let maxHeight = 100_000.0
    /// Widths past this (or not finite) share one key; no real view is that wide.
    static let maxWidth = 100_000.0

    private struct Entry {
        var version: Int
        var width: Int
        var height: Double
    }

    private var entries: [String: Entry] = [:]

    var count: Int { entries.count }

    func height(for item: TranscriptItem, width: Double) -> Double? {
        height(forID: item.id, version: item.contentVersion, width: width)
    }

    func height(forID id: String, version: Int, width: Double) -> Double? {
        guard let entry = entries[id], entry.width == Self.key(width), entry.version == version else { return nil }
        return entry.height
    }

    mutating func store(_ height: Double, for item: TranscriptItem, width: Double) {
        store(height, forID: item.id, version: item.contentVersion, width: width)
    }

    mutating func store(_ height: Double, forID id: String, version: Int, width: Double) {
        guard height > 0, height <= Self.maxHeight, height.isFinite else { return }
        entries[id] = Entry(version: version, width: Self.key(width), height: height)
    }

    mutating func invalidate(id: String) {
        entries[id] = nil
    }

    mutating func prune(keeping ids: Set<String>) {
        entries = entries.filter { ids.contains($0.key) }
    }

    private static func key(_ width: Double) -> Int {
        guard width.isFinite else { return 0 }
        return Int(min(max(width, 0), maxWidth).rounded())
    }
}
