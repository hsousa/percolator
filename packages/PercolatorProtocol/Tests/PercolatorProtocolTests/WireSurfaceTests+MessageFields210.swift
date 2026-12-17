import Foundation
@testable import PercolatorProtocol

/// Version 210's message field pins: 209's plus `SimulatorDevice.sessionName`.
extension WireSurfaceTests {
    static let messageFieldSurfaces210: [String: [String]] = messageFieldSurfaces209.merging([
        "SimulatorDevice": ["checkout", "isAvailable", "name", "ownedBySession", "project", "runtime", "servicesOff", "sessionName", "state", "udid"],
    ]) { _, added in added }

    /// The keys of 210's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields210() throws -> [String: [String]] {
        let device = SimulatorDevice(
            udid: "U", name: "n", runtime: "r", state: .booted, isAvailable: true, ownedBySession: true, servicesOff: ["g"],
            checkout: "ptr-01", project: "p", sessionName: "s")
        let keys = (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(device)) as? [String: Any])?.keys.sorted() ?? []
        return ["SimulatorDevice": keys]
    }
}
