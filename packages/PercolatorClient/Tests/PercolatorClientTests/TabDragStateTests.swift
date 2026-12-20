import CoreGraphics
import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct TabDragStateTests {
    static let geometry = TabDropZoneTests.geo(bottomVisible: false, sideVisible: true)

    @Test func startsWithNoTargetOrPointer() {
        let drag = TabDragState(surface: .diff, sourceRegion: .main)
        #expect(drag.target == nil)
        #expect(drag.pointer == nil)
    }

    @Test func movingRetargetsFromTheLiveGeometry() {
        var drag = TabDragState(surface: .diff, sourceRegion: .main)
        drag.move(to: CGPoint(x: 800, y: 300), in: Self.geometry)
        #expect(drag.pointer == CGPoint(x: 800, y: 300))
        #expect(drag.target == .body(.side))
        drag.move(to: CGPoint(x: 100, y: 780), in: Self.geometry)
        #expect(drag.target == .area(.bottom))
    }

    @Test func leavingEveryZoneClearsPointerAndTarget() {
        var drag = TabDragState(surface: .diff, sourceRegion: .main)
        drag.move(to: CGPoint(x: 800, y: 300), in: Self.geometry)
        drag.move(to: nil, in: Self.geometry)
        #expect(drag.pointer == nil)
        #expect(drag.target == nil)
        // A point outside the container has no target either.
        drag.move(to: CGPoint(x: -10, y: -10), in: Self.geometry)
        #expect(drag.target == nil)
    }

    @Test func aToggleTargetDropsThePointer() {
        var drag = TabDragState(surface: .diff, sourceRegion: .main)
        drag.move(to: CGPoint(x: 800, y: 300), in: Self.geometry)
        drag.hover(.toggle(.bottom))
        #expect(drag.target == .toggle(.bottom))
        #expect(drag.pointer == nil)
        drag.hover(nil)
        #expect(drag.target == nil)
    }

    @Test func leavingTheWorkspaceClearsTheTargetButKeepsAToggles() {
        var drag = TabDragState(surface: .diff, sourceRegion: .main)
        drag.move(to: CGPoint(x: 100, y: 50), in: Self.geometry)
        #expect(drag.target == .tabBar(.main))
        drag.leaveWorkspace()
        #expect(drag.target == nil)
        #expect(drag.pointer == nil)
        // The toggle's enter came before the tab bar's exit: the toggle stays targeted.
        drag.hover(.toggle(.bottom))
        drag.leaveWorkspace()
        #expect(drag.target == .toggle(.bottom))
    }

    @Test func aResetLatchClaimsAgainAtOnce() {
        var latch = TabDropLatch()
        let now = Date(timeIntervalSince1970: 100)
        let first = latch.claim(.diff, now: now)
        latch.reset()
        let again = latch.claim(.diff, now: now.addingTimeInterval(0.1))
        #expect(first && again)
    }

    @Test func theWatchdogEndsOnlyAfterTheButtonStaysUp() {
        var watchdog = TabDragWatchdog()
        // Held again after one released tick (a race, not a release): the count restarts.
        let ticks = [true, false, true, false, false].map { watchdog.tick(mouseDown: $0) }
        #expect(ticks == [false, false, false, false, true])
    }

    @Test func theDropLatchClaimsASurfaceOncePerDrop() {
        var latch = TabDropLatch()
        let now = Date(timeIntervalSince1970: 100)
        let claims = [
            latch.claim(.diff, now: now),
            latch.claim(.diff, now: now.addingTimeInterval(0.2)),
            latch.claim(.files, now: now.addingTimeInterval(0.3)),
            latch.claim(.diff, now: now.addingTimeInterval(TabDropLatch.window + 0.5))
        ]
        #expect(claims == [true, false, true, true])
    }
}
