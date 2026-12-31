import Foundation
@testable import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// `IncrementalTranscript` (#628): every output equals `TranscriptBuilder.rows` for the same input, its change hint
/// holds, and a streamed chunk costs the same however long the transcript is.
@MainActor @Suite(.timeLimit(.minutes(1))) struct IncrementalTranscriptTests {
    /// A conversation folded from events the way `AgentSession` does, with its journal.
    @MainActor struct Driver {
        var conversation = Conversation()
        var journal = ConversationJournal()
        var activity = AgentActivity()
        var now = Date(timeIntervalSince1970: 1_800_000_000)

        mutating func apply(_ event: AgentEvent) {
            let count = conversation.items.count
            let activityKeys = Array(conversation.toolActivity.keys)
            conversation.apply(event)
            journal.note(event, itemCount: count, activity: activityKeys, in: conversation)
        }

        mutating func reset(to conversation: Conversation) {
            self.conversation = conversation
            journal.noteReset()
        }

        mutating func prepend(_ items: [ConversationItem]) {
            conversation.prepend(items, toolResults: [:])
            journal.noteReset()
        }

        mutating func publish() { journal.commit() }

        func reference(markingForkPoints: Bool = true, showingActivity: Bool = false, groupingToolCalls: Bool = false) -> [TranscriptRow] {
            TranscriptBuilder.rows(
                from: conversation, activity: activity, now: now, markingForkPoints: markingForkPoints, showingActivity: showingActivity,
                groupingToolCalls: groupingToolCalls
            )
        }

        func build(_ transcript: IncrementalTranscript) -> TranscriptRows {
            transcript.rows(
                from: conversation, revision: journal.revision, changes: journal.changes(since: transcript.revision),
                activity: activity, now: now
            )
        }
    }

    static func user(_ id: String, parent: String? = nil) -> AgentEvent {
        .userMessage(UserMessage(id: id, text: "prompt \(id)", parentToolUseID: parent))
    }
    static func start(_ id: String, parent: String? = nil) -> AgentEvent { .messageStarted(MessageStart(messageID: id, parentToolUseID: parent)) }
    static func block(_ id: String, _ index: Int, _ block: ContentBlock) -> AgentEvent {
        .blockStarted(BlockStart(messageID: id, index: index, block: block))
    }
    static func delta(_ id: String, _ index: Int, _ text: String) -> AgentEvent {
        .blockDelta(BlockDelta(messageID: id, index: index, kind: .text, text: text))
    }
    static func final(_ id: String, parent: String? = nil, _ blocks: [ContentBlock]) -> AgentEvent {
        .assistantBlocks(AssistantBlocks(messageID: id, parentToolUseID: parent, startIndex: 0, blocks: blocks, sentAt: Date(timeIntervalSince1970: 1_800_000_000)))
    }
    static func tool(_ id: String, _ name: String = "Bash") -> ContentBlock { .toolUse(ToolUse(id: id, name: name, input: .object([:]))) }
    static func result(_ id: String, error: Bool = false) -> AgentEvent {
        .toolResult(ToolResult(toolUseID: id, content: "out \(id)", isError: error, truncated: false))
    }
    static func turn(error: Bool = false) -> AgentEvent {
        .turnCompleted(TurnResult(isError: error, subtype: error ? "error" : "success", text: nil, durationMs: error ? 10 : 60_000, costUSD: nil))
    }

    /// Builds after each step and checks it against the full build and the previous output.
    static func check(_ driver: Driver, _ transcript: IncrementalTranscript, previous: inout TranscriptRows?, _ comment: Comment? = nil,
                      sourceLocation: SourceLocation = #_sourceLocation) {
        let rows = driver.build(transcript)
        let reference = driver.reference(
            markingForkPoints: transcript.markingForkPoints, showingActivity: transcript.showingActivity,
            groupingToolCalls: transcript.groupingToolCalls
        )
        #expect(Array(rows) == reference, comment, sourceLocation: sourceLocation)
        if let previous, let changes = rows.changes {
            #expect(changes.previous == previous.generation || rows.generation == previous.generation, comment, sourceLocation: sourceLocation)
            #expect(changes.stablePrefix <= min(rows.count, previous.count), comment, sourceLocation: sourceLocation)
            for index in 0 ..< min(changes.stablePrefix, rows.count, previous.count) {
                #expect(rows[index].id == previous[index].id, comment, sourceLocation: sourceLocation)
                if rows[index] != previous[index] {
                    #expect(changes.changed.contains(index), "row \(index) changed unflagged", sourceLocation: sourceLocation)
                }
            }
            // The table's patch from the hint makes the same list, with the same diff, as comparing every item.
            if changes.previous == previous.generation, changes.stablePrefix > 0 {
                for leading in [0, 1] {
                    let old = TranscriptItem.items(rows: previous, showsLoadEarlier: leading == 1)
                    let new = TranscriptItem.items(rows: rows, showsLoadEarlier: leading == 1)
                    let index = Dictionary(old.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
                    let patch = TranscriptItemDiff.following(old, rows: rows, leading: leading) { index[$0] }
                    #expect(patch?.applied(to: old) == new, comment, sourceLocation: sourceLocation)
                    #expect(patch?.diff == TranscriptItemDiff.between(old, new), comment, sourceLocation: sourceLocation)
                }
            }
        }
        previous = rows
    }

    /// A reply's `sentAt` is its turn footer's time (#857): one landing after the footer exists still reaches it, and a
    /// reply belongs to the turn result that follows it, not to a second one after that.
    @Test func aReplyTimeLandingAfterTheTurnResultReachesItsFooter() {
        var driver = Driver()
        let transcript = IncrementalTranscript(showingActivity: false)
        var previous: TranscriptRows?
        func step(_ events: AgentEvent...) {
            for event in events { driver.apply(event) }
            driver.publish()
            Self.check(driver, transcript, previous: &previous)
        }
        func footerTimes() -> [Date?] {
            (previous.map(Array.init) ?? []).compactMap { if case let .turn(_, _, at) = $0 { at } else { nil } }
        }
        step(Self.user("u1"))
        step(Self.start("m1"), Self.block("m1", 0, .text("hi")))
        step(Self.turn(), Self.turn())
        #expect(footerTimes() == [nil, nil])
        step(.assistantBlocks(AssistantBlocks(messageID: "m1", parentToolUseID: nil, startIndex: 0, blocks: [],
                                              sentAt: Date(timeIntervalSince1970: 1_800_000_000))))
        #expect(footerTimes() == [Date(timeIntervalSince1970: 1_800_000_000), nil])
    }

    @Test func aScriptedConversationMatchesTheFullBuildAtEveryStep() {
        var driver = Driver()
        let transcript = IncrementalTranscript(showingActivity: true)
        var previous: TranscriptRows?
        func step(_ events: AgentEvent..., activity: AgentActivity? = nil) {
            for event in events { driver.apply(event) }
            if let activity { driver.activity = activity }
            driver.publish()
            Self.check(driver, transcript, previous: &previous)
        }
        let running = AgentActivity(isTurnActive: true)
        step(Self.user("u1"), activity: running)
        step(Self.start("m1"), Self.block("m1", 0, .text("")))
        step(Self.delta("m1", 0, "Hel"))
        // #1512: a message delivered into the turn, its quick reply, then the turn reads it; a late quick reply too.
        var sent = QueuedPrompt(id: "mid", text: "mid", queuedAt: driver.now, delivered: true)
        step(.queueChanged(PromptQueue(items: [sent])))
        sent.quickReply = "soon"
        step(.queueChanged(PromptQueue(items: [sent])))
        step(.userMessage(UserMessage(id: "mid", text: "mid", parentToolUseID: nil, midTurn: true, quickReply: "soon")), .queueChanged(PromptQueue()))
        step(.quickReply(QuickReply(messageID: "mid", text: "done")))
        step(Self.delta("m1", 0, "lo"))
        step(Self.block("m1", 1, Self.tool("t1")))
        step(.toolActivity(ToolActivity(toolUseID: "t1", elapsedSeconds: 4)))
        // The activity row (#579) goes while the turn waits on the person and comes back, with no item changing.
        step(activity: AgentActivity(isTurnActive: true, isWaiting: true))
        step(activity: AgentActivity(isTurnActive: true, turnStartedAt: driver.now))
        // The compacting card (#910) takes the activity row's place and gives it back, with no item changing.
        step(.compaction(CompactionActivity(active: true, startedAt: driver.now)))
        step(.compaction(CompactionActivity(active: false)))
        step(Self.result("t1"))
        step(Self.final("m1", [.text("Hello"), Self.tool("t1"), .text("done")]))
        // A subagent: its messages nest under the Task call and stream there.
        step(Self.start("m2"), Self.block("m2", 0, Self.tool("task", "Task")))
        step(Self.user("s1", parent: "task"), Self.start("sm", parent: "task"), Self.block("sm", 0, .text("")))
        step(Self.delta("sm", 0, "sub"), Self.block("sm", 1, Self.tool("st")))
        step(Self.result("st"))
        step(Self.final("sm", parent: "task", [.text("sub done"), Self.tool("st")]))
        step(Self.result("task"))
        step(Self.start("m3"), Self.final("m3", [.text("Finished")]))
        step(Self.turn(), activity: AgentActivity())
        // A second turn; the first turn's last reply becomes a fork point once the prompt lands.
        step(Self.user("u2"), activity: running)
        step(Self.start("m4"), Self.block("m4", 0, .thinking("")))
        // #578: the empty thought has no row; its first text gives it one, the reply after it its own.
        step(.blockDelta(BlockDelta(messageID: "m4", index: 0, kind: .thinking, text: "hmm")))
        step(Self.block("m4", 1, .thinking("")))
        step(Self.block("m4", 2, .text("ok")))
        step(.notice(AgentNotice(level: .info, text: "note")), .unrecognized(.string("?")))
        // #1079: the reply repeating the limit, then the turn's end that hit it: the reply's row goes when the end lands.
        step(Self.start("m4b"), Self.final("m4b", [.text("You’ve hit your limit")]))
        step(.turnCompleted(TurnResult(isError: true, subtype: "error", text: "You've hit your limit", durationMs: 10, costUSD: nil, hitLimit: true)),
             activity: AgentActivity(limit: AgentLimit(kind: .session)))
        // #1398: a woken turn hitting the same limit adds no footer, now or once it clears.
        step(.notice(AgentNotice(level: .info, text: "task done")),
             .turnCompleted(TurnResult(isError: true, subtype: "error", text: "You've hit your limit", durationMs: 5, costUSD: nil, hitLimit: true)),
             activity: AgentActivity(limit: AgentLimit(kind: .session)))
        // Cleared: "Limit reset" replaces no footer.
        step(activity: AgentActivity())
        step(activity: AgentActivity(limit: AgentLimit(kind: .session)))
        // The limit labels the latest error result; a new prompt moves it off.
        step(.queueChanged(PromptQueue(items: [QueuedPrompt(id: "q", text: "later", queuedAt: driver.now)], paused: false)))
        step(Self.user("u3"), activity: AgentActivity(isTurnActive: true))
        step(.queueChanged(PromptQueue()))
        step(.processExited(ProcessExit(status: 1, signaled: false, message: nil)),
             activity: AgentActivity(lastExit: AgentExit(reason: .daemonRestart, message: "gone", at: .distantPast)))
        step(activity: AgentActivity(lastExit: AgentExit(reason: .daemonRestart, message: "gone", at: .distantPast)))
        step(.conversationCleared, Self.user("u4"), activity: running)
        step(Self.start("m5"), Self.block("m5", 0, .text("again")))
        #expect(transcript.counters.fullBuilds == 2)
    }

    /// #1102: the turn's end, or the session going idle, abandons the calls still without a result.
    @Test(arguments: [false, true])
    func aTurnEndingOverAnUnfinishedCallMatchesTheFullBuild(_ grouping: Bool) {
        var driver = Driver()
        let transcript = IncrementalTranscript(groupingToolCalls: grouping)
        var previous: TranscriptRows?
        func step(_ events: AgentEvent..., active: Bool = true) {
            for event in events { driver.apply(event) }
            driver.activity = AgentActivity(isTurnActive: active)
            driver.publish()
            Self.check(driver, transcript, previous: &previous)
        }
        func running() -> [String] { (previous.map(Array.init) ?? []).flatMap(\.toolRows).filter(\.isRunning).map(\.id) }
        step(Self.user("u1"), Self.final("m1", [Self.tool("a"), Self.tool("b")]), Self.final("m2", [.text("ok")]))
        #expect(running() == ["a", "b"])
        step(active: false)
        #expect(running().isEmpty)
        step()
        #expect(running() == ["a", "b"])
        step(Self.turn(error: true))
        #expect(running().isEmpty)
        step(Self.user("u2"), Self.final("m3", [Self.tool("c")]))
        #expect(running() == ["c"])
        step(Self.user("u3"))
        #expect(running().isEmpty)
        #expect(transcript.counters.fullBuilds == 1)
    }

    /// A block replaced by one of another kind at the same index: the row keeps its place but not its id, so the
    /// hint must not offer it as an in-place change (the table would keep the old id's index).
    @Test func aBlockThatChangesKindInPlaceIsLaidOutAgain() {
        var driver = Driver()
        driver.activity = AgentActivity(isTurnActive: true)
        let transcript = IncrementalTranscript()
        var previous: TranscriptRows?
        for event in [Self.user("u"), Self.start("m"), Self.block("m", 0, Self.tool("a")), Self.delta("m", 1, "pad")] {
            driver.apply(event)
        }
        driver.apply(Self.user("later"))
        driver.publish()
        Self.check(driver, transcript, previous: &previous)
        #expect(previous?.map(\.id) == ["u", "a", "m#1", "later"])
        driver.apply(Self.block("m", 1, Self.tool("b")))
        driver.publish()
        Self.check(driver, transcript, previous: &previous)
        #expect(previous?.map(\.id) == ["u", "a", "b", "later"])
        #expect(previous?.changes?.stablePrefix == 1)
    }

    @Test func anOlderPageOrASnapshotRebuildsAndMatches() {
        var driver = Driver()
        driver.reset(to: Conversation(items: [.user(UserMessage(id: "u5", text: "x", parentToolUseID: nil))], baseIndex: 5))
        driver.publish()
        let transcript = IncrementalTranscript()
        var previous: TranscriptRows?
        Self.check(driver, transcript, previous: &previous)
        // A page reaching below index 0 (a daemon's older part, #648).
        driver.prepend((-2 ..< 5).map { .user(UserMessage(id: "u\($0)", text: "x", parentToolUseID: nil)) })
        driver.publish()
        Self.check(driver, transcript, previous: &previous)
        #expect(driver.conversation.baseIndex == -2)
        #expect(Set(previous?.map(\.id) ?? []).count == 8)
        #expect(previous?.changes == nil)
        #expect(transcript.counters.fullBuilds == 2)
        // A revision the journal no longer has: rebuild too.
        for _ in 0 ... ConversationJournal.capacity { driver.publish() }
        driver.apply(Self.user("u6"))
        driver.publish()
        Self.check(driver, transcript, previous: &previous)
        #expect(transcript.counters.fullBuilds == 3)
    }

    @Test func malformedNestingFallsBackToTheFullBuild() {
        var driver = Driver()
        let transcript = IncrementalTranscript()
        var previous: TranscriptRows?
        // A nested message before its tool call: it moves under the call once that arrives.
        driver.apply(Self.user("early", parent: "late"))
        driver.publish()
        Self.check(driver, transcript, previous: &previous)
        driver.apply(Self.start("m"))
        driver.apply(Self.block("m", 0, Self.tool("late", "Task")))
        driver.publish()
        Self.check(driver, transcript, previous: &previous)
        // The same tool id twice.
        driver.apply(Self.start("n"))
        driver.apply(Self.block("n", 0, Self.tool("late")))
        driver.publish()
        Self.check(driver, transcript, previous: &previous)
        driver.apply(Self.delta("n", 1, "more"))
        driver.publish()
        Self.check(driver, transcript, previous: &previous)
        // A tool call nested under itself.
        driver.apply(.conversationCleared)
        driver.apply(Self.start("self", parent: "loop"))
        driver.apply(Self.block("self", 0, Self.tool("loop")))
        driver.publish()
        Self.check(driver, transcript, previous: &previous)
        // Built by `TranscriptBuilder` now: subagent rows come from its rows.
        driver.apply(Self.start("t"))
        driver.apply(Self.block("t", 0, Self.tool("task", "Task")))
        driver.apply(Self.user("inside", parent: "task"))
        driver.publish()
        Self.check(driver, transcript, previous: &previous)
        #expect(transcript.subagentRows(toolUseID: "task") == TranscriptBuilder.subagentRows(from: driver.conversation, toolUseID: "task"))
        #expect(transcript.subagentRows(toolUseID: "missing").isEmpty)
    }

    @Test func randomConversationsMatchTheFullBuild() {
        var checks = 0
        var fullBuilds = 0
        var hinted = 0
        for seed in 1 ... 40 {
            var random = SeededRandom(seed: UInt64(seed))
            var driver = Driver()
            // Half the seeds group tool calls (#845): runs merge entries as calls land in any message.
            let transcript = IncrementalTranscript(
                markingForkPoints: seed.isMultiple(of: 5) == false, showingActivity: seed.isMultiple(of: 3) == false,
                groupingToolCalls: seed.isMultiple(of: 2)
            )
            var previous: TranscriptRows?
            var messages: [(id: String, parent: String?, blocks: Int)] = []
            var tools: [String] = []
            var subagents: [String] = []
            for stepIndex in 0 ..< 120 {
                let roll = Int.random(in: 0 ..< 100, using: &random)
                let parent: String? = !subagents.isEmpty && Bool.random(using: &random) ? subagents.randomElement(using: &random) : nil
                switch roll {
                case 0 ..< 8:
                    driver.apply(Self.user("u\(stepIndex)", parent: parent))
                    if parent == nil { driver.activity.isTurnActive = true }
                case 8 ..< 18:
                    let id = "m\(stepIndex)"
                    driver.apply(Self.start(id, parent: parent))
                    driver.apply(Self.block(id, 0, Bool.random(using: &random) ? .text("") : .thinking("")))
                    messages.append((id, parent, 1))
                case 18 ..< 45:
                    if let message = messages.last {
                        driver.apply(Self.delta(message.id, message.blocks - 1, "x\(stepIndex) "))
                    }
                case 45 ..< 55:
                    if let index = messages.indices.randomElement(using: &random) {
                        let id = "t\(stepIndex)"
                        let isTask = Int.random(in: 0 ..< 3, using: &random) == 0
                        // Mostly the newest message (a turn's run of calls), now and then any.
                        let target = Int.random(in: 0 ..< 3, using: &random) == 0 ? index : messages.count - 1
                        driver.apply(Self.block(messages[target].id, messages[target].blocks, Self.tool(id, isTask ? "Task" : "Bash")))
                        messages[target].blocks += 1
                        tools.append(id)
                        if isTask { subagents.append(id) }
                    }
                case 93 ..< 97:
                    // A message that is only a call (or an empty thought, #578): a run of calls across messages.
                    let id = "m\(stepIndex)"
                    let call = "t\(stepIndex)"
                    driver.apply(Self.start(id, parent: parent))
                    if Int.random(in: 0 ..< 4, using: &random) == 0 {
                        driver.apply(Self.block(id, 0, .thinking("")))
                    } else {
                        driver.apply(Self.block(id, 0, Self.tool(call)))
                        tools.append(call)
                    }
                    messages.append((id, parent, 1))
                case 55 ..< 63:
                    if let id = tools.randomElement(using: &random) { driver.apply(Self.result(id, error: Bool.random(using: &random))) }
                case 63 ..< 70:
                    if let id = tools.randomElement(using: &random) {
                        driver.apply(.toolActivity(ToolActivity(toolUseID: id, elapsedSeconds: stepIndex)))
                    }
                case 70 ..< 76:
                    if let message = messages.randomElement(using: &random) {
                        driver.apply(.assistantBlocks(AssistantBlocks(
                            messageID: message.id, parentToolUseID: message.parent, startIndex: 0, blocks: [], sentAt: driver.now
                        )))
                    }
                case 76 ..< 82:
                    let error = Bool.random(using: &random)
                    driver.apply(Self.turn(error: error))
                    driver.activity = AgentActivity(limit: error && Bool.random(using: &random) ? AgentLimit(kind: .weekly) : nil)
                case 82 where stepIndex.isMultiple(of: 2):
                    // A message into the turn (#1512), its quick reply with it, later or never.
                    let id = "mid\(stepIndex)"
                    driver.apply(.userMessage(UserMessage(
                        id: id, text: id, parentToolUseID: nil, midTurn: true, quickReply: Bool.random(using: &random) ? "soon" : nil)))
                    if Bool.random(using: &random) { driver.apply(.quickReply(QuickReply(messageID: id, text: "late"))) }
                case 82:
                    driver.apply(.unrecognized(.string("odd")))
                case 83 ..< 85:
                    // A denial (#812) naming a known call, one still to come, or none.
                    let target = Bool.random(using: &random) ? tools.randomElement(using: &random) : "t\(stepIndex + Int.random(in: 1 ..< 6, using: &random))"
                    driver.apply(.notice(AgentNotice(level: .warning, text: "denied \(stepIndex)", toolUseID: target)))
                case 85 ..< 88:
                    let items = Bool.random(using: &random) ? [QueuedPrompt(
                        id: "q\(stepIndex)", text: "q", queuedAt: driver.now, delivered: Bool.random(using: &random) ? true : nil,
                        quickReply: Bool.random(using: &random) ? "soon" : nil)] : []
                    driver.apply(.queueChanged(PromptQueue(items: items, paused: Bool.random(using: &random))))
                case 88 ..< 90:
                    driver.activity.isTurnActive.toggle()
                    driver.activity.lastExit = driver.activity.isTurnActive ? nil : AgentExit(reason: .daemonRestart, message: "x", at: .distantPast)
                case 90 ..< 92:
                    driver.apply(.processExited(ProcessExit(status: 1, signaled: false, message: nil)))
                case 92:
                    driver.apply(.conversationCleared)
                    messages = []
                    tools = []
                    subagents = []
                default:
                    // No publish this step: the next one carries both steps' changes.
                    continue
                }
                // Now and then the transcript misses publishes (SwiftUI coalesced them).
                driver.publish()
                if Int.random(in: 0 ..< 4, using: &random) == 0 { continue }
                Self.check(driver, transcript, previous: &previous, "seed \(seed) step \(stepIndex)")
                checks += 1
                if previous?.changes != nil { hinted += 1 }
            }
            fullBuilds += transcript.counters.fullBuilds
        }
        // The incremental path is what ran, not a full build each time.
        #expect(fullBuilds * 4 < checks)
        #expect(hinted * 2 > checks)
    }

    /// A background subagent (#1279) reports after its call's turn ended, while later turns go on: its final blocks (no
    /// streaming) and results land under the old call, and the task detail's rows follow them.
    @Test func aBackgroundSubagentsLateRowsReachItsCall() {
        var driver = Driver()
        let transcript = IncrementalTranscript(markingForkPoints: false, groupingToolCalls: true)
        var previous: TranscriptRows?
        func step(_ events: AgentEvent..., activity: AgentActivity = AgentActivity()) {
            for event in events { driver.apply(event) }
            driver.activity = activity
            driver.publish()
            Self.check(driver, transcript, previous: &previous)
        }
        step(Self.user("u1"), activity: AgentActivity(isTurnActive: true))
        step(Self.final("m1", [Self.tool("task", "Agent")]), activity: AgentActivity(isTurnActive: true))
        step(Self.result("task"), Self.final("m2", [.text("started")]), Self.turn())
        #expect(transcript.subagentRows(toolUseID: "task").isEmpty)
        step(Self.final("s1", parent: "task", [Self.tool("ls")]))
        #expect(transcript.subagentRows(toolUseID: "task").map(\.id) == ["ls"])
        step(Self.user("u2"), activity: AgentActivity(isTurnActive: true))
        step(Self.result("ls"), Self.final("s2", parent: "task", [.text("found it")]), activity: AgentActivity(isTurnActive: true))
        #expect(transcript.subagentRows(toolUseID: "task")
            == TranscriptBuilder.subagentRows(from: driver.conversation, toolUseID: "task", activity: driver.activity, groupingToolCalls: true))
        #expect(transcript.subagentRows(toolUseID: "task").count == 2)
    }

    /// #1279: a long-running subagent's call can sit above the loaded window while its turns are in it: no subagent rows
    /// until an older page brings the call, then the turns hang under it.
    @Test func aCallAboveTheWindowIsNotLoadedUntilItsPageIs() {
        var driver = Driver()
        let transcript = IncrementalTranscript(markingForkPoints: false, groupingToolCalls: true)
        var previous: TranscriptRows?
        driver.reset(to: Conversation(items: [], baseIndex: 3))
        for event in [Self.final("s1", parent: "task", [Self.tool("ls")]), Self.user("u2")] { driver.apply(event) }
        driver.publish()
        Self.check(driver, transcript, previous: &previous)
        #expect(transcript.subagentRows(toolUseID: "task").isEmpty)
        driver.prepend([
            .user(UserMessage(id: "u1", text: "go", parentToolUseID: nil)),
            .assistant(AssistantMessage(id: "m1", parentToolUseID: nil, blocks: [Self.tool("task", "Agent")])),
            .assistant(AssistantMessage(id: "m2", parentToolUseID: nil, blocks: [.text("started")])),
        ])
        driver.publish()
        Self.check(driver, transcript, previous: &previous)
        #expect(transcript.subagentRows(toolUseID: "task").map(\.id) == ["ls"])
    }

    @Test func subagentRowsComeFromTheBuiltRows() {
        var driver = Driver()
        for event in [
            Self.user("u"), Self.start("m"), Self.block("m", 0, Self.tool("task", "Task")),
            Self.start("s", parent: "task"), Self.block("s", 0, .text("sub")), Self.block("s", 1, Self.tool("inner", "Task")),
            Self.user("deep", parent: "inner"),
        ] { driver.apply(event) }
        driver.publish()
        let transcript = IncrementalTranscript(markingForkPoints: false)
        _ = driver.build(transcript)
        #expect(transcript.subagentRows(toolUseID: "task") == TranscriptBuilder.subagentRows(from: driver.conversation, toolUseID: "task"))
        #expect(transcript.subagentRows(toolUseID: "inner") == TranscriptBuilder.subagentRows(from: driver.conversation, toolUseID: "inner"))
        #expect(transcript.subagentRows(toolUseID: "inner").map(\.id) == ["deep"])
        #expect(transcript.subagentRows(toolUseID: "missing").isEmpty)
    }

    /// Follows with a snapshot of `items` and a stream the test feeds.
    final class Source: AgentConversationSource {
        static let agent = AgentID(host: HostID(rawValue: "t"), local: "a")
        let snapshot: ConversationSnapshot
        let events: AsyncStream<AgentStreamEvent>
        let feed: AsyncStream<AgentStreamEvent>.Continuation

        init(_ items: [ConversationItem]) {
            snapshot = ConversationSnapshot(agentID: Self.agent, conversation: Conversation(items: items), seq: 1)
            (events, feed) = AsyncStream.makeStream()
        }

        func follow(agent: AgentID) async throws -> (snapshot: ConversationSnapshot, events: AsyncStream<AgentStreamEvent>) { (snapshot, events) }
        func prompt(_ text: String, attachments: [PromptAttachment], declining: String?, delivery: PromptDelivery?, to agent: AgentID) async throws {}
        func interrupt(_ agent: AgentID) async throws {}
        func respond(to requestID: String, decision: PermissionDecision, agent: AgentID) async throws {}
        func unsubscribe(agent: AgentID) async throws {}
        func toolResults(agent: AgentID, ids: [String]) async throws -> AgentToolResults { throw ClientError.unexpectedResponse }
        func history(agent: AgentID, before: Int, limit: Int?) async throws -> AgentHistoryPage { throw ClientError.connectionClosed }
        func stopTask(agent: AgentID, taskID: String) async throws {}
        func taskOutput(agent: AgentID, taskID: String, offset: Int?) async throws -> TaskOutput { throw ClientError.connectionClosed }
        func queueSendNow(agent: AgentID, id: String, deliver: Bool) async throws {}
        func queueCancel(agent: AgentID, id: String) async throws {}
        func queueTake(agent: AgentID, id: String) async throws -> QueueTaken { throw ClientError.connectionClosed }
    }

    @Test func aSessionsPublishesUpdateItsRowsAndAnotherSessionRebuilds() async {
        let first = Source([.user(UserMessage(id: "a", text: "first", parentToolUseID: nil))])
        let second = Source([.user(UserMessage(id: "b", text: "second", parentToolUseID: nil))])
        let one = AgentSession(agent: Source.agent, source: { first }, flushInterval: .zero)
        let two = AgentSession(agent: Source.agent, source: { second }, flushInterval: .zero)
        one.start()
        two.start()
        #expect(await waitUntil { one.phase == .live && two.phase == .live })
        // Both at the same revision: only the session's identity tells them apart.
        #expect(one.conversationRevision == two.conversationRevision)
        let transcript = IncrementalTranscript()
        let running = AgentActivity(isTurnActive: true)
        #expect(transcript.rows(for: one, activity: running).map(\.id) == ["a"])
        #expect(transcript.rows(for: two, activity: running).map(\.id) == ["b"])
        let builds = transcript.counters.fullBuilds
        second.feed.yield(AgentStreamEvent(agentID: Source.agent, seq: 2, event: Self.start("m")))
        second.feed.yield(AgentStreamEvent(agentID: Source.agent, seq: 3, event: Self.block("m", 0, .text("hi"))))
        #expect(await waitUntil {
            guard two.conversation.items.count == 2, case .assistant(let message) = two.conversation.items[1] else { return false }
            return !message.blocks.isEmpty
        })
        let rows = transcript.rows(for: two, activity: running)
        #expect(Array(rows) == TranscriptBuilder.rows(from: two.conversation, activity: running, markingForkPoints: true))
        #expect(transcript.counters.fullBuilds == builds)
        await one.stop()
        await two.stop()
    }

    /// The acceptance bar: a streamed chunk builds and flags the same rows at 200 and at 2,000.
    @Test func aStreamedChunkCostsTheSameInALongTranscript() {
        func cost(exchanges: Int) -> (built: Int, changed: Int, stablePrefix: Int, count: Int) {
            var driver = Driver()
            for exchange in 0 ..< exchanges {
                driver.apply(Self.user("u\(exchange)"))
                driver.apply(Self.start("m\(exchange)"))
                driver.apply(Self.final("m\(exchange)", [.text("a"), Self.tool("t\(exchange)"), .text("b"), Self.tool("r\(exchange)")]))
                driver.apply(Self.result("t\(exchange)"))
                driver.apply(Self.turn())
            }
            driver.apply(Self.user("now"))
            driver.apply(Self.start("live"))
            driver.apply(Self.block("live", 0, .text("")))
            driver.activity = AgentActivity(isTurnActive: true)
            driver.publish()
            let transcript = IncrementalTranscript()
            _ = driver.build(transcript)
            let before = transcript.counters
            driver.apply(Self.delta("live", 0, "chunk"))
            driver.publish()
            let rows = driver.build(transcript)
            #expect(Array(rows) == driver.reference())
            #expect(transcript.counters.fullBuilds == before.fullBuilds)
            let changes = rows.changes
            return (transcript.counters.rowsBuilt - before.rowsBuilt, changes?.changed.count ?? -1,
                    rows.count - (changes?.stablePrefix ?? 0), rows.count)
        }
        let short = cost(exchanges: 40)
        let long = cost(exchanges: 400)
        #expect(short.count > 200 && long.count > 2_000)
        #expect(short.built == 1 && long.built == 1)
        #expect(short.changed == long.changed && short.changed <= 1)
        #expect(short.stablePrefix == long.stablePrefix)
    }

    /// #845: a run of calls grows across messages, splits at text, joins through an empty thought, and an older message
    /// gaining a trailing call joins the run after it; every step equals the full build.
    @Test func groupedRunsMatchTheFullBuildAtEveryStep() {
        var driver = Driver()
        let transcript = IncrementalTranscript(showingActivity: true, groupingToolCalls: true)
        var previous: TranscriptRows?
        func step(_ events: AgentEvent..., activity: AgentActivity? = nil) {
            for event in events { driver.apply(event) }
            if let activity { driver.activity = activity }
            driver.publish()
            Self.check(driver, transcript, previous: &previous)
        }
        step(Self.user("u1"), activity: AgentActivity(isTurnActive: true))
        step(Self.start("m1"), Self.block("m1", 0, .text("look")), Self.block("m1", 1, Self.tool("a")))
        step(Self.start("m2"), Self.block("m2", 0, Self.tool("b", "Read")))
        #expect(previous?.map(\.id) == ["u1", "m1#0", "group-a"])
        step(Self.result("a"), Self.result("b", error: true))
        step(Self.start("m3"), Self.block("m3", 0, .thinking("")))
        step(Self.block("m3", 1, Self.tool("c")))
        #expect(previous.flatMap { ToolGroupingTests.members($0[2]) } == ["a", "b", "c"])
        // Text after the run ends it; the next call starts alone.
        step(Self.block("m3", 2, .text("so")))
        step(Self.start("m4"), Self.block("m4", 0, Self.tool("d")))
        // The text's message gains a call after its text: it and m4's call are one run now.
        step(Self.block("m3", 3, Self.tool("e")))
        #expect(previous?.map(\.id) == ["u1", "m1#0", "group-a", "m3#2", "group-e"])
        // A subagent splits the run; its own calls group inside it.
        step(Self.start("m5"), Self.block("m5", 0, Self.tool("task", "Task")))
        step(Self.start("s", parent: "task"), Self.block("s", 0, Self.tool("s1")), Self.block("s", 1, Self.tool("s2")))
        #expect(transcript.subagentRows(toolUseID: "task").map(\.id) == ["group-s1"])
        #expect(transcript.subagentRows(toolUseID: "task")
            == TranscriptBuilder.subagentRows(from: driver.conversation, toolUseID: "task", activity: driver.activity,
                                              groupingToolCalls: true))
        step(Self.start("m6"), Self.block("m6", 0, Self.tool("f")), Self.block("m6", 1, Self.tool("g")))
        step(Self.final("m6", [Self.tool("f"), Self.tool("g")]), Self.turn(), activity: AgentActivity())
        step(Self.user("u2"), activity: AgentActivity(isTurnActive: true))
        #expect(transcript.counters.fullBuilds == 1)
    }

    /// A streamed chunk after long grouped history costs what it costs ungrouped; a call joining the live run rebuilds
    /// only that run's messages.
    @Test func aStreamedChunkCostsTheSameWithGroupedRuns() {
        func cost(exchanges: Int) -> (chunk: Int, call: Int, stablePrefix: Int, count: Int) {
            var driver = Driver()
            for exchange in 0 ..< exchanges {
                driver.apply(Self.user("u\(exchange)"))
                driver.apply(Self.start("m\(exchange)"))
                driver.apply(Self.final("m\(exchange)", [.text("a"), Self.tool("t\(exchange)"), Self.tool("r\(exchange)")]))
                driver.apply(Self.start("n\(exchange)"))
                driver.apply(Self.final("n\(exchange)", [Self.tool("s\(exchange)"), .text("b")]))
                driver.apply(Self.turn())
            }
            driver.apply(Self.user("now"))
            driver.apply(Self.start("one"))
            driver.apply(Self.block("one", 0, Self.tool("x")))
            driver.apply(Self.start("two"))
            driver.apply(Self.block("two", 0, Self.tool("y")))
            driver.activity = AgentActivity(isTurnActive: true)
            driver.publish()
            let transcript = IncrementalTranscript(groupingToolCalls: true)
            _ = driver.build(transcript)
            var before = transcript.counters
            driver.apply(Self.block("two", 1, .text("")))
            driver.apply(Self.delta("two", 1, "chunk"))
            driver.publish()
            _ = driver.build(transcript)
            let chunk = transcript.counters.rowsBuilt - before.rowsBuilt
            before = transcript.counters
            driver.apply(Self.start("three"))
            driver.apply(Self.block("three", 0, Self.tool("z")))
            driver.publish()
            let rows = driver.build(transcript)
            #expect(Array(rows) == driver.reference(groupingToolCalls: true))
            #expect(transcript.counters.fullBuilds == before.fullBuilds)
            return (chunk, transcript.counters.rowsBuilt - before.rowsBuilt, rows.count - (rows.changes?.stablePrefix ?? 0), rows.count)
        }
        let short = cost(exchanges: 40)
        let long = cost(exchanges: 400)
        #expect(short.count > 150 && long.count > 1_500)
        // The chunk rebuilt the live run's entry (both calls and the text); the new call its own row plus that entry,
        // which stopped streaming (its run ended at the text, so the call joins nothing).
        #expect(short.chunk == long.chunk && short.chunk == 3)
        #expect(short.call == long.call && short.call == 4)
        #expect(short.stablePrefix == long.stablePrefix)
    }

    /// A reply that starts as an empty thought joins the run before it (it has no rows yet); once its text starts it is
    /// split out again (#1291: a thought with text stays in the run), so each later chunk rebuilds the reply alone, however long the run.
    @Test func aReplyAfterALongRunIsSplitOutOfItsEntry() {
        func cost(calls: Int) -> (first: Int, next: Int) {
            var driver = Driver()
            driver.activity = AgentActivity(isTurnActive: true)
            driver.apply(Self.user("u"))
            for call in 0 ..< calls {
                driver.apply(Self.start("m\(call)"))
                driver.apply(Self.block("m\(call)", 0, Self.tool("t\(call)")))
            }
            driver.apply(Self.start("reply"))
            driver.apply(Self.block("reply", 0, .thinking("")))
            driver.publish()
            let transcript = IncrementalTranscript(groupingToolCalls: true)
            var previous: TranscriptRows?
            Self.check(driver, transcript, previous: &previous)
            var before = transcript.counters.rowsBuilt
            driver.apply(Self.block("reply", 1, .text("")))
            driver.apply(.blockDelta(BlockDelta(messageID: "reply", index: 1, kind: .text, text: "hmm")))
            driver.publish()
            Self.check(driver, transcript, previous: &previous)
            let first = transcript.counters.rowsBuilt - before
            before = transcript.counters.rowsBuilt
            driver.apply(.blockDelta(BlockDelta(messageID: "reply", index: 1, kind: .text, text: " more")))
            driver.publish()
            Self.check(driver, transcript, previous: &previous)
            #expect(transcript.counters.fullBuilds == 1)
            return (first, transcript.counters.rowsBuilt - before)
        }
        let short = cost(calls: 5)
        let long = cost(calls: 50)
        // The first text rebuilt the run it was merged into; after the split, a chunk costs the reply's row.
        #expect(short.first == 6 && long.first == 51)
        #expect(short.next == 1 && long.next == 1)
    }

    /// #1291: thoughts are steps of a run: streamed before, between and after calls across items, every update equals the
    /// full build, the run one group once it holds a call.
    @Test func thoughtsStreamIntoTheRunAroundTheirCalls() {
        var driver = Driver()
        driver.activity = AgentActivity(isTurnActive: true)
        driver.apply(Self.user("u"))
        let transcript = IncrementalTranscript(groupingToolCalls: true)
        var previous: TranscriptRows?
        driver.apply(Self.start("a"))
        driver.apply(Self.block("a", 0, .thinking("")))
        driver.publish()
        Self.check(driver, transcript, previous: &previous)
        driver.apply(.blockDelta(BlockDelta(messageID: "a", index: 0, kind: .thinking, text: "**Reading**")))
        driver.publish()
        Self.check(driver, transcript, previous: &previous)
        driver.apply(Self.block("a", 1, Self.tool("t1")))
        driver.publish()
        Self.check(driver, transcript, previous: &previous)
        driver.apply(Self.start("b"))
        driver.apply(Self.block("b", 0, .thinking("")))
        driver.apply(.blockDelta(BlockDelta(messageID: "b", index: 0, kind: .thinking, text: "Next the tests.")))
        driver.publish()
        Self.check(driver, transcript, previous: &previous)
        driver.apply(Self.block("b", 1, Self.tool("t2")))
        driver.publish()
        Self.check(driver, transcript, previous: &previous)
        #expect(Array(driver.build(transcript)).contains { if case .toolGroup(let group) = $0 { group.members.count == 4 } else { false } })
    }

    /// #1508: a reply landing in its own message after a run's last thought leaves the thought in the group, every
    /// update equal to the full build.
    @Test(arguments: [false, true])
    func aReplyInItsOwnMessageLeavesTheLastThoughtInTheGroup(_ showingActivity: Bool) {
        var driver = Driver()
        driver.activity = AgentActivity(isTurnActive: true)
        driver.apply(Self.user("u"))
        let transcript = IncrementalTranscript(showingActivity: showingActivity, groupingToolCalls: true)
        var previous: TranscriptRows?
        driver.apply(Self.start("a"))
        driver.apply(Self.block("a", 0, Self.tool("t1")))
        driver.apply(Self.block("a", 1, Self.tool("t2")))
        driver.publish()
        Self.check(driver, transcript, previous: &previous)
        driver.apply(Self.start("b"))
        driver.apply(Self.block("b", 0, .thinking("")))
        driver.apply(.blockDelta(BlockDelta(messageID: "b", index: 0, kind: .thinking, text: "So it syncs already.")))
        driver.publish()
        Self.check(driver, transcript, previous: &previous)
        driver.apply(Self.start("c"))
        driver.apply(Self.block("c", 0, .text("")))
        driver.apply(Self.delta("c", 0, "Yes"))
        driver.publish()
        Self.check(driver, transcript, previous: &previous)
        #expect(Array(driver.build(transcript)).map(\.id).prefix(3) == ["u", "group-t1", "c#0"])
        driver.publish()
        Self.check(driver, transcript, previous: &previous)
    }

    /// #1508: a thought alone between replies keeps its row while it streams and loses it once the next reply starts,
    /// every update equal to the full build.
    @Test(arguments: [false, true])
    func aLoneThoughtLosesItsRowWhenTheReplyStarts(_ showingActivity: Bool) {
        var driver = Driver()
        driver.activity = AgentActivity(isTurnActive: true)
        driver.apply(Self.user("u"))
        let transcript = IncrementalTranscript(showingActivity: showingActivity, groupingToolCalls: true)
        var previous: TranscriptRows?
        driver.apply(Self.start("a"))
        driver.apply(Self.block("a", 0, .text("")))
        driver.apply(Self.delta("a", 0, "Looking."))
        driver.publish()
        Self.check(driver, transcript, previous: &previous)
        driver.apply(Self.start("b"))
        driver.apply(Self.block("b", 0, .thinking("")))
        driver.apply(.blockDelta(BlockDelta(messageID: "b", index: 0, kind: .thinking, text: "It syncs already.")))
        driver.publish()
        Self.check(driver, transcript, previous: &previous)
        driver.apply(Self.start("c"))
        driver.apply(Self.block("c", 0, .text("")))
        driver.apply(Self.delta("c", 0, "Yes"))
        driver.publish()
        Self.check(driver, transcript, previous: &previous)
        #expect(!Array(driver.build(transcript)).contains { $0.id == "b#0" })
        driver.apply(Self.delta("c", 0, ", it does."))
        driver.apply(Self.turn())
        driver.activity = AgentActivity()
        driver.publish()
        Self.check(driver, transcript, previous: &previous)
    }
}

/// A deterministic generator (SplitMix64) so a failing seed reproduces.
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
