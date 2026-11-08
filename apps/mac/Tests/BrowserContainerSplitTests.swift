import AppKit
import Testing
@testable import Percolator_Dev

@Suite(.timeLimit(.minutes(1))) struct BrowserContainerSplitTests {
    private let bounds = NSRect(x: 0, y: 0, width: 800, height: 600)

    @Test func aBottomInspectorKeepsItsHeightAndThePageTakesTheRest() {
        let split = BrowserContainerView.split(
            bounds, inspector: NSRect(x: 0, y: 0, width: 500, height: 200), page: NSRect(x: 0, y: 200, width: 500, height: 300)
        )
        #expect(split.inspector == NSRect(x: 0, y: 0, width: 800, height: 200))
        #expect(split.page == NSRect(x: 0, y: 200, width: 800, height: 400))
    }

    @Test func aRightInspectorKeepsItsWidth() {
        let split = BrowserContainerView.split(
            bounds, inspector: NSRect(x: 300, y: 0, width: 200, height: 500), page: NSRect(x: 0, y: 0, width: 300, height: 500)
        )
        #expect(split.inspector == NSRect(x: 600, y: 0, width: 200, height: 600))
        #expect(split.page == NSRect(x: 0, y: 0, width: 600, height: 600))
    }

    @Test func aLeftInspectorKeepsItsWidth() {
        let split = BrowserContainerView.split(
            bounds, inspector: NSRect(x: 0, y: 0, width: 200, height: 500), page: NSRect(x: 200, y: 0, width: 300, height: 500)
        )
        #expect(split.inspector == NSRect(x: 0, y: 0, width: 200, height: 600))
        #expect(split.page == NSRect(x: 200, y: 0, width: 600, height: 600))
    }

    @Test func anInspectorLargerThanTheTabIsCappedToIt() {
        let split = BrowserContainerView.split(
            NSRect(x: 0, y: 0, width: 800, height: 100),
            inspector: NSRect(x: 0, y: 0, width: 800, height: 300), page: NSRect(x: 0, y: 300, width: 800, height: 300)
        )
        #expect(split.inspector.height == 100)
        #expect(split.page.height == 0)
    }
}
