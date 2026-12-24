/// `xcslot`'s pool names and budget limits: what its `status`, `budget` and `cancel` take.
public enum SlotsPools {
    public static let xcode = "xcode"
    public static let vm = "vm"
    /// Test execution after a ticketed build (#684): mostly waiting (launches, simulators), so it holds no `xcode` budget.
    public static let tests = "tests"
    /// The test step inside a `vm` seat (#1562): the seat is its limit, so it never waits; the ticket exists for the
    /// watchdog, hang reports, history and `xcslot status`.
    public static let vmTests = "vm-tests"
    /// Mac UI tests on this screen: one lane at a time.
    public static let screen = "screen"
    /// The pools `xcslot` itself queues in; any other is a caller's own lock.
    public static let builtIn = [xcode, vm, tests, vmTests, screen]
    /// The pools the memory gate holds back (builds, simulator boots, VM boots); the others are mostly waiting.
    public static let memoryGated = [xcode, vm]
    /// The largest budget `xcslot budget` writes (`maxBudget(for:)`: `vm` stops sooner).
    public static let maxBudget = 64
    /// macOS runs at most two macOS VMs at once.
    public static let maxVMBudget = 2

    public static func maxBudget(for pool: String) -> Int { pool == vm ? maxVMBudget : maxBudget }

    /// The `xcode` pool's budget with nothing set (`PoolConfig.defaultBudget`). PercolatorClient keeps a copy.
    public static func defaultBuilds(cores: Int) -> Int { max(2, Int((Double(cores) / 6).rounded())) }

    /// `[a-z0-9-]`, at most 64 bytes (pool names become directory names).
    public static func isValidName(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 64
            && name.utf8.allSatisfy { (0x61...0x7A).contains($0) || (0x30...0x39).contains($0) || $0 == 0x2D }
    }
}
