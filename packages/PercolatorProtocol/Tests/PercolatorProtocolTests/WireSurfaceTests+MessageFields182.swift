import Foundation
@testable import PercolatorProtocol

/// Version 182's message field pins (#1306): 181's plus the pins' params and answer.
extension WireSurfaceTests {
    static let messageFieldSurfaces182: [String: [String]] = messageFieldSurfaces181.merging([
        "SimulatorKeepParams": ["minutes", "sessionID", "udid"],
        "SlotSimulatorKeepParams": ["minutes", "udid"],
        "SimulatorKept": ["devices"],
        "SimulatorKept.Device": ["keptUntil", "udid"],
    ]) { _, added in added }

    /// The keys of 182's new types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields182() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let session = SessionID(host: HostID(rawValue: "h"), local: "s")
        let device = SimulatorKept.Device(udid: "U", keptUntil: Date(timeIntervalSince1970: 0))
        return try [
            "SimulatorKeepParams": keys(SimulatorKeepParams(sessionID: session, udid: "U", minutes: 30)),
            "SlotSimulatorKeepParams": keys(SlotSimulatorKeepParams(udid: "U", minutes: 30)),
            "SimulatorKept": keys(SimulatorKept(devices: [device])),
            "SimulatorKept.Device": keys(device),
        ]
    }
}
