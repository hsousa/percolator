import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// The iOS browser's bottom capsule (#1265): what it shows collapsed, and how taps, page touches and page scrolls move
/// it between minimized, collapsed and expanded.
@Suite(.timeLimit(.minutes(1))) struct BrowserCapsuleTests {
    static let tabID = BrowserTabID(host: HostID(rawValue: "h"), local: "t1")

    static func tab(_ url: String) -> BrowserTab { BrowserTab(id: tabID, url: url) }

    static func wheel(_ dy: Double) -> BrowserRemoteInput { .wheel(.init(x: 0.5, y: 0.5, dx: 0, dy: dy, modifiers: 0)) }

    static func mouse(_ type: BrowserRemoteInput.MouseType) -> BrowserRemoteInput {
        .mouse(.init(type: type, button: type == .move ? .none : .left, x: 0.5, y: 0.5, clicks: 1, modifiers: 0))
    }

    // MARK: Title

    @Test func theTitleIsThePagesHostWithoutWwwAndWithItsPort() {
        #expect(BrowserCapsule.title(url: "https://www.example.com/a/b?q=1") == "example.com")
        #expect(BrowserCapsule.title(url: "http://localhost:3000/") == "localhost:3000")
        #expect(BrowserCapsule.title(url: "https://docs.swift.org") == "docs.swift.org")
    }

    @Test func anIPv6HostKeepsItsBracketsBeforeAPort() {
        #expect(BrowserCapsule.title(url: "http://[::1]:3000/") == "[::1]:3000")
        #expect(BrowserCapsule.title(url: "http://[::1]/") == "[::1]")
    }

    @Test func aFileShowsItsNameAndABlankTabNothing() {
        #expect(BrowserCapsule.title(url: "file:///Users/me/site/index.html") == "index.html")
        #expect(BrowserCapsule.title(url: nil) == nil)
        #expect(BrowserCapsule.title(url: "") == nil)
        #expect(BrowserCapsule.title(url: "about:blank") == nil)
    }

    @Test func anAddressWithoutAHostShowsAsItIs() {
        #expect(BrowserCapsule.title(url: "data:text/plain,hi") == "data:text/plain,hi")
    }

    // MARK: Start

    @Test func aNewTabStartsExpandedAndALoadedOneCollapsed() {
        #expect(BrowserCapsule.initial(for: Self.tab("")).mode == .expanded)
        #expect(BrowserCapsule.initial(for: Self.tab("about:blank")).mode == .expanded)
        #expect(BrowserCapsule.initial(for: Self.tab("https://example.com")).mode == .collapsed)
        #expect(BrowserCapsule.initial(for: nil).mode == .expanded)
    }

    // MARK: Tap and collapse

    @Test func aTapExpandsFromEitherSmallerState() {
        var capsule = BrowserCapsule(mode: .collapsed)
        capsule.tap()
        #expect(capsule.mode == .expanded)
        capsule = BrowserCapsule(mode: .minimized)
        capsule.tap()
        #expect(capsule.mode == .expanded)
    }

    @Test func collapseOnlyLeavesTheExpandedState() {
        var capsule = BrowserCapsule(mode: .expanded)
        capsule.collapse()
        #expect(capsule.mode == .collapsed)
        capsule = BrowserCapsule(mode: .minimized)
        capsule.collapse()
        #expect(capsule.mode == .minimized)
    }

    @Test func aNewPageCollapsesTheAddressRowUnlessThePersonIsTyping() {
        var capsule = BrowserCapsule(mode: .expanded)
        capsule.pageChanged(editing: true)
        #expect(capsule.mode == .expanded, "typing an address keeps the row")
        capsule.pageChanged(editing: false)
        #expect(capsule.mode == .collapsed)
        capsule = BrowserCapsule(mode: .minimized)
        capsule.pageChanged(editing: false)
        #expect(capsule.mode == .collapsed, "a new page shows at its top: the capsule comes back")
    }

    @Test func aTouchOnThePageCollapsesTheExpandedCapsule() {
        var capsule = BrowserCapsule(mode: .expanded)
        capsule.pageInput(Self.mouse(.down))
        #expect(capsule.mode == .collapsed)
    }

    @Test func pointerMovesAndKeysChangeNothing() {
        var capsule = BrowserCapsule(mode: .expanded)
        capsule.pageInput(Self.mouse(.move))
        capsule.pageInput(Self.mouse(.up))
        capsule.pageInput(.text("a"))
        #expect(capsule.mode == .expanded)
    }

    // MARK: Scroll

    @Test func scrollingTowardThePageEndShrinksItPastTheThreshold() {
        var capsule = BrowserCapsule(mode: .collapsed)
        capsule.pageInput(Self.wheel(BrowserCapsule.scrollThreshold / 2))
        #expect(capsule.mode == .collapsed, "a nudge is not a scroll")
        capsule.pageInput(Self.wheel(BrowserCapsule.scrollThreshold))
        #expect(capsule.mode == .minimized)
    }

    @Test func scrollingBackTowardTheTopRestoresIt() {
        var capsule = BrowserCapsule(mode: .minimized)
        capsule.pageInput(Self.wheel(-BrowserCapsule.scrollThreshold * 2))
        #expect(capsule.mode == .collapsed)
        capsule.pageInput(Self.wheel(-BrowserCapsule.scrollThreshold * 2))
        #expect(capsule.mode == .collapsed, "never expands by itself")
    }

    @Test func aDirectionChangeStartsTheTravelOver() {
        var capsule = BrowserCapsule(mode: .collapsed)
        capsule.pageInput(Self.wheel(BrowserCapsule.scrollThreshold * 0.9))
        capsule.pageInput(Self.wheel(-BrowserCapsule.scrollThreshold * 0.1))
        capsule.pageInput(Self.wheel(BrowserCapsule.scrollThreshold * 0.9))
        #expect(capsule.mode == .collapsed)
    }

    @Test func scrollingWhileExpandedLeavesTheAddressRow() {
        var down = BrowserCapsule(mode: .expanded)
        down.pageInput(Self.wheel(BrowserCapsule.scrollThreshold * 2))
        #expect(down.mode == .minimized)
        var up = BrowserCapsule(mode: .expanded)
        up.pageInput(Self.wheel(-BrowserCapsule.scrollThreshold * 2))
        #expect(up.mode == .collapsed)
    }

    @Test func aTapForgetsTheTravelSoFar() {
        var capsule = BrowserCapsule(mode: .collapsed)
        capsule.pageInput(Self.wheel(BrowserCapsule.scrollThreshold * 0.9))
        capsule.tap()
        capsule.collapse()
        capsule.pageInput(Self.wheel(BrowserCapsule.scrollThreshold * 0.2))
        #expect(capsule.mode == .collapsed)
    }
}
