import Foundation
import Observation
import PercolatorProtocol

/// What Settings > Build queue shows for the picked host: the queue-shim toggle, the user-shims status, the per-session
/// simulator settings the host reports and one budget picker per pool the host reports (never a fixed list). Nil
/// settings = the host hasn't sent them yet (loading).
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
    static let simIsolationKey = HostSettingKey.xcslotSimIsolation
    static let simIdleKey = HostSettingKey.xcslotSimIdleShutdownMinutes
    static let simIdleRange = 0...1440
    static func budgetKey(_ pool: String) -> String { HostSettingKey.poolBudget(pool) }
    static let standardBudgets = 1...16

    static let userShimsInstalledText = String(localized: "Installed: builds started outside Percolator queue too.")
    static let userShimsMissingText = String(localized: "Not installed: only builds started by Percolator queue.")
    static let userShimsUnknownText = String(localized: "Unknown")
    static let installTitle = String(localized: "Install")
    static let removeTitle = String(localized: "Remove")
    /// Where `xcslot shims install` puts the user's shims (`$XCSLOT_SHIMS_DIR` on the host may move them).
    static let userShimsDirectory = "~/.local/share/xcslot/shims"
    static let simIdleRefusal = String(localized: "Enter 0 to 1440 minutes.")

    let isLoading: Bool
    let shimsOn: Bool
    let userShimsText: String
    /// "Install" or "Remove" (what the button does); nil while the host hasn't said (no button).
    let userShimsActionTitle: String?
    /// What `host.setUserShims` asks for when the button is pressed: the opposite of the status; nil with no button.
    let userShimsWanted: Bool?
    /// Shown while installed: Percolator's own agents and terminals get the shims already; anything else started outside
    /// Percolator only finds them first on PATH (shell-agnostic: how is the person's setup).
    let userShimsInstruction: String?
    /// Nil: the host doesn't report it, so its control is hidden.
    let simIsolation: Bool?
    /// Minutes (0 = never); nil: hidden.
    let simIdleMinutes: Int?
    var simIdleEditable: Bool { simIsolation != false }
    let rows: [Row]

    /// The idle minutes typed or stepped but not yet echoed by the host: both controls show and step from it.
    struct SimIdleEdit: Equatable {
        private(set) var pending: Int?
        func shown(host: Int) -> Int { pending ?? host }
        /// The value to send; nil when the controls already show it.
        mutating func edit(_ minutes: Int, host: Int) -> Int? {
            guard minutes != shown(host: host) else { return nil }
            pending = minutes
            return minutes
        }
        /// The host reports `host`; `writing`: a write of ours is still in flight.
        mutating func hostChanged(_ host: Int?, writing: Bool) {
            if host == pending || !writing { pending = nil }
        }
        mutating func reset() { pending = nil }
    }

    /// What typing `minutes` writes; nil outside `simIdleRange`.
    static func simIdleValue(_ minutes: Int) -> HostSettingValue? {
        simIdleRange.contains(minutes) ? .int(minutes) : nil
    }

    init(settings: HostSettings?, pools: [SlotPool]) {
        isLoading = settings == nil
        simIsolation = settings?.xcslotSimIsolation
        simIdleMinutes = settings?.xcslotSimIdleShutdownMinutes
        shimsOn = settings?.xcslotShims ?? false
        switch settings?.userShimsInstalled {
        case true?:
            userShimsText = Self.userShimsInstalledText
            userShimsActionTitle = Self.removeTitle
            userShimsWanted = false
            userShimsInstruction = String(localized: "For shells and tools started outside Percolator: put \(Self.userShimsDirectory) first on your PATH.")
        case false?:
            userShimsText = Self.userShimsMissingText
            userShimsActionTitle = Self.installTitle
            userShimsWanted = true
            userShimsInstruction = nil
        case nil:
            userShimsText = Self.userShimsUnknownText
            userShimsActionTitle = nil
            userShimsWanted = nil
            userShimsInstruction = nil
        }
        rows = pools.map { pool in
            let options = Self.standardBudgets.contains(pool.budget)
                ? Array(Self.standardBudgets)
                : (Array(Self.standardBudgets) + [pool.budget]).sorted()
            return Row(name: pool.name, used: pool.used, budget: pool.budget, options: options)
        }
    }
}
