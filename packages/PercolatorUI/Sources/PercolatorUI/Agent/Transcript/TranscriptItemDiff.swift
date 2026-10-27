import Foundation

/// What changed between two item lists, as table-view updates. Indexes in `removed` are in the old list;
/// `inserted` and `reloaded` are in the new one.
struct TranscriptItemDiff: Equatable {
    var removed = IndexSet()
    var inserted = IndexSet()
    /// Same id in both lists, different content.
    var reloaded = IndexSet()
    /// The row ids share nothing (the fixed ends don't count), the shared ids changed order, or an id repeats in
    /// either list: the caller reloads everything.
    var isFullReplace = false

    var isEmpty: Bool { removed.isEmpty && inserted.isEmpty && reloaded.isEmpty && !isFullReplace }

    static func between(_ old: [TranscriptItem], _ new: [TranscriptItem]) -> TranscriptItemDiff {
        var oldIndex: [String: Int] = [:]
        oldIndex.reserveCapacity(old.count)
        for (index, item) in old.enumerated() { oldIndex[item.id] = index }
        // A repeated id makes index-based updates ambiguous.
        if oldIndex.count != old.count { return fullReplace(old, new) }

        var seenNew = Set<String>()
        var kept = Set<Int>()
        var diff = TranscriptItemDiff()
        var lastOld = -1
        var sharesRow = false
        for (newIndex, item) in new.enumerated() {
            if !seenNew.insert(item.id).inserted { return fullReplace(old, new) }
            guard let oldPosition = oldIndex[item.id] else {
                diff.inserted.insert(newIndex)
                continue
            }
            if oldPosition <= lastOld { return fullReplace(old, new) }
            lastOld = oldPosition
            kept.insert(oldPosition)
            if case .row = item { sharesRow = true }
            // Equality, not `contentVersion`: no hashing on the hot path.
            if old[oldPosition] != item { diff.reloaded.insert(newIndex) }
        }
        if !sharesRow && (hasRow(old) || hasRow(new)) { return fullReplace(old, new) }
        for index in old.indices where !kept.contains(index) { diff.removed.insert(index) }
        return diff
    }

    private static func hasRow(_ items: [TranscriptItem]) -> Bool {
        items.contains { if case .row = $0 { true } else { false } }
    }

    private static func fullReplace(_ old: [TranscriptItem], _ new: [TranscriptItem]) -> TranscriptItemDiff {
        TranscriptItemDiff(removed: IndexSet(integersIn: 0..<old.count), inserted: IndexSet(integersIn: 0..<new.count),
                           reloaded: IndexSet(), isFullReplace: true)
    }
}
