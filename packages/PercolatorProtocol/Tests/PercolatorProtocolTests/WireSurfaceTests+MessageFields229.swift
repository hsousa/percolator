import Foundation
@testable import PercolatorProtocol

/// Version 229's message field pins (#1573): 228's plus a simulator that keeps the host busy.
extension WireSurfaceTests {
    static let messageFieldSurfaces229: [String: [String]] = messageFieldSurfaces228.merging([
        "BootedSimulator": [
            "bootedAt", "checkout", "cpuPercent", "deviceType", "footprintBytes", "highCPUSince", "keptAt", "keptBySessionID", "keptUntil",
            "lastUsedAt", "name", "nextShutdownAt", "nextShutdownOverCap", "outside", "processes", "reason", "runtime", "sessionID", "udid",
        ],
        "SimulatorHighCPU": ["cores", "simulator"],
    ]) { $1 }

    /// The keys of 229's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields229() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let (date, session) = (Date(timeIntervalSince1970: 0), SessionID(host: HostID(rawValue: "h"), local: "s"))
        let simulator = BootedSimulator(
            udid: "U", name: "n", deviceType: "t", runtime: "r", sessionID: session, checkout: "c", outside: false, reason: .kept,
            bootedAt: date, lastUsedAt: date, keptUntil: date, keptBySessionID: session, nextShutdownAt: date, footprintBytes: 1,
            processes: 1, cpuPercent: 1, keptAt: date, nextShutdownOverCap: true, highCPUSince: date)
        return try [
            "BootedSimulator": keys(simulator),
            "SimulatorHighCPU": keys(SimulatorHighCPU(simulator: simulator, cores: 8)),
        ]
    }
}
