import Foundation
import PercolatorProtocol

/// The line diff of two versions of a bundled panel's files (#1430), both small and in memory: no repository, no git.
enum PanelDiff {
    /// Lines shown around a change.
    static let context = 3
    /// A side past this is `tooLarge`.
    static let maxBytes = 512 * 1024
    /// Past this many changed lines (both sides, common ends aside) the block shows as replaced whole: matching its lines
    /// takes memory that grows with their square.
    static let maxMatched = 4_000

    /// The files that differ, by path.
    static func changes(from old: [String: Data], to new: [String: Data]) -> [PanelFileChange] {
        Set(old.keys).union(new.keys).sorted().compactMap { path in
            let (before, after) = (old[path], new[path])
            guard before != after else { return nil }
            let status: DiffFileStatus = before == nil ? .added : after == nil ? .deleted : .modified
            let sides = [before, after].compactMap { $0 }
            if sides.contains(where: { $0.prefix(8000).contains(0) }) { return PanelFileChange(path: path, status: status, isBinary: true) }
            if sides.contains(where: { $0.count > maxBytes }) { return PanelFileChange(path: path, status: status, tooLarge: true) }
            return PanelFileChange(path: path, status: status, hunks: hunks(from: lines(before), to: lines(after)))
        }
    }

    /// Split on bytes: as Characters "\r\n" is one and would never match "\n".
    private static func lines(_ data: Data?) -> [String] {
        guard let data, !data.isEmpty else { return [] }
        var lines = data.split(separator: 0x0A, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        if lines.last == "" { lines.removeLast() }
        return lines
    }

    static func hunks(from old: [String], to new: [String]) -> [DiffHunk] {
        let rows = rows(from: old, to: new)
        let changed = rows.indices.filter { rows[$0].kind != .context }
        var hunks: [DiffHunk] = []
        var index = 0
        while index < changed.count {
            let start = max(0, changed[index] - context)
            // The next change joins while its context would touch this one's.
            while index + 1 < changed.count, changed[index + 1] - changed[index] <= 2 * context + 1 { index += 1 }
            let end = min(rows.count - 1, changed[index] + context)
            hunks.append(hunk(rows, start...end))
            index += 1
        }
        return hunks
    }

    private static func hunk(_ rows: [DiffHunkLine], _ range: ClosedRange<Int>) -> DiffHunk {
        let lines = Array(rows[range])
        let oldCount = lines.count { $0.kind != .added }
        let newCount = lines.count { $0.kind != .removed }
        // As git: a side without lines names the line before it.
        let oldStart = lines.lazy.compactMap(\.oldNumber).first ?? rows[..<range.lowerBound].last { $0.oldNumber != nil }?.oldNumber ?? 0
        let newStart = lines.lazy.compactMap(\.newNumber).first ?? rows[..<range.lowerBound].last { $0.newNumber != nil }?.newNumber ?? 0
        return DiffHunk(
            header: "@@ -\(oldStart),\(oldCount) +\(newStart),\(newCount) @@", oldStart: oldStart, oldCount: oldCount, newStart: newStart,
            newCount: newCount, lines: lines)
    }

    /// Every line of both sides in order, removed before added.
    private static func rows(from old: [String], to new: [String]) -> [DiffHunkLine] {
        var head = 0
        while head < old.count, head < new.count, old[head] == new[head] { head += 1 }
        var tail = 0
        while tail < old.count - head, tail < new.count - head, old[old.count - 1 - tail] == new[new.count - 1 - tail] { tail += 1 }
        let (before, after) = (Array(old[head..<(old.count - tail)]), Array(new[head..<(new.count - tail)]))
        var removed = Set(before.indices)
        var added = Set(after.indices)
        if before.count + after.count <= maxMatched {
            let difference = after.difference(from: before)
            removed = Set(difference.removals.map(\.offset))
            added = Set(difference.insertions.map(\.offset))
        }

        var rows: [DiffHunkLine] = []
        func keep(_ text: String, _ oldIndex: Int, _ newIndex: Int) {
            rows.append(DiffHunkLine(kind: .context, oldNumber: oldIndex + 1, newNumber: newIndex + 1, text: text))
        }
        for index in 0..<head { keep(old[index], index, index) }
        var (left, right) = (0, 0)
        while left < before.count || right < after.count {
            if left < before.count, removed.contains(left) {
                rows.append(DiffHunkLine(kind: .removed, oldNumber: head + left + 1, newNumber: nil, text: before[left]))
                left += 1
            } else if right < after.count, added.contains(right) {
                rows.append(DiffHunkLine(kind: .added, oldNumber: nil, newNumber: head + right + 1, text: after[right]))
                right += 1
            } else {
                keep(before[left], head + left, head + right)
                left += 1
                right += 1
            }
        }
        for index in 0..<tail { keep(old[old.count - tail + index], old.count - tail + index, new.count - tail + index) }
        return rows
    }
}

private extension CollectionDifference.Change {
    var offset: Int {
        switch self {
        case .insert(let offset, _, _), .remove(let offset, _, _): offset
        }
    }
}
