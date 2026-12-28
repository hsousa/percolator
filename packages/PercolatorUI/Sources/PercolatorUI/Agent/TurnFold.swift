import Foundation
import PercolatorProtocol

/// A turn's work folded into one line under its prompt (#1508): "Worked for 4m 12s" with the turn's steps, edits and
/// failures nothing recovered from; a running turn's reads "Working" with its time ticking. Opened, the turn's rows show in order under it.
/// Its id is its expansion key (`TranscriptRowState`): a running turn's has its own (`liveSuffix`), so a fold opened
/// while the turn ran closes when it ends. A turn the agent started on its own after the prompt's turn ended (a
/// background task's notification woke it, #484) folds its work on its own line, marked with a bell (#1668), so its reply never hides
/// the prompt's answer and neither turn's time or steps mix into the other's.
public struct TurnFold: Equatable, Identifiable, Sendable {
    static let idPrefix = "turn-fold-"
    static let liveSuffix = "#live"

    /// The prompt the turn answers (a woken turn: the prompt it follows).
    public let promptID: String
    /// The row its key names: the prompt, or for a woken turn the footer of the turn before it.
    public let anchorID: String
    /// A turn the agent started on its own, with no prompt of its own.
    public let isWoken: Bool
    public let isLive: Bool
    public let isExpanded: Bool
    /// When the prompt was sent, or a running woken turn began (the ticking time, the tooltip's "Started"); nil when unknown.
    public let startedAt: Date?
    /// The turn's end (its footer, merged in here) and when its last reply came; nil while it runs.
    public let result: TurnResult?
    public let at: Date?
    /// The turn's calls, a subagent's included.
    public let steps: Int
    public let changes: ToolSummary.ChangeCounts?
    /// Calls that failed with no later success of the same kind (`TurnFolding.unrecovered`).
    public let failed: Int
    /// The turn's first rows aren't loaded (#1610): `steps` counts the loaded ones, `changes` and `failed` say nothing.
    public var isPartial = false
    /// Opening it shows rows the closed fold hides; false while all the turn's work is in view (the live slot, a
    /// subagent's card, #1668): a line without a chevron.
    public var opens = true

    public var id: String { Self.key(anchorID: anchorID, isLive: isLive) }

    static func key(anchorID: String, isLive: Bool) -> String { idPrefix + anchorID + (isLive ? liveSuffix : "") }

    /// The anchor a fold key names (`anchorID`); nil for another key.
    static func anchorID(ofKey key: String) -> String? {
        guard key.hasPrefix(idPrefix) else { return nil }
        let rest = key.dropFirst(idPrefix.count)
        return String(rest.hasSuffix(liveSuffix) ? rest.dropLast(liveSuffix.count) : rest)
    }
}

/// What a turn fold says.
enum TurnFoldText {
    /// "Worked for 4m 12s" (no duration: "Worked"); a running turn "Working". A woken turn reads the same (#1668): its
    /// mark and tooltip tell it apart.
    static func title(_ fold: TurnFold) -> String {
        let duration = fold.result?.durationMs.map { TurnFooterText.duration(seconds: $0 / 1000) }
        if fold.isLive { return String(localized: "Working", bundle: #bundle) }
        if let duration { return String(localized: "Worked for \(duration)", bundle: #bundle) }
        return String(localized: "Worked", bundle: #bundle)
    }

    /// The line's mark: a woken turn's bell (a notification woke it), else a clock.
    static func symbol(_ fold: TurnFold) -> String { fold.isWoken ? "bell" : "clock" }

    /// "12 steps"; nil for none (a turn that only thought). "180+ steps" while older ones aren't loaded.
    static func steps(_ fold: TurnFold) -> String? {
        switch fold.steps {
        case 0: nil
        case _ where fold.isPartial: String(localized: "\(fold.steps)+ steps", bundle: #bundle)
        case 1: String(localized: "1 step", bundle: #bundle)
        default: String(localized: "\(fold.steps) steps", bundle: #bundle)
        }
    }

    /// The hover text: "Started 9:41" while it runs, else "Finished 9:47 · $0.03"; nil with nothing known.
    /// A woken turn says what started it: "Started by a background task · 9:41", "… · Finished 9:47".
    static func tooltip(_ fold: TurnFold, showsCost: Bool, now: Date = .now, locale: Locale = .current,
                        timeZone: TimeZone = .current) -> String? {
        var parts: [String] = []
        if fold.isWoken { parts.append(String(localized: "Started by a background task", bundle: #bundle)) }
        if fold.isLive {
            if let start = fold.startedAt {
                let time = TurnFooterText.clock(start, now: now, locale: locale, timeZone: timeZone)
                parts.append(fold.isWoken ? time : String(localized: "Started \(time)", bundle: #bundle))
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
    /// starting mid-turn, fold under `cut`'s, #1610; an older daemon names none: they stay as they are) or to the tail (the activity line, queued and sending prompts, the agent's
    /// exit, the task card, a pending question: never folded). Closed, a turn shows its prompt, the fold and the rows it
    /// keeps (`keeps`); open, every row in order. Images the turn generated show under its answer either way
    /// (`TurnGallery`, #1522). Its footer merges into the fold, but for one that reports something (an error, a limit).
    /// Turns the agent started on its own before the next prompt each fold their work on their own line (`parts`).
    /// A turn that did no work has no fold (and no quiet footer). The last turn is live while one runs, since
    /// `turnStartedAt` (a woken turn has no prompt to say when).
    static func rows(_ rows: [TranscriptRow], isExpanded: (String) -> Bool, isTurnActive: Bool, turnStartedAt: Date? = nil,
                     cut: CutTurn? = nil) -> [TranscriptRow] {
        let tailStart = Self.tailStart(rows)
        if let cut = Self.cut(cut, heading: rows) {
            let end = rows[..<tailStart].firstIndex(where: isPrompt) ?? tailStart
            let head = turn(([.prompt(TranscriptBuilder.trimmed(cut.prompt))] + rows[..<end])[...], isLive: isTurnActive && end == tailStart, isExpanded: isExpanded,
                            turnStartedAt: turnStartedAt, cut: cut)
            return head + Self.rows(Array(rows[end...]), isExpanded: isExpanded, isTurnActive: isTurnActive, turnStartedAt: turnStartedAt)
        }
        guard let first = rows[..<tailStart].firstIndex(where: isPrompt) else { return rows }
        // A page starting mid-turn: its rows as they are, but for a quiet footer (nothing to merge it into).
        var out = rows[..<first].filter { row in
            if case .turn(_, let result, _) = row { return reports(result) }
            return true
        }
        var start = first
        while start < tailStart {
            let end = rows[(start + 1) ..< tailStart].firstIndex(where: isPrompt) ?? tailStart
            out += turn(rows[start ..< end], isLive: isTurnActive && end == tailStart, isExpanded: isExpanded, turnStartedAt: turnStartedAt)
            start = end
        }
        return out + rows[tailStart...]
    }

    static func isPrompt(_ row: TranscriptRow) -> Bool { row.startsTurn }

    /// `cut` when `rows` start inside its turn: nil once they start with a prompt, or hold nothing.
    static func cut(_ cut: CutTurn?, heading rows: some Collection<TranscriptRow>) -> CutTurn? {
        guard let first = rows.first, !isPrompt(first) else { return nil }
        return cut
    }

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
    /// `cut`: the rows start inside the turn (its prompt put before them), in one the agent began after `resultIndex`'s footer.
    static func turn(_ rows: ArraySlice<TranscriptRow>, isLive: Bool, isExpanded: (String) -> Bool, turnStartedAt: Date? = nil,
                     cut: CutTurn? = nil) -> [TranscriptRow] {
        guard case .prompt(let prompt) = rows.first else { return Array(rows) }
        let body = rows.dropFirst()
        // Only once a reply or work follows the footer, as `parts` has it.
        let ownEnd = body.firstIndex { if case .turn = $0 { true } else { false } } ?? body.endIndex
        let began = body[..<ownEnd].contains { isReply($0) || isWork($0) }
        let wokenAfter = began ? cut?.resultIndex.map(TranscriptBuilder.itemRowID) : nil
        let parts = parts(body, promptID: wokenAfter ?? prompt.id)
        // The prompt's own turn's images, under its answer (#1522); without one yet, right after the last image's call.
        let own = wokenAfter == nil ? body[parts[0].range] : body[body.startIndex ..< body.startIndex]
        let answer = own.lastIndex(where: isReply)
        let gallery = TurnGallery.make(promptID: prompt.id, calls: own.flatMap(\.toolRows), reply: answer.flatMap { index in
            if case .text(_, let text, _, _, _) = own[index] { text } else { nil }
        }, isPicked: isExpanded).map(TranscriptRow.turnGallery)
        let galleryAfter = answer ?? own.lastIndex { $0.toolRows.contains(where: ToolLayout.makesPicture) }
        return [rows[rows.startIndex]] + parts.enumerated().flatMap { index, part in
            let rows = body[part.range]
            // A later turn answering a message the person sent into the turn before (#1512) is theirs, not woken.
            let message = rows.lazy.compactMap { if case .prompt(let message) = $0 { message } else { nil } }.first
            let isWoken = (index > 0 || wokenAfter != nil) && message == nil
            let isLive = isLive && index == parts.count - 1
            // No prompt says when a woken turn began: the daemon does while it runs, else its first call.
            let woke = isWoken && isLive ? turnStartedAt ?? rows.lazy.flatMap(\.toolRows).compactMap(\.startedAt).first : nil
            return self.part(rows, prompt: prompt, anchorID: part.anchorID, isWoken: isWoken,
                             startedAt: isWoken ? woke : index == 0 ? prompt.sentAt : message?.sentAt, isLive: isLive,
                             gallery: index == 0 ? (gallery, galleryAfter) : (nil, nil), isPartial: index == 0 && cut != nil, isExpanded: isExpanded)
        }
    }

    static func isReply(_ row: TranscriptRow) -> Bool { if case .text = row { true } else { false } }

    /// The turns of a prompt's rows (`body`, past the prompt): the prompt's own, then each one the agent started on its
    /// own (a background task's notification woke it, #484). A woken turn starts past a footer when the rows up to the
    /// next footer (or the end) hold a reply or work; rows past a footer with none (an exit, a notice, a second footer)
    /// stay in the turn before. Its anchor is that footer's id.
    static func parts(_ body: ArraySlice<TranscriptRow>, promptID: String) -> [(anchorID: String, range: Range<Int>)] {
        var parts: [(anchorID: String, range: Range<Int>)] = []
        var (anchor, start) = (promptID, body.startIndex)
        for index in body.indices {
            guard case .turn(let footerID, _, _) = body[index] else { continue }
            let next = body[(index + 1)...]
            let end = next.firstIndex { if case .turn = $0 { true } else { false } } ?? body.endIndex
            guard next[..<end].contains(where: { isReply($0) || isWork($0) }) else { continue }
            parts.append((anchor, start ..< index + 1))
            (anchor, start) = (footerID, index + 1)
        }
        parts.append((anchor, start ..< body.endIndex))
        return parts
    }

    /// One turn's rows: its fold and what it keeps. `isLive`: the last turn while one runs; never one that already ended
    /// (its footer came: the next prompt is still on its way). A turn that did no work has no fold, a woken one too: its
    /// reply reads on under the answer; one whose work all shows (`showsWork`) has the line alone (#1668). A fold reads its first footer (a later one, with nothing between, adds no turn).
    /// `gallery`: the prompt's images and the row they go under (the prompt's own turn only). `isPartial`: older rows of the
    /// turn aren't loaded, so it has a fold whatever the loaded ones hide.
    static func part(_ body: ArraySlice<TranscriptRow>, prompt: UserMessage, anchorID: String, isWoken: Bool, startedAt: Date?,
                     isLive: Bool, gallery images: (row: TranscriptRow?, after: Int?), isPartial: Bool = false,
                     isExpanded: (String) -> Bool) -> [TranscriptRow] {
        let (gallery, galleryAfter) = images
        let isLive = isLive && !body.contains { if case .turn = $0 { true } else { false } }
        let answer = body.lastIndex(where: isReply)
        var footer: (result: TurnResult, at: Date?)?
        var shown: [TranscriptRow] = []
        var (hides, showsWork) = (false, false)
        // Rows a fold would hide that aren't work (an earlier reply, a raw notice): shown when no work hides with them.
        var hidden: [TranscriptRow] = []
        for index in body.indices {
            let row = body[index]
            if case .turn(_, let result, let at) = row {
                footer = footer ?? (result, at)
                if reports(result) { shown.append(row) }
            } else if index == answer || keeps(row) {
                shown.append(row)
                showsWork = showsWork || keepsWork(row)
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
            if galleryAfter != nil, case .tool(let tool) = row, ToolLayout.makesPicture(tool) { row = .tool(tool.inGallery()) }
            return [row] + (index == galleryAfter ? gallery.map { [$0] } ?? [] : [])
        }
        guard hides || showsWork || isPartial else { return hidden.isEmpty ? shown : open }
        let calls = body.flatMap { calls(in: $0) }
        let counts = calls.compactMap { ToolSummary($0).changes }
        let key = TurnFold.key(anchorID: anchorID, isLive: isLive)
        let fold = TurnFold(
            promptID: prompt.id, anchorID: anchorID, isWoken: isWoken, isLive: isLive, isExpanded: isExpanded(key),
            startedAt: startedAt,
            result: isLive ? nil : footer?.result, at: isLive ? nil : footer?.at, steps: calls.count,
            changes: counts.isEmpty || isPartial ? nil : ToolSummary.ChangeCounts(added: counts.reduce(0) { $0 + $1.added },
                                                                    removed: counts.reduce(0) { $0 + $1.removed }),
            failed: isPartial ? 0 : unrecovered(calls), isPartial: isPartial,
            opens: hides || isPartial || !hidden.isEmpty
        )
        return [.turnFold(fold)] + (fold.isExpanded ? open : shown)
    }

    /// Work a closed fold keeps in view: the live slot's calls, a subagent's card. Not a lone streaming thought (its
    /// line would go once the reply starts) nor a question.
    static func keepsWork(_ row: TranscriptRow) -> Bool {
        row.toolRows.contains { $0.name != AnsweredQuestions.toolName }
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
