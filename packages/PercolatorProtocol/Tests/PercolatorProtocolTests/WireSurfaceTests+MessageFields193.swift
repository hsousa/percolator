import Foundation
@testable import PercolatorProtocol

/// Version 193's message field pins (#1363): 192's plus a simulator's services started live or at its next boot.
extension WireSurfaceTests {
    static let messageFieldSurfaces193: [String: [String]] = messageFieldSurfaces192.merging([
        "SimulatorServicesState.Device": ["booted", "name", "rebootPending", "started", "startsAtNextBoot", "udid"],
    ]) { _, added in added }

    /// The keys of 193's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields193() throws -> [String: [String]] {
        let device = SimulatorServicesState.Device(
            udid: "U", name: "n", booted: true, rebootPending: false, started: ["a"], startsAtNextBoot: ["b"])
        let keys = (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(device)) as? [String: Any])?.keys.sorted()
        return ["SimulatorServicesState.Device": keys ?? []]
    }
}
