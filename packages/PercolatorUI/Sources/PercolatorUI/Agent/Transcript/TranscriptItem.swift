import PercolatorProtocol

/// One table row of the transcript: the rows plus the two fixed ends (a "Load earlier" button and a bottom spacer
/// that the follow logic scrolls to).
enum TranscriptItem: Identifiable, Equatable, Sendable {
    case loadEarlier
    case row(TranscriptRow)
    case bottom

    static let loadEarlierID = "transcript-load-earlier"
    static let bottomID = "transcript-bottom"

    var id: String {
        switch self {
        case .loadEarlier: Self.loadEarlierID
        case .row(let row): row.id
        case .bottom: Self.bottomID
        }
    }

    /// A hash of everything the row draws, so a diff can tell a changed row from an unchanged one with the same id.
    /// Built on `Hasher`, which is seeded per process: equal within a run, never persisted or compared across runs
    /// (the height cache that uses it lives in memory).
    var contentVersion: Int {
        guard case .row(let row) = self else { return 0 }
        var hasher = Hasher()
        Self.combine(row, into: &hasher)
        return hasher.finalize()
    }

    static func items(rows: some Collection<TranscriptRow>, showsLoadEarlier: Bool) -> [TranscriptItem] {
        var items: [TranscriptItem] = []
        items.reserveCapacity(rows.count + 2)
        if showsLoadEarlier { items.append(.loadEarlier) }
        items.append(contentsOf: rows.map(TranscriptItem.row))
        items.append(.bottom)
        return items
    }

    private static func combine(_ row: TranscriptRow, into hasher: inout Hasher) {
        switch row {
        case .prompt(let message):
            hasher.combine(0)
            hasher.combine(message)
        case .text(let id, let text, let isStreaming, let sentAt, let forkable):
            hasher.combine(1)
            hasher.combine(id)
            hasher.combine(text.utf8.count)
            hasher.combine(text)
            hasher.combine(isStreaming)
            hasher.combine(forkable)
            hasher.combine(sentAt)
        case .thinking(let id, let text, let isStreaming):
            hasher.combine(2)
            hasher.combine(id)
            hasher.combine(text.utf8.count)
            hasher.combine(text)
            hasher.combine(isStreaming)
        case .tool(let tool):
            hasher.combine(3)
            combine(tool, into: &hasher)
        case .toolGroup(let group):
            hasher.combine(11)
            hasher.combine(group.members.count)
            hasher.combine(group.live != nil)
            hasher.combine(group.live?.startedAt)
            for member in group.members { combine(member.row, into: &hasher) }
        case .turn(let id, let result, let at):
            hasher.combine(4)
            hasher.combine(id)
            hasher.combine(result)
            hasher.combine(at)
        case .exit(let id, let exit):
            hasher.combine(5)
            hasher.combine(id)
            hasher.combine(exit)
        case .agentExit(let exit):
            hasher.combine(6)
            hasher.combine(exit)
        case .notice(let id, let value):
            hasher.combine(7)
            hasher.combine(id)
            hasher.combine(value)
        case .queued(let prompt, let paused):
            hasher.combine(8)
            hasher.combine(prompt)
            hasher.combine(paused)
        case .quickReply(let id, let text):
            hasher.combine(16)
            hasher.combine(id)
            hasher.combine(text)
        case .sending(let message):
            hasher.combine(14)
            hasher.combine(message)
        case .agentNotice(let id, let notice):
            hasher.combine(9)
            hasher.combine(id)
            hasher.combine(notice)
        case .activity(let activity):
            // Not the time: the elapsed text ticks inside the row, at one height.
            hasher.combine(10)
            hasher.combine(activity)
        case .todos(let card):
            hasher.combine(12)
            hasher.combine(card)
        case .pendingQuestion(let pending):
            hasher.combine(13)
            hasher.combine(pending.payload)
        case .turnFold(let fold):
            hasher.combine(15)
            hasher.combine(fold.id)
            hasher.combine(fold.isWoken)
            // Not whether it is open: its layout is the same, and its chevron turns with the row state.
            hasher.combine(fold.startedAt)
            hasher.combine(fold.result)
            hasher.combine(fold.at)
            hasher.combine(fold.steps)
            hasher.combine(fold.changes?.added)
            hasher.combine(fold.changes?.removed)
            hasher.combine(fold.failed)
            hasher.combine(fold.opens)
        case .turnGallery(let gallery):
            hasher.combine(17)
            hasher.combine(gallery)
        }
    }

    /// A call's content, standalone or a group's member.
    private static func combine(_ tool: ToolRow, into hasher: inout Hasher) {
        hasher.combine(tool.id)
        hasher.combine(tool.name)
        hasher.combine(tool.input)
        hasher.combine(tool.result)
        hasher.combine(tool.activity)
        hasher.combine(tool.denial)
        hasher.combine(tool.decision)
        hasher.combine(tool.job)
        hasher.combine(tool.isInGallery)
        hasher.combine(tool.children.count)
        for child in tool.children { combine(child, into: &hasher) }
    }
}
