import Foundation
import Slots
import Testing

/// `MemoryGate.level`: env override, gated pools, fake level, kernel mapping (#685).
@Suite(.timeLimit(.minutes(1))) struct MemoryGateTests {
    @Test(arguments: [(Int32(1), MemoryPressure.normal), (2, .warn), (4, .critical), (0, .normal), (3, .normal), (-1, .normal)])
    func kernelLevels(_ raw: Int32, _ level: MemoryPressure) {
        #expect(MemoryPressure(kernelLevel: raw) == level)
    }

    @Test(arguments: ["xcode", "vm"])
    func gatedPoolsReadTheKernel(_ pool: String) {
        #expect(MemoryGate.level(pool: pool, environment: [:]) { 4 } == .critical)
        #expect(MemoryGate.level(pool: pool, environment: [:]) { 2 } == .warn)
        #expect(MemoryGate.level(pool: pool, environment: [:]) { nil } == .normal, "unreadable fails open")
    }

    @Test(arguments: ["tests", "screen", "other"])
    func otherPoolsUngated(_ pool: String) {
        #expect(MemoryGate.level(pool: pool, environment: ["XCSLOT_MEMORY_PRESSURE": "critical"]) { 4 } == .normal)
    }

    @Test func disabledByEnvironment() {
        #expect(MemoryGate.level(pool: "xcode", environment: ["XCSLOT_MEMORY_GATE": "0"]) { 4 } == .normal)
        #expect(MemoryGate.level(pool: "xcode", environment: ["XCSLOT_MEMORY_GATE": "0", "XCSLOT_MEMORY_PRESSURE": "warn"]) { 4 } == .normal)
        #expect(MemoryGate.level(pool: "xcode", environment: ["XCSLOT_MEMORY_GATE": "1"]) { 2 } == .warn)
    }

    @Test(arguments: ["false", "OFF", "No", " 0 ", "off"])
    func offSpellings(_ value: String) {
        #expect(MemoryGate.level(pool: "xcode", environment: ["XCSLOT_MEMORY_GATE": value]) { 4 } == .normal)
    }

    @Test(arguments: ["", "yes", "true", "2"])
    func otherValuesKeepTheGateOn(_ value: String) {
        #expect(MemoryGate.level(pool: "vm", environment: ["XCSLOT_MEMORY_GATE": value]) { 4 } == .critical)
    }

    @Test func fakeLevelOverridesTheKernel() {
        #expect(MemoryGate.level(pool: "xcode", environment: ["XCSLOT_MEMORY_PRESSURE": "warn"]) { 1 } == .warn)
        #expect(MemoryGate.level(pool: "vm", environment: ["XCSLOT_MEMORY_PRESSURE": "critical"]) { 1 } == .critical)
        #expect(MemoryGate.level(pool: "xcode", environment: ["XCSLOT_MEMORY_PRESSURE": "normal"]) { 4 } == .normal)
        #expect(MemoryGate.level(pool: "xcode", environment: ["XCSLOT_MEMORY_PRESSURE": "bogus"]) { 2 } == .warn, "invalid: the kernel decides")
    }

    @Test func kernelLevelReadsOnThisMac() {
        let level = MemoryGate.kernelLevel()
        #expect(level.map { [1, 2, 4].contains($0) } == true, "level: \(String(describing: level))")
    }
}
