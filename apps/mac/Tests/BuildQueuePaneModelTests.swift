import PercolatorProtocol
import Testing
@testable import Percolator_Dev

@Suite(.timeLimit(.minutes(1))) struct BuildQueuePaneModelTests {
    private func settings(shims: Bool = true, user: Bool? = nil) -> HostSettings {
        HostSettings(autoName: .init(enabled: true, model: ["apple"]), xcslotShims: shims, userShimsInstalled: user)
    }

    private func simSettings(isolation: Bool?, idle: Int?) -> HostSettings {
        HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true, xcslotSimIsolation: isolation,
                     xcslotSimIdleShutdownMinutes: idle)
    }

    @Test func simulatorControlsFollowTheSettings() {
        let on = BuildQueuePaneModel(settings: simSettings(isolation: true, idle: 45), pools: [])
        #expect(on.simIsolation == true)
        #expect(on.simIdleMinutes == 45)
        #expect(on.simIdleEditable)
        let off = BuildQueuePaneModel(settings: simSettings(isolation: false, idle: 0), pools: [])
        #expect(off.simIsolation == false)
        #expect(off.simIdleMinutes == 0)
        #expect(!off.simIdleEditable)
    }

    @Test func unknownSimulatorSettingsHideTheirControls() {
        let unknown = BuildQueuePaneModel(settings: simSettings(isolation: nil, idle: nil), pools: [])
        #expect(unknown.simIsolation == nil)
        #expect(unknown.simIdleMinutes == nil)
        let loading = BuildQueuePaneModel(settings: nil, pools: [])
        #expect(loading.simIsolation == nil)
        #expect(loading.simIdleMinutes == nil)
        let onlyIdle = BuildQueuePaneModel(settings: simSettings(isolation: nil, idle: 20), pools: [])
        #expect(onlyIdle.simIdleEditable)
    }

    @Test func idleMinutesWriteOnlyInRange() {
        #expect(BuildQueuePaneModel.simIdleValue(0) == .int(0))
        #expect(BuildQueuePaneModel.simIdleValue(1440) == .int(1440))
        #expect(BuildQueuePaneModel.simIdleValue(-1) == nil)
        #expect(BuildQueuePaneModel.simIdleValue(1441) == nil)
        #expect(BuildQueuePaneModel.simIsolationKey == "xcslot.simIsolation")
        #expect(BuildQueuePaneModel.simIdleKey == "xcslot.simIdleShutdownMinutes")
    }

    @Test func quickIdleEditsStepFromThePendingValue() {
        var edit = BuildQueuePaneModel.SimIdleEdit()
        #expect(edit.shown(host: 20) == 20)
        #expect(edit.edit(20, host: 20) == nil)
        #expect(edit.edit(21, host: 20) == 21)
        #expect(edit.shown(host: 20) == 21)
        #expect(edit.edit(22, host: 20) == 22)
        // The first write's echo, the second still in flight.
        edit.hostChanged(21, writing: true)
        #expect(edit.shown(host: 21) == 22)
        edit.hostChanged(22, writing: true)
        #expect(edit.pending == nil)
        #expect(edit.shown(host: 22) == 22)
    }

    @Test func returningToTheOldValueBeforeTheEchoIsStillSent() {
        var edit = BuildQueuePaneModel.SimIdleEdit()
        #expect(edit.edit(45, host: 20) == 45)
        #expect(edit.edit(20, host: 20) == 20)
        #expect(edit.shown(host: 45) == 20)
    }

    @Test func aRefusalOrAnotherClientsValueDropsThePendingOne() {
        var edit = BuildQueuePaneModel.SimIdleEdit()
        _ = edit.edit(45, host: 20)
        edit.reset()
        #expect(edit.shown(host: 20) == 20)
        _ = edit.edit(45, host: 20)
        edit.hostChanged(5, writing: false)
        #expect(edit.shown(host: 5) == 5)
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

    @Test func rowsNamePoolsForPeopleWithWhatTheyRunAndTheirLoad() {
        let model = BuildQueuePaneModel(
            settings: settings(),
            pools: [SlotPool(name: "vm", budget: 2, used: 1), SlotPool(name: "xcode", budget: 4, used: 0), SlotPool(name: "gpu", budget: 3, used: 3)]
        )
        #expect(model.rows.map(\.title) == ["VMs", "Xcode", "Gpu"])
        #expect(model.rows.map(\.detail) == ["UI tests in VMs (macOS allows 2) · 1 of 2 in use", "Builds and package tests · Idle", "3 of 3 in use"])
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

    @Test func theUserShimsButtonAsksForTheOppositeOfTheStatus() {
        let missing = BuildQueuePaneModel(settings: settings(user: false), pools: [])
        #expect(missing.userShimsActionTitle == BuildQueuePaneModel.installTitle)
        #expect(missing.userShimsWanted == true)
        #expect(missing.userShimsPATHDirectory == nil)
        let installed = BuildQueuePaneModel(settings: settings(user: true), pools: [])
        #expect(installed.userShimsActionTitle == BuildQueuePaneModel.removeTitle)
        #expect(installed.userShimsWanted == false)
        // Unknown (not read yet, no xcslot) or loading: no button.
        for model in [BuildQueuePaneModel(settings: settings(user: nil), pools: []), BuildQueuePaneModel(settings: nil, pools: [])] {
            #expect(model.userShimsActionTitle == nil)
            #expect(model.userShimsWanted == nil)
            #expect(model.userShimsPATHDirectory == nil)
        }
    }

    @Test func theInstalledShimsNameWhereToPutThemOnPATH() {
        #expect(BuildQueuePaneModel(settings: settings(user: true), pools: []).userShimsPATHDirectory == "~/.local/share/xcslot/shims")
        #expect(BuildQueuePaneModel.userShimsDirectory == "~/.local/share/xcslot/shims")
    }
}
