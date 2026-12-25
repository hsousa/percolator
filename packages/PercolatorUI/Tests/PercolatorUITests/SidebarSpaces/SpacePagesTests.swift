import CoreGraphics
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #1581: the sidebar's lists while a swipe or a switch moves between them.
@Suite(.timeLimit(.minutes(1))) struct SpacePagesTests {
    typealias F = SpaceFixtures
    private static let order = [F.home, F.work, F.play]
    private static let width: CGFloat = 200

    private func shown(_ space: SpaceID, order: [SpaceID] = order) -> SpacePages {
        var pages = SpacePages()
        let travels = pages.show(space, in: order)
        #expect(!travels, "the first one is just there")
        return pages
    }

    private func pan(_ pages: inout SpacePages, _ dx: CGFloat, start: CGFloat? = nil) {
        pages.pan(by: dx, width: Self.width, start: start, in: Self.order)
    }

    /// Where the view is, from the shown page (pages, forward > 0).
    private func offset(_ pages: SpacePages, from space: SpaceID) throws -> CGFloat {
        pages.position - CGFloat(try #require(pages.pages.first { $0.id == space }?.slot))
    }

    private func onTrack(_ pages: SpacePages) -> [SpaceID?] { pages.pages.filter { $0.slot != nil }.map(\.id) }

    /// All in reach built, as at rest.
    private func prepared(_ space: SpaceID, order: [SpaceID] = order) -> SpacePages {
        var pages = shown(space, order: order)
        while pages.prepare() {}
        return pages
    }

    /// The hang before a swipe: its list was built as the fingers started.
    @Test func atRestTheNearListsAreParkedAndASwipeOnlyMovesThem() throws {
        let order = (0..<6).map { SpaceID(host: F.home.host, local: "\($0)") }
        var pages = shown(order[0], order: order)
        var built: [[SpaceID?]] = []
        while pages.prepare() { built.append(pages.pages.map(\.id)) }
        #expect(built == [[order[0], order[1]], [order[0], order[1], order[2]]], "one at a time, the nearest first")
        #expect(onTrack(pages) == [order[0]])

        pages.pan(by: -50, width: Self.width, start: 0, in: order)
        #expect(pages.pages.map(\.id) == [order[0], order[1], order[2]], "nothing new, nothing moved in the list")
        #expect(onTrack(pages) == [order[0], order[1]])
        let landed = pages.endPan(by: -150, velocity: 0, width: Self.width, in: order)
        #expect(landed == order[1])
        pages.settle()
        #expect(onTrack(pages) == [order[1]])
        while pages.prepare() {}
        #expect(Set(pages.pages.map(\.id)) == Set(order[0...3]))

        // Far off: beside the shown one all the same, and what is out of reach goes.
        let travels = pages.show(order[3], in: order)
        #expect(travels)
        #expect(try offset(pages, from: order[1]) == 1)
        pages.settle()
        #expect(Set(pages.pages.map(\.id)) == Set(order[1...3]))
    }

    @Test func parkedListsFollowTheStrip() {
        var pages = prepared(F.home)
        #expect(Set(pages.pages.map(\.id)) == [F.home, F.work, F.play])
        let same = pages.show(F.home, in: [F.home, F.play])
        #expect(!same)
        #expect(Set(pages.pages.map(\.id)) == [F.home, F.play], "a removed space's list goes")
        // The shown one is removed: the next is there at once, not blank until `show` hears of it.
        let drawn = pages.drawn(F.play, in: [F.play])
        #expect(drawn.map(\.id) == [F.play] && CGFloat(drawn[0].slot ?? -1) == pages.position)
        #expect(SpacePages().pages.isEmpty)
        var none = SpacePages()
        _ = none.show(nil, in: [])
        let more = none.prepare()
        #expect(!more, "a daemon without spaces")
    }

    @Test func theListFollowsTheFingersWithItsNeighbourBesideIt() throws {
        var pages = shown(F.work)
        #expect(pages.pages.map(\.id) == [F.work])
        pan(&pages, -50, start: pages.position)
        #expect(try offset(pages, from: F.work) == 0.25)
        #expect(try offset(pages, from: F.play) == -0.75, "the next one comes in from the right")
        pan(&pages, 100)
        #expect(try offset(pages, from: F.work) == -0.5, "and back past the start")
        #expect(try offset(pages, from: F.home) == 0.5)
        pan(&pages, 900)
        #expect(try offset(pages, from: F.home) == 0, "one space per swipe")
    }

    @Test func theEndsGiveALittle() throws {
        var pages = shown(F.home)
        pan(&pages, 40, start: pages.position)
        let little = try offset(pages, from: F.home)
        pan(&pages, 400)
        let most = try offset(pages, from: F.home)
        #expect(little < 0 && most < little && most > -SpacePages.give)
        #expect(pages.pages.map(\.id) == [F.home])
        let landed = pages.endPan(by: 400, velocity: 900, width: Self.width, in: Self.order)
        #expect(landed == nil)
        #expect(try offset(pages, from: F.home) == 0)
    }

    /// Past the middle, or a flick; a flick back, or resting before the middle, returns.
    @Test(arguments: [
        (CGFloat(-120), CGFloat(0), F.play), (-90, 0, nil), (-20, -900, F.play), (-120, 400, nil), (-500, 900, nil), (120, 0, F.home), (0, 0, nil),
    ] as [(CGFloat, CGFloat, SpaceID?)])
    func lettingGoLandsOnASpace(dx: CGFloat, velocity: CGFloat, lands: SpaceID?) throws {
        var pages = shown(F.work)
        pan(&pages, dx, start: pages.position)
        let landed = pages.endPan(by: dx, velocity: velocity, width: Self.width, in: Self.order)
        #expect(landed == lands)
        #expect(try offset(pages, from: lands ?? F.work) == 0)
        // The window follows: nothing left to do.
        let travels = pages.show(lands ?? F.work, in: Self.order)
        #expect(!travels)
        pages.settle()
        #expect(onTrack(pages) == [lands ?? F.work])
    }

    /// Two quick flicks: the second starts where the first one's slide is, and still counts from the space it chose.
    @Test func aSwipeDuringTheSlideGoesOnFromThere() throws {
        var pages = shown(F.home)
        pan(&pages, -60, start: pages.position)
        let first = pages.endPan(by: -60, velocity: -900, width: Self.width, in: Self.order)
        #expect(first == F.work)
        let halfway = pages.position - 0.5
        pan(&pages, -20, start: halfway)
        #expect(abs(pages.position - (halfway + 0.1)) < 0.0001)
        #expect(Set(pages.pages.map(\.id)) == [F.home, F.work, F.play])
        let second = pages.endPan(by: -20, velocity: -900, width: Self.width, in: Self.order)
        #expect(second == F.play)
    }

    @Test func anotherSwitchSlidesInFromItsSide() throws {
        var pages = shown(F.home)
        let travels = pages.show(F.play, in: Self.order)
        #expect(travels)
        #expect(try offset(pages, from: F.home) == 1, "beside it, however far in the strip")
        let back = pages.show(F.home, in: Self.order)
        #expect(back, "straight back")
        #expect(try offset(pages, from: F.play) == -1)
        pages.settle()
        let next = pages.show(F.work, in: Self.order)
        #expect(next)
        pages.settle()
        // Its neighbour takes the place of whatever the slide left there.
        let previous = pages.show(F.home, in: Self.order)
        #expect(previous)
        #expect(try offset(pages, from: F.work) == -1)
    }

    /// ⌃3 during a swipe: the switch wins, the rest of the gesture does nothing.
    @Test func aSwitchEndsTheSwipe() throws {
        var pages = shown(F.home)
        pan(&pages, -40, start: pages.position)
        let travels = pages.show(F.play, in: Self.order)
        #expect(travels && !pages.isPanning)
        pan(&pages, -150)
        #expect(try offset(pages, from: F.play) == 0)
        let landed = pages.endPan(by: -150, velocity: 0, width: Self.width, in: Self.order)
        #expect(landed == nil)
        #expect(try offset(pages, from: F.play) == 0)
    }

    @Test func aCancelledSwipeGoesBack() throws {
        var pages = shown(F.work)
        pan(&pages, -150, start: pages.position)
        pages.cancelPan()
        #expect(try offset(pages, from: F.work) == 0)
    }

    @Test func aGoneSpaceAndAnotherHostAreNotDrawn() {
        var pages = shown(F.work)
        _ = pages.show(F.home, in: [F.home, F.play])
        #expect(pages.drawn(F.home, in: [F.home, F.play]).map(\.id) == [F.home])
        // Before `show` hears of it.
        let other = SpaceID(host: HostID(rawValue: "studio"), local: "main")
        #expect(pages.drawn(other, in: [other]).map(\.id) == [other])
        #expect(pages.drawn(nil, in: []).map(\.id) == [nil])
        let travels = pages.show(other, in: [other])
        #expect(!travels, "no slide between hosts")
        #expect(pages.pages.map(\.id) == [other])
        #expect(SpacePages().drawn(F.home, in: Self.order).map(\.id) == [F.home], "the first draw")
    }
}
