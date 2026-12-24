import PercolatorProtocol

extension SlotPool {
    /// The pools whose admission is gated (builds, simulator boots, VMs): a copy of `Slots.MemoryGate.gatedPools`, which
    /// clients can't import (`SlotGatingPoolsTests` keeps them equal). `tests` (test runs at
    /// once), `vm-tests` (a VM run's own step) and `screen` (the local UI-test lock) only list their jobs (#746).
    public static let gatingPools: Set<String> = ["xcode", "vm"]

    /// Its meter carries information: the pool limits how many jobs run at once.
    public var gatesAdmission: Bool { Self.gatingPools.contains(name) }

    /// The load a meter or text shows against `budget`: ONE rule for every place that prints `used of budget` (#1303).
    /// A run heavier than the budget runs alone (`xcslot run --weight 64`), so the raw weight sum can pass the budget:
    /// the pool reads full, never more.
    public var shownUsed: Int { budget > 0 ? min(used, budget) : used }

    /// The most builds, or test runs, at once worth offering on a host with `cores` (#1562): twice xcslot's default builds
    /// (a copy of `SlotsPools.defaultBuilds`, `SlotGatingPoolsTests`), past which more only stretches each run. At least 4.
    public static func budgetCeiling(cores: Int) -> Int { max(4, 2 * max(2, Int((Double(cores) / 6).rounded()))) }
}
