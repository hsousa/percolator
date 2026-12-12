import Foundation
import PercolatorClient
import PercolatorProtocol

/// `TranscriptBuilder.rows` kept up to date from `AgentSession.conversationChanges(since:)` (#628): a streamed chunk
/// rebuilds only the top-level item it lands in (with what is nested under it, and the run of tool calls it is in when
/// grouping), not the whole transcript, and the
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
    /// Runs of tool calls become `.toolGroup` rows (#580); a run crossing top-level items makes them one entry.
    let groupingToolCalls: Bool
    private(set) var counters = Counters()

    private(set) var revision = -1
    private var sessionID: ObjectIdentifier?
    private var output = TranscriptRows()
    /// The conversation's state the output was built from.
    private var base = 0
    private var itemCount = 0
    private var streamingOffset: Int?
    private var limitTurn: Int?
    private var isTurnActive = false
    private var endedTurnsOffset = 0
    /// The output's last rows come from `TranscriptBuilder.tail` (activity row, queue, exit row).
    private var tailCount = 0
    /// The last body row as built, while the output shows it as the live slot (`TranscriptBuilder.liveRow`): put back
    /// before an update, which replaces and compares rows as built.
    private var unmarked: TranscriptRow?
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
    /// Top-level item offsets, ascending.
    private var topOffsets: [Int] = []
    /// Entries = the units rebuilt, in order: consecutive top-level items (`topOffsets` indices from `entryFirst` to the
    /// next entry's), where each one's rows start in `output`, how many there are, and the ends of its rows before
    /// grouping. One item each, except where a run of tool calls crosses items (#580): invariant, no entry ends with a
    /// call (`TranscriptBuilder.joinsRun`) while the next starts with one or has no rows. Rebuilt entries are
    /// repartitioned by one rule (`entries(of:from:)`, `rebuildWindows`): they merge and split, so an entry is one run
    /// at most, never a whole turn.
    private var entryFirst: [Int] = []
    private var entryStart: [Int] = []
    private var entryCount: [Int] = []
    private var entryEdge: [Edge] = []
    /// Positions in `output` of prompt rows, of finished replies (a `.text` with `sentAt`: fork candidates), and of
    /// the rows marked forkable; ascending.
    private var prompts: [Int] = []
    private var replies: [Int] = []
    private var marked: [Int] = []

    /// An entry's rows before grouping: whether the first and last join a run, and whether there are none.
    private struct Edge {
        var starts = false
        var ends = false
        var empty = true
        /// Ends in a thought: a reply after it takes the thought out of its run (#1293, `TranscriptBuilder.grouping`).
        var endsInThought = false
        /// Starts with reply text.
        var startsReply = false

        init() {}

        init(_ rows: [TranscriptRow]) {
            starts = rows.first.map(TranscriptBuilder.joinsRun) ?? false
            ends = rows.last.map(TranscriptBuilder.joinsRun) ?? false
            empty = rows.isEmpty
            if case .thinking? = rows.last { endsInThought = true }
            if case .text? = rows.first { startsReply = true }
        }
    }

    public init(markingForkPoints: Bool = true, showingActivity: Bool = false, groupingToolCalls: Bool = false) {
        self.markingForkPoints = markingForkPoints
        self.showingActivity = showingActivity
        self.groupingToolCalls = groupingToolCalls
    }

    /// The session's transcript rows, updated from what changed since the last call. Another session than last time
    /// (a host reusing its view for another agent) rebuilds: revisions are per session.
    public func rows(
        for session: AgentSession, activity: AgentActivity, now: Date = .now
    ) -> TranscriptRows {
        let changes = sessionID == ObjectIdentifier(session) ? session.conversationChanges(since: revision) : nil
        sessionID = ObjectIdentifier(session)
        return rows(
            from: session.conversation, revision: session.conversationRevision, changes: changes, activity: activity, now: now,
            sending: session.sending)
    }

    /// The prompt being sent, for the tail.
    private var sending: UserMessage?

    /// The rows of the subagent run by tool call `toolUseID` (its own transcript), from the last `rows` output; empty
    /// when the call isn't in the conversation.
    public func subagentRows(toolUseID: String) -> [TranscriptRow] {
        if isFallback { return TranscriptBuilder.children(of: toolUseID, in: Array(output)) ?? [] }
        guard let owner = toolOwner[toolUseID], let entry = entryIndex(ofTop: owner) else { return [] }
        return TranscriptBuilder.children(of: toolUseID, in: Array(output[entryStart[entry] ..< entryStart[entry] + entryCount[entry]])) ?? []
    }

    func rows(
        from conversation: Conversation, revision: Int, changes: ConversationChanges?, activity: AgentActivity, now: Date,
        sending: UserMessage? = nil
    ) -> TranscriptRows {
        self.sending = sending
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

    private func tail(
        of conversation: Conversation, activity: AgentActivity, after body: some RandomAccessCollection<TranscriptRow>, now: Date
    ) -> [TranscriptRow] {
        TranscriptBuilder.tail(
            of: conversation, activity: activity, after: body, showingActivity: showingActivity, sending: sending)
    }

    private func liveRow(_ row: TranscriptRow?, of conversation: Conversation, activity: AgentActivity) -> TranscriptRow? {
        guard showingActivity, groupingToolCalls else { return nil }
        return TranscriptBuilder.liveRow(row, of: conversation, activity: activity)
    }

    /// Shows the body's last row as the live slot when it is one; whether it did.
    @discardableResult
    private func markLiveSlot(in rows: inout TranscriptRows, of conversation: Conversation, activity: AgentActivity) -> Bool {
        guard let live = liveRow(rows.last, of: conversation, activity: activity) else { return false }
        unmarked = rows[rows.count - 1]
        rows[rows.count - 1] = live
        return true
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
        unmarked = nil
        var rows = TranscriptRows()
        if placed {
            isFallback = false
            streamingOffset = TranscriptBuilder.streamingOffset(in: conversation, activity: activity)
            limitTurn = TranscriptBuilder.limitTurn(top: topOffsets.reversed(), items: conversation.items, activity: activity, now: now)
            endedTurnsOffset = TranscriptBuilder.endedTurnsOffset(top: topOffsets.reversed(), items: conversation.items, activity: activity)
            let context = context(for: conversation)
            entryFirst = []
            entryStart = []
            entryCount = []
            entryEdge = []
            for entry in entries(of: topOffsets.indices.map { build(topOffsets[$0], context) }, from: 0) {
                entryFirst.append(entry.first)
                entryStart.append(rows.count)
                entryCount.append(entry.rows.count)
                entryEdge.append(entry.edge)
                rows.append(contentsOf: entry.rows)
            }
            indexKinds(of: rows, from: 0)
            marked = []
            if markingForkPoints { remarkSegments(in: &rows, from: 0) }
            markLiveSlot(in: &rows, of: conversation, activity: activity)
            let tail = tail(of: conversation, activity: activity, after: rows, now: now)
            tailCount = tail.count
            rows.append(contentsOf: tail)
        } else {
            isFallback = true
            let all = TranscriptBuilder.rows(
                from: conversation, activity: activity, now: now, markingForkPoints: markingForkPoints, showingActivity: showingActivity,
                groupingToolCalls: groupingToolCalls, sending: sending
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
        let oldTops = topOffsets.count
        guard let dirty = dirtyTops(conversation, changes: changes, activity: activity, now: now) else { return false }
        let baseCount = output.count - tailCount
        // Each new top-level item starts an entry (rebuilt with its neighbours below when it continues a run); entries
        // before them keep their places.
        let firstNew = entryFirst.count
        for index in oldTops ..< topOffsets.count {
            entryFirst.append(index)
            entryStart.append(baseCount)
            entryCount.append(0)
            entryEdge.append(Edge())
        }
        let activityChanged = activity.isTurnActive != isTurnActive
        isTurnActive = activity.isTurnActive
        let drawn = baseCount > 0 ? output[baseCount - 1] : nil
        let asBuilt = unmarked ?? drawn
        if dirty.isEmpty, !activityChanged, (liveRow(asBuilt, of: conversation, activity: activity) ?? asBuilt) == drawn,
           Array(output[baseCount...]) == tail(of: conversation, activity: activity, after: output[..<baseCount], now: now) {
            return true
        }

        var rows = output
        rows.truncate(to: baseCount)
        var changed = IndexSet()
        if let unmarked {
            rows[baseCount - 1] = unmarked
            changed.insert(baseCount - 1)
            self.unmarked = nil
        }
        let context = context(for: conversation)
        // Rows rebuilt for entries laid out again, by their first item's `topOffsets` index (indices move as windows
        // change their entry counts; a first item doesn't).
        var built: [Int: [TranscriptRow]] = [:]
        var inPlace: [(entry: Int, first: Int, rows: [TranscriptRow])] = []
        // The first entry whose rows can't stay in place (new, repartitioned, a different count): it and everything
        // after it are laid out again; before it, rows are replaced one for one. A row whose id changed (a block's kind
        // changed in place, a call joining a group) can't be replaced one for one either: the table would keep the old
        // id's index. (`firstNew` is the first new entry, or the end.)
        var relayout = Int.max
        var relayoutStart = baseCount
        // Highest first: a window's entries only move the ones after it.
        for window in rebuildWindows(Set(dirty.compactMap { entryIndex(ofTop: $0) }), context).reversed() {
            let old = window.range
            if old.count == 1, window.entries.count == 1, old.lowerBound < firstNew {
                let entry = old.lowerBound
                let newRows = window.entries[0].rows
                let start = entryStart[entry]
                if newRows.count == entryCount[entry], newRows.indices.allSatisfy({ newRows[$0].id == rows[start + $0].id }) {
                    entryEdge[entry] = window.entries[0].edge
                    inPlace.append((entry, entryFirst[entry], newRows))
                    continue
                }
            }
            relayout = old.lowerBound
            relayoutStart = entryStart[old.lowerBound]
            entryFirst.replaceSubrange(old, with: window.entries.map(\.first))
            entryStart.replaceSubrange(old, with: repeatElement(baseCount, count: window.entries.count))
            entryCount.replaceSubrange(old, with: repeatElement(0, count: window.entries.count))
            entryEdge.replaceSubrange(old, with: window.entries.map(\.edge))
            for entry in window.entries { built[entry.first] = entry.rows }
        }
        // Entries below `relayout` kept their indices: `firstNew` too when it is lower.
        let structural = min(relayout, firstNew)
        for (entry, first, entryRows) in inPlace {
            guard entry < structural else {
                // Laid out again (and maybe moved): from `built`, by its first item.
                built[first] = entryRows
                continue
            }
            for (index, row) in entryRows.enumerated() {
                rows[entryStart[entry] + index] = row
                changed.insert(entryStart[entry] + index)
            }
            reindexKinds(of: rows, in: entryStart[entry] ..< entryStart[entry] + entryRows.count)
        }
        let stablePrefix = structural == relayout ? relayoutStart : baseCount
        if structural < entryFirst.count { layOut(from: structural, at: stablePrefix, in: &rows, built: built) }
        if markingForkPoints {
            for position in changed { remarkSegment(containing: position, in: &rows, changed: &changed) }
            if structural < entryFirst.count { remarkSegments(in: &rows, from: max(0, stablePrefix - 1), changed: &changed) }
            if let last = rows.indices.last { remarkSegment(containing: last, in: &rows, changed: &changed) }
        }
        if markLiveSlot(in: &rows, of: conversation, activity: activity) { changed.insert(rows.count - 1) }
        let tail = tail(of: conversation, activity: activity, after: rows, now: now)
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
            // A reply's `sentAt` is its turn's footer time (`TranscriptBuilder.lastReplyTime`): the footer follows it.
            if case .assistant(let message) = items[offset], message.parentToolUseID == nil {
                for next in offset + 1 ..< itemCount {
                    if case .user(let user) = items[next], user.parentToolUseID == nil { break }
                    if case .turnResult = items[next] { dirty.insert(itemOwner[next]); break }
                }
            }
        }
        for offset in itemCount ..< items.count {
            guard register(offset, in: items) else { return nil }
            dirty.insert(itemOwner[offset])
            // A failed turn's end may hide the reply before it (`TranscriptBuilder.hidesErrorReply`).
            if case .turnResult = items[offset], offset > 0, TranscriptBuilder.hidesErrorReply(at: offset - 1, in: items) {
                dirty.insert(itemOwner[offset - 1])
            }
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
        if limit != limitTurn {
            for offset in [limitTurn, limit].compactMap(\.self) { dirty.insert(offset) }
            limitTurn = limit
        }
        let ended = TranscriptBuilder.endedTurnsOffset(top: topOffsets.reversed(), items: items, activity: activity)
        if ended != endedTurnsOffset {
            // The calls without a result that the boundary passed over start or stop being abandoned.
            for offset in min(ended, endedTurnsOffset) ..< max(ended, endedTurnsOffset)
            where itemTools[offset]?.contains(where: { conversation.toolResults[$0] == nil }) == true {
                dirty.insert(itemOwner[offset])
            }
            endedTurnsOffset = ended
        }
        return dirty
    }

    /// Lays out the entries from `structural` on again from `start` (their counts changed, or they are new): rebuilt
    /// ones from `built` (by first item), the others carried over.
    private func layOut(from structural: Int, at start: Int, in rows: inout TranscriptRows, built: [Int: [TranscriptRow]]) {
        var laidOut: [TranscriptRow] = []
        var counts: [Int] = []
        for entry in structural ..< entryFirst.count {
            let entryRows = built[entryFirst[entry]] ?? Array(rows[entryStart[entry] ..< entryStart[entry] + entryCount[entry]])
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
            denials: denials, groupsToolCalls: groupingToolCalls, endedTurnsOffset: endedTurnsOffset
        )
    }

    /// An entry as (re)built: its first item (`topOffsets` index), rows, edge.
    private struct Built {
        let first: Int
        let rows: [TranscriptRow]
        let edge: Edge
    }

    /// Entries (see `entryFirst`) rebuilt together: `range` of the old ones, `entries` replacing them.
    private struct Window {
        var range: ClosedRange<Int>
        var entries: [Built]
    }

    /// A run of calls crosses from an entry with `left` edge into the one after it with `right`, or a reply right after
    /// the run's last thought takes it out (#1293): the run's rows depend on what follows.
    private static func joins(_ left: Edge, _ right: Edge) -> Bool {
        left.ends && (right.starts || right.empty || (left.endsInThought && right.startsReply))
    }

    /// Consecutive items' rows (`flats`, the first being item `first`) as entries: an item joins the entry before it when
    /// a run of calls crosses into it (`joins`); grouped. The one rule for full builds and windows.
    private func entries(of flats: [[TranscriptRow]], from first: Int) -> [Built] {
        var built: [Built] = []
        var flat: [TranscriptRow] = []
        var start = 0
        func close() {
            built.append(Built(first: first + start, rows: groupingToolCalls ? TranscriptBuilder.grouping(flat) : flat, edge: Edge(flat)))
        }
        for (index, rows) in flats.enumerated() {
            if index > 0, !(groupingToolCalls && Self.joins(Edge(flat), Edge(rows))) {
                close()
                flat = []
                start = index
            }
            flat.append(contentsOf: rows)
        }
        if !flats.isEmpty { close() }
        return built
    }

    /// The `dirty` entries rebuilt in windows: adjacent ones together, each window widened to a neighbour a run of calls
    /// now crosses into or out of (so no window boundary breaks the `entryFirst` invariant), its items repartitioned
    /// (entries split as well as merge). An item is built once per update.
    private func rebuildWindows(_ dirty: Set<Int>, _ context: TranscriptBuilder.Context) -> [Window] {
        var cache: [Int: [TranscriptRow]] = [:]
        func flat(_ index: Int) -> [TranscriptRow] {
            if let rows = cache[index] { return rows }
            let rows = build(topOffsets[index], context)
            cache[index] = rows
            return rows
        }
        var spans: [ClosedRange<Int>] = []
        for entry in dirty.sorted() {
            if let last = spans.last, last.upperBound + 1 == entry {
                spans[spans.count - 1] = last.lowerBound ... entry
            } else {
                spans.append(entry ... entry)
            }
        }
        var windows: [Window] = []
        var next = 0
        while next < spans.count {
            var range = spans[next]
            next += 1
            while true {
                let end = range.upperBound + 1 < entryFirst.count ? entryFirst[range.upperBound + 1] : topOffsets.count
                let items = entryFirst[range.lowerBound] ..< end
                let entries = entries(of: items.map(flat), from: items.lowerBound)
                // A neighbour that is dirty too has a stale edge: take it in.
                if next < spans.count, spans[next].lowerBound == range.upperBound + 1 {
                    range = range.lowerBound ... spans[next].upperBound
                    next += 1
                } else if groupingToolCalls, range.lowerBound > 0, let first = entries.first,
                          Self.joins(entryEdge[range.lowerBound - 1], first.edge) {
                    range = range.lowerBound - 1 ... range.upperBound
                } else if groupingToolCalls, range.upperBound + 1 < entryFirst.count, let last = entries.last,
                          Self.joins(last.edge, entryEdge[range.upperBound + 1]) {
                    range = range.lowerBound ... range.upperBound + 1
                } else {
                    windows.append(Window(range: range, entries: entries))
                    break
                }
            }
        }
        return windows
    }

    private func build(_ top: Int, _ context: TranscriptBuilder.Context) -> [TranscriptRow] {
        var visited = Set<String>()
        let rows = TranscriptBuilder.build(CollectionOfOne(top), context, visited: &visited)
        counters.rowsBuilt += rows.count
        return rows
    }

    /// The entry holding top-level item `offset`.
    private func entryIndex(ofTop offset: Int) -> Int? {
        let index = Self.lowerBound(of: offset, in: topOffsets)
        guard index < topOffsets.count, topOffsets[index] == offset else { return nil }
        return Self.lowerBound(of: index + 1, in: entryFirst) - 1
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

    /// A generation no output had yet (`TodoCardInsertion` hands out outputs of its own too).
    static func nextGeneration() -> Int {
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
