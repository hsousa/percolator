import CoreGraphics

/// Where the field's caret is when it hands over a history key (#613): the field measures visual lines, the rules here
/// decide.
struct ComposerCaretEdge: Hashable {
    var onFirstLine: Bool
    var onLastLine: Bool
    var atStart: Bool
    var atEnd: Bool

    /// One line, the caret at its end (what a recalled one-line prompt leaves).
    static let end = ComposerCaretEdge(onFirstLine: true, onLastLine: true, atStart: false, atEnd: true)

    /// From the field's selection (display UTF-16 offsets) and `lineMidY`, the vertical middle of the visual line an
    /// offset's caret sits on (nil: unknown, counts as not on that line). The selection's start decides the first line,
    /// its end the last.
    static func measure(selection: Range<Int>, length: Int, lineMidY: (Int) -> CGFloat?) -> ComposerCaretEdge {
        guard length > 0 else { return ComposerCaretEdge(onFirstLine: true, onLastLine: true, atStart: true, atEnd: true) }
        func sameLine(_ offset: Int, _ edge: Int) -> Bool {
            guard let caret = lineMidY(offset), let line = lineMidY(edge) else { return false }
            return abs(caret - line) < 0.5
        }
        let lower = min(max(0, selection.lowerBound), length)
        let upper = min(max(lower, selection.upperBound), length)
        return ComposerCaretEdge(
            onFirstLine: lower == 0 || sameLine(lower, 0),
            onLastLine: upper == length || sameLine(upper, length),
            atStart: selection.isEmpty && lower == 0,
            atEnd: selection.isEmpty && upper == length)
    }
}

/// The composer's ↑/↓ prompt history (#613), one per agent (`ComposerModel.history`). Pure: the composer hands it the
/// text, the caret and the agent's sent prompts (newest first, `Conversation.promptHistory`) at each key and does what it
/// answers.
///
/// - Not navigating, ↑ engages only on an empty composer or the caret's first visual line; on an empty one the newest
///   queued prompt comes first (the queue row's Edit: it becomes the draft). ↓ is the caret's.
/// - The text in the box when navigation starts is the draft; ↓ past the newest entry brings it back.
/// - Each entry keeps a working copy: what was in the box is kept for its entry before moving, so ↓ then ↑ returns the
///   edit (a chip's token with it). Copies last until a send (`reset`) or the sent prompts change under them.
/// - A recalled entry as shown moves on at once (↑ from its first line or its end, where its caret lands; ↓ from its
///   last line); an edited one only from the very start (↑) or end (↓) of the box.
/// - Past the oldest loaded entry while the daemon holds older conversation: `.loadOlder`, then the key again.
/// - An emptied box ends navigation (the next ↑ starts over); a draft holding attachments keeps the arrows (a recalled
///   prompt would go out with the strip's items).
struct ComposerHistory: Equatable {
    enum Step: Equatable {
        /// The field's own (moves the caret).
        case ignore
        /// Taken, nothing changes (the oldest entry is shown).
        case stay
        /// Put this text in the field, the caret at its end.
        case show(String)
        /// The queue row's Edit of this queued prompt (`QueueActions.edit`).
        case takeQueued(String)
        /// Fetch older conversation, then offer the key again.
        case loadOlder
    }

    /// The entry shown; nil: the draft.
    private(set) var position: Int?
    /// The sent prompts navigation runs over: a snapshot taken when it starts, grown only by older pages.
    private var entries: [String] = []
    private var draft = ""
    private var copies: [Int: String] = [:]

    var isNavigating: Bool { position != nil }

    mutating func older(
        current: String, caret: ComposerCaretEdge, entries latest: [String], newestQueued: String? = nil, hasOlder: Bool = false,
        pickerOpen: Bool = false, holdsAttachments: Bool = false
    ) -> Step {
        guard !pickerOpen, !holdsAttachments else { return .ignore }
        // Emptied while navigating (select all, delete): start over from the empty draft, the queue first.
        if let position, ComposerState.isEmpty(current) {
            copies[position] = nil
            self.position = nil
        }
        guard let position else {
            let empty = ComposerState.isEmpty(current)
            guard empty || caret.onFirstLine else { return .ignore }
            if empty, let newestQueued { return .takeQueued(newestQueued) }
            guard !latest.isEmpty else { return hasOlder ? .loadOlder : .ignore }
            if latest != entries {
                entries = latest
                copies = [:]
            }
            draft = current
            return step(to: 0)
        }
        guard movesOn(current, caret, older: true) else { return .ignore }
        keep(current, at: position)
        // Older pages only append: a prompt sent meanwhile changed the head, and the snapshot stays as it is.
        if latest.count > entries.count, latest.starts(with: entries) { entries = latest }
        guard position + 1 < entries.count else { return hasOlder ? .loadOlder : .stay }
        return step(to: position + 1)
    }

    mutating func newer(current: String, caret: ComposerCaretEdge, pickerOpen: Bool = false, holdsAttachments: Bool = false) -> Step {
        guard !pickerOpen, !holdsAttachments, let position, movesOn(current, caret, older: false) else { return .ignore }
        keep(current, at: position)
        guard position > 0 else {
            self.position = nil
            return .show(draft)
        }
        return step(to: position - 1)
    }

    /// A send: the next ↑ starts from the new draft, edits forgotten.
    mutating func reset() { self = ComposerHistory() }

    /// Edited = the box differs from the entry (a working copy brought back counts as edited).
    private func movesOn(_ current: String, _ caret: ComposerCaretEdge, older: Bool) -> Bool {
        if let position, current != entries[position] { return older ? caret.atStart : caret.atEnd }
        return older ? caret.onFirstLine || caret.atEnd : caret.onLastLine
    }

    private mutating func keep(_ current: String, at index: Int) {
        copies[index] = current == entries[index] || ComposerState.isEmpty(current) ? nil : current
    }

    private mutating func step(to index: Int) -> Step {
        position = index
        return .show(copies[index] ?? entries[index])
    }
}
