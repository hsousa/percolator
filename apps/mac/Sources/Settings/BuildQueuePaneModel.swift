import Foundation
import Observation
import PercolatorProtocol
import PercolatorUI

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
        /// The pool's name for people ("Xcode", "Tests"; `SlotPoolPresentation.displayName`).
        var title: String { SlotPoolPresentation.displayName(forPool: name) }
        /// What the pool runs, then its load: "Builds · 1 of 3 in use" (an unknown pool: the load alone).
        var detail: String {
            let load = used == 0 ? String(localized: "Idle") : String(localized: "\(used) of \(budget) in use")
            guard let what = Self.purpose[name] else { return load }
            return "\(what) · \(load)"
        }
        static let purpose: [String: String] = [
            "xcode": String(localized: "Builds and package tests"),
            "tests": String(localized: "App test runs"),
            "vm": String(localized: "UI tests in VMs (macOS allows 2)"),
            "screen": String(localized: "UI tests on this screen"),
        ]
        /// `build-queue-budget-<pool>`.
        var accessibilityID: String { "build-queue-budget-\(name)" }
    }

    static let shimsKey = HostSettingKey.xcslotShims
    static let simIsolationKey = HostSettingKey.xcslotSimIsolation
    static let simIdleKey = HostSettingKey.xcslotSimIdleShutdownMinutes
    static let simIdleRange = 0...1440
    static func budgetKey(_ pool: String) -> String { HostSettingKey.poolBudget(pool) }
    static let standardBudgets = 1...16

    static let userShimsInstalledText = String(localized: "Queued. Shells and tools find the shims once this folder is first on PATH:")
    static let userShimsMissingText = String(localized: "Not queued. Install shims to queue builds from your own shells and tools.")
    static let userShimsUnknownText = String(localized: "Status unavailable.")
    static let installTitle = String(localized: "Install")
    static let removeTitle = String(localized: "Remove")
    /// Where `xcslot shims install` puts the user's shims (`$XCSLOT_SHIMS_DIR` on the host may move them).
    static let userShimsDirectory = "~/.local/share/xcslot/shims"
    static let budgetsFooter = String(
        localized: """
        How many jobs of each kind run at once; a heavy build can take more than one. \
        Higher clears the queue sooner but runs compete for CPU and memory; lower keeps this Mac responsive.
        """
    )
    static let simIdleRefusal = String(localized: "Enter 0 to 1440 minutes.")

    let isLoading: Bool
    let shimsOn: Bool
    let userShimsText: String
    /// "Install" or "Remove" (what the button does); nil while the host hasn't said (no button).
    let userShimsActionTitle: String?
    /// What `host.setUserShims` asks for when the button is pressed: the opposite of the status; nil with no button.
    let userShimsWanted: Bool?
    /// Shown while installed, under the status: Percolator's own agents and terminals get the shims already; anything else
    /// started outside Percolator only finds them first on PATH (shell-agnostic: how is the person's setup).
    let userShimsPATHDirectory: String?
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
            userShimsPATHDirectory = Self.userShimsDirectory
        case false?:
            userShimsText = Self.userShimsMissingText
            userShimsActionTitle = Self.installTitle
            userShimsWanted = true
            userShimsPATHDirectory = nil
        case nil:
            userShimsText = Self.userShimsUnknownText
            userShimsActionTitle = nil
            userShimsWanted = nil
            userShimsPATHDirectory = nil
        }
        rows = pools.map { pool in
            let options = Self.standardBudgets.contains(pool.budget)
                ? Array(Self.standardBudgets)
                : (Array(Self.standardBudgets) + [pool.budget]).sorted()
            return Row(name: pool.name, used: pool.used, budget: pool.budget, options: options)
        }
    }
}
