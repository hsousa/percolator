import Foundation

/// The space between transcript rows (#1338): the ONE spacing rule of both apps. Rows carry no vertical insets; the host
/// gives each row the gap `between(it, the row below)` under its content (the last row `below(last:)`), the first row `top`
/// under the top edge. A row owns the gap under it: a message's action strip lies there (never reserved), so every gap
/// under a prompt or reply, and `bottom`, is at least `MessageActions.stripHeight`. Inside a tool group or a subagent
/// every row counts as work: `work` apart.
enum TranscriptGap {
    /// What a row is to its neighbours.
    enum Kind: Equatable, Sendable {
        /// The person's message: a prompt, sending or queued.
        case prompt
        /// The agent's reply.
        case prose
        /// The agent's work: tool lines, groups, thoughts, the activity row, the live slot.
        case work
        /// A card or status: task card, question (pending or answered), a turn's images, notice, exit, compacting.
        case card
        /// The turn footer.
        case footer
        /// A turn's fold (#1508): `message` from whatever is next to it, so opening it moves nothing by a few points.
        case summary
    }

    /// Above and below a prompt or a reply: the strip's height.
    static let message = Double(Spacing.xxl)
    /// Between work, cards and the footer.
    static let related = Double(Spacing.l)
    /// Between work lines, and between the rows inside a group or subagent.
    static let work = Double(Spacing.s)
    /// Above the first row.
    static let top = Double(Spacing.xl)
    /// Below the last row: a message's strip fits.
    static let bottom = Double(Spacing.xxl)

    static func kind(of row: TranscriptRow) -> Kind {
        switch row {
        case .prompt, .sending, .queued: .prompt
        case .text, .quickReply: .prose
        case .thinking, .toolGroup: .work
        case .turnFold: .summary
        case .tool(let tool): QuestionRecord.make(for: tool) == nil ? .work : .card
        case .activity(let activity): activity.status == .compacting ? .card : .work
        case .turn: .footer
        case .exit, .agentExit, .notice, .agentNotice, .todos, .pendingQuestion, .turnGallery: .card
        }
    }

    static func between(_ above: Kind, _ below: Kind) -> Double {
        switch (above, below) {
        case (.prompt, _), (.prose, _), (_, .prompt), (_, .prose), (.summary, _), (_, .summary): message
        case (.work, .work): work
        default: related
        }
    }

    /// Under a queued prompt with a message below, or last: its strip always shows (Send now), so the strip alone would
    /// touch the next bubble or the composer. A delivered one's shows on hover only (#1512): spaced as any prompt.
    static let queued = message + related

    static func between(_ above: TranscriptRow, _ below: TranscriptRow) -> Double {
        if case .queued(let prompt, _) = above, !prompt.isDelivered, [.prompt, .prose].contains(kind(of: below)) { return queued }
        return between(kind(of: above), kind(of: below))
    }

    /// Under the last row.
    static func below(last row: TranscriptRow) -> Double {
        if case .queued(let prompt, _) = row, !prompt.isDelivered { return queued }
        return bottom
    }

    /// A row's content in its item's rect (`row`, top-down, its gap at the bottom).
    static func content(of row: CGRect, gap: Double) -> CGRect {
        let gap = min(max(gap, 0), Double(row.height))
        return CGRect(x: row.minX, y: row.minY, width: row.width, height: row.height - gap)
    }

    /// A jumped-to row's tint (both apps): its content, `work` into the gaps around it (each at least that).
    static func highlight(of row: CGRect, gap: Double) -> CGRect {
        content(of: row, gap: gap).insetBy(dx: 0, dy: -work)
    }
}
