import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// The iOS browser's bottom capsule (#1265): what it names minimized, and how taps, page touches and page scrolls move
/// it between the address row and minimized.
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

    // MARK: Row

    @Test func itStartsAsTheAddressRow() {
        #expect(BrowserCapsule().mode == .expanded)
        #expect(BrowserCapsule().pageTouches == 0)
    }

    @Test func aTapRestoresTheRowFromMinimized() {
        var capsule = BrowserCapsule(mode: .minimized)
        capsule.tap()
        #expect(capsule.mode == .expanded)
    }

    @Test func aNewPageBringsTheRowBack() {
        var capsule = BrowserCapsule(mode: .minimized)
        capsule.pageChanged()
        #expect(capsule.mode == .expanded, "a new page shows at its top")
    }

    @Test func eachTouchOnThePageCountsAndLeavesTheRow() {
        var capsule = BrowserCapsule()
        capsule.pageInput(Self.mouse(.down))
        capsule.pageInput(Self.mouse(.down))
        #expect(capsule.pageTouches == 2)
        #expect(capsule.mode == .expanded)
    }

    @Test func pointerMovesAndKeysChangeNothing() {
        var capsule = BrowserCapsule()
        capsule.pageInput(Self.mouse(.move))
        capsule.pageInput(Self.mouse(.up))
        capsule.pageInput(.text("a"))
        #expect(capsule == BrowserCapsule())
    }

    // MARK: Scroll

    @Test func scrollingTowardThePageEndShrinksItPastTheThreshold() {
        var capsule = BrowserCapsule()
        capsule.pageInput(Self.wheel(BrowserCapsule.scrollThreshold / 2))
        #expect(capsule.mode == .expanded, "a nudge is not a scroll")
        capsule.pageInput(Self.wheel(BrowserCapsule.scrollThreshold))
        #expect(capsule.mode == .minimized)
    }

    @Test func scrollingBackTowardTheTopRestoresTheRow() {
        var capsule = BrowserCapsule(mode: .minimized)
        capsule.pageInput(Self.wheel(-BrowserCapsule.scrollThreshold * 2))
        #expect(capsule.mode == .expanded)
    }

    @Test func aDirectionChangeStartsTheTravelOver() {
        var capsule = BrowserCapsule()
        capsule.pageInput(Self.wheel(BrowserCapsule.scrollThreshold * 0.9))
        capsule.pageInput(Self.wheel(-BrowserCapsule.scrollThreshold * 0.1))
        capsule.pageInput(Self.wheel(BrowserCapsule.scrollThreshold * 0.9))
        #expect(capsule.mode == .expanded)
    }

    @Test func aTapForgetsTheTravelSoFar() {
        var capsule = BrowserCapsule()
        capsule.pageInput(Self.wheel(BrowserCapsule.scrollThreshold * 0.9))
        capsule.tap()
        capsule.pageInput(Self.wheel(BrowserCapsule.scrollThreshold * 0.2))
        #expect(capsule.mode == .expanded)
    }
}
