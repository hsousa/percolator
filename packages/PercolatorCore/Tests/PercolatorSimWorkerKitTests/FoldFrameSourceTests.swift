import Foundation
import Testing
@testable import PercolatorSimWorkerKit

@Suite(.timeLimit(.minutes(1))) struct FoldFrameSourceTests {
    @Test func singleScreenKeepsTheMainClassDisplay() {
        #expect(DisplayChoice.screenID(chooser: nil) == nil)
        #expect(DisplayChoice.screenID(chooser: FoldState()) == nil)
    }

    @Test func aFoldableAsksForTheLitScreen() {
        let state = FoldState()
        state.update { $0.screens = [FoldCoreTests.cover, FoldCoreTests.inner]; $0.lit = FoldCoreTests.inner }
        #expect(DisplayChoice.screenID(chooser: state) == 3)
    }

    @Test func aChangedChoiceDropsTheCachedDisplay() {
        #expect(DisplayChoice.needsNewDisplay(cached: nil, wanted: nil) == false)
        #expect(DisplayChoice.needsNewDisplay(cached: 1, wanted: 3))
        #expect(DisplayChoice.needsNewDisplay(cached: 3, wanted: 3) == false)
        #expect(DisplayChoice.needsNewDisplay(cached: 3, wanted: nil))
    }

    @Test func theProviderPassesTheChooserToItsSource() async throws {
        let state = FoldState()
        let provider = IOSurfaceFrameSourceProvider(chooser: state)
        let source = try await provider.makeSource(udid: "11111111-2222-3333-4444-555555555555", developerDir: "/dev")
        let live = try #require(source as? IOSurfaceFrameSource)
        #expect(live.chooser as? FoldState === state)
    }
}
