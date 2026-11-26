import Foundation
@testable import PercolatorProtocol

/// Version 145's message field pins (#1017): 144's plus `SimulatorDevice.ownedBySession` and `SimulatorEnsureParams`.
extension WireSurfaceTests {
    static let messageFieldSurfaces145: [String: [String]] = messageFieldSurfaces144.merging([
        "SimulatorDevice": ["isAvailable", "name", "ownedBySession", "runtime", "state", "udid"],
        "SimulatorEnsureParams": ["sessionID", "type"],
    ]) { _, added in added }

    /// The keys of 145's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields145() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        return [
            "SimulatorDevice": try keys(SimulatorDevice(
                udid: "U", name: "n", runtime: "r", state: .booted, isAvailable: true, ownedBySession: true)),
            "SimulatorEnsureParams": try keys(SimulatorEnsureParams(sessionID: session.id, type: "iPhone 17")),
        ]
    }
}
