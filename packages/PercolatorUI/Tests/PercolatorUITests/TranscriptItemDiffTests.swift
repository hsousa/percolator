import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct TranscriptItemDiffTests {
    private func text(_ id: String, _ body: String = "x", streaming: Bool = false) -> TranscriptItem {
        .row(.text(id: id, text: body, isStreaming: streaming))
    }

    private func list(_ ids: [String]) -> [TranscriptItem] { ids.map { text($0) } + [.bottom] }

    @Test func itemsAddsEndsAndIds() {
        let rows: [TranscriptRow] = [.text(id: "a", text: "x", isStreaming: false)]
        let with = TranscriptItem.items(rows: rows, showsLoadEarlier: true)
        #expect(with.map(\.id) == ["transcript-load-earlier", "a", "transcript-bottom"])
        #expect(TranscriptItem.items(rows: rows, showsLoadEarlier: false).map(\.id) == ["a", "transcript-bottom"])
        #expect(TranscriptItem.items(rows: [], showsLoadEarlier: false) == [.bottom])
        #expect(TranscriptItem.loadEarlier.contentVersion == TranscriptItem.bottom.contentVersion)
    }

    @Test func unchangedIsEmpty() {
        let items = list(["a", "b"])
        let diff = TranscriptItemDiff.between(items, items)
        #expect(diff.isEmpty)
        #expect(!diff.isFullReplace)
        #expect(TranscriptItemDiff.between([], []).isEmpty)
    }

    @Test func append() {
        let diff = TranscriptItemDiff.between(list(["a", "b"]), list(["a", "b", "c"]))
        #expect(diff.inserted == IndexSet(integer: 2))
        #expect(diff.removed.isEmpty)
        #expect(diff.reloaded.isEmpty)
        #expect(!diff.isFullReplace)
    }

    @Test func prepend() {
        let diff = TranscriptItemDiff.between(list(["b", "c"]), list(["a", "b", "c"]))
        #expect(diff.inserted == IndexSet(integer: 0))
        #expect(diff.removed.isEmpty)
        #expect(!diff.isFullReplace)
    }

    @Test func middleInsert() {
        let diff = TranscriptItemDiff.between(list(["a", "c"]), list(["a", "b", "c"]))
        #expect(diff.inserted == IndexSet(integer: 1))
        #expect(diff.removed.isEmpty)
    }

    @Test func removal() {
        let diff = TranscriptItemDiff.between(list(["a", "b", "c"]), list(["a", "c"]))
        #expect(diff.removed == IndexSet(integer: 1))
        #expect(diff.inserted.isEmpty)
        #expect(!diff.isFullReplace)
    }

    @Test func reloadOnContentChange() {
        let old = [text("a"), text("b", "hi", streaming: true), .bottom]
        let new = [text("a"), text("b", "hi there", streaming: true), .bottom]
        let diff = TranscriptItemDiff.between(old, new)
        #expect(diff.reloaded == IndexSet(integer: 1))
        #expect(diff.inserted.isEmpty && diff.removed.isEmpty)
    }

    @Test func anAgentNoticeReloadsWhenItsLevelOrTextChanges() {
        func notice(_ level: AgentNoticeLevel, _ text: String) -> TranscriptItem {
            .row(.agentNotice(id: "item-1", AgentNotice(id: "n", level: level, text: text)))
        }
        let base = notice(.warning, "careful")
        #expect(base.contentVersion == notice(.warning, "careful").contentVersion)
        #expect(base.contentVersion != notice(.error, "careful").contentVersion)
        #expect(base.contentVersion != notice(.warning, "careful!").contentVersion)
        #expect(base.contentVersion != TranscriptItem.row(.notice(id: "item-1", .string("careful"))).contentVersion)
        #expect(TranscriptItemDiff.between([base, .bottom], [notice(.info, "careful"), .bottom]).reloaded == IndexSet(integer: 0))
    }

    /// Reload indexes are in the new list, after inserts above them.
    @Test func reloadIndexesAreNewIndexesAfterAnInsert() {
        let old = [text("a"), text("b"), .bottom]
        let new = [text("x"), text("a"), text("b", "changed"), .bottom]
        let diff = TranscriptItemDiff.between(old, new)
        #expect(diff.inserted == IndexSet(integer: 0))
        #expect(diff.reloaded == IndexSet(integer: 2))
        #expect(diff.removed.isEmpty)
    }

    /// And after removals above them (removed stays in old indexes).
    @Test func reloadIndexesAreNewIndexesAfterARemoval() {
        let old = [text("a"), text("b"), text("c"), .bottom]
        let new = [text("a"), text("c", "changed"), .bottom]
        let diff = TranscriptItemDiff.between(old, new)
        #expect(diff.removed == IndexSet(integer: 1))
        #expect(diff.reloaded == IndexSet(integer: 1))
        #expect(diff.inserted.isEmpty)
    }

    @Test func streamingFlagChangeReloads() {
        let diff = TranscriptItemDiff.between([text("a", "x", streaming: true), .bottom], [text("a", "x"), .bottom])
        #expect(diff.reloaded == IndexSet(integer: 0))
    }

    @Test func loadEarlierAppearsAndGoes() {
        let rows: [TranscriptRow] = [.text(id: "a", text: "x", isStreaming: false)]
        let without = TranscriptItem.items(rows: rows, showsLoadEarlier: false)
        let with = TranscriptItem.items(rows: rows, showsLoadEarlier: true)
        let appears = TranscriptItemDiff.between(without, with)
        #expect(appears.inserted == IndexSet(integer: 0))
        #expect(!appears.isFullReplace)
        let goes = TranscriptItemDiff.between(with, without)
        #expect(goes.removed == IndexSet(integer: 0))
        #expect(!goes.isFullReplace)
    }

    @Test func fullReplaceWhenNothingShared() {
        let diff = TranscriptItemDiff.between([text("a"), text("b")], [text("c"), text("d"), text("e")])
        #expect(diff.isFullReplace)
        #expect(diff.removed == IndexSet(integersIn: 0..<2))
        #expect(diff.inserted == IndexSet(integersIn: 0..<3))
    }

    @Test func fullReplaceWhenOrderChanges() {
        #expect(TranscriptItemDiff.between(list(["a", "b"]), list(["b", "a"])).isFullReplace)
    }

    @Test func emptyToNonEmptyAndBack() {
        #expect(TranscriptItemDiff.between([], list(["a"])).isFullReplace)
        #expect(TranscriptItemDiff.between(list(["a"]), []).isFullReplace)
    }

    private func rows(_ ids: [String]) -> [TranscriptRow] { ids.map { .text(id: $0, text: "x", isStreaming: false) } }

    @Test func realListsWithDisjointRowsAreFullReplace() {
        let old = TranscriptItem.items(rows: rows(["a", "b"]), showsLoadEarlier: true)
        let new = TranscriptItem.items(rows: rows(["c", "d"]), showsLoadEarlier: true)
        #expect(TranscriptItemDiff.between(old, new).isFullReplace)
    }

    @Test func realListsWithReorderedRowsAreFullReplace() {
        let old = TranscriptItem.items(rows: rows(["a", "b"]), showsLoadEarlier: true)
        let new = TranscriptItem.items(rows: rows(["b", "a"]), showsLoadEarlier: true)
        #expect(TranscriptItemDiff.between(old, new).isFullReplace)
    }

    @Test func realListsWithToggledLoadEarlierAreNotFullReplace() {
        let r = rows(["a", "b"])
        let diff = TranscriptItemDiff.between(TranscriptItem.items(rows: r, showsLoadEarlier: false),
                                              TranscriptItem.items(rows: r, showsLoadEarlier: true))
        #expect(!diff.isFullReplace)
        #expect(diff.inserted == IndexSet(integer: 0))
    }

    @Test func emptyRowSetsAreNotFullReplaceButFirstRowsAre() {
        let none = TranscriptItem.items(rows: [], showsLoadEarlier: false)
        let diff = TranscriptItemDiff.between(none, TranscriptItem.items(rows: [], showsLoadEarlier: true))
        #expect(!diff.isFullReplace)
        #expect(TranscriptItemDiff.between(none, TranscriptItem.items(rows: rows(["a"]), showsLoadEarlier: false)).isFullReplace)
    }

    @Test func duplicateIDsOnEitherSideAreFullReplace() {
        let dup = [text("a"), text("a"), .bottom]
        #expect(TranscriptItemDiff.between(list(["a", "b"]), dup).isFullReplace)
        #expect(TranscriptItemDiff.between(dup, list(["a", "b"])).isFullReplace)
    }

    @Test func theSendTimeChangesVersion() {
        let plain = TranscriptItem.row(.text(id: "t", text: "x", isStreaming: false))
        let timed = TranscriptItem.row(.text(id: "t", text: "x", isStreaming: false, sentAt: Date(timeIntervalSince1970: 1)))
        let later = TranscriptItem.row(.text(id: "t", text: "x", isStreaming: false, sentAt: Date(timeIntervalSince1970: 2)))
        #expect(plain.contentVersion != timed.contentVersion)
        #expect(timed.contentVersion != later.contentVersion)
    }

    @Test func toolResultAndChildrenChangeVersion() {
        let running = ToolRow(id: "t", name: "Bash", input: .object([:]), result: nil, children: [])
        let done = ToolRow(id: "t", name: "Bash", input: .object([:]),
                           result: ToolResult(toolUseID: "t", content: "ok", isError: false, truncated: false), children: [])
        let withChild = ToolRow(id: "t", name: "Bash", input: .object([:]), result: nil,
                                children: [.text(id: "c", text: "x", isStreaming: false)])
        #expect(TranscriptItem.row(.tool(running)).contentVersion != TranscriptItem.row(.tool(done)).contentVersion)
        #expect(TranscriptItem.row(.tool(running)).contentVersion != TranscriptItem.row(.tool(withChild)).contentVersion)
        #expect(TranscriptItem.row(.tool(running)).contentVersion == TranscriptItem.row(.tool(running)).contentVersion)
    }

    @Test func pausingAQueuedRowChangesVersion() {
        let prompt = QueuedPrompt(id: "q", text: "x", queuedAt: Date(timeIntervalSince1970: 1))
        let running = TranscriptItem.row(.queued(prompt, paused: false))
        let paused = TranscriptItem.row(.queued(prompt, paused: true))
        #expect(running.contentVersion != paused.contentVersion)
        #expect(running.contentVersion == TranscriptItem.row(.queued(prompt, paused: false)).contentVersion)
        // A queued row never hashes like the prompt it will become.
        let sent = TranscriptItem.row(.prompt(UserMessage(id: "q", text: "x", parentToolUseID: nil)))
        #expect(running.contentVersion != sent.contentVersion)
    }

    @Test func turnLimitChangesVersion() {
        let result = TurnResult(isError: false, subtype: "success", text: nil, durationMs: 1, costUSD: nil)
        let plain = TranscriptItem.row(.turn(id: "u", result, limit: nil))
        let limited = TranscriptItem.row(.turn(id: "u", result, limit: AgentLimit(kind: .session, resetsAt: nil)))
        #expect(plain.contentVersion != limited.contentVersion)
    }
}
