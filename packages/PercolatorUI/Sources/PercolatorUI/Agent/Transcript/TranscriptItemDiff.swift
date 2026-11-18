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
        between(old, new, requiringSharedRow: true)
    }

    /// `requiringSharedRow` false: a list's tail, whose other rows are shared, may share none of its own.
    private static func between(_ old: [TranscriptItem], _ new: [TranscriptItem], requiringSharedRow: Bool) -> TranscriptItemDiff {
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
        if requiringSharedRow && !sharesRow && (hasRow(old) || hasRow(new)) { return fullReplace(old, new) }
        for index in old.indices where !kept.contains(index) { diff.removed.insert(index) }
        return diff
    }

    /// The new items as edits to `old` (the items of the rows `rows.changes.previous` named), from `rows.changes`
    /// (#628): only the rows it flags and the rows after its stable prefix are compared. `leading` = 1 when `old` and
    /// the new list start with Load earlier. `indexOf` = `old`'s index by id. Nil when the hint doesn't hold up (a tail
    /// that reorders or repeats ids, or no stable prefix): diff with `between`.
    static func following(
        _ old: [TranscriptItem], rows: TranscriptRows, leading: Int, indexOf: (String) -> Int?
    ) -> TranscriptItemPatch? {
        // Nothing stable: the tail is everything, and `between` decides whether it is a full replace.
        guard let changes = rows.changes, changes.stablePrefix > 0 else { return nil }
        let prefix = leading + changes.stablePrefix
        guard prefix < old.count, changes.stablePrefix <= rows.count else { return nil }
        var tail: [TranscriptItem] = []
        tail.reserveCapacity(rows.count - changes.stablePrefix + 1)
        for row in rows[changes.stablePrefix...] {
            // An id the prefix already holds would make index-based updates ambiguous.
            if let index = indexOf(row.id), index < prefix { return nil }
            tail.append(.row(row))
        }
        tail.append(.bottom)
        let tailDiff = between(Array(old[prefix...]), tail, requiringSharedRow: false)
        guard !tailDiff.isFullReplace else { return nil }
        var diff = TranscriptItemDiff(
            removed: tailDiff.removed.shifted(by: prefix), inserted: tailDiff.inserted.shifted(by: prefix),
            reloaded: tailDiff.reloaded.shifted(by: prefix)
        )
        var replaced: [(index: Int, item: TranscriptItem)] = []
        for position in changes.changed where position < changes.stablePrefix {
            let item = TranscriptItem.row(rows[position])
            let index = leading + position
            // A row whose id changed in place (a block's kind changed) is a remove + insert: let `between` decide.
            guard old[index].id == item.id else { return nil }
            if old[index] != item {
                diff.reloaded.insert(index)
                replaced.append((index, item))
            }
        }
        return TranscriptItemPatch(diff: diff, prefix: prefix, tail: tail, replaced: replaced, compared: tail.count + changes.changed.count)
    }

    private static func hasRow(_ items: [TranscriptItem]) -> Bool {
        items.contains { if case .row = $0 { true } else { false } }
    }

    /// Every old item goes and every new one comes, whatever ids they share (another agent's rows).
    static func fullReplace(_ old: [TranscriptItem], _ new: [TranscriptItem]) -> TranscriptItemDiff {
        TranscriptItemDiff(removed: IndexSet(integersIn: 0..<old.count), inserted: IndexSet(integersIn: 0..<new.count),
                           reloaded: IndexSet(), isFullReplace: true)
    }
}

/// `TranscriptItemDiff.following`'s answer: the diff, and the edits that turn the old items into the new ones (the
/// items from `prefix` on become `tail`; `replaced` items before it change in place).
struct TranscriptItemPatch {
    var diff: TranscriptItemDiff
    var prefix: Int
    var tail: [TranscriptItem]
    var replaced: [(index: Int, item: TranscriptItem)]
    /// Items compared to find it.
    var compared: Int

    /// `old` with the edits made (what the table does in place).
    func applied(to old: [TranscriptItem]) -> [TranscriptItem] {
        var items = old
        for (index, item) in replaced { items[index] = item }
        items.replaceSubrange(prefix..., with: tail)
        return items
    }
}

private extension IndexSet {
    func shifted(by offset: Int) -> IndexSet {
        var set = self
        set.shift(startingAt: 0, by: offset)
        return set
    }
}
