import Foundation
@testable import PercolatorProtocol

/// Version 243's message field and simulator raw value pins (#1612): 242's plus a simulator's sound during a test run.
extension WireSurfaceTests {
    static let messageFieldSurfaces243: [String: [String]] = messageFieldSurfaces242.merging([
        "SimulatorSoundParams": ["on", "sessionID", "udid"],
        "SimulatorDeviceState": [
            "axReason", "capabilities", "foldable", "frames", "hinge", "litScreen", "orientationDegrees", "settings", "sound", "status", "udid",
        ],
        "HostSettings": ((messageFieldSurfaces242["HostSettings"] ?? []) + ["simulatorsMuteDuringTests"]).sorted(),
    ]) { $1 }

    static let simulatorRawValues243: [String: [String]] = simulatorRawValues223.merging(["SimulatorSound": ["muted", "on"]]) { $1 }

    /// The keys of 243's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields243() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let muted = HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true, simulatorsMuteDuringTests: true)
        return try [
            "SimulatorSoundParams": keys(SimulatorSoundParams(sessionID: session.id, udid: "U", on: true)),
            "HostSettings": Set((messageFields218()["HostSettings"] ?? []) + keys(muted)).sorted(),
        ]
    }
}
