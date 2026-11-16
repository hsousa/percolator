import PercolatorProtocol

extension SlotPool {
    /// The pools whose admission is gated (builds, simulator boots, VMs): a copy of `Slots.MemoryGate.gatedPools`, which
    /// clients can't import (`SlotGatingPoolsTests` keeps them equal). `tests` (budget = max, the ticket is for the
    /// watchdog) and `screen` (the local UI-test lock) only list their jobs (#746).
    public static let gatingPools: Set<String> = ["xcode", "vm"]

    /// Its meter carries information: the pool limits how many jobs run at once.
    public var gatesAdmission: Bool { Self.gatingPools.contains(name) }
}
