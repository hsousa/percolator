import Foundation
import PercolatorProtocol
import Testing

@testable import PercolatorUI

/// The composer's ↑/↓ prompt history (#613): edges, the draft, edited entries, the queue first, pickers.
@Suite(.timeLimit(.minutes(1))) struct ComposerHistoryTests {
    private typealias Edge = ComposerCaretEdge
    private static let entries = ["three", "two\nlines", "one"]
    private static let middle = Edge(onFirstLine: false, onLastLine: false, atStart: false, atEnd: false)
    private static let firstLine = Edge(onFirstLine: true, onLastLine: false, atStart: false, atEnd: false)
    private static let lastLine = Edge(onFirstLine: false, onLastLine: true, atStart: false, atEnd: false)
    private static let start = Edge(onFirstLine: true, onLastLine: false, atStart: true, atEnd: false)
    private static let empty = Edge(onFirstLine: true, onLastLine: true, atStart: true, atEnd: true)
    /// A multi-line text's end: on the last line, not the first.
    private static let multiEnd = Edge(onFirstLine: false, onLastLine: true, atStart: false, atEnd: true)

    /// ↑ engages only on the first visual line or an empty composer; ↓ only while navigating. Elsewhere the caret moves.
    @Test func arrowsEngageOnlyAtTheEdges() {
        var history = ComposerHistory()
        #expect(history.older(current: "a\nb", caret: Self.middle, entries: Self.entries) == .ignore)
        #expect(history.older(current: "a\nb", caret: Self.lastLine, entries: Self.entries) == .ignore)
        #expect(history.newer(current: "a\nb", caret: Self.lastLine) == .ignore, "↓ with nothing recalled is the caret's")
        #expect(history.older(current: "a\nb", caret: Self.firstLine, entries: Self.entries) == .show("three"))
        var fresh = ComposerHistory()
        #expect(fresh.older(current: "", caret: Self.empty, entries: Self.entries) == .show("three"))
        var none = ComposerHistory()
        #expect(none.older(current: "", caret: Self.empty, entries: []) == .ignore, "no history: nothing happens")
    }

    /// ↑ steps older, ↓ newer; ↓ past the newest restores the draft that was there; the oldest stays.
    @Test func stepsAndRestoresTheDraft() {
        var history = ComposerHistory()
        #expect(history.older(current: "draft", caret: .end, entries: Self.entries) == .show("three"))
        // A recalled multi-line entry's caret lands at its end: the next ↑ still moves straight on.
        #expect(history.older(current: "three", caret: .end, entries: Self.entries) == .show("two\nlines"))
        #expect(history.older(current: "two\nlines", caret: Self.multiEnd, entries: Self.entries) == .show("one"))
        #expect(history.older(current: "one", caret: .end, entries: Self.entries) == .stay)
        #expect(history.newer(current: "one", caret: .end) == .show("two\nlines"))
        // Inside a recalled multi-line entry ↓ moves the caret until it reaches the last line.
        #expect(history.newer(current: "two\nlines", caret: Self.firstLine) == .ignore)
        #expect(history.newer(current: "two\nlines", caret: Self.multiEnd) == .show("three"))
        #expect(history.newer(current: "three", caret: .end) == .show("draft"))
        #expect(history.newer(current: "draft", caret: .end) == .ignore, "back at the draft ↓ is the caret's")
    }

    /// An edited recalled entry keeps its working copy (↓ then ↑ returns the edit) and moves on only from the very start
    /// (↑) or end (↓) of the box.
    @Test func editedEntriesKeepTheirWorkingCopy() {
        var history = ComposerHistory()
        _ = history.older(current: "", caret: Self.empty, entries: Self.entries)
        _ = history.older(current: "three", caret: .end, entries: Self.entries)
        // Edited on its first line, caret not at the start: the caret's.
        #expect(history.older(current: "two\nlines!", caret: Self.firstLine, entries: Self.entries) == .ignore)
        #expect(history.older(current: "two\nlines!", caret: Self.start, entries: Self.entries) == .show("one"))
        #expect(history.newer(current: "one", caret: .end) == .show("two\nlines!"))
        #expect(history.newer(current: "two\nlines!", caret: Self.lastLine) == .ignore, "edited: only from the very end")
        #expect(history.newer(current: "two\nlines!", caret: Self.multiEnd) == .show("three"))
        #expect(history.older(current: "three", caret: .end, entries: Self.entries) == .show("two\nlines!"))
        // An edit with an attachment chip keeps its token, so the chip comes back with it.
        #expect(history.newer(current: "[Image #1] two\nlines!", caret: Self.multiEnd) == .show("three"))
        #expect(history.older(current: "three", caret: .end, entries: Self.entries) == .show("[Image #1] two\nlines!"))
    }

    /// Edits are kept until a send: back at the draft and up again, the edit is still there.
    @Test func editsSurviveReturningToTheDraftUntilASend() {
        var history = ComposerHistory()
        _ = history.older(current: "", caret: Self.empty, entries: Self.entries)
        #expect(history.newer(current: "three?", caret: .end) == .show(""))
        #expect(history.older(current: "", caret: Self.empty, entries: Self.entries) == .show("three?"))
        history.reset()
        #expect(history.older(current: "", caret: Self.empty, entries: Self.entries) == .show("three"))
        #expect(history.newer(current: "three", caret: .end) == .show(""), "the draft at the new start")
    }

    /// A conversation that changed under the navigation (a prompt sent from another window) starts it over: the kept
    /// copies belonged to other entries.
    @Test func aChangedHistoryStartsOver() {
        var history = ComposerHistory()
        _ = history.older(current: "", caret: Self.empty, entries: Self.entries)
        _ = history.newer(current: "three?", caret: .end)
        #expect(history.older(current: "", caret: Self.empty, entries: ["four"] + Self.entries) == .show("four"))
    }

    /// Past the oldest loaded entry with older conversation on the daemon: load it, then the same key steps on.
    @Test func loadsOlderPastTheOldestLoaded() {
        var history = ComposerHistory()
        #expect(history.older(current: "", caret: Self.empty, entries: [], hasOlder: true) == .loadOlder)
        #expect(history.older(current: "", caret: Self.empty, entries: ["a"], hasOlder: true) == .show("a"))
        #expect(history.older(current: "a", caret: .end, entries: ["a"], hasOlder: true) == .loadOlder)
        #expect(history.older(current: "a", caret: .end, entries: ["a", "b"], hasOlder: false) == .show("b"))
        #expect(history.older(current: "b", caret: .end, entries: ["a", "b"], hasOlder: false) == .stay)
    }

    /// ↑ on an empty composer takes the newest queued prompt first (it becomes the draft); with text, or nothing queued,
    /// it goes to the sent history.
    @Test func takesTheQueueFirst() {
        var history = ComposerHistory()
        #expect(history.older(current: "", caret: Self.empty, entries: Self.entries, newestQueued: "q2") == .takeQueued("q2"))
        // The taken prompt is now the draft: ↑ on its first line goes into the history, ↓ past the newest restores it.
        #expect(history.older(current: "queued", caret: .end, entries: Self.entries, newestQueued: "q1") == .show("three"))
        #expect(history.newer(current: "three", caret: .end) == .show("queued"))
        history.reset()
        #expect(history.older(current: "", caret: Self.empty, entries: Self.entries, newestQueued: "q1") == .takeQueued("q1"))
    }

    /// A draft holding attachments keeps the arrows: a recalled prompt would be sent with the strip's items.
    @Test func attachmentsInTheDraftHoldTheArrows() {
        var history = ComposerHistory()
        #expect(history.older(current: "look", caret: .end, entries: Self.entries, holdsAttachments: true) == .ignore)
        #expect(history.older(current: "", caret: Self.empty, entries: Self.entries) == .show("three"))
        // An attach while an entry shows: the arrows stay the caret's until it is sent or removed.
        #expect(history.older(current: "three", caret: .end, entries: Self.entries, holdsAttachments: true) == .ignore)
        #expect(history.newer(current: "three", caret: .end, holdsAttachments: true) == .ignore)
    }

    /// Emptying the box while navigating starts over: ↑ takes the queue or the newest entry, never stores "" as a copy.
    @Test func emptyingTheBoxStartsOver() {
        var history = ComposerHistory()
        _ = history.older(current: "draft", caret: .end, entries: Self.entries)
        _ = history.older(current: "three", caret: .end, entries: Self.entries)
        #expect(history.older(current: "", caret: Self.empty, entries: Self.entries, newestQueued: "q") == .takeQueued("q"))
        #expect(!history.isNavigating)
        #expect(history.older(current: "", caret: Self.empty, entries: Self.entries) == .show("three"))
        #expect(history.older(current: "three", caret: .end, entries: Self.entries) == .show("two\nlines"), "no empty copy kept")
        #expect(history.newer(current: "two\nlines", caret: Self.multiEnd) == .show("three"))
        #expect(history.newer(current: "three", caret: .end) == .show(""), "the emptied box is the draft now")
    }

    /// Open pickers (the slash popover) keep the arrows.
    @Test func anOpenPickerKeepsTheArrows() {
        var history = ComposerHistory()
        #expect(history.older(current: "", caret: Self.empty, entries: Self.entries, pickerOpen: true) == .ignore)
        _ = history.older(current: "", caret: Self.empty, entries: Self.entries)
        #expect(history.newer(current: "three", caret: .end, pickerOpen: true) == .ignore)
    }

    /// The field's caret edge from visual lines: "ab\ncd" laid out as lines at y 10 (offsets 0...2) and 30 (3...5).
    @Test func caretEdgeFromVisualLines() {
        let lineY: (Int) -> CGFloat? = { $0 <= 2 ? 10 : 30 }
        func edge(_ selection: Range<Int>) -> Edge { Edge.measure(selection: selection, length: 5, lineMidY: lineY) }
        #expect(edge(0..<0) == Edge(onFirstLine: true, onLastLine: false, atStart: true, atEnd: false))
        #expect(edge(1..<1) == Self.firstLine)
        #expect(edge(4..<4) == Self.lastLine)
        #expect(edge(5..<5) == Edge(onFirstLine: false, onLastLine: true, atStart: false, atEnd: true))
        #expect(edge(1..<4) == Edge(onFirstLine: true, onLastLine: true, atStart: false, atEnd: false), "a selection's ends")
        #expect(Edge.measure(selection: 0..<0, length: 0, lineMidY: { _ in nil }) == Self.empty)
        let unknown = Edge.measure(selection: 2..<2, length: 5) { _ in nil }
        #expect(!unknown.onFirstLine && !unknown.onLastLine, "no layout: the caret's")
    }

    /// The queued prompt ↑ takes: the newest (last in send order), under queue Edit's gates.
    @Test func queuedForHistoryFollowsEditsGates() {
        let queue = PromptQueue(items: [
            QueuedPrompt(id: "old", text: "a", queuedAt: .distantPast), QueuedPrompt(id: "new", text: "b", queuedAt: .distantPast),
        ])
        #expect(AgentSurfaceRules.queuedForHistory(queue, composerEmpty: true, locked: nil) == "new")
        #expect(AgentSurfaceRules.queuedForHistory(queue, composerEmpty: false, locked: nil) == nil)
        #expect(AgentSurfaceRules.queuedForHistory(queue, composerEmpty: true, locked: .providerUnavailable) == nil, "locked")
        #expect(AgentSurfaceRules.queuedForHistory(PromptQueue(), composerEmpty: true, locked: nil) == nil)
        // #1644: a message made from page notes can't be taken back; the newest typed one is.
        var noted = queue
        noted.items[noted.items.count - 1].notes = PromptNotes(notes: [PromptNote(id: "n", text: "red", target: .unknown("x"))])
        #expect(AgentSurfaceRules.queuedForHistory(noted, composerEmpty: true, locked: nil) == queue.items.dropLast().last?.id)
        #expect(AgentSurfaceRules.queuedForHistory(nil, composerEmpty: true, locked: nil) == nil)
    }
}
