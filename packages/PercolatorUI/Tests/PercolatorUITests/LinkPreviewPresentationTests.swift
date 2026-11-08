import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@MainActor
@Suite(.timeLimit(.minutes(1))) struct LinkPreviewPresentationTests {
    static let a = URL(string: "https://example.com/a")!
    static let b = URL(string: "https://example.com/b")!
    static let hit = LinkPreviewCache.Outcome.preview(LinkPreview(
        url: a.absoluteString, kind: .generic, title: "A", fetchedAt: Date(timeIntervalSince1970: 0)
    ))

    @Test func presentsAtThePointerWithTheCachedOutcome() {
        let state = LinkPreviewPresentation()
        state.size = CGSize(width: 600, height: 200)
        state.pointer = CGPoint(x: 40, y: 30)
        state.present(Self.a, cached: Self.hit)
        #expect(state.presented == Self.a)
        #expect(state.outcome == Self.hit)
        #expect(state.anchor == CGPoint(x: 40, y: 30))
    }

    @Test func aReplacedCardNeverShowsThePreviousLinksOutcome() {
        let state = LinkPreviewPresentation()
        state.present(Self.a, cached: Self.hit)
        state.present(Self.b, cached: nil)
        #expect(state.presented == Self.b)
        #expect(state.outcome == nil)
    }

    @Test func withoutAPointerTheCardAnchorsAtTheCellsTopCentre() {
        #expect(LinkPreviewPresentation.anchor(pointer: nil, size: CGSize(width: 600, height: 200)) == CGPoint(x: 300, y: 0))
        #expect(LinkPreviewPresentation.anchor(pointer: CGPoint(x: 5, y: 6), size: CGSize(width: 600, height: 200)) == CGPoint(x: 5, y: 6))
        let state = LinkPreviewPresentation()
        state.size = CGSize(width: 600, height: 200)
        state.pointer = CGPoint(x: 40, y: 30)
        state.pointer = nil  // hover ended
        state.present(Self.a, cached: nil)
        #expect(state.anchor == CGPoint(x: 300, y: 0))
    }

    @Test func anotherItemClearsTheCard() {
        let state = LinkPreviewPresentation()
        state.item("row-1")
        state.present(Self.a, cached: Self.hit)
        state.item("row-1")
        #expect(state.presented == Self.a)
        state.item("row-2")
        #expect(state.presented == nil)
        #expect(state.outcome == nil)
    }

    @Test func dismissClearsTheCard() {
        let state = LinkPreviewPresentation()
        state.present(Self.a, cached: Self.hit)
        state.dismiss()
        #expect(state.presented == nil)
    }
}
