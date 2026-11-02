import Darwin
import Foundation

public enum SlotError: Error, Equatable, Sendable {
    /// Pool names are `[a-z0-9-]+` (they become directory names).
    case invalidPool(String)
    /// The ticket was already released.
    case released
    /// The pool's `seq` reached `UInt64.max`.
    case seqExhausted(String)
    /// A system call failed: what was attempted, and `errno`.
    case system(String, Int32)
}

/// Pool names, budgets and `config.json` (`{"pools": {"xcode": {"budget": 4}}}`).
public enum PoolConfig {
    public static let xcodePool = "xcode"
    public static let vmPool = "vm"
    public static let defaultVMBudget = 2

    public static func isValidPoolName(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 64
            && name.utf8.allSatisfy { (0x61...0x7A).contains($0) || (0x30...0x39).contains($0) || $0 == 0x2D }
    }

    static func validate(_ pool: String) throws {
        guard isValidPoolName(pool) else { throw SlotError.invalidPool(pool) }
    }

    /// The environment variable that overrides `pool`'s budget, if any.
    public static func environmentKey(for pool: String) -> String? {
        switch pool {
        case xcodePool: "XCSLOT_BUDGET"
        case vmPool: "XCSLOT_VM_BUDGET"
        default: nil
        }
    }

    /// Budget without overrides: `xcode` = `max(2, round(performanceCores × 2/3))`, `vm` = 2, others 1.
    public static func defaultBudget(pool: String, performanceCores: Int) -> Int {
        switch pool {
        case xcodePool: max(2, Int((Double(performanceCores) * 2 / 3).rounded()))
        case vmPool: defaultVMBudget
        default: 1
        }
    }

    /// `hw.perflevel0.physicalcpu` (performance cores), else half the active processors.
    public static func performanceCores() -> Int {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("hw.perflevel0.physicalcpu", &value, &size, nil, 0) == 0, value > 0 { return Int(value) }
        return max(1, ProcessInfo.processInfo.activeProcessorCount / 2)
    }

    /// Env (`XCSLOT_BUDGET` / `XCSLOT_VM_BUDGET`) > `config.json` > default; anything below 1 clamps to 1. Unparsable
    /// env values and a missing or corrupt `config.json` are ignored.
    static func budget(pool: String, environment: [String: String], configFile: URL, performanceCores: () -> Int) -> Int {
        if let key = environmentKey(for: pool), let text = environment[key],
           let value = Int(text.trimmingCharacters(in: .whitespaces)) {
            return max(1, value)
        }
        if let value = configuredBudget(pool: pool, configFile: configFile) { return max(1, value) }
        return max(1, defaultBudget(pool: pool, performanceCores: performanceCores()))
    }

    static func configuredBudget(pool: String, configFile: URL) -> Int? {
        guard let data = StoreFiles.read(configFile, limit: StoreFiles.maxConfigBytes),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let pools = object["pools"] as? [String: Any],
              let entry = pools[pool] as? [String: Any],
              let budget = entry["budget"] as? NSNumber,
              CFGetTypeID(budget) != CFBooleanGetTypeID() else { return nil }
        let value = budget.doubleValue
        guard value.isFinite, value > Double(Int.min), value < Double(Int.max) else { return nil }
        return Int(value)
    }
}
