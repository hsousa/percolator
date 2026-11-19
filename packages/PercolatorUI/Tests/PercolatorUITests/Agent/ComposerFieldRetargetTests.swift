#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import PercolatorUI

/// A kept composer field handed another agent's text (ADR 0016, #792): `ComposerFieldSync` and the AppKit coordinator.
@MainActor @Suite(.timeLimit(.minutes(1))) struct ComposerFieldRetargetTests {
    // MARK: Rules

    @Test func anOwnerChangeLoadsEverythingAndForgetsUndo() {
        let plan = ComposerFieldSync.plan(ownerChanged: true, textRequested: false, selectionRequested: false, composing: false)
        #expect(plan == .init(discardsComposition: false, loadsText: true, loadsSelection: true, forgetsUndo: true))
    }

    @Test func anOwnerChangeDropsAComposition() {
        let plan = ComposerFieldSync.plan(ownerChanged: true, textRequested: false, selectionRequested: false, composing: true)
        #expect(plan == .init(discardsComposition: true, loadsText: true, loadsSelection: true, forgetsUndo: true))
    }

    @Test func theSameOwnerKeepsTheRulesItHad() {
        // A stale binding waits for an open composition; a request drops it; the selection loads only when asked.
        #expect(ComposerFieldSync.plan(ownerChanged: false, textRequested: false, selectionRequested: true, composing: true)
            == .init(discardsComposition: false, loadsText: false, loadsSelection: false, forgetsUndo: false))
        #expect(ComposerFieldSync.plan(ownerChanged: false, textRequested: true, selectionRequested: false, composing: true)
            == .init(discardsComposition: true, loadsText: true, loadsSelection: false, forgetsUndo: false))
        #expect(ComposerFieldSync.plan(ownerChanged: false, textRequested: false, selectionRequested: true, composing: false)
            == .init(discardsComposition: false, loadsText: true, loadsSelection: true, forgetsUndo: false))
    }

    // MARK: Coordinator

    final class Owner {}

    private let one = Owner()
    private let other = Owner()

    private func view(_ text: String, selection: ComposerSelection? = nil, owner: Owner) -> ComposerTextView {
        ComposerTextView(
            text: .constant(text), selection: .constant(selection ?? .end(of: text)), owner: owner,
            placeholder: "", isDisabled: false, chipStyles: [:], focus: .constant(false), onSubmit: {}, onKey: { _ in false })
    }

    private func coordinator(for stand: ComposerBehaviourStand) -> ComposerTextView.Coordinator {
        let coordinator = ComposerTextView.Coordinator()
        coordinator.field = stand.field
        stand.field.delegate = coordinator
        return coordinator
    }

    /// Types `text` at the caret as one undo group (the field's undo manager is the coordinator's).
    private func type(_ text: String, in field: ComposerNSTextView) {
        let undo = field.undoManager
        undo?.groupsByEvent = false
        undo?.beginUndoGrouping()
        field.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        undo?.endUndoGrouping()
    }

    /// Undo after a switch does nothing to the shown agent's text, even when both agents hold the same text.
    @Test func undoAfterASwitchNeverReachesTheOtherAgentsTyping() {
        let stand = ComposerBehaviourStand("")
        defer { stand.close() }
        let coordinator = coordinator(for: stand)
        coordinator.update(from: view("", owner: one))
        type("same", in: stand.field)
        #expect(stand.field.undoManager?.canUndo == true)
        coordinator.update(from: view("same", owner: other))
        #expect(stand.field.undoManager?.canUndo == false)
        stand.field.undoManager?.undo()
        #expect(stand.field.modelText == "same")
    }

    @Test func theSameOwnerKeepsItsUndo() {
        let stand = ComposerBehaviourStand("")
        defer { stand.close() }
        let coordinator = coordinator(for: stand)
        coordinator.update(from: view("", owner: one))
        type("abc", in: stand.field)
        coordinator.update(from: view("abc", owner: one))
        #expect(stand.field.undoManager?.canUndo == true)
    }

    /// An open composition is dropped on a switch, never committed into the other agent's text.
    @Test func aSwitchDropsTheComposition() {
        let stand = ComposerBehaviourStand("")
        defer { stand.close() }
        let coordinator = coordinator(for: stand)
        coordinator.update(from: view("ab", owner: one))
        stand.field.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(stand.field.hasMarkedText())
        // The other agent holds what the field last pushed (the composing text): not a request, yet it must drop it.
        let pushed = stand.field.modelText
        coordinator.update(from: view(pushed, owner: other))
        #expect(!stand.field.hasMarkedText())
        #expect(stand.field.modelText == pushed)
    }

    /// Each agent's selection is loaded on a switch, even when it equals what was last synced.
    @Test func aSwitchLoadsTheAgentsSelection() {
        let stand = ComposerBehaviourStand("")
        defer { stand.close() }
        let coordinator = coordinator(for: stand)
        let start = ComposerSelection(range: 0..<0)
        coordinator.update(from: view("abcd", selection: start, owner: one))
        #expect(stand.field.modelSelection == start)
        // The other agent's caret is where this one's was: the text replaced under it must not move it to the end.
        coordinator.update(from: view("wxyz", selection: start, owner: other))
        #expect(stand.field.modelText == "wxyz")
        #expect(stand.field.modelSelection == start)
    }
}
#endif
