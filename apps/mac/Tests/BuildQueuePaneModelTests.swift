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

    private func capSettings(cap: Int?, auto: Int?) -> HostSettings {
        HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true, xcslotSimBootCap: cap, xcslotSimBootCapAuto: auto)
    }

    @Test func bootCapPopupListsAutoOffAndOneToSixteen() throws {
        let cap = try #require(BuildQueuePaneModel(settings: capSettings(cap: nil, auto: 4), pools: []).simBootCap)
        #expect(cap.selection == "auto")
        #expect(cap.options.map(\.value) == ["auto", "0"] + (1...16).map { "\($0)" })
        #expect(cap.options.first?.label == "Auto (4)")
        #expect(cap.options[1].label == "Off")
    }

    @Test func bootCapPopupShowsTheHostsValue() throws {
        let off = try #require(BuildQueuePaneModel(settings: capSettings(cap: 0, auto: 4), pools: []).simBootCap)
        #expect(off.selection == "0")
        let six = try #require(BuildQueuePaneModel(settings: capSettings(cap: 6, auto: 4), pools: []).simBootCap)
        #expect(six.selection == "6")
        // Set past the popup's counts (config or another client): still listed, so it shows.
        let many = try #require(BuildQueuePaneModel(settings: capSettings(cap: 40, auto: 4), pools: []).simBootCap)
        #expect(many.selection == "40")
        #expect(many.options.last?.value == "40")
    }

    @Test func anOlderHostHidesTheBootCap() {
        #expect(BuildQueuePaneModel(settings: capSettings(cap: nil, auto: nil), pools: []).simBootCap == nil)
        #expect(BuildQueuePaneModel(settings: nil, pools: []).simBootCap == nil)
    }

    @Test func bootCapWrites() {
        #expect(BuildQueuePaneModel.simBootCapKey == "xcslot.simBootCap")
        #expect(BuildQueuePaneModel.simBootCapValue("auto") == .unset)
        #expect(BuildQueuePaneModel.simBootCapValue("0") == .int(0))
        #expect(BuildQueuePaneModel.simBootCapValue("16") == .int(16))
        #expect(BuildQueuePaneModel.simBootCapValue("64") == .int(64))
        #expect(BuildQueuePaneModel.simBootCapValue("65") == nil)
        #expect(BuildQueuePaneModel.simBootCapValue("x") == nil)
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

    /// Only pools with a real choice: `screen` is one screen, and a custom pool is a script's own lock.
    private static let pools = [
        SlotPool(name: "vm", budget: 2, used: 1), SlotPool(name: "xcode", budget: 4, used: 0),
        SlotPool(name: "integrate", budget: 1, used: 1), SlotPool(name: "screen", budget: 1, used: 0),
        SlotPool(name: "tests", budget: 64, used: 3),
    ]

    @Test func rowsAreTheAdjustablePoolsInReportedOrder() {
        let model = BuildQueuePaneModel(settings: settings(), pools: Self.pools)
        #expect(model.rows.map(\.name) == ["vm", "xcode", "tests"])
        #expect(model.rows.map(\.budget) == [2, 4, 64])
        #expect(model.rows.map(\.used) == [1, 0, 3])
        #expect(model.rows.map(\.accessibilityID) == ["build-queue-budget-vm", "build-queue-budget-xcode", "build-queue-budget-tests"])
    }

    @Test func rowsSayWhatTheyRunAndTheirLoad() {
        let model = BuildQueuePaneModel(settings: settings(), pools: Self.pools)
        #expect(model.rows.map(\.title) == ["UI-test virtual machines at once", "Xcode builds at once", "Test runs at once"])
        #expect(model.rows[0].detail == "Mac UI tests running in throwaway VMs. macOS allows no more than 2. 1 of 2 in use.")
        #expect(model.rows[1].detail.hasSuffix(" Idle now."))
        #expect(model.rows[2].detail.hasSuffix(" 3 of 64 in use."))
    }

    @Test func aRunHeavierThanTheBudgetReadsFull() {
        let model = BuildQueuePaneModel(settings: settings(), pools: [SlotPool(name: "xcode", budget: 3, used: 64)])
        #expect(model.rows[0].detail.hasSuffix(" 3 of 3 in use."))
        #expect(model.rows[0].used == 3)
    }

    @Test func vmOptionsStopAtTwo() {
        func options(_ budget: Int) -> [Int] {
            BuildQueuePaneModel(settings: settings(), pools: [SlotPool(name: "vm", budget: budget, used: 0)]).rows[0].options
        }
        #expect(options(2) == [1, 2])
        #expect(options(1) == [1, 2])
        #expect(options(4) == [1, 2, 4], "a hand-set value still shows")
    }

    // MARK: Cores per build (#1299)

    private func cores(_ value: String?, _ cores: Int?) -> BuildQueuePaneModel.Cores? {
        BuildQueuePaneModel(
            settings: settings(), pools: [SlotPool(name: "xcode", budget: 3, used: 0, coresPerBuild: value, cores: cores)]).cores
    }

    @Test func coresPerBuildOffersEveryModeAndUpToTheHostsCores() {
        let picker = cores("auto", 4)
        #expect(picker?.selection == "auto")
        #expect(picker?.options.map(\.value) == ["auto", "all", "fair", "1", "2", "3", "4"])
        #expect(picker?.options.map(\.label) == ["Automatic (recommended)", "All 4 cores", "Even share", "1 core", "2 cores", "3 cores", "4 cores"])
    }

    @Test func coresPerBuildKeepsAValueItDoesNotOffer() {
        #expect(cores("12", 4)?.options.map(\.value).last == "12")
        #expect(cores("later", 2)?.options.map(\.value) == ["auto", "all", "fair", "1", "2", "later"])
    }

    @Test func coresPerBuildIsHiddenForAnOlderHost() {
        #expect(cores(nil, nil) == nil)
        #expect(cores("fair", nil) == nil)
        #expect(cores(nil, 8) == nil)
        #expect(BuildQueuePaneModel(settings: settings(), pools: []).cores == nil)
    }

    @Test func coresPerBuildWritesTheDaemonsValues() {
        #expect(BuildQueuePaneModel.coresKey == "xcslot.coresPerBuild")
        #expect(["auto", "all", "fair", "12", "later"].map(BuildQueuePaneModel.coresValue) == [.unset, .string("all"), .string("fair"), .int(12), nil])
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

    /// Builds and test runs stop at twice the host's default builds, at least 4 (#1562).
    @Test(arguments: [(18, 6), (8, 4), (32, 10)])
    func buildAndTestOptionsFollowTheHostsCores(_ cores: Int, _ ceiling: Int) {
        let model = BuildQueuePaneModel(
            settings: settings(), pools: [SlotPool(name: "xcode", budget: 3, used: 0, cores: cores), SlotPool(name: "tests", budget: 2, used: 0)])
        #expect(model.rows.map(\.options) == [Array(1...ceiling), Array(1...ceiling)])
    }

    @Test func anOlderHostWithoutCoresOffersUpToSixteen() {
        let model = BuildQueuePaneModel(settings: settings(), pools: [SlotPool(name: "xcode", budget: 4, used: 0)])
        #expect(model.rows[0].options == Array(1...16))
    }

    @Test func budgetOptionsKeepACurrentValueAboveTheCeiling() {
        let model = BuildQueuePaneModel(
            settings: settings(), pools: [SlotPool(name: "xcode", budget: 17, used: 0, cores: 18), SlotPool(name: "tests", budget: 64, used: 0)]
        )
        #expect(model.rows[0].options == Array(1...6) + [17])
        #expect(model.rows[1].options == Array(1...6) + [64])
    }

    @Test func budgetBelowOneIsKeptToo() {
        let model = BuildQueuePaneModel(settings: settings(), pools: [SlotPool(name: "xcode", budget: 0, used: 0)])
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
