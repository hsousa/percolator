import Foundation
import Testing
import PercolatorClient
import PercolatorProtocol
@testable import PercolatorUI

/// When and where a panel tab shows the person's run going (#1487).
@MainActor @Suite(.timeLimit(.minutes(1))) struct PanelRunIndicatorTests {
    static func toolbar() throws -> [PanelToolbarItem] {
        try PanelPresentationTests.decode([PanelToolbarItem].self, #"""
        [{"kind":"segmented","id":"s","options":[{"value":"a","title":"A"}]},{"kind":"search","id":"q"}]
        """#)
    }

    @Test func itShowsOnlyWhileThePersonsRunGoesAndAfterADelay() throws {
        let tree = try PanelPresentationTests.tree()
        #expect(PanelRunIndicator.place(showing: false, state: .tree(tree, banner: nil), toolbarDrawn: true) == nil)
        #expect(PanelRunIndicator.place(showing: true, state: .tree(tree, banner: nil), toolbarDrawn: true) == .toolbar)
        #expect(PanelRunIndicator.delay > .zero)
    }

    @Test func itSitsInTheToolbarWhenOneDrawsElseInTheCorner() throws {
        let tree = try PanelPresentationTests.tree()
        let error = PanelRunError(message: "boom", at: Date(timeIntervalSince1970: 0))
        #expect(PanelRunIndicator.place(showing: true, state: .tree(tree, banner: error), toolbarDrawn: false) == .corner)
        // Retry on a first run that failed.
        #expect(PanelRunIndicator.place(showing: true, state: .failed(error), toolbarDrawn: false) == .corner)
    }

    @Test func nothingShowsWhereTheTabCannotRerunOrSpinsAlready() {
        let states: [PanelBodyState] = [
            .loading, .unavailable("gone"), .approval(PanelApproval(panel: "p", path: "/p", hash: "h")),
            .problem(.notFound, message: "gone"),
        ]
        for state in states {
            #expect(PanelRunIndicator.place(showing: true, state: state, toolbarDrawn: true) == nil)
        }
    }

    @Test func theToolbarDrawsInThePanelUnlessEmptyOrAllInTheNavigationBar() throws {
        let items = try Self.toolbar()
        #expect(PanelRunIndicator.toolbarDrawn(items: items, compactInline: nil))
        #expect(PanelRunIndicator.toolbarDrawn(items: items, compactInline: [0]))
        #expect(!PanelRunIndicator.toolbarDrawn(items: items, compactInline: []))
        #expect(!PanelRunIndicator.toolbarDrawn(items: [], compactInline: nil))
        #expect(!PanelRunIndicator.toolbarDrawn(items: nil, compactInline: nil))
    }
}
