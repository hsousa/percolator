import Foundation
import PercolatorProtocol

/// One `entries` element decoded on its own, so an unreadable one drops alone.
private struct TolerantSceneSelection: Decodable {
    let value: SceneSelection?

    init(from decoder: any Decoder) { value = try? SceneSelection(from: decoder) }
}

/// The sessions and project pages one window visited (#367), oldest first, with a cursor on the one it shows: Back and
/// Forward move the cursor, a new visit drops the entries after it. Client-only (`ClientSceneState`).
public struct SelectionHistory: Codable, Equatable, Sendable {
    /// Bounds what a window keeps (and writes to its scene storage).
    public static let maxEntries = 50

    public private(set) var entries: [SceneSelection]
    /// The index of the shown entry; 0 when empty.
    public private(set) var cursor: Int

    public init(entries: [SceneSelection] = [], cursor: Int = 0) {
        let trimmed = Array(entries.suffix(Self.maxEntries))
        // A trim shifts indices: the cursor follows its entry.
        let shifted = cursor - (entries.count - trimmed.count)
        self.entries = trimmed
        self.cursor = trimmed.isEmpty ? 0 : min(max(shifted, 0), trimmed.count - 1)
    }

    private enum CodingKeys: String, CodingKey { case entries, cursor }

    /// Tolerant: unreadable entries drop, the cursor is clamped.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let entries = (try? container.decodeIfPresent([TolerantSceneSelection].self, forKey: .entries)) ?? nil
        let cursor = (try? container.decodeIfPresent(Int.self, forKey: .cursor)) ?? nil
        self.init(entries: (entries ?? []).compactMap(\.value), cursor: cursor ?? Int.max)
    }

    /// The shown entry.
    public var current: SceneSelection? { entries.indices.contains(cursor) ? entries[cursor] : nil }

    public var canGoBack: Bool { cursor > 0 }
    public var canGoForward: Bool { cursor < entries.count - 1 }

    /// Shows `selection`: nothing if it is already the shown entry, else it follows the shown one (the forward entries go).
    mutating func visit(_ selection: SceneSelection) {
        if current == selection { return }
        if !entries.isEmpty { entries.removeSubrange((cursor + 1)...) }
        entries.append(selection)
        if entries.count > Self.maxEntries { entries.removeFirst(entries.count - Self.maxEntries) }
        cursor = entries.count - 1
    }

    /// Moves the shown entry to `index` (ignored when out of range).
    mutating func show(at index: Int) {
        if entries.indices.contains(index) { cursor = index }
    }

    /// Replaces each entry by `transform`'s; neighbours that become the same are one, and the cursor stays on its entry.
    mutating func map(_ transform: (SceneSelection) -> SceneSelection) {
        var mapped: [SceneSelection] = []
        var newCursor = 0
        for (index, entry) in entries.enumerated() {
            let entry = transform(entry)
            if mapped.last != entry { mapped.append(entry) }
            if index == cursor { newCursor = mapped.count - 1 }
        }
        entries = mapped
        cursor = newCursor
    }

    /// Keeps the entries `keep` accepts. The cursor stays on its entry, or on the nearest kept one before it.
    mutating func retain(_ keep: (SceneSelection) -> Bool) {
        var kept: [SceneSelection] = []
        var newCursor = 0
        for (index, entry) in entries.enumerated() {
            if keep(entry) { kept.append(entry) }
            if index == cursor { newCursor = max(kept.count - 1, 0) }
        }
        entries = kept
        cursor = kept.isEmpty ? 0 : min(newCursor, kept.count - 1)
    }
}
