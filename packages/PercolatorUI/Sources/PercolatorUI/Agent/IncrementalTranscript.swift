import Foundation
import PercolatorClient
import PercolatorProtocol

/// `TranscriptBuilder.rows` kept up to date from `AgentSession.conversationChanges(since:)` (#628): a streamed chunk
/// rebuilds only the top-level item it lands in (with what is nested under it), not the whole transcript, and the
/// rows it hands out say what changed (`TranscriptRows.changes`) so the table compares only those. One per transcript
/// host (`@State`), never shared: each output's generation follows the one before it.
///
/// Always equal to `TranscriptBuilder.rows(from:activity:now:markingForkPoints:showingActivity:)` for the same input (pinned by
/// `IncrementalTranscriptTests`). Whatever an update can't place (no changes known, an older page in front, a tool id
/// used twice, a nested item that came before its tool call) rebuilds everything; output the incremental rules can't
/// reproduce (malformed nesting) comes from `TranscriptBuilder` itself, rebuilt in full until a reset clears it.
@MainActor
public final class IncrementalTranscript {
    struct Counters: Equatable {
        /// Updates that rebuilt every row.
        var fullBuilds = 0
        /// Top-level rows built, over all updates.
        var rowsBuilt = 0
    }

    private static var lastGeneration = 0

    let markingForkPoints: Bool
    /// The live activity row ends a working turn's rows (#579); the agent surface passes true.
    let showingActivity: Bool
    private(set) var counters = Counters()

    private(set) var revision = -1
    private var sessionID: ObjectIdentifier?
    private var output = TranscriptRows()
    /// The conversation's state the output was built from.
    private var base = 0
    private var itemCount = 0
    private var streamingOffset: Int?
    private var limitTurn: (offset: Int, limit: AgentLimit)?
    private var isTurnActive = false
    /// The output's last rows come from `TranscriptBuilder.tail` (activity row, queue, exit row).
    private var tailCount = 0
    /// The output is `TranscriptBuilder`'s (malformed nesting): every update rebuilds in full.
    private var isFallback = false

    /// Every tool id in the conversation and the top-level item it shows under.
    private var toolOwner: [String: Int] = [:]
    /// The tool ids each assistant item holds, by offset, in block order.
    private var itemTools: [Int: [String]] = [:]
    /// The top-level item each item shows under (itself when top-level), by offset.
    private var itemOwner: [Int] = []
    /// Parent tool ids of top-level items whose tool call isn't in the conversation (yet).
    private var orphanParents = Set<String>()
    private var children: [String: [Int]] = [:]
    /// The newest notice naming each known tool call (#812, `TranscriptBuilder.Context.denials`).
    private var denials: [String: AgentNotice] = [:]
    /// Offsets of notices naming a tool call not in the conversation (yet): notice rows until the call lands.
    private var waitingDenials: [String: [Int]] = [:]
    /// Top-level items registering made dirty besides the registered one: a call that took waiting denials, and those
    /// notices (they lose their rows). Cleared by every `rebuild` and `dirtyTops`.
    private var registerDirty = Set<Int>()
    /// Top-level item offsets, ascending, and where each one's rows start in `output` and how many there are.
    private var topOffsets: [Int] = []
    private var entryStart: [Int] = []
    private var entryCount: [Int] = []
    /// Positions in `output` of prompt rows, of finished replies (a `.text` with `sentAt`: fork candidates), and of
    /// the rows marked forkable; ascending.
    private var prompts: [Int] = []
    private var replies: [Int] = []
    private var marked: [Int] = []

    public init(markingForkPoints: Bool = true, showingActivity: Bool = false) {
        self.markingForkPoints = markingForkPoints
        self.showingActivity = showingActivity
    }

    /// The session's transcript rows, updated from what changed since the last call. Another session than last time
    /// (a host reusing its view for another agent) rebuilds: revisions are per session.
    public func rows(for session: AgentSession, activity: AgentActivity, now: Date = .now) -> TranscriptRows {
        let changes = sessionID == ObjectIdentifier(session) ? session.conversationChanges(since: revision) : nil
        sessionID = ObjectIdentifier(session)
        return rows(from: session.conversation, revision: session.conversationRevision, changes: changes, activity: activity, now: now)
    }

    /// The rows of the subagent run by tool call `toolUseID` (its own transcript), from the last `rows` output; empty
    /// when the call isn't in the conversation.
    public func subagentRows(toolUseID: String) -> [TranscriptRow] {
        if isFallback { return TranscriptBuilder.children(of: toolUseID, in: Array(output)) ?? [] }
        guard let owner = toolOwner[toolUseID], let entry = entryIndex(ofTop: owner) else { return [] }
        return TranscriptBuilder.children(of: toolUseID, in: Array(output[entryStart[entry] ..< entryStart[entry] + entryCount[entry]])) ?? []
    }

    func rows(
        from conversation: Conversation, revision: Int, changes: ConversationChanges?, activity: AgentActivity, now: Date
    ) -> TranscriptRows {
        let signpost = Perf.transcript.beginInterval(Perf.Name.transcriptRows, id: Perf.transcript.makeSignpostID())
        defer { Perf.transcript.endInterval(Perf.Name.transcriptRows, signpost) }
        defer { self.revision = revision }
        if !isFallback, let changes, conversation.baseIndex == base, conversation.items.count >= itemCount,
           update(conversation, changes: changes, activity: activity, now: now) {
            return output
        }
        rebuild(conversation, activity: activity, now: now)
        return output
    }

    // MARK: Full build

    private func rebuild(_ conversation: Conversation, activity: AgentActivity, now: Date) {
        counters.fullBuilds += 1
        toolOwner = [:]
        itemTools = [:]
        itemOwner = []
        orphanParents = []
        children = [:]
        denials = [:]
        waitingDenials = [:]
        topOffsets = []
        base = conversation.baseIndex
        itemCount = conversation.items.count
        isTurnActive = activity.isTurnActive
        var placed = true
        for offset in conversation.items.indices where !register(offset, in: conversation.items) {
            placed = false
            break
        }
        registerDirty = []
        var rows = TranscriptRows()
        if placed {
            isFallback = false
            streamingOffset = TranscriptBuilder.streamingOffset(in: conversation, activity: activity)
            limitTurn = TranscriptBuilder.limitTurn(top: topOffsets.reversed(), items: conversation.items, activity: activity, now: now)
            let context = context(for: conversation)
            entryStart = []
            entryCount = []
            for top in topOffsets {
                let built = build(top, context)
                entryStart.append(rows.count)
                entryCount.append(built.count)
                rows.append(contentsOf: built)
            }
            indexKinds(of: rows, from: 0)
            marked = []
            if markingForkPoints { remarkSegments(in: &rows, from: 0) }
            let tail = TranscriptBuilder.tail(of: conversation, activity: activity, after: rows, showingActivity: showingActivity)
            tailCount = tail.count
            rows.append(contentsOf: tail)
        } else {
            isFallback = true
            let all = TranscriptBuilder.rows(
                from: conversation, activity: activity, now: now, markingForkPoints: markingForkPoints, showingActivity: showingActivity
            )
            counters.rowsBuilt += all.count
            rows.append(contentsOf: all)
        }
        rows.generation = Self.nextGeneration()
        rows.changes = nil
        output = rows
    }

    // MARK: Incremental update

    /// Rebuilds what `changes` touched; false when it can't be placed (then the caller rebuilds everything).
    private func update(_ conversation: Conversation, changes: ConversationChanges, activity: AgentActivity, now: Date) -> Bool {
        let oldEntries = topOffsets.count
        guard let dirty = dirtyTops(conversation, changes: changes, activity: activity, now: now) else { return false }
        let baseCount = output.count - tailCount
        let activityChanged = activity.isTurnActive != isTurnActive
        isTurnActive = activity.isTurnActive
        if dirty.isEmpty, !activityChanged,
           Array(output[baseCount...]) == TranscriptBuilder.tail(
               of: conversation, activity: activity, after: output[..<baseCount], showingActivity: showingActivity
           ) {
            return true
        }

        var rows = output
        rows.truncate(to: baseCount)
        let context = context(for: conversation)
        var built: [Int: [TranscriptRow]] = [:]
        for entry in dirty.compactMap({ entryIndex(ofTop: $0) }) { built[entry] = build(topOffsets[entry], context) }
        // The first entry whose rows can't stay in place (new, or a different count): it and everything after it are
        // laid out again; before it, rows are replaced one for one.
        // (Entries only grow: `oldEntries` is the first new one, or the end.) A row whose id changed (a block's kind
        // changed in place) can't be replaced one for one either: the table would keep the old id's index.
        var structural = oldEntries
        for (entry, entryRows) in built where entry < structural {
            let start = entryStart[entry]
            if entryRows.count != entryCount[entry] || entryRows.indices.contains(where: { entryRows[$0].id != rows[start + $0].id }) {
                structural = entry
            }
        }
        var changed = IndexSet()
        for (entry, entryRows) in built where entry < structural {
            for (index, row) in entryRows.enumerated() {
                rows[entryStart[entry] + index] = row
                changed.insert(entryStart[entry] + index)
            }
            reindexKinds(of: rows, in: entryStart[entry] ..< entryStart[entry] + entryRows.count)
        }
        let stablePrefix = structural < oldEntries ? entryStart[structural] : baseCount
        if structural < topOffsets.count { layOut(from: structural, at: stablePrefix, in: &rows, built: built) }
        if markingForkPoints {
            for position in changed { remarkSegment(containing: position, in: &rows, changed: &changed) }
            if structural < topOffsets.count { remarkSegments(in: &rows, from: max(0, stablePrefix - 1), changed: &changed) }
            if let last = rows.indices.last { remarkSegment(containing: last, in: &rows, changed: &changed) }
        }
        let tail = TranscriptBuilder.tail(of: conversation, activity: activity, after: rows, showingActivity: showingActivity)
        tailCount = tail.count
        rows.append(contentsOf: tail)
        rows.changes = TranscriptRowChanges(
            previous: output.generation, stablePrefix: stablePrefix, changed: changed.filteredIndexSet { $0 < stablePrefix }
        )
        rows.generation = Self.nextGeneration()
        output = rows
        return true
    }

    /// The top-level items whose rows `changes` (and the streaming row, the limit label) touched, with new items placed;
    /// nil when an item can't be placed.
    private func dirtyTops(_ conversation: Conversation, changes: ConversationChanges, activity: AgentActivity, now: Date) -> Set<Int>? {
        let items = conversation.items
        var dirty = Set<Int>()
        for absolute in changes.items {
            let offset = absolute - base
            guard offset >= 0, offset < itemCount else { continue }
            guard rescanTools(offset, in: items) else { return nil }
            dirty.insert(itemOwner[offset])
        }
        for offset in itemCount ..< items.count {
            guard register(offset, in: items) else { return nil }
            dirty.insert(itemOwner[offset])
        }
        itemCount = items.count
        dirty.formUnion(registerDirty)
        registerDirty = []
        for id in changes.toolIDs {
            if let owner = toolOwner[id] { dirty.insert(owner) }
        }
        let streaming = TranscriptBuilder.streamingOffset(in: conversation, activity: activity)
        if streaming != streamingOffset {
            for offset in [streamingOffset, streaming].compactMap(\.self) { dirty.insert(itemOwner[offset]) }
            streamingOffset = streaming
        }
        let limit = TranscriptBuilder.limitTurn(top: topOffsets.reversed(), items: items, activity: activity, now: now)
        if limit?.offset != limitTurn?.offset || limit?.limit != limitTurn?.limit {
            for offset in [limitTurn?.offset, limit?.offset].compactMap(\.self) { dirty.insert(offset) }
            limitTurn = limit
        }
        return dirty
    }

    /// Lays out the entries from `structural` on again from `start` (their counts changed, or they are new): rebuilt
    /// ones from `built`, the others carried over.
    private func layOut(from structural: Int, at start: Int, in rows: inout TranscriptRows, built: [Int: [TranscriptRow]]) {
        var laidOut: [TranscriptRow] = []
        var counts: [Int] = []
        for entry in structural ..< topOffsets.count {
            let entryRows = built[entry] ?? Array(rows[entryStart[entry] ..< entryStart[entry] + entryCount[entry]])
            counts.append(entryRows.count)
            laidOut.append(contentsOf: entryRows)
        }
        rows.truncate(to: start)
        entryStart.removeSubrange(structural...)
        entryCount.removeSubrange(structural...)
        var next = start
        for count in counts {
            entryStart.append(next)
            entryCount.append(count)
            next += count
        }
        rows.append(contentsOf: laidOut)
        dropKinds(from: start)
        indexKinds(of: rows, from: start)
    }

    // MARK: Items

    /// Places the item at `offset` (appended, in order): top-level or nested under its tool call, and its own tool
    /// calls. False for anything the incremental rules can't follow (a duplicate tool id, a tool call for an item
    /// already shown top-level).
    private func register(_ offset: Int, in items: [ConversationItem]) -> Bool {
        let owner: Int
        if let parent = TranscriptBuilder.parentToolUseID(of: items[offset]), let parentOwner = toolOwner[parent] {
            owner = parentOwner
            children[parent, default: []].append(offset)
        } else {
            owner = offset
            topOffsets.append(offset)
            if let parent = TranscriptBuilder.parentToolUseID(of: items[offset]) { orphanParents.insert(parent) }
        }
        itemOwner.append(owner)
        if case .notice(let notice) = items[offset], let id = notice.toolUseID {
            // A known call's row is rebuilt from the journal, which names the call.
            if toolOwner[id] != nil {
                denials[id] = notice
            } else {
                waitingDenials[id, default: []].append(offset)
            }
        }
        return addTools(TranscriptBuilder.toolIDs(in: items[offset]), of: offset, owner: owner, in: items)
    }

    /// An item edited in place (a streamed reply) may have gained tool calls; losing one can't be followed.
    private func rescanTools(_ offset: Int, in items: [ConversationItem]) -> Bool {
        let known = itemTools[offset] ?? []
        let current = TranscriptBuilder.toolIDs(in: items[offset])
        guard current.count >= known.count, Array(current.prefix(known.count)) == known else { return false }
        return addTools(Array(current.dropFirst(known.count)), of: offset, owner: itemOwner[offset], in: items)
    }

    /// A new call takes the newest notice that was waiting for it; those notices lose their rows.
    private func addTools(_ ids: [String], of offset: Int, owner: Int, in items: [ConversationItem]) -> Bool {
        for id in ids {
            guard toolOwner[id] == nil, !orphanParents.contains(id) else { return false }
            toolOwner[id] = owner
            itemTools[offset, default: []].append(id)
            if let waiting = waitingDenials.removeValue(forKey: id), let last = waiting.last,
               case .notice(let notice) = items[last] {
                denials[id] = notice
                registerDirty.formUnion(waiting.map { itemOwner[$0] })
                registerDirty.insert(owner)
            }
        }
        return true
    }

    private func context(for conversation: Conversation) -> TranscriptBuilder.Context {
        TranscriptBuilder.Context(
            items: conversation.items, results: conversation.toolResults, activity: conversation.toolActivity,
            children: children, streamingOffset: streamingOffset, base: conversation.baseIndex, limitTurn: limitTurn,
            denials: denials
        )
    }

    private func build(_ top: Int, _ context: TranscriptBuilder.Context) -> [TranscriptRow] {
        var visited = Set<String>()
        let rows = TranscriptBuilder.build(CollectionOfOne(top), context, visited: &visited)
        counters.rowsBuilt += rows.count
        return rows
    }

    private func entryIndex(ofTop offset: Int) -> Int? {
        let index = Self.lowerBound(of: offset, in: topOffsets)
        return index < topOffsets.count && topOffsets[index] == offset ? index : nil
    }

    // MARK: Fork points

    /// Re-marks every turn from the one holding `position` to the end.
    private func remarkSegments(in rows: inout TranscriptRows, from position: Int) {
        var changed = IndexSet()
        remarkSegments(in: &rows, from: position, changed: &changed)
    }

    private func remarkSegments(in rows: inout TranscriptRows, from position: Int, changed: inout IndexSet) {
        let baseCount = rows.count
        guard baseCount > 0 else { return }
        var start = position
        while start < baseCount {
            let end = remarkSegment(containing: start, in: &rows, changed: &changed)
            start = end + 1
        }
    }

    /// Marks the last finished reply of the turn holding `position` forkable, as `TranscriptBuilder.markingForkPoints`
    /// does: when a prompt follows it, or the turn isn't running. Returns the turn's last position (its closing prompt or
    /// the last row).
    @discardableResult
    private func remarkSegment(containing position: Int, in rows: inout TranscriptRows, changed: inout IndexSet) -> Int {
        // A turn = the rows after one prompt up to and including the next (the prompt is what closes it).
        let next = Self.lowerBound(of: position, in: prompts)
        let closing = next < prompts.count ? prompts[next] : nil
        let opening = next > 0 ? prompts[next - 1] : -1
        // `position` may be a prompt itself: it closes the turn before it.
        let end = closing ?? (rows.count - 1)
        let replyIndex = Self.lowerBound(of: end + 1, in: replies) - 1
        let reply = replyIndex >= 0 && replies[replyIndex] > opening ? replies[replyIndex] : nil
        let wanted = closing != nil || !isTurnActive ? reply : nil
        let first = Self.lowerBound(of: opening + 1, in: marked)
        let current = first < marked.count && marked[first] <= end ? marked[first] : nil
        guard current != wanted else { return end }
        if let current {
            setForkable(false, at: current, in: &rows)
            marked.remove(at: first)
            changed.insert(current)
        }
        if let wanted {
            setForkable(true, at: wanted, in: &rows)
            marked.insert(wanted, at: Self.lowerBound(of: wanted, in: marked))
            changed.insert(wanted)
        }
        return end
    }

    private func setForkable(_ forkable: Bool, at position: Int, in rows: inout TranscriptRows) {
        guard case let .text(id, text, isStreaming, sentAt, _) = rows[position] else { return }
        rows[position] = .text(id: id, text: text, isStreaming: isStreaming, sentAt: sentAt, forkable: forkable)
    }

    /// Notes prompt and finished-reply positions from `start` on (rows laid out there were unmarked or carried over).
    private func indexKinds(of rows: TranscriptRows, from start: Int) {
        if start == 0 {
            prompts = []
            replies = []
            marked = []
        }
        for position in start ..< rows.count { noteKind(of: rows[position], at: position, appending: true) }
    }

    /// Forgets the positions from `start` on.
    private func dropKinds(from start: Int) {
        prompts.removeSubrange(Self.lowerBound(of: start, in: prompts)...)
        replies.removeSubrange(Self.lowerBound(of: start, in: replies)...)
        marked.removeSubrange(Self.lowerBound(of: start, in: marked)...)
    }

    /// Rows replaced one for one: their kinds may have changed (a reply finished), never their places.
    private func reindexKinds(of rows: TranscriptRows, in range: Range<Int>) {
        for position in range {
            Self.remove(position, from: &prompts)
            Self.remove(position, from: &replies)
            // The rebuilt row isn't marked; a turn it is in gets re-marked.
            Self.remove(position, from: &marked)
            noteKind(of: rows[position], at: position, appending: false)
        }
    }

    private func noteKind(of row: TranscriptRow, at position: Int, appending: Bool) {
        switch row {
        case .prompt: Self.insert(position, into: &prompts, appending: appending)
        case .text(_, _, _, .some, let forkable):
            Self.insert(position, into: &replies, appending: appending)
            if forkable { Self.insert(position, into: &marked, appending: appending) }
        default: break
        }
    }

    // MARK: Helpers

    private static func nextGeneration() -> Int {
        lastGeneration += 1
        return lastGeneration
    }

    static func lowerBound(of value: Int, in sorted: [Int]) -> Int {
        var low = 0
        var high = sorted.count
        while low < high {
            let mid = (low + high) / 2
            if sorted[mid] < value { low = mid + 1 } else { high = mid }
        }
        return low
    }

    private static func insert(_ value: Int, into sorted: inout [Int], appending: Bool) {
        if appending, sorted.last.map({ $0 < value }) ?? true {
            sorted.append(value)
        } else {
            let index = lowerBound(of: value, in: sorted)
            if index == sorted.count || sorted[index] != value { sorted.insert(value, at: index) }
        }
    }

    private static func remove(_ value: Int, from sorted: inout [Int]) {
        let index = lowerBound(of: value, in: sorted)
        if index < sorted.count, sorted[index] == value { sorted.remove(at: index) }
    }
}
