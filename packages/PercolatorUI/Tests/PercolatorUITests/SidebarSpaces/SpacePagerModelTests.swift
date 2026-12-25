import CoreGraphics
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #1582: when the pager tells its host what a swipe chose. On screen: the Mac app's `SpacePagerTests`.
@MainActor @Suite(.timeLimit(.minutes(1))) struct SpacePagerModelTests {
    private static let host = HostID(rawValue: "h")
    private static let main = SpaceID(host: host, local: "main")
    private static let work = SpaceID(host: host, local: "work")
    private static let order = [main, work]

    /// Told first, the host redraws before the slide begins, and the list jumps to its end (iOS).
    @Test func theSlideIsOnItsWayWhenTheHostHearsOfTheChoice() {
        let model = SpacePagerModel()
        model.width = 200
        model.show(Self.main, in: Self.order, reduceMotion: false)
        model.pan(.start(dx: 0), in: Self.order, reduceMotion: false)
        model.pan(.move(dx: -120), in: Self.order, reduceMotion: false)
        #expect(model.position == 0.6)
        var heard: (space: SpaceID, position: CGFloat)?
        model.pan(.end(dx: -120, velocity: 0), in: Self.order, reduceMotion: false, chose: { heard = ($0, model.position) })
        #expect(heard?.space == Self.work && heard?.position == 1)
    }

    /// Nothing left to slide: it has landed at once, and the host must know on what.
    @Test func draggedTheWholeWayTheChoiceComesBeforeTheLanding() async {
        let model = SpacePagerModel()
        model.width = 200
        model.show(Self.main, in: Self.order, reduceMotion: false)
        model.pan(.start(dx: 0), in: Self.order, reduceMotion: false)
        model.pan(.move(dx: -200), in: Self.order, reduceMotion: false)
        model.onScreen = 1
        var events: [String] = []
        await withCheckedContinuation { landed in
            model.pan(
                .end(dx: -200, velocity: 0), in: Self.order, reduceMotion: false, chose: { _ in events.append("chose") },
                landed: {
                    events.append("landed")
                    landed.resume()
                })
        }
        #expect(events == ["chose", "landed"])
    }
}
