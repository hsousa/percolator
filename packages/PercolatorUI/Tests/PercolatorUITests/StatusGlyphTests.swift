import Foundation
import PercolatorClient
import SwiftUI
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct StatusGlyphTests {
    typealias State = SidebarModel.GlyphState

    @Test func everyStateHasItsOwnAccessibilityLabel() {
        let labels = State.allCases.map { String(localized: StatusGlyphStyle(state: $0).label) }
        #expect(Set(labels).count == State.allCases.count, "\(labels)")
        #expect(labels.allSatisfy { !$0.isEmpty })
    }

    /// Colour is never the only cue: no two drawn states share a shape and colour, and only idle draws nothing.
    @Test func everyStateHasItsOwnShapeAndColour() {
        let pairs = State.allCases.map { state -> String in
            let style = StatusGlyphStyle(state: state)
            return "\(style.shape)/\(style.tone)"
        }
        #expect(Set(pairs).count == State.allCases.count, "\(pairs)")
        #expect(StatusGlyphStyle(state: .idle).shape == .none)
        for state in State.allCases where state != .idle {
            #expect(StatusGlyphStyle(state: state).shape != .none, "\(state)")
        }
    }

    @Test func statesMatchTheDesign() {
        func style(_ state: State) -> StatusGlyphStyle { StatusGlyphStyle(state: state) }
        #expect(style(.working).shape == .spinner && style(.working).tone == .green)
        #expect(style(.creating).shape == .spinner && style(.creating).tone == .gray)
        #expect(style(.waitingApproval).tone == .orange && style(.waitingQuestion).tone == .orange)
        #expect(style(.waitingApproval).shape != style(.waitingQuestion).shape)
        #expect(style(.unread).shape == .symbol("checkmark.circle.fill") && style(.unread).tone == .blue)
        #expect(style(.limited).tone == .purple)
        #expect(style(.stopped).tone == .red)
        #expect(style(.missing).tone == .gray)
        // #698: the agent's report: done ✓ green, blocked ‖ orange, failed ✕ red.
        #expect(style(.done).shape == .symbol("checkmark.circle.fill") && style(.done).tone == .green)
        #expect(style(.blocked).shape == .symbol("pause.circle.fill") && style(.blocked).tone == .orange)
        #expect(style(.failed).shape == .symbol("xmark.circle.fill") && style(.failed).tone == .red)
        // #1120: a hand-off ↩ teal, apart from unread (blue ✓) and done (green ✓).
        #expect(style(.handoff).shape == .symbol("arrow.uturn.left.circle.fill") && style(.handoff).tone == .teal)
        // #747: idle with background work running = the tasks icon, gray.
        #expect(style(.background).shape == .symbol(RunningTasksPresentation.symbol) && style(.background).tone == .gray)
    }

    /// An idle session is a gray circle in the gutter (its kind is in the label); any other state replaces it, and no kind draws nothing.
    @Test func anIdleSessionIsACircleAndAnyStateReplacesIt() {
        let root = StatusGlyphStyle(state: .idle, kind: .root), worktree = StatusGlyphStyle(state: .idle, kind: .worktree)
        #expect(root.shape == .ring && root.tone == .faint)
        #expect(worktree.shape == .ring && worktree.tone == .faint)
        #expect(String(localized: root.label) == "Project root" && String(localized: worktree.label) == "Worktree")
        let stateShapes = State.allCases.map { StatusGlyphStyle(state: $0).shape }
        #expect(!stateShapes.contains(root.shape) && !stateShapes.contains(worktree.shape), "kinds never look like a state")
        for state in State.allCases where state != .idle {
            for kind in [SidebarModel.Kind.root, .worktree] {
                #expect(StatusGlyphStyle(state: state, kind: kind) == StatusGlyphStyle(state: state), "\(state) \(kind)")
            }
        }
    }

    /// #1451: the green tone builds on `statusSuccess`; light mode darkens it locally (sidebar gray).
    @Test func greenToneBuildsOnStatusSuccess() {
        for state in [State.working, .done] {
            let style = StatusGlyphStyle(state: state)
            #expect(style.color(in: .dark) == Color.statusSuccess, "\(state)")
            #expect(style.color(in: .light) == Color.statusSuccess.mix(with: .black, by: 0.25), "\(state)")
        }
    }
}
