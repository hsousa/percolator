import Foundation
import PercolatorProtocol

/// A turn's work folded into one line under its prompt (#1508): "Worked for 4m 12s" with the turn's steps, edits and
/// failures nothing recovered from; a running turn's reads "Working". Opened, the turn's rows show in order under it.
/// Its id is its expansion key (`TranscriptRowState`): a running turn's has its own (`liveSuffix`), so a fold opened
/// while the turn ran closes when it ends.
public struct TurnFold: Equatable, Identifiable, Sendable {
    static let idPrefix = "turn-fold-"
    static let liveSuffix = "#live"

    /// The prompt the turn answers.
    public let promptID: String
    public let isLive: Bool
    public let isExpanded: Bool
    /// When the prompt was sent (the tooltip's "Started"); nil when unknown.
    public let startedAt: Date?
    /// The turn's end (its footer, merged in here) and when its last reply came; nil while it runs.
    public let result: TurnResult?
    public let at: Date?
    /// The turn's calls, a subagent's included.
    public let steps: Int
    public let changes: ToolSummary.ChangeCounts?
    /// Calls that failed with no later success of the same kind (`TurnFolding.unrecovered`).
    public let failed: Int

    public var id: String { Self.key(promptID: promptID, isLive: isLive) }

    static func key(promptID: String, isLive: Bool) -> String { idPrefix + promptID + (isLive ? liveSuffix : "") }

    /// The prompt a fold key belongs to; nil for another key.
    static func promptID(ofKey key: String) -> String? {
        guard key.hasPrefix(idPrefix) else { return nil }
        let rest = key.dropFirst(idPrefix.count)
        return String(rest.hasSuffix(liveSuffix) ? rest.dropLast(liveSuffix.count) : rest)
    }
}

/// What a turn fold says.
enum TurnFoldText {
    /// "Worked for 4m 12s" (no duration: "Worked"); a running turn "Working".
    static func title(_ fold: TurnFold) -> String {
        if fold.isLive { return String(localized: "Working", bundle: #bundle) }
        if let ms = fold.result?.durationMs {
            return String(localized: "Worked for \(TurnFooterText.duration(seconds: ms / 1000))", bundle: #bundle)
        }
        return String(localized: "Worked", bundle: #bundle)
    }

    /// "12 steps".
    static func steps(_ fold: TurnFold) -> String {
        fold.steps == 1
            ? String(localized: "1 step", bundle: #bundle)
            : String(localized: "\(fold.steps) steps", bundle: #bundle)
    }

    /// The hover text: "Started 9:41" while it runs, else "Finished 9:47 · $0.03"; nil with nothing known.
    static func tooltip(_ fold: TurnFold, showsCost: Bool, now: Date = .now, locale: Locale = .current,
                        timeZone: TimeZone = .current) -> String? {
        var parts: [String] = []
        if fold.isLive {
            if let start = fold.startedAt {
                let time = TurnFooterText.clock(start, now: now, locale: locale, timeZone: timeZone)
                parts.append(String(localized: "Started \(time)", bundle: #bundle))
            }
        } else if let at = fold.at {
            let time = TurnFooterText.clock(at, now: now, locale: locale, timeZone: timeZone)
            parts.append(String(localized: "Finished \(time)", bundle: #bundle))
        }
        if showsCost, let cost = fold.result?.costUSD { parts.append(String(format: "$%.2f", cost)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Folds each turn's work under its prompt (#1508): the reference pass `TurnFoldInsertion` keeps incremental.
enum TurnFolding {
    /// The rows with each turn folded. A turn runs from a prompt to the next (rows before the first prompt, a page
    /// starting mid-turn, stay as they are) or to the tail (the activity line, queued and sending prompts, the agent's
    /// exit, the task card, a pending question: never folded). Closed, a turn shows its prompt, the fold and the rows it
    /// keeps (`keeps`); open, every row in order. Images the turn generated show under its answer either way
    /// (`TurnGallery`, #1522). Its footer merges into the fold, but for one that reports something (an error, a limit).
    /// A turn hiding nothing has no fold (and no quiet footer). The last turn is live while one runs.
    static func rows(_ rows: [TranscriptRow], isExpanded: (String) -> Bool, isTurnActive: Bool) -> [TranscriptRow] {
        let tailStart = Self.tailStart(rows)
        guard let first = rows[..<tailStart].firstIndex(where: isPrompt) else { return rows }
        // A page starting mid-turn: its rows as they are, but for a quiet footer (nothing to merge it into).
        var out = rows[..<first].filter { row in
            if case .turn(_, let result, _) = row { return reports(result) }
            return true
        }
        var start = first
        while start < tailStart {
            let end = rows[(start + 1) ..< tailStart].firstIndex(where: isPrompt) ?? tailStart
            out += turn(rows[start ..< end], isLive: isTurnActive && end == tailStart, isExpanded: isExpanded)
            start = end
        }
        return out + rows[tailStart...]
    }

    static func isPrompt(_ row: TranscriptRow) -> Bool { row.startsTurn }

    /// Where the rows that never fold start: the trailing run of the activity line, queued and sending prompts, the
    /// agent's exit, the task card and pending questions.
    static func tailStart(_ rows: some BidirectionalCollection<TranscriptRow>) -> Int {
        var index = rows.count
        for row in rows.reversed() {
            switch row {
            // A waiting message's goes with it; a read one's belongs to its turn.
            case .quickReply:
                guard let above = rows.dropLast(rows.count - index + 1).last, case .queued = above else { return index }
                index -= 1
            case .activity, .queued, .sending, .agentExit, .todos, .pendingQuestion: index -= 1
            default: return index
            }
        }
        return index
    }

    /// One turn: its prompt first. `isLive`: the last turn while one runs; never one that already ended (its footer
    /// came: the next prompt is still on its way).
    static func turn(_ rows: ArraySlice<TranscriptRow>, isLive: Bool, isExpanded: (String) -> Bool) -> [TranscriptRow] {
        guard case .prompt(let prompt) = rows.first else { return Array(rows) }
        let body = rows.dropFirst()
        let isLive = isLive && !body.contains { if case .turn = $0 { true } else { false } }
        let answer = body.lastIndex { if case .text = $0 { true } else { false } }
        let gallery = TurnGallery.make(promptID: prompt.id, calls: body.flatMap(\.toolRows), reply: answer.flatMap { index in
            if case .text(_, let text, _, _, _) = body[index] { text } else { nil }
        }, isPicked: isExpanded).map(TranscriptRow.turnGallery)
        // Under the answer; without one yet, right after the last image's call.
        let galleryAfter = answer ?? body.lastIndex { $0.toolRows.contains(where: ToolLayout.makesPicture) }
        var footer: (result: TurnResult, at: Date?)?
        var shown: [TranscriptRow] = []
        var hides = false
        // Rows a fold would hide that aren't work (an earlier reply, a raw notice): shown when no work hides with them.
        var hidden: [TranscriptRow] = []
        for index in body.indices {
            let row = body[index]
            if case .turn(_, let result, let at) = row {
                footer = (result, at)
                if reports(result) { shown.append(row) }
            } else if index == answer || keeps(row) {
                shown.append(row)
            } else if isWork(row) {
                hides = true
            } else {
                hidden.append(row)
            }
            if let gallery, index == galleryAfter { shown.append(gallery) }
        }
        let open = body.indices.flatMap { index -> [TranscriptRow] in
            var row = body[index]
            if case .turn(_, let result, _) = row, !reports(result) { return [] }
            if case .tool(let tool) = row, ToolLayout.makesPicture(tool) { row = .tool(tool.inGallery()) }
            return [row] + (index == galleryAfter ? gallery.map { [$0] } ?? [] : [])
        }
        guard hides else { return [rows[rows.startIndex]] + (hidden.isEmpty ? shown : open) }
        let calls = body.flatMap { calls(in: $0) }
        let counts = calls.compactMap { ToolSummary($0).changes }
        let key = TurnFold.key(promptID: prompt.id, isLive: isLive)
        let fold = TurnFold(
            promptID: prompt.id, isLive: isLive, isExpanded: isExpanded(key), startedAt: prompt.sentAt,
            result: isLive ? nil : footer?.result, at: isLive ? nil : footer?.at, steps: calls.count,
            changes: counts.isEmpty ? nil : ToolSummary.ChangeCounts(added: counts.reduce(0) { $0 + $1.added },
                                                                    removed: counts.reduce(0) { $0 + $1.removed }),
            failed: unrecovered(calls)
        )
        return [rows[rows.startIndex], .turnFold(fold)] + (fold.isExpanded ? open : shown)
    }

    /// The agent's work: what a fold is for (a turn hiding only earlier replies has none).
    static func isWork(_ row: TranscriptRow) -> Bool {
        switch row {
        case .tool, .toolGroup, .thinking: true
        default: false
        }
    }

    /// A footer that says more than the fold: a failure or interrupt, a cleared limit.
    static func reports(_ result: TurnResult) -> Bool {
        TurnFooterText.isErrorTone(result) || result.hitLimit == true
    }

    /// Rows a closed fold still shows: the live slot, a subagent's card, an answered question, a message the turn read and
    /// its quick reply (#1512), an exit or a provider's notice.
    static func keeps(_ row: TranscriptRow) -> Bool {
        switch row {
        case .toolGroup(let group): group.live != nil
        case .tool(let tool): ToolSummary.isSubagent(tool.name) || tool.name == AnsweredQuestions.toolName
        case .exit, .agentNotice, .prompt, .quickReply: true
        default: false
        }
    }

    /// The calls a row draws, with those nested in its subagents, in order.
    static func calls(in row: TranscriptRow) -> [ToolRow] {
        row.toolRows.flatMap { [$0] + $0.children.flatMap { calls(in: $0) } }
    }

    /// Calls that failed with no later call of the same kind that succeeded (a command: the same program).
    static func unrecovered(_ calls: [ToolRow]) -> Int {
        var recovered: Set<String> = []
        var count = 0
        for call in calls.reversed() {
            let kind = kind(of: call)
            if call.isFailed {
                if !recovered.contains(kind) { count += 1 }
            } else if call.result != nil {
                recovered.insert(kind)
            }
        }
        return count
    }

    /// The tool's name, and a command's program: its first word past leading `cd <dir> &&` and `NAME=value`s.
    static func kind(of call: ToolRow) -> String {
        guard let command = ToolInput.command(call.input) else { return call.name }
        var words = command.split(whereSeparator: \.isWhitespace).map(String.init)[...]
        while let word = words.first {
            if word == "cd", let and = words.firstIndex(where: { $0 == "&&" || $0 == ";" }) {
                words = words[(and + 1)...]
            } else if word.contains("="), !word.hasPrefix("-") {
                words = words.dropFirst()
            } else {
                break
            }
        }
        return call.name + " " + (words.first ?? "")
    }
}
