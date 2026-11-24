import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// #940: the host's spawn budget row.
@Suite(.timeLimit(.minutes(1))) struct SpawnBudgetSettingTests {
    private func host(_ budget: Int?) -> HostSettings {
        HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true, spawnBudget: budget)
    }

    @Test func noHostOrNoValueShowsTheBuiltInFive() {
        #expect(SpawnBudgetSetting(host: nil).total == 5)
        #expect(SpawnBudgetSetting(host: host(nil)).total == 5)
    }

    @Test func thePublishedValueShowsClamped() {
        #expect(SpawnBudgetSetting(host: host(9)).total == 9)
        #expect(SpawnBudgetSetting(host: host(0)).total == 1)
        #expect(SpawnBudgetSetting(host: host(500)).total == SpawnBudget.ceiling)
    }

    @Test func aWriteIsClampedAndSkippedWhenNothingChanges() {
        let setting = SpawnBudgetSetting(host: host(5))
        #expect(setting.write(5) == nil)
        #expect(setting.write(6) == 6)
        #expect(setting.write(0) == 1)
        #expect(setting.write(999) == SpawnBudget.ceiling)
    }
}
