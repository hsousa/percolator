/// What the composer's text view does with an update from SwiftUI (both twins: AppKit and UIKit `ComposerTextView`, #1075).
/// A kept field is one text view for every agent (ADR 0016, #792): handed another agent's state (`ownerChanged`), it
/// drops an open input-method composition, loads that agent's text and selection even when equal to what it shows, and
/// starts a fresh undo history, so nothing typed, composed or undoable crosses agents.
enum ComposerFieldSync {
    struct Plan: Equatable {
        /// Drop the open composition first: its end would write its text back over the request.
        var discardsComposition: Bool
        /// Load the binding's text into the field (else a composition is open and the binding is stale: wait for it).
        var loadsText: Bool
        /// Load the binding's selection too (only with the text).
        var loadsSelection: Bool
        /// A fresh undo history whatever the text (a changed text forgets it anyway: its offsets no longer apply).
        var forgetsUndo: Bool
    }

    /// `textRequested`/`selectionRequested`: the binding differs from what the field last synced (SwiftUI's request, it
    /// wins over a composition); `composing`: the field holds marked text.
    static func plan(ownerChanged: Bool, textRequested: Bool, selectionRequested: Bool, composing: Bool) -> Plan {
        let discards = composing && (ownerChanged || textRequested)
        let loads = !composing || discards
        return Plan(
            discardsComposition: discards, loadsText: loads, loadsSelection: loads && (ownerChanged || selectionRequested),
            forgetsUndo: ownerChanged)
    }
}
