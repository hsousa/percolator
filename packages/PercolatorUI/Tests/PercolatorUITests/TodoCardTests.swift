import Foundation
@testable import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #363: the task list is one card in the transcript: below the footer of the last turn that changed it, after every row
/// while that turn is the latest, dismissed by the prompt after all its tasks are done.
@MainActor @Suite(.timeLimit(.minutes(1))) struct TodoPlacementTests {
    typealias T = IncrementalTranscriptTests
    typealias Driver = T.Driver

    static func todoWrite(_ id: String, _ items: [(String, String)]) -> ContentBlock {
        .toolUse(ToolUse(id: id, name: "TodoWrite", input: .object([
            "todos": .array(items.map { .object(["content": .string($0.0), "activeForm": .string("Doing \($0.0)"), "status": .string($0.1)]) })
        ])))
    }

    static func item(_ content: String, _ status: TodoItem.Status) -> TodoItem {
        TodoItem(content: content, activeForm: "Doing \(content)", status: status)
    }

    static func write(_ driver: inout Driver, message: String, call: String, _ items: [(String, String)]) {
        driver.apply(T.start(message))
        driver.apply(T.final(message, [todoWrite(call, items)]))
    }

    @Test func aListShowsItsTasks() {
        var driver = Driver()
        driver.apply(T.user("u0"))
        Self.write(&driver, message: "m0", call: "w0", [("a", "in_progress"), ("b", "pending")])
        #expect(TodoState.placement(in: driver.conversation) == TodoPlacement(items: [Self.item("a", .inProgress), Self.item("b", .pending)]))
    }

    /// Open tasks stay however many prompts follow; a subagent's prompt is not the person's.
    @Test func openTasksStayAcrossPrompts() {
        var driver = Driver()
        driver.apply(T.user("u0"))
        Self.write(&driver, message: "m0", call: "w0", [("a", "in_progress")])
        driver.apply(T.turn())
        driver.apply(T.user("u1"))
        driver.apply(T.turn())
        driver.apply(T.user("u2"))
        #expect(TodoState.placement(in: driver.conversation)?.items == [Self.item("a", .inProgress)])
    }

    /// Every task done: the card stays (one line) until the person sends the next prompt; a subagent's doesn't count.
    @Test func allDoneStaysUntilTheNextPrompt() {
        var driver = Driver()
        driver.apply(T.user("u0"))
        Self.write(&driver, message: "m0", call: "w0", [("a", "completed"), ("b", "completed")])
        driver.apply(T.user("s0", parent: "agent"))
        driver.apply(T.turn())
        #expect(TodoState.placement(in: driver.conversation)?.items.count == 2)
        driver.apply(T.user("u1"))
        #expect(TodoState.placement(in: driver.conversation) == nil)
        // A new list after it shows again.
        Self.write(&driver, message: "m1", call: "w1", [("c", "pending")])
        #expect(TodoState.placement(in: driver.conversation)?.items == [Self.item("c", .pending)])
    }

    @Test func noTasksNoCard() {
        var driver = Driver()
        driver.apply(T.user("u0"))
        #expect(TodoState.placement(in: driver.conversation) == nil)
        Self.write(&driver, message: "m0", call: "w0", [])
        #expect(TodoState.placement(in: driver.conversation) == nil)
    }

    @Test func theIncrementalPlacementMatchesTheFullScanAtEveryStep() {
        var driver = Driver()
        let todos = IncrementalTodos()
        func step(_ events: AgentEvent..., sourceLocation: SourceLocation = #_sourceLocation) {
            for event in events { driver.apply(event) }
            driver.publish()
            let placement = todos.placement(from: driver.conversation, revision: driver.journal.revision,
                                            changes: driver.journal.changes(since: todos.revision))
            #expect(placement == TodoState.placement(in: driver.conversation), sourceLocation: sourceLocation)
        }
        step(T.user("u0"))
        step(T.start("m0"), T.block("m0", 0, Self.todoWrite("w0", [("a", "in_progress"), ("b", "pending")])))
        step(T.result("w0"), T.turn())
        step(T.user("s0", parent: "nobody"))
        step(T.user("u1"))
        step(T.start("m1"), T.block("m1", 0, .text("")), T.delta("m1", 0, "hello"))
        step(T.turn(), T.user("u2"))
        step(T.start("m2"), T.block("m2", 0, Self.todoWrite("w1", [("a", "completed"), ("b", "completed")])))
        step(T.turn())
        step(T.user("u3"))
        step(T.start("m3"), T.block("m3", 0, .text("")), T.delta("m3", 0, "bye"))
        step(T.start("m4"), T.block("m4", 0, Self.todoWrite("w2", [("c", "pending")])))
        step(.conversationCleared)
    }

    /// A streamed chunk after the card's prompt reads only the new items: no full scan.
    @Test func aStreamedChunkScansNothing() {
        var driver = Driver()
        let todos = IncrementalTodos()
        func build() -> TodoPlacement? {
            todos.placement(from: driver.conversation, revision: driver.journal.revision, changes: driver.journal.changes(since: todos.revision))
        }
        driver.apply(T.user("u0"))
        Self.write(&driver, message: "m0", call: "w0", [("a", "in_progress")])
        driver.apply(T.turn())
        driver.apply(T.user("u1"))
        driver.apply(T.start("m1"))
        driver.apply(T.block("m1", 0, .text("")))
        driver.publish()
        #expect(build()?.items.count == 1)
        let scans = todos.scans
        for _ in 0 ..< 20 {
            driver.apply(T.delta("m1", 0, "x"))
            driver.publish()
            #expect(build()?.items.count == 1)
        }
        #expect(todos.scans == scans)
    }
}

/// #363: the card goes into `IncrementalTranscript`'s output with a change hint the table can still patch from.
@MainActor @Suite(.timeLimit(.minutes(1))) struct TodoCardInsertionTests {
    typealias T = IncrementalTranscriptTests
    typealias Driver = T.Driver

    static let items = [TodoPlacementTests.item("a", .inProgress)]
    static func prompt(_ id: String) -> TranscriptRow { .prompt(UserMessage(id: id, text: id, parentToolUseID: nil)) }
    static func reply(_ id: String) -> TranscriptRow { .text(id: id, text: id, isStreaming: false) }
    static let footer = TranscriptRow.turn(id: "t", TurnResult(isError: false, subtype: "success", text: nil, durationMs: 60_000, costUSD: nil))

    /// Always the last row: below the activity line, queued prompts and the exit row; live while a turn runs.
    @Test func theCardIsTheLastRow() {
        let activity = TranscriptRow.activity(TurnActivity(status: .working, startedAt: nil))
        let queued = TranscriptRow.queued(QueuedPrompt(id: "q", text: "q", queuedAt: .distantPast), paused: false)
        let rows = [Self.prompt("u0"), Self.reply("r0"), activity, queued]
        let placement = TodoPlacement(items: Self.items)
        #expect(TodoCardInsertion.rows(rows, placement: placement, isTurnActive: true) == rows + [.todos(TodoCard(items: Self.items, isLive: true))])
        #expect(TodoCardInsertion.rows(rows, placement: placement, isTurnActive: false) == rows + [.todos(TodoCard(items: Self.items, isLive: false))])
        #expect(TodoCardInsertion.rows(rows, placement: nil, isTurnActive: false) == rows)
    }

    static func base(_ rows: [TranscriptRow], generation: Int, changes: TranscriptRowChanges?) -> TranscriptRows {
        var base = TranscriptRows(rows)
        base.generation = generation
        base.changes = changes
        return base
    }

    /// The same base again (a body re-run for something else: tasks, pending requests) is the same output: the table
    /// sees its generation and compares nothing.
    @Test func theSameBaseIsTheSameOutput() {
        let insertion = TodoCardInsertion()
        let base = Self.base([Self.prompt("u0"), Self.reply("r0")], generation: 9_000_001, changes: nil)
        let placement = TodoPlacement(items: Self.items)
        let first = insertion.rows(base, placement: placement, isTurnActive: true)
        let again = insertion.rows(base, placement: placement, isTurnActive: true)
        #expect(again.generation == first.generation)
        #expect(Array(again) == Array(first))
        // The card changing over the same base is a new output.
        let other = insertion.rows(base, placement: placement, isTurnActive: false)
        #expect(other.generation != first.generation)
    }

    /// Scripted session: the output equals the reference, and the table's patch from its hint makes the same list as
    /// comparing every item, as the card appears, changes, moves, freezes and goes.
    @Test func theChangeHintHoldsAsTheCardChanges() {
        var driver = Driver()
        let transcript = IncrementalTranscript(showingActivity: true)
        let todos = IncrementalTodos()
        let insertion = TodoCardInsertion()
        var previous: TranscriptRows?
        var patched = 0
        func step(_ events: AgentEvent..., running: Bool = true, sourceLocation: SourceLocation = #_sourceLocation) {
            driver.activity = AgentActivity(isTurnActive: running)
            for event in events { driver.apply(event) }
            driver.publish()
            let placement = todos.placement(from: driver.conversation, revision: driver.journal.revision,
                                            changes: driver.journal.changes(since: todos.revision))
            let rows = insertion.rows(driver.build(transcript), placement: placement, isTurnActive: running)
            let reference = TodoCardInsertion.rows(
                driver.reference(showingActivity: true), placement: TodoState.placement(in: driver.conversation), isTurnActive: running
            )
            #expect(Array(rows) == reference, sourceLocation: sourceLocation)
            if let previous, let changes = rows.changes, changes.previous == previous.generation {
                #expect(changes.stablePrefix <= min(rows.count, previous.count), sourceLocation: sourceLocation)
                for index in 0 ..< min(changes.stablePrefix, rows.count, previous.count) {
                    #expect(rows[index].id == previous[index].id, sourceLocation: sourceLocation)
                    if rows[index] != previous[index] {
                        #expect(changes.changed.contains(index), "row \(index) changed unflagged", sourceLocation: sourceLocation)
                    }
                }
                if changes.stablePrefix > 0 {
                    let old = TranscriptItem.items(rows: previous, showsLoadEarlier: false)
                    let new = TranscriptItem.items(rows: rows, showsLoadEarlier: false)
                    let index = Dictionary(old.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
                    let patch = TranscriptItemDiff.following(old, rows: rows, leading: 0) { index[$0] }
                    #expect(patch?.applied(to: old) == new, sourceLocation: sourceLocation)
                    if patch != nil { patched += 1 }
                }
            }
            previous = rows
        }
        let w = TodoPlacementTests.todoWrite
        step(T.user("u0"))
        step(T.start("m0"), T.block("m0", 0, .text("")), T.delta("m0", 0, "plan"))
        step(T.start("m1"), T.block("m1", 0, w("w0", [("a", "in_progress"), ("b", "pending")])))
        step(T.start("m2"), T.block("m2", 0, .text("")))
        step(T.delta("m2", 0, "working"))
        step(T.delta("m2", 0, " more"))
        step(T.start("m3"), T.block("m3", 0, w("w1", [("a", "completed"), ("b", "in_progress")])))
        step(T.turn(), running: false)
        step(T.user("u1"))
        step(T.start("m4"), T.block("m4", 0, .text("")), T.delta("m4", 0, "chat"))
        step(T.delta("m4", 0, " on"))
        step(T.turn(), running: false)
        step(T.user("u2"))
        step(T.start("m5"), T.block("m5", 0, w("w2", [("a", "completed"), ("b", "completed")])))
        step(T.turn(), running: false)
        step(T.user("u3"))
        step(T.start("m6"), T.block("m6", 0, .text("")), T.delta("m6", 0, "bye"))
        step(.conversationCleared, running: false)
        // Streamed chunks around the card patch, not diff everything.
        #expect(patched >= 6)
    }
}

/// #363: the card's drawn layout: a toggled header over one line per task in a bordered card.
@MainActor @Suite(.timeLimit(.minutes(1))) struct TodoCardLayoutTests {
    static let context = TranscriptLayoutContext(width: 700, bodySize: TranscriptType.designBodySize, linkingFiles: false)
    typealias L = StatusRowLayoutTests

    static func layout(_ card: TodoCard) -> RowLayout {
        TranscriptLayoutBuilder.layout(.todos(card), version: 1, context: context, pieces: TranscriptPieceCache())
    }

    static func spinners(_ row: RowLayout) -> Int {
        row.pieces.flatMap(\.layout.decorations).count { if case .spinner = $0 { true } else { false } }
    }

    static let open = [
        TodoPlacementTests.item("Read the issue", .completed),
        TodoPlacementTests.item("Write the test", .inProgress),
        TodoPlacementTests.item("Implement", .pending),
    ]

    @Test func aLiveCardShowsEveryTaskWithItsStatus() throws {
        let row = Self.layout(TodoCard(items: Self.open, isLive: true))
        #expect(row.id == "todo-card")
        #expect(L.texts(row) == ["1 of 3 tasks done", "Read the issue", "Doing Write the test", "Implement"])
        #expect(Self.spinners(row) == 1)
        #expect(L.symbols(row).map(\.name) == ["checklist", "checkmark.circle.fill", "circle.dashed"])
        // Open by default; the header collapses it to the header line.
        #expect(row.expansionKeys.map(\.key) == ["todo-card"])
        #expect(row.expansionKeys.map(\.default) == [true])
        let collapsed = row.height(["todo-card": false])
        #expect(collapsed < row.height([:]))
        #expect(row.height([:]) == row.height)
        // An Outlined card behind it all (#1441), its header on the band.
        let card = TranscriptStyle.current.card
        #expect(row.backdrops.contains {
            $0.kind == .border(.label(opacity: card.hairlineOpacity)) && $0.radius == Double(card.cornerRadius)
        })
        #expect(row.backdrops.contains { $0.kind == .fill(.label(opacity: card.bandOpacity)) && $0.clip != nil })
        let header = try #require(row.regions.first)
        #expect(header.id == "todo-card")
        #expect(header.kind == .toggle)
        #expect(header.key == "todo-card")
        #expect(row.regions.dropFirst().map(\.id) == ["todo-row-0", "todo-row-1", "todo-row-2"])
        #expect(row.regions.dropFirst().map(\.text) == ["Done: Read the issue", "In progress: Doing Write the test", "Pending: Implement"])
    }

    /// A finished turn's card: nothing spins; the task that was in progress draws a still half circle.
    @Test func aStillCardNeverSpins() {
        let row = Self.layout(TodoCard(items: Self.open, isLive: false))
        #expect(Self.spinners(row) == 0)
        #expect(L.symbols(row).map(\.name) == ["checklist", "checkmark.circle.fill", "circle.lefthalf.filled", "circle.dashed"])
    }

    /// All done: one line by default, under its own key (the open list's toggle doesn't carry over).
    @Test func allDoneCollapsesToOneLine() {
        let done = Self.open.map { TodoItem(content: $0.content, activeForm: $0.activeForm, status: .completed) }
        let card = TodoCard(items: done, isLive: true)
        let row = Self.layout(card)
        #expect(row.id == "todo-card")
        #expect(L.texts(row).first == "3 of 3 tasks done")
        #expect(L.symbols(row).first?.name == "checkmark.circle.fill")
        #expect(row.expansionKeys.map(\.key) == ["todo-card#done"])
        #expect(row.expansionKeys.map(\.default) == [false])
        #expect(row.height([:]) < row.height)
        #expect(row.height(["todo-card#done": true]) == row.height)
        // A toggle of the done key re-heights the card's row.
        #expect(TranscriptRowState.owner(ofKey: TodoCard.doneKey) == TodoCard.rowID)
        #expect(card.expansionKey == TodoCard.doneKey)
    }

    /// Short tasks: the card hugs them (its minimum), never the column; long ones widen it to its maximum and wrap.
    @Test func theCardHugsItsTasks() throws {
        func box(_ items: [TodoItem]) throws -> CGRect {
            try #require(Self.layout(TodoCard(items: items, isLive: false)).backdrops.first).rect
        }
        let short = try box([TodoPlacementTests.item("Fix it", .pending)])
        #expect(abs(short.width - TranscriptStyle.mac.card.minWidth) < 0.5)
        let long = try box([TodoPlacementTests.item(String(repeating: "word ", count: 80), .pending)])
        #expect(abs(long.width - TranscriptStyle.mac.card.maxWidth) < 0.5, "\(long.width - TranscriptStyle.mac.card.maxWidth)")
        let middle = try box([TodoPlacementTests.item(String(repeating: "word ", count: 9), .pending)])
        #expect(middle.width > TranscriptStyle.mac.card.minWidth && middle.width < TranscriptStyle.mac.card.maxWidth)
        // A narrow column caps it.
        var narrow = Self.context
        narrow.width = 200
        let capped = TranscriptLayoutBuilder.layout(.todos(TodoCard(items: Self.open, isLive: false)), version: 1, context: narrow,
                                                    pieces: TranscriptPieceCache())
        #expect(abs((capped.backdrops.first?.rect.width ?? 0) - 200) < 0.5)
    }

    /// Long task text wraps (never truncated): the row grows.
    @Test func longTasksWrap() {
        let long = [TodoPlacementTests.item(String(repeating: "word ", count: 80), .pending)]
        let short = [TodoPlacementTests.item("word", .pending)]
        #expect(Self.layout(TodoCard(items: long, isLive: false)).height > Self.layout(TodoCard(items: short, isLive: false)).height + 20)
    }

    /// A task's status or the card going still is a new version: the table lays the row out again.
    @Test func everyCardChangeIsANewVersion() {
        let live = TranscriptItem.row(.todos(TodoCard(items: Self.open, isLive: true)))
        let still = TranscriptItem.row(.todos(TodoCard(items: Self.open, isLive: false)))
        var items = Self.open
        items[2].status = .inProgress
        let moved = TranscriptItem.row(.todos(TodoCard(items: items, isLive: true)))
        #expect(Set([live.contentVersion, still.contentVersion, moved.contentVersion]).count == 3)
        #expect(live.contentVersion == TranscriptItem.row(.todos(TodoCard(items: Self.open, isLive: true))).contentVersion)
    }

    /// The card is neither new output for the Latest pill nor a reply the follow stops at.
    @Test func theCardIsNotNewOutput() {
        let card = TranscriptRow.todos(TodoCard(items: Self.open, isLive: true))
        #expect(!JumpPillState.counts(card))
        let items = TranscriptItem.items(rows: [TodoCardInsertionTests.reply("r0"), card], showsLoadEarlier: false)
        #expect(TranscriptScroller.newestReplyIndex(in: items) == 0)
    }
}

/// #1338: the card has no vertical insets: the host spaces it (`TranscriptGap`).
extension TodoCardLayoutTests {
    @Test func theCardStartsAtZeroAndEndsAtItsBottom() throws {
        let row = Self.layout(TodoCard(items: Self.open, isLive: true))
        let box = try #require(row.backdrops.first { if case .border = $0.kind { true } else { false } })
        #expect(box.rect.minY == 0 && abs(box.rect.maxY - row.height) < 0.001)
        let header = try #require(row.regions.first)
        #expect(header.rect.minY == 0)
    }
}
