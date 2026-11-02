import Foundation
import PercolatorClient
import Testing
@testable import PercolatorUI

struct StatusGlyphTests {
    typealias State = SidebarModel.GlyphState

    @Test func everyStateHasItsOwnAccessibilityLabel() {
        let labels = State.allCases.map { String(localized: StatusGlyphStyle(state: $0, selected: false).label) }
        #expect(Set(labels).count == State.allCases.count, "\(labels)")
        #expect(labels.allSatisfy { !$0.isEmpty })
    }

    /// Colour is never the only cue: no two drawn states share a shape and colour, and only idle draws nothing.
    @Test func everyStateHasItsOwnShapeAndColour() {
        let pairs = State.allCases.map { state -> String in
            let style = StatusGlyphStyle(state: state, selected: false)
            return "\(style.shape)/\(style.tone)"
        }
        #expect(Set(pairs).count == State.allCases.count, "\(pairs)")
        #expect(StatusGlyphStyle(state: .idle, selected: false).shape == .none)
        for state in State.allCases where state != .idle {
            #expect(StatusGlyphStyle(state: state, selected: false).shape != .none, "\(state)")
        }
    }

    @Test func statesMatchTheDesign() {
        func style(_ state: State) -> StatusGlyphStyle { StatusGlyphStyle(state: state, selected: false) }
        #expect(style(.working).shape == .spinner && style(.working).tone == .green)
        #expect(style(.creating).shape == .spinner && style(.creating).tone == .gray)
        #expect(style(.waitingApproval).tone == .orange && style(.waitingQuestion).tone == .orange)
        #expect(style(.waitingApproval).shape != style(.waitingQuestion).shape)
        #expect(style(.unread).shape == .dot && style(.unread).tone == .blue)
        #expect(style(.limited).tone == .purple)
        #expect(style(.stopped).tone == .red)
        #expect(style(.missing).tone == .gray)
    }

    /// Selected rows invert: spinners, dots and the other glyphs turn white; waiting glyphs turn yellow with a dark mark.
    @Test func selectionInvertsTheGlyph() {
        for state in State.allCases where state != .idle {
            let selected = StatusGlyphStyle(state: state, selected: true)
            let unselected = StatusGlyphStyle(state: state, selected: false)
            #expect(selected.shape == unselected.shape, "\(state)")
            let waiting = state == .waitingApproval || state == .waitingQuestion
            #expect(selected.tone == (waiting ? .yellowOnDark : .white), "\(state)")
        }
    }
}
