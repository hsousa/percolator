import Foundation
@testable import PercolatorProtocol

/// Version 188's message field pins (#1319): 187's plus `SimulatorDevice.checkout|project`.
extension WireSurfaceTests {
    static let messageFieldSurfaces188: [String: [String]] = messageFieldSurfaces187.merging([
        "SimulatorDevice": ["checkout", "isAvailable", "name", "ownedBySession", "project", "runtime", "servicesOff", "state", "udid"],
    ]) { _, added in added }

    /// The keys of 188's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields188() throws -> [String: [String]] {
        let device = SimulatorDevice(
            udid: "U", name: "n", runtime: "r", state: .booted, isAvailable: true, ownedBySession: true, servicesOff: ["g"],
            checkout: "ptr-01", project: "p")
        let keys = (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(device)) as? [String: Any])?.keys.sorted() ?? []
        return ["SimulatorDevice": keys]
    }
}
