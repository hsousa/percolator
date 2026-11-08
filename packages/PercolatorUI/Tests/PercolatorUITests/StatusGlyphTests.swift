import Foundation
import PercolatorClient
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
        #expect(style(.unread).shape == .dot && style(.unread).tone == .blue)
        #expect(style(.limited).tone == .purple)
        #expect(style(.stopped).tone == .red)
        #expect(style(.missing).tone == .gray)
    }
}
