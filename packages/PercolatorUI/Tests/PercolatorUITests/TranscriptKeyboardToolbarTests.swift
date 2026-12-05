#if os(macOS)
import AppKit
import Foundation
import Testing
@testable import PercolatorUI

/// #200: with Full Keyboard Access on, a drawn message row is a key view: Tab and Shift-Tab reach its toolbar's buttons,
/// the focused button shows the toolbar, Space or Return presses it. A click still never takes focus (#106).
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct TranscriptKeyboardToolbarTests {
    typealias Chrome = TranscriptChromeTests
    typealias Rows = TranscriptDrawnRowsTests
    typealias Prompts = PromptRowLayoutTests
    typealias Links = TranscriptDrawnLinkTests
    typealias Probe = TranscriptRenderTests.Probe

    static let rows: [TranscriptRow] = [Prompts.prompt("hi"), Links.reply, .thinking(id: "t", text: "hm", isStreaming: false)]

    /// The transcript with Full Keyboard Access `on`, a text field under it as the window's other key view (the composer's
    /// stand-in), focused.
    static func probe(keyboardAccess on: Bool = true) async throws -> (Probe, NSTextField) {
        let (probe, _) = await Chrome.probe(rows)
        let coordinator = try #require(probe.coordinator)
        coordinator.fullKeyboardAccess = { on }
        let field = NSTextField(frame: CGRect(x: 0, y: 0, width: 200, height: 22))
        probe.host.addSubview(field)
        probe.window.autorecalculatesKeyViewLoop = true
        probe.window.makeFirstResponder(field)
        coordinator.refreshChrome()
        return (probe, field)
    }

    static func key(_ characters: String, code: UInt16, shift: Bool = false, in window: NSWindow) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: shift ? [.shift] : [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }

    static func tab(_ cell: TranscriptDrawnCell, shift: Bool = false) throws {
        let window = try #require(cell.window)
        cell.keyDown(with: try key(shift ? "\u{19}" : "\t", code: 48, shift: shift, in: window))
    }

    /// Shift-Tab through the window's key view loop (SwiftUI's: it stops at the table, never the field added here) until
    /// a drawn cell has focus, the table's hand-over landing on the next turn.
    static func shiftTabIntoTheTranscript(_ probe: Probe, steps: Int = 4) async -> TranscriptDrawnCell? {
        probe.window.makeFirstResponder(nil)
        for _ in 0 ..< steps {
            probe.window.selectPreviousKeyView(nil)
            await probe.settle()
            if let cell = probe.window.firstResponder as? TranscriptDrawnCell { return cell }
        }
        return nil
    }

    /// The overlay's keyboard focus once the model took it (it changes on the next turn, never inside an update).
    static func focus(_ probe: Probe, settledTo expected: MessageStripKeyFocus?) async -> MessageStripKeyFocus? {
        await probe.settle { probe.coordinator?.chromeModel.keyboardFocus == expected }
        return probe.coordinator?.chromeModel.keyboardFocus
    }

    static func enabledIDs(_ cell: TranscriptDrawnCell) -> [String] {
        (cell.messageActions?() ?? []).filter(\.isEnabled).map(\.id)
    }

    // MARK: Key view loop

    @Test func messageRowsAreKeyViewsOnlyWithFullKeyboardAccess() async throws {
        let (probe, _) = try await Self.probe(keyboardAccess: false)
        let coordinator = try #require(probe.coordinator)
        let cells = Rows.drawnCells(probe)
        let reply = try #require(cells["reply"]), prompt = try #require(cells["p"]), thought = try #require(cells["t"])
        #expect(!reply.keyboardCapable && !prompt.keyboardCapable)
        #expect(probe.table?.canBecomeKeyView == false)
        #expect(await Self.shiftTabIntoTheTranscript(probe) == nil, "no row is reached without Full Keyboard Access")

        coordinator.fullKeyboardAccess = { true }
        #expect(reply.keyboardCapable && prompt.keyboardCapable)
        #expect(!thought.keyboardCapable, "a row with no toolbar takes no keyboard focus")
        #expect(!reply.canBecomeKeyView, "rows are never in the window's own loop: only the table hands them focus")
        #expect(probe.table?.canBecomeKeyView == true, "the table is the window's key view, handing focus to a row")
        #expect(!reply.acceptsFirstResponder, "outside key view selection a row refuses focus")
    }

    /// Shift-Tab enters the last message row at its last button, and its toolbar shows with that button focused.
    @Test func shiftTabEntersARowAtItsLastButtonAndShowsItsToolbar() async throws {
        let (probe, _) = try await Self.probe()
        let coordinator = try #require(probe.coordinator)
        let cell = try #require(await Self.shiftTabIntoTheTranscript(probe))
        #expect(cell.rowLayout?.id == "reply")
        let last = try #require(Self.enabledIDs(cell).last)
        #expect(cell.keyboardAction == last)
        let expected = MessageStripKeyFocus(rowID: "reply", actionID: last)
        #expect(await Self.focus(probe, settledTo: expected) == expected)
        await probe.settle { coordinator.chrome.reports["reply"]?.isShown == true }
        #expect(coordinator.chrome.reports["reply"]?.isShown == true, "the focused row's toolbar shows")
        #expect(Chrome.itemIDs(Chrome.strip(cell)).contains("message-action-\(last)-reply"))
        let items = Chrome.strip(cell)?.accessibilityChildren()?.compactMap { $0 as? TranscriptDrawnCell.StripItemElement } ?? []
        #expect(items.filter { $0.isAccessibilityFocused() }.map { $0.accessibilityIdentifier() } == ["message-action-\(last)-reply"],
                "the focused button reads focused")
    }

    /// Tab walks the row's buttons, then leaves it; the toolbar's focus goes with it.
    @Test func tabWalksTheButtonsThenLeavesTheRow() async throws {
        let (probe, _) = try await Self.probe()
        let coordinator = try #require(probe.coordinator)
        let cell = try #require(await Self.shiftTabIntoTheTranscript(probe))
        let ids = Self.enabledIDs(cell)
        // Back to the first button, then forward through all of them.
        for _ in 1 ..< ids.count { try Self.tab(cell, shift: true) }
        #expect(cell.keyboardAction == ids.first)
        for id in ids.dropFirst() {
            try Self.tab(cell)
            #expect(cell.keyboardAction == id)
            #expect(await Self.focus(probe, settledTo: .init(rowID: "reply", actionID: id))?.actionID == id)
        }
        var left: [Bool] = []
        coordinator.chrome.leaveTable = { _, forward in left.append(forward) }
        try Self.tab(cell)
        #expect(left == [true], "past the last row's last button Tab leaves the table forward")
        let prompt = try #require(Rows.drawnCells(probe)["p"])
        prompt.takeKeyboardFocus(forward: true)
        #expect(probe.window.firstResponder === prompt && prompt.keyboardAction == Self.enabledIDs(prompt).first)
        #expect(cell.keyboardAction == nil, "the reply's focus went")
        let promptFocus = MessageStripKeyFocus(rowID: "p", actionID: try #require(Self.enabledIDs(prompt).first))
        #expect(await Self.focus(probe, settledTo: promptFocus) == promptFocus)
        try Self.tab(prompt, shift: true)
        #expect(left == [true, false], "past the first row's first button Shift-Tab leaves the table backward")
    }

    /// Tab past a row's last button enters the next message row in view at its first button; Shift-Tab past a row's
    /// first button enters the previous one at its last.
    @Test func tabPastARowEntersTheNextMessageRow() async throws {
        let (probe, _) = try await Self.probe()
        let reply = try #require(await Self.shiftTabIntoTheTranscript(probe))
        for _ in Self.enabledIDs(reply) { try Self.tab(reply, shift: true) }
        let prompt = try #require(probe.window.firstResponder as? TranscriptDrawnCell)
        #expect(prompt.rowLayout?.id == "p", "Shift-Tab past the reply's first button: the prompt above")
        #expect(prompt.keyboardAction == Self.enabledIDs(prompt).last)
        #expect(reply.keyboardAction == nil)
        let promptFocus = MessageStripKeyFocus(rowID: "p", actionID: try #require(Self.enabledIDs(prompt).last))
        #expect(await Self.focus(probe, settledTo: promptFocus) == promptFocus)
        for _ in Self.enabledIDs(prompt) { try Self.tab(prompt) }
        #expect(probe.window.firstResponder === reply, "Tab past the prompt's last button: the reply below")
        #expect(reply.keyboardAction == Self.enabledIDs(reply).first)
    }

    /// A row focused any other way (a restore, the window's own loop) focuses no button until Tab or Shift-Tab enters it;
    /// handed focus again while focused, a row enters afresh.
    @Test func aRowFocusedOtherwiseEntersOnTab() async throws {
        let (probe, _) = try await Self.probe()
        let prompt = try #require(Rows.drawnCells(probe)["p"])
        probe.window.makeFirstResponder(prompt)
        #expect(probe.window.firstResponder === prompt)
        #expect(prompt.keyboardAction == nil, "a direct focus focuses no button")
        try Self.tab(prompt)
        #expect(prompt.keyboardAction == Self.enabledIDs(prompt).first)
        let reply = try #require(Rows.drawnCells(probe)["reply"])
        probe.window.makeFirstResponder(reply)
        #expect(reply.keyboardAction == nil)
        reply.takeKeyboardFocus(forward: false)
        #expect(reply.keyboardAction == Self.enabledIDs(reply).last, "handed focus while focused: enters afresh")
    }

    @Test func spacePressesTheFocusedButton() async throws {
        let (probe, _) = try await Self.probe()
        let copied = TranscriptDrawnCodeTests.Copied()
        probe.model.pasteboard = MessagePasteboard { copied.strings.append($0) }
        await probe.settle()
        let cell = try #require(await Self.shiftTabIntoTheTranscript(probe))
        let ids = Self.enabledIDs(cell)
        for _ in 1 ..< ids.count { try Self.tab(cell, shift: true) }
        #expect(cell.keyboardAction == "copy")
        cell.keyDown(with: try Self.key(" ", code: 49, in: probe.window))
        #expect(copied.strings == ["See [the docs](https://example.com/docs) for more."])
        #expect(probe.window.firstResponder === cell, "pressing keeps the focus")
    }

    // MARK: Clicks (#106)

    /// With Full Keyboard Access on, a click through the window still never makes a row first responder.
    @Test func aClickNeverFocusesAMessageRow() async throws {
        let (probe, _) = try await Self.probe()
        let cell = try #require(Rows.drawnCells(probe)["reply"])
        let responder = probe.window.firstResponder
        #expect(!cell.acceptsFirstResponder)
        let point = CGPoint(x: cell.bounds.midX, y: cell.bounds.minY + 4)
        probe.window.sendEvent(try TranscriptDrawnSelectionTests.event(.leftMouseDown, at: point, in: cell))
        probe.window.sendEvent(try TranscriptDrawnSelectionTests.event(.leftMouseUp, at: point, in: cell))
        #expect(probe.window.firstResponder === responder)
        #expect(cell.keyboardAction == nil)
    }

    // MARK: What dangles

    /// Another agent shown: no row keeps the toolbar's keyboard focus.
    @Test func anotherAgentClearsTheKeyboardFocus() async throws {
        let (probe, _) = try await Self.probe()
        let coordinator = try #require(probe.coordinator)
        let cell = try #require(await Self.shiftTabIntoTheTranscript(probe))
        let focus = MessageStripKeyFocus(rowID: "reply", actionID: try #require(cell.keyboardAction))
        #expect(await Self.focus(probe, settledTo: focus) == focus)
        coordinator.resetChrome()
        #expect(coordinator.chromeModel.keyboardFocus == focus, "never inside the update")
        #expect(await Self.focus(probe, settledTo: nil) == nil)
    }

    /// The focused cell reused for another row: the old row's focus is dropped, the new row's toolbar not focused.
    @Test func reusingTheFocusedCellDropsItsFocus() async throws {
        let (probe, _) = try await Self.probe()
        let coordinator = try #require(probe.coordinator)
        let cell = try #require(await Self.shiftTabIntoTheTranscript(probe))
        let prompt = try #require(Rows.drawnCells(probe)["p"]?.rowLayout)
        cell.show(prompt)
        #expect(cell.keyboardAction == nil)
        #expect(coordinator.chromeModel.keyboardFocus != nil, "the model changes on the next turn, never inside an update")
        #expect(await Self.focus(probe, settledTo: nil) == nil)
        // Tab from a focused cell with no focused button enters the shown row afresh.
        try Self.tab(cell)
        #expect(cell.keyboardAction == Self.enabledIDs(cell).first)
    }

    /// Losing focus some other way (a click in the composer) drops the toolbar's focus.
    @Test func resigningDropsTheFocus() async throws {
        let (probe, field) = try await Self.probe()
        let cell = try #require(await Self.shiftTabIntoTheTranscript(probe))
        probe.window.makeFirstResponder(field)
        #expect(cell.keyboardAction == nil)
        #expect(await Self.focus(probe, settledTo: nil) == nil)
    }

    // MARK: Edges

    /// The table took focus but has no row to hand it to by the next turn (Full Keyboard Access went off, the rows
    /// went): focus moves on out of the table instead of staying on it.
    @Test func aHandOverWithNoRowLeavesTheTable() async throws {
        let (probe, _) = try await Self.probe()
        let coordinator = try #require(probe.coordinator)
        let table = try #require(probe.table)
        var left: [Bool] = []
        coordinator.chrome.leaveTable = { _, forward in left.append(forward) }
        probe.window.makeFirstResponder(table)
        coordinator.fullKeyboardAccess = { false }
        await probe.settle { !left.isEmpty }
        #expect(left == [true])
    }

    /// ⌃⇥ and ⌃⇧⇥ (the keys that move focus out of any view) leave the transcript from any button; Space or Return with
    /// ⌘, ⌃ or ⌥ presses nothing.
    @Test func controlTabLeavesTheTranscriptAndModifiedSpacePressesNothing() async throws {
        let (probe, _) = try await Self.probe()
        let coordinator = try #require(probe.coordinator)
        let copied = TranscriptDrawnCodeTests.Copied()
        probe.model.pasteboard = MessagePasteboard { copied.strings.append($0) }
        await probe.settle()
        var left: [Bool] = []
        coordinator.chrome.leaveTable = { _, forward in left.append(forward) }
        let prompt = try #require(Rows.drawnCells(probe)["p"])
        prompt.takeKeyboardFocus(forward: true)
        let window = probe.window
        let controlTab = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.control], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48))
        prompt.keyDown(with: controlTab)
        #expect(left == [true], "⌃⇥ from the prompt (not its last row) leaves the table")
        let controlShiftTab = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.control, .shift], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "\u{19}", charactersIgnoringModifiers: "\u{19}", isARepeat: false, keyCode: 48))
        prompt.keyDown(with: controlShiftTab)
        #expect(left == [true, false])
        #expect(prompt.keyboardAction == "copy")
        for flags in [NSEvent.ModifierFlags.command, .control, .option] {
            let space = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
            prompt.keyDown(with: space)
        }
        #expect(copied.strings.isEmpty)
    }

    /// The focused row scrolled out of view: Tab past it enters the rows in view (the first; Shift-Tab the last) rather
    /// than leaving the table past them.
    @Test func tabFromARowOutOfViewEntersTheRowsInView() async throws {
        let (probe, _) = try await Self.probe()
        let coordinator = try #require(probe.coordinator)
        var left: [Bool] = []
        coordinator.chrome.leaveTable = { _, forward in left.append(forward) }
        let away = TranscriptDrawnCell(frame: .zero)
        coordinator.keyboardLeft(away, forward: true)
        #expect((probe.window.firstResponder as? TranscriptDrawnCell)?.rowLayout?.id == "p")
        coordinator.keyboardLeft(away, forward: false)
        let reply = try #require(probe.window.firstResponder as? TranscriptDrawnCell)
        #expect(reply.rowLayout?.id == "reply")
        #expect(reply.keyboardAction == Self.enabledIDs(reply).last)
        #expect(left.isEmpty)
    }

    /// The focused button went away (disabled, or the row's actions changed): focus moves to an enabled one when the row
    /// is shown again, never a stale id that presses nothing.
    @Test func aFocusedButtonThatGoesAwayMovesToAnEnabledOne() async throws {
        let (probe, _) = try await Self.probe()
        let reply = try #require(await Self.shiftTabIntoTheTranscript(probe))
        let ids = Self.enabledIDs(reply)
        let kept = try #require(ids.first)
        let actions = reply.messageActions
        reply.messageActions = { (actions?() ?? []).filter { $0.id == kept } }
        reply.revalidateKeyboardFocus()
        #expect(reply.keyboardAction == kept)
        reply.messageActions = { [] }
        reply.revalidateKeyboardFocus()
        #expect(reply.keyboardAction == nil, "no enabled button: none focused")
    }
}
#endif
