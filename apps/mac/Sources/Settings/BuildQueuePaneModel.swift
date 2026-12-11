import Foundation
import Observation
import PercolatorProtocol

/// What Settings > Build queue shows for the picked host: the queue-shim toggle, the user-shims status, the per-session
/// simulator settings the host reports, one budget picker per adjustable pool the host reports and "cores per build".
/// Nil settings = the host hasn't sent them yet (loading).
struct BuildQueuePaneModel: Equatable {
    /// The pools with a real choice. `screen` is one screen, and any other pool is a script's own (often a lock, where a
    /// higher budget breaks it): `xcslot budget` still sets those.
    private struct PoolCopy {
        let title: String
        let purpose: String
        let budgets: ClosedRange<Int>
        /// xcslot's default budget when it is outside `budgets`, so it can be picked again.
        var standard: Int?
    }

    private static let poolCopy: [String: PoolCopy] = [
        "xcode": PoolCopy(
            title: String(localized: "Xcode builds at once"),
            purpose: String(localized: "Compiling with xcodebuild or swift, including the build before a test run, and Swift package tests."),
            budgets: 1...16),
        "tests": PoolCopy(
            title: String(localized: "Test runs at once"),
            purpose: String(localized: "Running xcodebuild tests once their build is done. These mostly wait on simulators and apps."),
            budgets: 1...16, standard: 64),
        "vm": PoolCopy(
            title: String(localized: "UI-test virtual machines at once"),
            purpose: String(localized: "Mac UI tests running in throwaway VMs. macOS allows no more than 2."),
            budgets: 1...2),
    ]

    struct Row: Identifiable, Equatable {
        let name: String
        let title: String
        /// What the pool runs, then its load.
        let detail: String
        let used: Int
        let budget: Int
        /// The pool's range, its default, and the current budget when the config holds one outside both.
        let options: [Int]
        var id: String { name }
        /// `build-queue-budget-<pool>`.
        var accessibilityID: String { "build-queue-budget-\(name)" }
    }

    /// "Cores per build" (#1299), from the `xcode` pool; values are `SlotPool.coresPerBuild`'s.
    struct Cores: Equatable {
        struct Option: Identifiable, Equatable {
            let value: String
            let label: String
            var id: String { value }
        }
        let selection: String
        let options: [Option]
    }

    static let coresKey = HostSettingKey.xcslotCoresPerBuild
    static let coresTitle = String(localized: "Processor cores per build")
    static let coresDetail = String(
        localized: """
        The most cores one build may use. Automatic allows twice an even split between concurrent builds. \
        Heavier builds get proportionally more.
        """
    )

    /// What picking `value` writes; nil for one this app doesn't know.
    static func coresValue(_ value: String) -> HostSettingValue? {
        switch value {
        case "auto": .unset
        case "all", "fair": .string(value)
        default: Int(value).map { .int($0) }
        }
    }

    private static func coresPicker(_ selection: String, hostCores: Int) -> Cores {
        var options = [
            Cores.Option(value: "auto", label: String(localized: "Automatic (recommended)")),
            Cores.Option(value: "all", label: String(localized: "All \(hostCores) cores")),
            Cores.Option(value: "fair", label: String(localized: "Even share")),
        ]
        var counts = Array(1...max(1, min(hostCores, 1024)))
        if let current = Int(selection), !counts.contains(current) { counts.append(current) }
        options += counts.map { count in
            Cores.Option(value: "\(count)", label: count == 1 ? String(localized: "1 core") : String(localized: "\(count) cores"))
        }
        if !options.contains(where: { $0.value == selection }) { options.append(Cores.Option(value: selection, label: selection)) }
        return Cores(selection: selection, options: options)
    }

    /// "Keep at most N booted" (#1305, ADR 0044): tags `auto`, `0` (off) and counts.
    struct SimBootCap: Equatable {
        struct Option: Identifiable, Equatable {
            let value: String
            let label: String
            var id: String { value }
        }
        let selection: String
        let options: [Option]
    }

    static let simBootCapKey = HostSettingKey.xcslotSimBootCap
    static let simBootCapTitle = String(localized: "Keep at most")
    static let simBootCapDetail = String(
        localized: "Over this many booted, the least recently used idle ones shut down. Simulators outside Percolator count but are never shut down.")
    static let simulatorsFooter = String(
        localized: "Auto = one per 16 GB of memory, at least 2. Under memory pressure, idle simulators shut down first so builds can run.")
    /// The counts the popup lists besides Auto and Off.
    static let simBootCapCounts = 1...16

    /// What picking `value` writes; nil for one this app doesn't know.
    static func simBootCapValue(_ value: String) -> HostSettingValue? {
        if value == "auto" { return .unset }
        guard let count = Int(value), (0...64).contains(count) else { return nil }
        return .int(count)
    }

    private static func simBootCapPicker(configured: Int?, auto: Int) -> SimBootCap {
        var options = [
            SimBootCap.Option(value: "auto", label: String(localized: "Auto (\(auto))")),
            SimBootCap.Option(value: "0", label: String(localized: "Off")),
        ]
        var counts = Array(simBootCapCounts)
        if let configured, configured > 0, !counts.contains(configured) { counts.append(configured) }
        options += counts.map { SimBootCap.Option(value: "\($0)", label: "\($0)") }
        return SimBootCap(selection: configured.map { "\($0)" } ?? "auto", options: options)
    }

    static let shimsKey = HostSettingKey.xcslotShims
    static let simIsolationKey = HostSettingKey.xcslotSimIsolation
    static let simIdleKey = HostSettingKey.xcslotSimIdleShutdownMinutes
    static let simIdleRange = 0...1440
    static func budgetKey(_ pool: String) -> String { HostSettingKey.poolBudget(pool) }

    static let userShimsInstalledText = String(
        localized: "Installed. Builds from your own shells and tools wait in the same queue once this folder is first on PATH:")
    static let userShimsMissingText = String(
        localized: """
        Not installed: builds from your own shells and tools start right away and compete with queued ones. Installing adds \
        stand-ins for xcodebuild and swift that queue them.
        """)
    static let userShimsUnknownText = String(localized: "Status unavailable.")
    static let installTitle = String(localized: "Install")
    static let removeTitle = String(localized: "Remove")
    /// Where `xcslot shims install` puts the user's shims (`$XCSLOT_SHIMS_DIR` on the host may move them).
    static let userShimsDirectory = "~/.local/share/xcslot/shims"
    static let budgetsFooter = String(
        localized: """
        Work past a limit waits in the queue, and a heavy build can count as more than one. \
        Higher limits clear the queue sooner but runs compete for CPU and memory; lower ones keep this Mac responsive. \
        Changes apply to runs that start from now on.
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
    /// Nil: the host doesn't report it (older daemon), so its popup is hidden.
    let simBootCap: SimBootCap?
    let rows: [Row]
    /// Nil: the host doesn't report it (older daemon or xcslot), so the picker is hidden.
    let cores: Cores?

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
        simBootCap = settings?.xcslotSimBootCapAuto.map { Self.simBootCapPicker(configured: settings?.xcslotSimBootCap, auto: $0) }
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
        rows = pools.compactMap { pool in
            guard let copy = Self.poolCopy[pool.name] else { return nil }
            let options = Set(Array(copy.budgets) + [copy.standard, pool.budget].compactMap { $0 }).sorted()
            let used = pool.shownUsed
            let load = used == 0 ? String(localized: "Idle now.") : String(localized: "\(used) of \(pool.budget) in use.")
            return Row(
                name: pool.name, title: copy.title, detail: "\(copy.purpose) \(load)", used: used, budget: pool.budget,
                options: options)
        }
        let xcode = pools.first { $0.name == "xcode" }
        if let selection = xcode?.coresPerBuild, let hostCores = xcode?.cores {
            cores = Self.coresPicker(selection, hostCores: hostCores)
        } else {
            cores = nil
        }
    }
}
