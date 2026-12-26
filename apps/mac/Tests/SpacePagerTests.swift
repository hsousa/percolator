import AppKit
import PercolatorProtocol
import PercolatorUI
import SwiftUI
import Testing
@testable import Percolator_Dev

/// #1581: the pager on screen: its pages move with the fingers and only the shown one stays. Where they go: PercolatorUI
/// `SpacePagesTests`.
@MainActor @Suite(.timeLimit(.minutes(1))) struct SpacePagerTests {
    private static let host = HostID(rawValue: "h")
    private static let main = SpaceID(host: host, local: "main")
    private static let work = SpaceID(host: host, local: "work")
    private static let order = [main, work]

    @MainActor @Observable final class Shown {
        var space = SpacePagerTests.main
        @ObservationIgnored var frames: [SpaceID: CGFloat] = [:]
        /// Without the parked ones.
        var minX: [SpaceID: CGFloat] { frames.filter { $0.value > SpacePagePlace.parked / 2 } }
        @ObservationIgnored var appeared: [SpaceID] = []
        @ObservationIgnored var built: [SpaceID: Int] = [:]
    }

    private struct Fixture: View {
        let model: SpacePagerModel
        let shown: Shown

        var body: some View {
            SpacePager(model: model, space: shown.space, order: SpacePagerTests.order) { space in
                if let space {
                    // swiftlint:disable:next redundant_discardable_let
                    let _ = shown.built[space, default: 0] += 1
                    Color.clear
                        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minX } action: { shown.frames[space] = $0 }
                        .onAppear { shown.appeared.append(space) }
                        .onDisappear { shown.frames[space] = nil }
                }
            }
        }
    }

    private func until(_ condition: () -> Bool) async throws {
        while !condition() { try await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func thePagesMoveWithTheFingersAndTheChosenOneStays() async throws {
        let model = SpacePagerModel(), shown = Shown()
        let window = TestWindow(size: NSSize(width: 200, height: 300))
        window.contentView = NSHostingView(rootView: Fixture(model: model, shown: shown))
        window.show()
        defer { window.close() }
        try await until { shown.minX == [Self.main: 0] && model.width == 200 && shown.frames.count == 2 }

        model.pan(.start(dx: -20), in: Self.order, reduceMotion: false)
        try await until { shown.minX == [Self.main: -20, Self.work: 180] }
        let built = shown.built
        model.pan(.move(dx: -120), in: Self.order, reduceMotion: false)
        try await until { shown.minX == [Self.main: -120, Self.work: 80] }
        #expect(shown.built == built, "moving builds no list")

        model.pan(.end(dx: -120, velocity: 0), in: Self.order, reduceMotion: false, chose: { shown.space = $0 })
        #expect(shown.space == Self.work)
        try await until { shown.minX == [Self.work: 0] }

        // Let go too early: back, and the neighbour goes.
        model.pan(.start(dx: 40), in: Self.order, reduceMotion: false)
        try await until { shown.minX == [Self.main: -160, Self.work: 40] }
        model.pan(.end(dx: 40, velocity: 0), in: Self.order, reduceMotion: false)
        try await until { shown.minX == [Self.work: 0] }

        // A key or a click: the same slide.
        shown.space = Self.main
        try await until { shown.minX == [Self.main: 0] }
        #expect(shown.appeared == [Self.main, Self.work], "each list was made once")
    }

    /// ⌃1 in the moment the fingers lift: the window never left Main, so neither may the track.
    @Test func aLandingTheWindowDidNotFollowGoesBack() async throws {
        let model = SpacePagerModel(), shown = Shown()
        let window = TestWindow(size: NSSize(width: 200, height: 300))
        window.contentView = NSHostingView(rootView: Fixture(model: model, shown: shown))
        window.show()
        defer { window.close() }
        try await until { shown.minX == [Self.main: 0] && model.width == 200 }
        model.pan(.start(dx: -20), in: Self.order, reduceMotion: false)
        var chosen: SpaceID?
        model.pan(.end(dx: -120, velocity: 0), in: Self.order, reduceMotion: false, chose: { chosen = $0 })
        #expect(chosen == Self.work)
        try await until { model.landings > 0 }
        try await until { shown.minX == [Self.main: 0] }
    }

    /// The swipe can come before its list is built, and then nothing is built behind it.
    @Test func movingStopsTheBuilding() async throws {
        let clock = ManualClock()
        let model = SpacePagerModel(clock: clock)
        model.show(Self.main, in: Self.order, reduceMotion: false)
        #expect(model.drawn(Self.main, in: Self.order).map(\.id) == [Self.main])
        await clock.waitForSleepers()
        model.pan(.start(dx: 20), in: Self.order, reduceMotion: false)
        #expect(await waitFor { clock.sleeperCount == 0 }, "a swipe stops it")
        #expect(model.drawn(Self.main, in: Self.order).map(\.id) == [Self.main])

        let resting = SpacePagerModel(clock: clock)
        resting.show(Self.main, in: Self.order, reduceMotion: false)
        await clock.waitForSleepers()
        clock.advance(by: SpacePagerModel.pause)
        #expect(await waitFor { resting.drawn(Self.main, in: Self.order).map(\.id) == Self.order })
    }

    /// #1614: parked before its rows are there a list never makes them, so a late frame holds the next one back, not for good.
    @Test func aListWithoutItsRowsIsWaitedFor() async throws {
        let clock = ManualClock(), order = Self.order + [SpaceID(host: Self.host, local: "home")]
        let model = SpacePagerModel(clock: clock)
        func pause() async {
            await clock.waitForSleepers()
            clock.advance(by: SpacePagerModel.pause)
        }
        var asked = 0, hasRows = false
        model.isBuilt = { _ in
            asked += 1
            return hasRows
        }
        model.show(Self.main, in: order, reduceMotion: false)
        await pause()
        #expect(await waitFor { model.drawn(Self.main, in: order).count == 2 })
        await pause()
        #expect(await waitFor { asked == 1 })
        #expect(model.drawn(Self.main, in: order).count == 2)
        hasRows = true
        await pause()
        #expect(await waitFor { model.drawn(Self.main, in: order).count == 3 })

        // A window that isn't drawn makes no rows: it doesn't wait for ever.
        let hiddenClock = ManualClock()
        let hidden = SpacePagerModel(clock: hiddenClock)
        hidden.isBuilt = { _ in false }
        hidden.show(Self.main, in: order, reduceMotion: false)
        for _ in 0..<SpacePagerModel.maxWaits + 2 {
            await hiddenClock.waitForSleepers()
            hiddenClock.advance(by: SpacePagerModel.pause)
        }
        #expect(await waitFor { hidden.drawn(Self.main, in: order).count == 3 })
    }

    /// Reduce Motion: nothing moves, the pages fade.
    @Test func withReduceMotionThePagesStayInPlace() async throws {
        let model = SpacePagerModel(), shown = Shown()
        let window = TestWindow(size: NSSize(width: 200, height: 300))
        window.contentView = NSHostingView(rootView: Fixture(model: model, shown: shown).environment(\._accessibilityReduceMotion, true))
        window.show()
        defer { window.close() }
        try await until { shown.minX == [Self.main: 0] && model.width == 200 }
        model.pan(.start(dx: -100), in: Self.order, reduceMotion: true)
        try await until { shown.minX == [Self.main: 0, Self.work: 0] }
        model.pan(.cancel, in: Self.order, reduceMotion: true)
        try await until { shown.minX == [Self.main: 0] }
    }
}
