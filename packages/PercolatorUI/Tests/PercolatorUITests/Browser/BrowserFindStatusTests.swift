import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct BrowserFindStatusTests {
    @Test func itNamesTheMatchOrSaysThereIsNone() {
        #expect(BrowserFindStatus.text(nil) == nil)
        #expect(BrowserFindStatus.text(BrowserFound(count: 0, active: 0)) == "Not found")
        #expect(BrowserFindStatus.text(BrowserFound(count: 3, active: 2)) == "2 of 3")
    }

    @Test func stepsNeedTextAndSomewhereToGo() {
        #expect(!BrowserFindStatus.canStep(text: "", nil))
        #expect(BrowserFindStatus.canStep(text: "a", nil))
        #expect(!BrowserFindStatus.canStep(text: "a", BrowserFound(count: 0, active: 0)))
        #expect(BrowserFindStatus.canStep(text: "a", BrowserFound(count: 1, active: 1)))
    }
}
