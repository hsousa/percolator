/// `xcslot`'s pool names and budget limits: what its `status`, `budget` and `cancel` take.
public enum SlotsPools {
    public static let xcode = "xcode"
    public static let vm = "vm"
    /// Test execution after a ticketed build (#684): mostly waiting (launches, simulators, VMs), so it holds no `xcode`
    /// budget; the ticket exists for the watchdog, hang reports, device leases and `xcslot status`.
    public static let tests = "tests"
    /// Mac UI tests on this screen: one lane at a time.
    public static let screen = "screen"
    /// The pools `xcslot` itself queues in; any other is a caller's own lock.
    public static let builtIn = [xcode, vm, tests, screen]
    /// The pools the memory gate holds back (builds, simulator boots, VM boots); the others are mostly waiting.
    public static let memoryGated = [xcode, vm]
    /// The largest budget `xcslot budget` writes.
    public static let maxBudget = 64

    /// `[a-z0-9-]`, at most 64 bytes (pool names become directory names).
    public static func isValidName(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 64
            && name.utf8.allSatisfy { (0x61...0x7A).contains($0) || (0x30...0x39).contains($0) || $0 == 0x2D }
    }
}
