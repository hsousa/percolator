import Foundation
import Observation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// The per-agent surface state object (ADR 0016, #791).
@MainActor @Suite(.timeLimit(.minutes(1))) struct AgentSurfaceStateTests {
    /// Whether `change` invalidates an observer of `read`.
    private func invalidates(_ state: AgentSurfaceState, reading read: (AgentSurfaceState) -> Void, change: () -> Void) -> Bool {
        nonisolated(unsafe) var fired = false
        withObservationTracking { read(state) } onChange: { fired = true }
        change()
        return fired
    }

    /// Where a test's composer text lives: no draft, writes dropped.
    private static let target = ComposerModel.Target(draft: nil, initialText: "", write: { _ in })

    private func text(_ state: AgentSurfaceState) -> String { state.composer.text(in: Self.target) }

    @Test func aNewStateAsksForNothing() {
        let state = AgentSurfaceState()
        #expect(state.followRequest == 0)
        #expect(state.jumpRequest == 0)
        #expect(text(state) == "")
    }

    @Test func followAndJumpBumpOnlyTheirOwnRequest() {
        let state = AgentSurfaceState()
        state.follow()
        state.follow()
        #expect(state.followRequest == 2)
        #expect(state.jumpRequest == 0)
        state.jump()
        #expect(state.followRequest == 2)
        #expect(state.jumpRequest == 1)
    }

    @Test func aTakeAnsweredWithNothingChangesNothing() {
        let state = AgentSurfaceState()
        #expect(state.insert(taking: nil, in: Self.target) == false)
        #expect(text(state) == "")
        #expect(state.insert(taking: QueueTaken(text: "kept"), in: Self.target))
        #expect(state.insert(taking: nil, in: Self.target) == false)
        #expect(text(state) == "kept")
    }

    /// #792: a take is applied to the agent's composer model at once, composer shown or not, so it is never lost and
    /// the same text taken twice lands twice.
    @Test func eachTakeLandsInTheComposerModelOnce() {
        let state = AgentSurfaceState()
        #expect(state.insert(taking: QueueTaken(text: "second"), in: Self.target))
        #expect(text(state) == "second")
        #expect(state.insert(taking: QueueTaken(text: "second"), in: Self.target))
        #expect(text(state) == "second\n\nsecond")
    }

    /// The transcript reads the requests: a composer change must not re-run it, nor a request the composer's readers.
    @Test func aChangeInvalidatesOnlyItsOwnReaders() {
        let state = AgentSurfaceState()
        #expect(invalidates(state, reading: { _ = $0.followRequest }, change: { state.follow() }))
        #expect(invalidates(state, reading: { _ = $0.jumpRequest }, change: { state.jump() }))
        #expect(invalidates(state, reading: { _ = self.text($0) }, change: { state.insert(taking: QueueTaken(text: "x"), in: Self.target) }))
        #expect(!invalidates(state, reading: { _ = self.text($0) }, change: { state.follow(); state.jump() }))
        #expect(!invalidates(state, reading: { _ = $0.followRequest }, change: { state.jump(); state.insert(taking: QueueTaken(text: "y"), in: Self.target) }))
        #expect(!invalidates(state, reading: { _ = $0.jumpRequest }, change: { state.follow() }))
    }

    /// A panel's composer.insert (#1425) is held, counted, and taken once; it joins on the same line.
    @Test func aPanelInsertIsHeldUntilTakenAndJoinsTheTextInline() {
        let state = AgentSurfaceState()
        let agent = AgentID(host: HostID(rawValue: "h"), local: "a")
        #expect(state.takeInsertions().isEmpty)
        state.insert(PanelComposerInsert(agentID: agent, content: .text("See #12")))
        state.insert(PanelComposerInsert(agentID: agent, content: .text("and #13")))
        #expect(state.insertionRequest == 2)
        #expect(text(state) == "", "nothing lands before the surface takes it")
        let held = state.takeInsertions()
        #expect(held.map(\.text) == ["See #12", "and #13"] && held.allSatisfy(\.inline))
        #expect(state.takeInsertions().isEmpty)
        for insertion in held { state.composer.restore(insertion, in: Self.target) }
        #expect(text(state) == "See #12 and #13")
        #expect(invalidates(state, reading: { _ = $0.insertionRequest }, change: {
            state.insert(PanelComposerInsert(agentID: agent, content: .text("x")))
        }))
    }

    @Test func aPanelFileInsertIsOneChipForTheStrip() {
        let info = AttachmentInfo(id: AttachmentID(hashing: Data([1])), name: "a.swift", kind: .file, mimeType: "text/plain", size: 1)
        let insertion = ComposerInsertion.panel(
            PanelComposerInsert(agentID: AgentID(host: HostID(rawValue: "h"), local: "a"), content: .attachment(info)))
        #expect(insertion.text == "[File #1]" && insertion.inline)
        #expect(insertion.attachments == [PromptAttachment(number: 1, id: info.id, info: info)])
        #expect(ComposerState.text(appending: "x", current: "") == "x")
        #expect(ComposerState.text(appending: "x", current: "look ") == "look x")
        #expect(ComposerState.text(appending: "x", current: "look") == "look x")
        #expect(ComposerState.text(appending: "x", current: "look\n") == "look\nx")
    }

    @Test func aPanelFileInsertJoinsADraftsStripAfterItsItems() {
        let draft = ComposerModelTests.draft(text: "look")
        let state = AgentSurfaceState()
        let target = ComposerModel.Target(draft: draft, initialText: "", write: { _ in })
        let first = AttachmentInfo(id: AttachmentID(hashing: Data([1])), name: "a.png", kind: .image, mimeType: "image/png", size: 1)
        #expect(draft.attachStored(first) == nil)
        let info = AttachmentInfo(id: AttachmentID(hashing: Data([2])), name: "b.swift", kind: .file, mimeType: "text/plain", size: 1)
        state.composer.restore(.panel(PanelComposerInsert(agentID: ComposerModelTests.agent, content: .attachment(info))), in: target)
        #expect(draft.attachments.items.map(\.name) == ["a.png", "b.swift"])
        #expect(draft.text.hasSuffix(" [File #2]"))
    }

    /// Two agents' states (or two windows' for one agent) share nothing.
    @Test func statesAreIndependent() {
        let (one, other) = (AgentSurfaceState(), AgentSurfaceState())
        one.follow()
        one.jump()
        one.insert(taking: QueueTaken(text: "x"), in: Self.target)
        #expect(other.followRequest == 0)
        #expect(other.jumpRequest == 0)
        #expect(text(other) == "")
        #expect(one.composer !== other.composer)
    }
}
