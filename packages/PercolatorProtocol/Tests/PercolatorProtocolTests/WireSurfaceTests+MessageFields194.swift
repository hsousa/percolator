import Foundation
@testable import PercolatorProtocol

/// Version 194's message field pins (#1365): 193's plus services checked by app feature.
extension WireSurfaceTests {
    static let messageFieldSurfaces194: [String: [String]] = messageFieldSurfaces193.merging([
        "SimulatorServicesParams": ["requires", "sessionID", "set", "unset"],
        "SimulatorServicesState": ["changed", "devices", "features", "services", "suggestions", "written"],
        "SimulatorServicesState.Suggestion": ["entitlement", "feature", "file", "id"],
        "SimulatorServicesState.Feature": ["id", "keep", "name", "supported"],
    ]) { _, added in added }

    /// The keys of 194's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields194() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let session = SessionID(host: HostID(rawValue: "h"), local: "s")
        let suggestion = SimulatorServicesState.Suggestion(id: "g", entitlement: "e", file: "f", feature: "p")
        let feature = SimulatorServicesState.Feature(id: "p", name: "P", supported: false, keep: ["g"])
        return [
            "SimulatorServicesParams": try keys(SimulatorServicesParams(sessionID: session, set: ["g": true], unset: ["h"], requires: ["p"])),
            "SimulatorServicesState": try keys(SimulatorServicesState(
                services: [], suggestions: [suggestion], devices: [], changed: [], written: "w", features: [feature])),
            "SimulatorServicesState.Suggestion": try keys(suggestion),
            "SimulatorServicesState.Feature": try keys(feature),
        ]
    }
}
