import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct TabDropRoutingTests {
    static let host = HostID(rawValue: "h")
    static let mine = SessionID(host: host, local: "y")
    static let other = SessionID(host: host, local: "x")
    static let terminal = TerminalID(host: host, local: "t1")
    /// Diff and Files in main, a terminal in the bottom, the side empty.
    static let layout = SessionLayout(main: [.diff, .files], bottom: [.terminal(terminal)], side: [])

    static func id(_ surface: Surface, in session: SessionID = mine) -> TabDragID {
        TabDragID(session: session, surface: surface.id)
    }

    /// The window's latch (one drop reaching several handlers shares it).
    final class Claims {
        var latch = TabDropLatch()
    }

    static func moves(
        _ items: [TabDragID], on target: TabDropTarget, before: TabDragID? = nil, layout: SessionLayout = layout,
        latch: Claims, now: Date = Date(timeIntervalSince1970: 100)
    ) -> [TabDropMove] {
        TabDropRouting.moves(items, on: target, before: before, session: mine, layout: layout) {
            latch.latch.claim($0, now: now)
        }
    }

    @Test(arguments: [
        TabDropTarget.tabBar(.main), .tabBar(.bottom), .body(.bottom), .area(.side), .toggle(.side)
    ])
    func anotherSessionsTabIsIgnoredOnEveryTarget(_ target: TabDropTarget) {
        let latch = Claims()
        // Session X's Diff has the same id as this session's: dropping it here must never move this session's.
        #expect(Self.moves([Self.id(.diff, in: Self.other)], on: target, latch: latch).isEmpty)
        // Nothing was claimed: this session's own Diff still drops.
        #expect(!Self.moves([Self.id(.diff)], on: .tabBar(.bottom), latch: latch).isEmpty)
    }

    @Test func aDropReachingTheReorderContainerAndTheDropDestinationsMovesOnce() {
        let latch = Claims()
        // The tab bar's reorder closure, then its drop destination, then the workspace row (`.tab bar` from the hit test).
        let first = Self.moves([Self.id(.files)], on: .tabBar(.main), before: Self.id(.diff), latch: latch)
        let second = Self.moves([Self.id(.files)], on: .tabBar(.main), before: Self.id(.diff), latch: latch)
        let third = Self.moves([Self.id(.files)], on: .tabBar(.main), latch: latch)
        #expect(first == [TabDropMove(surface: .files, region: .main, before: .diff)])
        #expect(second.isEmpty)
        #expect(third.isEmpty)
    }

    @Test func theSourceReorderContainersReleaseFollowsTheLiveTarget() {
        func release(_ target: TabDropTarget?, toEnd: Bool = false) -> TabDropRouting.ReorderRelease {
            TabDropRouting.reorderRelease(
                in: .main, drag: TabDragState(surface: .diff, sourceRegion: .main, target: target), toEnd: toEnd
            )
        }
        #expect(release(.tabBar(.main)) == .reorder)
        // A drop on a blank tab bar (end of the tab bar) while the drag lasts still reorders to the end.
        #expect(release(.tabBar(.main), toEnd: true) == .reorder)
        #expect(release(.tabBar(.side)) == .redirect(.tabBar(.side)))
        #expect(release(.area(.side), toEnd: true) == .redirect(.area(.side)))
        #expect(release(.body(.bottom)) == .redirect(.body(.bottom)))
        #expect(release(.body(.main)) == .redirect(.body(.main)))
        #expect(release(nil) == .cancel)
    }

    /// No live drag state: a slot before a tab (pointer on the tab bar) reorders; a release at the tab bar's end, which is also
    /// what SwiftUI reports for any release off the tab bar, cancels instead of moving the tab to the end.
    @Test func withoutDragStateOnlyASlotBeforeATabReorders() {
        #expect(TabDropRouting.reorderRelease(in: .main, drag: nil, toEnd: false) == .reorder)
        #expect(TabDropRouting.reorderRelease(in: .main, drag: nil, toEnd: true) == .cancel)
    }

    @Test func aDropOnTheBlankStripAreaReordersToTheEnd() {
        let latch = Claims()
        #expect(Self.moves([Self.id(.diff)], on: .tabBar(.main), latch: latch)
            == [TabDropMove(surface: .diff, region: .main, before: nil)])
    }

    @Test func aDropOnItsOwnRegionsBodyDoesNothingAndClaimsNothing() {
        var latch = Claims()
        #expect(Self.moves([Self.id(.files)], on: .body(.main), latch: latch).isEmpty)
        #expect(Self.moves([Self.id(.files)], on: .body(.bottom), latch: latch)
            == [TabDropMove(surface: .files, region: .bottom, before: nil)])
        latch = Claims()
        #expect(Self.moves([Self.id(.files)], on: .area(.side), latch: latch).map(\.region) == [.side])
        latch = Claims()
        #expect(Self.moves([Self.id(.files)], on: .toggle(.bottom), latch: latch).map(\.region) == [.bottom])
    }

    @Test func aTabClosedMidDragDropsNothing() {
        let latch = Claims()
        let closed = SessionLayout(main: [.diff], bottom: [.terminal(Self.terminal)], side: [])
        #expect(Self.moves([Self.id(.files)], on: .tabBar(.bottom), layout: closed, latch: latch).isEmpty)
    }

    @Test func theSlotResolvesAgainstTheWholeLayout() {
        var latch = Claims()
        // Before a tab of the target region.
        #expect(Self.moves([Self.id(.files)], on: .tabBar(.bottom), before: Self.id(.terminal(Self.terminal)), latch: latch)
            == [TabDropMove(surface: .files, region: .bottom, before: .terminal(Self.terminal))])
        // A slot naming a tab that is gone, or another session's, appends.
        latch = Claims()
        #expect(Self.moves([Self.id(.files)], on: .tabBar(.bottom), before: Self.id(.settings), latch: latch)
            == [TabDropMove(surface: .files, region: .bottom, before: nil)])
        latch = Claims()
        let foreignSlot = Self.id(.terminal(Self.terminal), in: Self.other)
        #expect(Self.moves([Self.id(.files)], on: .tabBar(.bottom), before: foreignSlot, latch: latch)
            == [TabDropMove(surface: .files, region: .bottom, before: nil)])
    }

    @Test func aPayloadKeysByItsSessionAndSurface() throws {
        let payload = TabDragPayload(session: Self.mine, surface: .diff)
        #expect(payload.id == Self.id(.diff))
        #expect(payload.id != TabDragPayload(session: Self.other, surface: .diff).id)
        let data = try JSONEncoder().encode(payload)
        #expect(try JSONDecoder().decode(TabDragPayload.self, from: data) == payload)
        // A bare surface (no session) is no payload.
        let bare = try JSONEncoder().encode(Surface.diff)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(TabDragPayload.self, from: bare) }
    }
}
