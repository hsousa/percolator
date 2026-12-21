/// What the Jump to latest pill shows while the transcript is scrolled up (#850, #718). Pure rules; `TranscriptTable`
/// publishes the `Mirror`, `JumpToLatestHost` keeps the dot.
enum JumpPillState {
    /// Farther from the end than this shows the pill; nearer than `hideWithin` hides it; between, it keeps its state.
    static let showBeyond = 350.0
    static let hideWithin = 150.0

    /// The table's side of the pill: not pinned (`isAway`), the last row seen when the view left the end, and whether
    /// the pill shows.
    struct Mirror: Equatable {
        var isAway = false
        var anchorID: String?
        var isVisible = false
    }

    /// The mirror after the scroll view's pin and distance from the end (points) changed. `lastRowID`: the newest row
    /// that counts as seen, only read when the view leaves the end.
    static func next(_ mirror: Mirror, isPinned: Bool, distance: Double, lastRowID: @autoclosure () -> String?) -> Mirror {
        guard !isPinned else { return Mirror() }
        var next = mirror
        if !mirror.isAway {
            next.isAway = true
            next.anchorID = lastRowID()
            next.isVisible = false
        }
        if distance > showBeyond {
            next.isVisible = true
        } else if distance < hideWithin {
            next.isVisible = false
        }
        return next
    }

    /// A row the person reads as new output: not the live activity line, not a prompt waiting in the queue, not the task
    /// card (it moves down as the list changes: no new output of its own), not a row only the folds add.
    static func counts(_ row: TranscriptRow) -> Bool {
        switch row {
        case .activity, .queued, .sending, .todos, .pendingQuestion, .turnFold, .turnGallery: false
        // A waiting message's waits with it (and gets another id once read).
        case .quickReply(let id, _): !id.hasPrefix(TranscriptRow.queuedQuickReplyPrefix)
        default: true
        }
    }

    /// Rows after `anchorID` that count; all of them without an anchor. An anchor that is gone (a rewind, a clear)
    /// leaves nothing to count from: 0. Scans back from the newest row: cost = rows since the anchor, not the transcript.
    static func unseen(after anchorID: String?, in rows: some BidirectionalCollection<TranscriptRow>) -> Int {
        var count = 0
        for row in rows.reversed() {
            if row.id == anchorID { return count }
            if counts(row) { count += 1 }
        }
        return anchorID == nil ? count : 0
    }

    /// What the pill says (#939).
    enum Content: Equatable {
        case latest
        case unseen(Int)
        case needsInput
    }

    /// A pending question wins over the count: it is why the person should come back.
    static func content(unseen: Int, needsInput: Bool) -> Content {
        if needsInput { return .needsInput }
        return unseen > 0 ? .unseen(unseen) : .latest
    }

    /// A pending question card is the last row (`PendingQuestionInsertion`): one look at the end.
    static func needsInput(in rows: some BidirectionalCollection<TranscriptRow>) -> Bool {
        if case .pendingQuestion = rows.last { return true }
        return false
    }

    /// The accent dot: set when the turn ends or the agent starts asking, kept until the view is back at the end (the
    /// pill goes away with it).
    static func flag(_ flag: Bool, turnWasActive: Bool, turnIsActive: Bool) -> Bool {
        flag || (turnWasActive && !turnIsActive)
    }

    static func flag(_ flag: Bool, hadAsk: Bool, hasAsk: Bool) -> Bool {
        flag || (!hadAsk && hasAsk)
    }
}
