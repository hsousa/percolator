import Darwin
import Foundation
import SlotsClient

/// The system memory pressure level (`kern.memorystatus_vm_pressure_level`: 1 normal, 2 warn, 4 critical), as the
/// admission memory gate sees it (#685).
public enum MemoryPressure: String, Codable, Sendable, Equatable {
    case normal, warn, critical

    /// The kernel's level; anything but 2 or 4 is `.normal` (fail open).
    public init(kernelLevel: Int32) {
        switch kernelLevel {
        case 2: self = .warn
        case 4: self = .critical
        default: self = .normal
        }
    }
}

/// Which pools the memory gate applies to and the level it uses (`Admission.decide` takes it, staying pure).
public enum MemoryGate {
    /// Heavy pools: builds, simulator boots (`xcode`), VM clone + boot (`vm`). `tests`, `screen` and others are
    /// mostly waiting and stay ungated.
    public static let gatedPools = SlotsPools.memoryGated

    /// `.normal` when `XCSLOT_MEMORY_GATE` is off (`0`/`false`/`off`/`no`, any case, trimmed) or `pool` isn't gated;
    /// `XCSLOT_MEMORY_PRESSURE=normal|warn|critical` fakes the level (tests); else `read()` (nil = unreadable = `.normal`).
    public static func level(
        pool: String, environment: [String: String], read: () -> Int32? = MemoryGate.kernelLevel
    ) -> MemoryPressure {
        guard isEnabled(environment), gatedPools.contains(pool) else { return .normal }
        if let fake = environment["XCSLOT_MEMORY_PRESSURE"].flatMap(MemoryPressure.init(rawValue:)) { return fake }
        return read().map(MemoryPressure.init(kernelLevel:)) ?? .normal
    }

    /// `level`, nil when `.normal`: what `StoreSnapshot.Pool.memory` carries (#696).
    public static func gatingLevel(
        pool: String, environment: [String: String], read: () -> Int32? = MemoryGate.kernelLevel
    ) -> MemoryPressure? {
        let level = level(pool: pool, environment: environment, read: read)
        return level == .normal ? nil : level
    }

    static func isEnabled(_ environment: [String: String]) -> Bool {
        guard let value = environment["XCSLOT_MEMORY_GATE"] else { return true }
        return !["0", "false", "off", "no"].contains(value.trimmingCharacters(in: .whitespaces).lowercased())
    }

    /// `sysctl kern.memorystatus_vm_pressure_level`; nil when it fails.
    public static func kernelLevel() -> Int32? {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else { return nil }
        return level
    }
}
