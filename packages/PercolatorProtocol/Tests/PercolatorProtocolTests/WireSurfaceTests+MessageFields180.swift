import Foundation
@testable import PercolatorProtocol

/// Version 180's message field pins (#1304): 178's plus a booted simulator and `slots.simulatorSamples`' params.
extension WireSurfaceTests {
    static let messageFieldSurfaces180: [String: [String]] = messageFieldSurfaces178.merging([
        "BootedSimulator": [
            "bootedAt", "checkout", "cpuPercent", "deviceType", "footprintBytes", "keptBySessionID", "keptUntil", "lastUsedAt", "name",
            "nextShutdownAt", "outside", "processes", "reason", "runtime", "sessionID", "udid",
        ],
        "SlotSimulatorParams": ["udid"],
    ]) { _, added in added }

    /// The keys of 180's new types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields180() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let session = SessionID(host: HostID(rawValue: "h"), local: "s")
        let date = Date(timeIntervalSince1970: 0)
        return try [
            "BootedSimulator": keys(BootedSimulator(
                udid: "U", name: "n", deviceType: "t", runtime: "r", sessionID: session, checkout: "c", outside: false,
                reason: .kept, bootedAt: date, lastUsedAt: date, keptUntil: date, keptBySessionID: session, nextShutdownAt: date,
                footprintBytes: 1, processes: 1, cpuPercent: 1)),
            "SlotSimulatorParams": keys(SlotSimulatorParams(udid: "U")),
        ]
    }
}
