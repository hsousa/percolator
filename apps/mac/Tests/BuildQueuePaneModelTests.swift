import PercolatorProtocol
import Testing
@testable import Percolator_Dev

@Suite(.timeLimit(.minutes(1))) struct BuildQueuePaneModelTests {
    private func settings(shims: Bool = true, user: Bool? = nil) -> HostSettings {
        HostSettings(autoName: .init(enabled: true, model: ["apple"]), xcslotShims: shims, userShimsInstalled: user)
    }

    @Test func rowsFollowThePoolsInReportedOrder() {
        let model = BuildQueuePaneModel(
            settings: settings(),
            pools: [SlotPool(name: "vm", budget: 2, used: 1), SlotPool(name: "xcode", budget: 4, used: 0), SlotPool(name: "gpu", budget: 3, used: 3)]
        )
        #expect(model.rows.map(\.name) == ["vm", "xcode", "gpu"])
        #expect(model.rows.map(\.budget) == [2, 4, 3])
        #expect(model.rows.map(\.used) == [1, 0, 3])
        #expect(model.rows.map(\.accessibilityID) == ["build-queue-budget-vm", "build-queue-budget-xcode", "build-queue-budget-gpu"])
    }

    @Test func noPoolsMeansNoRows() {
        let model = BuildQueuePaneModel(settings: settings(), pools: [])
        #expect(model.rows.isEmpty)
        #expect(!model.isLoading)
    }

    @Test func nilSettingsIsLoading() {
        let model = BuildQueuePaneModel(settings: nil, pools: [SlotPool(name: "xcode", budget: 4, used: 0)])
        #expect(model.isLoading)
        #expect(!model.shimsOn)
    }

    @Test func budgetOptionsCoverOneToSixteen() {
        let model = BuildQueuePaneModel(settings: settings(), pools: [SlotPool(name: "xcode", budget: 4, used: 0)])
        #expect(model.rows[0].options == Array(1...16))
    }

    @Test func budgetOptionsKeepACurrentValueAboveSixteen() {
        let model = BuildQueuePaneModel(
            settings: settings(), pools: [SlotPool(name: "a", budget: 17, used: 0), SlotPool(name: "b", budget: 64, used: 0), SlotPool(name: "c", budget: 100, used: 0)]
        )
        #expect(model.rows[0].options == Array(1...16) + [17])
        #expect(model.rows[1].options == Array(1...16) + [64])
        #expect(model.rows[2].options == Array(1...16) + [100])
    }

    @Test func budgetBelowOneIsKeptToo() {
        let model = BuildQueuePaneModel(settings: settings(), pools: [SlotPool(name: "a", budget: 0, used: 0)])
        #expect(model.rows[0].options == [0] + Array(1...16))
    }

    @Test func keysAreTheDaemonsKeys() {
        #expect(BuildQueuePaneModel.shimsKey == "xcslot.shims")
        #expect(BuildQueuePaneModel.budgetKey("xcode") == "xcslot.pool.xcode.budget")
    }

    @Test func shimsToggleFollowsTheSetting() {
        #expect(BuildQueuePaneModel(settings: settings(shims: true), pools: []).shimsOn)
        #expect(!BuildQueuePaneModel(settings: settings(shims: false), pools: []).shimsOn)
    }

    @Test func userShimsStatusText() {
        #expect(BuildQueuePaneModel(settings: settings(user: true), pools: []).userShimsText == BuildQueuePaneModel.userShimsInstalledText)
        #expect(BuildQueuePaneModel(settings: settings(user: false), pools: []).userShimsText == BuildQueuePaneModel.userShimsMissingText)
        #expect(BuildQueuePaneModel(settings: settings(user: nil), pools: []).userShimsText == BuildQueuePaneModel.userShimsUnknownText)
        #expect(BuildQueuePaneModel(settings: nil, pools: []).userShimsText == BuildQueuePaneModel.userShimsUnknownText)
        let texts: Set = [BuildQueuePaneModel.userShimsInstalledText, BuildQueuePaneModel.userShimsMissingText, BuildQueuePaneModel.userShimsUnknownText]
        #expect(texts.count == 3)
    }
}
