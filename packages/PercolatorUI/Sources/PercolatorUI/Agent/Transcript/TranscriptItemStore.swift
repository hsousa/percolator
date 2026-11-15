import Foundation

/// The transcript table's items with each one's `contentVersion` and its index by id, kept in step (AppKit-free).
/// An unchanged item keeps its version: hashing every row's text on each update would cost a pass over the whole
/// transcript per streamed chunk. A hinted change (#628) is made in place, touching only the items it names.
struct TranscriptItemStore {
    private(set) var items: [TranscriptItem] = []
    private(set) var versions: [Int] = []
    private(set) var indexByID: [String: Int] = [:]

    /// What the items were before a change, as far as the table needs it after: an id's old version (to carry a
    /// measured height over) and whether the id was there (only such rows may stand in for a vanished anchor).
    struct Previous {
        let version: (String) -> Int?
        let existed: (String) -> Bool
    }

    /// Takes `newItems` whole.
    mutating func replace(with newItems: [TranscriptItem]) -> Previous {
        let oldItems = items
        let oldVersions = versions
        let oldIndex = indexByID
        var newVersions: [Int] = []
        newVersions.reserveCapacity(newItems.count)
        var newIndex: [String: Int] = [:]
        newIndex.reserveCapacity(newItems.count)
        for (index, item) in newItems.enumerated() {
            if let old = oldIndex[item.id], oldItems[old] == item {
                newVersions.append(oldVersions[old])
            } else {
                newVersions.append(item.contentVersion)
            }
            newIndex[item.id] = index
        }
        items = newItems
        versions = newVersions
        indexByID = newIndex
        return Previous(version: { oldIndex[$0].map { oldVersions[$0] } }, existed: { oldIndex[$0] != nil })
    }

    /// Makes `patch`'s edits in place: the replaced items and the tail.
    mutating func apply(_ patch: TranscriptItemPatch) -> Previous {
        let prefix = patch.prefix
        let oldTail = Array(items[prefix...])
        let oldTailVersions = Array(versions[prefix...])
        var oldVersionByID: [String: Int] = [:]
        for (index, item) in patch.replaced {
            oldVersionByID[item.id] = versions[index]
            items[index] = item
            versions[index] = item.contentVersion
        }
        var oldTailIndex: [String: Int] = [:]
        for (offset, item) in oldTail.enumerated() {
            oldTailIndex[item.id] = offset
            oldVersionByID[item.id] = oldTailVersions[offset]
            indexByID[item.id] = nil
        }
        var tailVersions: [Int] = []
        tailVersions.reserveCapacity(patch.tail.count)
        for (offset, item) in patch.tail.enumerated() {
            if let old = oldTailIndex[item.id], oldTail[old] == item {
                tailVersions.append(oldTailVersions[old])
            } else {
                tailVersions.append(item.contentVersion)
            }
            indexByID[item.id] = prefix + offset
        }
        items.replaceSubrange(prefix..., with: patch.tail)
        versions.replaceSubrange(prefix..., with: tailVersions)
        let inserted = Set(patch.diff.inserted.map { patch.tail[$0 - prefix].id })
        return Previous(version: { oldVersionByID[$0] }, existed: { !inserted.contains($0) })
    }
}
