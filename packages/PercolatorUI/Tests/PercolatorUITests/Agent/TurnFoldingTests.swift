import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #1508: each turn's work folds under its prompt, its answer and what needs the person kept below.
@MainActor @Suite(.timeLimit(.minutes(1))) struct TurnFoldingTests {
    static let start = Date(timeIntervalSince1970: 1_793_008_000)
    static func prompt(_ id: String) -> TranscriptRow {
        var message = UserMessage(id: id, text: id, parentToolUseID: nil)
        message.sentAt = start
        return .prompt(message)
    }
    static func reply(_ id: String) -> TranscriptRow { .text(id: id, text: id, isStreaming: false) }
    static func call(_ id: String, _ name: String = "Bash", command: String? = nil, failed: Bool? = false,
                     children: [TranscriptRow] = []) -> ToolRow {
        let input: JSONValue = command.map { .object(["command": .string($0)]) } ?? .object([:])
        let result = failed.map { ToolResult(toolUseID: id, content: "out", isError: $0, truncated: false) }
        return ToolRow(id: id, name: name, input: input, result: result, children: children)
    }
    static func tool(_ id: String, _ name: String = "Bash", command: String? = nil, failed: Bool? = false) -> TranscriptRow {
        .tool(call(id, name, command: command, failed: failed))
    }
    static let ok = TurnResult(isError: false, subtype: "success", text: nil, durationMs: 252_000, costUSD: 0.03)
    static let failed = TurnResult(isError: true, subtype: "error_max_turns", text: "Too many turns", durationMs: 5_000, costUSD: nil)
    static let at = Date(timeIntervalSince1970: 1_793_008_252)
    static func footer(_ result: TurnResult = ok) -> TranscriptRow { .turn(id: "t", result, at: at) }

    static func fold(_ rows: [TranscriptRow], open: Set<String> = [], active: Bool = false) -> [TranscriptRow] {
        TurnFolding.rows(rows, isExpanded: { open.contains($0) }, isTurnActive: active)
    }

    static func folds(_ rows: [TranscriptRow]) -> [TurnFold] {
        rows.compactMap { if case .turnFold(let fold) = $0 { fold } else { nil } }
    }

    @Test func aFinishedTurnFoldsItsWorkAndKeepsItsAnswer() throws {
        let rows = [Self.prompt("u"), Self.tool("a"), Self.reply("r1"), Self.tool("b"), Self.reply("r2"), Self.footer()]
        let out = Self.fold(rows)
        #expect(out.map(\.id) == ["u", "turn-fold-u", "r2"])
        let fold = try #require(Self.folds(out).first)
        #expect(fold.steps == 2)
        #expect(fold.result == Self.ok)
        #expect(fold.at == Self.at)
        #expect(fold.startedAt == Self.start)
        #expect(!fold.isLive && !fold.isExpanded)
        #expect(fold.failed == 0)
    }

    @Test func anOpenedTurnShowsItsRowsInOrderWithoutTheQuietFooter() {
        let rows = [Self.prompt("u"), Self.tool("a"), Self.reply("r1"), Self.tool("b"), Self.reply("r2"), Self.footer()]
        let out = Self.fold(rows, open: ["turn-fold-u"])
        #expect(out.map(\.id) == ["u", "turn-fold-u", "a", "r1", "b", "r2"])
        #expect(Self.folds(out).first?.isExpanded == true)
    }

    // MARK: Messages into the turn (#1512)

    static func midTurn(_ id: String) -> TranscriptRow {
        .prompt(UserMessage(id: id, text: id, parentToolUseID: nil, midTurn: true))
    }

    /// A message the turn read shows where it was read, with its quick reply; the turn stays one fold.
    @Test func aMessageIntoTheTurnStaysInItAndShows() throws {
        let rows = [Self.prompt("u"), Self.tool("a"), Self.midTurn("m"), .quickReply(id: "quick-reply-m", text: "Soon"),
                    Self.tool("b"), Self.reply("r"), Self.footer()]
        let closed = Self.fold(rows)
        #expect(closed.map(\.id) == ["u", "turn-fold-u", "m", "quick-reply-m", "r"])
        #expect(try #require(Self.folds(closed).first).steps == 2)
        #expect(Self.folds(closed).count == 1)
        #expect(Self.fold(rows, open: ["turn-fold-u"]).map(\.id) == ["u", "turn-fold-u", "a", "m", "quick-reply-m", "b", "r"])
    }

    /// One not read yet waits below the turn with its quick reply; one read last belongs to the turn.
    @Test func aQuickReplyFollowsItsMessage() {
        let queued = TranscriptRow.queued(QueuedPrompt(id: "q", text: "q", queuedAt: Self.at, delivered: true), paused: false)
        let reply = TranscriptRow.quickReply(id: "quick-reply-q", text: "Soon")
        #expect(TurnFolding.tailStart([Self.prompt("u"), Self.tool("a"), queued, reply]) == 2)
        #expect(TurnFolding.tailStart([Self.prompt("u"), Self.tool("a"), Self.midTurn("q"), reply]) == 4)
        #expect(TurnFolding.tailStart([Self.prompt("u"), Self.midTurn("q"), reply, queued]) == 3)
        #expect(TurnFolding.tailStart([reply]) == 1)
    }

    @Test func aTurnHidingNothingHasNoFoldAndNoQuietFooter() {
        #expect(Self.fold([Self.prompt("u"), Self.reply("r"), Self.footer()]).map(\.id) == ["u", "r"])
    }

    /// A failed or interrupted turn still ends on its footer, open or closed; the fold carries its result too.
    @Test func aFooterThatReportsSomethingStays() {
        let rows = [Self.prompt("u"), Self.tool("a"), Self.reply("r"), Self.footer(Self.failed)]
        #expect(Self.fold(rows).map(\.id) == ["u", "turn-fold-u", "r", "t"])
        #expect(Self.fold(rows, open: ["turn-fold-u"]).map(\.id) == ["u", "turn-fold-u", "a", "r", "t"])
        let limit = TurnResult(isError: true, subtype: "error", text: "limit", durationMs: 1, costUSD: nil, hitLimit: true)
        #expect(Self.fold([Self.prompt("u"), Self.tool("a"), Self.footer(limit)]).map(\.id) == ["u", "turn-fold-u", "t"])
    }

    /// A subagent's card, an answered question, an exit and a provider's notice show with the fold closed; the steps
    /// count the subagent's own calls.
    @Test func aClosedFoldKeepsWhatTheTurnAskedAndWhatHappened() throws {
        let subagent = TranscriptRow.tool(Self.call("s", "Task", children: [Self.tool("s1"), Self.tool("s2")]))
        let question = Self.tool("q", "AskUserQuestion")
        let notice = TranscriptRow.agentNotice(id: "n", AgentNotice(level: .warning, text: "slow"))
        let exit = TranscriptRow.exit(id: "x", ProcessExit(status: 1, signaled: false, message: nil))
        let rows = [Self.prompt("u"), Self.tool("a"), subagent, question, notice, Self.tool("b"), exit]
        let out = Self.fold(rows)
        #expect(out.map(\.id) == ["u", "turn-fold-u", "s", "q", "n", "x"])
        #expect(try #require(Self.folds(out).first).steps == 6)
    }

    /// The last turn is live while one runs: its own key, no result; the live slot and the tail stay below it.
    @Test func aRunningTurnFoldsUnderItsOwnKey() throws {
        let live = TranscriptRow.toolGroup(ToolGroup(members: [.tool(Self.call("c", failed: nil))], live: .init(startedAt: nil)))
        let activity = TranscriptRow.activity(TurnActivity(status: .working, startedAt: nil))
        let queued = TranscriptRow.queued(QueuedPrompt(id: "q", text: "q", queuedAt: .distantPast), paused: false)
        let rows = [Self.prompt("u0"), Self.tool("a"), Self.reply("r0"), Self.footer(),
                    Self.prompt("u1"), Self.tool("b"), Self.reply("r1"), live, activity, queued]
        let out = Self.fold(rows, active: true)
        #expect(out.map(\.id) == ["u0", "turn-fold-u0", "r0", "u1", "turn-fold-u1#live", "r1", "c", TurnActivity.rowID, "queued-q"])
        let fold = try #require(Self.folds(out).last)
        #expect(fold.isLive && fold.result == nil)
        // The same rows once the turn ended: the finished key, so a fold opened while it ran is closed.
        #expect(Self.fold(rows, open: ["turn-fold-u1#live"], active: false).map(\.id).contains("turn-fold-u1"))
        #expect(Self.fold(rows, open: ["turn-fold-u1#live"], active: true).map(\.id).contains("a") == false)
        #expect(Self.fold(rows, open: ["turn-fold-u1#live"], active: true).map(\.id).contains("b"))
    }

    /// A turn whose footer came is over though the next prompt is still on its way (sending, queued).
    @Test func anEndedTurnIsNeverLive() throws {
        let sending = TranscriptRow.sending(UserMessage(id: "s", text: "next", parentToolUseID: nil))
        let rows = [Self.prompt("u"), Self.tool("a"), Self.reply("r"), Self.footer(), sending]
        let fold = try #require(Self.folds(Self.fold(rows, open: ["turn-fold-u"], active: true)).first)
        #expect(!fold.isLive && fold.isExpanded && fold.result == Self.ok)
    }

    /// Earlier replies alone are no work to fold: the turn shows as it is.
    @Test func aTurnOfRepliesHasNoFold() {
        let rows = [Self.prompt("u"), Self.reply("r1"), Self.reply("r2"), Self.footer()]
        #expect(Self.fold(rows).map(\.id) == ["u", "r1", "r2"])
    }

    /// A page starting mid-turn keeps its rows, but a quiet footer (nothing to merge it into).
    @Test func aQuietFooterBeforeTheFirstPromptGoes() {
        let rows = [Self.tool("a"), Self.reply("r"), Self.footer(), Self.prompt("u"), Self.reply("r2")]
        #expect(Self.fold(rows).map(\.id) == ["a", "r", "u", "r2"])
        #expect(Self.fold([Self.reply("r"), Self.footer(Self.failed)]).map(\.id) == ["r", "t"])
    }

    @Test func rowsBeforeTheFirstPromptStay() {
        let rows = [Self.tool("a"), Self.reply("r"), Self.prompt("u"), Self.tool("b"), Self.reply("r2")]
        #expect(Self.fold(rows).map(\.id) == ["a", "r", "u", "turn-fold-u", "r2"])
        #expect(Self.fold([Self.tool("a"), Self.reply("r")]).map(\.id) == ["a", "r"])
    }

    /// A failure counts while no later call of its kind (a command: its program) succeeded.
    @Test func onlyFailuresNothingRecoveredCount() {
        typealias F = TurnFolding
        let fixedTest = [Self.call("1", command: "swift test --x", failed: true), Self.call("2", command: "swift build", failed: false)]
        #expect(F.unrecovered(fixedTest) == 0)
        let otherProgram = [Self.call("1", command: "git push", failed: true), Self.call("2", command: "ls", failed: false)]
        #expect(F.unrecovered(otherProgram) == 1)
        let edits = [Self.call("1", "Edit", failed: true), Self.call("2", "Edit", failed: false)]
        #expect(F.unrecovered(edits) == 0)
        let failsLast = [Self.call("1", "Edit", failed: false), Self.call("2", "Edit", failed: true)]
        #expect(F.unrecovered(failsLast) == 1)
        let stillRunning = [Self.call("1", "Edit", failed: true), Self.call("2", "Edit", failed: nil)]
        #expect(F.unrecovered(stillRunning) == 1)
        // The program past `cd <dir> &&` and environment assignments; Codex's `cmd` too.
        let cdFirst = [Self.call("1", command: "cd pkg && swift test", failed: true), Self.call("2", command: "cd pkg && ls", failed: false)]
        #expect(F.unrecovered(cdFirst) == 1)
        #expect(F.kind(of: Self.call("1", command: "A=1 B=2 swift test")) == "Bash swift")
        let codex = ToolRow(id: "c", name: "exec_command", input: .object(["cmd": .string("git push")]), result: nil, children: [])
        #expect(F.kind(of: codex) == "exec_command git")
    }

    @Test func theFoldSaysHowLongWhenAndWhatItCost() {
        let en = Locale(identifier: "en_GB"), utc = TimeZone(identifier: "UTC")!
        func fold(live: Bool, result: TurnResult?) -> TurnFold {
            TurnFold(promptID: "u", anchorID: "u", isWoken: false, isLive: live, isExpanded: false, startedAt: Self.start,
                     result: result, at: Self.at, steps: 1,
                     changes: nil, failed: 0)
        }
        #expect(TurnFoldText.title(fold(live: false, result: Self.ok)) == "Worked for 4m 12s")
        #expect(TurnFoldText.title(fold(live: false, result: nil)) == "Worked")
        #expect(TurnFoldText.title(fold(live: true, result: nil)) == "Working")
        #expect(TurnFoldText.steps(fold(live: true, result: nil)) == "1 step")
        #expect(TurnFoldText.tooltip(fold(live: false, result: Self.ok), showsCost: true, now: Self.at, locale: en, timeZone: utc)
            == "Finished 09:50 · $0.03")
        #expect(TurnFoldText.tooltip(fold(live: false, result: Self.ok), showsCost: false, now: Self.at, locale: en, timeZone: utc)
            == "Finished 09:50")
        #expect(TurnFoldText.tooltip(fold(live: true, result: nil), showsCost: true, now: Self.at, locale: en, timeZone: utc)
            == "Started 09:46")
    }

    @Test func foldKeysNameTheirPrompt() {
        #expect(TurnFold.anchorID(ofKey: "turn-fold-u1#live") == "u1")
        #expect(TurnFold.anchorID(ofKey: "turn-fold-u1") == "u1")
        #expect(TurnFold.anchorID(ofKey: "group-u1") == nil)
    }

    // MARK: Woken turns (a background task's notification woke the agent)

    static let woke = TurnResult(isError: false, subtype: "success", text: nil, durationMs: 4_000, costUSD: nil)
    static func footer(_ id: String, _ result: TurnResult = ok) -> TranscriptRow { .turn(id: id, result, at: at) }

    /// The prompt's answer stays under its own fold, with its own time and steps; the woken turn's reply folds under
    /// its own line, anchored on the footer before it.
    @Test func aWokenTurnNeverHidesThePromptsAnswer() throws {
        let rows = [Self.prompt("u"), Self.tool("a"), Self.tool("b"), Self.reply("plan"), Self.footer("t1"),
                    Self.tool("c"), Self.reply("still waiting"), Self.footer("t2", Self.woke)]
        let out = Self.fold(rows)
        #expect(out.map(\.id) == ["u", "turn-fold-u", "plan", "turn-fold-t1", "still waiting"])
        let folds = Self.folds(out)
        let own = try #require(folds.first), woken = try #require(folds.last)
        #expect(!own.isWoken && own.steps == 2 && own.result == Self.ok && own.anchorID == "u")
        #expect(woken.isWoken && woken.steps == 1 && woken.result == Self.woke && woken.promptID == "u" && woken.startedAt == nil)
        #expect(TurnFoldText.title(woken) == "Worked for 4s")
        #expect(TurnFoldText.symbol(woken) == "bell" && TurnFoldText.symbol(own) == "clock")
    }

    /// Woken turns that only replied (an agent reporting a long job's progress) hide nothing: no line that would open
    /// on nothing, every reply shown, a failed one's footer too; the prompt's fold is its own turn's alone.
    @Test func aWokenTurnThatOnlyRepliedHasNoFold() throws {
        let rows = [Self.prompt("u"), Self.tool("a"), Self.reply("r1"), Self.footer("t1"),
                    Self.reply("r2"), Self.footer("t2", Self.woke), Self.reply("r3"), Self.footer("t3", Self.failed)]
        let out = Self.fold(rows)
        #expect(out.map(\.id) == ["u", "turn-fold-u", "r1", "r2", "r3", "t3"])
        #expect(try #require(Self.folds(out).first).result == Self.ok)
        #expect(Self.fold(Array(rows.prefix(5)), active: true).map(\.id) == ["u", "turn-fold-u", "r1", "r2"])
    }

    /// A woken turn's work folds under its own line and opens on its own; a prompt turn hiding nothing still has none.
    @Test func aWokenTurnFoldsItsOwnWork() throws {
        let rows = [Self.prompt("u"), Self.reply("r1"), Self.footer("t1"),
                    Self.tool("a"), Self.reply("r2"), Self.footer("t2", Self.woke)]
        #expect(Self.fold(rows).map(\.id) == ["u", "r1", "turn-fold-t1", "r2"])
        #expect(Self.fold(rows, open: ["turn-fold-t1"]).map(\.id) == ["u", "r1", "turn-fold-t1", "a", "r2"])
        #expect(try #require(Self.folds(Self.fold(rows)).first).steps == 1)
    }

    /// A running woken turn is the live one: "Working" under its own live key.
    @Test func aRunningWokenTurnIsLive() throws {
        let rows = [Self.prompt("u"), Self.tool("a"), Self.reply("r1"), Self.footer("t1"), Self.tool("b", failed: nil)]
        let out = Self.fold(rows, active: true)
        #expect(out.map(\.id) == ["u", "turn-fold-u", "r1", "turn-fold-t1#live"])
        let folds = Self.folds(out)
        #expect(folds.map(\.isLive) == [false, true])
        #expect(TurnFoldText.title(try #require(folds.last)) == "Working")
    }

    // MARK: A turn whose work is all in view (#1668)

    static func live(_ id: String, startedAt: Date? = nil) -> TranscriptRow {
        let call = ToolRow(id: id, name: "Bash", input: .object([:]), result: nil, children: [], startedAt: startedAt)
        return .toolGroup(ToolGroup(members: [.tool(call)], live: .init(startedAt: startedAt)))
    }

    /// The turn's work is the live slot alone: its line still shows, ticking from the turn's start, and opens nothing.
    @Test func aRunningTurnShowsItsLineOverTheLiveSlot() throws {
        let began = Self.at.addingTimeInterval(60), called = began.addingTimeInterval(30)
        let rows = [Self.prompt("u"), Self.reply("r1"), Self.footer("t1"), Self.live("b", startedAt: called)]
        func woken(_ start: Date?) throws -> TurnFold {
            let out = TurnFolding.rows(rows, isExpanded: { _ in false }, isTurnActive: true, turnStartedAt: start)
            #expect(out.map(\.id) == ["u", "r1", "turn-fold-t1#live", "b"])
            return try #require(Self.folds(out).first)
        }
        let fold = try woken(began)
        #expect(fold.isWoken && fold.isLive && !fold.opens && fold.steps == 1 && fold.startedAt == began)
        // An older daemon says no start: the first call's.
        #expect(try woken(nil).startedAt == called)
        let prompted = TurnFolding.rows([Self.prompt("u"), Self.live("a")], isExpanded: { _ in false }, isTurnActive: true,
                                        turnStartedAt: began)
        #expect(prompted.map(\.id) == ["u", "turn-fold-u#live", "a"])
        #expect(Self.folds(prompted).first?.startedAt == Self.start, "a prompted turn counts from its prompt")
    }

    /// A lone streaming thought is no work yet: a turn that then only replies never flashes a line.
    @Test func aStreamingThoughtAloneHasNoLine() {
        let thought = TranscriptRow.toolGroup(ToolGroup(members: [.thought(id: "th", text: "Hm", isStreaming: true)], live: .init(startedAt: nil)))
        #expect(Self.fold([Self.prompt("u"), thought], active: true).map(\.id) == ["u", "th"])
    }

    /// The line stays when the turn ends with its work in view (a subagent's card), and once work hides it opens.
    @Test func aTurnThatOnlyRanASubagentKeepsItsLine() throws {
        let rows = [Self.prompt("u"), Self.tool("s", "Task"), Self.reply("r"), Self.footer()]
        let out = Self.fold(rows)
        #expect(out.map(\.id) == ["u", "turn-fold-u", "s", "r"])
        #expect(try #require(Self.folds(out).first).opens == false)
        let more = Self.fold([Self.prompt("u"), Self.tool("a"), Self.live("b")], active: true)
        #expect(try #require(Self.folds(more).first).opens)
    }

    @Test func aWokenTurnsTooltipSaysWhatStartedIt() {
        let en = Locale(identifier: "en_GB"), utc = TimeZone(identifier: "UTC")!
        func tip(live: Bool, startedAt: Date?) -> String? {
            let fold = TurnFold(promptID: "u", anchorID: "t", isWoken: true, isLive: live, isExpanded: false, startedAt: startedAt,
                                result: nil, at: live ? nil : Self.at, steps: 1, changes: nil, failed: 0)
            return TurnFoldText.tooltip(fold, showsCost: false, now: Self.at, locale: en, timeZone: utc)
        }
        #expect(tip(live: true, startedAt: Self.start) == "Started by a background task · 09:46")
        #expect(tip(live: true, startedAt: nil) == "Started by a background task")
        #expect(tip(live: false, startedAt: nil) == "Started by a background task · Finished 09:50")
    }

    /// Rows past a footer that hold no reply, work or footer (an exit, a notice) stay in the turn before.
    @Test func anExitAfterTheFooterStartsNoTurn() {
        let exit = TranscriptRow.exit(id: "x", ProcessExit(status: 1, signaled: false, message: "gone"))
        let rows = [Self.prompt("u"), Self.tool("a"), Self.reply("r"), Self.footer("t1"), exit]
        #expect(Self.fold(rows).map(\.id) == ["u", "turn-fold-u", "r", "x"])
    }

    /// A second footer with nothing before it adds no turn; the fold reads the first.
    @Test func aRepeatedFooterStartsNoTurn() throws {
        let rows = [Self.prompt("u"), Self.tool("a"), Self.reply("r"), Self.footer("t1"), Self.footer("t2", Self.woke)]
        let out = Self.fold(rows)
        #expect(out.map(\.id) == ["u", "turn-fold-u", "r"])
        #expect(try #require(Self.folds(out).first).result == Self.ok)
    }

    /// A later turn answering a message the person sent into the one before (#1512) is theirs: no bell.
    @Test func aTurnForAMessageIsNotWoken() throws {
        let rows = [Self.prompt("u"), Self.tool("a"), Self.reply("r1"), Self.footer("t1"),
                    Self.midTurn("m"), Self.tool("b"), Self.reply("r2"), Self.footer("t2", Self.woke)]
        let out = Self.fold(rows)
        #expect(out.map(\.id) == ["u", "turn-fold-u", "r1", "turn-fold-t1", "m", "r2"])
        let later = try #require(Self.folds(out).last)
        #expect(!later.isWoken && TurnFoldText.title(later) == "Worked for 4s")
    }

    /// The prompt's images stay under its answer: a woken turn's reply takes no gallery.
    @Test func thePromptsImagesStayUnderItsAnswer() throws {
        let image = TranscriptRow.tool(ToolRow(id: "img", name: "imageGeneration", input: .object([:]), result: nil, children: []))
        let rows = [Self.prompt("u"), image, Self.reply("r1"), Self.footer("t1"), Self.reply("r2"), Self.footer("t2", Self.woke)]
        let out = Self.fold(rows).map(\.id)
        #expect(out == ["u", "turn-fold-u", "r1", "turn-gallery-u", "r2"])
    }
}

/// #1508: the incremental fold equals the reference pass, and its change hint stays true.
@MainActor @Suite(.timeLimit(.minutes(1))) struct TurnFoldInsertionTests {
    typealias T = IncrementalTranscriptTests
    typealias Driver = T.Driver

    /// Scripted session with folds opened and closed on the way: the output equals the reference and the table's
    /// patch from its hint makes the same list as comparing every item.
    @Test func theOutputFollowsTheReferenceAndItsHintHolds() {
        var driver = Driver()
        let transcript = IncrementalTranscript(showingActivity: true, groupingToolCalls: true)
        let insertion = TurnFoldInsertion()
        var open: Set<String> = []
        var previous: TranscriptRows?
        var patched = 0
        func step(_ events: AgentEvent..., running: Bool = true, sourceLocation: SourceLocation = #_sourceLocation) {
            driver.activity = AgentActivity(isTurnActive: running)
            for event in events { driver.apply(event) }
            driver.publish()
            let rows = insertion.rows(driver.build(transcript), isExpanded: { open.contains($0) }, isTurnActive: running)
            let reference = TurnFolding.rows(driver.reference(showingActivity: true, groupingToolCalls: true),
                                             isExpanded: { open.contains($0) }, isTurnActive: running)
            #expect(Array(rows) == reference, sourceLocation: sourceLocation)
            if let previous, let changes = rows.changes, changes.previous == previous.generation {
                for index in 0 ..< min(changes.stablePrefix, rows.count, previous.count) {
                    #expect(rows[index].id == previous[index].id, sourceLocation: sourceLocation)
                    if rows[index] != previous[index] {
                        #expect(changes.changed.contains(index), "row \(index) changed unflagged", sourceLocation: sourceLocation)
                    }
                }
                if changes.stablePrefix > 0 { patched += 1 }
            }
            previous = rows
        }
        step(T.user("u0"))
        step(T.start("m0"), T.block("m0", 0, T.tool("c0")))
        step(T.result("c0"), T.start("m1"), T.block("m1", 0, .text("")), T.delta("m1", 0, "looking"))
        step(T.start("m2"), T.block("m2", 0, T.tool("c1")))
        step(T.result("c1", error: true), T.start("m3"), T.block("m3", 0, .text("")), T.delta("m3", 0, "done"))
        open.insert("turn-fold-u0#live")
        step(T.delta("m3", 0, " now"))
        step(T.turn(), running: false)
        open.insert("turn-fold-u0")
        step(running: false)
        step(T.user("u1"))
        step(T.start("m4"), T.block("m4", 0, T.tool("c2")))
        open.remove("turn-fold-u0")
        step(T.result("c2"), T.start("m5"), T.block("m5", 0, .text("")), T.delta("m5", 0, "ok"))
        step(T.turn(error: true), running: false)
        step(T.user("u2"))
        step(T.start("m6"), T.block("m6", 0, .text("")), T.delta("m6", 0, "chat"))
        step(T.turn(), running: false)
        // A background task's notification wakes the agent: a turn of its own under the last prompt, opened and closed.
        step(T.start("m7"), T.block("m7", 0, T.tool("c3")))
        step(T.result("c3"), T.start("m8"), T.block("m8", 0, .text("")), T.delta("m8", 0, "woke"))
        step(T.turn(), running: false)
        let woken = previous.flatMap { rows in
            rows.lazy.compactMap { if case .turnFold(let fold) = $0, fold.isWoken { fold.id } else { nil } }.first
        }
        #expect(woken != nil)
        if let woken {
            open.insert(woken)
            step(running: false)
            open.remove(woken)
            step(running: false)
        }
        step(.conversationCleared, running: false)
        // The second and third turns patch (the first starts at row 0: folding it again keeps no prefix).
        #expect(patched >= 5)
    }

    /// The running turn's start arriving after its rows refolds the last turn alone (#1668).
    @Test func aTurnStartArrivingLaterRefoldsTheLiveTurn() {
        typealias F = TurnFoldingTests
        let rows = [F.prompt("u0"), F.tool("a"), F.reply("r0"), F.prompt("u1"), F.reply("r1"), F.footer("t1"), F.live("b")]
        let base = TodoCardInsertionTests.base(rows, generation: 9_300_101, changes: nil)
        let insertion = TurnFoldInsertion()
        let first = insertion.rows(base, isExpanded: { _ in false }, isTurnActive: true)
        let started = insertion.rows(base, isExpanded: { _ in false }, isTurnActive: true, turnStartedAt: F.at)
        #expect(F.folds(Array(started)).last?.startedAt == F.at)
        #expect(started.changes == TranscriptRowChanges(previous: first.generation, stablePrefix: 3, changed: []))
    }

    /// The same base and folds again is the same output (the table compares nothing); a fold toggled is a new one whose
    /// hint keeps the turns above it.
    @Test func theSameInputIsTheSameOutputAndAToggleKeepsTheTurnsAbove() {
        typealias F = TurnFoldingTests
        let rows = [F.prompt("u0"), F.tool("a"), F.reply("r0"), F.prompt("u1"), F.tool("b"), F.reply("r1")]
        let base = TodoCardInsertionTests.base(rows, generation: 9_300_001, changes: nil)
        let insertion = TurnFoldInsertion()
        var open: Set<String> = []
        let first = insertion.rows(base, isExpanded: { open.contains($0) }, isTurnActive: false)
        let again = insertion.rows(base, isExpanded: { open.contains($0) }, isTurnActive: false)
        #expect(again.generation == first.generation)
        open.insert("turn-fold-u1")
        let opened = insertion.rows(base, isExpanded: { open.contains($0) }, isTurnActive: false)
        #expect(Array(opened) == F.fold(rows, open: open))
        #expect(opened.changes == TranscriptRowChanges(previous: first.generation, stablePrefix: 3, changed: []))
    }
}

/// #1508: the fold's line: its words, trailing counts, toggle over the whole line and the hover text.
@MainActor @Suite(.timeLimit(.minutes(1))) struct TurnFoldLayoutTests {
    typealias L = StatusRowLayoutTests

    static func fold(live: Bool = false, failed: Int = 0, changes: ToolSummary.ChangeCounts? = nil) -> TurnFold {
        TurnFold(promptID: "u", anchorID: "u", isWoken: false, isLive: live, isExpanded: false, startedAt: TurnFoldingTests.start,
                 result: TurnFoldingTests.ok,
                 at: TurnFoldingTests.at, steps: 12, changes: changes, failed: failed)
    }

    /// A running turn's time ticks after "Working" from the prompt's send (the cell draws it); a finished one says it.
    @Test func aRunningFoldTicksFromThePrompt() throws {
        func slots(_ fold: TurnFold) throws -> [ElapsedSlot] {
            try L.layout(.turnFold(fold)).pieces.flatMap(\.layout.decorations).compactMap {
                if case .elapsed(let slot) = $0 { slot } else { nil }
            }
        }
        let live = try slots(Self.fold(live: true))
        #expect(live.map(\.start) == [TurnFoldingTests.start])
        #expect(live.allSatisfy { !$0.rightAligned })
        #expect(try slots(Self.fold()).isEmpty)
    }

    @Test func itReadsTheTurnAndTogglesItsKey() throws {
        let row = try L.layout(.turnFold(Self.fold(failed: 1, changes: .init(added: 40, removed: 3))))
        #expect(L.texts(row).first == "Worked for 4m 12s")
        #expect(Set(L.texts(row)).isSuperset(of: ["12 steps", "+40", "−3", "1 failed"]))
        let toggle = try #require(row.regions.first { $0.kind == .toggle })
        #expect(toggle.key == "turn-fold-u" && toggle.id == "turn-fold-u")
        #expect(toggle.text == "Worked for 4m 12s, 12 steps, +40 −3, 1 failed")
        #expect(row.folds.map(\.key) == ["turn-fold-u"])
        let tips = row.pieces.flatMap(\.layout.decorations).compactMap { if case .toolTip(_, let text) = $0 { text } else { nil } }
        #expect(tips.count == 1 && tips[0].hasPrefix("Finished "))
    }

    /// All its work in view (#1668): the same line without a toggle, its counts where they are with one.
    @Test func aFoldThatOpensNothingIsAPlainLine() throws {
        var fold = Self.fold(live: true)
        let opening = try L.layout(.turnFold(fold))
        fold.opens = false
        let row = try L.layout(.turnFold(fold))
        #expect(row.folds.isEmpty && !row.regions.contains { $0.kind == .toggle })
        #expect(row.regions.map(\.id) == ["turn-fold-u#live"])
        #expect(L.texts(row) == L.texts(opening) && row.height(expanded: false) == opening.height(expanded: false))
        #expect(TranscriptItem.row(.turnFold(fold)).contentVersion != TranscriptItem.row(.turnFold(Self.fold(live: true))).contentVersion)
    }

    /// The diff tells a fold that changed (opened, more steps, a failure) from one that didn't.
    @Test func itsContentVersionFollowsWhatItDraws() {
        func version(_ fold: TurnFold) -> Int { TranscriptItem.row(.turnFold(fold)).contentVersion }
        let fold = Self.fold(failed: 1, changes: .init(added: 1, removed: 2))
        #expect(version(fold) == version(Self.fold(failed: 1, changes: .init(added: 1, removed: 2))))
        #expect(version(fold) != version(Self.fold(failed: 2, changes: .init(added: 1, removed: 2))))
        #expect(version(fold) != version(Self.fold(live: true, failed: 1, changes: .init(added: 1, removed: 2))))
    }

    @Test func aRunningTurnSaysItWorks() throws {
        let row = try L.layout(.turnFold(Self.fold(live: true)))
        #expect(L.texts(row).first == "Working")
        #expect(row.id == "turn-fold-u#live")
        #expect(!L.texts(row).contains { $0.contains("failed") })
    }
}

/// #1508: opening or closing a turn fold makes the host update again (rows come and go), not re-measure a row.
@MainActor @Suite(.timeLimit(.minutes(1))) struct TurnFoldHostTests {
    @Test func aFoldToggleRefoldsAndOtherTogglesDoNot() {
        let core = TranscriptHostCore()
        var refolds = 0
        core.onTurnFoldToggle = { refolds += 1 }
        core.rowState.toggle("turn-fold-u", default: false)
        core.rowState.toggle("turn-fold-u#live", default: false)
        core.rowState.toggle("group-a", default: false)
        #expect(refolds == 2)
        typealias F = TurnFoldingTests
        let rows = TranscriptRows([F.prompt("u"), F.tool("a"), F.reply("r")])
        #expect(core.foldTurns(rows, isTurnActive: false).map(\.id) == ["u", "turn-fold-u", "a", "r"])
        // No fold hides a row before the first prompt, nor one of a turn the shown rows have no fold for.
        _ = core.foldTurns(TranscriptRows([F.tool("x"), F.prompt("u"), F.tool("a"), F.reply("r")]), isTurnActive: false)
        #expect(core.foldHiding("x") == nil && core.foldHiding("gone") == nil)
        #expect(core.foldHiding("a") == nil, "no rows applied: no fold shown")
        core.close()
    }

    /// Opening or closing a fold plays its change from under its line by what the document grew or shrank; nothing under
    /// Reduce Motion, nor for an update that isn't a toggle.
    @Test func aFoldTogglePlaysItsChange() throws {
        typealias H = TranscriptHostCoreTests
        typealias F = TurnFoldingTests
        let (core, viewport) = H.pinnedAtBottom()
        var rows = TranscriptRows([F.prompt("u"), F.tool("a"), F.reply("r")])
        let refold = { _ = H.update(core, Array(core.foldTurns(rows, isTurnActive: false))) }
        core.onTurnFoldToggle = { refold() }
        refold()
        viewport.drain()
        #expect(viewport.foldSlides.isEmpty)
        let top = viewport.top(ofItem: try #require(core.indexByID["r"]))
        core.rowState.toggle("turn-fold-u", default: false)
        #expect(core.rows.map(\.id) == ["u", "turn-fold-u", "a", "r"], "opened: the call shows")
        let grown = viewport.top(ofItem: try #require(core.indexByID["r"])) - top
        let slide = try #require(viewport.foldSlides.last)
        #expect(grown > 0 && slide.growth == grown && slide.top == top)
        #expect(slide.duration == Motion.toggleDuration(reduceMotion: false))
        core.rowState.toggle("turn-fold-u", default: false)
        #expect(viewport.foldSlides.last?.growth == -grown)
        rows.append(H.text("s"))
        refold()
        core.reduceMotionOverride = true
        core.rowState.toggle("turn-fold-u", default: false)
        #expect(viewport.foldSlides.count == 2)
        core.close()
    }
}

/// #1520: with the display off a slide's animation never completes; the core's clock ends it, so its rows show again.
@MainActor @Suite(.timeLimit(.minutes(1))) struct TurnFoldSlideEndTests {
    typealias H = TranscriptHostCoreTests
    typealias F = TurnFoldingTests

    private func opened() async -> (TranscriptHostCore, H.FakeViewport, ManualClock) {
        let (core, viewport) = H.pinnedAtBottom()
        let clock = ManualClock()
        core.foldSlideClock = clock
        let rows = TranscriptRows([F.prompt("u"), F.tool("a"), F.reply("r")])
        let refold = { [unowned core] in _ = H.update(core, Array(core.foldTurns(rows, isTurnActive: false))) }
        core.onTurnFoldToggle = refold
        refold()
        viewport.drain()
        core.rowState.toggle("turn-fold-u", default: false)
        await clock.waitForSleepers(1)
        return (core, viewport, clock)
    }

    @Test func aSlideWhoseAnimationNeverCompletesEnds() async {
        let (core, viewport, clock) = await opened()
        clock.advance(by: .seconds(Motion.toggleDuration))
        #expect(await staysFalse(for: .milliseconds(100)) { !viewport.foldSlidePlays }, "cut before its animation could end it")
        clock.advance(by: TranscriptHostCore.foldSlideGrace)
        #expect(await waitFor { !viewport.foldSlidePlays })
        core.close()
    }

    @Test func anEarlierSlidesTimerNeverEndsALaterOne() async {
        let (core, viewport, clock) = await opened()
        clock.advance(by: .seconds(Motion.toggleDuration))
        let first = core.foldSlideEnd
        core.rowState.toggle("turn-fold-u", default: false)
        #expect(viewport.foldSlides.count == 2)
        await first?.value
        await clock.waitForSleepers(1)
        clock.advance(by: TranscriptHostCore.foldSlideGrace)
        #expect(await staysFalse(for: .milliseconds(100)) { !viewport.foldSlidePlays })
        clock.advance(by: .seconds(Motion.toggleDuration))
        #expect(await waitFor { !viewport.foldSlidePlays })
        core.close()
    }

    /// Another agent, or the host going away: the slide ends at once and nothing waits.
    @Test(arguments: [true, false]) func leavingEndsItAndItsTimer(retargets: Bool) async {
        let (core, viewport, _) = await opened()
        let timer = core.foldSlideEnd
        #expect(timer != nil)
        if retargets { core.retarget() } else { core.close() }
        #expect(!viewport.foldSlidePlays)
        #expect(timer?.isCancelled == true && core.foldSlideEnd == nil)
        core.close()
    }
}

/// #1508: what a fold's change plays: never past the view's bottom, closing the reverse of opening.
@Suite(.timeLimit(.minutes(1))) struct TranscriptFoldSlideTests {
    @Test func theEdgeStopsAtTheViewsBottom() throws {
        let short = try #require(TranscriptFoldSlide(top: 100, viewBottom: 500, width: 300, growth: 60))
        #expect(short.strip == CGRect(x: 0, y: 100, width: 300, height: 400))
        #expect(short.uncovered(ended: false).height == 0 && short.uncovered(ended: true).height == 60)
        #expect(short.moved(ended: false).minY == 0 && short.moved(ended: true).minY == 60)
        let tall = try #require(TranscriptFoldSlide(top: 100, viewBottom: 500, width: 300, growth: 9000))
        #expect(tall.moved(ended: true).minY == 400)
        let closing = try #require(TranscriptFoldSlide(top: 100, viewBottom: 500, width: 300, growth: -60))
        #expect(closing.uncovered(ended: false) == short.uncovered(ended: true))
        #expect(closing.moved(ended: true) == short.moved(ended: false))
    }

    @Test func nothingInViewPlaysNothing() {
        #expect(TranscriptFoldSlide(top: 500, viewBottom: 500, width: 300, growth: 60) == nil)
        #expect(TranscriptFoldSlide(top: 100, viewBottom: 500, width: 300, growth: 0) == nil)
    }
}
