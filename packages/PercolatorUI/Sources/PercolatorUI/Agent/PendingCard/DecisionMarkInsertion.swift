import Foundation
import PercolatorClient

extension DecisionMark {
    /// The words a call's row shows after the answer.
    var label: String {
        switch self {
        case .allowed: String(localized: "Allowed", bundle: #bundle)
        case .allowedAlways: String(localized: "Allowed · always", bundle: #bundle)
        case .denied: String(localized: "Denied", bundle: #bundle)
        case .released: String(localized: "Released", bundle: #bundle)
        case .dropped: String(localized: "Dropped", bundle: #bundle)
        }
    }
}

/// Puts the person's answers on the tool rows they answered (#941): `ToolRow.decision` from the session's `DecisionLog`.
/// Only the newest `window` rows are looked at (an answered call is recent; older history is never rescanned per publish).
/// Keeps the output's change hint true (#628). One per surface, between `TodoCardInsertion` and `PendingQuestionInsertion`.
@MainActor
final class DecisionMarkInsertion {
    static let window = 300

    private var baseGeneration = 0
    private var outputGeneration = 0
    private var cut: Int?
    private var lastMarks: [String: DecisionMark] = [:]
    private var output = TranscriptRows()

    /// The row with its marked calls (a group's members too).
    static func apply(_ marks: [String: DecisionMark], to row: TranscriptRow) -> TranscriptRow {
        switch row {
        case .tool(let tool):
            guard let mark = marks[tool.id] else { return row }
            return .tool(tool.marked(mark))
        case .toolGroup(let group):
            guard group.tools.contains(where: { marks[$0.id] != nil }) else { return row }
            return .toolGroup(ToolGroup(tools: group.tools.map { tool in marks[tool.id].map(tool.marked) ?? tool }))
        default:
            return row
        }
    }

    private static func isMarked(_ row: TranscriptRow, _ marks: [String: DecisionMark]) -> Bool {
        row.toolRows.contains { marks[$0.id] != nil }
    }

    /// The first index in the window holding a marked call, nil when none.
    static func firstMarked(_ rows: some RandomAccessCollection<TranscriptRow>, marks: [String: DecisionMark]) -> Int? {
        guard !marks.isEmpty else { return nil }
        let start = max(rows.startIndex, rows.index(rows.endIndex, offsetBy: -window, limitedBy: rows.startIndex) ?? rows.startIndex)
        var first: Int?
        var index = start
        while index < rows.endIndex {
            if isMarked(rows[index], marks) { first = first ?? rows.distance(from: rows.startIndex, to: index) }
            index = rows.index(after: index)
        }
        return first
    }

    /// The reference.
    static func rows(_ rows: [TranscriptRow], marks: [String: DecisionMark]) -> [TranscriptRow] {
        guard let cut = firstMarked(rows, marks: marks) else { return rows }
        return Array(rows[..<cut]) + rows[cut...].map { apply(marks, to: $0) }
    }

    func rows(_ base: TranscriptRows, marks: [String: DecisionMark]) -> TranscriptRows {
        defer { baseGeneration = base.generation }
        let newCut = Self.firstMarked(base, marks: marks)
        if base.generation == baseGeneration, outputGeneration != 0, marks == lastMarks, newCut == cut { return output }
        guard let newCut else {
            if cut == nil || outputGeneration == 0 {
                // Nothing marked before or now: the base as is, its hint already about what was handed out.
                (outputGeneration, output, cut, lastMarks) = (base.generation, base, nil, marks)
                return base
            }
            var rows = base
            rows.changes = hint(base, newCut: base.count)
            rows.generation = IncrementalTranscript.nextGeneration()
            (outputGeneration, output, cut, lastMarks) = (rows.generation, rows, nil, marks)
            return rows
        }
        var rows = base
        let tail = (newCut ..< base.count).map { Self.apply(marks, to: base[$0]) }
        rows.truncate(to: newCut)
        rows.append(contentsOf: tail)
        rows.changes = hint(base, newCut: newCut)
        rows.generation = IncrementalTranscript.nextGeneration()
        (outputGeneration, output, cut, lastMarks) = (rows.generation, rows, newCut, marks)
        return rows
    }

    /// The base's hint as one about the new output against the last; nil when the base's isn't about the base wrapped last.
    /// Both outputs equal their bases up to where they depart (the first marked row), so the prefix stops there.
    private func hint(_ base: TranscriptRows, newCut: Int) -> TranscriptRowChanges? {
        guard outputGeneration != 0 else { return nil }
        if base.generation == baseGeneration {
            return TranscriptRowChanges(previous: outputGeneration, stablePrefix: min(newCut, cut ?? .max), changed: [])
        }
        guard let changes = base.changes, changes.previous == baseGeneration else { return nil }
        let stable = min(changes.stablePrefix, newCut, cut ?? .max)
        return TranscriptRowChanges(previous: outputGeneration, stablePrefix: stable, changed: changes.changed.filteredIndexSet { $0 < stable })
    }
}
