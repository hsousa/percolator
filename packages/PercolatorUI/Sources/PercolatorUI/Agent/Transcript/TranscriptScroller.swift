/// What stays in place while the transcript's row heights change: the bottom when the person is following the newest
/// output, else the first visible item. Pure logic over a top-down axis (offset 0 = top of the content, growing
/// downward); the table host reads item tops before a height change, applies it, and asks where to scroll after.
/// Wraps `TranscriptPin`, which keeps deciding whether the view is pinned.
struct TranscriptScroller {
    var pin = TranscriptPin()

    /// The first visible item, its former top and its distance below the viewport top (negative when it starts above it).
    struct Anchor: Equatable {
        var id: String
        /// Distance from the viewport top to the item's top, when the anchor was taken.
        var offsetFromTop: Double
        /// The item's top in the content at that time (the viewport top was `top - offsetFromTop`).
        var top: Double
    }

    /// Before heights change: what to keep in place. nil when pinned (keep the bottom), and nil when there are no
    /// items even if unpinned (no first visible row to keep, so `offset(restoring:)` goes to the bottom).
    /// `itemTops` is in display order; the anchor is the last item starting at or above `visibleTop` (the one
    /// straddling the viewport top, or the one starting exactly there), the first item when the viewport starts
    /// above all of them. Items with a non-finite top are ignored; a non-finite `visibleTop` counts as 0.
    func anchor(visibleTop: Double, itemTops: [(id: String, top: Double)]) -> Anchor? {
        guard !pin.isPinned else { return nil }
        let items = itemTops.filter { $0.top.isFinite }
        guard !items.isEmpty else { return nil }
        let viewTop = visibleTop.isFinite ? visibleTop : 0
        let item = items.last { $0.top <= viewTop } ?? items[0]
        return Anchor(id: item.id, offsetFromTop: item.top - viewTop, top: item.top)
    }

    /// After heights change: the new scroll offset (top of the viewport), clamped to [0, contentHeight - viewport].
    /// `itemTops` is the new tops in display order. Without an anchor that is the bottom (pinned, or nothing was
    /// visible to keep). With one, its item keeps its distance below the viewport top. When it is gone, the first
    /// item (in the new order) whose top is at or below the anchor's former top takes its place at the viewport
    /// top, and when there is none, the viewport returns to where it was. A gone `group-<call>` anchor (#846: an older
    /// page extending the run renamed it) resolves first to the row whose `members` (row id -> its calls' ids) hold
    /// `<call>`, keeping its distance. Non-finite or negative sizes count as 0.
    func offset(restoring anchor: Anchor?, itemTops: [(id: String, top: Double)], members: [String: [String]] = [:],
                contentHeight: Double, viewportHeight: Double) -> Double {
        let content = contentHeight.isFinite ? max(0, contentHeight) : 0
        let viewport = viewportHeight.isFinite ? max(0, viewportHeight) : 0
        let maxOffset = max(0, content - viewport)
        guard let anchor else { return maxOffset }
        let distance = anchor.offsetFromTop.isFinite ? anchor.offsetFromTop : 0
        let former = anchor.top.isFinite ? anchor.top : 0
        let items = itemTops.filter { $0.top.isFinite }
        let target: Double
        if let kept = items.first(where: { $0.id == anchor.id }) {
            target = kept.top - distance
        } else if let renamed = Self.group(renamedFrom: anchor.id, in: items, members: members) {
            target = renamed.top - distance
        } else if let next = items.first(where: { $0.top >= former }) {
            target = next.top
        } else {
            target = former - distance
        }
        return min(max(0, target), maxOffset)
    }

    /// The row of `items` whose `members` include the call a `group-<call>` id was named after.
    private static func group(renamedFrom id: String, in items: [(id: String, top: Double)],
                              members: [String: [String]]) -> (id: String, top: Double)? {
        guard id.hasPrefix(ToolGroup.idPrefix) else { return nil }
        let call = String(id.dropFirst(ToolGroup.idPrefix.count))
        return items.first { members[$0.id]?.contains(call) ?? false }
    }

    /// The group rows of `items` (row id -> their calls' ids) holding the call a gone `group-<call>` anchor was named
    /// after (#846); none for any other id.
    static func groups(in items: [TranscriptItem], holdingCallOf anchorID: String) -> [String: [String]] {
        guard anchorID.hasPrefix(ToolGroup.idPrefix) else { return [:] }
        let call = String(anchorID.dropFirst(ToolGroup.idPrefix.count))
        var groups: [String: [String]] = [:]
        for case .row(.toolGroup(let group)) in items where group.members.contains(where: { $0.id == call }) {
            groups[group.id] = group.members.map(\.id)
        }
        return groups
    }

    /// A collapse of rows (`shrinks`: id → height lost, from expansions only): when the anchor is one of them, its
    /// bottom keeps its place instead of its top, so a row that starts above the viewport doesn't carry the toggle the
    /// person just clicked out of view (#279). Any other anchor (and a growing row) is kept as it is.
    func anchor(_ anchor: Anchor?, keepingBottomOf shrinks: [String: Double]) -> Anchor? {
        guard var anchor, let shrink = shrinks[anchor.id], shrink.isFinite, shrink > 0 else { return anchor }
        // The viewport moves up by what the row lost: the bottom keeps its distance from the viewport top.
        anchor.offsetFromTop += shrink
        return anchor
    }

    /// Where a transcript was left when its table showed another agent or went away (ADR 0016, #795): following the
    /// newest output, or reading with `id`'s row `offsetFromTop` below the viewport top.
    enum Kept: Equatable {
        case pinned
        case reading(id: String, offsetFromTop: Double)
    }

    /// What to keep of the reading position: `visible` is `anchor(visibleTop:itemTops:)` now (nil: pinned, or no row).
    static func kept(_ visible: Anchor?) -> Kept {
        guard let visible else { return .pinned }
        return .reading(id: visible.id, offsetFromTop: visible.offsetFromTop)
    }

    /// Coming back to a transcript left at `kept` (nil: never shown here): the anchor to restore in the update that
    /// shows it, or nil for the bottom, pinned. The bottom when it was pinned (what arrived meanwhile shows), when a
    /// follow or jump was `requested` from its surface while away, or when its row is no longer loaded (`has`: an
    /// evicted and re-snapshotted session, pages loaded earlier dropped, a clear, a rewind). A prompt or turn that
    /// started elsewhere while away keeps the position: Jump to latest is offered.
    static func resuming(_ kept: Kept?, requested: Bool, has: (String) -> Bool) -> Anchor? {
        guard !requested, case .reading(let id, let offsetFromTop) = kept, has(id) else { return nil }
        // `top` stands in only for a row gone by the time it is restored; it is checked here, so 0 is never used.
        return Anchor(id: id, offsetFromTop: offsetFromTop, top: 0)
    }

    /// Takes the scroll view's new geometry; true when the view should scroll to the bottom to keep following.
    mutating func observe(_ geometry: TranscriptPin.Geometry) -> Bool { pin.observe(geometry) }

    /// Follow again from now on (the person sent a prompt or asked for the latest); the caller scrolls to the bottom.
    mutating func follow() { pin.repin() }

    /// Stop following (the person asked for older items above).
    mutating func release() { pin.release() }

    /// Where a pinned view goes when following (#856).
    enum FollowTarget: Equatable {
        /// Follow the bottom.
        case bottom
        /// The newest reply's first line would scroll out: stay at this offset and stop following.
        case stop(at: Double)
    }

    /// How far below the viewport top a stopped reply's first line sits (clear of the toolbar's soft edge).
    static let replyClearance = 24.0

    /// Following to `bottom` unless it carries the newest reply's first line (`replyTop`, nil: none) above the
    /// viewport top + `replyClearance`: then stop at that line, or stay at `visibleTop` just short of it. A view already past the line (it reads the reply's tail) follows.
    static func followTarget(bottom: Double, replyTop: Double?, visibleTop: Double) -> FollowTarget {
        guard let replyTop, bottom > replyTop - replyClearance, visibleTop <= replyTop - replyClearance + 0.5 else { return .bottom }
        return .stop(at: max(visibleTop, replyTop - replyClearance))
    }

    /// The index of the reply a follow may stop at: the last content row, only when it is a `.text` row. Rows that
    /// trail every turn (activity line, footer, queued prompts, exits) are skipped; anything else after the reply (a
    /// tool call, answered questions, a thought) means what grows is not that reply, so the view follows the bottom.
    static func newestReplyIndex(in items: [TranscriptItem]) -> Int? {
        for index in items.indices.reversed() {
            guard case .row(let row) = items[index] else { continue }
            switch row {
            case .activity, .queued, .quickReply, .sending, .turn, .exit, .agentExit, .todos: continue
            case .text: return index
            default: return nil
            }
        }
        return nil
    }

    /// Whether landed content slides a pinned view to the bottom (#233) with `lastRow` last: not under the task card
    /// (#363), which would drop with each landing and slide back.
    static func landingsSlide(lastRow: TranscriptRow?) -> Bool {
        if case .todos = lastRow { return false }
        return true
    }

    /// Whether a toggle of `ids` keeps a pinned view at the bottom (#363): only the task card's, the last row (an expand
    /// reveals it); any other row's unpins or pads (#913).
    static func togglesKeepBottom(_ ids: Set<String>) -> Bool { ids == [TodoCard.rowID] }

    /// Whether `items` show any of the conversation: a row other than the live activity line.
    static func hasContent(_ items: [TranscriptItem]) -> Bool {
        items.contains { item in
            guard case .row(let row) = item else { return false }
            if case .activity = row { return false }
            return true
        }
    }

    /// The view stopped following on its own (a tall reply): unpinned as if the person had scrolled up.
    mutating func stopFollowing() { pin.release() }
}
