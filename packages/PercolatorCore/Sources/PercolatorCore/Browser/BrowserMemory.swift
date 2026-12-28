import Darwin
import Foundation

/// The memory facts that put hidden browser tabs to sleep (#1666).
protocol BrowserMemorySource: Sendable {
    /// What the host's page processes use together (physical footprint), hidden and visible tabs alike.
    func pageBytes() async -> UInt64
    /// macOS asks for memory (`warn` or `critical`).
    func isUnderPressure() -> Bool
}

struct LiveBrowserMemory: BrowserMemorySource {
    /// The running host's, nil when none is.
    let hostPID: @Sendable () -> Int32?
    var processes: any SimulatorProcessSource = LiveSimulatorProcesses()

    @concurrent func pageBytes() async -> UInt64 {
        guard let host = hostPID() else { return 0 }
        let children = processes.tree().children()
        return ProcessTree.descendants(of: host, in: children)
            // By argument: process names are cut before the helper's "(Renderer)".
            .filter { processes.arguments(of: $0).contains("--type=renderer") }
            .reduce(0) { $0 + (processes.usage(of: $1)?.footprintBytes ?? 0) }
    }

    func isUnderPressure() -> Bool {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        // 1 normal, 2 warn, 4 critical.
        return sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 && level > 1
    }
}
