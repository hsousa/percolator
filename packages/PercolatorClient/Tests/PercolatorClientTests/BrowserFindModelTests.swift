import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct BrowserFindModelTests {
    /// A page with three matches of anything but "none": the same text steps on.
    @MainActor private final class Page {
        var asked: [String] = []
        var fails = false
        var holds = false
        private var held: [CheckedContinuation<Void, Never>] = []
        private var searched = "", active = 0

        func find(_ text: String, _ back: Bool) async throws -> BrowserFound {
            asked.append(back ? "<\(text)" : text)
            if holds { await withCheckedContinuation { held.append($0) } }
            if fails { throw ProtocolError(code: .browserUnavailable, message: "gone") }
            if text.isEmpty || text == "none" { return BrowserFound(count: 0, active: 0) }
            active = text == searched ? (active + (back ? 1 : 0)) % 3 + 1 : 1
            searched = text
            return BrowserFound(count: 3, active: active)
        }

        func release() {
            holds = false
            for continuation in held { continuation.resume() }
            held = []
        }
    }

    private func make() -> (BrowserFindModel, Page) {
        let page = Page()
        return (BrowserFindModel { try await page.find($0, $1) }, page)
    }

    @Test func typingSearchesAndStepsGoOn() async {
        let (model, page) = make()
        model.show()
        #expect(model.isShown && model.fieldFocusRequests == 1)
        await model.idle()
        #expect(page.asked.isEmpty, "nothing to find yet")
        model.setText("a")
        await model.idle()
        #expect(model.found == BrowserFound(count: 3, active: 1))
        model.step(back: false)
        await model.idle()
        #expect(model.found?.active == 2)
        model.step(back: true)
        await model.idle()
        #expect(model.found?.active == 1)
        #expect(page.asked == ["a", "a", "<a"])
        model.setText("")
        #expect(model.found == nil)
        await model.idle()
        #expect(page.asked.last == "" && model.found == nil, "an empty field ends the search")
    }

    /// Letters typed while the page searches: the last text only, never a step for a text typed back.
    @Test func onlyTheNewestTextIsAskedNext() async {
        let (model, page) = make()
        model.show()
        page.holds = true
        model.setText("a")
        while page.asked.isEmpty { await Task.yield() }
        model.setText("ab")
        model.setText("abc")
        page.release()
        await model.idle()
        #expect(page.asked == ["a", "abc"] && model.found?.active == 1)

        page.holds = true
        model.setText("x")
        while page.asked.count < 3 { await Task.yield() }
        model.setText("xy")
        model.setText("x")
        page.release()
        await model.idle()
        #expect(page.asked == ["a", "abc", "x"] && model.found == BrowserFound(count: 3, active: 1))
    }

    @Test func closingEndsTheSearchAndGivesThePageTheKeys() async {
        let (model, page) = make()
        model.show()
        model.setText("a")
        await model.idle()
        model.close()
        #expect(!model.isShown && model.found == nil && model.pageFocusRequests == 1)
        await model.idle()
        #expect(page.asked == ["a", ""])
        model.close()
        #expect(model.pageFocusRequests == 1, "closed already")
        model.step(back: false)
        await model.idle()
        #expect(model.isShown && model.text == "a" && page.asked == ["a", "", "a"], "⌘G opens it on the last text")
        #expect(model.found != nil)
    }

    @Test func aNewPageOrAFailureClearsTheAnswer() async {
        let (model, page) = make()
        model.show()
        page.holds = true
        model.setText("a")
        while page.asked.isEmpty { await Task.yield() }
        model.pageChanged()
        page.release()
        await model.idle()
        #expect(model.found == nil, "the answer was about the page before")
        model.step(back: false)
        await model.idle()
        #expect(model.found != nil)
        page.fails = true
        model.step(back: false)
        await model.idle()
        #expect(model.found == nil && model.isShown)
    }
}
