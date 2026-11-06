import Foundation
import Observation
import PercolatorProtocol

/// What Settings > Build queue shows for the picked host: the queue-shim toggle, the user-shims status and one budget
/// picker per pool the host reports (never a fixed list). Nil settings = the host hasn't sent them yet (loading).
struct BuildQueuePaneModel: Equatable {
    struct Row: Identifiable, Equatable {
        let name: String
        let used: Int
        let budget: Int
        /// 1...16, plus the current budget when the config holds one outside it (the daemon accepts up to 64).
        let options: [Int]
        var id: String { name }
        /// `build-queue-budget-<pool>`.
        var accessibilityID: String { "build-queue-budget-\(name)" }
    }

    static let shimsKey = HostSettingKey.xcslotShims
    static func budgetKey(_ pool: String) -> String { HostSettingKey.poolBudget(pool) }
    static let standardBudgets = 1...16

    static let userShimsInstalledText = String(localized: "Installed: builds started outside Percolator queue too.")
    static let userShimsMissingText = String(localized: "Not installed: only builds started by Percolator queue.")
    static let userShimsUnknownText = String(localized: "Unknown")

    let isLoading: Bool
    let shimsOn: Bool
    let userShimsText: String
    let rows: [Row]

    init(settings: HostSettings?, pools: [SlotPool]) {
        isLoading = settings == nil
        shimsOn = settings?.xcslotShims ?? false
        switch settings?.userShimsInstalled {
        case true?: userShimsText = Self.userShimsInstalledText
        case false?: userShimsText = Self.userShimsMissingText
        case nil: userShimsText = Self.userShimsUnknownText
        }
        rows = pools.map { pool in
            let options = Self.standardBudgets.contains(pool.budget)
                ? Array(Self.standardBudgets)
                : (Array(Self.standardBudgets) + [pool.budget]).sorted()
            return Row(name: pool.name, used: pool.used, budget: pool.budget, options: options)
        }
    }
}
